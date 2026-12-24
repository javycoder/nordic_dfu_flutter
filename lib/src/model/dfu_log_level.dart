/// Log severity levels emitted by the DFU engine.
enum DfuLogLevel {
  /// Detailed internal protocol trace messages.
  debug,

  /// Verbose transport and step progress logs.
  verbose,

  /// High-level lifecycle information.
  info,

  /// Application-facing protocol status messages.
  application,

  /// Recoverable anomalies and fallback events.
  warning,

  /// Fatal DFU errors.
  error,
}
