import 'dart:async';
import 'dart:convert';

/// One parsed server-sent event (`event:` + `data:` lines).
class SseEvent {
  /// Value of the `event:` field, when present.
  final String? event;

  /// Joined `data:` payload.
  final String data;

  /// Creates an SSE event.
  const SseEvent({this.event, required this.data});
}

/// Parses a byte stream into [SseEvent]s.
///
/// Handles `\n`, `\r\n` and `\r` line endings, multi-line `data:` fields,
/// comments (lines starting with `:`, used as heartbeats) and a missing
/// trailing blank line.
Stream<SseEvent> sseEvents(Stream<List<int>> bytes) async* {
  final lines = bytes
      .cast<List<int>>()
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  String? eventName;
  final dataLines = <String>[];

  await for (final line in lines) {
    if (line.isEmpty) {
      if (dataLines.isNotEmpty) {
        yield SseEvent(event: eventName, data: dataLines.join('\n'));
      }
      eventName = null;
      dataLines.clear();
      continue;
    }
    if (line.startsWith(':')) continue;
    if (line.startsWith('data:')) {
      dataLines.add(_fieldValue(line, 5));
    } else if (line.startsWith('event:')) {
      eventName = _fieldValue(line, 6);
    }
    // `id:` and custom fields are ignored.
  }

  // Some servers omit the final blank line before closing the stream.
  if (dataLines.isNotEmpty) {
    yield SseEvent(event: eventName, data: dataLines.join('\n'));
  }
}

/// Parses a byte stream of newline-delimited JSON objects (Ollama style).
///
/// Empty lines and non-JSON keep-alive lines are skipped.
Stream<Map<String, dynamic>> jsonLines(Stream<List<int>> bytes) async* {
  final lines = bytes
      .cast<List<int>>()
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());

  await for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) yield decoded;
    } on FormatException {
      // Not JSON — ignore.
    }
  }
}

String _fieldValue(String line, int prefixLength) {
  var value = line.substring(prefixLength);
  if (value.startsWith(' ')) value = value.substring(1);
  return value;
}
