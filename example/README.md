# airouter_flutter example app

A chat application that demonstrates every headline feature of
`airouter_flutter`:

- **Streaming chat** — `airouter.chatStream(...)` renders tokens as they
  arrive and sends the conversation so far.
- **Automatic failover** — a banner appears whenever `FailoverEvent` /
  `ProviderFailedEvent` / `ProviderRecoveredEvent` fire; the answer arrives
  from whichever provider survived.
- **Provider settings** — paste API keys in the Settings screen; they are
  stored with `flutter_secure_storage` + AES-256-GCM (never in the repo).
- **Usage report** — tokens, requests, failures and mean latency per
  provider, straight from the SQLite usage store.
- **Text-to-speech** — replay any assistant answer with
  `airouter.speak(...)` and `just_audio`.

## Run it

```bash
cd example
flutter pub get
flutter run
```

Then:

1. Open **Settings** and paste an API key for at least one cloud provider
   (OpenAI, Groq, ...). If you run [Ollama](https://ollama.com) locally,
   zero keys are needed: `ollama pull llama3.2 && ollama serve`.
2. Chat away — pull a provider's key (or shut down Ollama) mid-conversation
   and watch the failover banner kick in.

The default provider chain is defined in `lib/main.dart`:

```dart
final airouter = await createAirouter(
  config: AirouterConfig(
    providers: [
      ProviderSpec.openai(priority: 0),        // primary
      ProviderSpec.groq(priority: 1),          // backup #1 (free tier)
      ProviderSpec.ollama(priority: 10),       // last resort, local
    ],
    enableOfflineQueue: true,
  ),
);
```
