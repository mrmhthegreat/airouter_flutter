# Getting started

## Requirements

- Flutter 3.22+ (Dart 3.4+)
- At least one provider account (or a local [Ollama](https://ollama.com) server — no key needed)

## Install

```yaml
dependencies:
  airouter_flutter: ^0.2.0
```

```bash
flutter pub add airouter_flutter
```

## Your first routed prompt

```dart
import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final airouter = await createAirouter(
    config: AirouterConfig(
      providers: [
        ProviderSpec.openai(apiKey: 'sk-...'),   // primary
        ProviderSpec.groq(),                     // backup (free tier)
        ProviderSpec.ollama(),                   // last resort, local
      ],
    ),
  );

  final reply = await airouter.generate(
    prompt: 'Explain automatic failover in one sentence.',
  );

  print('${reply.providerId} answered: ${reply.text}');
  await airouter.dispose();
}
```

If OpenAI rate-limits or times out, the request silently fails over to Groq;
if Groq is down too, it lands on your local Ollama. `reply.providerAttempts`
tells you which route was taken.

## Where do API keys go?

Two options:

1. **Inline (prototyping)** — `ProviderSpec.openai(apiKey: 'sk-...')`.
2. **Encrypted vault (production)** — leave `apiKey` null and store keys at
   runtime; they are sealed with AES-256-GCM inside `flutter_secure_storage`:

```dart
await airouter.saveApiKey(providerId: 'openai', apiKey: 'sk-...');
```

See [security.md](security.md) for the full design. Never commit keys — the
[example app](../example) uses the vault approach exclusively.

## Streaming

```dart
final stream = airouter.generateStream(prompt: 'Write a haiku about uptime.');

await for (final event in stream) {
  switch (event) {
    case AiDeltaEvent():
      print(event.text);            // token by token
    case AiDoneEvent():
      print('served by ${event.providerId} after ${event.attempts} attempt(s)');
  }
}
```

Failover happens silently *before the first token*: the stream simply starts
answering from a healthy provider. Once tokens have been emitted, a mid-stream
provider error surfaces as a normal stream error (you never get half of two
answers glued together).

## Conversations

```dart
final reply = await airouter.chat(
  messages: [
    const AiMessage.system('You are a terse assistant.'),
    const AiMessage.user('Hi!'),
    const AiMessage.assistant('Hello.'),
    const AiMessage.user('What can you do?'),
  ],
);
```

## JSON mode

```dart
final result = await airouter.generateJson(
  prompt: 'Extract {title, year} for the movie Alien',
);
print(result['year']); // 1979
```

`generateJson` instructs the model to reply with a JSON object, enables the
provider's native JSON mode (`response_format: json_object`,
`responseMimeType: application/json`, Ollama `format: json`), strips markdown
fences and extracts the object even if the model adds prose. Output that is
not JSON raises `JsonParsingException` with the raw text attached.

## Audio

```dart
// Text to speech (OpenAI, Gemini, Groq). The format can differ from what you
// asked for: Gemini and Groq only make WAV.
final speech = await airouter.speak(text: 'Hello there', voice: 'nova');
await File('greeting.${speech.format.name}').writeAsBytes(speech.audio);

// Speech to text.
final bytes = await File('memo.mp3').readAsBytes();
final note = await airouter.transcribe(audio: bytes, filename: 'memo.mp3');
print(note.text);
```

## What's next

- [failover.md](failover.md) — how failover works, tuned and observed.
- [providers.md](providers.md) — every built-in provider + custom endpoints.
- [usage-and-offline.md](usage-and-offline.md) — analytics and offline queue.
- [server.md](server.md) — shipping an app without provider keys, and answers
  from your own documents.
- [security.md](security.md) — how keys are protected.
