import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

ProviderSpec specOf(
  String id, {
  int priority = 0,
  List<String> models = const <String>[],
}) =>
    ProviderSpec(
      id: id,
      kind: ProviderKind.openaiCompatible,
      baseUrl: 'http://$id.test',
      models: models,
      priority: priority,
    );

const TextCompletionRequest _request = TextCompletionRequest(
  messages: <AiMessage>[AiMessage.user('hi')],
  model: 'm',
  options: GenerationOptions(),
);

FailoverEngine _engine({
  FailoverPolicy policy = const FailoverPolicy(),
  AirouterEventBus? bus,
  DateTime Function()? clock,
}) =>
    FailoverEngine(
      health: ProviderHealthTracker(policy: policy, clock: clock),
      bus: bus ?? AirouterEventBus(),
      logger: const AirouterLogger(level: AirouterLogLevel.none),
    );

void main() {
  group('ProviderHealthTracker', () {
    test('below threshold the provider stays available', () {
      final tracker = ProviderHealthTracker(
        policy: const FailoverPolicy(),
        clock: FakeClock().now,
      );
      tracker.recordFailure('openai');
      tracker.recordFailure('openai');
      expect(tracker.isAvailable('openai'), isTrue);
      expect(tracker.consecutiveFailuresOf('openai'), 2);
      expect(tracker.cooldownRemainingOf('openai'), isNull);
    });

    test('threshold opens a 5s cooldown; expiry half-opens the provider', () {
      final clock = FakeClock();
      final tracker = ProviderHealthTracker(
        policy: const FailoverPolicy(),
        clock: clock.now,
      );
      for (var i = 0; i < 3; i++) {
        tracker.recordFailure('openai');
      }
      expect(tracker.isAvailable('openai'), isFalse);
      expect(tracker.cooldownRemainingOf('openai'), const Duration(seconds: 5));

      clock.advance(const Duration(seconds: 6));
      expect(tracker.isAvailable('openai'), isTrue);
      expect(tracker.cooldownRemainingOf('openai'), isNull);
    });

    test('failing a half-open trial escalates the cooldown tier', () {
      final clock = FakeClock();
      final tracker = ProviderHealthTracker(
        policy: const FailoverPolicy(),
        clock: clock.now,
      );
      for (var i = 0; i < 3; i++) {
        tracker.recordFailure('openai');
      }
      clock.advance(const Duration(seconds: 6));
      expect(tracker.isAvailable('openai'), isTrue);

      // 4th consecutive failure, during half-open: tier 1 = 30s.
      tracker.recordFailure('openai');
      expect(tracker.isAvailable('openai'), isFalse);
      expect(
          tracker.cooldownRemainingOf('openai'), const Duration(seconds: 30));
    });

    test('the last tier repeats', () {
      final clock = FakeClock();
      final tracker = ProviderHealthTracker(
        policy: const FailoverPolicy(),
        clock: clock.now,
      );
      // 7 consecutive failures without recovery: 0-2 are soft, the 3rd
      // opens tier 0, the 4th escalates to tier 1, the 5th reaches tier 2
      // and every further failure stays clamped at the last tier.
      for (var i = 0; i < 7; i++) {
        tracker.recordFailure('openai');
      }
      expect(
        tracker.cooldownRemainingOf('openai'),
        const Duration(minutes: 2),
      );
    });

    test('success resets health and reports the recovery', () {
      final tracker = ProviderHealthTracker(
        policy: const FailoverPolicy(),
        clock: FakeClock().now,
      );
      tracker.recordFailure('openai');
      expect(tracker.recordSuccess('openai'), isTrue);
      expect(tracker.consecutiveFailuresOf('openai'), 0);
      expect(tracker.recordSuccess('openai'), isFalse);
    });

    test('cooldownsOf maps only cooling providers', () {
      final tracker = ProviderHealthTracker(
        policy: const FailoverPolicy(),
        clock: FakeClock().now,
      );
      for (var i = 0; i < 3; i++) {
        tracker.recordFailure('openai');
      }
      final cooldowns = tracker.cooldownsOf(['openai', 'groq']);
      expect(cooldowns.keys, contains('openai'));
      expect(cooldowns.keys, isNot(contains('groq')));
    });
  });

  group('FailoverEngine.run', () {
    test('returns the first provider result without failover', () async {
      final engine = _engine();
      final a = FakeAdapter(
        specOf('a'),
        onComplete: (_) async => const ProviderTextResult(text: 'ok'),
      );
      final b = FakeAdapter(specOf('b'));

      final result = await engine.run(
        candidates: <ProviderAdapter>[a, b],
        attempt: (adapter) => adapter.complete(_request),
      );

      expect(result.text, 'ok');
      expect(a.completeCalls, 1);
      expect(b.completeCalls, 0);
    });

    test('fails over on rate limits and emits failover events', () async {
      final bus = AirouterEventBus();
      final engine = _engine(bus: bus);
      final events = <AirouterEvent>[];
      final sub = bus.stream.listen(events.add);

      final a = FakeAdapter(
        specOf('a'),
        onComplete: (_) async => throw const RateLimitedException('429'),
      );
      final b = FakeAdapter(
        specOf('b'),
        onComplete: (_) async => const ProviderTextResult(text: 'backup'),
      );

      final result = await engine.run(
        candidates: <ProviderAdapter>[a, b],
        attempt: (adapter) => adapter.complete(_request),
      );
      await pumpEventQueue();
      await sub.cancel();

      expect(result.text, 'backup');
      expect(a.completeCalls, 1);
      expect(b.completeCalls, 1);
      expect(engine.health.consecutiveFailuresOf('a'), 1);
      expect(events.whereType<FailoverEvent>(), hasLength(1));
      expect(events.whereType<ProviderFailedEvent>(), hasLength(1));
    });

    test('request-fatal errors rethrow immediately without punishment',
        () async {
      final engine = _engine();
      final a = FakeAdapter(
        specOf('a'),
        onComplete: (_) async => throw const OfflineException('offline'),
      );
      final b = FakeAdapter(specOf('b'));

      await expectLater(
        engine.run(
          candidates: <ProviderAdapter>[a, b],
          attempt: (adapter) => adapter.complete(_request),
        ),
        throwsA(isA<OfflineException>()),
      );

      expect(b.completeCalls, 0);
      expect(engine.health.consecutiveFailuresOf('a'), 0);
    });

    test('all attempts failing throws AllProvidersFailedException', () async {
      final engine = _engine();
      final a = FakeAdapter(
        specOf('a'),
        onComplete: (_) async => throw const ProviderServerException('boom'),
      );
      final b = FakeAdapter(
        specOf('b'),
        onComplete: (_) async => throw const AirouterNetworkException('down'),
      );

      await expectLater(
        engine.run(
          candidates: <ProviderAdapter>[a, b],
          attempt: (adapter) => adapter.complete(_request),
        ),
        throwsA(
          isA<AllProvidersFailedException>()
              .having((e) => e.failures, 'failures', hasLength(2)),
        ),
      );
    });

    test('maxAttempts caps the provider chain', () async {
      final engine = _engine(
        policy: const FailoverPolicy(maxAttempts: 2),
      );
      FakeAdapter failing(String id) => FakeAdapter(
            specOf(id),
            onComplete: (_) async => throw const ProviderServerException('x'),
          );
      final a = failing('a');
      final b = failing('b');
      final c = failing('c');

      await expectLater(
        engine.run(
          candidates: <ProviderAdapter>[a, b, c],
          attempt: (adapter) => adapter.complete(_request),
        ),
        throwsA(isA<AllProvidersFailedException>()),
      );
      expect(c.completeCalls, 0);
    });

    test('empty candidates throw NoProviderAvailableException', () async {
      final engine = _engine();
      await expectLater(
        engine.run(
          candidates: const <ProviderAdapter>[],
          attempt: (adapter) => adapter.complete(_request),
        ),
        throwsA(isA<NoProviderAvailableException>()),
      );
    });

    test('failoverOnRateLimit=false surfaces the 429 immediately', () async {
      final engine = _engine(
        policy: const FailoverPolicy(failoverOnRateLimit: false),
      );
      final a = FakeAdapter(
        specOf('a'),
        onComplete: (_) async => throw const RateLimitedException('429'),
      );
      final b = FakeAdapter(specOf('b'));

      await expectLater(
        engine.run(
          candidates: <ProviderAdapter>[a, b],
          attempt: (adapter) => adapter.complete(_request),
        ),
        throwsA(isA<RateLimitedException>()),
      );
      expect(b.completeCalls, 0);
    });

    test('failoverOnBadResponse=false surfaces the 4xx immediately', () async {
      final engine = _engine(
        policy: const FailoverPolicy(failoverOnBadResponse: false),
      );
      final a = FakeAdapter(
        specOf('a'),
        onComplete: (_) async =>
            throw const BadRequestException('no such model'),
      );
      final b = FakeAdapter(specOf('b'));

      await expectLater(
        engine.run(
          candidates: <ProviderAdapter>[a, b],
          attempt: (adapter) => adapter.complete(_request),
        ),
        throwsA(isA<BadRequestException>()),
      );
      expect(b.completeCalls, 0);
    });
  });

  group('FailoverEngine.orderCandidates', () {
    test('sorts by priority then declaration order', () {
      final engine = _engine();
      final a = FakeAdapter(specOf('a', priority: 5));
      final b = FakeAdapter(specOf('b', priority: 1));
      final c = FakeAdapter(specOf('c', priority: 1));

      final ordered =
          engine.orderCandidates([a, b, c]).map((x) => x.id).toList();
      expect(ordered, ['b', 'c', 'a']);
    });

    test('excludes cooling providers', () {
      final engine = _engine();
      for (var i = 0; i < 3; i++) {
        engine.health.recordFailure('b');
      }
      final a = FakeAdapter(specOf('a'));
      final b = FakeAdapter(specOf('b'));
      final c = FakeAdapter(specOf('c'));

      final ordered =
          engine.orderCandidates([a, b, c]).map((x) => x.id).toList();
      expect(ordered, ['a', 'c']);
    });

    test('applies the caller filter (model routing)', () {
      final engine = _engine();
      final openai = FakeAdapter(
        specOf('openai', models: const ['gpt-4o-mini']),
      );
      final groq = FakeAdapter(
        specOf('groq', models: const ['llama-3.3-70b-versatile']),
      );

      final ordered = engine
          .orderCandidates(
            [openai, groq],
            filter: (adapter) =>
                adapter.supportsModel('llama-3.3-70b-versatile'),
          )
          .map((x) => x.id)
          .toList();
      expect(ordered, ['groq']);
    });
  });

  group('FailoverEngine events and diagnostics', () {
    test('recordSuccess emits a recovery after degradation', () async {
      final bus = AirouterEventBus();
      final engine = _engine(bus: bus);
      final events = <AirouterEvent>[];
      final sub = bus.stream.listen(events.add);

      engine.recordFailure('openai', const ProviderServerException('x'));
      engine.recordSuccess('openai');
      await pumpEventQueue();
      await sub.cancel();

      expect(events.whereType<ProviderFailedEvent>(), hasLength(1));
      expect(events.whereType<ProviderRecoveredEvent>(), hasLength(1));
    });

    test('recordSuccess on a healthy provider stays silent', () async {
      final bus = AirouterEventBus();
      final engine = _engine(bus: bus);
      final events = <AirouterEvent>[];
      final sub = bus.stream.listen(events.add);

      engine.recordSuccess('openai');
      await pumpEventQueue();
      await sub.cancel();

      expect(events, isEmpty);
    });

    test('noProviderException explains cooldowns and model', () {
      final engine = _engine();
      for (var i = 0; i < 3; i++) {
        engine.health.recordFailure('openai');
      }
      final a = FakeAdapter(specOf('openai'));
      final b = FakeAdapter(specOf('groq'));

      final error = engine.noProviderException([a, b], model: 'gpt-4o-mini');
      expect(error.cooldowns.keys, contains('openai'));
      expect(error.message, contains('cooling down'));
      expect(error.message, contains('gpt-4o-mini'));
    });
  });
}
