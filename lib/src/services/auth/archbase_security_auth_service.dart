import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/exceptions/api_exception.dart';
import '../../core/exceptions/auth_exception.dart';
import '../api/archbase_auth_interceptor.dart';
import 'archbase_auth_service.dart';
import 'archbase_token_holder.dart';
import 'archbase_user.dart';

/// Rotas do archbase-security usadas pelo [ArchbaseSecurityAuthService], além das de login,
/// refresh e logout, que vêm de [ArchbaseConfig]. Somadas ao `baseUrl` como estas.
@immutable
class ArchbaseSecurityRoutes {
  const ArchbaseSecurityRoutes({
    this.mfaVerify = '/api/v1/auth/mfa/verify',
    this.tenants = '/api/v1/auth/tenants',
    this.sendResetPasswordEmail = '/api/v1/auth/sendResetPasswordEmail',
    this.resetPassword = '/api/v1/auth/resetPassword',
    this.changePassword = '/api/v1/user',
    this.oidcExchange = '/api/v1/auth/oidc/exchange',
    this.oidcLogout = '/api/v1/auth/oidc/logout',
  });

  /// `POST {challengeToken, code}`.
  final String mfaVerify;

  /// `GET ?email=` → `[{tenantId, nome, descricao}]`.
  final String tenants;

  /// `POST {rota}/{email}` (e-mail no caminho).
  final String sendResetPasswordEmail;

  /// `POST {email, passwordResetToken, newPassword}`.
  final String resetPassword;

  /// `PATCH {currentPassword, newPassword, confirmationPassword}`, autenticado.
  final String changePassword;

  /// `POST {token}` (archbase-security-oidc).
  final String oidcExchange;

  /// `POST` com o token do IdP no `Authorization` (archbase-security-oidc).
  final String oidcLogout;
}

/// Desafio do segundo fator: a senha conferiu e falta o código (TOTP ou de recuperação).
///
/// O [challengeToken] não é sessão: não vai para o armazenamento nem para o `Authorization`.
@immutable
class ArchbaseMfaChallenge {
  const ArchbaseMfaChallenge({required this.challengeToken, this.email});

  final String challengeToken;
  final String? email;
}

/// Tenant em que um e-mail pode entrar (`GET /api/v1/auth/tenants`).
@immutable
class ArchbaseTenantOption {
  const ArchbaseTenantOption({
    required this.tenantId,
    this.nome,
    this.descricao,
  });

  final String tenantId;
  final String? nome;
  final String? descricao;

  /// Rótulo para o seletor: o nome, ou o id na falta dele.
  String get label => (nome == null || nome!.isEmpty) ? tenantId : nome!;

  factory ArchbaseTenantOption.fromJson(Map<String, dynamic> json) {
    return ArchbaseTenantOption(
      tenantId: (json['tenantId'] ?? '').toString(),
      nome: json['nome']?.toString(),
      descricao: json['descricao']?.toString(),
    );
  }
}

/// O login precisa do segundo fator. Complete com
/// [ArchbaseSecurityAuthService.verifyMfa].
class MfaRequiredException extends AuthException {
  MfaRequiredException(this.challenge)
      : super('Informe o código de verificação');

  final ArchbaseMfaChallenge challenge;
}

/// O e-mail existe em mais de um tenant (`TENANT_SELECTION_REQUIRED`). Mostre [options] e repita
/// o login com `tenantId`.
class TenantSelectionRequiredException extends AuthException {
  TenantSelectionRequiredException(
    super.message, {
    required this.email,
    required this.options,
  });

  final String email;
  final List<ArchbaseTenantOption> options;
}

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
///
/// **MFA.** Se o usuário tem segundo fator, [login] lança [MfaRequiredException] e o desafio
/// fica em [pendingMfa]; [verifyMfa] completa a sessão.
///
/// **Tenant.** `tenantId` nas credenciais escolhe o tenant. Sem ele, e com o e-mail em mais de
/// um, [login] lança [TenantSelectionRequiredException] já com as opções de [fetchTenants].
///
/// **Senha.** [changePassword], [sendResetPasswordEmail] e [resetPassword] lançam
/// [ApiException] com a mensagem do backend ([TooManyRequestsException] em 429).
class ArchbaseSecurityAuthService<U extends ArchbaseUser>
    extends ArchbaseAuthService<U> {
  ArchbaseSecurityAuthService({
    required super.apiClient,
    required super.tokens,
    required super.userFromJson,
    this.routes = const ArchbaseSecurityRoutes(),
  });

  final ArchbaseSecurityRoutes routes;

  /// Desafio de MFA à espera do código; `null` fora desse passo.
  final ValueNotifier<ArchbaseMfaChallenge?> pendingMfa =
      ValueNotifier<ArchbaseMfaChallenge?>(null);

  Dio get _dio => apiClient.raw;

  @override
  Future<ArchbaseLoginResult<U>> performLogin(
    Map<String, dynamic> credentials,
  ) async {
    pendingMfa.value = null;
    final body = <String, dynamic>{...credentials};
    final username = body.remove('username');
    body['email'] ??= username;
    body.removeWhere((_, v) => v == null);
    final email = body['email']?.toString() ?? '';

    final Response<dynamic> response;
    try {
      response =
          await _dio.post<dynamic>(apiClient.config.loginEndpoint, data: body);
    } on DioException catch (e) {
      final api = apiErrorOf(e);
      if (api.code == 'TENANT_SELECTION_REQUIRED') {
        throw TenantSelectionRequiredException(
          api.message,
          email: email,
          options: await fetchTenants(email),
        );
      }
      throw authErrorOf(e);
    }

    final data = asJsonMap(response.data);
    if (data['mfa_required'] == true) {
      final challenge = ArchbaseMfaChallenge(
        challengeToken: (data['challenge_token'] ?? '').toString(),
        email: email.isEmpty ? null : email,
      );
      pendingMfa.value = challenge;
      throw MfaRequiredException(challenge);
    }
    return loginResultFrom(data);
  }

  // ---- MFA ---------------------------------------------------------------

  /// Segundo passo do login com MFA: `POST {challengeToken, code}`. Abre a sessão como [login].
  ///
  /// Código errado lança [InvalidCredentialsException] e mantém o desafio (o usuário tenta de
  /// novo); 429 lança [AccountLockedException]. O desafio vale poucos minutos no backend: vencido,
  /// a recusa também é 401 e o caminho é refazer o [login].
  Future<U> verifyMfa(String code, {ArchbaseMfaChallenge? challenge}) async {
    final current = challenge ?? pendingMfa.value;
    if (current == null) {
      throw AuthException('Nenhum desafio de MFA pendente');
    }
    final data = await authRequest(
      () => _dio.post<dynamic>(
        routes.mfaVerify,
        data: {'challengeToken': current.challengeToken, 'code': code},
      ),
    );
    final user = await establishSession(loginResultFrom(data));
    pendingMfa.value = null;
    return user;
  }

  /// Abandona o desafio de MFA pendente (ex.: o usuário voltou à tela de login).
  void cancelMfa() => pendingMfa.value = null;

  // ---- Tenant ------------------------------------------------------------

  /// Tenants em que [email] pode entrar. Endpoint anônimo e com limite próprio no backend
  /// (429 → [AccountLockedException]).
  Future<List<ArchbaseTenantOption>> fetchTenants(String email) async {
    try {
      final response = await _dio.get<dynamic>(
        routes.tenants,
        queryParameters: {'email': email},
      );
      final data = response.data;
      if (data is! List) return const [];
      return data
          .whereType<Map>()
          .map((e) => ArchbaseTenantOption.fromJson(e.cast<String, dynamic>()))
          .toList();
    } on DioException catch (e) {
      throw authErrorOf(e);
    }
  }

  // ---- Senha -------------------------------------------------------------

  /// Troca a senha do usuário logado (`PATCH /api/v1/user`). Senha atual errada, confirmação
  /// diferente ou senha fora da política voltam 400 e lançam [ApiException] com a mensagem.
  ///
  /// Com `archbase.security.password-change.revoke-sessions=true` no backend, a sessão atual é
  /// revogada: a próxima chamada recebe 401, o refresh falha e o usuário volta ao login.
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
    required String confirmationPassword,
  }) {
    return _call(
      () => _dio.patch<dynamic>(
        routes.changePassword,
        data: {
          'currentPassword': currentPassword,
          'newPassword': newPassword,
          'confirmationPassword': confirmationPassword,
        },
      ),
    );
  }

  /// Pede o e-mail com o código de redefinição de senha.
  Future<void> sendResetPasswordEmail(String email) {
    return _call(
      () => _dio.post<dynamic>(
        '${routes.sendResetPasswordEmail}/${Uri.encodeComponent(email)}',
      ),
    );
  }

  /// Redefine a senha com o [code] recebido por e-mail.
  Future<void> resetPassword({
    required String email,
    required String code,
    required String newPassword,
  }) {
    return _call(
      () => _dio.post<dynamic>(
        routes.resetPassword,
        data: {
          'email': email,
          'passwordResetToken': code,
          'newPassword': newPassword,
        },
      ),
    );
  }

  Future<void> _call(Future<Response<dynamic>> Function() call) async {
    try {
      await call();
    } on DioException catch (e) {
      throw apiErrorOf(e);
    }
  }

  @override
  Future<void> logout({bool callRemote = true}) async {
    pendingMfa.value = null;
    await super.logout(callRemote: callRemote);
  }

  @override
  Future<void> onDispose() async {
    pendingMfa.dispose();
    await super.onDispose();
  }

  @override
  Future<ArchbaseTokenSet> performRefresh(String refreshToken) async {
    try {
      final response = await _dio.post<dynamic>(
        apiClient.config.refreshEndpoint,
        data: {'token': refreshToken},
        options: Options(extra: const {'__isRefresh': true}),
      );
      return refreshedTokensFrom(response);
    } on DioException catch (e) {
      throw refreshErrorOf(e);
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

  /// Tokens da resposta de uma renovação. Um 200 sem `access_token` (ex.: a página de um portal
  /// de Wi-Fi) não é recusa do backend: lança [ApiException], e a sessão continua.
  @protected
  ArchbaseTokenSet refreshedTokensFrom(Response<dynamic> response) {
    final set = ArchbaseTokenSet.fromJson(asJsonMap(response.data));
    if (set.accessToken.isEmpty) {
      throw ApiException(
        message: 'Resposta de renovação sem access_token',
        statusCode: response.statusCode,
        responseData: response.data,
      );
    }
    return set;
  }

  /// Traduz a falha de uma renovação: [RefreshFailedException] se o backend a negou (a sessão
  /// cai), [ApiException] nos demais casos — rede, timeout, 429, 5xx (a sessão continua).
  @protected
  Exception refreshErrorOf(DioException error) {
    final api = apiErrorOf(error);
    return ArchbaseAuthInterceptor.isRefreshDenied(error)
        ? RefreshFailedException(api.message)
        : api;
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
