import 'package:archbase_flutter/archbase_flutter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/scripted_adapter.dart';
import '../helpers/secure_storage_mock.dart';

/// IdP falso: cada [signIn]/[refresh] devolve um access token numerado.
class _FakeIdp implements ArchbaseIdpTokenProvider {
  int signIns = 0;
  int refreshes = 0;
  bool canRefresh = true;
  Object? refreshError;

  @override
  Future<ArchbaseIdpTokens> signIn() async {
    signIns++;
    return ArchbaseIdpTokens(accessToken: 'idp-$signIns', idToken: 'id-tok');
  }

  @override
  Future<ArchbaseIdpTokens?> refresh() async {
    refreshes++;
    if (refreshError case final e?) throw e;
    if (!canRefresh) return null;
    return ArchbaseIdpTokens(accessToken: 'idp-r$refreshes', idToken: 'id-tok');
  }
}

/// Sessão local emitida pela troca: JWT com o tenant, sem refresh token.
Map<String, Object?> _session(String access) => {
      'access_token': access,
      'expires_in': DateTime.now()
          .add(const Duration(minutes: 15))
          .millisecondsSinceEpoch,
      'token_type': 'BEARER',
      'user': {'id': 'u-1', 'name': 'Ana', 'email': 'ana@x.com'},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockSecureStorage();
  });

  final acc1 = fakeJwt({'sub': 'ana', 'tenantId': 'filial-sp', 'n': 1});
  final acc2 = fakeJwt({'sub': 'ana', 'tenantId': 'filial-sp', 'n': 2});

  Future<
      ({
        ArchbaseOidcAuthService<SimpleArchbaseUser> auth,
        ScriptedAdapter adapter,
        ArchbaseTokenHolder tokens,
        _FakeIdp idp,
      })> setup(ScriptedResponse Function(RequestOptions o) responder) async {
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
    final idp = _FakeIdp();
    final auth = ArchbaseOidcAuthService<SimpleArchbaseUser>(
      apiClient: api,
      tokens: tokens,
      userFromJson: SimpleArchbaseUser.fromJson,
      idp: idp,
    );
    await auth.init();
    return (auth: auth, adapter: adapter, tokens: tokens, idp: idp);
  }

  ScriptedResponse backend(RequestOptions o) {
    if (o.path.endsWith('/auth/oidc/exchange')) {
      final token = ScriptedAdapter.bodyOf(o)['token'];
      return ScriptedResponse(200, _session(token == 'idp-1' ? acc1 : acc2));
    }
    if (o.path.endsWith('/auth/oidc/logout')) {
      return const ScriptedResponse(200, {
        'revoked': true,
        'end_session_endpoint': 'https://idp.example.com/logout',
      });
    }
    if (o.path.endsWith('/auth/logout')) {
      return const ScriptedResponse(200, null);
    }
    return o.headers['Authorization'] == 'Bearer $acc2'
        ? const ScriptedResponse(200, {'ok': true})
        : const ScriptedResponse(401, {'code': 'TOKEN_EXPIRED'});
  }

  test('login: signIn no IdP e POST /oidc/exchange com {token}', () async {
    final t = await setup(backend);

    final user = await t.auth.loginWithIdp(tenantId: 'filial-sp');

    final req = t.adapter.requests.single;
    expect(req.uri.toString(), 'http://test/api/v1/auth/oidc/exchange');
    expect(ScriptedAdapter.bodyOf(req), {'token': 'idp-1'});
    expect(req.headers['Authorization'], isNull);
    expect(req.headers['X-TENANT-ID'], 'filial-sp');
    expect(user.displayName, 'Ana');
    expect(await t.tokens.readAccessToken(), acc1);
    expect(t.idp.signIns, 1);
  });

  test('sessão trocada não herda refresh token de sessão anterior', () async {
    final t = await setup(backend);
    await t.tokens.save(ArchbaseTokenSet(
      accessToken: 'velho',
      refreshToken: 'refresh-velho',
    ));

    await t.auth.login({'idpToken': 'idp-1'});

    expect(await t.tokens.readRefreshToken(), isNull);
    expect(t.idp.signIns, 0);
  });

  test('401: renova no IdP, troca de novo e repete a chamada', () async {
    final t = await setup(backend);
    await t.auth.loginWithIdp();

    final resp = await t.auth.apiClient.raw.get<dynamic>('/api/v1/pedidos');

    expect(resp.statusCode, 200);
    expect(t.idp.refreshes, 1);
    final exchange =
        t.adapter.requests.where((r) => r.path.endsWith('/oidc/exchange')).last;
    expect(ScriptedAdapter.bodyOf(exchange), {'token': 'idp-r1'});
    expect(exchange.headers['X-TENANT-ID'], 'filial-sp');
    expect(await t.tokens.readAccessToken(), acc2);
    expect(t.auth.isAuthenticated.value, isTrue);
  });

  test('IdP sem renovação: a sessão cai', () async {
    final t = await setup(backend);
    await t.auth.loginWithIdp();
    t.idp.canRefresh = false;

    await t.auth.apiClient.raw
        .get<dynamic>('/api/v1/pedidos')
        .then((_) {}, onError: (_) {});

    expect(t.auth.isAuthenticated.value, isFalse);
    expect(await t.tokens.readAccessToken(), isNull);
  });

  test('IdP fora do ar na renovação: a sessão continua', () async {
    final t = await setup(backend);
    await t.auth.loginWithIdp();
    t.idp.refreshError = Exception('sem rede');

    await t.auth.apiClient.raw
        .get<dynamic>('/api/v1/pedidos')
        .then((_) {}, onError: (_) {});

    expect(t.auth.isAuthenticated.value, isTrue);
    expect(await t.tokens.readAccessToken(), acc1);
  });

  for (final (status, continua) in [(401, false), (503, true)]) {
    test('troca na renovação com $status: sessão ${continua ? 'fica' : 'cai'}',
        () async {
      var trocas = 0;
      final t = await setup((o) =>
          o.path.endsWith('/auth/oidc/exchange') && ++trocas > 1
              ? ScriptedResponse(status)
              : backend(o));
      await t.auth.loginWithIdp();

      await t.auth.apiClient.raw
          .get<dynamic>('/api/v1/pedidos')
          .then((_) {}, onError: (_) {});

      expect(t.auth.isAuthenticated.value, continua);
    });
  }

  test(
      'logoutWithIdp: logout do core, /oidc/logout com o token do IdP e end_session',
      () async {
    final t = await setup(backend);
    await t.auth.loginWithIdp();

    final result = await t.auth.logoutWithIdp();

    final core =
        t.adapter.requests.singleWhere((r) => r.path == '/api/v1/auth/logout');
    expect(core.headers['Authorization'], 'Bearer $acc1');
    final oidc = t.adapter.requests
        .singleWhere((r) => r.path.endsWith('/auth/oidc/logout'));
    expect(oidc.headers['Authorization'], 'Bearer idp-1');
    expect(oidc.headers['X-TENANT-ID'], 'filial-sp');
    expect(
        result.endSessionEndpoint, Uri.parse('https://idp.example.com/logout'));
    expect(result.idToken, 'id-tok');
    expect(t.auth.isAuthenticated.value, isFalse);
  });
}
