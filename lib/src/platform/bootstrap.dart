import '../airouter.dart';
import '../config.dart';
import '../providers/transport.dart';
import '../utils/logger.dart';
import 'connectivity_monitor.dart';
import 'flutter_key_vault.dart';
import 'sqflite_stores.dart';

/// Builds an [Airouter] wired to real platform storage.
///
/// This is the entry point for production apps:
/// ```dart
/// final airouter = await createAirouter(
///   config: AirouterConfig(
///     providers: [
///       ProviderSpec.openai(priority: 0),
///       ProviderSpec.groq(priority: 1),
///       ProviderSpec.ollama(priority: 10),
///     ],
///     enableOfflineQueue: true,
///   ),
/// );
/// ```
///
/// Wiring performed here:
/// * [FlutterSecureKeyVault] — AES-256-GCM + OS secure storage;
/// * [SqfliteUsageStore] / [SqfliteQueueStore] — SQLite databases
///   (`airouter_usage.db`, `airouter_queue.db`);
/// * [ConnectivityPlusMonitor] — auto-flush of the offline queue.
Future<Airouter> createAirouter({
  required AirouterConfig config,
  HttpTransport? transport,
  AirouterLogger? logger,
  String usageDatabaseName = 'airouter_usage.db',
  String queueDatabaseName = 'airouter_queue.db',
}) async {
  final usageDb = config.trackUsage
      ? await openAirouterDatabase(name: usageDatabaseName)
      : null;
  final queueDb = config.enableOfflineQueue
      ? await openAirouterDatabase(name: queueDatabaseName)
      : null;
  return Airouter(
    config: config,
    transport: transport,
    keyVault: FlutterSecureKeyVault(tenantId: config.tenantId),
    usageStore: usageDb == null ? null : SqfliteUsageStore(usageDb),
    queueStore: queueDb == null ? null : SqfliteQueueStore(queueDb),
    connectivity: ConnectivityPlusMonitor(),
    logger: logger,
  );
}
