# Providers

## Built-in matrix

| Kind | Factory | Auth | Streaming | JSON mode | TTS | STT |
| --- | --- | --- | --- | --- | --- | --- |
| `openai` | `ProviderSpec.openai()` | Bearer key | SSE | `response_format: json_object` | ✔ `/audio/speech` | ✔ `/audio/transcriptions` |
| `openaiCompatible` | `ProviderSpec.openaiCompatible(...)` | optional | SSE | `response_format` | ✔ if the endpoint has audio | ✔ |
| `groq` | `ProviderSpec.groq()` | Bearer key | SSE | ✔ | ✔ WAV | ✔ |
| `mistral` | `ProviderSpec.mistral()` | Bearer key | SSE | ✔ | – | – |
| `openrouter` | `ProviderSpec.openrouter()` | Bearer key | SSE | forwarded | – | – |
| `deepseek` | `ProviderSpec.deepseek()` | Bearer key | SSE | ✔ | – | – |
| `anthropic` | `ProviderSpec.anthropic()` | `x-api-key` | SSE | prompt-instructed | – | – |
| `gemini` | `ProviderSpec.gemini()` | `x-goog-api-key` | SSE (`alt=sse`) | `responseMimeType` | ✔ WAV | – |
| `ollama` | `ProviderSpec.ollama()` | none | NDJSON | `format: json` | – | – |

Groq, Mistral, OpenRouter and DeepSeek are presets of the OpenAI-compatible
protocol — they only fix the base URL, default models and (for OpenRouter)
attribution headers.

## Ordering: priority + models

Providers are tried by ascending `priority` (ties keep declaration order).
Each spec's `models` list doubles as a routing table:

```dart
ProviderSpec.groq(
  priority: 1,
  models: ['openai/gpt-oss-120b', 'openai/gpt-oss-20b'],
)
```

- `model: 'openai/gpt-oss-120b'` → routed to Groq only.
- No `model` → each provider uses its first listed model (`defaultModel`).
- An empty `models` list means "serve any model" (useful for gateways).

## Custom OpenAI-compatible endpoints

vLLM, llama.cpp server, LiteLLM, internal gateways, cloud routers:

```dart
ProviderSpec.openaiCompatible(
  id: 'acme-gateway',
  baseUrl: 'https://llm.internal.acme.dev/v1',
  apiKey: null,                      // or from the vault
  models: ['qwen2.5-72b-instruct'],
  priority: 3,
  headers: {'X-Team': 'mobile'},     // extra headers on every request
)
```

No key? Leave `apiKey` null and no `Authorization` header is sent — local
servers like llama.cpp or vLLM without `--api-key` work out of the box.

## Ollama

```bash
ollama pull llama3.2
ollama serve   # http://127.0.0.1:11434
```

```dart
ProviderSpec.ollama(models: ['llama3.2', 'qwen2.5:7b']),
```

Ollama costs nothing and needs no key. When it runs on the device itself
(`localhost`, `127.0.0.1`, or `10.0.2.2` from the Android emulator) it also
answers while the device is offline. A phone reaches an Ollama on your computer
by the address of that computer: `ProviderSpec.ollama(baseUrl:
'http://192.168.1.20:11434')`.

## Writing your own adapter

Implement `ProviderAdapter` (plus `SpeechCapable` / `TranscriptionCapable`
when relevant) and build it yourself instead of using `createAirouter`:

```dart
class MyGatewayAdapter implements ProviderAdapter {
  MyGatewayAdapter(this.spec, this.transport);

  @override
  final ProviderSpec spec;
  final HttpTransport transport;

  @override
  String get id => spec.id;

  @override
  String get defaultModel => spec.defaultModel;

  @override
  bool supportsModel(String model) => spec.supportsModel(model);

  @override
  Future<ProviderTextResult> complete(TextCompletionRequest request) async {
    final response = await transport.post(
      Uri.parse('${spec.baseUrl}/v1/answer'),
      headers: {'authorization': 'Bearer ${spec.apiKey}'},
      jsonBody: {'q': request.messages.last.content},
      receiveTimeout: request.options.timeout,
    );
    if (!response.isOk) throwTransportError(response, providerId: id);
    final body = response.json as Map<String, dynamic>;
    return ProviderTextResult(text: body['answer'] as String);
  }

  @override
  Stream<ProviderStreamPiece> streamComplete(TextCompletionRequest request) {
    // Use sseEvents()/jsonLines() from the package to parse the byte stream.
    throw UnsupportedError('streaming not implemented');
  }
}
```

Wire it with the low-level constructor:

```dart
final airouter = Airouter(
  config: AirouterConfig(providers: [mySpec]),
  transport: DioTransport(),
  keyVault: FlutterSecureKeyVault(),
  usageStore: SqfliteUsageStore(await openAirouterDatabase()),
);
```

## Provider-specific request knobs

`GenerationOptions.providerExtras` merges arbitrary fields into the request
body (last word wins):

```dart
await airouter.generate(
  prompt: 'Think step by step.',
  options: GenerationOptions(providerExtras: {'reasoning_effort': 'low'}),
);
```

## Speech and transcription models

| Provider | Speech | Transcription |
| --- | --- | --- |
| OpenAI | `tts-1` | `gpt-transcribe` |
| Gemini | `gemini-3.8-flash-tts` | – |
| Groq | `canopylabs/orpheus-v1-english` | `whisper-large-v3-turbo` |
| OpenAI-compatible | `tts-1` | `whisper-1` |

OpenAI announced that its `/audio/speech` models end on 6 January 2027. Add
Gemini or Groq to the chain if your app speaks. Voices differ too: an OpenAI
voice name (`alloy`, `nova` ...) becomes the default voice of the provider that
answers (`Kore` on Gemini, `tara` on Groq). Name another model per request
(`speak(model: ...)`), or for an endpoint of your own with
`extra: {'speechModel': '...', 'transcriptionModel': '...'}`.

Protocol notes worth knowing:

- Official OpenAI requests use `max_completion_tokens`; compatible providers
  (Groq/Mistral/...) use `max_tokens` — handled for you.
- Anthropic requires `max_tokens`; the adapter defaults it to 1024.
- Anthropic requires alternating roles; the adapter merges consecutive
  same-role messages automatically.
- Gemini maps `system` messages to `systemInstruction` and assistant messages
  to the `model` role.
- `seed` is only sent to official OpenAI (compatibles reject it).
- OpenAI's reasoning models (`o3`, `gpt-5`, `gpt-6` ...) refuse `temperature` and
  `top_p`; they are left out unless `reasoning_effort` is `none`.
