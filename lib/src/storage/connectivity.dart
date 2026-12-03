import 'dart:async';

/// Connectivity contract.
///
/// Production apps use `ConnectivityPlusMonitor`; tests use
/// `AlwaysOnlineMonitor` or a scripted fake.
abstract class ConnectivityMonitor {
  /// Whether the device currently has network access.
  Future<bool> get isOnline;

  /// Emits `true`/`false` on connectivity changes.
  Stream<bool> get onConnectivityChanged;
}

/// A monitor that always reports online (default in tests and CLIs).
class AlwaysOnlineMonitor implements ConnectivityMonitor {
  /// Creates the monitor.
  const AlwaysOnlineMonitor();

  @override
  Future<bool> get isOnline async => true;

  @override
  Stream<bool> get onConnectivityChanged => const Stream<bool>.empty();
}
