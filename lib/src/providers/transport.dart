import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../utils/errors.dart';

/// A completed (non-streaming) HTTP response.
class TransportResponse {
  /// HTTP status code.
  final int statusCode;

  /// Response headers, lower-cased keys.
  final Map<String, String> headers;

  /// Raw body bytes (empty when the body is empty).
  final List<int> body;

  /// Creates a transport response.
  const TransportResponse({
    required this.statusCode,
    this.headers = const {},
    this.body = const <int>[],
  });

  /// Whether the status is 2xx.
  bool get isOk => statusCode >= 200 && statusCode < 300;

  /// Decodes the body as UTF-8 text.
  String get text => utf8.decode(body, allowMalformed: true);

  /// Decodes the body as JSON, or `null` when empty/invalid.
  dynamic get json {
    if (body.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(body, allowMalformed: true));
    } on FormatException {
      return null;
    }
  }
}

/// A streaming (SSE/NDJSON) HTTP response.
class TransportStream {
  /// HTTP status code.
  final int statusCode;

  /// Response headers, lower-cased keys.
  final Map<String, String> headers;

  /// The raw byte stream.
  final Stream<List<int>> bytes;

  /// Creates a transport stream.
  const TransportStream({
    required this.statusCode,
    this.headers = const {},
    required this.bytes,
  });

  /// Whether the status is 2xx.
  bool get isOk => statusCode >= 200 && statusCode < 300;
}

/// HTTP contract used by every provider adapter.
///
/// `DioTransport` is the production implementation; tests and CLIs can
/// substitute a scripted or stub transport, which keeps the whole routing
/// core unit-testable without a network.
abstract class HttpTransport {
  /// POSTs [jsonBody] (or raw [byteBody]) and awaits the full response.
  Future<TransportResponse> post(
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? jsonBody,
    Uint8List? byteBody,
    String? contentType,
    Duration? receiveTimeout,
  });

  /// POSTs the same payload but returns the response as a byte stream.
  Future<TransportStream> postStream(
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? jsonBody,
    Duration? receiveTimeout,
  });

  /// Cancels in-flight requests and releases resources.
  void close();
}

/// [HttpTransport] implementation backed by `dio`.
class DioTransport implements HttpTransport {
  final Dio _dio;
  final CancelToken _cancelToken = CancelToken();

  /// Creates a transport. Optionally inject a pre-configured [dio].
  DioTransport({
    Dio? dio,
    Duration connectTimeout = const Duration(seconds: 15),
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                validateStatus: (int? status) => true,
                followRedirects: true,
                connectTimeout: connectTimeout,
              ),
            );

  @override
  Future<TransportResponse> post(
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? jsonBody,
    Uint8List? byteBody,
    String? contentType,
    Duration? receiveTimeout,
  }) async {
    try {
      final response = await _dio.post<Object?>(
        url.toString(),
        data: jsonBody ?? byteBody,
        cancelToken: _cancelToken,
        options: Options(
          headers: headers,
          contentType:
              contentType ?? (jsonBody != null ? 'application/json' : null),
          receiveTimeout: receiveTimeout,
          responseType: ResponseType.bytes,
        ),
      );
      return TransportResponse(
        statusCode: response.statusCode ?? 0,
        headers: _flattenHeaders(response.headers),
        body: _asBytes(response.data),
      );
    } on DioException catch (error) {
      throw _translate(error);
    }
  }

  @override
  Future<TransportStream> postStream(
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? jsonBody,
    Duration? receiveTimeout,
  }) async {
    try {
      final response = await _dio.post<Object?>(
        url.toString(),
        data: jsonBody,
        cancelToken: _cancelToken,
        options: Options(
          headers: headers,
          contentType: 'application/json',
          receiveTimeout: receiveTimeout,
          responseType: ResponseType.stream,
        ),
      );
      final body = response.data;
      if (body is! ResponseBody) {
        throw AirouterNetworkException(
          'unexpected streaming response type: ${body.runtimeType}',
        );
      }
      return TransportStream(
        statusCode: response.statusCode ?? body.statusCode,
        headers: _flattenHeaders(response.headers),
        // dio hands out `Stream<Uint8List>`; re-type it to `List<int>` so
        // consumers can safely attach transformers like `utf8.decoder`.
        bytes: body.stream.cast<List<int>>(),
      );
    } on DioException catch (error) {
      throw _translate(error);
    }
  }

  @override
  void close() {
    if (!_cancelToken.isCancelled) _cancelToken.cancel('airouter disposed');
  }

  static Uint8List _asBytes(Object? data) {
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    if (data == null) return Uint8List(0);
    return Uint8List.fromList(utf8.encode(data.toString()));
  }

  static Map<String, String> _flattenHeaders(Headers headers) =>
      headers.map.map((k, v) => MapEntry(k.toLowerCase(), v.join(',')));

  static AirouterException _translate(DioException error) {
    final detail = error.message ?? 'request failed (${error.type.name})';
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return AirouterTimeoutException(
          'request timed out: $detail',
          cause: error,
        );
      case DioExceptionType.badResponse:
        return ProviderServerException(
          'unexpected HTTP error: $detail',
          cause: error,
        );
      default:
        return AirouterNetworkException(
          'network failure: $detail',
          cause: error,
        );
    }
  }
}

/// Normalizes an error raised while consuming a response stream into an
/// [AirouterException] (translates `DioException`, re-wraps unknown errors).
AirouterException translateStreamError(Object error) {
  if (error is AirouterException) return error;
  if (error is DioException) return DioTransport._translate(error);
  return AirouterNetworkException('stream failed: $error', cause: error);
}

/// Fully drains [stream] into a [TransportResponse] (used to read error
/// bodies of failed streaming requests).
Future<TransportResponse> drainStream(TransportStream stream) async {
  final out = <int>[];
  await for (final chunk in stream.bytes) {
    out.addAll(chunk);
  }
  return TransportResponse(
    statusCode: stream.statusCode,
    headers: stream.headers,
    body: Uint8List.fromList(out),
  );
}
