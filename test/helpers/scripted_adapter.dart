import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// Resposta programada. Corpo `String` sai como texto puro (o archbase-security responde
/// algumas recusas assim); qualquer outro valor sai como JSON.
class ScriptedResponse {
  const ScriptedResponse(this.status, [this.body, this.headers = const {}]);

  final int status;
  final Object? body;
  final Map<String, String> headers;
}

/// Adapter que registra cada requisição e responde conforme [responder].
class ScriptedAdapter implements HttpClientAdapter {
  ScriptedAdapter(this.responder);

  final ScriptedResponse Function(RequestOptions options) responder;
  final List<RequestOptions> requests = [];

  /// Corpo da requisição já como mapa (o Dio guarda o `data` original).
  static Map<String, dynamic> bodyOf(RequestOptions options) {
    final data = options.data;
    if (data is Map) return data.cast<String, dynamic>();
    if (data is String && data.isNotEmpty) {
      return (jsonDecode(data) as Map).cast<String, dynamic>();
    }
    return const {};
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final r = responder(options);
    final isText = r.body is String;
    return ResponseBody.fromString(
      r.body == null
          ? ''
          : isText
              ? r.body as String
              : jsonEncode(r.body),
      r.status,
      headers: {
        Headers.contentTypeHeader: [
          isText ? 'text/plain; charset=utf-8' : 'application/json',
        ],
        for (final e in r.headers.entries) e.key.toLowerCase(): [e.value],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// JWT sem assinatura válida: o cliente só lê o payload.
String fakeJwt(Map<String, Object?> claims) {
  String part(Map<String, Object?> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.${part(claims)}.assinatura';
}
