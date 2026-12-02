import 'dart:developer' as dev;

/// Verbosity of the built-in logger.
enum AirouterLogLevel {
  /// Silent.
  none,

  /// Warnings only (storage failures, dropped queue jobs).
  warnings,

  /// Normal operation (failovers, recoveries, queue drains).
  info,

  /// Everything, including per-request routing decisions.
  debug,
}

/// Minimal logger used throughout the package.
///
/// Provide a [sink] to forward lines into your logging stack:
/// ```dart
/// AirouterLogger(level: AirouterLogLevel.debug, sink: myLogger.d);
/// ```
class AirouterLogger {
  /// Maximum level that is emitted.
  final AirouterLogLevel level;

  /// Line consumer; defaults to `dart:developer.log`.
  final void Function(String line) sink;

  /// Creates a logger.
  const AirouterLogger({
    this.level = AirouterLogLevel.info,
    this.sink = _defaultSink,
  });

  static void _defaultSink(String line) => dev.log(line, name: 'airouter');

  /// Logs a debug line when [level] is [AirouterLogLevel.debug].
  void debug(String message) {
    if (level.index >= AirouterLogLevel.debug.index) sink('[debug] $message');
  }

  /// Logs an informational line.
  void info(String message) {
    if (level.index >= AirouterLogLevel.info.index) sink('[info] $message');
  }

  /// Logs a warning line.
  void warning(String message) {
    if (level.index >= AirouterLogLevel.warnings.index) {
      sink('[warning] $message');
    }
  }
}
