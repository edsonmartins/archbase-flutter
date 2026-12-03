import 'package:archbase_flutter/archbase_flutter.dart';

/// AuthService do demo: o [ArchbaseSecurityAuthService] da biblioteca, sem nada sobrescrito.
///
/// O `MockApiAdapter` responde nas rotas e no formato do archbase-security 4.x
/// (`/api/v1/auth/login`, `/refresh-token`, `/logout`), então trocar o mock por um backend real
/// não muda esta classe.
class DemoAuthService extends ArchbaseSecurityAuthService<SimpleArchbaseUser> {
  DemoAuthService({required super.apiClient, required super.tokens})
      : super(userFromJson: SimpleArchbaseUser.fromJson);
}
