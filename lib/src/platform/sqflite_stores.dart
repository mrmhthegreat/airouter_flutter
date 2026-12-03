import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/usage.dart';
import '../storage/offline_queue.dart';
import '../storage/usage_store.dart';

/// Opens (and creates on first run) the SQLite database that backs the
/// usage and queue stores.
///
/// Databases are opened per concern (`airouter_usage.db`,
/// `airouter_queue.db`) so each store owns its lifecycle cleanly.
Future<Database> openAirouterDatabase({String name = 'airouter.db'}) async {
  final dir = await getDatabasesPath();
  return openDatabase(
    p.join(dir, name),
    version: 1,
    onCreate: (db, version) async {
      await db.execute('''
        CREATE TABLE usage_records(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          at_ms INTEGER NOT NULL,
          tenant TEXT NOT NULL,
          provider TEXT NOT NULL,
          model TEXT NOT NULL,
          prompt_tokens INTEGER NOT NULL DEFAULT 0,
          completion_tokens INTEGER NOT NULL DEFAULT 0,
          total_tokens INTEGER NOT NULL DEFAULT 0,
          latency_ms INTEGER NOT NULL DEFAULT 0,
          success INTEGER NOT NULL DEFAULT 1,
          error_code TEXT,
          attempts INTEGER NOT NULL DEFAULT 1
        )
      ''');
      await db.execute(
        'CREATE INDEX idx_usage_tenant_at ON usage_records(tenant, at_ms)',
      );
      await db.execute('''
        CREATE TABLE queue_jobs(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          created_at_ms INTEGER NOT NULL,
          tenant TEXT NOT NULL,
          prompt TEXT NOT NULL,
          model TEXT,
          options TEXT,
          attempts INTEGER NOT NULL DEFAULT 0,
          status TEXT NOT NULL DEFAULT 'queued',
          last_error TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX idx_queue_status ON queue_jobs(status, created_at_ms)',
      );
    },
  );
}

/// [UsageStore] on SQLite (sqflite).
class SqfliteUsageStore implements UsageStore {
  /// The database handle (owned by the caller).
  final Database db;

  /// Creates the store.
  SqfliteUsageStore(this.db);

  @override
  Future<void> add(UsageRecord record) async {
    await db.insert('usage_records', record.toMap());
  }

  @override
  Future<List<UsageRecord>> query({
    DateTime? since,
    DateTime? until,
    String? providerId,
    String? tenantId,
    int? limit,
  }) async {
    final where = <String>[];
    final args = <Object>[];
    if (since != null) {
      where.add('at_ms >= ?');
      args.add(since.millisecondsSinceEpoch);
    }
    if (until != null) {
      where.add('at_ms <= ?');
      args.add(until.millisecondsSinceEpoch);
    }
    if (providerId != null) {
      where.add('provider = ?');
      args.add(providerId);
    }
    if (tenantId != null) {
      where.add('tenant = ?');
      args.add(tenantId);
    }
    final rows = await db.query(
      'usage_records',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: where.isEmpty ? null : args,
      orderBy: 'at_ms DESC, id DESC',
      limit: limit,
    );
    return [for (final row in rows) UsageRecord.fromMap(row)];
  }

  @override
  Future<void> purge({required DateTime before}) async {
    await db.delete(
      'usage_records',
      where: 'at_ms < ?',
      whereArgs: [before.millisecondsSinceEpoch],
    );
  }

  @override
  Future<void> close() async {}
}

/// [QueueStore] on SQLite (sqflite).
class SqfliteQueueStore implements QueueStore {
  /// The database handle (owned by the caller).
  final Database db;

  /// Creates the store.
  SqfliteQueueStore(this.db);

  @override
  Future<int> enqueue(QueuedRequest request) async =>
      db.insert('queue_jobs', request.toMap());

  @override
  Future<List<QueuedRequest>> pending({int? limit}) async {
    final rows = await db.query(
      'queue_jobs',
      where: 'status = ?',
      whereArgs: ['queued'],
      orderBy: 'created_at_ms ASC',
      limit: limit,
    );
    return [for (final row in rows) QueuedRequest.fromMap(row)];
  }

  @override
  Future<void> markCompleted(int id) async {
    await db.delete('queue_jobs', where: 'id = ?', whereArgs: [id]);
  }

  @override
  Future<void> markFailed(
    int id, {
    required String error,
    required bool drop,
  }) async {
    await db.rawUpdate(
      'UPDATE queue_jobs SET attempts = attempts + 1, status = ?, '
      'last_error = ? WHERE id = ?',
      [drop ? 'failed' : 'queued', error, id],
    );
  }

  @override
  Future<void> close() async {}
}
