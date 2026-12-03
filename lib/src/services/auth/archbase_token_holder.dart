import 'dart:convert';

import '../../core/archbase_storage_keys.dart';
import '../storage/archbase_storage_service.dart';

/// Pacote de tokens devolvido pelo backend após login/refresh.
class ArchbaseTokenSet {
  ArchbaseTokenSet({
    required this.accessToken,
    this.refreshToken,
    this.expiresAt,
  });

  final String accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;

  bool get isExpired {
    if (expiresAt == null) return false;
    return DateTime.now().isAfter(expiresAt!);
  }

  /// Lê a resposta de login/refresh.
  ///
  /// Aceita `access_token`/`accessToken`, `refresh_token`/`refreshToken` e a validade em
  /// `expires_at`/`expiresAt` (ISO-8601 ou número) ou `expires_in`/`expiresIn` (número).
  ///
  /// **O `expires_in` do archbase-security é um instante absoluto em epoch-milissegundos**
  /// (ex.: `1796164845193`), não a duração em segundos do OAuth 2.0. Como outros backends mandam
  /// segundos, o número é interpretado pela magnitude (ver [expiryFromNumber]).
  factory ArchbaseTokenSet.fromJson(Map<String, dynamic> json) {
    DateTime? expires;
    final at = json['expiresAt'] ?? json['expires_at'];
    final inValue = json['expiresIn'] ?? json['expires_in'];
    if (at is String) {
      expires = DateTime.tryParse(at);
    } else if (at is num) {
      expires = expiryFromNumber(at, absolute: true);
    }
    if (expires == null && inValue != null) {
      final n = inValue is num ? inValue : num.tryParse(inValue.toString());
      if (n != null) expires = expiryFromNumber(n);
    }
    final refresh = json['refreshToken'] ?? json['refresh_token'];
    return ArchbaseTokenSet(
      accessToken:
          (json['accessToken'] ?? json['access_token'] ?? '').toString(),
      refreshToken: refresh?.toString(),
      expiresAt: expires,
    );
  }

  /// Converte um número de validade em instante.
  ///
  /// - `>= 10^11`: epoch em **milissegundos** (forma do archbase-security; 10^11 ms é 1973, e
  ///   10^11 s seriam 3 mil anos, então não há ambiguidade);
  /// - `>= 10^9`: epoch em **segundos** (10^9 s de duração seriam 31 anos);
  /// - menor: **duração** em segundos a partir de agora (OAuth 2.0), salvo [absolute], em que
  ///   vale como epoch em segundos.
  static DateTime expiryFromNumber(num value, {bool absolute = false}) {
    final v = value.toInt();
    if (v >= 100000000000) {
      return DateTime.fromMillisecondsSinceEpoch(v);
    }
    if (v >= 1000000000 || absolute) {
      return DateTime.fromMillisecondsSinceEpoch(v * 1000);
    }
    return DateTime.now().add(Duration(seconds: v));
  }
}

/// Persiste tokens em [ArchbaseStorageService] (secure) e expõe acesso síncrono.
class ArchbaseTokenHolder {
  ArchbaseTokenHolder(this._storage);

  final ArchbaseStorageService _storage;

  Future<void> save(ArchbaseTokenSet tokens) async {
    await _storage.writeSecure(
      ArchbaseStorageKeys.accessToken,
      tokens.accessToken,
    );
    if (tokens.refreshToken != null) {
      await _storage.writeSecure(
        ArchbaseStorageKeys.refreshToken,
        tokens.refreshToken!,
      );
    }
    if (tokens.expiresAt != null) {
      await _storage.write(
        ArchbaseStorageKeys.tokenExpiresAt,
        tokens.expiresAt!.toIso8601String(),
      );
    }
  }

  Future<String?> readAccessToken() =>
      _storage.readSecure(ArchbaseStorageKeys.accessToken);

  Future<String?> readRefreshToken() =>
      _storage.readSecure(ArchbaseStorageKeys.refreshToken);

  Future<DateTime?> readExpiresAt() =>
      _storage.readDate(ArchbaseStorageKeys.tokenExpiresAt);

  Future<void> clear() async {
    await _storage.removeSecure(ArchbaseStorageKeys.accessToken);
    await _storage.removeSecure(ArchbaseStorageKeys.refreshToken);
    await _storage.remove(ArchbaseStorageKeys.tokenExpiresAt);
  }

  /// Persiste um JSON arbitrário do usuário (para reabertura sem rede).
  Future<void> saveUserJson(Map<String, dynamic> user) async {
    await _storage.write(
      ArchbaseStorageKeys.currentUser,
      jsonEncode(user),
    );
  }

  Future<Map<String, dynamic>?> readUserJson() =>
      _storage.readJson(ArchbaseStorageKeys.currentUser);

  Future<void> clearUser() => _storage.remove(ArchbaseStorageKeys.currentUser);
}
