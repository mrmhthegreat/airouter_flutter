<div align="center">

# airouter_flutter

**One API. Every AI provider. Zero downtime.**

[![CI](https://github.com/mrmhthegreat/airouter_flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/mrmhthegreat/airouter_flutter/actions/workflows/ci.yml)
[![pub](https://img.shields.io/pub/v/airouter_flutter.svg?label=pub&color=blue)](https://pub.dev/packages/airouter_flutter)
[![pub points](https://img.shields.io/pub/points/airouter_flutter.svg?label=pub%20points&color=blue)](https://pub.dev/packages/airouter_flutter/score)
[![coverage](https://img.shields.io/badge/coverage-83%25-brightgreen)](#testing)
[![Dart](https://img.shields.io/badge/Dart-%E2%89%A5%203.4-0175C2.svg)](https://dart.dev)
[![Flutter](https://img.shields.io/badge/Flutter-%E2%89%A5%203.22-02569B.svg)](https://flutter.dev)
[![License: MIT](https://img.shields.io/badge/license-MIT-purple.svg)](LICENSE)
[![GitHub stars](https://img.shields.io/github/stars/mrmhthegreat/airouter_flutter?style=social)](https://github.com/mrmhthegreat/airouter_flutter/stargazers)

Route prompts to **OpenAI, Claude, Gemini, Groq, Mistral, OpenRouter, DeepSeek,
Ollama or any OpenAI-compatible endpoint** — with **automatic failover**,
streaming, JSON mode, TTS/STT, encrypted key storage and usage analytics.
The Flutter/Dart sibling of the [airouter](https://github.com/mrmhthegreat/airouter)
Go package.

</div>

> Your OpenAI key got rate-limited. Groq answered anyway. Your users never
> noticed. **That is the whole point.**

## Why

| Without a router | With `airouter_flutter` |
| --- | --- |
| One provider outage = broken feature | Silent failover across your chain |
| Vendor SDKs with clashing APIs | One idiomatic Dart client |
| API keys in `SharedPreferences` | AES-256-GCM vault on OS secure storage |
| No idea what you spend | Per-provider / per-model token analytics |
| Offline users see spinners | Prompts queue and flush on reconnect |

## 30 seconds

```dart
final airouter = await createAirouter(
  config: const AirouterConfig(
    providers: [
      ProviderSpec.openai(priority: 0),   // primary
      ProviderSpec.groq(priority: 1),     // free-tier backup
      ProviderSpec.ollama(priority: 10),  // local last resort
    ],
    enableOfflineQueue: true,
  ),
);

// One-shot — fails over automatically on 429 / 5xx / timeout.
final reply = await airouter.generate(prompt: 'Explain failover in one line.');

// Stream — failover happens before the first token, invisibly.
await for (final event in airouter.generateStream(prompt: 'Write a haiku.')) {
  if (event is AiDeltaEvent) print(event.text);
}
```

Keys are not hardcoded — paste them at runtime and they land in the
encrypted vault:

```dart
await airouter.saveApiKey(providerId: 'openai', apiKey: 'sk-...');
```

## Features

- **Automatic failover (the hero)** — 429 / 5xx / network / timeout / auth
  errors are classified, providers cool down with an escalating 3-tier
  schedule (5s → 30s → 2m), half-open trials recover them automatically.
  Every hop is observable on `airouter.events`.
- **7 providers, 1 API** — OpenAI (incl. audio), any OpenAI-compatible
  endpoint (Groq, Mistral, OpenRouter, DeepSeek, vLLM, llama.cpp, gateways),
  Anthropic Claude, Google Gemini, Ollama (local, keyless).
- **Model routing** — ask for `llama-3.3-70b-versatile` and the request
  automatically goes to whoever offers it.
- **Streaming** — SSE and NDJSON, normalized to one `Stream<AiStreamEvent>`.
- **JSON mode** — `generateJson()` with native JSON-mode plumbing, fence
  stripping and prose extraction.
- **Speech** — `speak()` (TTS) and `transcribe()` (STT) with failover across
  audio-capable providers.
- **Secure keys** — `flutter_secure_storage` **+ AES-256-GCM envelope
  encryption**, tenant-namespaced. [Details](docs/security.md).
- **Usage analytics** — SQLite-backed tokens/latency/failure stats per
  provider and model, multi-tenant. [Details](docs/usage-and-offline.md).
- **Offline queue** — enqueue prompts while offline, auto-flush on
  reconnect, retry budget + TTL.
- **Idiomatic errors** — a typed `AirouterException` hierarchy; raw
  `DioException`s never leak out.
- **Testable core** — swap `HttpTransport`, `KeyVault`, `UsageStore`,
  `QueueStore` and `ConnectivityMonitor` with fakes; 125 tests ship with the
  package, including real-HTTP transport integration tests.

## Installation

```bash
flutter pub add airouter_flutter
```

Requires Dart 3.4+ / Flutter 3.22+.

## API tour

```dart
// Conversations
final reply = await airouter.chat(messages: [
  const AiMessage.system('You are terse.'),
  const AiMessage.user('Hi!'),
]);

// Options (per request)
await airouter.generate(
  prompt: 'Summarize',
  model: 'gpt-4o-mini',
  options: const GenerationOptions(temperature: 0.2, maxTokens: 512),
);

// Structured output
final movie = await airouter.generateJson(prompt: 'Extract {title, year} for Alien');

// Speech + transcription
final speech = await airouter.speak(text: 'Hello', voice: 'alloy');
final note = await airouter.transcribe(audio: bytes, filename: 'memo.mp3');

// Observability
airouter.events.listen((event) { /* FailoverEvent, ProviderRecoveredEvent, ... */ });
print(airouter.providerStatus());        // health snapshot for your UI
final summary = await airouter.usageSummary();

// Offline queue
final jobId = await airouter.enqueue(prompt: 'Do this when back online');

// Lifecycle
await airouter.dispose();
```

### Configuring failover

```dart
AirouterConfig(
  providers: [...],
  failoverPolicy: const FailoverPolicy(
    failureThreshold: 3,          // strikes before cooldown
    cooldownTiers: [              // escalating:
      Duration(seconds: 5),       //   tier 0
      Duration(seconds: 30),      //   tier 1
      Duration(minutes: 2),       //   tier 2+ (repeats)
    ],
    maxAttempts: 3,               // providers tried per request
  ),
)
```

See [docs/failover.md](docs/failover.md) for the full mechanics —
classification table, half-open recovery, event reference, streaming rules.

## Providers

| Factory | Notes |
| --- | --- |
| `ProviderSpec.openai()` | gpt-4o-mini default; TTS + STT |
| `ProviderSpec.groq()` | free tier, llama-3.3-70b default |
| `ProviderSpec.mistral()` / `.openrouter()` / `.deepseek()` | OpenAI-compatible presets |
| `ProviderSpec.anthropic()` | Claude, `system` + role merging handled |
| `ProviderSpec.gemini()` | `systemInstruction`, JSON mime type |
| `ProviderSpec.ollama()` | local, keyless, NDJSON streaming |
| `ProviderSpec.openaiCompatible(id:, baseUrl:)` | vLLM / llama.cpp / gateways |

Any OpenAI-compatible server works — including keyless local ones. Custom
protocols: implement `ProviderAdapter`. [Details](docs/providers.md).

## Error handling

```dart
try {
  await airouter.generate(prompt: 'hi');
} on AllProvidersFailedException catch (e) {
  // every provider was tried — causes are attached:
  for (final failure in e.failures) { log('$failure'); }
} on ProviderAuthException {
  // tell the user to fix their key
} on OfflineException {
  // offer enqueue()
}
```

| Exception | Meaning |
| --- | --- |
| `NoProviderAvailableException` | no healthy/routable provider (includes cooldowns) |
| `AllProvidersFailedException` | chain exhausted, `.failures` has every cause |
| `RateLimitedException` | 429 (`.retryAfter` when the server sent it) |
| `ProviderAuthException` / `BadRequestException` / `ProviderServerException` | 401/403 · 4xx · 5xx |
| `AirouterTimeoutException` / `AirouterNetworkException` | time / connectivity |
| `OfflineException`, `JsonParsingException`, `UnsupportedCapabilityException` | request-fatal |

## Example app

A complete chat app lives in [`example/`](example) — streaming chat, failover
banner, provider settings with the encrypted vault, usage report and
text-to-speech playback:

```bash
cd example && flutter run
```

## Testing

```bash
flutter analyze     # 0 issues
flutter test        # 125 tests, 83%+ line coverage of lib/
```

The routing core (adapters, failover engine, SSE parsing, offline queue) is
verified with scripted transports — no network needed — and the `dio`
transport itself is verified against a real local HTTP server, which is how
the test suite caught a `Stream<Uint8List>` typing bug before release.

## Documentation

| Guide | What it covers |
| --- | --- |
| [Getting started](docs/getting-started.md) | Install, first request, wiring into an app |
| [Automatic failover](docs/failover.md) | Classification table, cooldown tiers, half-open recovery, events |
| [Providers & custom adapters](docs/providers.md) | The 7 built-ins and writing your own `ProviderAdapter` |
| [Usage analytics & offline queue](docs/usage-and-offline.md) | SQLite usage store and the reconnect-flush queue |
| [Security](docs/security.md) | AES-256-GCM envelope encryption and the key vault |
| [Changelog](CHANGELOG.md) | Release history |

## Roadmap

- Provider-side cost estimation helpers
- Tool/function-calling normalization
- Response caching + free-model bootstrap pools
- Web/desktop vault hardening options

## License

[MIT](LICENSE) © 2026 mrmhthegreat

Part of the **airouter** family: [Go](https://github.com/mrmhthegreat/airouter) ·
Python · **Flutter/Dart (this package)**.
