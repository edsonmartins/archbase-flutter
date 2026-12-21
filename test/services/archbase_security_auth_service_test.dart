import 'package:archbase_flutter/archbase_flutter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/scripted_adapter.dart';
import '../helpers/secure_storage_mock.dart';

typedef _Responder = ScriptedResponse Function(RequestOptions o);

Map<String, Object?> _loginBody({
  String access = 'acc-1',
  String? refresh = 'ref-1',
  int? expiresIn,
}) =>
    {
      'access_token': access,
      if (refresh != null) 'refresh_token': refresh,
      'expires_in': expiresIn ??
          DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
      'token_type': 'BEARER',
      'user': {'id': 'u-1', 'name': 'Ana', 'email': 'ana@x.com'},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockSecureStorage();
  });

  Future<
      ({
        ArchbaseSecurityAuthService<SimpleArchbaseUser> auth,
        ScriptedAdapter adapter,
        ArchbaseTokenHolder tokens,
      })> setup(_Responder responder) async {
    final storage = ArchbaseStorageService();
    await storage.init();
    final api = ArchbaseApiClient(
      config: const ArchbaseConfig(
        appName: 'Test',
        currentEnv: ArchbaseEnv.dev,
        environments: {ArchbaseEnv.dev: 'http://test'},
        tenantId: 'archbase',
        enableLogging: false,
      ),
      storage: storage,
    );
    await api.init();
    final adapter = ScriptedAdapter(responder);
    api.raw.httpClientAdapter = adapter;
    final tokens = ArchbaseTokenHolder(storage);
    final auth = ArchbaseSecurityAuthService<SimpleArchbaseUser>(
      apiClient: api,
      tokens: tokens,
      userFromJson: SimpleArchbaseUser.fromJson,
    );
    await auth.init();
    return (auth: auth, adapter: adapter, tokens: tokens);
  }

  group('login', () {
    test(
        'POST /api/v1/auth/login com email; guarda tokens e validade em epoch-ms',
        () async {
      final exp = DateTime.now()
          .add(const Duration(minutes: 15))
          .millisecondsSinceEpoch;
      final t =
          await setup((_) => ScriptedResponse(200, _loginBody(expiresIn: exp)));

      final user = await t.auth.login({
        'username': 'ana@x.com',
        'password': 's3nha',
        'tenantId': 'filial-sp',
      });

      final req = t.adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.toString(), 'http://test/api/v1/auth/login');
      expect(ScriptedAdapter.bodyOf(req), {
        'email': 'ana@x.com',
        'password': 's3nha',
        'tenantId': 'filial-sp',
      });
      expect(req.headers['Authorization'], isNull);
      expect(user.displayName, 'Ana');
      expect(await t.tokens.readAccessToken(), 'acc-1');
      expect(await t.tokens.readRefreshToken(), 'ref-1');
      expect(await t.tokens.readExpiresAt(),
          DateTime.fromMillisecondsSinceEpoch(exp));
      expect(t.auth.isAuthenticated.value, isTrue);
    });

    test('401 em texto puro vira InvalidCredentialsException com a mensagem',
        () async {
      final t = await setup(
          (_) => const ScriptedResponse(401, 'Login ou senha inválido'));
      await expectLater(
        t.auth.login({'email': 'a@x.com', 'password': 'x'}),
        throwsA(isA<InvalidCredentialsException>()
            .having((e) => e.message, 'message', 'Login ou senha inválido')),
      );
      expect(t.auth.isAuthenticated.value, isFalse);
    });

    test('429 TOO_MANY_ATTEMPTS vira AccountLockedException com o prazo',
        () async {
      final t = await setup((_) => const ScriptedResponse(
            429,
            {
              'error': 'TOO_MANY_ATTEMPTS',
              'message': 'Muitas tentativas de login.',
              'retryAfterSeconds': 840,
            },
            {'Retry-After': '840'},
          ));
      try {
        await t.auth.login({'email': 'a@x.com', 'password': 'x'});
        fail('esperava AccountLockedException');
      } on AccountLockedException catch (e) {
        expect(e.message, 'Muitas tentativas de login.');
        expect(e.retryAfter.inSeconds, inInclusiveRange(838, 840));
      }
    });

    test('403 CREDENTIALS_EXPIRED vira CredentialsExpiredException', () async {
      final t = await setup((_) => const ScriptedResponse(403, {
            'error': 'CREDENTIALS_EXPIRED',
            'message': 'As credenciais do usuário expiraram.',
            'requirePasswordChange': true,
            'email': 'a@x.com',
          }));
      await expectLater(
        t.auth.login({'email': 'a@x.com', 'password': 'x'}),
        throwsA(isA<CredentialsExpiredException>()
            .having((e) => e.email, 'email', 'a@x.com')),
      );
    });
  });

  group('refresh', () {
    test('401 numa chamada: POST /refresh-token com {token}, repete com o novo',
        () async {
      final t = await setup((o) {
        if (o.path.endsWith('/auth/login')) {
          return ScriptedResponse(200, _loginBody());
        }
        if (o.path.endsWith('/auth/refresh-token')) {
          return ScriptedResponse(
              200, _loginBody(access: 'acc-2', refresh: 'ref-2'));
        }
        return o.headers['Authorization'] == 'Bearer acc-2'
            ? const ScriptedResponse(200, {'ok': true})
            : const ScriptedResponse(401, null);
      });
      await t.auth.login({'email': 'ana@x.com', 'password': 's'});

      final resp = await t.auth.apiClient.raw.get<dynamic>('/api/v1/pedidos');

      expect(resp.statusCode, 200);
      final refresh = t.adapter.requests
          .singleWhere((r) => r.path.endsWith('/auth/refresh-token'));
      expect(ScriptedAdapter.bodyOf(refresh), {'token': 'ref-1'});
      expect(await t.tokens.readRefreshToken(), 'ref-2');
      expect(t.adapter.requests.last.headers['Authorization'], 'Bearer acc-2');
    });

    test('refresh recusado derruba a sessão local sem chamar o logout remoto',
        () async {
      final t = await setup((o) {
        if (o.path.endsWith('/auth/login')) {
          return ScriptedResponse(200, _loginBody());
        }
        if (o.path.endsWith('/auth/refresh-token')) {
          return const ScriptedResponse(401, 'Token de refresh inválido');
        }
        return const ScriptedResponse(401, null);
      });
      await t.auth.login({'email': 'ana@x.com', 'password': 's'});

      await t.auth.apiClient.raw
          .get<dynamic>('/api/v1/pedidos')
          .then((_) {}, onError: (_) {});

      expect(t.auth.isAuthenticated.value, isFalse);
      expect(await t.tokens.readRefreshToken(), isNull);
      expect(t.adapter.requests.where((r) => r.path.endsWith('/auth/logout')),
          isEmpty);
    });

    for (final (nome, resposta) in [
      ('500', const ScriptedResponse(500, {'message': 'erro'})),
      ('429', const ScriptedResponse(429, {'error': 'TOO_MANY_ATTEMPTS'})),
      ('200 sem token (portal cativo)', const ScriptedResponse(200, '<html>')),
    ]) {
      test('refresh com $nome não derruba a sessão', () async {
        final t = await setup((o) {
          if (o.path.endsWith('/auth/login')) {
            return ScriptedResponse(200, _loginBody());
          }
          if (o.path.endsWith('/auth/refresh-token')) return resposta;
          return const ScriptedResponse(401, null);
        });
        await t.auth.login({'email': 'ana@x.com', 'password': 's'});

        final resps = await Future.wait([
          for (var i = 0; i < 5; i++)
            t.auth.apiClient.getJson('/api/v1/item/$i', (j) => j),
        ]).timeout(const Duration(seconds: 5));

        expect(resps.map((r) => r.statusCode), everyElement(401));
        expect(t.auth.isAuthenticated.value, isTrue);
        expect(await t.tokens.readRefreshToken(), 'ref-1');
      });
    }
  });

  group('logout', () {
    test('padrão: POST /api/v1/auth/logout com o Bearer da sessão', () async {
      final t = await setup((o) => o.path.endsWith('/auth/login')
          ? ScriptedResponse(200, _loginBody())
          : const ScriptedResponse(200, null));
      await t.auth.login({'email': 'ana@x.com', 'password': 's'});

      await t.auth.logout();

      final req = t.adapter.requests.last;
      expect(req.method, 'POST');
      expect(req.uri.toString(), 'http://test/api/v1/auth/logout');
      expect(req.headers['Authorization'], 'Bearer acc-1');
      expect(await t.tokens.readAccessToken(), isNull);
    });

    test('401 no logout não dispara refresh e a sessão local cai', () async {
      final t = await setup((o) => o.path.endsWith('/auth/login')
          ? ScriptedResponse(200, _loginBody())
          : const ScriptedResponse(401, null));
      await t.auth.login({'email': 'ana@x.com', 'password': 's'});

      await t.auth.logout();

      expect(t.adapter.requests.where((r) => r.path.endsWith('/refresh-token')),
          isEmpty);
      expect(t.auth.isAuthenticated.value, isFalse);
    });
  });

  group('MFA', () {
    ScriptedResponse mfaBackend(RequestOptions o) {
      if (o.path.endsWith('/auth/login')) {
        return const ScriptedResponse(
            200, {'mfa_required': true, 'challenge_token': 'desafio'});
      }
      if (o.path.endsWith('/auth/mfa/verify')) {
        return ScriptedAdapter.bodyOf(o)['code'] == '123456'
            ? ScriptedResponse(200, _loginBody())
            : const ScriptedResponse(401, 'Código de verificação inválido');
      }
      return const ScriptedResponse(200, {});
    }

    test('mfa_required: expõe o desafio sem guardá-lo como sessão', () async {
      final t = await setup(mfaBackend);

      await expectLater(
        t.auth.login({'email': 'ana@x.com', 'password': 's'}),
        throwsA(isA<MfaRequiredException>()
            .having((e) => e.challenge.challengeToken, 'challenge', 'desafio')),
      );

      expect(t.auth.pendingMfa.value?.challengeToken, 'desafio');
      expect(t.auth.isAuthenticated.value, isFalse);
      expect(await t.tokens.readAccessToken(), isNull);
    });

    test('código errado mantém o desafio; o certo abre a sessão', () async {
      final t = await setup(mfaBackend);
      await t.auth.login({'email': 'ana@x.com', 'password': 's'}).catchError(
          (_) => SimpleArchbaseUser(id: '', displayName: ''));

      await expectLater(t.auth.verifyMfa('000000'),
          throwsA(isA<InvalidCredentialsException>()));
      expect(t.auth.pendingMfa.value, isNotNull);

      final user = await t.auth.verifyMfa('123456');

      final verify = t.adapter.requests.last;
      expect(verify.uri.toString(), 'http://test/api/v1/auth/mfa/verify');
      expect(ScriptedAdapter.bodyOf(verify),
          {'challengeToken': 'desafio', 'code': '123456'});
      expect(verify.headers['Authorization'], isNull);
      expect(user.email, 'ana@x.com');
      expect(t.auth.isAuthenticated.value, isTrue);
      expect(await t.tokens.readAccessToken(), 'acc-1');
      expect(t.auth.pendingMfa.value, isNull);
    });

    test('verifyMfa sem desafio pendente falha', () async {
      final t = await setup(mfaBackend);
      await expectLater(t.auth.verifyMfa('1'), throwsA(isA<AuthException>()));
    });
  });

  group('seleção de tenant', () {
    test(
        'TENANT_SELECTION_REQUIRED traz as opções de /tenants e o retry com tenantId entra',
        () async {
      final t = await setup((o) {
        if (o.path.endsWith('/auth/tenants')) {
          return const ScriptedResponse(200, [
            {'tenantId': 'sp', 'nome': 'Filial SP', 'descricao': 'São Paulo'},
            {'tenantId': 'rj', 'nome': null},
          ]);
        }
        final body = ScriptedAdapter.bodyOf(o);
        return body['tenantId'] == null
            ? const ScriptedResponse(400, {
                'error': 'TENANT_SELECTION_REQUIRED',
                'message': 'Selecione o tenant',
              })
            : ScriptedResponse(200, _loginBody());
      });

      TenantSelectionRequiredException? erro;
      try {
        await t.auth.login({'email': 'ana@x.com', 'password': 's'});
      } on TenantSelectionRequiredException catch (e) {
        erro = e;
      }

      expect(erro?.message, 'Selecione o tenant');
      expect(erro?.email, 'ana@x.com');
      expect(erro?.options.map((o) => o.tenantId), ['sp', 'rj']);
      expect(erro?.options.first.label, 'Filial SP');
      expect(erro?.options.last.label, 'rj');
      final tenants = t.adapter.requests[1];
      expect(tenants.method, 'GET');
      expect(tenants.uri.toString(),
          'http://test/api/v1/auth/tenants?email=ana%40x.com');

      await t.auth
          .login({'email': 'ana@x.com', 'password': 's', 'tenantId': 'sp'});
      expect(t.auth.isAuthenticated.value, isTrue);
      expect(ScriptedAdapter.bodyOf(t.adapter.requests.last)['tenantId'], 'sp');
    });
  });

  group('senha', () {
    test('changePassword: PATCH /api/v1/user autenticado', () async {
      final t = await setup((o) => o.path.endsWith('/auth/login')
          ? ScriptedResponse(200, _loginBody())
          : const ScriptedResponse(200, null));
      await t.auth.login({'email': 'ana@x.com', 'password': 's'});

      await t.auth.changePassword(
        currentPassword: 'velha',
        newPassword: 'nova',
        confirmationPassword: 'nova',
      );

      final req = t.adapter.requests.last;
      expect(req.method, 'PATCH');
      expect(req.uri.toString(), 'http://test/api/v1/user');
      expect(req.headers['Authorization'], 'Bearer acc-1');
      expect(ScriptedAdapter.bodyOf(req), {
        'currentPassword': 'velha',
        'newPassword': 'nova',
        'confirmationPassword': 'nova',
      });
    });

    test(
        'changePassword recusado: 400 vira ApiException com a mensagem e a sessão fica',
        () async {
      final t = await setup((o) => o.path.endsWith('/auth/login')
          ? ScriptedResponse(200, _loginBody())
          : const ScriptedResponse(400, {
              'code':
                  'br.com.archbase.security.exception.ArchbasePasswordChangeRejectedException',
              'message': 'Senha incorreta',
            }));
      await t.auth.login({'email': 'ana@x.com', 'password': 's'});

      await expectLater(
        t.auth.changePassword(
            currentPassword: 'x', newPassword: 'n', confirmationPassword: 'n'),
        throwsA(isA<ApiException>()
            .having((e) => e.message, 'message', 'Senha incorreta')
            .having((e) => e.statusCode, 'status', 400)),
      );
      expect(t.auth.isAuthenticated.value, isTrue);
    });

    test('sendResetPasswordEmail: e-mail no caminho, sem token', () async {
      final t = await setup((_) => const ScriptedResponse(200, null));

      await t.auth.sendResetPasswordEmail('ana+teste@x.com');

      final req = t.adapter.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.toString(),
          'http://test/api/v1/auth/sendResetPasswordEmail/ana%2Bteste%40x.com');
    });

    test('resetPassword: corpo {email, passwordResetToken, newPassword}',
        () async {
      final t = await setup((_) => const ScriptedResponse(200, null));

      await t.auth.resetPassword(
          email: 'ana@x.com', code: '845120', newPassword: 'nova');

      final req = t.adapter.requests.single;
      expect(req.uri.toString(), 'http://test/api/v1/auth/resetPassword');
      expect(ScriptedAdapter.bodyOf(req), {
        'email': 'ana@x.com',
        'passwordResetToken': '845120',
        'newPassword': 'nova',
      });
    });

    test('resetPassword com 429 lança TooManyRequestsException', () async {
      final t = await setup((_) => const ScriptedResponse(429, {
            'error': 'TOO_MANY_ATTEMPTS',
            'message': 'Muitas tentativas',
            'retryAfterSeconds': 60,
          }));
      await expectLater(
        t.auth.resetPassword(email: 'a@x.com', code: '1', newPassword: 'n'),
        throwsA(isA<TooManyRequestsException>()
            .having((e) => e.retryAfterSeconds, 'retryAfterSeconds', 60)),
      );
    });

    test('resetPassword com 400 em texto puro expõe a mensagem', () async {
      final t = await setup(
          (_) => const ScriptedResponse(400, 'Token de redefinição inválido'));
      await expectLater(
        t.auth.resetPassword(email: 'a@x.com', code: '1', newPassword: 'n'),
        throwsA(isA<ApiException>().having(
            (e) => e.message, 'message', 'Token de redefinição inválido')),
      );
    });
  });
}
