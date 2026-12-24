/// Categories of errors that can terminate a Nordic DFU session.
enum DfuErrorType {
  /// The supplied firmware archive or binary is missing required contents or invalid.
  invalidFirmware,

  /// Extracting the ZIP firmware distribution package failed.
  archiveExtractionFailed,

  /// The firmware file path does not exist or cannot be read.
  fileNotFound,

  /// Establishing a BLE connection failed.
  bleConnectionFailed,

  /// The BLE peripheral disconnected unexpectedly during transfer.
  bleDisconnected,

  /// A BLE GATT operation (service discovery, read, write, notify) failed.
  bleOperationFailed,

  /// Neither Legacy DFU nor Secure DFU service was discovered on the peripheral.
  serviceNotFound,

  /// A required DFU GATT characteristic is missing from the discovered service.
  characteristicNotFound,

  /// The peripheral does not support the requested DFU operation or mode.
  deviceNotSupported,

  /// The peripheral could not be found in bootloader mode after switching.
  bootloaderNotFound,

  /// A BLE operation or protocol response timed out.
  timeout,

  /// The peripheral reported a CRC checksum mismatch.
  crcMismatch,

  /// The peripheral reported a different received byte count than expected.
  bytesCountMismatch,

  /// The peripheral returned a Legacy DFU (`0x1530`) remote error status.
  remoteLegacyError,

  /// The peripheral returned a Secure DFU (`0xFE59`) remote result error.
  remoteSecureError,

  /// The peripheral returned a Secure DFU extended error (`0x0B` + extended code).
  remoteSecureExtendedError,

  /// The peripheral returned a Buttonless DFU remote error status.
  remoteButtonlessError,

  /// Another DFU session is already running concurrently.
  sessionAlreadyRunning,

  /// The DFU session was aborted by the caller.
  aborted,

  /// An unexpected error occurred.
  unknown,
}

/// Structured exception describing a DFU failure.
class DfuError implements Exception {
  /// Creates a [DfuError].
  const DfuError({
    required this.type,
    required this.message,
    this.code = 0,
    this.cause,
  });

  /// Creates a [DfuError] from a Legacy DFU remote status code.
  factory DfuError.remoteLegacy(int statusCode, {String? operation}) {
    final String description = _describeLegacyStatus(statusCode);
    final String prefix =
        operation == null ? 'Legacy DFU error' : 'Legacy DFU $operation failed';
    return DfuError(
      type: DfuErrorType.remoteLegacyError,
      code: statusCode,
      message: '$prefix: $description (0x${_hexByte(statusCode)})',
    );
  }

  /// Creates a [DfuError] from a Secure DFU remote result code.
  factory DfuError.remoteSecure(int statusCode, {String? operation}) {
    final String description = _describeSecureStatus(statusCode);
    final String prefix =
        operation == null ? 'Secure DFU error' : 'Secure DFU $operation failed';
    return DfuError(
      type: DfuErrorType.remoteSecureError,
      code: statusCode,
      message: '$prefix: $description (0x${_hexByte(statusCode)})',
    );
  }

  /// Creates a [DfuError] from a Secure DFU extended error code.
  factory DfuError.remoteSecureExtended(int extendedCode, {String? operation}) {
    final String description = _describeSecureExtendedStatus(extendedCode);
    final String prefix = operation == null
        ? 'Secure DFU extended error'
        : 'Secure DFU $operation failed';
    return DfuError(
      type: DfuErrorType.remoteSecureExtendedError,
      code: extendedCode,
      message: '$prefix: $description (0x${_hexByte(extendedCode)})',
    );
  }

  /// Creates a [DfuError] from a Secure DFU Buttonless remote status code.
  factory DfuError.remoteButtonless(int statusCode, {String? operation}) {
    final String description = _describeButtonlessStatus(statusCode);
    final String prefix = operation == null
        ? 'Buttonless DFU error'
        : 'Buttonless DFU $operation failed';
    return DfuError(
      type: DfuErrorType.remoteButtonlessError,
      code: statusCode,
      message: '$prefix: $description (0x${_hexByte(statusCode)})',
    );
  }

  /// High-level error classification.
  final DfuErrorType type;

  /// Protocol status code or error code (0 if not applicable).
  final int code;

  /// Human-readable diagnostic message.
  final String message;

  /// Optional underlying exception or error object.
  final Object? cause;

  @override
  String toString() {
    return 'DfuError(type: ${type.name}, code: $code, message: $message)';
  }

  static String _hexByte(int value) {
    return (value & 0xFF).toRadixString(16).toUpperCase().padLeft(2, '0');
  }

  static String _describeLegacyStatus(int statusCode) {
    switch (statusCode) {
      case 0x01:
        return 'Success';
      case 0x02:
        return 'Invalid state';
      case 0x03:
        return 'Not supported';
      case 0x04:
        return 'Data size exceeds limit';
      case 0x05:
        return 'CRC error';
      case 0x06:
        return 'Operation failed';
      default:
        return 'Unknown status';
    }
  }

  static String _describeSecureStatus(int statusCode) {
    switch (statusCode) {
      case 0x00:
        return 'Invalid code';
      case 0x01:
        return 'Success';
      case 0x02:
        return 'Op code not supported';
      case 0x03:
        return 'Invalid parameter';
      case 0x04:
        return 'Insufficient resources';
      case 0x05:
        return 'Invalid object';
      case 0x07:
        return 'Unsupported type';
      case 0x08:
        return 'Operation not permitted';
      case 0x0A:
        return 'Operation failed';
      case 0x0B:
        return 'Extended error';
      default:
        return 'Unknown status';
    }
  }

  static String _describeSecureExtendedStatus(int extendedCode) {
    switch (extendedCode) {
      case 0x00:
        return 'No error';
      case 0x01:
        return 'Wrong command format';
      case 0x02:
        return 'Unknown command';
      case 0x03:
        return 'Init command invalid';
      case 0x04:
        return 'Firmware version failure';
      case 0x05:
        return 'Hardware version failure';
      case 0x06:
        return 'SoftDevice version failure';
      case 0x07:
        return 'Signature missing';
      case 0x08:
        return 'Wrong hash type';
      case 0x09:
        return 'Hash failed';
      case 0x0A:
        return 'Wrong signature type';
      case 0x0B:
        return 'Verification failed';
      case 0x0C:
        return 'Insufficient space';
      default:
        return 'Unknown extended error';
    }
  }

  static String _describeButtonlessStatus(int statusCode) {
    switch (statusCode) {
      case 0x01:
        return 'Success';
      case 0x02:
        return 'Op code not supported';
      case 0x04:
        return 'Operation failed';
      case 0x05:
        return 'Invalid advertisement name';
      case 0x06:
        return 'Busy';
      case 0x07:
        return 'Not bonded';
      default:
        return 'Unknown status';
    }
  }
}
