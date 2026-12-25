import 'dart:convert';
import 'dart:typed_data';

import '../models/provider_spec.dart';
import '../models/results.dart';
import '../storage/key_vault.dart';
import '../utils/errors.dart';
import '../utils/multipart.dart';
import 'provider_adapter.dart';
import 'sse.dart';
import 'transport.dart';

/// Adapter for the OpenAI chat-completions protocol.
///
/// Serves `ProviderKind.openai`, `openaiCompatible`, `groq`, `mistral`,
/// `openrouter` and `deepseek` — they only differ by [ProviderSpec.baseUrl],
/// default models and headers. Also implements text-to-speech and
/// transcription (OpenAI-compatible audio endpoints) for the providers that
/// have them, see [supportsSpeech] and [supportsTranscription].
class OpenAiAdapter
    implements
        ProviderAdapter,
        SpeechCapable,
        TranscriptionCapable,
        AudioSupport {
  /// The provider entry this adapter serves.
  @override
  final ProviderSpec spec;

  /// HTTP transport used for every call.
  final HttpTransport transport;

  /// Key vault used when [ProviderSpec.apiKey] is null.
  final KeyVault? keyVault;

  /// Creates an OpenAI-protocol adapter.
  OpenAiAdapter({
    required this.spec,
    required this.transport,
    this.keyVault,
  });

  @override
  String get id => spec.id;

  @override
  String get defaultModel => spec.defaultModel;

  @override
  bool supportsModel(String model) => spec.supportsModel(model);

  bool get _isOfficialOpenAi => spec.kind == ProviderKind.openai;

  @override
  bool get supportsSpeech => _speechModel != null;

  @override
  bool get supportsTranscription => _transcriptionModel != null;

  String? get _speechModel {
    final configured = spec.extra['speechModel'];
    if (configured is String) return configured;
    return switch (spec.kind) {
      ProviderKind.openai || ProviderKind.openaiCompatible => 'tts-1',
      ProviderKind.groq => 'canopylabs/orpheus-v1-english',
      _ => null,
    };
  }

  String? get _transcriptionModel {
    final configured = spec.extra['transcriptionModel'];
    if (configured is String) return configured;
    return switch (spec.kind) {
      ProviderKind.openai => 'gpt-transcribe',
      ProviderKind.openaiCompatible => 'whisper-1',
      ProviderKind.groq => 'whisper-large-v3-turbo',
      _ => null,
    };
  }

  // Other providers do not know the voice names of OpenAI.
  String _voiceFor(String voice) {
    if (!kOpenAiVoices.contains(voice)) return voice;
    final preferred = spec.extra['defaultVoice'];
    if (preferred is String) return preferred;
    return spec.kind == ProviderKind.groq ? 'tara' : voice;
  }

  @override
  Future<ProviderTextResult> complete(TextCompletionRequest request) async {
    final response = await _postChat(request, stream: false);
    if (!response.isOk) throwTransportError(response, providerId: id);

    final json = response.json;
    if (json is! Map<String, dynamic>) {
      throw ProviderServerException('unparseable response body',
          providerId: id);
    }
    _throwIfEmbeddedError(json);

    String text = '';
    String? finishReason;
    final choices = json['choices'];
    if (choices is List && choices.isNotEmpty) {
      final choice = choices.first;
      if (choice is Map<String, dynamic>) {
        final message = choice['message'];
        if (message is Map<String, dynamic>) {
          final content = message['content'];
          if (content is String) text = content;
        }
        finishReason = _normalizeFinish(choice['finish_reason']);
      }
    }
    return ProviderTextResult(
      text: text,
      usage: _usageOf(json['usage']),
      finishReason: finishReason,
    );
  }

  @override
  Stream<ProviderStreamPiece> streamComplete(
    TextCompletionRequest request,
  ) async* {
    final apiKey = await resolveApiKey(spec, keyVault);
    final stream = await transport.postStream(
      _chatUrl(),
      headers: _headers(apiKey),
      jsonBody: _chatBody(request, stream: true),
      receiveTimeout: request.options.timeout,
    );
    if (!stream.isOk) {
      final response = await drainStream(stream);
      throwTransportError(response, providerId: id);
    }

    TokenUsage? usage;
    String? finishReason;
    var sawEvent = false;
    var sawDone = false;
    try {
      await for (final event in sseEvents(stream.bytes)) {
        if (event.data == '[DONE]') {
          sawDone = true;
          break;
        }
        sawEvent = true;
        final chunk = _tryDecode(event.data);
        if (chunk == null) continue;
        _throwIfEmbeddedError(chunk);

        final choices = chunk['choices'];
        if (choices is List && choices.isNotEmpty) {
          final choice = choices.first;
          if (choice is Map<String, dynamic>) {
            final delta = choice['delta'];
            if (delta is Map<String, dynamic>) {
              final content = delta['content'];
              if (content is String && content.isNotEmpty) {
                yield ProviderTextPiece(content);
              }
            }
            finishReason ??= _normalizeFinish(choice['finish_reason']);
          }
        }
        final chunkUsage = _usageOf(chunk['usage']);
        if (chunkUsage != null) usage = chunkUsage;
      }
    } on Object catch (error) {
      throw translateStreamError(error);
    }

    if (!sawEvent) {
      throw ProviderServerException('empty response stream', providerId: id);
    }
    if (!sawDone && finishReason == null) {
      throw ProviderServerException(
        'incomplete stream (the connection ended early)',
        providerId: id,
      );
    }
    yield ProviderDonePiece(usage: usage, finishReason: finishReason);
  }

  @override
  Future<SpeechResult> speak(SpeechRequest request) async {
    final apiKey = await resolveApiKey(spec, keyVault);
    final model = request.model ?? _speechModel ?? 'tts-1';
    final voice = _voiceFor(request.voice);
    final isGroq = spec.kind == ProviderKind.groq;
    final format = isGroq ? SpeechFormat.wav : request.format;
    final response = await transport.post(
      Uri.parse('${spec.baseUrl}/audio/speech'),
      headers: _headers(apiKey),
      jsonBody: <String, dynamic>{
        'model': model,
        'input': request.text,
        'voice': voice,
        'response_format': format.wireName,
        if (request.instructions != null && !isGroq)
          'instructions': request.instructions,
      },
      receiveTimeout: const Duration(minutes: 2),
    );
    if (!response.isOk) throwTransportError(response, providerId: id);
    return SpeechResult(
      audio: Uint8List.fromList(response.body),
      contentType: response.headers['content-type'] ??
          (isGroq ? 'audio/wav' : 'audio/mpeg'),
      model: model,
      voice: voice,
      format: format,
    );
  }

  @override
  Future<Transcription> transcribe(TranscriptionRequest request) async {
    final apiKey = await resolveApiKey(spec, keyVault);
    final model = request.model ?? _transcriptionModel ?? 'whisper-1';
    final body = buildMultipartBody(
      <String, String>{
        'model': model,
        // gpt-transcribe takes a list of languages instead of one.
        if (request.language != null)
          (model.startsWith('gpt-transcribe') ? 'languages[]' : 'language'):
              request.language!,
        if (request.prompt != null) 'prompt': request.prompt!,
      },
      <MimePart>[
        MimePart(
          name: 'file',
          filename: request.filename,
          contentType: 'application/octet-stream',
          bytes: request.audio,
        ),
      ],
    );
    final response = await transport.post(
      Uri.parse('${spec.baseUrl}/audio/transcriptions'),
      headers: _headers(apiKey),
      byteBody: body,
      contentType: 'multipart/form-data; boundary=$kAirouterMultipartBoundary',
      receiveTimeout: const Duration(minutes: 2),
    );
    if (!response.isOk) throwTransportError(response, providerId: id);
    final json = response.json;
    final text =
        json is Map<String, dynamic> ? (json['text'] as String? ?? '') : '';
    return Transcription(text: text, model: model);
  }

  Uri _chatUrl() => Uri.parse('${spec.baseUrl}/chat/completions');

  Map<String, String> _headers(String? apiKey) => <String, String>{
        if (apiKey != null) 'authorization': 'Bearer $apiKey',
        ...spec.headers,
      };

  Future<TransportResponse> _postChat(
    TextCompletionRequest request, {
    required bool stream,
  }) async {
    final apiKey = await resolveApiKey(spec, keyVault);
    return transport.post(
      _chatUrl(),
      headers: _headers(apiKey),
      jsonBody: _chatBody(request, stream: stream),
      receiveTimeout: request.options.timeout,
    );
  }

  Map<String, dynamic> _chatBody(
    TextCompletionRequest request, {
    required bool stream,
  }) {
    final options = request.options;
    final sampling = _acceptsSampling(request);
    return <String, dynamic>{
      'model': request.model,
      'messages': <Map<String, dynamic>>[
        for (final message in request.messages)
          <String, dynamic>{
            'role': message.role.name,
            'content': message.content
          },
      ],
      if (sampling && options.temperature != null)
        'temperature': options.temperature,
      if (options.maxTokens != null)
        (_isOfficialOpenAi ? 'max_completion_tokens' : 'max_tokens'):
            options.maxTokens,
      if (sampling && options.topP != null) 'top_p': options.topP,
      if (options.stopSequences != null && options.stopSequences!.isNotEmpty)
        'stop': options.stopSequences,
      if (_isOfficialOpenAi && options.seed != null) 'seed': options.seed,
      if (options.jsonResponse)
        'response_format': <String, dynamic>{'type': 'json_object'},
      'stream': stream,
      if (stream && _isOfficialOpenAi)
        'stream_options': <String, dynamic>{'include_usage': true},
      if (options.providerExtras != null) ...options.providerExtras!,
    };
  }

  // OpenAI's reasoning models answer 400 to `temperature` and `top_p`, unless
  // reasoning is switched off.
  bool _acceptsSampling(TextCompletionRequest request) {
    if (!_isOfficialOpenAi) return true;
    if (request.options.providerExtras?['reasoning_effort'] == 'none') {
      return true;
    }
    final model = request.model.toLowerCase();
    return !const <String>['o1', 'o3', 'o4', 'gpt-5', 'gpt-6']
        .any(model.startsWith);
  }

  void _throwIfEmbeddedError(Map<String, dynamic> json) {
    final error = json['error'];
    if (error is Map<String, dynamic>) {
      throw ProviderServerException(
        (error['message'] as String?) ?? 'provider error',
        providerId: id,
      );
    }
  }

  static Map<String, dynamic>? _tryDecode(String data) {
    try {
      final decoded = jsonDecode(data);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static TokenUsage? _usageOf(dynamic usage) {
    if (usage is! Map<String, dynamic>) return null;
    return TokenUsage(
      promptTokens: ((usage['prompt_tokens'] ?? 0) as num).toInt(),
      completionTokens: ((usage['completion_tokens'] ?? 0) as num).toInt(),
      totalTokens: ((usage['total_tokens'] ?? 0) as num).toInt(),
    );
  }

  static String? _normalizeFinish(dynamic raw) {
    if (raw is! String) return null;
    switch (raw) {
      case 'stop':
      case 'length':
      case 'content_filter':
        return raw;
      default:
        return 'other';
    }
  }
}
