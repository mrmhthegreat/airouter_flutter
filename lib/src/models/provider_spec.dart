import '../utils/url.dart';

/// Kinds of providers `airouter_flutter` knows how to talk to.
///
/// Groq, Mistral, OpenRouter, DeepSeek and any vLLM / llama.cpp / gateway
/// endpoint are all [openaiCompatible]; the presets only fill in base URLs
/// and sensible default models.
enum ProviderKind {
  /// Official OpenAI API (adds `max_completion_tokens` + JSON mode + audio).
  openai,

  /// Any endpoint that speaks the OpenAI chat-completions protocol.
  openaiCompatible,

  /// Groq (OpenAI-compatible, free tier available).
  groq,

  /// Mistral AI (OpenAI-compatible).
  mistral,

  /// OpenRouter (OpenAI-compatible, hundreds of models behind one key).
  openrouter,

  /// DeepSeek (OpenAI-compatible).
  deepseek,

  /// Anthropic Claude (`/v1/messages` protocol).
  anthropic,

  /// Google Gemini (`generateContent` protocol).
  gemini,

  /// Ollama local server (`/api/chat` NDJSON protocol, no API key).
  ollama,
}

/// Declarative description of one provider entry in the routing chain.
///
/// Prefer the named factories; the raw constructor exists for advanced
/// setups (custom base URLs, gateway headers, and so on):
/// ```dart
/// ProviderSpec(
///   id: 'my-gateway',
///   kind: ProviderKind.openaiCompatible,
///   baseUrl: 'https://llm.internal.acme.dev/v1',
///   models: ['qwen2.5-72b'],
///   priority: 5,
///   headers: {'X-Team': 'mobile'},
/// )
/// ```
class ProviderSpec {
  /// Unique id of this entry, also used as the API-key slot in the [KeyVault].
  final String id;

  /// Which adapter implementation handles this provider.
  final ProviderKind kind;

  /// API root, without a trailing slash.
  final String baseUrl;

  /// Inline API key. Prefer `KeyVault` storage and leave this `null`.
  final String? apiKey;

  /// Models this entry is allowed to serve (first = default).
  ///
  /// An empty list means "serve any requested model".
  final List<String> models;

  /// Lower values are tried first. Entries with equal priority keep their
  /// declaration order.
  final int priority;

  /// Extra headers merged into every request (after auth headers).
  final Map<String, String> headers;

  /// Settings for the adapter (rarely needed).
  ///
  /// OpenAI-compatible entries read `speechModel` and `transcriptionModel`
  /// (the audio models of this endpoint) and `defaultVoice` (used instead of
  /// an OpenAI voice name).
  final Map<String, dynamic> extra;

  /// Creates a raw spec.
  const ProviderSpec({
    required this.id,
    required this.kind,
    required this.baseUrl,
    this.apiKey,
    this.models = const [],
    this.priority = 0,
    this.headers = const {},
    this.extra = const {},
  });

  /// Official OpenAI endpoint.
  factory ProviderSpec.openai({
    String id = 'openai',
    String? apiKey,
    List<String> models = const ['gpt-6-luna'],
    int priority = 0,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com/v1',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// Any OpenAI-compatible endpoint (vLLM, llama.cpp, LiteLLM, gateways...).
  factory ProviderSpec.openaiCompatible({
    required String id,
    required String baseUrl,
    String? apiKey,
    List<String> models = const [],
    int priority = 0,
    Map<String, String> headers = const {},
    Map<String, dynamic> extra = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.openaiCompatible,
        baseUrl: baseUrl,
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
        extra: extra,
      );

  /// Groq cloud (free tier available).
  factory ProviderSpec.groq({
    String id = 'groq',
    String? apiKey,
    List<String> models = const ['openai/gpt-oss-120b', 'openai/gpt-oss-20b'],
    int priority = 1,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.groq,
        baseUrl: 'https://api.groq.com/openai/v1',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// Mistral AI.
  factory ProviderSpec.mistral({
    String id = 'mistral',
    String? apiKey,
    List<String> models = const ['mistral-large-latest'],
    int priority = 2,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.mistral,
        baseUrl: 'https://api.mistral.ai/v1',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// OpenRouter (one key, hundreds of models).
  factory ProviderSpec.openrouter({
    String id = 'openrouter',
    String? apiKey,
    List<String> models = const ['openrouter/auto'],
    int priority = 2,
    Map<String, String> headers = const {'X-Title': 'airouter_flutter'},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.openrouter,
        baseUrl: 'https://openrouter.ai/api/v1',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// DeepSeek.
  factory ProviderSpec.deepseek({
    String id = 'deepseek',
    String? apiKey,
    List<String> models = const ['deepseek-v4-flash'],
    int priority = 2,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.deepseek,
        baseUrl: 'https://api.deepseek.com/v1',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// Anthropic Claude.
  factory ProviderSpec.anthropic({
    String id = 'anthropic',
    String? apiKey,
    List<String> models = const ['claude-sonnet-5-6'],
    int priority = 0,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.anthropic,
        baseUrl: 'https://api.anthropic.com/v1',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// Google Gemini.
  factory ProviderSpec.gemini({
    String id = 'gemini',
    String? apiKey,
    List<String> models = const ['gemini-3.5-flash-lite'],
    int priority = 1,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.gemini,
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// Local Ollama daemon (`ollama serve`), no API key needed.
  factory ProviderSpec.ollama({
    String id = 'ollama',
    String baseUrl = 'http://127.0.0.1:11434',
    List<String> models = const ['llama3.2'],
    int priority = 10,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.ollama,
        baseUrl: baseUrl,
        models: models,
        priority: priority,
        headers: headers,
      );

  /// An airouter server (`airouter serve`), the Go or the Python one.
  ///
  /// The provider keys stay on the server and the app only holds a tenant key
  /// (`air_...`), which can be limited and replaced at any time. This is the
  /// safe way to ship an app to other people: a provider key inside an app can
  /// always be extracted. For answers from your own documents see
  /// [KnowledgeClient].
  factory ProviderSpec.airouterServer({
    required String serverUrl,
    String id = 'airouter',
    String? apiKey,
    List<String> models = const ['auto'],
    int priority = 0,
    Map<String, String> headers = const {},
  }) =>
      ProviderSpec(
        id: id,
        kind: ProviderKind.openaiCompatible,
        baseUrl: '${withoutTrailingSlash(serverUrl)}/v1',
        apiKey: apiKey,
        models: models,
        priority: priority,
        headers: headers,
        extra: const <String, dynamic>{
          'speechModel': 'auto',
          'transcriptionModel': 'auto',
          'defaultVoice': '',
        },
      );

  /// Whether this kind always needs an API key.
  ///
  /// Ollama and self-hosted OpenAI-compatible servers often have none.
  bool get requiresApiKey =>
      kind != ProviderKind.ollama && kind != ProviderKind.openaiCompatible;

  /// Whether the server runs on this device (or on the computer that hosts
  /// the Android emulator), so that it is reachable without a network.
  bool get isLocal {
    final host = Uri.tryParse(baseUrl)?.host ?? '';
    return host == 'localhost' ||
        host == '::1' ||
        host == '10.0.2.2' ||
        host.startsWith('127.');
  }

  /// Whether this entry serves [model] (case-insensitive; empty [models]
  /// means "any model").
  bool supportsModel(String model) {
    if (models.isEmpty) return true;
    final lower = model.toLowerCase();
    return models.any((m) => m.toLowerCase() == lower);
  }

  /// The model used when a request does not name one.
  String get defaultModel => models.isEmpty ? 'gpt-6-luna' : models.first;

  @override
  bool operator ==(Object other) => other is ProviderSpec && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'ProviderSpec($id, ${kind.name}, $baseUrl, '
      'priority: $priority, models: $models)';
}
