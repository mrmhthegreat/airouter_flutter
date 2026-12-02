/// One row of usage telemetry, written after every request.
class UsageRecord {
  /// Row id (assigned by the store).
  final int? id;

  /// When the request completed.
  final DateTime at;

  /// Tenant that issued the request (multi-tenant deployments).
  final String tenantId;

  /// Provider that served (or last attempted) the request.
  final String providerId;

  /// Model that served the request.
  final String model;

  /// Input tokens consumed.
  final int promptTokens;

  /// Output tokens consumed.
  final int completionTokens;

  /// Total tokens consumed.
  final int totalTokens;

  /// Total latency including failover attempts.
  final Duration latency;

  /// Whether the request ended successfully.
  final bool success;

  /// Short error code for failed requests (exception class name).
  final String? errorCode;

  /// Number of providers tried.
  final int attempts;

  /// Creates a usage record.
  const UsageRecord({
    this.id,
    required this.at,
    required this.tenantId,
    required this.providerId,
    required this.model,
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.totalTokens = 0,
    required this.latency,
    required this.success,
    this.errorCode,
    this.attempts = 1,
  });

  /// Serializes this record into the SQLite column layout.
  Map<String, dynamic> toMap() => <String, dynamic>{
        'id': id,
        'at_ms': at.millisecondsSinceEpoch,
        'tenant': tenantId,
        'provider': providerId,
        'model': model,
        'prompt_tokens': promptTokens,
        'completion_tokens': completionTokens,
        'total_tokens': totalTokens,
        'latency_ms': latency.inMilliseconds,
        'success': success ? 1 : 0,
        'error_code': errorCode,
        'attempts': attempts,
      };

  /// Deserializes a record produced by [toMap].
  factory UsageRecord.fromMap(Map<String, dynamic> map) => UsageRecord(
        id: map['id'] == null ? null : (map['id'] as num).toInt(),
        at: DateTime.fromMillisecondsSinceEpoch(
          (map['at_ms'] as num).toInt(),
        ),
        tenantId: (map['tenant'] ?? 'default') as String,
        providerId: (map['provider'] ?? 'unknown') as String,
        model: (map['model'] ?? 'unknown') as String,
        promptTokens: ((map['prompt_tokens'] ?? 0) as num).toInt(),
        completionTokens: ((map['completion_tokens'] ?? 0) as num).toInt(),
        totalTokens: ((map['total_tokens'] ?? 0) as num).toInt(),
        latency:
            Duration(milliseconds: ((map['latency_ms'] ?? 0) as num).toInt()),
        success: ((map['success'] ?? 0) as num) == 1,
        errorCode: map['error_code'] as String?,
        attempts: ((map['attempts'] ?? 1) as num).toInt(),
      );

  @override
  String toString() => 'UsageRecord($tenantId, $providerId, $model, '
      'success: $success)';
}

/// Aggregated usage for one provider.
class ProviderUsage {
  /// Provider id.
  final String providerId;

  /// Total requests routed to this provider.
  final int requests;

  /// Failed requests.
  final int failures;

  /// Input tokens consumed.
  final int promptTokens;

  /// Output tokens consumed.
  final int completionTokens;

  /// Total tokens consumed.
  final int totalTokens;

  /// Mean latency of successful requests.
  final Duration avgLatency;

  /// Creates the aggregate.
  const ProviderUsage({
    required this.providerId,
    required this.requests,
    required this.failures,
    required this.promptTokens,
    required this.completionTokens,
    required this.totalTokens,
    required this.avgLatency,
  });

  /// Share of requests that failed, 0..1.
  double get failureRate => requests == 0 ? 0 : failures / requests;
}

/// Aggregated usage for one model.
class ModelUsage {
  /// Model name.
  final String model;

  /// Total requests served by this model.
  final int requests;

  /// Total tokens consumed by this model.
  final int totalTokens;

  /// Creates the aggregate.
  const ModelUsage({
    required this.model,
    required this.requests,
    required this.totalTokens,
  });
}

/// Aggregated usage over a set of [UsageRecord]s.
class UsageSummary {
  /// Total requests.
  final int totalRequests;

  /// Successful requests.
  final int successfulRequests;

  /// Failed requests.
  final int failedRequests;

  /// Input tokens across all providers.
  final int promptTokens;

  /// Output tokens across all providers.
  final int completionTokens;

  /// Total tokens across all providers.
  final int totalTokens;

  /// Mean latency of all requests.
  final Duration avgLatency;

  /// Aggregates keyed by provider id.
  final Map<String, ProviderUsage> byProvider;

  /// Aggregates keyed by model name.
  final Map<String, ModelUsage> byModel;

  /// Creates a summary.
  const UsageSummary({
    required this.totalRequests,
    required this.successfulRequests,
    required this.failedRequests,
    required this.promptTokens,
    required this.completionTokens,
    required this.totalTokens,
    required this.avgLatency,
    required this.byProvider,
    required this.byModel,
  });

  /// Empty summary.
  const UsageSummary.empty()
      : totalRequests = 0,
        successfulRequests = 0,
        failedRequests = 0,
        promptTokens = 0,
        completionTokens = 0,
        totalTokens = 0,
        avgLatency = Duration.zero,
        byProvider = const {},
        byModel = const {};

  /// Computes a summary over [records].
  static UsageSummary summarize(List<UsageRecord> records) {
    if (records.isEmpty) return const UsageSummary.empty();

    final byProvider = <String, _ProviderAcc>{};
    final byModel = <String, _ModelAcc>{};
    var success = 0;
    var prompt = 0;
    var completion = 0;
    var total = 0;
    var latencyMs = 0;

    for (final r in records) {
      success += r.success ? 1 : 0;
      prompt += r.promptTokens;
      completion += r.completionTokens;
      total += r.totalTokens;
      latencyMs += r.latency.inMilliseconds;

      final p = byProvider.putIfAbsent(r.providerId, _ProviderAcc.new);
      p.requests++;
      if (!r.success) p.failures++;
      p.promptTokens += r.promptTokens;
      p.completionTokens += r.completionTokens;
      p.totalTokens += r.totalTokens;
      if (r.success) {
        p.successLatencyMs += r.latency.inMilliseconds;
        p.successCount++;
      }

      final m = byModel.putIfAbsent(r.model, _ModelAcc.new);
      m.requests++;
      m.totalTokens += r.totalTokens;
    }

    return UsageSummary(
      totalRequests: records.length,
      successfulRequests: success,
      failedRequests: records.length - success,
      promptTokens: prompt,
      completionTokens: completion,
      totalTokens: total,
      avgLatency: Duration(milliseconds: latencyMs ~/ records.length),
      byProvider: byProvider.map(
        (id, acc) => MapEntry(
          id,
          ProviderUsage(
            providerId: id,
            requests: acc.requests,
            failures: acc.failures,
            promptTokens: acc.promptTokens,
            completionTokens: acc.completionTokens,
            totalTokens: acc.totalTokens,
            avgLatency: Duration(
              milliseconds: acc.successCount == 0
                  ? 0
                  : acc.successLatencyMs ~/ acc.successCount,
            ),
          ),
        ),
      ),
      byModel: byModel.map(
        (model, acc) => MapEntry(
          model,
          ModelUsage(
              model: model,
              requests: acc.requests,
              totalTokens: acc.totalTokens),
        ),
      ),
    );
  }
}

class _ProviderAcc {
  int requests = 0;
  int failures = 0;
  int promptTokens = 0;
  int completionTokens = 0;
  int totalTokens = 0;
  int successLatencyMs = 0;
  int successCount = 0;
}

class _ModelAcc {
  int requests = 0;
  int totalTokens = 0;
}
