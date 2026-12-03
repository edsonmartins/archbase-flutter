import 'package:flutter/foundation.dart';

import 'archbase_env.dart';

/// Configuração global da biblioteca, fornecida na chamada de
/// [ArchbaseBootstrap.init].
@immutable
class ArchbaseConfig {
  const ArchbaseConfig({
    required this.appName,
    required this.environments,
    required this.currentEnv,
    this.appVersion = '1.0.0',
    this.tenantId,
    this.connectTimeout = const Duration(seconds: 30),
    this.receiveTimeout = const Duration(seconds: 30),
    this.uploadTimeout = const Duration(minutes: 10),
    this.defaultHeaders = const {},
    this.acceptSelfSignedCerts = false,
    this.loginEndpoint = '/api/v1/auth/login',
    this.refreshEndpoint = '/api/v1/auth/refresh-token',
    this.logoutEndpoint = '/api/v1/auth/logout',
    this.publicPaths = archbaseSecurityPublicPaths,
    this.authorizationScheme = 'Bearer',
    this.cacheTtl = const Duration(minutes: 30),
    this.maxImageSizeBytes = 5 * 1024 * 1024,
    this.enableLogging,
    this.maxSyncRetries = 5,
    this.syncBackoffBase = const Duration(seconds: 2),
    this.autoSyncInterval = const Duration(seconds: 30),
  });

  final String appName;
  final String appVersion;

  /// URL base para cada ambiente (`dev`, `homolog`, `prod`).
  final Map<ArchbaseEnv, String> environments;

  /// Ambiente em uso. Pode ser alterado em runtime via
  /// [ArchbaseBootstrap.switchEnvironment].
  final ArchbaseEnv currentEnv;

  /// Tenant enviado no header `X-TENANT-ID` quando não há token (login) ou o token não traz o
  /// claim `tenantId`. Com sessão, vale o tenant do token (ver [ArchbaseAuthInterceptor]).
  final String? tenantId;

  final Duration connectTimeout;
  final Duration receiveTimeout;
  final Duration uploadTimeout;

  final Map<String, String> defaultHeaders;

  /// Se verdadeiro, aceita certificados auto-assinados (use só em dev/homolog).
  final bool acceptSelfSignedCerts;

  /// Rotas de autenticação, somadas ao [baseUrl] pelo Dio (concatenação simples). Os padrões são
  /// os do archbase-security (`/api/v1/auth/...`); se o servidor tem context path, ele vai no
  /// [baseUrl], não aqui.
  ///
  /// - [loginEndpoint]: `POST` com `{email, password, tenantId?}`;
  /// - [refreshEndpoint]: `POST` com `{token: <refresh token>}`;
  /// - [logoutEndpoint]: `POST` com o `Authorization` da sessão; revoga access e refresh.
  final String loginEndpoint;
  final String refreshEndpoint;
  final String logoutEndpoint;

  /// Trechos de caminho que não levam token nem disparam refresh em 401 (comparação por
  /// `contains`). O padrão é [archbaseSecurityPublicPaths].
  final List<String> publicPaths;

  /// Rotas anônimas do archbase-security 4.x. O logout (`/api/v1/auth/logout`) fica de fora de
  /// propósito: ele precisa do `Authorization` para saber qual sessão revogar.
  static const List<String> archbaseSecurityPublicPaths = [
    '/api/v1/auth/login', // cobre também /login-flexible e /login-social
    '/api/v1/auth/authenticate',
    '/api/v1/auth/mfa/verify',
    '/api/v1/auth/refresh-token',
    '/api/v1/auth/tenants',
    '/api/v1/auth/sendResetPasswordEmail',
    '/api/v1/auth/resetPassword',
    '/api/v1/auth/register',
    '/api/v1/auth/oidc/exchange',
  ];

  /// Esquema do header `Authorization`. `'Bearer'` (padrão) envia
  /// `Bearer <token>`; string vazia envia o token puro, formato que o
  /// archbase-security usa para tokens de API (UUID) em vez de JWT.
  final String authorizationScheme;

  /// TTL padrão do cache.
  final Duration cacheTtl;

  /// Tamanho máximo aceito para uploads de imagem.
  final int maxImageSizeBytes;

  /// Liga/desliga o logging do Dio. `null` = liga em debug, desliga em release.
  final bool? enableLogging;

  /// Quantidade máxima de tentativas para uma operação na fila offline.
  final int maxSyncRetries;

  /// Backoff base — a tentativa N espera `base * pow(2, N-1)`.
  final Duration syncBackoffBase;

  /// Intervalo do timer interno que tenta esvaziar a fila offline.
  final Duration autoSyncInterval;

  String get baseUrl {
    final url = environments[currentEnv];
    if (url == null) {
      throw StateError(
        'ArchbaseConfig.environments não contém URL para $currentEnv',
      );
    }
    return url;
  }

  bool get loggingEnabled => enableLogging ?? kDebugMode;

  ArchbaseConfig copyWith({
    String? appName,
    String? appVersion,
    Map<ArchbaseEnv, String>? environments,
    ArchbaseEnv? currentEnv,
    String? tenantId,
    Duration? connectTimeout,
    Duration? receiveTimeout,
    Duration? uploadTimeout,
    Map<String, String>? defaultHeaders,
    bool? acceptSelfSignedCerts,
    String? loginEndpoint,
    String? refreshEndpoint,
    String? logoutEndpoint,
    List<String>? publicPaths,
    Duration? cacheTtl,
    int? maxImageSizeBytes,
    bool? enableLogging,
    int? maxSyncRetries,
    Duration? syncBackoffBase,
    Duration? autoSyncInterval,
  }) {
    return ArchbaseConfig(
      appName: appName ?? this.appName,
      appVersion: appVersion ?? this.appVersion,
      environments: environments ?? this.environments,
      currentEnv: currentEnv ?? this.currentEnv,
      tenantId: tenantId ?? this.tenantId,
      connectTimeout: connectTimeout ?? this.connectTimeout,
      receiveTimeout: receiveTimeout ?? this.receiveTimeout,
      uploadTimeout: uploadTimeout ?? this.uploadTimeout,
      defaultHeaders: defaultHeaders ?? this.defaultHeaders,
      acceptSelfSignedCerts:
          acceptSelfSignedCerts ?? this.acceptSelfSignedCerts,
      loginEndpoint: loginEndpoint ?? this.loginEndpoint,
      refreshEndpoint: refreshEndpoint ?? this.refreshEndpoint,
      logoutEndpoint: logoutEndpoint ?? this.logoutEndpoint,
      publicPaths: publicPaths ?? this.publicPaths,
      cacheTtl: cacheTtl ?? this.cacheTtl,
      maxImageSizeBytes: maxImageSizeBytes ?? this.maxImageSizeBytes,
      enableLogging: enableLogging ?? this.enableLogging,
      maxSyncRetries: maxSyncRetries ?? this.maxSyncRetries,
      syncBackoffBase: syncBackoffBase ?? this.syncBackoffBase,
      autoSyncInterval: autoSyncInterval ?? this.autoSyncInterval,
    );
  }
}
