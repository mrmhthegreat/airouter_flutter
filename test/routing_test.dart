import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const AirouterLogger _quiet = AirouterLogger(level: AirouterLogLevel.none);

Airouter _client(
  ScriptedTransport transport,
  List<ProviderSpec> providers, {
  KeyVault? keyVault,
  QueueStore? queueStore,
  ConnectivityMonitor? connectivity,
  FailoverPolicy policy = const FailoverPolicy(),
  DateTime Function()? clock,
  String tenantId = 'default',
}) =>
    Airouter(
      config: AirouterConfig(
        providers: providers,
        failoverPolicy: policy,
        tenantId: tenantId,
        enableOfflineQueue: queueStore != null,
      ),
      transport: transport,
      keyVault: keyVault,
      queueStore: queueStore,
      connectivity: connectivity,
      clock: clock,
      logger: _quiet,
    );

ProviderSpec _gateway(String id, {int priority = 0}) =>
    ProviderSpec.openaiCompatible(
      id: id,
      baseUrl: 'https://$id.test/v1',
      models: const <String>['m'],
      priority: priority,
    );

TransportResponse _answer(String text, {String finishReason = 'stop'}) =>
    jsonResponse(<String, dynamic>{
      'choices': <dynamic>[
        <String, dynamic>{
          'message': <String, dynamic>{'content': text},
          'finish_reason': finishReason,
        },
      ],
    });

void main() {
  group('providers without an API key', () {
    test('are skipped, so the prompt is not sent to them', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[ProviderSpec.openai(), _gateway('backup', priority: 5)],
      );
      transport.enqueueResponse(_answer('hi'));

      final result = await client.generate(prompt: 'secret');

      expect(result.providerId, 'backup');
      expect(result.providerAttempts, 1);
      expect(transport.requests, hasLength(1));
      await client.dispose();
    });

    test('a clear message names them when nothing else is left', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[ProviderSpec.openai(), ProviderSpec.groq()],
      );

      await expectLater(
        client.generate(prompt: 'x'),
        throwsA(
          isA<NoProviderAvailableException>().having(
            (e) => e.message,
            'message',
            allOf(contains('openai'), contains('groq'), contains('API key')),
          ),
        ),
      );
      expect(transport.requests, isEmpty);
      await client.dispose();
    });

    test('are used as soon as a key is saved', () async {
      final transport = ScriptedTransport();
      final client = _client(transport, <ProviderSpec>[ProviderSpec.openai()]);
      await client.saveApiKey(providerId: 'openai', apiKey: ' sk-new\n');
      transport.enqueueResponse(_answer('hi'));

      await client.generate(prompt: 'x');

      expect(
        transport.requests.single.headers['authorization'],
        'Bearer sk-new',
      );
      await client.deleteApiKey(providerId: 'openai');
      await expectLater(
        client.generate(prompt: 'x'),
        throwsA(isA<NoProviderAvailableException>()),
      );
      await client.dispose();
    });

    test('are used when a header carries the credentials', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[
          ProviderSpec.openai(
            headers: const <String, String>{'Authorization': 'Bearer h'},
          ),
        ],
      );
      transport.enqueueResponse(_answer('hi'));

      expect((await client.generate(prompt: 'x')).text, 'hi');
      await client.dispose();
    });
  });

  group('failover', () {
    test('Retry-After pauses a provider after the first 429', () async {
      final transport = ScriptedTransport();
      final clock = FakeClock();
      final client = _client(
        transport,
        <ProviderSpec>[_gateway('a'), _gateway('b', priority: 1)],
        clock: clock.now,
      );
      transport.enqueueResponse(
        emptyResponse(
          status: 429,
          headers: const <String, String>{'retry-after': '60'},
        ),
      );
      transport.enqueueResponse(_answer('from b'));
      transport.enqueueResponse(_answer('from b again'));
      transport.enqueueResponse(_answer('from a'));

      expect((await client.generate(prompt: '1')).providerId, 'b');
      expect(client.providerStatus().first.available, isFalse);
      expect(
        client.providerStatus().first.cooldownRemaining,
        const Duration(seconds: 60),
      );
      expect((await client.generate(prompt: '2')).providerId, 'b');

      clock.advance(const Duration(seconds: 61));
      expect((await client.generate(prompt: '3')).providerId, 'a');
      await client.dispose();
    });

    test('a new key ends the pause', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[_gateway('a')],
        policy: const FailoverPolicy(failureThreshold: 1),
      );
      transport.enqueueResponse(emptyResponse(status: 401));
      await expectLater(
        client.generate(prompt: 'x'),
        throwsA(isA<AllProvidersFailedException>()),
      );
      expect(client.providerStatus().single.available, isFalse);

      await client.saveApiKey(providerId: 'a', apiKey: 'better');
      expect(client.providerStatus().single.available, isTrue);
      await client.dispose();
    });

    test('an empty answer moves on to the next provider', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[_gateway('a'), _gateway('b', priority: 1)],
      );
      transport.enqueueResponse(_answer('  '));
      transport.enqueueResponse(_answer('text'));

      final result = await client.generate(prompt: 'x');
      expect(result.providerId, 'b');
      await client.dispose();
    });

    test('an answer refused by a content filter is returned as it is',
        () async {
      final transport = ScriptedTransport();
      final client = _client(transport, <ProviderSpec>[_gateway('a')]);
      transport.enqueueResponse(_answer('', finishReason: 'content_filter'));

      final result = await client.generate(prompt: 'x');
      expect(result.text, isEmpty);
      expect(result.finishReason, 'content_filter');
      await client.dispose();
    });

    test('an empty stream moves on to the next provider', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[_gateway('a'), _gateway('b', priority: 1)],
      );
      transport.enqueueStream(
        sseStream(<String>[
          'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n',
          'data: [DONE]\n\n',
        ]),
      );
      transport.enqueueStream(
        sseStream(<String>[
          'data: {"choices":[{"delta":{"content":"ok"}}]}\n\n',
          'data: [DONE]\n\n',
        ]),
      );

      final events = await client.generateStream(prompt: 'x').toList();
      expect(events.whereType<AiDoneEvent>().single.providerId, 'b');
      await client.dispose();
    });

    test('streams follow failoverOnBadResponse too', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[_gateway('a'), _gateway('b', priority: 1)],
        policy: const FailoverPolicy(failoverOnBadResponse: false),
      );
      transport.enqueueResponse(emptyResponse(status: 400));

      await expectLater(
        client.generateStream(prompt: 'x').toList(),
        throwsA(isA<BadRequestException>()),
      );
      expect(transport.requests, hasLength(1));
      expect(client.providerStatus().first.consecutiveFailures, 0);
      await client.dispose();
    });
  });

  group('offline', () {
    test('a server on this device still answers', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[_gateway('cloud'), ProviderSpec.ollama()],
        connectivity: FakeConnectivityMonitor(online: false),
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'message': <String, dynamic>{'content': 'local'},
          'done': true,
          'done_reason': 'stop',
        }),
      );

      final result = await client.generate(prompt: 'x');
      expect(result.providerId, 'ollama');
      await client.dispose();
    });

    test('audio needs a connection', () async {
      final client = _client(
        ScriptedTransport(),
        <ProviderSpec>[_gateway('cloud')],
        connectivity: FakeConnectivityMonitor(online: false),
      );
      await expectLater(
        client.speak(text: 'x'),
        throwsA(isA<OfflineException>()),
      );
      await expectLater(
        client.transcribe(audio: Uint8List(1), filename: 'a.mp3'),
        throwsA(isA<OfflineException>()),
      );
      await client.dispose();
    });
  });

  group('offline queue', () {
    Generation done(String text) => Generation(
          text: text,
          providerId: 'p',
          model: 'm',
          latency: Duration.zero,
        );

    test('two flushes at once run a job once', () async {
      var runs = 0;
      final gate = Completer<void>();
      final queue = OfflineQueue(
        store: InMemoryQueueStore(),
        executor: (job) async {
          runs++;
          await gate.future;
          return done('ok');
        },
        bus: AirouterEventBus(),
        logger: _quiet,
      );
      await queue.enqueue(prompt: 'p', tenantId: 't');

      final first = queue.flush();
      final second = queue.flush();
      gate.complete();
      await Future.wait(<Future<void>>[first, second]);

      expect(runs, 1);
    });

    test('losing the connection does not use up attempts', () async {
      final store = InMemoryQueueStore();
      var runs = 0;
      final queue = OfflineQueue(
        store: store,
        executor: (job) async {
          runs++;
          throw const OfflineException('gone');
        },
        bus: AirouterEventBus(),
        logger: _quiet,
      );
      await queue.enqueue(prompt: 'a', tenantId: 't');
      await queue.enqueue(prompt: 'b', tenantId: 't');

      await queue.flush();

      expect(runs, 1);
      final pending = await store.pending();
      expect(pending.map((job) => job.attempts), <int>[0, 0]);
    });

    test('a job waits while no provider is available', () async {
      final store = InMemoryQueueStore();
      final queue = OfflineQueue(
        store: store,
        executor: (job) async =>
            throw const NoProviderAvailableException('all paused'),
        bus: AirouterEventBus(),
        logger: _quiet,
      );
      await queue.enqueue(prompt: 'a', tenantId: 't');
      await queue.flush();
      expect((await store.pending()).single.attempts, 0);
    });

    test('the answer arrives with the event, for this tenant only', () async {
      final transport = ScriptedTransport();
      final store = InMemoryQueueStore();
      final client = _client(
        transport,
        <ProviderSpec>[_gateway('a')],
        queueStore: store,
        tenantId: 'mine',
      );
      await pumpEventQueue();
      final events = <AirouterEvent>[];
      final sub = client.events.listen(events.add);
      await store.enqueue(
        QueuedRequest(
          createdAt: DateTime.now(),
          tenantId: 'other',
          prompt: 'not mine',
        ),
      );
      await client.enqueue(prompt: 'mine');
      expect(await client.pendingRequests(), hasLength(1));

      transport.enqueueResponse(_answer('the answer'));
      await client.flushQueue();
      await pumpEventQueue();
      await sub.cancel();

      final event = events.whereType<QueueJobEvent>().single;
      expect(event.outcome, QueueJobOutcome.completed);
      expect(event.result!.text, 'the answer');
      expect((await store.pending()).single.tenantId, 'other');
      await client.dispose();
    });
  });

  group('audio', () {
    test('Groq speaks with its own model, voice and WAV', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[ProviderSpec.groq(apiKey: 'k')],
      );
      transport.enqueueResponse(
        TransportResponse(statusCode: 200, body: Uint8List(4)),
      );

      final speech = await client.speak(text: 'Hello');

      final body = transport.requests.single.jsonBody!;
      expect(body['model'], 'canopylabs/orpheus-v1-english');
      expect(body['voice'], 'tara');
      expect(body['response_format'], 'wav');
      expect(speech.format, SpeechFormat.wav);
      await client.dispose();
    });

    test('Gemini speech is returned as a WAV file', () async {
      final transport = ScriptedTransport();
      final adapter = GeminiAdapter(
        spec: ProviderSpec.gemini(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'candidates': <dynamic>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'parts': <dynamic>[
                  <String, dynamic>{
                    'inlineData': <String, dynamic>{
                      'mimeType': 'audio/L16;codec=pcm;rate=24000',
                      'data': base64Encode(<int>[1, 2, 3, 4]),
                    },
                  },
                ],
              },
            },
          ],
        }),
      );

      final speech = await adapter.speak(const SpeechRequest(text: 'Hello'));

      expect(speech.voice, 'Kore');
      expect(speech.contentType, 'audio/wav');
      expect(String.fromCharCodes(speech.audio, 0, 4), 'RIFF');
      expect(speech.audio, hasLength(48));
      expect(
        transport.requests.single.url.path,
        endsWith('gemini-3.8-flash-tts:generateContent'),
      );
    });

    test('a Gemini answer without audio is a provider failure', () async {
      final transport = ScriptedTransport();
      final adapter = GeminiAdapter(
        spec: ProviderSpec.gemini(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueResponse(jsonResponse(<String, dynamic>{}));
      await expectLater(
        adapter.speak(const SpeechRequest(text: 'Hello')),
        throwsA(isA<ProviderServerException>()),
      );
    });

    test('providers without audio models are not asked', () async {
      final client = _client(
        ScriptedTransport(),
        <ProviderSpec>[
          ProviderSpec.mistral(apiKey: 'k'),
          ProviderSpec.deepseek(apiKey: 'k'),
        ],
      );
      expect(client.providerStatus().first.supportsSpeech, isFalse);
      expect(client.providerStatus().first.supportsTranscription, isFalse);
      await expectLater(
        client.speak(text: 'x'),
        throwsA(isA<UnsupportedCapabilityException>()),
      );
      await expectLater(
        client.transcribe(audio: Uint8List(1), filename: 'a.mp3'),
        throwsA(isA<UnsupportedCapabilityException>()),
      );
      await client.dispose();
    });

    test('Groq transcribes with Whisper', () async {
      final transport = ScriptedTransport();
      final client = _client(
        transport,
        <ProviderSpec>[ProviderSpec.groq(apiKey: 'k')],
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{'text': 'hello'}),
      );

      final result = await client.transcribe(
        audio: Uint8List.fromList(<int>[1]),
        filename: 'a.mp3',
        language: 'en',
      );

      expect(result.text, 'hello');
      expect(result.model, 'whisper-large-v3-turbo');
      expect(
        utf8.decode(transport.requests.single.byteBody!),
        contains('name="language"'),
      );
      await client.dispose();
    });
  });

  group('adapters', () {
    TextCompletionRequest request(String model, GenerationOptions options) =>
        TextCompletionRequest(
          messages: const <AiMessage>[AiMessage.user('x')],
          model: model,
          options: options,
        );

    test('OpenAI reasoning models get no temperature', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'k'),
        transport: transport,
      );
      const warm = GenerationOptions(temperature: 0.2, topP: 0.9);
      const noReasoning = GenerationOptions(
        temperature: 0.2,
        providerExtras: <String, dynamic>{'reasoning_effort': 'none'},
      );
      for (var i = 0; i < 3; i++) {
        transport.enqueueResponse(_answer('ok'));
      }

      await adapter.complete(request('gpt-6-luna', warm));
      await adapter.complete(request('gpt-6-luna', noReasoning));
      await adapter.complete(request('gpt-4.1', warm));

      final bodies = <Map<String, dynamic>>[
        for (final sent in transport.requests) sent.jsonBody!,
      ];
      expect(bodies[0].containsKey('temperature'), isFalse);
      expect(bodies[0].containsKey('top_p'), isFalse);
      expect(bodies[1]['temperature'], 0.2);
      expect(bodies[2]['temperature'], 0.2);
    });

    test('a stream that breaks off is a failure, not a short answer',
        () async {
      final transport = ScriptedTransport();
      final openai = OpenAiAdapter(spec: _gateway('a'), transport: transport);
      final gemini = GeminiAdapter(
        spec: ProviderSpec.gemini(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueStream(
        sseStream(<String>[
          'data: {"choices":[{"delta":{"content":"Half an"}}]}\n\n',
        ]),
      );
      transport.enqueueStream(
        sseStream(<String>[
          'data: {"candidates":[{"content":{"parts":[{"text":"Ha"}]}}]}\n\n',
        ]),
      );

      for (final adapter in <ProviderAdapter>[openai, gemini]) {
        await expectLater(
          adapter
              .streamComplete(request('m', const GenerationOptions()))
              .toList(),
          throwsA(isA<ProviderServerException>()),
        );
      }
    });

    test('Gemini thoughts are left out and refused prompts are marked',
        () async {
      final transport = ScriptedTransport();
      final adapter = GeminiAdapter(
        spec: ProviderSpec.gemini(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'candidates': <dynamic>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'parts': <dynamic>[
                  <String, dynamic>{'text': 'hmm', 'thought': true},
                  <String, dynamic>{'text': 'Answer'},
                ],
              },
              'finishReason': 'STOP',
            },
          ],
        }),
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'promptFeedback': <String, dynamic>{'blockReason': 'SAFETY'},
        }),
      );
      const options = GenerationOptions();

      final answer = await adapter.complete(request('m', options));
      final refused = await adapter.complete(request('m', options));

      expect(answer.text, 'Answer');
      expect(refused.finishReason, 'content_filter');
    });
  });
}
