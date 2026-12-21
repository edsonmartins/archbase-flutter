import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../core/exceptions/auth_exception.dart';
import '../../core/state/archbase_service.dart';
import '../api/archbase_api_client.dart';
import 'archbase_token_holder.dart';
import 'archbase_user.dart';

/// Resultado bem-sucedido de uma autenticação.
class ArchbaseLoginResult<U extends ArchbaseUser> {
  ArchbaseLoginResult({required this.tokens, required this.user});

  final ArchbaseTokenSet tokens;
  final U user;
}

/// Serviço de autenticação genérico.
///
/// Concretize informando como fazer login (`performLogin`) e como renovar o
/// token (`performRefresh`) — o resto (persistência, refresh coordenado,
/// header Bearer no Dio) já está pronto.
abstract class ArchbaseAuthService<U extends ArchbaseUser>
    extends ArchbaseService {
  ArchbaseAuthService({
    required this.apiClient,
    required this.tokens,
    required this.userFromJson,
  });

  final ArchbaseApiClient apiClient;
  final ArchbaseTokenHolder tokens;
  final U Function(Map<String, dynamic> json) userFromJson;

  final ValueNotifier<U?> currentUser = ValueNotifier<U?>(null);
  final ValueNotifier<bool> isAuthenticated = ValueNotifier<bool>(false);

  final _onLoggedInController = StreamController<U>.broadcast();
  final _onLoggedOutController = StreamController<void>.broadcast();

  Stream<U> get onLoggedIn => _onLoggedInController.stream;
  Stream<void> get onLoggedOut => _onLoggedOutController.stream;

  // ---- API que o app precisa implementar ---------------------------------

  /// Executa a chamada concreta de login (a partir das credenciais).
  /// Deve devolver tokens + user.
  Future<ArchbaseLoginResult<U>> performLogin(
    Map<String, dynamic> credentials,
  );

  /// Executa o refresh chamando o endpoint configurado.
  /// Recebe o `refreshToken` salvo. Devolve o novo `ArchbaseTokenSet`.
  ///
  /// Se o backend **negar**, lance [RefreshFailedException] (ou deixe passar o erro 400, 401 ou
  /// 403): a sessão local cai. Qualquer outro erro (rede, timeout, 5xx) mantém a sessão; não o
  /// converta em [RefreshFailedException].
  Future<ArchbaseTokenSet> performRefresh(String refreshToken);

  /// Encerra a sessão no backend. Chamado por [logout] antes de limpar os tokens locais; a falha
  /// é ignorada (o logout local acontece de qualquer jeito).
  ///
  /// Padrão: `POST` em [ArchbaseConfig.logoutEndpoint] (`/api/v1/auth/logout`) com o
  /// `Authorization` da sessão, o que no archbase-security revoga o access **e** o refresh token
  /// — sem isso o refresh guardado num aparelho continuaria emitindo tokens. A chamada sai com
  /// `extra['__noAuthRetry'] = true`: um 401 aqui não dispara refresh nem logout de novo.
  ///
  /// Até a 0.8.x o padrão não fazia nada. Para manter aquele comportamento (backend sem logout),
  /// sobrescreva com corpo vazio.
  Future<void> performRemoteLogout() async {
    await apiClient.raw.post<dynamic>(
      apiClient.config.logoutEndpoint,
      options: Options(extra: const {'__noAuthRetry': true}),
    );
  }

  // ---- Lifecycle ---------------------------------------------------------

  @override
  Future<void> onInit() async {
    apiClient.setRefreshCallback(
      refresh: _refreshFlow,
      // Token inválido/revogado: derruba a sessão local sem chamar o logout
      // remoto (a própria chamada remota falharia com o mesmo 401/403).
      onAuthFailure: () async => logout(callRemote: false),
    );
    await _restoreFromStorage();
  }

  Future<void> _restoreFromStorage() async {
    final token = await tokens.readAccessToken();
    final json = await tokens.readUserJson();
    if (token != null && json != null) {
      currentUser.value = userFromJson(json);
      isAuthenticated.value = true;
      notifyListeners();
    }
  }

  // ---- Login / Logout ----------------------------------------------------

  Future<U> login(Map<String, dynamic> credentials) async {
    final result = await performLogin(credentials);
    return establishSession(result);
  }

  /// Persiste tokens e usuário e marca a sessão como aberta. É o fim de [login]; subclasses que
  /// completam o login em mais de um passo (ex.: MFA) chamam daqui.
  @protected
  Future<U> establishSession(ArchbaseLoginResult<U> result) async {
    await tokens.save(result.tokens);
    await tokens.saveUserJson(result.user.toJson());
    currentUser.value = result.user;
    isAuthenticated.value = true;
    _onLoggedInController.add(result.user);
    notifyListeners();
    return result.user;
  }

  bool _loggingOut = false;

  Future<void> logout({bool callRemote = true}) async {
    // Reentrância: se o logout remoto devolver 401/403, o interceptor chama
    // onAuthFailure → logout() de novo. Sem esta trava vira loop infinito.
    if (_loggingOut) return;
    _loggingOut = true;
    try {
      if (callRemote && isAuthenticated.value) {
        try {
          await performRemoteLogout();
        } catch (_) {
          // Ignora falha — o logout local é o que importa.
        }
      }
      await tokens.clear();
      await tokens.clearUser();
      currentUser.value = null;
      isAuthenticated.value = false;
      _onLoggedOutController.add(null);
      notifyListeners();
    } finally {
      _loggingOut = false;
    }
  }

  // ---- Refresh -----------------------------------------------------------

  Future<String> _refreshFlow() async {
    final newTokens = await refreshSession();
    await tokens.save(newTokens);
    return newTokens.accessToken;
  }

  /// Obtém um par novo quando o backend recusa o access token (401). Chamado pelo
  /// interceptor, uma vez por rajada de 401. Só a recusa derruba a sessão local — as mesmas regras de
  /// erro de [performRefresh].
  ///
  /// Padrão: lê o refresh token guardado e chama [performRefresh]. Sessões sem refresh token
  /// (ex.: troca de token de IdP) sobrescrevem.
  @protected
  Future<ArchbaseTokenSet> refreshSession() async {
    final refresh = await tokens.readRefreshToken();
    if (refresh == null || refresh.isEmpty) {
      throw RefreshFailedException('Sem refresh token armazenado');
    }
    return performRefresh(refresh);
  }

  // ---- Helpers para o app ------------------------------------------------

  U requireUser() {
    final user = currentUser.value;
    if (user == null) {
      throw AuthException('Usuário não autenticado');
    }
    return user;
  }

  bool get hasValidSession => isAuthenticated.value;

  @override
  Future<void> onDispose() async {
    await _onLoggedInController.close();
    await _onLoggedOutController.close();
    currentUser.dispose();
    isAuthenticated.dispose();
  }
}
