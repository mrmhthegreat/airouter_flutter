import '../config.dart';

/// Circuit-breaker style health bookkeeping, one entry per provider.
///
/// Semantics:
/// * Fewer than [FailoverPolicy.failureThreshold] consecutive failures:
///   the provider stays available (soft failure).
/// * Threshold reached: the provider "opens" and cools down for
///   [FailoverPolicy.cooldownTiers] first duration.
/// * Failure during a half-open trial (after cooldown expiry): escalate to
///   the next tier (the last tier repeats).
/// * Any success resets the provider to fully healthy and emits a recovery.
class ProviderHealthTracker {
  /// Policy in effect.
  final FailoverPolicy policy;

  /// Injected clock (tests pass a controllable one).
  final DateTime Function() clock;

  /// Creates a tracker.
  ProviderHealthTracker({
    required this.policy,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final Map<String, _ProviderHealthEntry> _entries =
      <String, _ProviderHealthEntry>{};

  /// Whether [providerId] may be tried right now (healthy, soft-failing, or
  /// half-open after cooldown expiry).
  bool isAvailable(String providerId) {
    final entry = _entries[providerId];
    if (entry == null) return true;
    if (entry.consecutiveFailures < policy.failureThreshold) return true;
    final coolingUntil = entry.coolingUntil;
    if (coolingUntil == null) return true;
    return clock().isAfter(coolingUntil);
  }

  /// Consecutive failure count of [providerId] (0 when healthy).
  int consecutiveFailuresOf(String providerId) =>
      _entries[providerId]?.consecutiveFailures ?? 0;

  /// Remaining cooldown of [providerId], or `null` when not cooling.
  Duration? cooldownRemainingOf(String providerId) {
    final entry = _entries[providerId];
    final coolingUntil = entry?.coolingUntil;
    if (coolingUntil == null) return null;
    final remaining = coolingUntil.difference(clock());
    return remaining.isNegative ? null : remaining;
  }

  /// Remaining cooldowns keyed by provider id (only cooling providers).
  Map<String, Duration> cooldownsOf(Iterable<String> providerIds) {
    final out = <String, Duration>{};
    for (final id in providerIds) {
      final remaining = cooldownRemainingOf(id);
      if (remaining != null) out[id] = remaining;
    }
    return out;
  }

  /// Records a success: the provider becomes fully healthy again.
  ///
  /// Returns whether the provider was degraded before this call.
  bool recordSuccess(String providerId) {
    final wasDegraded = _entries.remove(providerId) != null;
    return wasDegraded;
  }

  /// Records a failure; returns the applied cooldown (null = none).
  Duration? recordFailure(String providerId) {
    final entry = _entries.putIfAbsent(
      providerId,
      _ProviderHealthEntry.new,
    );
    entry.consecutiveFailures++;

    if (entry.consecutiveFailures < policy.failureThreshold) {
      return null; // soft failure: still available.
    }

    if (policy.cooldownTiers.isEmpty) {
      entry.cooling = true;
      entry.coolingUntil = clock();
      return Duration.zero;
    }

    entry.cooldownTier = entry.cooling ? entry.cooldownTier + 1 : 0;
    if (entry.cooldownTier > policy.cooldownTiers.length - 1) {
      entry.cooldownTier = policy.cooldownTiers.length - 1;
    }
    final cooldown = policy.cooldownForTier(entry.cooldownTier);
    entry.coolingUntil = clock().add(cooldown);
    entry.cooling = true;
    return cooldown;
  }

  /// Drops all state (used by tests).
  void reset() => _entries.clear();
}

class _ProviderHealthEntry {
  int consecutiveFailures = 0;
  int cooldownTier = 0;
  DateTime? coolingUntil;
  bool cooling = false;
}
