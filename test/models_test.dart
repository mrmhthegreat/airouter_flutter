import 'dart:typed_data';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AiMessage', () {
    test('factories set the right role', () {
      expect(const AiMessage.system('s').role, AiRole.system);
      expect(const AiMessage.user('u').role, AiRole.user);
      expect(const AiMessage.assistant('a').role, AiRole.assistant);
    });

    test('toMap/fromMap round-trips', () {
      const message = AiMessage.user('hello');
      final restored = AiMessage.fromMap(message.toMap());
      expect(restored.role, AiRole.user);
      expect(restored.content, 'hello');
    });

    test('equality covers role and content', () {
      expect(const AiMessage.user('x'), const AiMessage.user('x'));
      expect(const AiMessage.user('x'), isNot(const AiMessage.user('y')));
      expect(const AiMessage.user('x'), isNot(const AiMessage.system('x')));
    });
  });

  group('GenerationOptions', () {
    test('defaults enable failover', () {
      const options = GenerationOptions();
      expect(options.failoverEnabled, isTrue);
      expect(options.jsonResponse, isFalse);
      expect(options.temperature, isNull);
    });

    test('copyWith replaces only given fields', () {
      const options = GenerationOptions(temperature: 0.5, maxTokens: 100);
      final copy = options.copyWith(maxTokens: 200, jsonResponse: true);
      expect(copy.temperature, 0.5);
      expect(copy.maxTokens, 200);
      expect(copy.jsonResponse, isTrue);
    });

    test('toMap/fromMap round-trips', () {
      const options = GenerationOptions(
        temperature: 0.7,
        maxTokens: 256,
        topP: 0.9,
        stopSequences: ['END'],
        seed: 42,
        timeout: Duration(seconds: 12),
        failoverEnabled: false,
        jsonResponse: true,
      );
      final restored = GenerationOptions.fromMap(options.toMap());
      expect(restored.temperature, 0.7);
      expect(restored.maxTokens, 256);
      expect(restored.topP, 0.9);
      expect(restored.stopSequences, ['END']);
      expect(restored.seed, 42);
      expect(restored.timeout, const Duration(seconds: 12));
      expect(restored.failoverEnabled, isFalse);
      expect(restored.jsonResponse, isTrue);
    });

    test('fromMap tolerates an empty map', () {
      final restored = GenerationOptions.fromMap(const <String, dynamic>{});
      expect(restored.failoverEnabled, isTrue);
      expect(restored.timeout, isNull);
    });
  });

  group('ProviderSpec', () {
    test('presets fill in base URLs and models', () {
      expect(ProviderSpec.openai().baseUrl, 'https://api.openai.com/v1');
      expect(ProviderSpec.groq().baseUrl, 'https://api.groq.com/openai/v1');
      expect(ProviderSpec.mistral().baseUrl, 'https://api.mistral.ai/v1');
      expect(ProviderSpec.openrouter().baseUrl, 'https://openrouter.ai/api/v1');
      expect(ProviderSpec.deepseek().baseUrl, 'https://api.deepseek.com/v1');
      expect(ProviderSpec.anthropic().baseUrl, 'https://api.anthropic.com/v1');
      expect(
        ProviderSpec.gemini().baseUrl,
        'https://generativelanguage.googleapis.com/v1beta',
      );
      expect(ProviderSpec.ollama().baseUrl, 'http://127.0.0.1:11434');
      expect(ProviderSpec.openai().defaultModel, 'gpt-6-luna');
      expect(ProviderSpec.anthropic().defaultModel, 'claude-sonnet-5-6');
    });

    test('only cloud providers always need an API key', () {
      expect(ProviderSpec.openai().requiresApiKey, isTrue);
      expect(ProviderSpec.ollama().requiresApiKey, isFalse);
      expect(
        ProviderSpec.openaiCompatible(id: 'x', baseUrl: 'http://x')
            .requiresApiKey,
        isFalse,
      );
    });

    test('isLocal is true for servers on this device', () {
      ProviderSpec at(String url) =>
          ProviderSpec.openaiCompatible(id: 'x', baseUrl: url);
      expect(ProviderSpec.ollama().isLocal, isTrue);
      expect(at('http://localhost:8080/v1').isLocal, isTrue);
      expect(at('http://10.0.2.2:11434').isLocal, isTrue);
      expect(at('https://localhost.example.com').isLocal, isFalse);
      expect(ProviderSpec.openai().isLocal, isFalse);
    });

    test('airouterServer points at the OpenAI API of the server', () {
      final spec = ProviderSpec.airouterServer(
        serverUrl: 'https://ai.example.com//',
        apiKey: 'air_x',
      );
      expect(spec.baseUrl, 'https://ai.example.com/v1');
      expect(spec.defaultModel, 'auto');
      expect(spec.requiresApiKey, isFalse);
    });

    test('supportsModel is case-insensitive and honors empty lists', () {
      final spec = ProviderSpec.openai(models: const ['gpt-4o-mini']);
      expect(spec.supportsModel('GPT-4O-MINI'), isTrue);
      expect(spec.supportsModel('claude-3'), isFalse);
      expect(
          ProviderSpec.openaiCompatible(id: 'x', baseUrl: 'http://x')
              .supportsModel('anything'),
          isTrue);
    });

    test('equality is by id', () {
      expect(ProviderSpec.openai(), ProviderSpec.openai(id: 'openai'));
    });
  });

  group('TokenUsage', () {
    test('empty reports isEmpty', () {
      const usage = TokenUsage.empty();
      expect(usage.isEmpty, isTrue);
      expect(
        const TokenUsage(promptTokens: 1, completionTokens: 0, totalTokens: 1)
            .isEmpty,
        isFalse,
      );
    });
  });

  group('SpeechFormat', () {
    test('pcm16 maps to the openai wire value', () {
      expect(SpeechFormat.pcm16.wireName, 'pcm');
      expect(SpeechFormat.mp3.wireName, 'mp3');
    });
  });

  group('UsageSummary.summarize', () {
    test('aggregates totals, providers and models', () {
      final now = DateTime(2026, 1, 2);
      final records = <UsageRecord>[
        UsageRecord(
          at: now,
          tenantId: 'default',
          providerId: 'openai',
          model: 'gpt-4o-mini',
          promptTokens: 10,
          completionTokens: 5,
          totalTokens: 15,
          latency: const Duration(milliseconds: 100),
          success: true,
        ),
        UsageRecord(
          at: now,
          tenantId: 'default',
          providerId: 'openai',
          model: 'gpt-4o-mini',
          promptTokens: 20,
          completionTokens: 10,
          totalTokens: 30,
          latency: const Duration(milliseconds: 200),
          success: true,
        ),
        UsageRecord(
          at: now,
          tenantId: 'default',
          providerId: 'groq',
          model: 'llama-3.3-70b-versatile',
          totalTokens: 0,
          latency: const Duration(milliseconds: 300),
          success: false,
          errorCode: 'ProviderServerException',
          attempts: 2,
        ),
      ];

      final summary = UsageSummary.summarize(records);

      expect(summary.totalRequests, 3);
      expect(summary.successfulRequests, 2);
      expect(summary.failedRequests, 1);
      expect(summary.promptTokens, 30);
      expect(summary.completionTokens, 15);
      expect(summary.totalTokens, 45);
      expect(summary.avgLatency, const Duration(milliseconds: 200));

      final openai = summary.byProvider['openai']!;
      expect(openai.requests, 2);
      expect(openai.failures, 0);
      expect(openai.totalTokens, 45);
      expect(openai.avgLatency, const Duration(milliseconds: 150));
      expect(openai.failureRate, 0);

      final groq = summary.byProvider['groq']!;
      expect(groq.failureRate, 1);

      expect(summary.byModel['gpt-4o-mini']!.totalTokens, 45);
      expect(summary.byModel['llama-3.3-70b-versatile']!.requests, 1);
    });

    test('empty input yields the empty summary', () {
      expect(UsageSummary.summarize([]).totalRequests, 0);
    });
  });

  group('stringification', () {
    test('messages stringify with their role', () {
      expect(const AiMessage.user('hi').toString(), contains('user'));
      expect(const AiMessage.user('hi').toString(), contains('hi'));
    });

    test('fromMap falls back to the user role on unknown roles', () {
      final restored = AiMessage.fromMap(<String, dynamic>{
        'role': 'tool',
        'content': 'x',
      });
      expect(restored.role, AiRole.user);
    });

    test('results stringify usefully', () {
      expect(
        const Generation(
          text: 't',
          providerId: 'openai',
          model: 'gpt-4o-mini',
          latency: Duration.zero,
        ).toString(),
        contains('openai'),
      );
      expect(
        SpeechResult(
          audio: Uint8List(0),
          contentType: 'audio/mpeg',
          model: 'tts-1',
          voice: 'alloy',
          format: SpeechFormat.mp3,
        ).toString(),
        contains('audio/mpeg'),
      );
      expect(const Transcription(text: 'hi').toString(), contains('hi'));
    });

    test('events stringify usefully', () {
      expect(
        const AiDoneEvent(
          providerId: 'openai',
          model: 'gpt-4o-mini',
          attempts: 1,
        ).attempts,
        1,
      );
      expect(
        FailoverEvent(
          fromProviderId: 'a',
          toProviderId: 'b',
          reason: '429',
          attempt: 1,
        ).toString(),
        contains('a -> b'),
      );
      expect(
        ProviderFailedEvent(
          providerId: 'a',
          error: const ProviderServerException('x'),
          cooldown: const Duration(seconds: 5),
        ).toString(),
        contains('cooldown'),
      );
      expect(
        ProviderRecoveredEvent(providerId: 'a').toString(),
        contains('a'),
      );
      expect(
        RequestCompletedEvent(
          providerId: 'a',
          model: 'm',
          success: true,
          latency: Duration.zero,
          attempts: 1,
        ).toString(),
        contains('success'),
      );
      expect(
        QueueJobEvent(jobId: 1, outcome: QueueJobOutcome.completed).toString(),
        contains('#1'),
      );
    });
  });

  group('AirouterLogger', () {
    test('filters by level and forwards to the sink', () {
      final lines = <String>[];
      const logger = AirouterLogger(
        level: AirouterLogLevel.warnings,
        sink: _collect,
      );
      // A const sink cannot capture per-test state, so use a non-const one.
      final capturing = AirouterLogger(
        level: AirouterLogLevel.debug,
        sink: lines.add,
      );
      capturing
        ..debug('d')
        ..info('i')
        ..warning('w');
      expect(lines, hasLength(3));

      lines.clear();
      final quiet = AirouterLogger(
        level: AirouterLogLevel.none,
        sink: lines.add,
      );
      quiet
        ..debug('d')
        ..info('i')
        ..warning('w');
      expect(lines, isEmpty);
      expect(logger.level, AirouterLogLevel.warnings);
    });
  });
}

void _collect(String line) {}
