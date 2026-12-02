import 'dart:async';

import '../models/events.dart';

/// Broadcast bus behind `Airouter.events`.
class AirouterEventBus {
  final StreamController<AirouterEvent> _controller =
      StreamController<AirouterEvent>.broadcast();

  /// The broadcast stream of [AirouterEvent]s.
  Stream<AirouterEvent> get stream => _controller.stream;

  /// Whether the bus is still open.
  bool get isClosed => _controller.isClosed;

  /// Emits [event] unless the bus is closed.
  void add(AirouterEvent event) {
    if (!_controller.isClosed) _controller.add(event);
  }

  /// Closes the bus. Late listeners get nothing; existing listeners end.
  Future<void> close() => _controller.close();
}
