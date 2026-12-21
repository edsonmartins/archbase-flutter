import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/archbase_storage_keys.dart';
import '../../core/exceptions/api_exception.dart';
import '../../core/exceptions/auth_exception.dart';
import '../storage/archbase_storage_service.dart';

/// Função que tenta renovar o token chamando o endpoint de refresh.
/// Deve devolver o novo `accessToken` ou lançar em caso de falha.
///
/// O erro diz se a sessão acabou: só a recusa ([ArchbaseAuthInterceptor.isRefreshDenied]) chama
/// [OnAuthFailure]. Quem traduz o erro do backend lança [RefreshFailedException] quando a
/// renovação foi negada, e deixa passar os demais (rede, timeout, 5xx).
typedef RefreshTokenCallback = Future<String> Function();

/// Função opcional disparada quando o refresh é **negado** (logout), uma vez por renovação.
typedef OnAuthFailure = Future<void> Function();

/// Fim de uma renovação: o token novo, ou `null` e se o servidor a negou.
typedef _RefreshOutcome = ({String? token, bool denied});

/// Anexa o `Bearer` token e o `X-TENANT-ID`, e tenta refresh automático em 401.
///
/// **Tenant.** O `X-TENANT-ID` sai do claim `tenantId` do access token (o tenant em que o usuário
/// entrou); sem token, ou com token sem o claim, vale o [tenantId] da configuração. O backend
/// Archbase recusa com 403 o header que diverge do tenant do token, então mandar o tenant fixo
/// quebrava quem entrava em outro tenant pelo `tenantId` do login. Um `X-TENANT-ID` posto na
/// própria requisição prevalece.
///
/// **403.** Os de autorização ([authorizationErrorCodes]) propagam sem refresh. Os demais ainda
/// ganham uma tentativa de refresh e repetição, para backends que respondem 403 a token revogado.
/// Só a **recusa do refresh** chama [onAuthFailure] (ver [isRefreshDenied]). Se a rede caiu no
/// meio da renovação, ou se a repetição falhar, o erro propaga e a sessão continua.
class ArchbaseAuthInterceptor extends Interceptor {
  ArchbaseAuthInterceptor({
    required this.storage,
    required this.refresh,
    required this.publicPaths,
    this.onAuthFailure,
    this.tenantId,
    this.authorizationScheme = 'Bearer',
    this.deviceIdProvider,
    this.appVersionProvider,
    this.platformProvider,
    this.retryAdapter,
  });

  final ArchbaseStorageService storage;
  final RefreshTokenCallback refresh;
  final OnAuthFailure? onAuthFailure;
  final List<String> publicPaths;
  final String? tenantId;

  /// `'Bearer'` → `Authorization: Bearer <token>`; vazio → só o token.
  final String authorizationScheme;

  String _authorization(String token) =>
      authorizationScheme.isEmpty ? token : '$authorizationScheme $token';

  final FutureOr<String?> Function()? deviceIdProvider;
  final FutureOr<String?> Function()? appVersionProvider;
  final FutureOr<String?> Function()? platformProvider;

  /// Adapter usado na repetição depois do refresh. O [ArchbaseApiClient] passa o do próprio
  /// cliente, para a repetição sair pelo mesmo transporte; sem ele, vale o padrão do Dio.
  final HttpClientAdapter? retryAdapter;

  /// Códigos de 403 que são falta de permissão, não de sessão: refresh não muda o resultado.
  static const Set<String> authorizationErrorCodes = {
    'ACCESS_DENIED',
    'COMPANY_NOT_ALLOWED',
    'TENANT_MISMATCH',
    'TENANT_REQUIRED',
  };

  /// Chave de `extra` que preserva o `Authorization` posto na própria requisição.
  static const String keepAuthorizationExtra = '__keepAuthorization';

  static const String _tenantHeader = 'X-TENANT-ID';
  static const String _tenantAutoExtra = '__tenantAuto';

  // Garante que múltiplos 401 paralelos resultem em UM único refresh.
  Future<_RefreshOutcome>? _refreshing;

  bool _isPublic(String path) {
    return publicPaths.any((p) => path.contains(p));
  }

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    String? token;
    if (!_isPublic(options.path)) {
      token = await storage.readSecure(ArchbaseStorageKeys.accessToken);
      // `extra['__keepAuthorization'] = true`: a requisição já traz a credencial que quer usar
      // (ex.: o token do IdP no logout OIDC) e ela não é trocada pela da sessão.
      final keep = options.extra[keepAuthorizationExtra] == true &&
          options.headers.containsKey('Authorization');
      if (!keep && token != null && token.isNotEmpty) {
        options.headers['Authorization'] = _authorization(token);
      }
    }
    if (!options.headers.containsKey(_tenantHeader)) {
      final tenant = tenantOfToken(token) ?? tenantId;
      if (tenant != null) {
        options.headers[_tenantHeader] = tenant;
        options.extra[_tenantAutoExtra] = true;
      }
    }
    final deviceId = await _maybe(deviceIdProvider);
    if (deviceId != null) options.headers['X-Device-Id'] = deviceId;
    final appVersion = await _maybe(appVersionProvider);
    if (appVersion != null) options.headers['X-App-Version'] = appVersion;
    final platform = await _maybe(platformProvider);
    if (platform != null) options.headers['X-Platform'] = platform;

    handler.next(options);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    // 401 (não autenticado) e 403 sem código de autorização (backends que respondem 403 a token
    // revogado): UMA tentativa de refresh+retry, protegida por `__retried` contra loop. 403 com
    // código de autorização (ACCESS_DENIED etc.) propaga direto — refresh não dá permissão.
    final code = err.response?.statusCode;
    final isAuthError = code == 401 || code == 403;
    final isRefreshCall = err.requestOptions.extra['__isRefresh'] == true;
    final hasRetried = err.requestOptions.extra['__retried'] == true;
    // `extra['__noAuthRetry'] = true` (ex.: chamada de logout) desliga refresh/logout automático.
    final noAuthRetry = err.requestOptions.extra['__noAuthRetry'] == true;

    if (!isAuthError ||
        isRefreshCall ||
        hasRetried ||
        noAuthRetry ||
        _isPublic(err.requestOptions.path) ||
        (code == 403 && _isAuthorizationDenial(err.response?.data))) {
      handler.next(err);
      return;
    }

    final startedRefresh = _refreshing == null;
    final outcome = await _coordinatedRefresh();
    final newToken = outcome.token;
    if (newToken == null) {
      try {
        // Só a recusa encerra a sessão, e quem avisa é a chamada que começou a renovação: as
        // outras da mesma rajada só propagam o próprio erro.
        if (outcome.denied && startedRefresh) await onAuthFailure?.call();
      } finally {
        handler.next(err);
      }
      return;
    }

    final retryRequest = err.requestOptions.copyWith();
    retryRequest.headers['Authorization'] = _authorization(newToken);
    if (retryRequest.extra[_tenantAutoExtra] == true) {
      final tenant = tenantOfToken(newToken) ?? tenantId;
      if (tenant != null) retryRequest.headers[_tenantHeader] = tenant;
    }
    retryRequest.extra = {...retryRequest.extra, '__retried': true};

    final dio = Dio(BaseOptions(baseUrl: retryRequest.baseUrl));
    if (retryAdapter != null) dio.httpClientAdapter = retryAdapter!;
    try {
      handler.resolve(await dio.fetch(retryRequest));
    } on DioException catch (retryError) {
      // A sessão foi renovada; o erro é da própria chamada (ex.: 403 de permissão). Propaga.
      handler.next(retryError);
    }
  }

  static bool _isAuthorizationDenial(Object? data) {
    Object? body = data;
    if (body is String && body.isNotEmpty) {
      try {
        body = jsonDecode(body);
      } catch (_) {
        return false;
      }
    }
    if (body is! Map) return false;
    final code = body['code'] ?? body['error'];
    return code is String && authorizationErrorCodes.contains(code);
  }

  /// Tenant do claim `tenantId` de um JWT, ou `null` se o token não for JWT ou não tiver o claim.
  /// Só lê o payload: a assinatura é conferida pelo backend.
  static String? tenantOfToken(String? token) {
    if (token == null) return null;
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      final tenant = payload is Map ? payload['tenantId'] : null;
      return tenant is String && tenant.isNotEmpty ? tenant : null;
    } catch (_) {
      return null;
    }
  }

  /// `true` se [error], lançado pelo refresh, é o servidor **negando** a renovação: uma
  /// [AuthException] (ex.: [RefreshFailedException]) ou uma resposta 400, 401 ou 403.
  ///
  /// Rede, timeout, 429, 5xx e qualquer outro erro não dizem nada sobre a sessão: ela continua, e
  /// o próximo 401 tenta renovar de novo.
  static bool isRefreshDenied(Object error) {
    // 429: o backend pediu para esperar, não recusou a sessão.
    if (error is AccountLockedException) return false;
    if (error is AuthException) return true;
    final status = switch (error) {
      DioException() => error.response?.statusCode,
      ApiException() => error.statusCode,
      _ => null,
    };
    return status == 400 || status == 401 || status == 403;
  }

  /// O `Future` compartilhado **nunca termina em erro**. O Dio 5.10.0 roda o interceptor de cada
  /// chamada numa zona de erro própria, e o erro de um `Future` não atravessa zonas: só a chamada
  /// que começou a renovação o recebia, e as outras esperavam para sempre.
  Future<_RefreshOutcome> _coordinatedRefresh() {
    return _refreshing ??= _runRefresh().whenComplete(() {
      _refreshing = null;
    });
  }

  Future<_RefreshOutcome> _runRefresh() async {
    try {
      return (token: await refresh(), denied: false);
    } catch (e) {
      return (token: null, denied: isRefreshDenied(e));
    }
  }

  Future<String?> _maybe(FutureOr<String?> Function()? provider) async {
    if (provider == null) return null;
    try {
      return await provider();
    } catch (_) {
      return null;
    }
  }
}
