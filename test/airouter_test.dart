import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

ProviderSpec _openAiSpec({int priority = 0}) => ProviderSpec.openai(
      id: 'openai',
      apiKey: 'sk-test',
      priority: priority,
      models: const <String>['gpt-4o-mini'],
    );

ProviderSpec _backupSpec() => ProviderSpec.openaiCompatible(
      id: 'backup-gateway',
      baseUrl: 'https://backup.test/v1',
      models: const <String>['gpt-4o-mini'],
      priority: 5,
    );

Map<String, dynamic> _openAiBody({String content = 'Hello!'}) =>
    <String, dynamic>{
      'choices': <dynamic>[
        <String, dynamic>{
          'message': <String, dynamic>{'role': 'assistant', 'content': content},
          'finish_reason': 'stop',
        },
      ],
      'usage': <String, dynamic>{
        'prompt_tokens': 10,
        'completion_tokens': 5,
        'total_tokens': 15,
      },
    };

Airouter _router(
  ScriptedTransport transport, {
  List<ProviderSpec> providers = const <ProviderSpec>[],
  KeyVault? keyVault,
  UsageStore? usageStore,
  QueueStore? queueStore,
  ConnectivityMonitor? connectivity,
  DateTime Function()? clock,
  FailoverPolicy policy = const FailoverPolicy(),
  bool enableOfflineQueue = false,
}) =>
    Airouter(
      config: AirouterConfig(
        providers: providers,
        failoverPolicy: policy,
        enableOfflineQueue: enableOfflineQueue,
      ),
      transport: transport,
      keyVault: keyVault,
      usageStore: usageStore,
      queueStore: queueStore,
      connectivity: connectivity,
      clock: clock,
      logger: const AirouterLogger(level: AirouterLogLevel.none),
    );

void main() {
  group('Airouter.generate', () {
    test('routes to the primary provider and records usage', () async {
      final transport = ScriptedTransport();
      final usage = InMemoryUsageStore();
      final events = <AirouterEvent>[];
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _groqSpec()],
        usageStore: usage,
      );
      final sub = router.events.listen(events.add);
      transport.enqueueResponse(jsonResponse(_openAiBody()));

      final result = await router.generate(prompt: 'Hello');

      await pumpEventQueue();
      await sub.cancel();

      expect(result.text, 'Hello!');
      expect(result.providerId, 'openai');
      expect(result.model, 'gpt-4o-mini');
      expect(result.usage.totalTokens, 15);
      expect(result.providerAttempts, 1);

      expect(
        transport.requests.single.url.toString(),
        'https://api.openai.com/v1/chat/completions',
      );
      final messages =
          transport.requests.single.jsonBody!['messages'] as List<dynamic>;
      expect(messages.first['content'], 'Hello');

      expect(usage.length, 1);
      final record = (await usage.query()).single;
      expect(record.providerId, 'openai');
      expect(record.success, isTrue);
      expect(record.promptTokens, 10);
      expect(record.tenantId, 'default');

      expect(events.whereType<RequestCompletedEvent>(), hasLength(1));
      expect(
        events.whereType<RequestCompletedEvent>().single.success,
        isTrue,
      );
      await router.dispose();
    });

    test('fails over to the backup provider on 5xx', () async {
      final transport = ScriptedTransport();
      final usage = InMemoryUsageStore();
      final events = <AirouterEvent>[];
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _backupSpec()],
        usageStore: usage,
      );
      final sub = router.events.listen(events.add);

      transport.enqueueResponse(
        jsonResponse(
          <String, dynamic>{
            'error': <String, dynamic>{'message': 'upstream exploded'},
          },
          status: 500,
        ),
      );
      transport.enqueueResponse(
        jsonResponse(_openAiBody(content: 'From backup')),
      );

      final result = await router.generate(prompt: 'Hello');
      await pumpEventQueue();
      await sub.cancel();

      expect(result.providerId, 'backup-gateway');
      expect(result.text, 'From backup');
      expect(result.providerAttempts, 2);
      expect(transport.requests, hasLength(2));
      expect(
        transport.requests.last.url.toString(),
        'https://backup.test/v1/chat/completions',
      );

      expect(events.whereType<FailoverEvent>(), hasLength(1));
      expect(events.whereType<ProviderFailedEvent>(), hasLength(1));
      expect(
        events.whereType<FailoverEvent>().single.fromProviderId,
        'openai',
      );

      final record = (await usage.query()).single;
      expect(record.providerId, 'backup-gateway');
      expect(record.success, isTrue);
      expect(record.attempts, 2);
      await router.dispose();
    });

    test('auth errors skip to the next provider', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _backupSpec()],
      );
      transport.enqueueResponse(
        jsonResponse(
          <String, dynamic>{
            'error': <String, dynamic>{'message': 'bad key'},
          },
          status: 401,
        ),
      );
      transport.enqueueResponse(jsonResponse(_openAiBody(content: 'ok')));

      final result = await router.generate(prompt: 'Hello');
      expect(result.providerId, 'backup-gateway');
      await router.dispose();
    });

    test('all providers failing surfaces every cause', () async {
      final transport = ScriptedTransport();
      final usage = InMemoryUsageStore();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _backupSpec()],
        usageStore: usage,
      );
      transport.enqueueResponse(emptyResponse(status: 500));
      transport.enqueueResponse(
        jsonResponse(
          <String, dynamic>{
            'error': <String, dynamic>{'message': 'quota'},
          },
          status: 429,
          headers: const <String, String>{'retry-after': '3'},
        ),
      );

      await expectLater(
        router.generate(prompt: 'Hello'),
        throwsA(
          isA<AllProvidersFailedException>()
              .having((e) => e.failures, 'failures', hasLength(2))
              .having(
                (e) => e.failures.first,
                'first failure',
                isA<ProviderServerException>(),
              )
              .having(
                (e) => e.failures.last,
                'last failure',
                isA<RateLimitedException>(),
              ),
        ),
      );

      final record = (await usage.query()).single;
      expect(record.success, isFalse);
      expect(record.errorCode, 'AllProvidersFailedException');
      expect(record.attempts, 2);
      await router.dispose();
    });

    test('request-fatal policy surfaces 4xx immediately', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _backupSpec()],
        policy: const FailoverPolicy(failoverOnBadResponse: false),
      );
      transport.enqueueResponse(
        jsonResponse(
          <String, dynamic>{'message': 'unsupported parameter'},
          status: 400,
        ),
      );

      await expectLater(
        router.generate(prompt: 'Hello'),
        throwsA(isA<BadRequestException>()),
      );
      expect(transport.requests, hasLength(1));
      await router.dispose();
    });

    test('offline devices get an OfflineException', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
        connectivity: FakeConnectivityMonitor(online: false),
      );

      await expectLater(
        router.generate(prompt: 'Hello'),
        throwsA(isA<OfflineException>()),
      );
      expect(transport.requests, isEmpty);
      await router.dispose();
    });

    test('model routing picks the provider that offers the model', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _groqSpec()],
      );
      transport.enqueueResponse(jsonResponse(_openAiBody(content: 'moi')));

      final result = await router.generate(
        prompt: 'Hello',
        model: 'llama-3.3-70b-versatile',
      );

      expect(result.providerId, 'groq');
      expect(result.model, 'llama-3.3-70b-versatile');
      expect(
        transport.requests.single.url.toString(),
        'https://api.groq.com/openai/v1/chat/completions',
      );
      await router.dispose();
    });

    test('unknown models fail fast with a clear message', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _groqSpec()],
      );

      await expectLater(
        router.generate(prompt: 'Hello', model: 'nope-9'),
        throwsA(
          isA<NoProviderAvailableException>()
              .having((e) => e.message, 'message', contains('nope-9')),
        ),
      );
      expect(transport.requests, isEmpty);
      await router.dispose();
    });

    test('failoverEnabled=false pins the request to the first provider',
        () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _backupSpec()],
      );
      transport.enqueueResponse(emptyResponse(status: 500));

      await expectLater(
        router.generate(
          prompt: 'Hello',
          options: const GenerationOptions(failoverEnabled: false),
        ),
        throwsA(isA<AllProvidersFailedException>()),
      );
      expect(transport.requests, hasLength(1));
      await router.dispose();
    });
  });

  group('Airouter.generateStream', () {
    List<String> sseChunks() => <String>[
          'data: {"choices":[{"delta":{"content":"He"}}]}\n\n',
          'data: {"choices":[{"delta":{"content":"llo"}}]}\n\n',
          'data: {"choices":[{"delta":{},"finish_reason":"stop"}],'
              '"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}\n\n',
          'data: [DONE]\n\n',
        ];

    test('streams deltas and completion metadata', () async {
      final transport = ScriptedTransport();
      final usage = InMemoryUsageStore();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
        usageStore: usage,
      );
      transport.enqueueStream(sseStream(sseChunks()));

      final events = await router.generateStream(prompt: 'Hi').toList();

      final deltas = events.whereType<AiDeltaEvent>().toList();
      expect(deltas.map((d) => d.text).join(), 'Hello');

      final done = events.whereType<AiDoneEvent>().single;
      expect(done.providerId, 'openai');
      expect(done.model, 'gpt-4o-mini');
      expect(done.attempts, 1);
      expect(done.usage!.totalTokens, 5);
      expect(done.finishReason, 'stop');

      final record = (await usage.query()).single;
      expect(record.success, isTrue);
      expect(record.totalTokens, 5);
      await router.dispose();
    });

    test('fails over silently before the first token', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _backupSpec()],
      );
      transport.enqueueStream(
        TransportStream(
          statusCode: 500,
          bytes: Stream<List<int>>.value(
            utf8.encode('{"error":{"message":"down"}}'),
          ),
        ),
      );
      transport.enqueueStream(
        sseStream(<String>[
          'data: {"choices":[{"delta":{"content":"Backup"}}]}\n\n',
          'data: [DONE]\n\n',
        ]),
      );

      final events = await router.generateStream(prompt: 'Hi').toList();

      expect(
        events.whereType<AiDeltaEvent>().map((d) => d.text).join(),
        'Backup',
      );
      final done = events.whereType<AiDoneEvent>().single;
      expect(done.providerId, 'backup-gateway');
      expect(done.attempts, 2);
      expect(transport.requests, hasLength(2));
      await router.dispose();
    });

    test('surfaces errors that arrive after the first token', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
      );
      Stream<List<int>> dyingStream() async* {
        yield utf8.encode(
          'data: {"choices":[{"delta":{"content":"He"}}]}\n\n',
        );
        throw const AirouterNetworkException('socket died');
      }

      transport.enqueueStreamBytes(dyingStream());

      final events = <AiStreamEvent>[];
      Object? thrown;
      final finished = Completer<void>();
      final sub = router.generateStream(prompt: 'Hi').listen(
            events.add,
            onError: (Object error) => thrown = error,
            onDone: finished.complete,
          );
      await finished.future;
      await sub.cancel();

      expect(events.whereType<AiDeltaEvent>(), hasLength(1));
      expect(thrown, isA<AirouterException>());
      await router.dispose();
    });

    test('offline devices cannot stream', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
        connectivity: FakeConnectivityMonitor(online: false),
      );

      await expectLater(
        router.generateStream(prompt: 'Hi').toList(),
        throwsA(isA<OfflineException>()),
      );
      await router.dispose();
    });
  });

  group('Airouter.generateJson', () {
    test('parses plain and fenced JSON and enables JSON mode', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
      );
      transport.enqueueResponse(
        jsonResponse(
          _openAiBody(content: '```json\n{"answer": 42}\n```'),
        ),
      );

      final result = await router.generateJson(prompt: 'pick a number');

      expect(result, <String, dynamic>{'answer': 42});
      final body = transport.requests.single.jsonBody!;
      expect(
        body['response_format'],
        <String, dynamic>{'type': 'json_object'},
      );
      final messages = body['messages'] as List<dynamic>;
      expect(
        (messages.first as Map<String, dynamic>)['role'],
        'system',
      );
      expect(
        (messages.first as Map<String, dynamic>)['content'],
        contains('JSON'),
      );
      await router.dispose();
    });

    test('extracts JSON surrounded by prose', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
      );
      transport.enqueueResponse(
        jsonResponse(
          _openAiBody(content: 'Sure! Here it is: {"a": 1} hope it helps'),
        ),
      );

      final result = await router.generateJson(prompt: 'x');
      expect(result, <String, dynamic>{'a': 1});
      await router.dispose();
    });

    test('invalid output raises JsonParsingException with the raw text',
        () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
      );
      transport.enqueueResponse(
        jsonResponse(_openAiBody(content: 'no json here at all')),
      );

      await expectLater(
        router.generateJson(prompt: 'x'),
        throwsA(
          isA<JsonParsingException>()
              .having((e) => e.raw, 'raw', 'no json here at all'),
        ),
      );
      await router.dispose();
    });
  });

  group('Airouter.speak', () {
    test('routes to speech-capable providers with failover', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec(), _backupSpec()],
      );
      transport.enqueueResponse(
        jsonResponse(
          <String, dynamic>{
            'error': <String, dynamic>{'message': 'tts down'},
          },
          status: 503,
        ),
      );
      transport.enqueueResponse(
        TransportResponse(
          statusCode: 200,
          headers: const <String, String>{'content-type': 'audio/mpeg'},
          body: Uint8List.fromList(<int>[5, 6]),
        ),
      );

      final speech = await router.speak(text: 'Hello', voice: 'nova');

      expect(speech.audio, <int>[5, 6]);
      expect(
        transport.requests.last.url.toString(),
        'https://backup.test/v1/audio/speech',
      );
      expect(transport.requests.last.jsonBody!['voice'], 'nova');
      await router.dispose();
    });

    test('throws UnsupportedCapabilityException when nobody can speak',
        () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[
          ProviderSpec.ollama(models: const <String>['llama3.2']),
        ],
      );

      await expectLater(
        router.speak(text: 'Hello'),
        throwsA(isA<UnsupportedCapabilityException>()),
      );
      expect(transport.requests, isEmpty);
      await router.dispose();
    });
  });

  group('Airouter.providerStatus and usage', () {
    test('status reflects cooldown after repeated failures', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
      );
      for (var i = 0; i < 3; i++) {
        transport.enqueueResponse(emptyResponse(status: 500));
        await expectLater(
          router.generate(prompt: 'x'),
          throwsA(isA<AllProvidersFailedException>()),
        );
      }

      final status = router.providerStatus().single;
      expect(status.id, 'openai');
      expect(status.kind, ProviderKind.openai);
      expect(status.available, isFalse);
      expect(status.consecutiveFailures, 3);
      expect(status.cooldownRemaining, isNotNull);
      expect(status.supportsSpeech, isTrue);

      // Half-open after the tier-0 cooldown expires.
      // (A controlled clock is not wired here; just assert the fields exist.)
      expect(status.defaultModel, 'gpt-4o-mini');
      await router.dispose();
    });

    test('usageSummary aggregates tenants', () async {
      final transport = ScriptedTransport();
      final usage = InMemoryUsageStore();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
        usageStore: usage,
      );
      transport.enqueueResponse(jsonResponse(_openAiBody()));
      transport.enqueueResponse(jsonResponse(_openAiBody()));
      await router.generate(prompt: 'one');
      await router.generate(prompt: 'two');

      final summary = await router.usageSummary();
      expect(summary.totalRequests, 2);
      expect(summary.totalTokens, 30);
      expect(summary.byProvider['openai']!.requests, 2);

      final records = await router.usageRecords(limit: 1);
      expect(records, hasLength(1));
      await router.dispose();
    });

    test('usage tracking can be disabled', () async {
      final transport = ScriptedTransport();
      final usage = InMemoryUsageStore();
      final router = Airouter(
        config: AirouterConfig(
          providers: <ProviderSpec>[_openAiSpec()],
          trackUsage: false,
        ),
        transport: transport,
        usageStore: usage,
        logger: const AirouterLogger(level: AirouterLogLevel.none),
      );
      transport.enqueueResponse(jsonResponse(_openAiBody()));

      await router.generate(prompt: 'x');
      expect(usage.length, 0);
      await router.dispose();
    });
  });

  group('Airouter config validation', () {
    test('rejects an empty provider chain', () {
      expect(
        () => Airouter(
          config: const AirouterConfig(providers: <ProviderSpec>[]),
          logger: const AirouterLogger(level: AirouterLogLevel.none),
        ),
        throwsArgumentError,
      );
    });

    test('rejects duplicate provider ids', () {
      expect(
        () => Airouter(
          config: AirouterConfig(
            providers: <ProviderSpec>[_openAiSpec(), _openAiSpec()],
          ),
          logger: const AirouterLogger(level: AirouterLogLevel.none),
        ),
        throwsArgumentError,
      );
    });
  });

  group('Airouter offline queue', () {
    test('parks prompts offline and flushes on reconnect', () async {
      final transport = ScriptedTransport();
      final usage = InMemoryUsageStore();
      final queueStore = InMemoryQueueStore();
      final connectivity = FakeConnectivityMonitor(online: false);
      final events = <AirouterEvent>[];

      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
        usageStore: usage,
        queueStore: queueStore,
        connectivity: connectivity,
        enableOfflineQueue: true,
      );
      await pumpEventQueue(); // let the auto-flush subscription attach
      final sub = router.events.listen(events.add);

      final jobId = await router.enqueue(prompt: 'Queued hello');
      expect(jobId, greaterThan(0));
      expect((await router.pendingRequests()), hasLength(1));

      transport.enqueueResponse(jsonResponse(_openAiBody(content: 'queued!')));
      connectivity.setOnline(true);
      await pumpEventQueue();
      await pumpEventQueue();
      await sub.cancel();

      expect((await router.pendingRequests()), isEmpty);
      expect(usage.length, 1);
      expect(
        events.whereType<QueueJobEvent>().single.outcome,
        QueueJobOutcome.completed,
      );
      await router.dispose();
      await connectivity.dispose();
    });

    test('drops jobs after exhausting retries', () async {
      final transport = ScriptedTransport();
      final queueStore = InMemoryQueueStore();
      final connectivity = FakeConnectivityMonitor();
      final events = <AirouterEvent>[];

      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
        queueStore: queueStore,
        connectivity: connectivity,
        enableOfflineQueue: true,
      );
      await pumpEventQueue();
      final sub = router.events.listen(events.add);

      await router.enqueue(prompt: 'doomed');
      for (var i = 0; i < 3; i++) {
        transport.enqueueResponse(emptyResponse(status: 500));
        await router.flushQueue();
      }
      await pumpEventQueue();
      await sub.cancel();

      expect((await router.pendingRequests()), isEmpty);
      expect(queueStore.all.single.status, 'failed');
      expect(
        events.whereType<QueueJobEvent>().last.outcome,
        QueueJobOutcome.dropped,
      );
      await router.dispose();
      await connectivity.dispose();
    });

    test('enqueue throws when the queue is not configured', () async {
      final transport = ScriptedTransport();
      final router = _router(
        transport,
        providers: <ProviderSpec>[_openAiSpec()],
      );

      await expectLater(
        router.enqueue(prompt: 'x'),
        throwsA(isA<UnsupportedCapabilityException>()),
      );
      await router.dispose();
    });
  });
}

ProviderSpec _groqSpec() => ProviderSpec.groq(
      apiKey: 'gsk-test',
      priority: 1,
      models: const <String>['llama-3.3-70b-versatile'],
    );
