import 'package:dio/dio.dart';

import '../../core/exceptions/api_exception.dart';
import '../../core/exceptions/auth_exception.dart';
import 'archbase_auth_service.dart';
import 'archbase_token_holder.dart';
import 'archbase_user.dart';

/// [ArchbaseAuthService] pronto para o archbase-security 4.x.
///
/// - **login**: `POST` [ArchbaseConfig.loginEndpoint] (`/api/v1/auth/login`) com
///   `{email, password, tenantId?, context?, contextData?}`. As credenciais aceitam `username` no
///   lugar de `email`;
/// - **refresh**: `POST` [ArchbaseConfig.refreshEndpoint] (`/api/v1/auth/refresh-token`) com
///   `{token}`; o backend gira o par e devolve refresh novo;
/// - **logout**: o padrão de [ArchbaseAuthService.performRemoteLogout]
///   (`POST /api/v1/auth/logout`).
///
/// A resposta (`access_token`, `refresh_token`, `expires_in` em epoch-ms, `user`) é lida por
/// [ArchbaseTokenSet.fromJson] e [userFromJson]. Recusas viram exceções tipadas:
/// 401 → [InvalidCredentialsException], 429 → [AccountLockedException],
/// `CREDENTIALS_EXPIRED` → [CredentialsExpiredException]; o resto, [AuthException] com a
/// [ApiException] em `cause`.
class ArchbaseSecurityAuthService<U extends ArchbaseUser>
    extends ArchbaseAuthService<U> {
  ArchbaseSecurityAuthService({
    required super.apiClient,
    required super.tokens,
    required super.userFromJson,
  });

  Dio get _dio => apiClient.raw;

  @override
  Future<ArchbaseLoginResult<U>> performLogin(
    Map<String, dynamic> credentials,
  ) async {
    final body = <String, dynamic>{...credentials};
    final username = body.remove('username');
    body['email'] ??= username;
    final data = await authRequest(
      () => _dio.post<dynamic>(apiClient.config.loginEndpoint, data: body),
    );
    return loginResultFrom(data);
  }

  @override
  Future<ArchbaseTokenSet> performRefresh(String refreshToken) async {
    try {
      final response = await _dio.post<dynamic>(
        apiClient.config.refreshEndpoint,
        data: {'token': refreshToken},
        options: Options(extra: const {'__isRefresh': true}),
      );
      final tokens = ArchbaseTokenSet.fromJson(asJsonMap(response.data));
      if (tokens.accessToken.isEmpty) {
        throw RefreshFailedException('Resposta de refresh sem access_token');
      }
      return tokens;
    } on DioException catch (e) {
      throw RefreshFailedException(apiErrorOf(e).message);
    }
  }

  // ---- Apoio às subclasses -----------------------------------------------

  /// Monta o resultado de login a partir da `AuthenticationResponse` do backend.
  ArchbaseLoginResult<U> loginResultFrom(Map<String, dynamic> data) {
    final tokens = ArchbaseTokenSet.fromJson(data);
    final user = data['user'];
    if (tokens.accessToken.isEmpty || user is! Map) {
      throw AuthException('Resposta de login sem access_token ou user');
    }
    return ArchbaseLoginResult<U>(
      tokens: tokens,
      user: userFromJson(user.cast<String, dynamic>()),
    );
  }

  /// Executa uma chamada de autenticação e devolve o corpo, traduzindo a recusa em exceção de
  /// auth (ver [authErrorOf]).
  Future<Map<String, dynamic>> authRequest(
    Future<Response<dynamic>> Function() call,
  ) async {
    try {
      final response = await call();
      return asJsonMap(response.data);
    } on DioException catch (e) {
      throw authErrorOf(e);
    }
  }

  /// Traduz a recusa de um endpoint de autenticação.
  AuthException authErrorOf(DioException error) {
    final api = apiErrorOf(error);
    if (api is TooManyRequestsException) {
      return AccountLockedException(
        DateTime.now().add(api.retryAfter ?? Duration.zero),
        message: api.message,
      );
    }
    if (api.code == 'CREDENTIALS_EXPIRED') {
      final data = api.responseData;
      return CredentialsExpiredException(
        api.message,
        data is Map ? data['email']?.toString() : null,
      );
    }
    if (api.statusCode == 401) {
      return InvalidCredentialsException(api.message);
    }
    return AuthException(api.message, cause: api);
  }

  /// A [ApiException] que o `ArchbaseErrorInterceptor` pôs no erro do Dio.
  static ApiException apiErrorOf(DioException error) {
    final api = error.error;
    if (api is ApiException) return api;
    return ApiException(
      message: error.message ?? 'Falha na requisição',
      statusCode: error.response?.statusCode,
      responseData: error.response?.data,
      cause: error,
      stackTrace: error.stackTrace,
    );
  }

  static Map<String, dynamic> asJsonMap(Object? data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return data.cast<String, dynamic>();
    return const {};
  }
}
