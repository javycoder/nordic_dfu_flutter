/// Lifecycle states emitted during a Nordic DFU session.
enum DfuState {
  /// Connecting to the target peripheral over BLE.
  connecting,

  /// Connected and preparing the DFU transfer on the peripheral.
  starting,

  /// Switching an application-mode peripheral into DFU bootloader mode.
  enablingDfuMode,

  /// Streaming firmware image packets to the peripheral.
  uploading,

  /// Requesting the peripheral to validate the uploaded firmware image.
  validating,

  /// Activating the new firmware and waiting for the peripheral to disconnect.
  disconnecting,

  /// All firmware parts were transferred, validated, and activated.
  completed,

  /// The DFU session was aborted by the caller.
  aborted,

  /// The DFU session terminated with an error.
  failed,
}
