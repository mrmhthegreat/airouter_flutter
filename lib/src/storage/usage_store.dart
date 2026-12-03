import '../models/usage.dart';

/// Usage telemetry storage contract.
///
/// Production apps use `SqfliteUsageStore`; tests use
/// `InMemoryUsageStore`. Implement this to plug your own database.
abstract class UsageStore {
  /// Appends [record].
  Future<void> add(UsageRecord record);

  /// Queries records, newest first.
  Future<List<UsageRecord>> query({
    DateTime? since,
    DateTime? until,
    String? providerId,
    String? tenantId,
    int? limit,
  });

  /// Deletes records strictly older than [before].
  Future<void> purge({required DateTime before});

  /// Releases resources (no-op for in-memory stores).
  Future<void> close();
}
