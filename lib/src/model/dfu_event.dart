import 'dfu_error.dart';
import 'dfu_log_level.dart';
import 'dfu_progress.dart';
import 'dfu_state.dart';

/// Base class for events emitted on `DfuServiceController.events`.
sealed class DfuEvent {
  /// Creates a [DfuEvent].
  const DfuEvent();
}

/// Emitted whenever the DFU lifecycle state changes.
final class DfuStateChangedEvent extends DfuEvent {
  /// Creates a [DfuStateChangedEvent].
  const DfuStateChangedEvent({
    required this.deviceAddress,
    required this.state,
  });

  /// Target BLE device identifier or address.
  final String deviceAddress;

  /// New lifecycle state.
  final DfuState state;
}

/// Emitted as firmware packets are transferred to the peripheral.
final class DfuProgressChangedEvent extends DfuEvent {
  /// Creates a [DfuProgressChangedEvent].
  const DfuProgressChangedEvent({
    required this.deviceAddress,
    required this.progress,
  });

  /// Target BLE device identifier or address.
  final String deviceAddress;

  /// Latest transfer progress snapshot.
  final DfuProgress progress;
}

/// Emitted when the DFU session encounters a fatal error.
final class DfuErrorEvent extends DfuEvent {
  /// Creates a [DfuErrorEvent].
  const DfuErrorEvent({
    required this.deviceAddress,
    required this.error,
  });

  /// Target BLE device identifier or address.
  final String deviceAddress;

  /// Structured error describing what failed.
  final DfuError error;
}

/// Emitted for diagnostic log entries produced during a DFU session.
final class DfuLogEvent extends DfuEvent {
  /// Creates a [DfuLogEvent].
  const DfuLogEvent({
    required this.level,
    required this.message,
  });

  /// Severity level of the log entry.
  final DfuLogLevel level;

  /// Diagnostic log message.
  final String message;
}
