import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/exceptions/auth_exception.dart';
import '../api/archbase_auth_interceptor.dart';
import 'archbase_auth_service.dart';
import 'archbase_security_auth_service.dart';
import 'archbase_token_holder.dart';
import 'archbase_user.dart';

/// Tokens que o app obteve do IdP externo (ArchGuard, Keycloak, Entra ID, Auth0, Okta).
@immutable
class ArchbaseIdpTokens {
  const ArchbaseIdpTokens({
    required this.accessToken,
    this.idToken,
    this.expiresAt,
  });

  /// Access token do IdP: é ele que o backend valida e troca por sessão local.
  final String accessToken;

  /// `id_token`, guardado para o `id_token_hint` do logout no IdP.
  final String? idToken;
  final DateTime? expiresAt;
}

/// Ponte entre a biblioteca e o fluxo OIDC do app (Authorization Code + PKCE).
///
/// A biblioteca não traz cliente OIDC: o app implementa com o pacote que escolher (ex.:
/// `flutter_appauth`) e devolve os tokens do IdP. Ver o README.
abstract class ArchbaseIdpTokenProvider {
  /// Login interativo no IdP (abre o navegador). Lança se o usuário cancelar ou o IdP recusar.
  Future<ArchbaseIdpTokens> signIn();

  /// Access token do IdP válido **sem interação** — o guardado, se ainda vale, ou um renovado
  /// com o refresh token do IdP. `null` quando não dá: a sessão do Archbase cai e o app pede
  /// [signIn] de novo.
  Future<ArchbaseIdpTokens?> refresh();
}

/// Resultado de [ArchbaseOidcAuthService.logoutWithIdp].
@immutable
class ArchbaseOidcLogoutResult {
  const ArchbaseOidcLogoutResult({this.endSessionEndpoint, this.idToken});

  /// `end_session_endpoint` configurado no backend, para o app encerrar a sessão no IdP
  /// (OIDC RP-Initiated Logout). `null` se o backend não tem um ou a chamada falhou.
  final Uri? endSessionEndpoint;

  /// O `id_token` da sessão, para o `id_token_hint`.
  final String? idToken;
}

/// Sessão do Archbase a partir de um IdP externo (archbase-security-oidc, `exchange.enabled`).
///
/// - **login**: [ArchbaseIdpTokenProvider.signIn] (ou `{'idpToken': ...}` nas credenciais) e
///   `POST /api/v1/auth/oidc/exchange` com `{token}`. O backend devolve uma sessão local curta
///   **sem refresh token**;
/// - **renovação**: no 401, o interceptor chama [refreshSession], que pede um token novo ao IdP
///   ([ArchbaseIdpTokenProvider.refresh]) e troca de novo. É o IdP quem decide se a pessoa ainda
///   tem acesso;
/// - **logout**: o do core (`POST /api/v1/auth/logout`, revoga a sessão local) e
///   `POST /api/v1/auth/oidc/logout` com o token do IdP, que o revoga nesta aplicação e devolve o
///   `end_session_endpoint` — ver [logoutWithIdp].
///
/// O tenant sai do token do IdP; sem o claim lá, passe `tenantId` em [loginWithIdp] (vai no
/// `X-TENANT-ID`). Na renovação, vale o tenant da sessão atual.
class ArchbaseOidcAuthService<U extends ArchbaseUser>
    extends ArchbaseSecurityAuthService<U> {
  ArchbaseOidcAuthService({
    required super.apiClient,
    required super.tokens,
    required super.userFromJson,
    required this.idp,
    super.routes,
  });

  final ArchbaseIdpTokenProvider idp;

  ArchbaseIdpTokens? _idpTokens;
  Uri? _endSession;

  Dio get _dio => apiClient.raw;

  /// Abre o login no IdP e troca o token por sessão do Archbase.
  Future<U> loginWithIdp({String? tenantId}) =>
      login({if (tenantId != null) 'tenantId': tenantId});

  @override
  Future<ArchbaseLoginResult<U>> performLogin(
    Map<String, dynamic> credentials,
  ) async {
    final given = credentials['idpToken'];
    final idpTokens = given is String && given.isNotEmpty
        ? ArchbaseIdpTokens(
            accessToken: given,
            idToken: credentials['idToken']?.toString(),
          )
        : await idp.signIn();
    final data = await authRequest(
      () => _exchange(idpTokens, credentials['tenantId']?.toString()),
    );
    final result = loginResultFrom(data);
    _idpTokens = idpTokens;
    return result;
  }

  /// Sessão trocada não tem refresh token: limpa o de uma sessão anterior, para não ficar um
  /// refresh velho guardado ([ArchbaseTokenHolder.save] mantém o anterior quando vem `null`).
  @override
  Future<U> establishSession(ArchbaseLoginResult<U> result) async {
    await tokens.clear();
    return super.establishSession(result);
  }

  @override
  Future<ArchbaseTokenSet> refreshSession() async {
    final ArchbaseIdpTokens? fresh;
    try {
      fresh = await idp.refresh();
    } catch (e) {
      throw RefreshFailedException('O IdP não renovou o token: $e');
    }
    if (fresh == null) {
      throw RefreshFailedException('O IdP não renovou o token');
    }
    final tenant =
        ArchbaseAuthInterceptor.tenantOfToken(await tokens.readAccessToken());
    try {
      final response = await _exchange(fresh, tenant, isRefresh: true);
      final set = ArchbaseTokenSet.fromJson(
        ArchbaseSecurityAuthService.asJsonMap(response.data),
      );
      if (set.accessToken.isEmpty) {
        throw RefreshFailedException('Troca de token sem access_token');
      }
      _idpTokens = fresh;
      return set;
    } on DioException catch (e) {
      throw RefreshFailedException(
        ArchbaseSecurityAuthService.apiErrorOf(e).message,
      );
    }
  }

  /// Não usado: a renovação é [refreshSession] (troca de novo), não refresh token.
  @override
  Future<ArchbaseTokenSet> performRefresh(String refreshToken) async =>
      refreshSession();

  @override
  Future<void> performRemoteLogout() async {
    _endSession = null;
    try {
      await super.performRemoteLogout();
    } catch (_) {
      // Segue para o logout OIDC: a sessão local cai de qualquer jeito.
    }
    String? idpToken = _idpTokens?.accessToken;
    if (idpToken == null) {
      try {
        idpToken = (await idp.refresh())?.accessToken;
      } catch (_) {
        idpToken = null;
      }
    }
    if (idpToken == null) return;
    final response = await _dio.post<dynamic>(
      routes.oidcLogout,
      options: Options(
        headers: {'Authorization': 'Bearer $idpToken'},
        extra: const {
          '__noAuthRetry': true,
          ArchbaseAuthInterceptor.keepAuthorizationExtra: true,
        },
      ),
    );
    final data = ArchbaseSecurityAuthService.asJsonMap(response.data);
    final endSession = data['end_session_endpoint'];
    if (endSession is String && endSession.isNotEmpty) {
      _endSession = Uri.tryParse(endSession);
    }
  }

  /// [logout] completo, devolvendo o que o app precisa para encerrar a sessão no IdP (ex.:
  /// `FlutterAppAuth.endSession` com `idTokenHint` e `postLogoutRedirectUrl`).
  Future<ArchbaseOidcLogoutResult> logoutWithIdp() async {
    final idToken = _idpTokens?.idToken;
    _endSession = null;
    await logout();
    return ArchbaseOidcLogoutResult(
      endSessionEndpoint: _endSession,
      idToken: idToken,
    );
  }

  @override
  Future<void> logout({bool callRemote = true}) async {
    await super.logout(callRemote: callRemote);
    _idpTokens = null;
  }

  Future<Response<dynamic>> _exchange(
    ArchbaseIdpTokens idpTokens,
    String? tenantId, {
    bool isRefresh = false,
  }) {
    return _dio.post<dynamic>(
      routes.oidcExchange,
      data: {'token': idpTokens.accessToken},
      options: Options(
        headers: {if (tenantId != null) 'X-TENANT-ID': tenantId},
        extra: {if (isRefresh) '__isRefresh': true},
      ),
    );
  }
}
