import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

import '../storage/connectivity.dart';

/// [ConnectivityMonitor] backed by `connectivity_plus`.
class ConnectivityPlusMonitor implements ConnectivityMonitor {
  final Connectivity _connectivity = Connectivity();

  /// Creates the monitor.
  ConnectivityPlusMonitor();

  @override
  Future<bool> get isOnline async {
    final results = await _connectivity.checkConnectivity();
    return results.any((result) => result != ConnectivityResult.none);
  }

  @override
  Stream<bool> get onConnectivityChanged => _connectivity.onConnectivityChanged
      .map((results) =>
          results.any((result) => result != ConnectivityResult.none))
      .distinct();
}
