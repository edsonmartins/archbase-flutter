import 'package:dio/dio.dart';

import '../../core/exceptions/api_exception.dart';
import '../../i18n/archbase_localizations.dart';

/// Converte [DioException] em [ApiException] padronizada.
class ArchbaseErrorInterceptor extends Interceptor {
  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    handler.reject(
      DioException(
        requestOptions: err.requestOptions,
        response: err.response,
        type: err.type,
        error: _convert(err),
        message: err.message,
        stackTrace: err.stackTrace,
      ),
    );
  }

  ApiException _convert(DioException err) {
    final data = err.response?.data;
    final status = err.response?.statusCode;

    String message;
    String? code;
    String? path;
    int? retryAfter;
    List<ApiFieldError> fields = const [];
    List<ApiGlobalError> globals = const [];

    if (data is Map) {
      // Envelope aninhado {"error": {"code", "message", ...}} (BFFs) ou campos na raiz:
      // {"code", "message", "fieldErrors", "globalErrors"} (archbase-error-handling) e
      // {"error", "message"} (recusas do login do archbase-security, ex.: TOO_MANY_ATTEMPTS).
      final nested = data['error'] is Map ? data['error'] as Map : null;
      final root = nested ?? data;
      // `error` na raiz é código quando tem forma de código (TENANT_SELECTION_REQUIRED); o
      // "Bad Request" do corpo padrão do Spring e o "Credenciais inválidas" do login-flexible
      // são texto e servem só de mensagem.
      final rootError = nested == null ? data['error']?.toString() : null;
      final errorIsCode = rootError != null && _codeShape.hasMatch(rootError);
      message = (root['message'] ??
              (errorIsCode ? null : rootError) ??
              root['detail'] ??
              _defaultFor(status, err.type))
          .toString();
      code = root['code']?.toString() ?? (errorIsCode ? rootError : null);
      path = (root['path'] ?? data['path'])?.toString();
      retryAfter =
          _asInt(root['retryAfterSeconds'] ?? data['retryAfterSeconds']);
      final rawErrors = root['errors'] ??
          root['fieldErrors'] ??
          root['subErrors'] ??
          data['errors'] ??
          data['fieldErrors'] ??
          data['subErrors'];
      if (rawErrors is List) {
        fields = rawErrors
            .whereType<Map>()
            .map((e) => ApiFieldError.fromJson(e.cast<String, dynamic>()))
            .toList();
      }
      final rawGlobals = root['globalErrors'] ?? data['globalErrors'];
      if (rawGlobals is List) {
        globals = rawGlobals
            .whereType<Map>()
            .map((e) => ApiGlobalError.fromJson(e.cast<String, dynamic>()))
            .toList();
      }
    } else if (data is String && data.isNotEmpty) {
      message = data;
    } else {
      message = _defaultFor(status, err.type);
    }

    if (status == 429) {
      return TooManyRequestsException(
        message: message,
        retryAfterSeconds:
            retryAfter ?? _asInt(err.response?.headers.value('retry-after')),
        code: code,
        path: path,
        responseData: data,
        cause: err,
        stackTrace: err.stackTrace,
      );
    }

    return ApiException(
      message: message,
      statusCode: status,
      code: code,
      path: path,
      fieldErrors: fields,
      globalErrors: globals,
      responseData: data,
      cause: err,
      stackTrace: err.stackTrace,
    );
  }

  static final RegExp _codeShape = RegExp(r'^[A-Z][A-Z0-9_]*$');

  /// `Retry-After` em segundos; a forma HTTP-date não é usada pelo archbase-security e vira `null`.
  static int? _asInt(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  String _defaultFor(int? status, DioExceptionType type) {
    final l = ArchbaseLocalizations.current;
    if (type == DioExceptionType.connectionTimeout ||
        type == DioExceptionType.sendTimeout ||
        type == DioExceptionType.receiveTimeout) {
      return l.errorTimeout;
    }
    if (type == DioExceptionType.connectionError) {
      return l.errorConnection;
    }
    if (type == DioExceptionType.cancel) {
      return l.errorCancelled;
    }
    switch (status) {
      case 400:
        return l.errorBadRequest;
      case 401:
        return l.errorUnauthorized;
      case 403:
        return l.errorForbidden;
      case 404:
        return l.errorNotFound;
      case 409:
        return l.errorConflict;
      case 422:
        return l.errorValidation;
      case 500:
      case 502:
      case 503:
        return l.errorServer;
      default:
        return l.errorGeneric(status);
    }
  }
}
