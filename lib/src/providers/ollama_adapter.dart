import '../models/provider_spec.dart';
import '../models/results.dart';
import '../storage/key_vault.dart';
import '../utils/errors.dart';
import 'provider_adapter.dart';
import 'sse.dart';
import 'transport.dart';

/// Adapter for a local Ollama daemon (`/api/chat`, NDJSON streaming).
///
/// Ollama needs no API key; point [ProviderSpec.baseUrl] at your daemon
/// (`http://127.0.0.1:11434` by default) and run `ollama pull <model>`.
class OllamaAdapter implements ProviderAdapter {
  /// The provider entry this adapter serves.
  @override
  final ProviderSpec spec;

  /// HTTP transport used for every call.
  final HttpTransport transport;

  /// Key vault (unused; Ollama is keyless — kept for interface symmetry).
  final KeyVault? keyVault;

  /// Creates an Ollama adapter.
  OllamaAdapter({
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
    final response = await transport.post(
      Uri.parse('${spec.baseUrl}/api/chat'),
      headers: <String, String>{...spec.headers},
      jsonBody: _body(request, stream: false),
      receiveTimeout: request.options.timeout,
    );
    if (!response.isOk) throwTransportError(response, providerId: id);

    final json = response.json;
    if (json is! Map<String, dynamic>) {
      throw ProviderServerException('unparseable response body',
          providerId: id);
    }

    String text = '';
    final message = json['message'];
    if (message is Map<String, dynamic>) {
      final content = message['content'];
      if (content is String) text = content;
    }
    return ProviderTextResult(
      text: text,
      usage: _usageOf(json),
      finishReason: _normalizeFinish(json['done_reason']),
    );
  }

  @override
  Stream<ProviderStreamPiece> streamComplete(
    TextCompletionRequest request,
  ) async* {
    final stream = await transport.postStream(
      Uri.parse('${spec.baseUrl}/api/chat'),
      headers: <String, String>{...spec.headers},
      jsonBody: _body(request, stream: true),
      receiveTimeout: request.options.timeout,
    );
    if (!stream.isOk) {
      final response = await drainStream(stream);
      throwTransportError(response, providerId: id);
    }

    TokenUsage? usage;
    String? finishReason;
    var sawDone = false;

    try {
      await for (final line in jsonLines(stream.bytes)) {
        final error = line['error'];
        if (error is String) {
          throw ProviderServerException(error, providerId: id);
        }
        final message = line['message'];
        if (message is Map<String, dynamic>) {
          final content = message['content'];
          if (content is String && content.isNotEmpty) {
            yield ProviderTextPiece(content);
          }
        }
        if (line['done'] == true) {
          sawDone = true;
          finishReason = _normalizeFinish(line['done_reason']);
          final lineUsage = _usageOf(line);
          if (lineUsage != null) usage = lineUsage;
        }
      }
    } on Object catch (error) {
      throw translateStreamError(error);
    }

    if (!sawDone) {
      throw ProviderServerException(
        'incomplete stream (no done line)',
        providerId: id,
      );
    }
    yield ProviderDonePiece(usage: usage, finishReason: finishReason);
  }

  Map<String, dynamic> _body(
    TextCompletionRequest request, {
    required bool stream,
  }) {
    final options = request.options;
    return <String, dynamic>{
      'model': request.model,
      'messages': <Map<String, dynamic>>[
        for (final message in request.messages)
          <String, dynamic>{
            'role': message.role.name,
            'content': message.content,
          },
      ],
      'stream': stream,
      if (options.temperature != null ||
          options.maxTokens != null ||
          options.topP != null)
        'options': <String, dynamic>{
          if (options.temperature != null) 'temperature': options.temperature,
          if (options.maxTokens != null) 'num_predict': options.maxTokens,
          if (options.topP != null) 'top_p': options.topP,
        },
      if (options.jsonResponse) 'format': 'json',
      if (options.providerExtras != null) ...options.providerExtras!,
    };
  }

  static TokenUsage? _usageOf(Map<String, dynamic> json) {
    final prompt = json['prompt_eval_count'];
    final completion = json['eval_count'];
    if (prompt is! num && completion is! num) return null;
    final promptTokens = prompt is num ? prompt.toInt() : 0;
    final completionTokens = completion is num ? completion.toInt() : 0;
    return TokenUsage(
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      totalTokens: promptTokens + completionTokens,
    );
  }

  static String? _normalizeFinish(dynamic raw) {
    if (raw is! String) return null;
    switch (raw) {
      case 'stop':
        return 'stop';
      case 'length':
        return 'length';
      default:
        return 'other';
    }
  }
}
