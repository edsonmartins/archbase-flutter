import 'dart:convert';
import 'dart:typed_data';

import 'package:archbase_flutter/archbase_flutter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/secure_storage_mock.dart';

/// Resposta programada: status e corpo, decididos a partir da requisição.
typedef _Responder = (int, Object?) Function(RequestOptions options);

/// Adapter que registra cada requisição e responde com [responder].
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.responder);

  final _Responder responder;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final (status, body) = responder(options);
    return ResponseBody.fromString(
      body == null ? '' : jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// JWT sem assinatura válida: o cliente só lê o payload.
String _jwt(Map<String, Object?> claims) {
  String part(Map<String, Object?> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part(claims)}.assinatura';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ArchbaseStorageService storage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    mockSecureStorage();
    storage = ArchbaseStorageService();
    await storage.init();
  });

  ({Dio dio, _ScriptedAdapter adapter, List<String> events}) build(
    _Responder responder, {
    String? tenantId,
    Future<String> Function()? refresh,
  }) {
    final events = <String>[];
    final adapter = _ScriptedAdapter(responder);
    final dio = Dio(BaseOptions(baseUrl: 'http://test/'))
      ..httpClientAdapter = adapter;
    dio.interceptors.add(
      ArchbaseAuthInterceptor(
        storage: storage,
        publicPaths: const ['/auth/login'],
        tenantId: tenantId,
        refresh: refresh ??
            () async {
              events.add('refresh');
              const novo = 'token-novo';
              await storage.writeSecure(ArchbaseStorageKeys.accessToken, novo);
              return novo;
            },
        onAuthFailure: () async => events.add('logout'),
        retryAdapter: adapter,
      ),
    );
    return (dio: dio, adapter: adapter, events: events);
  }

  group('403 de autorização não desloga', () {
    test('ACCESS_DENIED: propaga o 403, sem refresh e sem logout', () async {
      await storage.writeSecure(ArchbaseStorageKeys.accessToken, 'token');
      final t = build((_) => (
            403,
            {'code': 'ACCESS_DENIED', 'message': 'Acesso negado'},
          ));

      final erro = await t.dio.get('/api/v1/pedidos').then<DioException?>(
          (_) => null,
          onError: (Object e) => e as DioException);

      expect(erro?.response?.statusCode, 403);
      expect(t.events, isEmpty);
      expect(t.adapter.requests, hasLength(1));
    });

    test('COMPANY_NOT_ALLOWED e TENANT_MISMATCH: sem refresh e sem logout',
        () async {
      await storage.writeSecure(ArchbaseStorageKeys.accessToken, 'token');
      for (final code in ['COMPANY_NOT_ALLOWED', 'TENANT_MISMATCH']) {
        final t = build((_) => (403, {'code': code, 'message': code}));
        await t.dio.get('/api/v1/pedidos').then((_) {}, onError: (_) {});
        expect(t.events, isEmpty, reason: code);
      }
    });

    test(
        '403 sem código: refresh funciona, retry volta 403 → propaga sem logout',
        () async {
      await storage.writeSecure(ArchbaseStorageKeys.accessToken, 'token');
      final t = build((_) => (403, {'status': 403, 'error': 'Forbidden'}));

      final erro = await t.dio.get('/api/v1/pedidos').then<DioException?>(
          (_) => null,
          onError: (Object e) => e as DioException);

      expect(erro?.response?.statusCode, 403);
      expect(t.events, ['refresh']);
      expect(t.adapter.requests, hasLength(2));
    });

    test('401 com refresh que falha: desloga', () async {
      await storage.writeSecure(ArchbaseStorageKeys.accessToken, 'token');
      final events = <String>[];
      final adapter = _ScriptedAdapter((_) => (401, null));
      final dio = Dio(BaseOptions(baseUrl: 'http://test/'))
        ..httpClientAdapter = adapter
        ..interceptors.add(ArchbaseAuthInterceptor(
          storage: storage,
          publicPaths: const [],
          refresh: () async => throw RefreshFailedException('refresh recusado'),
          onAuthFailure: () async => events.add('logout'),
        ));

      await dio.get('/api/v1/pedidos').then((_) {}, onError: (_) {});

      expect(events, ['logout']);
    });

    test('401 com refresh ok: repete com o token novo e devolve a resposta',
        () async {
      await storage.writeSecure(ArchbaseStorageKeys.accessToken, 'token');
      final t = build((o) => o.headers['Authorization'] == 'Bearer token-novo'
          ? (200, {'ok': true})
          : (401, null));

      final resp = await t.dio.get('/api/v1/pedidos');

      expect(resp.statusCode, 200);
      expect(t.events, ['refresh']);
    });
  });

  group('refresh que falha com chamadas em paralelo', () {
    /// Cinco chamadas juntas, todas 401. Devolve o status com que cada uma terminou.
    Future<List<int?>> cincoJuntas(Dio dio) => Future.wait([
          for (var i = 0; i < 5; i++)
            dio.get<dynamic>('/api/v1/item/$i').then<int?>(
                  (r) => r.statusCode,
                  onError: (Object e) =>
                      (e as DioException).response?.statusCode,
                ),
        ]).timeout(const Duration(seconds: 5));

    setUp(() => storage.writeSecure(ArchbaseStorageKeys.accessToken, 'token'));

    test('negado: todas terminam com o próprio 401, um refresh e um logout',
        () async {
      var refreshes = 0;
      final t = build((_) => (401, null), refresh: () async {
        refreshes++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        throw RefreshFailedException();
      });

      expect(await cincoJuntas(t.dio), List.filled(5, 401));
      expect(refreshes, 1);
      expect(t.events, ['logout']);
    });

    test('rede caiu no refresh: todas terminam e a sessão continua', () async {
      final t = build((_) => (401, null), refresh: () async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        throw DioException.connectionError(
            requestOptions: RequestOptions(), reason: 'sem rede');
      });

      expect(await cincoJuntas(t.dio), List.filled(5, 401));
      expect(t.events, isEmpty);
    });

    test('callback que lança de forma síncrona não trava as seguintes',
        () async {
      var refreshes = 0;
      final t = build((_) => (401, null), refresh: () {
        refreshes++;
        throw StateError('sem refresh');
      });

      expect(await cincoJuntas(t.dio), List.filled(5, 401));
      final antes = refreshes;
      expect(await cincoJuntas(t.dio), List.filled(5, 401));
      expect(refreshes, greaterThan(antes), reason: 'tenta de novo depois');
      expect(t.events, isEmpty);
    });

    test('refresh ok: um só, e todas repetem com o token novo', () async {
      var refreshes = 0;
      final t = build(
          (o) => o.headers['Authorization'] == 'Bearer token-novo'
              ? (200, {'ok': true})
              : (401, null), refresh: () async {
        refreshes++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return 'token-novo';
      });

      expect(await cincoJuntas(t.dio), List.filled(5, 200));
      expect(refreshes, 1);
      expect(t.events, isEmpty);
    });
  });

  test('isRefreshDenied: só a recusa do servidor', () {
    DioException http(int status) => DioException.badResponse(
          statusCode: status,
          requestOptions: RequestOptions(),
          response:
              Response(requestOptions: RequestOptions(), statusCode: status),
        );
    ApiException api(int? status) =>
        ApiException(message: 'x', statusCode: status);

    for (final e in <Object>[
      RefreshFailedException(),
      TokenExpiredException(),
      http(400),
      http(401),
      http(403),
      api(401),
    ]) {
      expect(ArchbaseAuthInterceptor.isRefreshDenied(e), isTrue, reason: '$e');
    }
    for (final e in <Object>[
      http(429),
      http(500),
      http(503),
      api(null),
      api(502),
      AccountLockedException(DateTime.now()),
      NetworkException('sem rede'),
      Exception('qualquer'),
      StateError('sem refresh'),
    ]) {
      expect(ArchbaseAuthInterceptor.isRefreshDenied(e), isFalse, reason: '$e');
    }
  });

  group('X-TENANT-ID segue o tenant do token', () {
    test('usa o claim tenantId do access token, não o tenant da configuração',
        () async {
      await storage.writeSecure(ArchbaseStorageKeys.accessToken,
          _jwt({'sub': 'ana', 'tenantId': 'filial-sp'}));
      final t = build((_) => (200, {}), tenantId: 'archbase');

      await t.dio.get('/api/v1/pedidos');

      expect(t.adapter.requests.single.headers['X-TENANT-ID'], 'filial-sp');
    });

    test('sem token (login) usa o tenant da configuração', () async {
      final t = build((_) => (200, {}), tenantId: 'archbase');

      await t.dio.post('/api/v1/auth/login');

      expect(t.adapter.requests.single.headers['X-TENANT-ID'], 'archbase');
    });

    test('token sem o claim (opaco ou legado) usa o tenant da configuração',
        () async {
      await storage.writeSecure(ArchbaseStorageKeys.accessToken, 'opaco');
      final t = build((_) => (200, {}), tenantId: 'archbase');

      await t.dio.get('/api/v1/pedidos');

      expect(t.adapter.requests.single.headers['X-TENANT-ID'], 'archbase');
    });

    test('header explícito na requisição prevalece', () async {
      await storage.writeSecure(
          ArchbaseStorageKeys.accessToken, _jwt({'tenantId': 'filial-sp'}));
      final t = build((_) => (200, {}), tenantId: 'archbase');

      await t.dio.get('/api/v1/pedidos',
          options: Options(headers: {'X-TENANT-ID': 'outro'}));

      expect(t.adapter.requests.single.headers['X-TENANT-ID'], 'outro');
    });

    test('retry depois do refresh usa o tenant do token novo', () async {
      await storage.writeSecure(
          ArchbaseStorageKeys.accessToken, _jwt({'tenantId': 'antigo'}));
      final novo = _jwt({'tenantId': 'filial-rj'});
      final t = build(
        (o) => o.headers['Authorization'] == 'Bearer $novo'
            ? (200, {})
            : (401, null),
        tenantId: 'archbase',
        refresh: () async {
          await storage.writeSecure(ArchbaseStorageKeys.accessToken, novo);
          return novo;
        },
      );

      await t.dio.get('/api/v1/pedidos');

      expect(t.adapter.requests.last.headers['X-TENANT-ID'], 'filial-rj');
    });
  });

  test('extra __keepAuthorization preserva o Authorization da requisição',
      () async {
    await storage.writeSecure(ArchbaseStorageKeys.accessToken, 'sessao');
    final t = build((_) => (200, {}));

    await t.dio.post('/api/v1/auth/oidc/logout',
        options: Options(
          headers: {'Authorization': 'Bearer idp'},
          extra: {ArchbaseAuthInterceptor.keepAuthorizationExtra: true},
        ));
    await t.dio.get('/api/v1/pedidos',
        options: Options(headers: {'Authorization': 'Bearer outro'}));

    expect(t.adapter.requests.first.headers['Authorization'], 'Bearer idp');
    expect(t.adapter.requests.last.headers['Authorization'], 'Bearer sessao',
        reason: 'sem o extra, vale o token da sessão como antes');
  });
}
