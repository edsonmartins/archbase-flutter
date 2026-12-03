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
}
