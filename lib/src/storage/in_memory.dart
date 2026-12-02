import '../models/usage.dart';
import 'key_vault.dart';
import 'offline_queue.dart';
import 'usage_store.dart';

/// [KeyVault] implementation backed by a plain map.
///
/// Perfect for tests, previews and CLIs — never use for production secrets.
class InMemoryKeyVault implements KeyVault {
  /// Tenant namespace applied to every slot.
  final String tenantId;

  /// Creates an in-memory vault.
  InMemoryKeyVault({this.tenantId = 'default'});

  final Map<String, String> _keys = <String, String>{};

  String _slot(String providerId) => '$tenantId:$providerId';

  @override
  Future<void> saveApiKey({
    required String providerId,
    required String apiKey,
  }) async {
    _keys[_slot(providerId)] = apiKey;
  }

  @override
  Future<String?> readApiKey({required String providerId}) async =>
      _keys[_slot(providerId)];

  @override
  Future<void> deleteApiKey({required String providerId}) async {
    _keys.remove(_slot(providerId));
  }

  @override
  Future<Map<String, String>> readAllApiKeys() async {
    final prefix = '$tenantId:';
    return <String, String>{
      for (final entry in _keys.entries)
        if (entry.key.startsWith(prefix))
          entry.key.substring(prefix.length): entry.value,
    };
  }
}

/// [UsageStore] implementation backed by a list.
class InMemoryUsageStore implements UsageStore {
  final List<UsageRecord> _records = <UsageRecord>[];
  int _nextId = 1;

  @override
  Future<void> add(UsageRecord record) async {
    _records.add(
      record.id == null
          ? UsageRecord(
              id: _nextId++,
              at: record.at,
              tenantId: record.tenantId,
              providerId: record.providerId,
              model: record.model,
              promptTokens: record.promptTokens,
              completionTokens: record.completionTokens,
              totalTokens: record.totalTokens,
              latency: record.latency,
              success: record.success,
              errorCode: record.errorCode,
              attempts: record.attempts,
            )
          : record,
    );
  }

  @override
  Future<List<UsageRecord>> query({
    DateTime? since,
    DateTime? until,
    String? providerId,
    String? tenantId,
    int? limit,
  }) async {
    var result = _records.where((record) {
      if (since != null && record.at.isBefore(since)) return false;
      if (until != null && record.at.isAfter(until)) return false;
      if (providerId != null && record.providerId != providerId) {
        return false;
      }
      if (tenantId != null && record.tenantId != tenantId) return false;
      return true;
    }).toList()
      ..sort((a, b) => b.at.compareTo(a.at));
    if (limit != null && result.length > limit) {
      result = result.sublist(0, limit);
    }
    return result;
  }

  @override
  Future<void> purge({required DateTime before}) async {
    _records.removeWhere((record) => record.at.isBefore(before));
  }

  @override
  Future<void> close() async {}

  /// Number of stored records (test helper).
  int get length => _records.length;
}

/// [QueueStore] implementation backed by a list.
class InMemoryQueueStore implements QueueStore {
  final List<QueuedRequest> _jobs = <QueuedRequest>[];
  int _nextId = 1;

  @override
  Future<int> enqueue(QueuedRequest request) async {
    final id = request.id ?? _nextId++;
    _jobs.add(request.copyWith(id: id));
    return id;
  }

  @override
  Future<List<QueuedRequest>> pending({int? limit}) async {
    var result = _jobs.where((job) => job.status == 'queued').toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    if (limit != null && result.length > limit) {
      result = result.sublist(0, limit);
    }
    return result;
  }

  @override
  Future<void> markCompleted(int id) async {
    _jobs.removeWhere((job) => job.id == id);
  }

  @override
  Future<void> markFailed(
    int id, {
    required String error,
    required bool drop,
  }) async {
    final index = _jobs.indexWhere((job) => job.id == id);
    if (index == -1) return;
    _jobs[index] = _jobs[index].copyWith(
      attempts: _jobs[index].attempts + 1,
      status: drop ? 'failed' : 'queued',
      lastError: error,
    );
  }

  @override
  Future<void> close() async {}

  /// All jobs regardless of status (test helper).
  List<QueuedRequest> get all => List.unmodifiable(_jobs);
}
