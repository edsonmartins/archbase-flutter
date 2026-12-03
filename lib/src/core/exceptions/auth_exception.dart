import 'archbase_exception.dart';

/// Exceções da camada de autenticação.
class AuthException extends ArchbaseException {
  AuthException(super.message, {super.cause, super.stackTrace});
}

class InvalidCredentialsException extends AuthException {
  InvalidCredentialsException([super.message = 'Credenciais inválidas']);
}

class TokenExpiredException extends AuthException {
  TokenExpiredException([super.message = 'Sessão expirada']);
}

class RefreshFailedException extends AuthException {
  RefreshFailedException([super.message = 'Não foi possível renovar a sessão']);
}

/// Excesso de tentativas: o backend só aceita outra depois de [unlockAt].
///
/// O archbase-security responde 429 `TOO_MANY_ATTEMPTS` com `retryAfterSeconds` no login, na
/// verificação de MFA e no reset de senha.
class AccountLockedException extends AuthException {
  AccountLockedException(
    this.unlockAt, {
    String message = 'Conta bloqueada por excesso de tentativas',
  }) : super(message);

  final DateTime unlockAt;

  /// Quanto falta para poder tentar de novo (zero se já passou).
  Duration get retryAfter {
    final remaining = unlockAt.difference(DateTime.now());
    return remaining.isNegative ? Duration.zero : remaining;
  }
}

/// A senha venceu (`CREDENTIALS_EXPIRED`): o login é recusado até ela ser trocada.
///
/// Sem sessão não há troca autenticada — o caminho é o reset de senha por e-mail.
class CredentialsExpiredException extends AuthException {
  CredentialsExpiredException([
    super.message = 'As credenciais do usuário expiraram',
    this.email,
  ]);

  final String? email;
}
