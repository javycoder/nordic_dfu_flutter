import 'dart:typed_data';

import 'dfu_service_controller.dart';
import 'engine/dfu_session_runner.dart';
import 'listener/dfu_log_listener.dart';
import 'listener/dfu_peripheral_selector.dart';
import 'listener/dfu_progress_listener.dart';
import 'model/dfu_custom_uuids.dart';
import 'model/dfu_error.dart';
import 'model/dfu_firmware.dart';
import 'model/dfu_firmware_type.dart';
import 'transport/dfu_archive_extractor.dart';
import 'transport/dfu_ble_transport.dart';

/// Fluent builder for configuring and starting a Nordic BLE DFU session.
///
/// Modeled after `DfuServiceInitiator` (Android Nordic DFU Library) and
/// `DFUServiceInitiator` (iOSDFULibrary).
class DfuServiceInitiator {
  /// Creates a [DfuServiceInitiator] targeting [deviceAddress] over
  /// [bleTransport].
  ///
  /// Supply [archiveExtractor] to replace the built-in pure Dart ZIP extractor
  /// with a platform-specific implementation.
  DfuServiceInitiator(
    this.deviceAddress, {
    required this.bleTransport,
    this.archiveExtractor,
  });

  /// Target BLE peripheral identifier or MAC address.
  final String deviceAddress;

  /// Pluggable BLE transport implementation.
  final DfuBleTransport bleTransport;

  /// Optional custom ZIP archive extractor.
  final DfuArchiveExtractor? archiveExtractor;

  String? _deviceName;
  DfuFirmware? _firmware;
  bool _prnEnabled = true;
  int _prnValue = 12;
  bool _enableUnsafeExperimentalButtonless = false;
  bool _forceDfu = false;
  bool _alternativeAdvertisingNameEnabled = true;
  String? _alternativeAdvertisingName;
  bool _disableResume = false;
  int _mtu = 517;
  bool _disableMtuRequest = false;
  Duration _prepareDataObjectDelay = Duration.zero;
  Duration _packetDelay = Duration.zero;
  Duration _connectionTimeout = const Duration(seconds: 15);
  Duration _scanTimeout = const Duration(seconds: 15);
  Duration _operationTimeout = const Duration(seconds: 10);
  Duration _rebootTime = const Duration(milliseconds: 500);
  Duration _bootloaderSelectionWindow = const Duration(milliseconds: 800);
  int _numberOfRetries = 1;
  int _rssiThreshold = -65;
  DfuUuidConfiguration _uuids = DfuUuidConfiguration.standard;
  DfuProgressListener? _progressListener;
  DfuLogListener? _logListener;
  DfuPeripheralSelector _peripheralSelector =
      const DefaultDfuPeripheralSelector();

  /// Sets the optional human-readable peripheral name prior to bootloader jump.
  DfuServiceInitiator setDeviceName(String? name) {
    _deviceName = name;
    return this;
  }

  /// Configures a Nordic `.zip` distribution package by filesystem path.
  DfuServiceInitiator setZip(String zipFilePath) {
    _firmware = DfuFirmware.fromZipFile(zipFilePath);
    return this;
  }

  /// Configures a Nordic `.zip` distribution package from raw in-memory bytes.
  DfuServiceInitiator setZipBytes(Uint8List zipBytes) {
    _firmware = DfuFirmware.fromZipBytes(zipBytes);
    return this;
  }

  /// Configures a standalone `.bin` firmware file and optional `.dat` file.
  DfuServiceInitiator setBin(
    String binaryFilePath, {
    String? initPacketPath,
    DfuFirmwareType type = DfuFirmwareType.application,
  }) {
    _firmware = DfuFirmware.fromBinaryFile(
      binaryFilePath,
      initPacketPath: initPacketPath,
      type: type,
    );
    return this;
  }

  /// Configures a pre-constructed [DfuFirmware] instance.
  DfuServiceInitiator withFirmware(DfuFirmware firmware) {
    _firmware = firmware;
    return this;
  }

  /// Enables or disables Packet Receipt Notifications (PRN).
  ///
  /// Enabled by default (`true`) to prevent BLE write queue overflow across
  /// Android, iOS, and HarmonyOS devices.
  DfuServiceInitiator setPacketsReceiptNotificationsEnabled(bool enabled) {
    _prnEnabled = enabled;
    return this;
  }

  /// Sets the number of packets transmitted between PRN acknowledgments.
  ///
  /// Defaults to `12`. Must be non-negative; `0` disables PRN receipts.
  DfuServiceInitiator setPacketsReceiptNotificationsValue(int numberOfPackets) {
    if (numberOfPackets < 0) {
      throw ArgumentError.value(
        numberOfPackets,
        'numberOfPackets',
        'PRN value must be non-negative.',
      );
    }
    _prnValue = numberOfPackets;
    return this;
  }

  /// Enables or disables support for the experimental nRF5 SDK 12 Buttonless
  /// DFU service (`8E400001-F315-4F60-9FB8-838830DAEA50`).
  DfuServiceInitiator setUnsafeExperimentalButtonlessServiceInSecureDfuEnabled(
      bool enabled) {
    _enableUnsafeExperimentalButtonless = enabled;
    return this;
  }

  /// Forces Legacy DFU to treat the initial connection as bootloader mode
  /// without inspecting the `0x1534` version characteristic for app mode.
  DfuServiceInitiator setForceDfu(bool force) {
    _forceDfu = force;
    return this;
  }

  /// Enables or disables setting a temporary bootloader advertising name via
  /// Secure Buttonless DFU (`0x02`).
  ///
  /// Enabled by default (`true`). Set to `false` for firmware that does not
  /// support temporary name switching.
  DfuServiceInitiator setAlternativeAdvertisingNameEnabled(bool enabled) {
    _alternativeAdvertisingNameEnabled = enabled;
    return this;
  }

  /// Sets an explicit temporary advertising name (up to 20 UTF-8 bytes) for
  /// Secure Buttonless DFU. Pass `null` to auto-generate a `DfuXXXXX` name.
  DfuServiceInitiator setAlternativeAdvertisingName(String? name) {
    _alternativeAdvertisingName = name;
    return this;
  }

  /// Disables Secure DFU object-level transfer resumption when set to `true`.
  DfuServiceInitiator setDisableResume(bool disable) {
    _disableResume = disable;
    return this;
  }

  /// Requests a specific ATT MTU during Secure DFU (clamped to `23..517`).
  DfuServiceInitiator setMtu(int mtu) {
    _mtu = mtu.clamp(23, 517);
    _disableMtuRequest = false;
    return this;
  }

  /// Skips ATT MTU negotiation during Secure DFU, using 20-byte packets.
  DfuServiceInitiator disableMtuRequest() {
    _disableMtuRequest = true;
    return this;
  }

  /// Adds a delay before creating each Secure DFU Data Object.
  ///
  /// Useful for older nRF52 bootloaders that need extra flash erase time.
  DfuServiceInitiator setPrepareDataObjectDelay(Duration delay) {
    _prepareDataObjectDelay = delay;
    return this;
  }

  /// Adds a pacing delay between consecutive DFU packet writes.
  DfuServiceInitiator setPacketDelay(Duration delay) {
    _packetDelay = delay;
    return this;
  }

  /// Sets the timeout for BLE connections.
  DfuServiceInitiator setConnectionTimeout(Duration timeout) {
    _connectionTimeout = timeout;
    return this;
  }

  /// Sets the timeout for discovering the peripheral in bootloader mode.
  DfuServiceInitiator setScanTimeout(Duration timeout) {
    _scanTimeout = timeout;
    return this;
  }

  /// Sets the timeout for individual DFU control-point protocol responses.
  DfuServiceInitiator setOperationTimeout(Duration timeout) {
    _operationTimeout = timeout;
    return this;
  }

  /// Sets the settle delay after disconnect before scanning for the rebooted
  /// bootloader.
  DfuServiceInitiator setRebootTime(Duration delay) {
    _rebootTime = delay;
    return this;
  }

  /// Sets the short collection window used when choosing among multiple
  /// heuristic bootloader advertisements by RSSI.
  DfuServiceInitiator setBootloaderSelectionWindow(Duration window) {
    _bootloaderSelectionWindow = window;
    return this;
  }

  /// Sets the number of automatic rescan/reconnect retries on connection error.
  DfuServiceInitiator setNumberOfRetries(int retries) {
    if (retries < 0) {
      throw ArgumentError.value(
        retries,
        'retries',
        'Number of retries must be non-negative.',
      );
    }
    _numberOfRetries = retries;
    return this;
  }

  /// Sets the minimum RSSI threshold (in dBm, default `-65`) for heuristic
  /// DFU UUID / `DfuTarg` bootloader matching.
  DfuServiceInitiator setRssiThreshold(int rssiDbm) {
    _rssiThreshold = rssiDbm;
    return this;
  }

  /// Overrides standard Nordic DFU GATT service and characteristic UUIDs.
  DfuServiceInitiator setCustomUuids(DfuUuidConfiguration uuids) {
    _uuids = uuids;
    return this;
  }

  /// Registers a Nordic-style [DfuProgressListener] for lifecycle and progress
  /// callbacks.
  DfuServiceInitiator setProgressListener(DfuProgressListener? listener) {
    _progressListener = listener;
    return this;
  }

  /// Registers a [DfuLogListener] for diagnostic log messages.
  DfuServiceInitiator setLogListener(DfuLogListener? listener) {
    _logListener = listener;
    return this;
  }

  /// Registers a custom [DfuPeripheralSelector] for bootloader discovery.
  ///
  /// Passing `null` restores [DefaultDfuPeripheralSelector].
  DfuServiceInitiator setPeripheralSelector(DfuPeripheralSelector? selector) {
    _peripheralSelector = selector ?? const DefaultDfuPeripheralSelector();
    return this;
  }

  /// Validates configuration and starts the DFU session.
  ///
  /// Throws [DfuError] synchronously if no firmware source was configured.
  DfuServiceController start() {
    final DfuFirmware? firmware = _firmware;
    if (firmware == null) {
      throw const DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'No firmware configured. Call setZip(), setZipBytes(), '
            'setBin(), or withFirmware() before start().',
      );
    }

    final DfuSessionConfig config = DfuSessionConfig(
      deviceAddress: deviceAddress,
      deviceName: _deviceName,
      bleTransport: bleTransport,
      archiveExtractor: archiveExtractor,
      firmware: firmware,
      prnEnabled: _prnEnabled,
      prnValue: _prnValue,
      enableUnsafeExperimentalButtonless: _enableUnsafeExperimentalButtonless,
      forceDfu: _forceDfu,
      alternativeAdvertisingNameEnabled: _alternativeAdvertisingNameEnabled,
      alternativeAdvertisingName: _alternativeAdvertisingName,
      disableResume: _disableResume,
      mtu: _mtu,
      disableMtuRequest: _disableMtuRequest,
      prepareDataObjectDelay: _prepareDataObjectDelay,
      packetDelay: _packetDelay,
      connectionTimeout: _connectionTimeout,
      scanTimeout: _scanTimeout,
      operationTimeout: _operationTimeout,
      rebootTime: _rebootTime,
      bootloaderSelectionWindow: _bootloaderSelectionWindow,
      numberOfRetries: _numberOfRetries,
      rssiThreshold: _rssiThreshold,
      uuids: _uuids,
      progressListener: _progressListener,
      logListener: _logListener,
      peripheralSelector: _peripheralSelector,
    );

    final DfuSessionRunner runner = DfuSessionRunner(config);
    return runner.start();
  }
}
