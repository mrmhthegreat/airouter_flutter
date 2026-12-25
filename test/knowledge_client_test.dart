import 'dart:convert';
import 'dart:typed_data';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const Map<String, dynamic> _answer = <String, dynamic>{
  'answer': '25 days [1].',
  'citations': <dynamic>[
    <String, dynamic>{
      'n': 1,
      'file': 'leave.pdf',
      'page': 2,
      'section': 'Leave',
      'text': 'Full-time staff get 25 days.',
      'cited': true,
    },
    <String, dynamic>{'n': 2, 'file': 'b.md', 'text': 'x', 'cited': false},
  ],
  'grounded': true,
  'verified': <String, dynamic>{'passed': true},
  'degraded': 'searched by words only',
};

void main() {
  late ScriptedTransport transport;
  late KnowledgeClient client;

  setUp(() {
    transport = ScriptedTransport();
    client = KnowledgeClient(
      serverUrl: 'https://ai.example.com/',
      apiKey: 'air_x',
      transport: transport,
    );
  });

  tearDown(() => client.close());

  test('create accepts a knowledge base that is there already', () async {
    transport.enqueueResponse(
      jsonResponse(<String, dynamic>{'id': 'docs'}, status: 201),
    );
    transport.enqueueResponse(
      jsonResponse(<String, dynamic>{'error': 'exists'}, status: 409),
    );

    await client.create(id: 'docs', name: 'Docs');
    await client.create(id: 'docs', name: 'Docs');

    final request = transport.requests.first;
    expect(request.url.toString(), 'https://ai.example.com/v1/knowledge');
    expect(request.headers['authorization'], 'Bearer air_x');
    expect(request.jsonBody, <String, dynamic>{'id': 'docs', 'name': 'Docs'});
  });

  test('server errors become typed exceptions with their message', () async {
    transport.enqueueResponse(
      jsonResponse(<String, dynamic>{'error': 'invalid key'}, status: 401),
    );
    await expectLater(
      client.create(id: 'docs', name: 'Docs'),
      throwsA(
        isA<ProviderAuthException>()
            .having((e) => e.message, 'message', 'invalid key'),
      ),
    );
  });

  test('addText, addUrl and addFile report what happened', () async {
    TransportResponse added(Map<String, dynamic> result) =>
        jsonResponse(<String, dynamic>{
          'added': 1,
          'failed': 0,
          'results': <dynamic>[result],
        });
    transport.enqueueResponse(
      added(<String, dynamic>{'file': 'a.md', 'chunks': 2, 'note': 'by words'}),
    );
    transport.enqueueResponse(
      added(<String, dynamic>{'file': 'https://x.test', 'skipped': true}),
    );
    transport.enqueueResponse(
      added(<String, dynamic>{'file': 'b.pdf', 'error': 'no text'}),
    );

    final text = await client.addText(
      kb: 'docs',
      name: 'a.md',
      text: '# A',
      labels: const <String, String>{'team': 'hr'},
    );
    final page = await client.addUrl(kb: 'docs', url: 'https://x.test');
    final file = await client.addFile(
      kb: 'docs',
      filename: 'b.pdf',
      bytes: Uint8List.fromList(<int>[37, 80, 68, 70]),
      labels: const <String, String>{'team': 'hr'},
    );

    expect(text.chunks, 2);
    expect(text.note, 'by words');
    expect(text.isOk, isTrue);
    expect(page.skipped, isTrue);
    expect(file.isOk, isFalse);
    expect(file.toString(), contains('no text'));

    expect(
      transport.requests.first.url.path,
      '/v1/knowledge/docs/documents',
    );
    expect(
      transport.requests.first.jsonBody!['meta'],
      <String, String>{'team': 'hr'},
    );
    final upload = utf8.decode(transport.requests.last.byteBody!);
    expect(upload, contains('name="files"; filename="b.pdf"'));
    expect(upload, contains('{"team":"hr"}'));
  });

  test('ask returns the answer with its sources', () async {
    transport.enqueueResponse(jsonResponse(_answer));

    final answer = await client.ask(
      kb: 'docs',
      question: 'How much leave?',
      verify: true,
      filter: const <String, String>{'team': 'hr'},
      conversationId: 'c1',
      instructions: 'Be brief',
    );

    expect(answer.text, '25 days [1].');
    expect(answer.grounded, isTrue);
    expect(answer.verified, isTrue);
    expect(answer.degraded, isNotNull);
    expect(answer.sources, hasLength(2));
    expect(answer.sources.last.page, isNull);
    final source = answer.citedSources.single;
    expect(source.file, 'leave.pdf');
    expect(source.page, 2);
    expect(source.section, 'Leave');
    expect('$answer $source', contains('leave.pdf'));
    expect(transport.requests.single.jsonBody, <String, dynamic>{
      'kb': 'docs',
      'question': 'How much leave?',
      'verify': true,
      'filter': <String, String>{'team': 'hr'},
      'conversation_id': 'c1',
      'instructions': 'Be brief',
    });
  });

  test('an answer that is not JSON is reported', () async {
    transport.enqueueResponse(
      TransportResponse(statusCode: 200, body: utf8.encode('<html>')),
    );
    await expectLater(
      client.ask(kb: 'docs', question: 'x'),
      throwsA(isA<ProviderServerException>()),
    );
  });

  group('askStream', () {
    test('passes the text on and ends with the answer', () async {
      transport.enqueueStream(
        sseStream(<String>[
          'event: sources\ndata: {"citations":[]}\n\n',
          'event: token\ndata: {"text":"25 "}\n\n',
          'event: token\ndata: {"text":"days [1]."}\n\n',
          'event: done\ndata: ${jsonEncode(_answer)}\n\n',
        ]),
      );

      final events =
          await client.askStream(kb: 'docs', question: 'Leave?').toList();

      final text =
          events.whereType<KnowledgeTextEvent>().map((e) => e.text).join();
      expect(text, '25 days [1].');
      expect(events.last, isA<KnowledgeDoneEvent>());
      final done = events.last as KnowledgeDoneEvent;
      expect(done.answer.citedSources, hasLength(1));
      expect(transport.requests.single.jsonBody!['stream'], isTrue);
    });

    test('errors and broken connections are thrown', () async {
      transport.enqueueStream(
        sseStream(<String>['event: error\ndata: {"error":"all busy"}\n\n']),
      );
      transport.enqueueStream(
        sseStream(<String>['event: token\ndata: {"text":"25"}\n\n']),
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{'error': 'no such kb'}, status: 404),
      );

      Future<void> ask() =>
          client.askStream(kb: 'docs', question: 'x').toList();
      await expectLater(
        ask(),
        throwsA(
          isA<ProviderServerException>()
              .having((e) => e.message, 'message', 'all busy'),
        ),
      );
      await expectLater(ask(), throwsA(isA<ProviderServerException>()));
      await expectLater(ask(), throwsA(isA<BadRequestException>()));
    });
  });
}
