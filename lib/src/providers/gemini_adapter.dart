import 'dart:convert';
import 'dart:typed_data';

import '../models/messages.dart';
import '../models/provider_spec.dart';
import '../models/results.dart';
import '../storage/key_vault.dart';
import '../utils/errors.dart';
import '../utils/wav.dart';
import 'provider_adapter.dart';
import 'sse.dart';
import 'transport.dart';

/// Adapter for the Google Gemini API (`generateContent` / `streamGenerateContent`).
///
/// Maps [AiMessage] roles to Gemini's `user`/`model` contents, system
/// messages to `systemInstruction`, and JSON mode to `responseMimeType`.
/// Speech comes from Gemini's own text-to-speech models, always as WAV.
class GeminiAdapter implements ProviderAdapter, SpeechCapable {
  /// The provider entry this adapter serves.
  @override
  final ProviderSpec spec;

  /// HTTP transport used for every call.
  final HttpTransport transport;

  /// Key vault used when [ProviderSpec.apiKey] is null.
  final KeyVault? keyVault;

  /// Creates a Gemini adapter.
  GeminiAdapter({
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

  @override
  Future<ProviderTextResult> complete(TextCompletionRequest request) async {
    final apiKey = await resolveApiKey(spec, keyVault);
    final response = await transport.post(
      _url(request.model, streaming: false),
      headers: _headers(apiKey),
      jsonBody: _body(request),
      receiveTimeout: request.options.timeout,
    );
    if (!response.isOk) throwTransportError(response, providerId: id);

    final json = response.json;
    if (json is! Map<String, dynamic>) {
      throw ProviderServerException('unparseable response body',
          providerId: id);
    }
    _throwIfError(json);

    return ProviderTextResult(
      text: _candidateText(json),
      usage: _usageOf(json['usageMetadata']),
      finishReason: _candidateFinishReason(json),
    );
  }

  @override
  Stream<ProviderStreamPiece> streamComplete(
    TextCompletionRequest request,
  ) async* {
    final apiKey = await resolveApiKey(spec, keyVault);
    final stream = await transport.postStream(
      _url(request.model, streaming: true),
      headers: _headers(apiKey),
      jsonBody: _body(request),
      receiveTimeout: request.options.timeout,
    );
    if (!stream.isOk) {
      final response = await drainStream(stream);
      throwTransportError(response, providerId: id);
    }

    TokenUsage? usage;
    String? finishReason;
    var sawEvent = false;

    try {
      await for (final event in sseEvents(stream.bytes)) {
        final chunk = _tryDecode(event.data);
        if (chunk == null) continue;
        sawEvent = true;
        _throwIfError(chunk);

        final text = _candidateText(chunk);
        if (text.isNotEmpty) yield ProviderTextPiece(text);
        finishReason ??= _candidateFinishReason(chunk);
        final chunkUsage = _usageOf(chunk['usageMetadata']);
        if (chunkUsage != null) usage = chunkUsage;
      }
    } on Object catch (error) {
      throw translateStreamError(error);
    }

    if (!sawEvent) {
      throw ProviderServerException('empty response stream', providerId: id);
    }
    if (finishReason == null) {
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
    final model = request.model ?? _speechModel;
    final voice =
        kOpenAiVoices.contains(request.voice) ? 'Kore' : request.voice;
    final instructions = request.instructions;
    final response = await transport.post(
      _url(model, streaming: false),
      headers: _headers(apiKey),
      jsonBody: <String, dynamic>{
        'contents': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{
                'text': instructions == null
                    ? request.text
                    : '$instructions: ${request.text}',
              },
            ],
          },
        ],
        'generationConfig': <String, dynamic>{
          'responseModalities': <String>['AUDIO'],
          'speechConfig': <String, dynamic>{
            'voiceConfig': <String, dynamic>{
              'prebuiltVoiceConfig': <String, dynamic>{'voiceName': voice},
            },
          },
        },
      },
      receiveTimeout: const Duration(minutes: 2),
    );
    if (!response.isOk) throwTransportError(response, providerId: id);

    final json = response.json;
    if (json is Map<String, dynamic>) _throwIfError(json);
    final audio = _inlineAudio(json);
    if (audio == null) {
      throw ProviderServerException('the answer has no audio', providerId: id);
    }
    return SpeechResult(
      audio: wavFromPcm(audio.bytes, sampleRate: audio.sampleRate),
      contentType: 'audio/wav',
      model: model,
      voice: voice,
      format: SpeechFormat.wav,
    );
  }

  static const String _speechModel = 'gemini-3.8-flash-tts';

  static ({Uint8List bytes, int sampleRate})? _inlineAudio(dynamic json) {
    for (final part in _parts(json)) {
      final inline = part['inlineData'];
      if (inline is! Map<String, dynamic>) continue;
      final data = inline['data'];
      if (data is! String || data.isEmpty) continue;
      final rate = RegExp(r'rate=(\d+)').firstMatch('${inline['mimeType']}');
      try {
        return (
          bytes: base64Decode(data),
          sampleRate: rate == null ? 24000 : int.parse(rate.group(1)!),
        );
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  Uri _url(String model, {required bool streaming}) {
    final action =
        streaming ? 'streamGenerateContent?alt=sse' : 'generateContent';
    return Uri.parse('${spec.baseUrl}/models/$model:$action');
  }

  Map<String, String> _headers(String? apiKey) => <String, String>{
        if (apiKey != null) 'x-goog-api-key': apiKey,
        ...spec.headers,
      };

  Map<String, dynamic> _body(TextCompletionRequest request) {
    final options = request.options;
    final systemText = request.messages
        .where((m) => m.role == AiRole.system)
        .map((m) => m.content)
        .join('\n');
    return <String, dynamic>{
      'contents': <Map<String, dynamic>>[
        for (final message
            in request.messages.where((m) => m.role != AiRole.system))
          <String, dynamic>{
            'role': message.role == AiRole.assistant ? 'model' : 'user',
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{'text': message.content},
            ],
          },
      ],
      if (systemText.isNotEmpty)
        'systemInstruction': <String, dynamic>{
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': systemText},
          ],
        },
      'generationConfig': <String, dynamic>{
        if (options.temperature != null) 'temperature': options.temperature,
        if (options.maxTokens != null) 'maxOutputTokens': options.maxTokens,
        if (options.topP != null) 'topP': options.topP,
        if (options.stopSequences != null && options.stopSequences!.isNotEmpty)
          'stopSequences': options.stopSequences,
        if (options.jsonResponse) 'responseMimeType': 'application/json',
      },
      if (options.providerExtras != null) ...options.providerExtras!,
    };
  }

  void _throwIfError(Map<String, dynamic> json) {
    final error = json['error'];
    if (error is Map<String, dynamic>) {
      final status = error['status'];
      final message = (error['message'] as String?) ?? 'provider error';
      if (status == 'UNAUTHENTICATED' || status == 'PERMISSION_DENIED') {
        throw ProviderAuthException(message, providerId: id);
      }
      if (status == 'RESOURCE_EXHAUSTED') {
        throw RateLimitedException(message, providerId: id);
      }
      throw ProviderServerException(message, providerId: id);
    }
  }

  /// The parts of the first candidate.
  static List<Map<String, dynamic>> _parts(dynamic json) {
    if (json is! Map<String, dynamic>) return const [];
    final candidates = json['candidates'];
    if (candidates is! List || candidates.isEmpty) return const [];
    final candidate = candidates.first;
    if (candidate is! Map<String, dynamic>) return const [];
    final content = candidate['content'];
    if (content is! Map<String, dynamic>) return const [];
    final parts = content['parts'];
    if (parts is! List) return const [];
    return parts.whereType<Map<String, dynamic>>().toList();
  }

  static String _candidateText(Map<String, dynamic> json) {
    final buffer = StringBuffer();
    for (final part in _parts(json)) {
      if (part['thought'] == true) continue; // reasoning, not the answer
      final text = part['text'];
      if (text is String) buffer.write(text);
    }
    return buffer.toString();
  }

  static String? _candidateFinishReason(Map<String, dynamic> json) {
    final feedback = json['promptFeedback'];
    if (feedback is Map<String, dynamic> && feedback['blockReason'] != null) {
      return 'content_filter'; // the prompt itself was refused
    }
    final candidates = json['candidates'];
    if (candidates is List && candidates.isNotEmpty) {
      final candidate = candidates.first;
      if (candidate is Map<String, dynamic>) {
        return _normalizeFinish(candidate['finishReason']);
      }
    }
    return null;
  }

  static TokenUsage? _usageOf(dynamic usageMetadata) {
    if (usageMetadata is! Map<String, dynamic>) return null;
    final prompt = _readInt(usageMetadata, 'promptTokenCount');
    final candidates = _readInt(usageMetadata, 'candidatesTokenCount');
    final total = _readInt(usageMetadata, 'totalTokenCount');
    return TokenUsage(
      promptTokens: prompt,
      completionTokens: candidates,
      totalTokens: total == 0 ? prompt + candidates : total,
    );
  }

  static int _readInt(Map<String, dynamic> map, String key) {
    final value = map[key];
    return value is num ? value.toInt() : 0;
  }

  static String? _normalizeFinish(dynamic raw) {
    if (raw is! String) return null;
    switch (raw) {
      case 'STOP':
        return 'stop';
      case 'MAX_TOKENS':
        return 'length';
      case 'SAFETY':
      case 'RECITATION':
      case 'PROHIBITED_CONTENT':
        return 'content_filter';
      default:
        return 'other';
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
}
