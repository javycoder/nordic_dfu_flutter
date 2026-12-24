import 'dart:async';

import '../dfu_service_controller.dart';
import '../listener/dfu_log_listener.dart';
import '../listener/dfu_peripheral_selector.dart';
import '../listener/dfu_progress_listener.dart';
import '../model/dfu_custom_uuids.dart';
import '../model/dfu_error.dart';
import '../model/dfu_event.dart';
import '../model/dfu_firmware.dart';
import '../model/dfu_log_level.dart';
import '../model/dfu_progress.dart';
import '../model/dfu_result.dart';
import '../model/dfu_state.dart';
import '../protocol/dfu_protocol_session.dart';
import '../protocol/dfu_uuids.dart';
import '../protocol/legacy_dfu_executor.dart';
import '../protocol/secure_dfu_executor.dart';
import '../transport/dfu_archive_extractor.dart';
import '../transport/dfu_ble_transport.dart';

/// Immutable snapshot of all configuration parameters for a DFU session.
class DfuSessionConfig {
  /// Creates a [DfuSessionConfig].
  const DfuSessionConfig({
    required this.deviceAddress,
    required this.bleTransport,
    required this.firmware,
    this.deviceName,
    this.archiveExtractor,
    this.prnEnabled = true,
    this.prnValue = 12,
    this.enableUnsafeExperimentalButtonless = false,
    this.forceDfu = false,
    this.alternativeAdvertisingNameEnabled = true,
    this.alternativeAdvertisingName,
    this.disableResume = false,
    this.mtu = 517,
    this.disableMtuRequest = false,
    this.prepareDataObjectDelay = Duration.zero,
    this.packetDelay = Duration.zero,
    this.connectionTimeout = const Duration(seconds: 15),
    this.scanTimeout = const Duration(seconds: 15),
    this.operationTimeout = const Duration(seconds: 10),
    this.rebootTime = const Duration(milliseconds: 500),
    this.bootloaderSelectionWindow = const Duration(milliseconds: 800),
    this.numberOfRetries = 1,
    this.rssiThreshold = -65,
    this.uuids = DfuUuidConfiguration.standard,
    this.progressListener,
    this.logListener,
    this.peripheralSelector = const DefaultDfuPeripheralSelector(),
  });

  /// Target BLE peripheral identifier or MAC address.
  final String deviceAddress;

  /// Optional human-readable peripheral name prior to entering bootloader.
  final String? deviceName;

  /// Pluggable BLE transport implementation.
  final DfuBleTransport bleTransport;

  /// Optional custom ZIP archive extractor.
  final DfuArchiveExtractor? archiveExtractor;

  /// Firmware source to flash.
  final DfuFirmware firmware;

  /// Whether Packet Receipt Notifications (PRN) are enabled.
  final bool prnEnabled;

  /// Number of packets between PRN receipts.
  final int prnValue;

  /// Whether experimental nRF5 SDK 12 Buttonless DFU (`8E400001`) is permitted.
  final bool enableUnsafeExperimentalButtonless;

  /// Whether Legacy DFU skips application-mode version probing.
  final bool forceDfu;

  /// Whether Secure Buttonless Without Bonds sets a temporary advertising name.
  final bool alternativeAdvertisingNameEnabled;

  /// Explicit temporary advertising name, or `null` to generate one.
  final String? alternativeAdvertisingName;

  /// Whether Secure DFU object-level resumption is disabled.
  final bool disableResume;

  /// Preferred ATT MTU for Secure DFU.
  final int mtu;

  /// Whether ATT MTU negotiation is skipped in Secure DFU.
  final bool disableMtuRequest;

  /// Delay inserted before creating each Secure DFU Data Object.
  final Duration prepareDataObjectDelay;

  /// Delay inserted between consecutive DFU data packets.
  final Duration packetDelay;

  /// Timeout for establishing a BLE connection.
  final Duration connectionTimeout;

  /// Timeout for discovering the peripheral in bootloader mode.
  final Duration scanTimeout;

  /// Timeout for individual DFU control-point responses.
  final Duration operationTimeout;

  /// Settle delay after disconnect before scanning for the rebooted bootloader.
  final Duration rebootTime;

  /// Short window to collect heuristic bootloader advertisements so the
  /// strongest signal candidate is selected.
  final Duration bootloaderSelectionWindow;

  /// Number of automatic rescan-and-reconnect retries on initial or bootloader
  /// connection failures.
  final int numberOfRetries;

  /// Minimum RSSI (dBm) for heuristic DFU UUID / `DfuTarg` matching.
  final int rssiThreshold;

  /// Active GATT UUID configuration.
  final DfuUuidConfiguration uuids;

  /// Optional Nordic-style progress/lifecycle callback listener.
  final DfuProgressListener? progressListener;

  /// Optional diagnostic log listener.
  final DfuLogListener? logListener;

  /// Strategy used to select the peripheral in bootloader mode.
  final DfuPeripheralSelector peripheralSelector;
}

/// Orchestrates an end-to-end Nordic DFU session across firmware parsing,
/// connection retries, protocol auto-detection, multi-part execution, pause /
/// resume / abort controls, throughput metrics, and global session mutual
/// exclusion.
class DfuSessionRunner {
  /// Creates a [DfuSessionRunner].
  DfuSessionRunner(this.config);

  /// Active session configuration.
  final DfuSessionConfig config;

  static bool _sessionRunning = false;

  /// Returns `true` if a DFU session is currently active in this Dart isolate.
  static bool get isSessionActive => _sessionRunning;

  final LegacyDfuExecutor _legacyExecutor = const LegacyDfuExecutor();
  final SecureDfuExecutor _secureExecutor = const SecureDfuExecutor();

  final StreamController<DfuEvent> _eventController =
      StreamController<DfuEvent>.broadcast();
  final Completer<DfuResult> _doneCompleter = Completer<DfuResult>();

  final Stopwatch _sessionStopwatch = Stopwatch();
  final Stopwatch _partStopwatch = Stopwatch();

  DfuState _currentState = DfuState.connecting;
  bool _isPaused = false;
  bool _isAborted = false;
  bool _isFinished = false;
  Completer<void>? _resumeCompleter;

  int _currentPart = 1;
  int _totalParts = 1;
  int _lastReportedPercent = -1;
  int _lastSpeedBytes = 0;
  int _lastSpeedTimeMs = 0;
  double _lastInstantSpeed = 0.0;

  /// Starts the DFU session asynchronously and returns its controller handle.
  DfuServiceController start() {
    final DfuServiceController controller = DfuServiceController.internal(
      events: _eventController.stream,
      done: _doneCompleter.future,
      onPause: _pause,
      onResume: _resume,
      onAbort: _abort,
      readIsPaused: () => _isPaused,
      readIsAborted: () => _isAborted,
      readCurrentState: () => _currentState,
    );

    // Run asynchronously on the next microtask so callers can attach stream
    // listeners to controller.events immediately after calling start().
    unawaited(Future<void>.microtask(_run));
    return controller;
  }

  void _pause() {
    if (_isFinished || _isAborted || _isPaused) {
      return;
    }
    _isPaused = true;
    _resumeCompleter = Completer<void>();
    _log(DfuLogLevel.info, 'DFU transfer paused by caller.');
  }

  void _resume() {
    if (!_isPaused) {
      return;
    }
    _isPaused = false;
    final Completer<void>? completer = _resumeCompleter;
    _resumeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _log(DfuLogLevel.info, 'DFU transfer resumed by caller.');
  }

  void _abort() {
    if (_isFinished || _isAborted) {
      return;
    }
    _isAborted = true;
    _isPaused = false;
    final Completer<void>? completer = _resumeCompleter;
    _resumeCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _log(DfuLogLevel.warning, 'DFU transfer abort requested by caller.');
  }

  Future<void> _checkPauseAndAbort() async {
    if (_isAborted) {
      throw const DfuError(
        type: DfuErrorType.aborted,
        message: 'DFU session was aborted by caller.',
      );
    }
    while (_isPaused && !_isAborted) {
      final Completer<void>? completer = _resumeCompleter;
      if (completer == null) {
        break;
      }
      await completer.future;
    }
    if (_isAborted) {
      throw const DfuError(
        type: DfuErrorType.aborted,
        message: 'DFU session was aborted by caller.',
      );
    }
  }

  Future<void> _run() async {
    _sessionStopwatch.start();

    if (_sessionRunning) {
      const DfuError busyError = DfuError(
        type: DfuErrorType.sessionAlreadyRunning,
        message: 'Another Nordic DFU session is already running.',
      );
      _finishWithError(busyError);
      return;
    }

    _sessionRunning = true;
    String activeDeviceId = config.deviceAddress;

    try {
      await _checkPauseAndAbort();

      // 1. Extract and parse firmware package before touching BLE.
      _log(DfuLogLevel.info, 'Resolving DFU firmware package...');
      final List<DfuFirmwarePart> parts = await config.firmware.resolveParts(
        archiveExtractor: config.archiveExtractor,
      );
      if (parts.isEmpty) {
        throw const DfuError(
          type: DfuErrorType.invalidFirmware,
          message: 'Resolved firmware package contains no flashable parts.',
        );
      }
      _totalParts = parts.length;
      _log(
        DfuLogLevel.info,
        'Firmware package ready: $_totalParts part(s).',
      );

      // 2. Establish initial BLE connection (with optional rescan retry).
      DfuBootloaderConnection connection = await _connectInitial();
      activeDeviceId = connection.deviceId;

      // 3. Flash every firmware part in Nordic order (SD/BL -> App).
      for (int index = 0; index < parts.length; index++) {
        await _checkPauseAndAbort();
        _currentPart = index + 1;
        final DfuFirmwarePart part = parts[index];

        // Subsequent parts require reconnecting to the rebooted bootloader.
        if (index > 0) {
          _log(
            DfuLogLevel.info,
            'Part $index completed; reconnecting to bootloader for part '
            '$_currentPart/$_totalParts (${part.type.name}).',
          );
          connection = await _reconnectInBootloader(
            currentDeviceId: activeDeviceId,
            expectedAlternativeName: null,
          );
          activeDeviceId = connection.deviceId;
        }

        _resetPartMetrics();
        _transitionState(DfuState.starting);

        final _DetectedProtocol protocol =
            _detectProtocol(connection.services, config.uuids);

        final DfuProtocolContext protocolContext = DfuProtocolContext(
          transport: config.bleTransport,
          uuids: config.uuids,
          prnEnabled: config.prnEnabled,
          prnValue: config.prnValue,
          forceDfu: config.forceDfu,
          enableUnsafeExperimentalButtonless:
              config.enableUnsafeExperimentalButtonless,
          alternativeAdvertisingNameEnabled:
              config.alternativeAdvertisingNameEnabled,
          alternativeAdvertisingName: config.alternativeAdvertisingName,
          disableResume: config.disableResume,
          mtu: config.mtu,
          disableMtuRequest: config.disableMtuRequest,
          prepareDataObjectDelay: config.prepareDataObjectDelay,
          packetDelay: config.packetDelay,
          operationTimeout: config.operationTimeout,
          onStateChanged: _transitionState,
          onDfuProcessStarted: _notifyDfuProcessStarted,
          onBytesSent: _reportBytesSent,
          onLog: _log,
          checkPauseAndAbort: _checkPauseAndAbort,
          isAborted: () => _isAborted,
          reconnectInBootloader: _reconnectInBootloader,
        );

        if (protocol == _DetectedProtocol.secure) {
          _log(
            DfuLogLevel.info,
            'Selected Secure DFU protocol for part $_currentPart/$_totalParts '
            '(${part.type.name}).',
          );
          activeDeviceId = await _secureExecutor.executePart(
            context: protocolContext,
            deviceId: activeDeviceId,
            services: connection.services,
            part: part,
          );
        } else {
          _log(
            DfuLogLevel.info,
            'Selected Legacy DFU protocol for part $_currentPart/$_totalParts '
            '(${part.type.name}).',
          );
          activeDeviceId = await _legacyExecutor.executePart(
            context: protocolContext,
            deviceId: activeDeviceId,
            services: connection.services,
            part: part,
          );
        }

        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onDeviceDisconnected(config.deviceAddress),
        );
      }

      _finishCompleted();
    } on DfuError catch (error) {
      if (error.type == DfuErrorType.aborted) {
        await _bestEffortDisconnect(activeDeviceId);
        _finishAborted();
      } else {
        await _bestEffortDisconnect(activeDeviceId);
        _finishWithError(error);
      }
    } catch (error) {
      await _bestEffortDisconnect(activeDeviceId);
      _finishWithError(
        DfuError(
          type: DfuErrorType.unknown,
          message: 'Unexpected DFU error: $error',
          cause: error,
        ),
      );
    } finally {
      _sessionRunning = false;
      _sessionStopwatch.stop();
      _partStopwatch.stop();
      if (!_eventController.isClosed) {
        await _eventController.close();
      }
    }
  }

  Future<DfuBootloaderConnection> _connectInitial() async {
    await _checkPauseAndAbort();
    _transitionState(DfuState.connecting);

    Object? firstError;
    try {
      return await _connectAndDiscover(config.deviceAddress);
    } catch (error) {
      firstError = error;
      _log(
        DfuLogLevel.warning,
        'Initial connection to ${config.deviceAddress} failed: $error',
      );
    }

    // Retry by scanning via the peripheral selector (handles devices already
    // stuck in DfuTarg bootloader mode or transient BLE connection errors).
    final int retries = config.numberOfRetries < 0 ? 0 : config.numberOfRetries;
    for (int attempt = 1; attempt <= retries; attempt++) {
      await _checkPauseAndAbort();
      _log(
        DfuLogLevel.info,
        'Retrying connection via bootloader scan (attempt $attempt/$retries)...',
      );
      try {
        final DfuScanResult candidate = await _scanForBootloader(
          expectedAlternativeName: null,
          applyRebootDelay: false,
        );
        _transitionState(DfuState.connecting);
        return await _connectAndDiscover(candidate.deviceId);
      } catch (retryError) {
        firstError = retryError;
        _log(
          DfuLogLevel.warning,
          'Retry attempt $attempt/$retries failed: $retryError',
        );
      }
    }

    if (firstError is DfuError) {
      throw firstError;
    }
    throw DfuError(
      type: DfuErrorType.bleConnectionFailed,
      message: 'Failed to connect to ${config.deviceAddress}: $firstError',
      cause: firstError,
    );
  }

  Future<DfuBootloaderConnection> _reconnectInBootloader({
    required String currentDeviceId,
    String? expectedAlternativeName,
  }) async {
    final int maxAttempts =
        1 + (config.numberOfRetries < 0 ? 0 : config.numberOfRetries);
    Object? lastError;

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      await _checkPauseAndAbort();
      try {
        final DfuScanResult candidate = await _scanForBootloader(
          expectedAlternativeName: expectedAlternativeName,
          applyRebootDelay: attempt == 1,
        );
        _transitionState(DfuState.connecting);
        return await _connectAndDiscover(candidate.deviceId);
      } catch (error) {
        lastError = error;
        _log(
          DfuLogLevel.warning,
          'Bootloader reconnection attempt $attempt/$maxAttempts failed: $error',
        );
      }
    }

    if (lastError is DfuError) {
      throw lastError;
    }
    throw DfuError(
      type: DfuErrorType.bootloaderNotFound,
      message: 'Failed to reconnect to DFU bootloader: $lastError',
      cause: lastError,
    );
  }

  Future<DfuBootloaderConnection> _connectAndDiscover(String deviceId) async {
    await _checkPauseAndAbort();
    _log(DfuLogLevel.verbose, 'Connecting to peripheral $deviceId...');
    try {
      await config.bleTransport
          .connect(deviceId, timeout: config.connectionTimeout)
          .timeout(
        config.connectionTimeout,
        onTimeout: () {
          throw DfuError(
            type: DfuErrorType.timeout,
            message: 'Connection to $deviceId timed out after '
                '${config.connectionTimeout.inMilliseconds} ms.',
          );
        },
      );
    } on DfuError {
      rethrow;
    } catch (error) {
      throw DfuError(
        type: DfuErrorType.bleConnectionFailed,
        message: 'Unable to connect to $deviceId: $error',
        cause: error,
      );
    }

    _notifyListener(
      (DfuProgressListener listener) =>
          listener.onDeviceConnected(config.deviceAddress),
    );

    await _checkPauseAndAbort();
    _log(DfuLogLevel.verbose, 'Discovering GATT services on $deviceId...');
    try {
      final List<DfuGattService> services =
          await config.bleTransport.discoverServices(deviceId).timeout(
        config.operationTimeout,
        onTimeout: () {
          throw DfuError(
            type: DfuErrorType.timeout,
            message: 'GATT service discovery timed out on $deviceId.',
          );
        },
      );
      return DfuBootloaderConnection(deviceId: deviceId, services: services);
    } on DfuError {
      rethrow;
    } catch (error) {
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'GATT service discovery failed on $deviceId: $error',
        cause: error,
      );
    }
  }

  Future<DfuScanResult> _scanForBootloader({
    required String? expectedAlternativeName,
    required bool applyRebootDelay,
  }) async {
    if (applyRebootDelay && config.rebootTime > Duration.zero) {
      _log(
        DfuLogLevel.verbose,
        'Waiting ${config.rebootTime.inMilliseconds} ms for peripheral reboot...',
      );
      await Future<void>.delayed(config.rebootTime);
    }
    await _checkPauseAndAbort();

    final DfuPeripheralSelectionContext selectionContext =
        DfuPeripheralSelectionContext(
      originalDeviceId: config.deviceAddress,
      originalDeviceName: config.deviceName,
      alternativeAdvertisingName: expectedAlternativeName,
      uuids: config.uuids,
      rssiThreshold: config.rssiThreshold,
    );

    final DfuPeripheralSelector selector = config.peripheralSelector;
    final List<String>? serviceFilter =
        selector.filterByServiceUuids(selectionContext);

    final Map<String, DfuScanResult> matchedById = <String, DfuScanResult>{};
    final Completer<DfuScanResult> resultCompleter = Completer<DfuScanResult>();
    Timer? overallTimeoutTimer;
    Timer? selectionWindowTimer;
    StreamSubscription<DfuScanResult>? scanSubscription;

    void resolveBestOrFail() {
      if (resultCompleter.isCompleted) {
        return;
      }
      final DfuScanResult? chosen = selector.chooseBest(
        matchedById.values.toList(),
        selectionContext,
      );
      if (chosen != null) {
        resultCompleter.complete(chosen);
      } else {
        resultCompleter.completeError(
          DfuError(
            type: DfuErrorType.bootloaderNotFound,
            message: 'No matching DFU bootloader peripheral discovered within '
                '${config.scanTimeout.inMilliseconds} ms.',
          ),
        );
      }
    }

    try {
      scanSubscription = config.bleTransport.scanResults.listen(
        (DfuScanResult scanResult) {
          if (resultCompleter.isCompleted) {
            return;
          }
          if (_isAborted) {
            resultCompleter.completeError(
              const DfuError(
                type: DfuErrorType.aborted,
                message: 'DFU session was aborted during bootloader scan.',
              ),
            );
            return;
          }
          if (!selector.select(scanResult, selectionContext)) {
            return;
          }

          matchedById[scanResult.deviceId] = scanResult;

          if (selector.isImmediateMatch(scanResult, selectionContext)) {
            resultCompleter.complete(scanResult);
            return;
          }

          if (config.bootloaderSelectionWindow <= Duration.zero) {
            resolveBestOrFail();
            return;
          }

          selectionWindowTimer ??= Timer(
            config.bootloaderSelectionWindow,
            resolveBestOrFail,
          );
        },
      );

      overallTimeoutTimer = Timer(config.scanTimeout, resolveBestOrFail);

      _log(
        DfuLogLevel.info,
        'Scanning for DFU bootloader '
        '(altName=${expectedAlternativeName ?? 'none'}, '
        'rssiThreshold=${config.rssiThreshold} dBm)...',
      );
      await config.bleTransport.startScan(serviceUuids: serviceFilter);

      final DfuScanResult selected = await resultCompleter.future;
      _log(
        DfuLogLevel.info,
        'Selected bootloader peripheral: ${selected.deviceId} '
        '(name=${selected.name ?? ''}, rssi=${selected.rssi} dBm).',
      );
      return selected;
    } finally {
      overallTimeoutTimer?.cancel();
      selectionWindowTimer?.cancel();
      await scanSubscription?.cancel();
      try {
        await config.bleTransport.stopScan();
      } catch (_) {
        // Ignore best-effort stopScan failures.
      }
    }
  }

  _DetectedProtocol _detectProtocol(
    List<DfuGattService> services,
    DfuUuidConfiguration uuids,
  ) {
    // 1. Check Secure DFU bootloader or Buttonless Secure DFU service.
    final DfuGattService? secureService =
        DfuUuids.findService(services, uuids.secureServiceUuid);
    if (secureService != null) {
      final bool hasBootloaderChars = DfuUuids.findCharacteristic(
                secureService,
                uuids.secureControlPointUuid,
              ) !=
              null &&
          DfuUuids.findCharacteristic(
                secureService,
                uuids.securePacketUuid,
              ) !=
              null;
      final bool hasButtonlessChars = DfuUuids.findCharacteristic(
                secureService,
                uuids.buttonlessWithoutBondsUuid,
              ) !=
              null ||
          DfuUuids.findCharacteristic(
                secureService,
                uuids.buttonlessWithBondsUuid,
              ) !=
              null;
      if (hasBootloaderChars || hasButtonlessChars) {
        return _DetectedProtocol.secure;
      }
    }

    // 2. Check custom Buttonless Service UUID if distinct from Secure Service.
    if (!DfuUuids.matches(
        uuids.buttonlessServiceUuid, uuids.secureServiceUuid)) {
      final DfuGattService? buttonlessService =
          DfuUuids.findService(services, uuids.buttonlessServiceUuid);
      if (buttonlessService != null) {
        return _DetectedProtocol.secure;
      }
    }

    // 3. Check Experimental SDK 12 Buttonless DFU service.
    final DfuGattService? experimentalService = DfuUuids.findService(
      services,
      uuids.experimentalButtonlessServiceUuid,
    );
    if (experimentalService != null) {
      return _DetectedProtocol.secure;
    }

    // 4. Check Legacy DFU service (0x1530).
    final DfuGattService? legacyService =
        DfuUuids.findService(services, uuids.legacyServiceUuid);
    if (legacyService != null) {
      return _DetectedProtocol.legacy;
    }

    throw const DfuError(
      type: DfuErrorType.serviceNotFound,
      message: 'No Nordic Legacy DFU (0x1530) or Secure DFU (0xFE59) service '
          'was found on peripheral.',
    );
  }

  void _resetPartMetrics() {
    _partStopwatch
      ..reset()
      ..start();
    _lastReportedPercent = -1;
    _lastSpeedBytes = 0;
    _lastSpeedTimeMs = 0;
    _lastInstantSpeed = 0.0;
  }

  void _reportBytesSent(int bytesSent, int totalBytes) {
    final int safeTotal = totalBytes < 0 ? 0 : totalBytes;
    final int safeSent = bytesSent.clamp(0, safeTotal);
    final double fraction =
        safeTotal == 0 ? 1.0 : (safeSent / safeTotal).clamp(0.0, 1.0);
    final int percent =
        safeTotal == 0 ? 100 : ((safeSent * 100) ~/ safeTotal).clamp(0, 100);

    if (percent == _lastReportedPercent && safeSent < safeTotal) {
      return;
    }
    _lastReportedPercent = percent;

    final int nowMs = _partStopwatch.elapsedMilliseconds;
    final double averageSpeed = nowMs > 0 ? (safeSent * 1000.0) / nowMs : 0.0;

    final int deltaMs = nowMs - _lastSpeedTimeMs;
    if (deltaMs >= 50 || safeSent == safeTotal) {
      final int deltaBytes = safeSent - _lastSpeedBytes;
      if (deltaMs > 0 && deltaBytes >= 0) {
        _lastInstantSpeed = (deltaBytes * 1000.0) / deltaMs;
      } else {
        _lastInstantSpeed = averageSpeed;
      }
      _lastSpeedBytes = safeSent;
      _lastSpeedTimeMs = nowMs;
    }

    final DfuProgress progress = DfuProgress(
      percent: percent,
      fraction: fraction,
      speedBytesPerSecond: _lastInstantSpeed,
      averageSpeedBytesPerSecond: averageSpeed,
      currentPart: _currentPart,
      totalParts: _totalParts,
      bytesSent: safeSent,
      totalBytes: safeTotal,
    );

    if (!_eventController.isClosed) {
      _eventController.add(
        DfuProgressChangedEvent(
          deviceAddress: config.deviceAddress,
          progress: progress,
        ),
      );
    }

    _notifyListener(
      (DfuProgressListener listener) => listener.onProgressChanged(
        config.deviceAddress,
        progress.percent,
        progress.speedBytesPerSecond,
        progress.averageSpeedBytesPerSecond,
        progress.currentPart,
        progress.totalParts,
      ),
    );
  }

  void _transitionState(DfuState nextState) {
    _currentState = nextState;
    if (!_eventController.isClosed) {
      _eventController.add(
        DfuStateChangedEvent(
          deviceAddress: config.deviceAddress,
          state: nextState,
        ),
      );
    }

    switch (nextState) {
      case DfuState.connecting:
        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onDeviceConnecting(config.deviceAddress),
        );
      case DfuState.starting:
        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onDfuProcessStarting(config.deviceAddress),
        );
      case DfuState.enablingDfuMode:
        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onEnablingDfuMode(config.deviceAddress),
        );
      case DfuState.uploading:
        break;
      case DfuState.validating:
        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onFirmwareValidating(config.deviceAddress),
        );
      case DfuState.disconnecting:
        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onDeviceDisconnecting(config.deviceAddress),
        );
      case DfuState.completed:
        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onDfuCompleted(config.deviceAddress),
        );
      case DfuState.aborted:
        _notifyListener(
          (DfuProgressListener listener) =>
              listener.onDfuAborted(config.deviceAddress),
        );
      case DfuState.failed:
        break;
    }
  }

  void _notifyDfuProcessStarted() {
    _notifyListener(
      (DfuProgressListener listener) =>
          listener.onDfuProcessStarted(config.deviceAddress),
    );
  }

  void _finishCompleted() {
    if (_isFinished) {
      return;
    }
    _isFinished = true;
    _transitionState(DfuState.completed);
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete(
        DfuResult.completed(
          deviceAddress: config.deviceAddress,
          elapsed: _sessionStopwatch.elapsed,
        ),
      );
    }
  }

  void _finishAborted() {
    if (_isFinished) {
      return;
    }
    _isFinished = true;
    _transitionState(DfuState.aborted);
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete(
        DfuResult.aborted(
          deviceAddress: config.deviceAddress,
          elapsed: _sessionStopwatch.elapsed,
        ),
      );
    }
  }

  void _finishWithError(DfuError error) {
    if (_isFinished) {
      return;
    }
    _isFinished = true;
    _log(DfuLogLevel.error, error.toString());
    _transitionState(DfuState.failed);
    if (!_eventController.isClosed) {
      _eventController.add(
        DfuErrorEvent(
          deviceAddress: config.deviceAddress,
          error: error,
        ),
      );
    }
    _notifyListener(
      (DfuProgressListener listener) =>
          listener.onError(config.deviceAddress, error),
    );
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete(
        DfuResult.failed(
          deviceAddress: config.deviceAddress,
          elapsed: _sessionStopwatch.elapsed,
          error: error,
        ),
      );
    }
  }

  Future<void> _bestEffortDisconnect(String deviceId) async {
    try {
      await config.bleTransport.disconnect(deviceId);
    } catch (_) {
      // Ignore cleanup disconnect errors.
    }
  }

  void _log(DfuLogLevel level, String message) {
    if (!_eventController.isClosed) {
      _eventController.add(DfuLogEvent(level: level, message: message));
    }
    final DfuLogListener? listener = config.logListener;
    if (listener != null) {
      try {
        listener.onLog(level, message);
      } catch (_) {
        // Never allow user log listener exceptions to disrupt DFU execution.
      }
    }
  }

  void _notifyListener(void Function(DfuProgressListener listener) invoke) {
    final DfuProgressListener? listener = config.progressListener;
    if (listener == null) {
      return;
    }
    try {
      invoke(listener);
    } catch (_) {
      // Never allow user progress listener exceptions to disrupt DFU execution.
    }
  }
}

enum _DetectedProtocol {
  legacy,
  secure,
}
