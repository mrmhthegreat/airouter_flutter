import 'results.dart';
import '../utils/errors.dart';

/// Base class of every event emitted on `Airouter.events`.
///
/// Subscribe once and observe the routing layer in real time:
/// ```dart
/// airouter.events.listen((event) {
///   switch (event) {
///     case FailoverEvent(:final fromProviderId, :final toProviderId):
///       showBanner('$fromProviderId failed, switching to $toProviderId');
///     case ProviderRecoveredEvent(:final providerId):
///       log('$providerId is back');
///     default:
///       break;
///   }
/// });
/// ```
sealed class AirouterEvent {
  /// When the event was raised.
  final DateTime at;

  /// Events timestamp themselves with `DateTime.now()` unless overridden
  /// (tests inject a fixed clock).
  AirouterEvent([DateTime? at]) : at = at ?? DateTime.now();
}

/// A provider failed and was (optionally) put into cooldown.
final class ProviderFailedEvent extends AirouterEvent {
  /// Id of the failing provider.
  final String providerId;

  /// The classified failure.
  final AirouterException error;

  /// How long the provider will be skipped, or `null` if it stays available.
  final Duration? cooldown;

  /// Creates the event.
  ProviderFailedEvent({
    required this.providerId,
    required this.error,
    this.cooldown,
    DateTime? at,
  }) : super(at);

  @override
  String toString() =>
      'ProviderFailedEvent($providerId, ${error.runtimeType}, cooldown: '
      '$cooldown)';
}

/// A previously failing provider served a request successfully again.
final class ProviderRecoveredEvent extends AirouterEvent {
  /// Id of the recovered provider.
  final String providerId;

  /// Creates the event.
  ProviderRecoveredEvent({required this.providerId, DateTime? at}) : super(at);

  @override
  String toString() => 'ProviderRecoveredEvent($providerId)';
}

/// A request failed over from one provider to another.
final class FailoverEvent extends AirouterEvent {
  /// Provider that just failed.
  final String fromProviderId;

  /// Provider that will be tried next.
  final String toProviderId;

  /// Short human-readable reason, e.g. `429 Too Many Requests`.
  final String reason;

  /// 1-based attempt counter for this request.
  final int attempt;

  /// Creates the event.
  FailoverEvent({
    required this.fromProviderId,
    required this.toProviderId,
    required this.reason,
    required this.attempt,
    DateTime? at,
  }) : super(at);

  @override
  String toString() =>
      'FailoverEvent($fromProviderId -> $toProviderId, attempt: $attempt)';
}

/// A request finished (successfully or not) on a specific provider.
final class RequestCompletedEvent extends AirouterEvent {
  /// Provider that served the request.
  final String providerId;

  /// Model that served the request.
  final String model;

  /// Whether the request succeeded.
  final bool success;

  /// Token usage when available.
  final TokenUsage usage;

  /// Total latency including failover attempts.
  final Duration latency;

  /// Number of providers tried.
  final int attempts;

  /// Creates the event.
  RequestCompletedEvent({
    required this.providerId,
    required this.model,
    required this.success,
    this.usage = const TokenUsage.empty(),
    required this.latency,
    required this.attempts,
    DateTime? at,
  }) : super(at);

  @override
  String toString() =>
      'RequestCompletedEvent($providerId, $model, success: $success)';
}

/// Outcome of an offline-queue job.
enum QueueJobOutcome {
  /// The job was executed successfully.
  completed,

  /// The job failed once more and stays queued for a later retry.
  retryScheduled,

  /// The job exceeded its retry budget (or TTL) and was dropped.
  dropped,
}

/// Lifecycle event of an offline-queue job.
final class QueueJobEvent extends AirouterEvent {
  /// Id of the queued job.
  final int jobId;

  /// What happened to the job.
  final QueueJobOutcome outcome;

  /// Error description for failed jobs, if any.
  final String? error;

  /// The answer of a completed job.
  final Generation? result;

  /// Creates the event.
  QueueJobEvent({
    required this.jobId,
    required this.outcome,
    this.error,
    this.result,
    DateTime? at,
  }) : super(at);

  @override
  String toString() => 'QueueJobEvent(#$jobId, $outcome)';
}

/// Events emitted by streaming requests (`generateStream` / `chatStream`).
///
/// Failover that happens *before the first token* is silent to this stream
/// (it just works); subscribe to `Airouter.events` for `FailoverEvent`s.
sealed class AiStreamEvent {
  const AiStreamEvent();
}

/// An incremental text chunk of the generated answer.
final class AiDeltaEvent extends AiStreamEvent {
  /// The text delta to append to the answer so far.
  final String text;

  /// Creates a delta event.
  const AiDeltaEvent(this.text);
}

/// Terminal event: the stream completed successfully.
final class AiDoneEvent extends AiStreamEvent {
  /// Final token usage when the provider reported it.
  final TokenUsage? usage;

  /// Normalized finish reason (`stop`, `length`, `content_filter`, `other`).
  final String? finishReason;

  /// Provider that served the stream.
  final String providerId;

  /// Model that served the stream.
  final String model;

  /// Number of providers tried (failover attempts before first token + 1).
  final int attempts;

  /// Creates the done event.
  const AiDoneEvent({
    this.usage,
    this.finishReason,
    required this.providerId,
    required this.model,
    required this.attempts,
  });
}
