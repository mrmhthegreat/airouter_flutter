import 'models/provider_spec.dart';

/// Tuning knobs of the automatic failover machinery.
///
/// Defaults implement a "3 strikes then escalating cooldown" policy:
/// ```dart
/// FailoverPolicy(
///   failureThreshold: 3,                    // 3 consecutive failures...
///   cooldownTiers: [                        // ...then cool down for
///     Duration(seconds: 5),                 //   tier 0:  5 seconds,
///     Duration(seconds: 30),                //   tier 1:  30 seconds,
///     Duration(minutes: 2),                 //   tier 2+: 2 minutes,
///   ],
///   maxAttempts: 3,                         // try at most 3 providers/request
/// )
/// ```
class FailoverPolicy {
  /// Consecutive failures before a provider enters cooldown.
  final int failureThreshold;

  /// Escalating cooldown durations (last tier repeats).
  final List<Duration> cooldownTiers;

  /// Maximum providers tried per request.
  final int maxAttempts;

  /// Whether `429 Too Many Requests` triggers failover (default: yes —
  /// a rate-limited key has spare capacity on another provider).
  final bool failoverOnRateLimit;

  /// Whether non-auth `4xx` errors trigger failover (default: yes — a
  /// `400 model not found` on one provider often means the model exists on
  /// the next). Disable to surface such errors immediately.
  final bool failoverOnBadResponse;

  /// Creates a failover policy.
  const FailoverPolicy({
    this.failureThreshold = 3,
    this.cooldownTiers = const [
      Duration(seconds: 5),
      Duration(seconds: 30),
      Duration(minutes: 2),
    ],
    this.maxAttempts = 3,
    this.failoverOnRateLimit = true,
    this.failoverOnBadResponse = true,
  });

  /// Cooldown applied at [tier] (clamped, last tier repeats).
  Duration cooldownForTier(int tier) {
    if (cooldownTiers.isEmpty) return Duration.zero;
    final clamped = tier.clamp(0, cooldownTiers.length - 1);
    return cooldownTiers[clamped];
  }
}

/// Root configuration of an [Airouter] client.
class AirouterConfig {
  /// Ordered provider chain. Priority ascending, then declaration order.
  final List<ProviderSpec> providers;

  /// Tenant id used for key namespacing and usage rows (multi-tenant apps).
  final String tenantId;

  /// Default timeout for one provider attempt.
  final Duration requestTimeout;

  /// Failover tuning.
  final FailoverPolicy failoverPolicy;

  /// Whether usage records are written to the [UsageStore].
  final bool trackUsage;

  /// Whether `enqueue()` / auto-flush offline queueing is active.
  ///
  /// The queue also needs a [QueueStore]; `createAirouter` wires one
  /// automatically when this flag is `true`.
  final bool enableOfflineQueue;

  /// Creates a config.
  const AirouterConfig({
    required this.providers,
    this.tenantId = 'default',
    this.requestTimeout = const Duration(seconds: 60),
    this.failoverPolicy = const FailoverPolicy(),
    this.trackUsage = true,
    this.enableOfflineQueue = false,
  });

  @override
  String toString() => 'AirouterConfig(${providers.length} providers, '
      'tenant: $tenantId)';
}
