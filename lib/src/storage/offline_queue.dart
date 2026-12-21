import 'dart:convert';

import '../models/events.dart';
import '../models/options.dart';
import '../models/results.dart';
import '../utils/errors.dart';
import '../utils/event_bus.dart';
import '../utils/logger.dart';

/// One prompt parked in the offline queue.
class QueuedRequest {
  /// Row id (assigned by the store).
  final int? id;

  /// When the job was enqueued.
  final DateTime createdAt;

  /// Tenant that enqueued the job.
  final String tenantId;

  /// The prompt to send.
  final String prompt;

  /// Model to use, when pinned.
  final String? model;

  /// Serialized [GenerationOptions], when set.
  final Map<String, dynamic>? options;

  /// Failed attempts so far.
  final int attempts;

  /// `queued` or `failed` (dropped after exhausting retries).
  final String status;

  /// Last error description, when any.
  final String? lastError;

  /// Creates a queued request.
  const QueuedRequest({
    this.id,
    required this.createdAt,
    required this.tenantId,
    required this.prompt,
    this.model,
    this.options,
    this.attempts = 0,
    this.status = 'queued',
    this.lastError,
  });

  /// Returns a copy with updated job-control fields.
  QueuedRequest copyWith({
    int? id,
    int? attempts,
    String? status,
    String? lastError,
  }) =>
      QueuedRequest(
        id: id ?? this.id,
        attempts: attempts ?? this.attempts,
        status: status ?? this.status,
        lastError: lastError ?? this.lastError,
        createdAt: createdAt,
        tenantId: tenantId,
        prompt: prompt,
        model: model,
        options: options,
      );

  /// Serializes the job into the SQLite column layout.
  Map<String, dynamic> toMap() => <String, dynamic>{
        'id': id,
        'created_at_ms': createdAt.millisecondsSinceEpoch,
        'tenant': tenantId,
        'prompt': prompt,
        'model': model,
        'options': options == null ? null : jsonEncode(options!),
        'attempts': attempts,
        'status': status,
        'last_error': lastError,
      };

  /// Deserializes a job produced by [toMap].
  static QueuedRequest fromMap(Map<String, dynamic> map) => QueuedRequest(
        id: map['id'] == null ? null : (map['id'] as num).toInt(),
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (map['created_at_ms'] as num).toInt(),
        ),
        tenantId: (map['tenant'] ?? 'default') as String,
        prompt: (map['prompt'] ?? '') as String,
        model: map['model'] as String?,
        options: map['options'] == null
            ? null
            : _decodeOptions(map['options']! as String),
        attempts: ((map['attempts'] ?? 0) as num).toInt(),
        status: (map['status'] ?? 'queued') as String,
        lastError: map['last_error'] as String?,
      );

  @override
  String toString() => 'QueuedRequest(#$id, attempt $attempts, $status)';
}

Map<String, dynamic> _decodeOptions(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
  } on FormatException {
    // Corrupt payload: fall through.
  }
  return const <String, dynamic>{};
}

/// Offline-queue persistence contract.
abstract class QueueStore {
  /// Stores [request] and returns its id.
  Future<int> enqueue(QueuedRequest request);

  /// Pending (`queued`) jobs, oldest first.
  Future<List<QueuedRequest>> pending({int? limit});

  /// Removes the job after a successful execution.
  Future<void> markCompleted(int id);

  /// Records a failed execution; when [drop] is false the job stays queued
  /// with `attempts + 1`, otherwise it is marked `failed`.
  Future<void> markFailed(int id, {required String error, required bool drop});

  /// Releases resources (no-op for in-memory stores).
  Future<void> close();
}

/// Drains queued prompts through an [executor] (the `Airouter` client).
///
/// Jobs older than [jobTtl] and jobs exceeding [maxAttemptsPerJob] are
/// dropped. `Airouter` re-flushes automatically when connectivity returns.
class OfflineQueue {
  /// Persistence.
  final QueueStore store;

  /// Executes one job (usually `Airouter.chat`).
  final Future<Generation> Function(QueuedRequest request) executor;

  /// Event bus for [QueueJobEvent]s.
  final AirouterEventBus bus;

  /// Logger.
  final AirouterLogger logger;

  /// Attempts before a job is dropped.
  final int maxAttemptsPerJob;

  /// Maximum age of a job before it is dropped.
  final Duration jobTtl;

  /// Only run jobs of this tenant (`null` = all).
  final String? tenantId;

  /// Injected clock.
  final DateTime Function() clock;

  Future<void>? _running;

  /// Creates an offline queue.
  OfflineQueue({
    required this.store,
    required this.executor,
    required this.bus,
    AirouterLogger? logger,
    this.maxAttemptsPerJob = 3,
    this.jobTtl = const Duration(hours: 24),
    this.tenantId,
    DateTime Function()? clock,
  })  : logger = logger ?? const AirouterLogger(),
        clock = clock ?? DateTime.now;

  /// Parks a prompt in the queue.
  Future<int> enqueue({
    required String prompt,
    required String tenantId,
    String? model,
    GenerationOptions? options,
  }) =>
      store.enqueue(
        QueuedRequest(
          createdAt: clock(),
          tenantId: tenantId,
          prompt: prompt,
          model: model,
          options: options?.toMap(),
        ),
      );

  /// Jobs of this queue that wait to run, oldest first.
  Future<List<QueuedRequest>> pending() async {
    final jobs = await store.pending();
    return <QueuedRequest>[
      for (final job in jobs)
        if (tenantId == null || job.tenantId == tenantId) job,
    ];
  }

  /// Executes up to [batchSize] pending jobs, oldest first.
  ///
  /// Retried jobs stay queued for the next flush (connectivity event or
  /// manual call) — a failing job never spins the loop. A call while a flush
  /// is running joins it, so a job never runs twice.
  Future<void> flush({int batchSize = 50}) =>
      _running ??= _drain(batchSize).whenComplete(() => _running = null);

  Future<void> _drain(int batchSize) async {
    final jobs = (await pending()).take(batchSize);
    for (final job in jobs) {
      final id = job.id;
      if (id == null) continue;

      if (clock().isAfter(job.createdAt.add(jobTtl))) {
        await store.markFailed(id, error: 'expired', drop: true);
        bus.add(
          QueueJobEvent(
              jobId: id, outcome: QueueJobOutcome.dropped, error: 'expired'),
        );
        logger.warning('queue job #$id dropped (expired)');
        continue;
      }

      try {
        final result = await executor(job);
        await store.markCompleted(id);
        bus.add(
          QueueJobEvent(
            jobId: id,
            outcome: QueueJobOutcome.completed,
            result: result,
          ),
        );
        logger.info('queue job #$id completed');
      } on OfflineException {
        logger.info('offline again: the queue continues later');
        return; // not the fault of the job, so not a failed attempt
      } on NoProviderAvailableException catch (error) {
        logger.info('queue job #$id waits: ${error.message}');
      } on Object catch (error) {
        final attempts = job.attempts + 1;
        final drop = attempts >= maxAttemptsPerJob;
        await store.markFailed(id, error: '$error', drop: drop);
        bus.add(
          QueueJobEvent(
            jobId: id,
            outcome:
                drop ? QueueJobOutcome.dropped : QueueJobOutcome.retryScheduled,
            error: '$error',
          ),
        );
        logger.warning(
          'queue job #$id failed (attempt $attempts/$maxAttemptsPerJob)',
        );
      }
    }
  }
}
