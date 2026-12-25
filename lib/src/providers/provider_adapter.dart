import '../models/messages.dart';
import '../models/options.dart';
import '../models/provider_spec.dart';
import '../models/results.dart';
import '../storage/key_vault.dart';
import '../utils/errors.dart';
import '../utils/retry_after.dart';
import 'transport.dart';

/// Input of a text-completion attempt against one provider.
class TextCompletionRequest {
  /// Conversation to send.
  final List<AiMessage> messages;

  /// Model to use (already resolved by the router).
  final String model;

  /// Effective request options (timeout already defaulted).
  final GenerationOptions options;

  /// Creates a completion request.
  const TextCompletionRequest({
    required this.messages,
    required this.model,
    required this.options,
  });
}

/// Result of a non-streaming completion against one provider.
class ProviderTextResult {
  /// Full generated text.
  final String text;

  /// Token usage when the provider reported it.
  final TokenUsage? usage;

  /// Normalized finish reason (`stop`, `length`, `content_filter`, `other`).
  final String? finishReason;

  /// Creates a result.
  const ProviderTextResult({
    required this.text,
    this.usage,
    this.finishReason,
  });
}

/// Pieces emitted by a streaming completion against one provider.
sealed class ProviderStreamPiece {
  const ProviderStreamPiece();
}

/// An incremental text delta.
final class ProviderTextPiece extends ProviderStreamPiece {
  /// The delta text.
  final String text;

  /// Creates a text piece.
  const ProviderTextPiece(this.text);
}

/// Terminal marker; adapters always emit exactly one.
final class ProviderDonePiece extends ProviderStreamPiece {
  /// Final token usage when reported.
  final TokenUsage? usage;

  /// Normalized finish reason.
  final String? finishReason;

  /// Creates a done piece.
  const ProviderDonePiece({this.usage, this.finishReason});
}

/// A provider adapter: one instance per [ProviderSpec] entry.
///
/// Implement this (plus [SpeechCapable] / [TranscriptionCapable] when
/// relevant) to plug custom gateways or self-hosted stacks into the
/// routing chain.
abstract class ProviderAdapter {
  /// Unique id of this adapter (mirrors the spec).
  String get id;

  /// The spec this adapter was built from.
  ProviderSpec get spec;

  /// Model used when the caller does not name one.
  String get defaultModel;

  /// Whether this adapter may serve [model] (case-insensitive; an empty
  /// model list on the spec means "any").
  bool supportsModel(String model);

  /// Performs a non-streaming completion.
  Future<ProviderTextResult> complete(TextCompletionRequest request);

  /// Performs a streaming completion. Must emit text pieces followed by
  /// exactly one [ProviderDonePiece], or throw an [AirouterException].
  Stream<ProviderStreamPiece> streamComplete(TextCompletionRequest request);
}

/// Opt-in capability for providers that synthesize speech.
abstract class SpeechCapable {
  /// Synthesizes speech from text.
  Future<SpeechResult> speak(SpeechRequest request);
}

/// Opt-in capability for providers that transcribe audio.
abstract class TranscriptionCapable {
  /// Transcribes audio into text.
  Future<Transcription> transcribe(TranscriptionRequest request);
}

/// Implemented by adapters that serve several kinds of providers, of which
/// only some have audio.
///
/// An adapter without it is taken to support what its [SpeechCapable] and
/// [TranscriptionCapable] interfaces say.
abstract class AudioSupport {
  /// Whether this provider has a text-to-speech model.
  bool get supportsSpeech;

  /// Whether this provider has a transcription model.
  bool get supportsTranscription;
}

/// Whether [adapter] can synthesize speech.
bool adapterSpeaks(ProviderAdapter adapter) {
  final Object candidate = adapter;
  if (candidate is AudioSupport && !candidate.supportsSpeech) return false;
  return candidate is SpeechCapable;
}

/// Whether [adapter] can transcribe audio.
bool adapterTranscribes(ProviderAdapter adapter) {
  final Object candidate = adapter;
  if (candidate is AudioSupport && !candidate.supportsTranscription) {
    return false;
  }
  return candidate is TranscriptionCapable;
}

/// Reads the API key from `spec.apiKey` or the [KeyVault], or `null`.
Future<String?> resolveApiKey(ProviderSpec spec, KeyVault? vault) async =>
    spec.apiKey ?? await vault?.readApiKey(providerId: spec.id);

/// Extracts a human-readable message from a provider error body.
///
/// Understands OpenAI/Gemini (`{"error": {"message": ...}}`), Anthropic
/// (`{"type": ..., "message": ...}`) and plain string errors.
String? extractApiErrorMessage(dynamic json) {
  if (json is! Map<String, dynamic>) return null;
  final error = json['error'];
  if (error is Map<String, dynamic>) {
    final message = error['message'];
    if (message is String && message.isNotEmpty) return message;
  }
  if (error is String && error.isNotEmpty) return error;
  final message = json['message'];
  if (message is String && message.isNotEmpty) return message;
  return null;
}

/// Throws the typed [AirouterException] matching a non-2xx response.
Never throwTransportError(
  TransportResponse response, {
  required String providerId,
}) {
  final status = response.statusCode;
  final message =
      extractApiErrorMessage(response.json) ?? _shortBody(response.text);
  switch (status) {
    case 401 || 403:
      throw ProviderAuthException(
        message.isEmpty ? 'authentication rejected ($status)' : message,
        statusCode: status,
        providerId: providerId,
      );
    case 429:
      throw RateLimitedException(
        message.isEmpty ? 'rate limited (429)' : message,
        retryAfter: parseRetryAfter(response.headers['retry-after']),
        providerId: providerId,
      );
    default:
      if (status >= 500) {
        throw ProviderServerException(
          message.isEmpty ? 'provider error ($status)' : message,
          statusCode: status,
          providerId: providerId,
        );
      }
      throw BadRequestException(
        message.isEmpty ? 'request rejected ($status)' : message,
        statusCode: status,
        responseBody: response.body.isEmpty ? null : response.text,
        providerId: providerId,
      );
  }
}

String _shortBody(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return trimmed;
  return trimmed.length <= 200 ? trimmed : '${trimmed.substring(0, 200)}…';
}
