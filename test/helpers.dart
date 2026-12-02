import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:airouter_flutter/airouter_flutter.dart';

/// One outgoing HTTP request recorded by [ScriptedTransport].
class RecordedRequest {
  /// Target URL.
  final Uri url;

  /// Request headers.
  final Map<String, String> headers;

  /// JSON body, when sent as JSON.
  final Map<String, dynamic>? jsonBody;

  /// Raw byte body, when sent as bytes.
  final Uint8List? byteBody;

  /// Explicit content type, when set.
  final String? contentType;

  /// Whether the request asked for a streaming response.
  final bool streaming;

  /// Creates the record.
  const RecordedRequest({
    required this.url,
    required this.headers,
    this.jsonBody,
    this.byteBody,
    this.contentType,
    required this.streaming,
  });
}

/// An [HttpTransport] that replays scripted results and records requests.
///
/// Script entries are consumed FIFO; a script entry is one of:
/// [TransportResponse], [TransportStream] (or raw byte stream via
/// [enqueueStreamBytes]) or an [Object] to throw.
class ScriptedTransport implements HttpTransport {
  /// Every request made through this transport, in order.
  final requests = <RecordedRequest>[];

  final _script = <Object>[];
  int _cursor = 0;

  /// Appends a full response.
  void enqueueResponse(TransportResponse response) => _script.add(response);

  /// Appends a streaming response.
  void enqueueStream(TransportStream stream) => _script.add(stream);

  /// Appends a streaming response built from raw byte chunks.
  void enqueueStreamBytes(Stream<List<int>> bytes, {int status = 200}) =>
      _script.add(TransportStream(statusCode: status, bytes: bytes));

  /// Appends an error to throw.
  void enqueueError(Object error) => _script.add(error);

  Object _next() {
    if (_cursor >= _script.length) {
      throw StateError(
        'no scripted response left for request #${_cursor + 1} '
        '(${requests.length} recorded)',
      );
    }
    return _script[_cursor++];
  }

  @override
  Future<TransportResponse> post(
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? jsonBody,
    Uint8List? byteBody,
    String? contentType,
    Duration? receiveTimeout,
  }) async {
    requests.add(
      RecordedRequest(
        url: url,
        headers: headers,
        jsonBody: jsonBody,
        byteBody: byteBody,
        contentType: contentType,
        streaming: false,
      ),
    );
    final next = _next();
    if (next is TransportResponse) return next;
    if (next is TransportStream) return drainStream(next);
    throw next;
  }

  @override
  Future<TransportStream> postStream(
    Uri url, {
    Map<String, String> headers = const {},
    Map<String, dynamic>? jsonBody,
    Duration? receiveTimeout,
  }) async {
    requests.add(
      RecordedRequest(
        url: url,
        headers: headers,
        jsonBody: jsonBody,
        streaming: true,
      ),
    );
    final next = _next();
    if (next is TransportStream) return next;
    if (next is TransportResponse) {
      return TransportStream(
        statusCode: next.statusCode,
        headers: next.headers,
        bytes: Stream<List<int>>.value(next.body),
      );
    }
    throw next;
  }

  @override
  void close() {}
}

/// Builds a JSON [TransportResponse].
TransportResponse jsonResponse(
  Map<String, dynamic> body, {
  int status = 200,
  Map<String, String> headers = const {},
}) =>
    TransportResponse(
      statusCode: status,
      headers: headers,
      body: Uint8List.fromList(utf8.encode(jsonEncode(body))),
    );

/// Builds an empty-body [TransportResponse].
TransportResponse emptyResponse({
  int status = 200,
  Map<String, String> headers = const {},
}) =>
    TransportResponse(statusCode: status, headers: headers);

/// Builds a [TransportStream] from SSE-style text chunks.
///
/// Chunks are emitted as-is, so tests can split events mid-line to verify
/// the parser handles partial reads.
TransportStream sseStream(List<String> chunks, {int status = 200}) =>
    TransportStream(
      statusCode: status,
      bytes: Stream<List<int>>.fromIterable(
        [for (final chunk in chunks) utf8.encode(chunk)],
      ),
    );

/// A [ProviderAdapter] whose behavior is scripted per test.
class FakeAdapter implements ProviderAdapter {
  @override
  final ProviderSpec spec;

  /// Non-streaming behavior.
  final Future<ProviderTextResult> Function(TextCompletionRequest)? onComplete;

  /// Streaming behavior.
  final Stream<ProviderStreamPiece> Function(TextCompletionRequest)? onStream;

  /// How often `complete` was called.
  int completeCalls = 0;

  /// How often `streamComplete` was called.
  int streamCalls = 0;

  /// Creates a scripted adapter.
  FakeAdapter(
    this.spec, {
    this.onComplete,
    this.onStream,
  });

  @override
  String get id => spec.id;

  @override
  String get defaultModel => spec.defaultModel;

  @override
  bool supportsModel(String model) => spec.supportsModel(model);

  @override
  Future<ProviderTextResult> complete(TextCompletionRequest request) async {
    completeCalls++;
    if (onComplete == null) {
      throw ProviderServerException('no script', providerId: id);
    }
    return onComplete!(request);
  }

  @override
  Stream<ProviderStreamPiece> streamComplete(TextCompletionRequest request) {
    streamCalls++;
    if (onStream == null) {
      return Stream<ProviderStreamPiece>.error(
        ProviderServerException('no script', providerId: id),
      );
    }
    return onStream!(request);
  }
}

/// A manually advanced clock.
class FakeClock {
  DateTime _now;

  /// Creates a clock starting at [_start].
  FakeClock([DateTime? start]) : _now = start ?? DateTime(2026, 1, 1, 12, 0, 0);

  /// Current time.
  DateTime now() => _now;

  /// Moves time forward.
  void advance(Duration by) => _now = _now.add(by);
}

/// A manually toggled connectivity monitor.
class FakeConnectivityMonitor implements ConnectivityMonitor {
  /// Whether the device is currently online.
  bool online = true;

  final StreamController<bool> _controller = StreamController<bool>.broadcast();

  /// Creates the monitor.
  FakeConnectivityMonitor({this.online = true});

  /// Toggles connectivity and notifies listeners.
  void setOnline(bool value) {
    online = value;
    _controller.add(value);
  }

  @override
  Future<bool> get isOnline async => online;

  @override
  Stream<bool> get onConnectivityChanged => _controller.stream;

  /// Releases the monitor.
  Future<void> dispose() => _controller.close();
}
