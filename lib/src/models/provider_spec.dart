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

  /// Provider-specific extras kept for adapters (rarely needed).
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
    List<String> models = const ['gpt-4o-mini'],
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
    List<String> models = const ['llama-3.3-70b-versatile'],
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
    Map<String, String> headers = const {
      'HTTP-Referer': 'https://airouter.dev',
      'X-Title': 'airouter_flutter',
    },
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
    List<String> models = const ['deepseek-chat'],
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
    List<String> models = const ['claude-sonnet-4-20250514'],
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
    List<String> models = const ['gemini-2.5-flash'],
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

  /// Whether this kind needs an API key to authenticate.
  bool get requiresApiKey => kind != ProviderKind.ollama;

  /// Whether this entry serves [model] (case-insensitive; empty [models]
  /// means "any model").
  bool supportsModel(String model) {
    if (models.isEmpty) return true;
    final lower = model.toLowerCase();
    return models.any((m) => m.toLowerCase() == lower);
  }

  /// The model used when a request does not name one.
  String get defaultModel => models.isEmpty ? 'gpt-4o-mini' : models.first;

  @override
  bool operator ==(Object other) => other is ProviderSpec && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'ProviderSpec($id, ${kind.name}, $baseUrl, '
      'priority: $priority, models: $models)';
}
