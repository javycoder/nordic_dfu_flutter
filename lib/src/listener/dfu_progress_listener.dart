import '../model/dfu_error.dart';

/// Listener interface for observing DFU lifecycle and transfer progress.
///
/// Mirrors the callback model of the official Nordic Android and iOS DFU
/// libraries. Extend [DfuProgressListenerAdapter] to override only the
/// callbacks you need.
abstract class DfuProgressListener {
  /// Called when the engine begins connecting to [deviceAddress].
  void onDeviceConnecting(String deviceAddress);

  /// Called when the BLE connection to [deviceAddress] has been established.
  void onDeviceConnected(String deviceAddress);

  /// Called before initiating the DFU protocol handshake.
  void onDfuProcessStarting(String deviceAddress);

  /// Called once the bootloader has accepted the DFU transfer and upload begins.
  void onDfuProcessStarted(String deviceAddress);

  /// Called when switching an application-mode device into bootloader mode.
  void onEnablingDfuMode(String deviceAddress);

  /// Called periodically as firmware bytes are transferred.
  ///
  /// [percent] is in `0..100`, [speed] and [avgSpeed] are in bytes/second, and
  /// [currentPart] is 1-based out of [partsTotal].
  void onProgressChanged(
    String deviceAddress,
    int percent,
    double speed,
    double avgSpeed,
    int currentPart,
    int partsTotal,
  );

  /// Called while the bootloader validates the transferred image.
  void onFirmwareValidating(String deviceAddress);

  /// Called when activating the firmware and disconnecting from the device.
  void onDeviceDisconnecting(String deviceAddress);

  /// Called after the peripheral disconnects.
  void onDeviceDisconnected(String deviceAddress);

  /// Called when all firmware parts have been transferred and activated.
  void onDfuCompleted(String deviceAddress);

  /// Called when the session was aborted via `DfuServiceController.abort()`.
  void onDfuAborted(String deviceAddress);

  /// Called when a fatal [error] terminates the DFU session.
  void onError(String deviceAddress, DfuError error);
}

/// Default no-op implementation of [DfuProgressListener].
///
/// Subclass this adapter and override only the callbacks relevant to your UI.
class DfuProgressListenerAdapter implements DfuProgressListener {
  /// Creates a [DfuProgressListenerAdapter].
  const DfuProgressListenerAdapter();

  @override
  void onDeviceConnecting(String deviceAddress) {}

  @override
  void onDeviceConnected(String deviceAddress) {}

  @override
  void onDfuProcessStarting(String deviceAddress) {}

  @override
  void onDfuProcessStarted(String deviceAddress) {}

  @override
  void onEnablingDfuMode(String deviceAddress) {}

  @override
  void onProgressChanged(
    String deviceAddress,
    int percent,
    double speed,
    double avgSpeed,
    int currentPart,
    int partsTotal,
  ) {}

  @override
  void onFirmwareValidating(String deviceAddress) {}

  @override
  void onDeviceDisconnecting(String deviceAddress) {}

  @override
  void onDeviceDisconnected(String deviceAddress) {}

  @override
  void onDfuCompleted(String deviceAddress) {}

  @override
  void onDfuAborted(String deviceAddress) {}

  @override
  void onError(String deviceAddress, DfuError error) {}
}
