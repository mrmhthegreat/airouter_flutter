import 'dart:convert';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('sseEvents', () {
    test('parses data events separated by blank lines', () async {
      final events = await sseEvents(
        Stream<List<int>>.fromIterable([
          utf8.encode('data: {"a":1}\n\ndata: {"a":2}\n\n'),
        ]),
      ).toList();

      expect(events, hasLength(2));
      expect(events[0].data, '{"a":1}');
      expect(events[1].data, '{"a":2}');
      expect(events[0].event, isNull);
    });

    test('parses the event field', () async {
      final events = await sseEvents(
        Stream<List<int>>.fromIterable([
          utf8.encode('event: content_block_delta\ndata: {"x":1}\n\n'),
        ]),
      ).toList();

      expect(events.single.event, 'content_block_delta');
    });

    test('joins multi-line data with newlines', () async {
      final events = await sseEvents(
        Stream<List<int>>.fromIterable([
          utf8.encode('data: line1\ndata: line2\n\n'),
        ]),
      ).toList();

      expect(events.single.data, 'line1\nline2');
    });

    test('skips comments and heartbeats', () async {
      final events = await sseEvents(
        Stream<List<int>>.fromIterable([
          utf8.encode(': keep-alive\n\ndata: real\n\n'),
        ]),
      ).toList();

      expect(events, hasLength(1));
      expect(events.single.data, 'real');
    });

    test('handles CRLF line endings', () async {
      final events = await sseEvents(
        Stream<List<int>>.fromIterable([
          utf8.encode('data: {"a":1}\r\n\r\ndata: [DONE]\r\n\r\n'),
        ]),
      ).toList();

      expect(events.map((e) => e.data), ['{"a":1}', '[DONE]']);
    });

    test('handles chunks split mid-line', () async {
      final events = await sseEvents(
        Stream<List<int>>.fromIterable([
          utf8.encode('data: {"a"'),
          utf8.encode(':1}\n'),
          utf8.encode('\ndata: tail'),
        ]),
      ).toList();

      expect(events, hasLength(2));
      expect(events[0].data, '{"a":1}');
      expect(events[1].data, 'tail');
    });

    test('strips exactly one leading space after the colon', () async {
      final events = await sseEvents(
        Stream<List<int>>.fromIterable([
          utf8.encode('data:  two spaces\n\n'),
        ]),
      ).toList();

      expect(events.single.data, ' two spaces');
    });
  });

  group('jsonLines', () {
    test('parses newline-delimited JSON objects', () async {
      final lines = await jsonLines(
        Stream<List<int>>.fromIterable([
          utf8.encode('{"a":1}\n{"a":2}\n'),
        ]),
      ).toList();

      expect(lines, hasLength(2));
      expect(lines[1]['a'], 2);
    });

    test('skips empty and non-JSON lines', () async {
      final lines = await jsonLines(
        Stream<List<int>>.fromIterable([
          utf8.encode('\nnot json\n{"ok":true}\n'),
        ]),
      ).toList();

      expect(lines, hasLength(1));
      expect(lines.single['ok'], isTrue);
    });
  });
}
