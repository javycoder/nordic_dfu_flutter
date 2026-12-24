import '../model/dfu_log_level.dart';

/// Callback signature for receiving DFU diagnostic log messages.
typedef DfuLogCallback = void Function(DfuLogLevel level, String message);

/// Listener interface for receiving diagnostic log messages from the DFU engine.
abstract class DfuLogListener {
  /// Called whenever the DFU engine emits a log message at [level].
  void onLog(DfuLogLevel level, String message);
}

/// Convenience [DfuLogListener] backed by a plain Dart function.
class FunctionDfuLogListener implements DfuLogListener {
  /// Creates a [FunctionDfuLogListener] delegating to [callback].
  const FunctionDfuLogListener(this.callback);

  /// Invoked for each emitted log entry.
  final DfuLogCallback callback;

  @override
  void onLog(DfuLogLevel level, String message) {
    callback(level, message);
  }
}
