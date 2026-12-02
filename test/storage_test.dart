import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  group('InMemoryKeyVault', () {
    test('save, read, delete round-trips', () async {
      final vault = InMemoryKeyVault();
      await vault.saveApiKey(providerId: 'openai', apiKey: 'sk-1');

      expect(await vault.readApiKey(providerId: 'openai'), 'sk-1');
      expect(await vault.readApiKey(providerId: 'groq'), isNull);

      await vault.deleteApiKey(providerId: 'openai');
      expect(await vault.readApiKey(providerId: 'openai'), isNull);
    });

    test('readAllApiKeys lists only this tenant keys', () async {
      final tenantA = InMemoryKeyVault(tenantId: 'a');
      final tenantB = InMemoryKeyVault(tenantId: 'b');
      await tenantA.saveApiKey(providerId: 'openai', apiKey: 'a-key');
      await tenantB.saveApiKey(providerId: 'openai', apiKey: 'b-key');

      final keysA = await tenantA.readAllApiKeys();
      expect(keysA, <String, String>{'openai': 'a-key'});
      expect((await tenantB.readAllApiKeys())['openai'], 'b-key');
    });
  });

  group('InMemoryUsageStore', () {
    UsageRecord record(
      String provider, {
      DateTime? at,
      bool success = true,
    }) =>
        UsageRecord(
          at: at ?? DateTime(2026, 1, 15),
          tenantId: 'default',
          providerId: provider,
          model: 'm-$provider',
          totalTokens: 10,
          latency: const Duration(milliseconds: 50),
          success: success,
        );

    test('query filters by time, provider and limit', () async {
      final store = InMemoryUsageStore();
      final early = DateTime(2026, 1, 10);
      final mid = DateTime(2026, 1, 15);
      final late = DateTime(2026, 1, 20);

      await store.add(record('openai', at: early));
      await store.add(record('groq', at: mid));
      await store.add(record('groq', at: late));

      expect((await store.query()).length, 3);
      expect((await store.query(since: mid)).length, 2);
      expect((await store.query(until: mid)).length, 2);
      expect((await store.query(providerId: 'groq')).length, 2);
      expect((await store.query(limit: 2)).length, 2);

      final newest = await store.query();
      expect(newest.first.at, late); // newest first
    });

    test('purge removes old records', () async {
      final store = InMemoryUsageStore();
      await store.add(record('openai', at: DateTime(2026, 1, 1)));
      await store.add(record('openai', at: DateTime(2026, 2, 1)));

      await store.purge(before: DateTime(2026, 1, 15));
      expect(store.length, 1);
    });

    test('UsageRecord round-trips through toMap/fromMap', () {
      final record = UsageRecord(
        id: 7,
        at: DateTime(2026, 3, 1, 10, 30),
        tenantId: 't',
        providerId: 'p',
        model: 'm',
        promptTokens: 3,
        completionTokens: 4,
        totalTokens: 7,
        latency: const Duration(milliseconds: 120),
        success: false,
        errorCode: 'X',
        attempts: 2,
      );

      final restored = UsageRecord.fromMap(record.toMap());
      expect(restored.id, 7);
      expect(restored.at, record.at);
      expect(restored.tenantId, 't');
      expect(restored.promptTokens, 3);
      expect(restored.success, isFalse);
      expect(restored.errorCode, 'X');
      expect(restored.attempts, 2);
    });
  });

  group('InMemoryQueueStore', () {
    QueuedRequest job(DateTime createdAt) => QueuedRequest(
          createdAt: createdAt,
          tenantId: 'default',
          prompt: 'p',
        );

    test('enqueue, pending, markCompleted lifecycle', () async {
      final store = InMemoryQueueStore();
      final id = await store.enqueue(job(DateTime(2026, 1, 1)));
      expect((await store.pending()).single.id, id);

      await store.markCompleted(id);
      expect(await store.pending(), isEmpty);
    });

    test('markFailed retries or drops depending on the flag', () async {
      final store = InMemoryQueueStore();
      final id = await store.enqueue(job(DateTime(2026, 1, 1)));

      await store.markFailed(id, error: 'boom', drop: false);
      var pending = await store.pending();
      expect(pending, hasLength(1));
      expect(pending.single.attempts, 1);
      expect(pending.single.lastError, 'boom');

      await store.markFailed(id, error: 'boom 2', drop: true);
      expect(await store.pending(), isEmpty);
      expect(store.all.single.status, 'failed');
      expect(store.all.single.attempts, 2);
    });

    test('QueuedRequest toMap/fromMap round-trips options', () {
      final request = QueuedRequest(
        id: 3,
        createdAt: DateTime(2026, 4, 1),
        tenantId: 't',
        prompt: 'hello',
        model: 'gpt-4o-mini',
        options: const <String, dynamic>{'temperature': 0.5},
        attempts: 2,
        status: 'failed',
        lastError: 'x',
      );

      final restored = QueuedRequest.fromMap(request.toMap());
      expect(restored.id, 3);
      expect(restored.prompt, 'hello');
      expect(restored.model, 'gpt-4o-mini');
      expect(restored.options!['temperature'], 0.5);
      expect(restored.attempts, 2);
      expect(restored.status, 'failed');
      expect(restored.lastError, 'x');
    });
  });

  group('OfflineQueue', () {
    test('executes jobs in FIFO order and removes them on success', () async {
      final store = InMemoryQueueStore();
      final bus = AirouterEventBus();
      final clock = FakeClock();
      final executed = <String>[];

      final queue = OfflineQueue(
        store: store,
        executor: (job) async {
          executed.add(job.prompt);
          return const Generation(
            text: 'ok',
            providerId: 'openai',
            model: 'm',
            latency: Duration.zero,
          );
        },
        bus: bus,
        logger: const AirouterLogger(level: AirouterLogLevel.none),
        clock: clock.now,
      );

      await queue.enqueue(prompt: 'one', tenantId: 't');
      await queue.enqueue(prompt: 'two', tenantId: 't');
      await queue.flush();

      expect(executed, <String>['one', 'two']);
      expect(await store.pending(), isEmpty);
    });

    test('failed jobs stay queued until the retry budget is exhausted',
        () async {
      final store = InMemoryQueueStore();
      final clock = FakeClock();
      var attempts = 0;

      final queue = OfflineQueue(
        store: store,
        executor: (job) async {
          attempts++;
          throw const ProviderServerException('down');
        },
        bus: AirouterEventBus(),
        logger: const AirouterLogger(level: AirouterLogLevel.none),
        maxAttemptsPerJob: 2,
        clock: clock.now,
      );

      final id = await queue.enqueue(prompt: 'p', tenantId: 't');

      await queue.flush();
      expect((await store.pending()).single.attempts, 1);

      await queue.flush();
      expect(await store.pending(), isEmpty);
      expect(store.all.single.status, 'failed');
      expect(attempts, 2);
      expect(id, isNotNull);
    });

    test('expired jobs are dropped without executing', () async {
      final store = InMemoryQueueStore();
      final clock = FakeClock();
      var executed = 0;

      final queue = OfflineQueue(
        store: store,
        executor: (job) async {
          executed++;
          return const Generation(
            text: 'ok',
            providerId: 'openai',
            model: 'm',
            latency: Duration.zero,
          );
        },
        bus: AirouterEventBus(),
        logger: const AirouterLogger(level: AirouterLogLevel.none),
        jobTtl: const Duration(hours: 1),
        clock: clock.now,
      );

      await queue.enqueue(prompt: 'stale', tenantId: 't');
      clock.advance(const Duration(hours: 2));
      await queue.flush();

      expect(executed, 0);
      expect(await store.pending(), isEmpty);
      expect(store.all.single.status, 'failed');
    });

    test('emits QueueJobEvents for completed and dropped jobs', () async {
      final store = InMemoryQueueStore();
      final bus = AirouterEventBus();
      final events = <AirouterEvent>[];
      final sub = bus.stream.listen(events.add);

      final queue = OfflineQueue(
        store: store,
        executor: (job) async => throw const ProviderServerException('down'),
        bus: bus,
        logger: const AirouterLogger(level: AirouterLogLevel.none),
        maxAttemptsPerJob: 1,
        clock: FakeClock().now,
      );

      await queue.enqueue(prompt: 'p', tenantId: 't');
      await queue.flush();
      await pumpEventQueue();
      await sub.cancel();

      expect(events.whereType<QueueJobEvent>(), hasLength(1));
      expect(
        events.whereType<QueueJobEvent>().single.outcome,
        QueueJobOutcome.dropped,
      );
    });
  });
}
