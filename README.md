<div align="center">

# airouter_flutter

**One API. Every AI provider. Zero downtime.**

[![CI](https://github.com/mrmhthegreat/airouter_flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/mrmhthegreat/airouter_flutter/actions/workflows/ci.yml)
[![pub](https://img.shields.io/pub/v/airouter_flutter.svg?label=pub&color=blue)](https://pub.dev/packages/airouter_flutter)
[![pub points](https://img.shields.io/pub/points/airouter_flutter.svg?label=pub%20points&color=blue)](https://pub.dev/packages/airouter_flutter/score)
[![Dart](https://img.shields.io/badge/Dart-%E2%89%A5%203.4-0175C2.svg)](https://dart.dev)
[![Flutter](https://img.shields.io/badge/Flutter-%E2%89%A5%203.22-02569B.svg)](https://flutter.dev)
[![License: MIT](https://img.shields.io/badge/license-MIT-purple.svg)](LICENSE)
[![GitHub stars](https://img.shields.io/github/stars/mrmhthegreat/airouter_flutter?style=social)](https://github.com/mrmhthegreat/airouter_flutter/stargazers)

Route prompts to **OpenAI, Claude, Gemini, Groq, Mistral, OpenRouter, DeepSeek,
Ollama, any OpenAI-compatible endpoint or your own server** — with
**automatic failover**, streaming, JSON mode, TTS/STT, an offline queue,
encrypted key storage and usage analytics.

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
  config: AirouterConfig(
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
encrypted vault. A provider without a key is skipped:

```dart
await airouter.saveApiKey(providerId: 'openai', apiKey: 'sk-...');
```

## Features

- **Automatic failover** — 429 / 5xx / network / timeout / auth
  errors are classified, providers cool down with an escalating 3-tier
  schedule (5s → 30s → 2m, or the `Retry-After` the provider sent), half-open
  trials recover them automatically.
  Every hop is observable on `airouter.events`.
- **Many providers, one API** — OpenAI (incl. audio), any OpenAI-compatible
  endpoint (Groq, Mistral, OpenRouter, DeepSeek, vLLM, llama.cpp, gateways),
  Anthropic Claude, Google Gemini, Ollama (local, keyless).
- **Model routing** — ask for `openai/gpt-oss-120b` and the request
  automatically goes to whoever offers it.
- **Streaming** — SSE and NDJSON, normalized to one `Stream<AiStreamEvent>`.
- **JSON mode** — `generateJson()` with native JSON-mode plumbing, fence
  stripping and prose extraction.
- **Speech** — `speak()` (OpenAI, Gemini, Groq) and `transcribe()` (OpenAI,
  Groq) with failover between them.
- **Your own server** — keep provider keys out of the app and get answers from
  your own documents, see [below](#with-an-airouter-server).
- **Secure keys** — `flutter_secure_storage` **+ AES-256-GCM envelope
  encryption**, tenant-namespaced. [Details](docs/security.md).
- **Usage analytics** — SQLite-backed tokens/latency/failure stats per
  provider and model, multi-tenant. [Details](docs/usage-and-offline.md).
- **Offline queue** — enqueue prompts while offline; they run on reconnect and
  the answers arrive as events. A model on the device itself (Ollama) keeps
  working without a network.
- **Idiomatic errors** — a typed `AirouterException` hierarchy; raw
  `DioException`s never leak out.
- **Testable core** — swap `HttpTransport`, `KeyVault`, `UsageStore`,
  `QueueStore` and `ConnectivityMonitor` with fakes.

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
  model: 'openai/gpt-oss-20b',
  options: const GenerationOptions(temperature: 0.2, maxTokens: 512),
);

// Structured output
final movie = await airouter.generateJson(prompt: 'Extract {title, year} for Alien');

// Speech + transcription
final speech = await airouter.speak(text: 'Hello'); // bytes + format
final note = await airouter.transcribe(audio: bytes, filename: 'memo.mp3');

// Observability
airouter.events.listen((event) { /* FailoverEvent, ProviderRecoveredEvent, ... */ });
print(airouter.providerStatus());        // health snapshot for your UI
final summary = await airouter.usageSummary();

// Offline queue
final jobId = await airouter.enqueue(prompt: 'Do this when back online');
// later, on airouter.events: QueueJobEvent(jobId, result: Generation)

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

## With an airouter server

A provider key inside an app can be extracted by anyone who has the app. For an
app that you ship to other people, run an airouter server
([Go](https://github.com/mrmhthegreat/airouter) or
[Python](https://github.com/mrmhthegreat/airouter-py)) and give the app a tenant
key, which can have a daily limit and can be replaced:

```dart
final airouter = await createAirouter(
  config: AirouterConfig(
    providers: [
      ProviderSpec.airouterServer(serverUrl: 'https://ai.example.com'),
    ],
  ),
);
await airouter.saveApiKey(providerId: 'airouter', apiKey: 'air_...');
```

The server can also answer from your own documents. Reading PDFs and searching
them is work for a server, so the app only sends the question:

```dart
final docs = KnowledgeClient(
  serverUrl: 'https://ai.example.com',
  apiKey: 'air_...',
);
await docs.create(id: 'handbook', name: 'Handbook');
await docs.addFile(kb: 'handbook', filename: 'handbook.pdf', bytes: pdfBytes);

final answer = await docs.ask(
  kb: 'handbook',
  question: 'How many days of leave do I get?',
  verify: true, // numbers in the answer must be in the cited passages
);
print(answer.text);                    // 25 days [1].
for (final source in answer.citedSources) {
  print('[${source.number}] ${source.file}, page ${source.page}');
}
```

`docs.askStream(...)` gives the same answer word by word. More in
[docs/server.md](docs/server.md).

## Providers

| Factory | Notes |
| --- | --- |
| `ProviderSpec.openai()` | `gpt-6-luna` by default; TTS + STT |
| `ProviderSpec.groq()` | free tier, `openai/gpt-oss-120b` by default; TTS + STT |
| `ProviderSpec.mistral()` / `.openrouter()` / `.deepseek()` | OpenAI-compatible presets |
| `ProviderSpec.anthropic()` | Claude, `system` + role merging handled |
| `ProviderSpec.gemini()` | free tier, `gemini-3.5-flash-lite` by default; TTS |
| `ProviderSpec.ollama()` | local, keyless, NDJSON streaming |
| `ProviderSpec.openaiCompatible(id:, baseUrl:)` | vLLM / llama.cpp / gateways |
| `ProviderSpec.airouterServer(serverUrl:)` | your own server, no provider keys in the app |

Providers retire models. The defaults were checked in December 2026; name the
models yourself (`models: [...]`) for an app that has to keep working.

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
| `NoProviderAvailableException` | nobody can take the request: no API key, all cooling down, or no such model |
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
flutter analyze
flutter test
```

The routing core (adapters, failover engine, SSE parsing, offline queue) is
tested with scripted transports, without a network. The `dio` transport is
tested against a local HTTP server.

## Documentation

| Guide | What it covers |
| --- | --- |
| [Getting started](docs/getting-started.md) | Install, first request, wiring into an app |
| [Automatic failover](docs/failover.md) | Classification table, cooldown tiers, half-open recovery, events |
| [Providers & custom adapters](docs/providers.md) | The built-in providers and writing your own `ProviderAdapter` |
| [Your own server](docs/server.md) | Shipping an app without provider keys, answers from your documents |
| [Usage analytics & offline queue](docs/usage-and-offline.md) | SQLite usage store and the reconnect-flush queue |
| [Security](docs/security.md) | AES-256-GCM envelope encryption and the key vault |
| [Changelog](CHANGELOG.md) | Release history |

## Contact

Hassaan Ahmad, [mrmhthegreat@gmail.com](mailto:mrmhthegreat@gmail.com). Bugs and
ideas: [issues](https://github.com/mrmhthegreat/airouter_flutter/issues).

## License

[MIT](LICENSE) © 2026 Hassaan Ahmad
