import 'archbase_exception.dart';

/// Erro de validação por campo, retornado tipicamente em respostas 400.
///
/// O archbase-error-handling manda `{code, property, message, rejectedValue}`; `field` e
/// `propertyPath` são aceitos para outros backends.
class ApiFieldError {
  ApiFieldError({
    required this.field,
    required this.message,
    this.code,
    this.rejectedValue,
  });

  final String field;
  final String message;
  final String? code;

  /// Valor recusado, quando o backend o devolve.
  final Object? rejectedValue;

  factory ApiFieldError.fromJson(Map<String, dynamic> json) {
    return ApiFieldError(
      field: (json['property'] ?? json['field'] ?? json['propertyPath'] ?? '')
          .toString(),
      message: (json['message'] ?? json['detail'] ?? '').toString(),
      code: json['code']?.toString(),
      rejectedValue: json['rejectedValue'],
    );
  }

  @override
  String toString() => '$field: $message';
}

/// Erro que não pertence a um campo (`globalErrors` do archbase-error-handling).
class ApiGlobalError {
  ApiGlobalError({required this.message, this.code});

  final String message;
  final String? code;

  factory ApiGlobalError.fromJson(Map<String, dynamic> json) {
    return ApiGlobalError(
      message: (json['message'] ?? '').toString(),
      code: json['code']?.toString(),
    );
  }

  @override
  String toString() => code == null ? message : '$code: $message';
}

/// Exceção para falhas na camada HTTP / API.
class ApiException extends ArchbaseException {
  ApiException({
    required String message,
    this.statusCode,
    this.code,
    this.path,
    this.fieldErrors = const [],
    this.globalErrors = const [],
    this.responseData,
    super.cause,
    super.stackTrace,
  }) : super(message);

  final int? statusCode;
  final String? code;
  final String? path;
  final List<ApiFieldError> fieldErrors;
  final List<ApiGlobalError> globalErrors;
  final Object? responseData;

  bool get isUnauthorized => statusCode == 401;
  bool get isForbidden => statusCode == 403;
  bool get isNotFound => statusCode == 404;
  bool get isTooManyRequests => statusCode == 429;
  bool get isServerError => (statusCode ?? 0) >= 500;
  bool get hasFieldErrors => fieldErrors.isNotEmpty;
  bool get hasGlobalErrors => globalErrors.isNotEmpty;
}

/// 429: o backend pediu para parar de tentar por [retryAfterSeconds] segundos.
///
/// O archbase-security responde assim ao excesso de tentativas de login, MFA, reset de senha e
/// descoberta de tenants (`TOO_MANY_ATTEMPTS`). O prazo vem de `retryAfterSeconds` no corpo ou
/// do header `Retry-After` (em segundos).
class TooManyRequestsException extends ApiException {
  TooManyRequestsException({
    required super.message,
    this.retryAfterSeconds,
    super.code,
    super.path,
    super.responseData,
    super.cause,
    super.stackTrace,
  }) : super(statusCode: 429);

  final int? retryAfterSeconds;

  Duration? get retryAfter =>
      retryAfterSeconds == null ? null : Duration(seconds: retryAfterSeconds!);
}

/// Exceção lançada quando uma operação falha por falta de conexão.
class NetworkException extends ArchbaseException {
  NetworkException(super.message, {super.cause, super.stackTrace});
}

/// Exceção para timeouts.
class TimeoutException extends ArchbaseException {
  TimeoutException(super.message, {super.cause, super.stackTrace});
}
