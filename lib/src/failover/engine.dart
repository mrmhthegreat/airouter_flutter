import '../config.dart';
import '../models/events.dart';
import '../providers/provider_adapter.dart';
import '../utils/errors.dart';
import '../utils/event_bus.dart';
import '../utils/logger.dart';
import 'health.dart';

/// Orchestrates one request across the provider chain.
///
/// The engine is deliberately tiny: ordering + health checks + failure
/// classification + events. Everything else (attempts, streaming) is
/// supplied by the caller.
class FailoverEngine {
  /// Health tracker, one entry per provider.
  final ProviderHealthTracker health;

  /// Event bus where failover events are published.
  final AirouterEventBus bus;

  /// Logger.
  final AirouterLogger logger;

  /// Creates an engine.
  FailoverEngine({
    required this.health,
    required this.bus,
    AirouterLogger? logger,
  }) : logger = logger ?? const AirouterLogger();

  /// Policy in effect (owned by [health]).
  FailoverPolicy get policy => health.policy;

  /// Orders [adapters] by (priority asc, declaration order) and removes
  /// cooling providers and those rejected by [filter].
  List<ProviderAdapter> orderCandidates(
    List<ProviderAdapter> adapters, {
    bool Function(ProviderAdapter adapter)? filter,
  }) {
    final indexed = List<(int, ProviderAdapter)>.generate(
      adapters.length,
      (index) => (index, adapters[index]),
    );
    indexed.sort((a, b) {
      final byPriority = a.$2.spec.priority.compareTo(b.$2.spec.priority);
      return byPriority != 0 ? byPriority : a.$1.compareTo(b.$1);
    });
    return <ProviderAdapter>[
      for (final (_, adapter) in indexed)
        if (health.isAvailable(adapter.id) &&
            (filter == null || filter(adapter)))
          adapter,
    ];
  }

  /// Builds the exception thrown when no candidate is available.
  NoProviderAvailableException noProviderException(
    List<ProviderAdapter> adapters, {
    String? model,
  }) {
    final cooldowns = health.cooldownsOf(adapters.map((a) => a.id));
    final suffix = model == null ? '' : ' for model "$model"';
    final String detail;
    if (cooldowns.isEmpty) {
      detail = 'no provider is configured to serve this request$suffix';
    } else {
      final list = cooldowns.entries
          .map((e) => '${e.key}: ${e.value.inSeconds}s')
          .join(', ');
      detail = 'all providers are cooling down$suffix ($list)';
    }
    return NoProviderAvailableException(detail, cooldowns: cooldowns);
  }

  /// Runs [attempt] against up to [FailoverPolicy.maxAttempts] providers,
  /// failing over on provider-level failures.
  ///
  /// Request-fatal errors are rethrown immediately; otherwise the last
  /// error is wrapped in [AllProvidersFailedException].
  Future<T> run<T>({
    required List<ProviderAdapter> candidates,
    required Future<T> Function(ProviderAdapter adapter) attempt,
  }) async {
    if (candidates.isEmpty) {
      throw const NoProviderAvailableException(
        'no provider can serve this request',
      );
    }
    final attempts = candidates.length < policy.maxAttempts
        ? candidates.length
        : policy.maxAttempts;

    final failures = <AirouterException>[];
    for (var i = 0; i < attempts; i++) {
      final adapter = candidates[i];
      try {
        final result = await attempt(adapter);
        recordSuccess(adapter.id);
        return result;
      } on AirouterException catch (error) {
        if (isRequestFatal(error)) rethrow;
        recordFailure(adapter.id, error);
        failures.add(error);
        if (i + 1 < attempts) {
          final next = candidates[i + 1];
          bus.add(
            FailoverEvent(
              fromProviderId: adapter.id,
              toProviderId: next.id,
              reason: error.message,
              attempt: i + 1,
            ),
          );
          logger.info(
            'failover: ${adapter.id} -> ${next.id} '
            '(${error.runtimeType}: ${error.message})',
          );
        }
      }
    }
    throw AllProvidersFailedException(
      'all $attempts provider attempts failed',
      failures: failures,
    );
  }

  /// Records a provider success (used by the streaming path).
  void recordSuccess(String providerId) {
    final wasDegraded = health.recordSuccess(providerId);
    if (wasDegraded) {
      bus.add(ProviderRecoveredEvent(providerId: providerId));
      logger.info('provider recovered: $providerId');
    }
  }

  /// Records a provider failure (used by the streaming path).
  void recordFailure(String providerId, AirouterException error) {
    health.recordFailure(
      providerId,
      retryAfter: error is RateLimitedException ? error.retryAfter : null,
    );
    bus.add(
      ProviderFailedEvent(
        providerId: providerId,
        error: error,
        cooldown: health.cooldownRemainingOf(providerId),
      ),
    );
    logger.info(
      'provider failed: $providerId '
      '(${error.runtimeType}: ${error.message})',
    );
  }

  /// Whether [error] ends the request instead of moving to the next provider.
  bool isRequestFatal(AirouterException error) =>
      _classifyWithPolicy(error) == FailureKind.fatalRequest;

  FailureKind _classifyWithPolicy(AirouterException error) {
    if (!policy.failoverOnRateLimit && error is RateLimitedException) {
      return FailureKind.fatalRequest;
    }
    if (!policy.failoverOnBadResponse && error is BadRequestException) {
      return FailureKind.fatalRequest;
    }
    return classifyFailure(error);
  }
}
