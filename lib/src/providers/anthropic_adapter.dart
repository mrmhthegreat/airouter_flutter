import 'dart:convert';

import '../models/messages.dart';
import '../models/provider_spec.dart';
import '../models/results.dart';
import '../storage/key_vault.dart';
import '../utils/errors.dart';
import 'provider_adapter.dart';
import 'sse.dart';
import 'transport.dart';

/// Adapter for the Anthropic Messages API (`/v1/messages`).
///
/// Translates [AiMessage]s into Anthropic's shape: system messages become
/// the top-level `system` field and consecutive same-role messages are
/// merged because Anthropic requires alternating user/assistant turns.
class AnthropicAdapter implements ProviderAdapter {
  /// The provider entry this adapter serves.
  @override
  final ProviderSpec spec;

  /// HTTP transport used for every call.
  final HttpTransport transport;

  /// Key vault used when [ProviderSpec.apiKey] is null.
  final KeyVault? keyVault;

  /// Creates an Anthropic adapter.
  AnthropicAdapter({
    required this.spec,
    required this.transport,
    this.keyVault,
  });

  static const String _anthropicVersion = '2023-06-01';
  static const int _defaultMaxTokens = 1024;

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
      Uri.parse('${spec.baseUrl}/messages'),
      headers: _headers(apiKey),
      jsonBody: _body(request, stream: false),
      receiveTimeout: request.options.timeout,
    );
    if (!response.isOk) throwTransportError(response, providerId: id);

    final json = response.json;
    if (json is! Map<String, dynamic>) {
      throw ProviderServerException('unparseable response body',
          providerId: id);
    }

    final buffer = StringBuffer();
    final content = json['content'];
    if (content is List) {
      for (final part in content) {
        if (part is Map<String, dynamic> && part['type'] == 'text') {
          final text = part['text'];
          if (text is String) buffer.write(text);
        }
      }
    }

    final usage = _usageOf(json['usage']);
    return ProviderTextResult(
      text: buffer.toString(),
      usage: usage,
      finishReason: _normalizeFinish(json['stop_reason']),
    );
  }

  @override
  Stream<ProviderStreamPiece> streamComplete(
    TextCompletionRequest request,
  ) async* {
    final apiKey = await resolveApiKey(spec, keyVault);
    final stream = await transport.postStream(
      Uri.parse('${spec.baseUrl}/messages'),
      headers: _headers(apiKey),
      jsonBody: _body(request, stream: true),
      receiveTimeout: request.options.timeout,
    );
    if (!stream.isOk) {
      final response = await drainStream(stream);
      throwTransportError(response, providerId: id);
    }

    var inputTokens = 0;
    var outputTokens = 0;
    String? finishReason;
    var sawMessageStop = false;

    try {
      await for (final event in sseEvents(stream.bytes)) {
        final data = _tryDecode(event.data);
        if (data == null) continue;
        switch (event.event) {
          case 'message_start':
            final message = data['message'];
            if (message is Map<String, dynamic>) {
              inputTokens = _readInt(message['usage'], 'input_tokens');
            }
            break;
          case 'content_block_delta':
            final delta = data['delta'];
            if (delta is Map<String, dynamic> &&
                delta['type'] == 'text_delta') {
              final text = delta['text'];
              if (text is String && text.isNotEmpty) {
                yield ProviderTextPiece(text);
              }
            }
            break;
          case 'message_delta':
            final delta = data['delta'];
            if (delta is Map<String, dynamic>) {
              finishReason ??= _normalizeFinish(delta['stop_reason']);
            }
            outputTokens = _readInt(data['usage'], 'output_tokens');
            break;
          case 'message_stop':
            sawMessageStop = true;
            break;
          case 'error':
            final error = data['error'];
            final message = error is Map<String, dynamic>
                ? (error['message'] as String? ?? 'stream error')
                : 'stream error';
            throw ProviderServerException(message, providerId: id);
          default:
            // `ping`, `content_block_start`, `content_block_stop`, ...
            break;
        }
      }
    } on Object catch (error) {
      throw translateStreamError(error);
    }

    if (!sawMessageStop) {
      throw ProviderServerException(
        'incomplete stream (no message_stop event)',
        providerId: id,
      );
    }
    yield ProviderDonePiece(
      usage: TokenUsage(
        promptTokens: inputTokens,
        completionTokens: outputTokens,
        totalTokens: inputTokens + outputTokens,
      ),
      finishReason: finishReason,
    );
  }

  Map<String, String> _headers(String? apiKey) => <String, String>{
        if (apiKey != null) 'x-api-key': apiKey,
        'anthropic-version': _anthropicVersion,
        ...spec.headers,
      };

  Map<String, dynamic> _body(
    TextCompletionRequest request, {
    required bool stream,
  }) {
    final options = request.options;
    final systemText = request.messages
        .where((m) => m.role == AiRole.system)
        .map((m) => m.content)
        .join('\n');
    final chat = _mergeConsecutiveRoles(
      request.messages.where((m) => m.role != AiRole.system).toList(),
    );
    return <String, dynamic>{
      'model': request.model,
      'max_tokens': options.maxTokens ?? _defaultMaxTokens,
      if (systemText.isNotEmpty) 'system': systemText,
      'messages': <Map<String, dynamic>>[
        for (final message in chat)
          <String, dynamic>{
            'role': message.role == AiRole.assistant ? 'assistant' : 'user',
            'content': message.content,
          },
      ],
      if (options.temperature != null) 'temperature': options.temperature,
      if (options.topP != null) 'top_p': options.topP,
      if (options.stopSequences != null && options.stopSequences!.isNotEmpty)
        'stop_sequences': options.stopSequences,
      'stream': stream,
      if (options.providerExtras != null) ...options.providerExtras!,
    };
  }

  static List<AiMessage> _mergeConsecutiveRoles(List<AiMessage> messages) {
    final merged = <AiMessage>[];
    for (final message in messages) {
      if (merged.isNotEmpty && merged.last.role == message.role) {
        merged[merged.length - 1] = AiMessage(
          role: message.role,
          content: '${merged.last.content}\n\n${message.content}',
        );
      } else {
        merged.add(message);
      }
    }
    return merged;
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
    final input = _readInt(usage, 'input_tokens');
    final output = _readInt(usage, 'output_tokens');
    return TokenUsage(
      promptTokens: input,
      completionTokens: output,
      totalTokens: input + output,
    );
  }

  static int _readInt(dynamic map, String key) {
    if (map is! Map<String, dynamic>) return 0;
    final value = map[key];
    return value is num ? value.toInt() : 0;
  }

  static String? _normalizeFinish(dynamic raw) {
    if (raw is! String) return null;
    switch (raw) {
      case 'end_turn':
      case 'stop_sequence':
        return 'stop';
      case 'max_tokens':
        return 'length';
      case 'refusal':
        return 'content_filter';
      default:
        return 'other';
    }
  }
}
