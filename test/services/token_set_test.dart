import 'package:archbase_flutter/archbase_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ArchbaseTokenSet.fromJson', () {
    test('resposta do archbase-security: snake_case e expires_in em epoch-ms',
        () {
      final t = ArchbaseTokenSet.fromJson({
        'access_token': 'a',
        'refresh_token': 'r',
        'expires_in': 1796164845193,
        'token_type': 'BEARER',
      });
      expect(t.accessToken, 'a');
      expect(t.refreshToken, 'r');
      expect(t.expiresAt, DateTime.fromMillisecondsSinceEpoch(1796164845193));
    });

    test('expires_in pequeno é duração em segundos (OAuth 2.0)', () {
      final antes = DateTime.now();
      final t = ArchbaseTokenSet.fromJson({
        'access_token': 'a',
        'expires_in': 3600,
      });
      final diff = t.expiresAt!.difference(antes);
      expect(diff.inSeconds, inInclusiveRange(3599, 3601));
    });

    test('expiresIn numérico como string também é lido', () {
      final t = ArchbaseTokenSet.fromJson({
        'accessToken': 'a',
        'expiresIn': '1796164845193',
      });
      expect(t.expiresAt, DateTime.fromMillisecondsSinceEpoch(1796164845193));
    });

    test('epoch em segundos é reconhecido pela magnitude', () {
      final t = ArchbaseTokenSet.fromJson({
        'access_token': 'a',
        'expires_in': 1796164845,
      });
      expect(t.expiresAt, DateTime.fromMillisecondsSinceEpoch(1796164845000));
    });

    test('expiresAt ISO prevalece sobre expires_in', () {
      final t = ArchbaseTokenSet.fromJson({
        'accessToken': 'a',
        'expiresAt': '2030-01-01T00:00:00Z',
        'expires_in': 1,
      });
      expect(t.expiresAt, DateTime.utc(2030));
    });

    test('token do archbase não nasce vencido', () {
      final t = ArchbaseTokenSet.fromJson({
        'access_token': 'a',
        'expires_in': DateTime.now()
            .add(const Duration(minutes: 15))
            .millisecondsSinceEpoch,
      });
      expect(t.isExpired, isFalse);
      expect(
          t.expiresAt!.isBefore(DateTime.now().add(const Duration(hours: 1))),
          isTrue);
    });
  });

  test('ArchbaseConfig: rotas padrão são as do archbase-security 4.x', () {
    const c = ArchbaseConfig(
      appName: 'x',
      environments: {ArchbaseEnv.dev: 'http://h'},
      currentEnv: ArchbaseEnv.dev,
    );
    expect(c.loginEndpoint, '/api/v1/auth/login');
    expect(c.refreshEndpoint, '/api/v1/auth/refresh-token');
    expect(c.logoutEndpoint, '/api/v1/auth/logout');
    expect(c.publicPaths, contains('/api/v1/auth/sendResetPasswordEmail'));
    expect(c.publicPaths, contains('/api/v1/auth/mfa/verify'));
    expect(
      c.publicPaths.any((p) => '/api/v1/auth/logout'.contains(p)),
      isFalse,
      reason: 'o logout precisa do Authorization',
    );
  });
}
