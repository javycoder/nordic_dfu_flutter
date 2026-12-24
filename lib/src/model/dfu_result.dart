import 'dfu_error.dart';

/// Terminal outcome status of a completed DFU session.
enum DfuResultStatus {
  /// Firmware transfer, validation, and activation succeeded.
  completed,

  /// Firmware update was aborted by the caller.
  aborted,

  /// Firmware update failed with a [DfuError].
  failed,
}

/// Final result resolved by `DfuServiceController.done`.
class DfuResult {
  /// Creates a [DfuResult].
  const DfuResult({
    required this.status,
    required this.deviceAddress,
    required this.elapsed,
    this.error,
  });

  /// Creates a successful [DfuResult].
  const DfuResult.completed({
    required this.deviceAddress,
    required this.elapsed,
  })  : status = DfuResultStatus.completed,
        error = null;

  /// Creates an aborted [DfuResult].
  const DfuResult.aborted({
    required this.deviceAddress,
    required this.elapsed,
  })  : status = DfuResultStatus.aborted,
        error = null;

  /// Creates a failed [DfuResult].
  const DfuResult.failed({
    required this.deviceAddress,
    required this.elapsed,
    required DfuError this.error,
  }) : status = DfuResultStatus.failed;

  /// Final outcome classification.
  final DfuResultStatus status;

  /// Target BLE device identifier or address.
  final String deviceAddress;

  /// Total duration from session start until termination.
  final Duration elapsed;

  /// Error details when [status] is [DfuResultStatus.failed].
  final DfuError? error;

  /// Whether the DFU session completed successfully.
  bool get isCompleted => status == DfuResultStatus.completed;

  /// Whether the DFU session was aborted by the caller.
  bool get isAborted => status == DfuResultStatus.aborted;

  /// Whether the DFU session failed with an error.
  bool get isFailed => status == DfuResultStatus.failed;

  @override
  String toString() {
    if (error != null) {
      return 'DfuResult(status: ${status.name}, elapsed: $elapsed, error: $error)';
    }
    return 'DfuResult(status: ${status.name}, elapsed: $elapsed)';
  }
}
