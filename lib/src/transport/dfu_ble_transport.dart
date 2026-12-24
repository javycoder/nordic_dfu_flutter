import 'dart:typed_data';

/// Connection lifecycle states reported by a [DfuBleTransport].
enum DfuConnectionStatus {
  /// Connection attempt is in progress.
  connecting,

  /// Peripheral is connected and ready for GATT operations.
  connected,

  /// Disconnection is in progress.
  disconnecting,

  /// Peripheral is disconnected.
  disconnected,
}

/// Connection state update emitted on [DfuBleTransport.connectionStates].
class DfuConnectionState {
  /// Creates a [DfuConnectionState].
  const DfuConnectionState({
    required this.deviceId,
    required this.status,
  });

  /// Platform-specific BLE device identifier or MAC address.
  final String deviceId;

  /// Current connection status for [deviceId].
  final DfuConnectionStatus status;

  @override
  String toString() {
    return 'DfuConnectionState(deviceId: $deviceId, status: ${status.name})';
  }
}

/// A BLE advertisement discovered while scanning for a DFU bootloader.
class DfuScanResult {
  /// Creates a [DfuScanResult].
  const DfuScanResult({
    required this.deviceId,
    required this.rssi,
    this.name,
    this.serviceUuids = const <String>[],
    this.manufacturerData = const <int, Uint8List>{},
  });

  /// Platform-specific BLE device identifier or MAC address.
  final String deviceId;

  /// Signal strength in dBm (for example `-55`).
  final int rssi;

  /// Advertised local name, if present.
  final String? name;

  /// Advertised GATT service UUID strings.
  final List<String> serviceUuids;

  /// Optional manufacturer-specific advertisement payloads keyed by company ID.
  final Map<int, Uint8List> manufacturerData;

  @override
  String toString() {
    return 'DfuScanResult(deviceId: $deviceId, name: $name, '
        'rssi: $rssi, services: $serviceUuids)';
  }
}

/// Capability flags of a discovered BLE GATT characteristic.
class DfuCharacteristicProperties {
  /// Creates a [DfuCharacteristicProperties] descriptor.
  const DfuCharacteristicProperties({
    this.read = false,
    this.write = false,
    this.writeWithoutResponse = false,
    this.notify = false,
    this.indicate = false,
  });

  /// Whether the characteristic supports GATT read.
  final bool read;

  /// Whether the characteristic supports GATT write with response.
  final bool write;

  /// Whether the characteristic supports GATT write without response.
  final bool writeWithoutResponse;

  /// Whether the characteristic supports GATT notifications.
  final bool notify;

  /// Whether the characteristic supports GATT indications.
  final bool indicate;
}

/// Metadata for a discovered BLE GATT characteristic.
class DfuGattCharacteristic {
  /// Creates a [DfuGattCharacteristic].
  const DfuGattCharacteristic({
    required this.uuid,
    this.properties = const DfuCharacteristicProperties(),
  });

  /// Characteristic UUID string (16-bit or 128-bit, case-insensitive).
  final String uuid;

  /// Supported GATT properties of this characteristic.
  final DfuCharacteristicProperties properties;
}

/// Metadata for a discovered BLE GATT service and its characteristics.
class DfuGattService {
  /// Creates a [DfuGattService].
  const DfuGattService({
    required this.uuid,
    required this.characteristics,
  });

  /// Service UUID string (16-bit or 128-bit, case-insensitive).
  final String uuid;

  /// Characteristics discovered under this service.
  final List<DfuGattCharacteristic> characteristics;
}

/// Notification or indication payload received from a GATT characteristic.
class DfuCharacteristicValue {
  /// Creates a [DfuCharacteristicValue].
  const DfuCharacteristicValue({
    required this.deviceId,
    required this.serviceUuid,
    required this.characteristicUuid,
    required this.value,
  });

  /// Source peripheral identifier.
  final String deviceId;

  /// Service UUID containing the characteristic.
  final String serviceUuid;

  /// Characteristic UUID that emitted [value].
  final String characteristicUuid;

  /// Raw bytes received in the notification or indication.
  final Uint8List value;
}

/// Pluggable BLE transport abstraction required by `nordic_dfu_flutter`.
///
/// Implement this interface to adapt any Flutter or Dart BLE plugin
/// (for example `flutter_blue_plus`, `flutter_reactive_ble`, or a custom
/// platform plugin on Android, iOS, HarmonyOS, or desktop).
abstract class DfuBleTransport {
  /// Broadcast stream of BLE scan results while scanning is active.
  Stream<DfuScanResult> get scanResults;

  /// Broadcast stream of peripheral connection state changes.
  Stream<DfuConnectionState> get connectionStates;

  /// Broadcast stream of incoming GATT characteristic notifications/indications.
  Stream<DfuCharacteristicValue> get characteristicValues;

  /// Starts BLE scanning.
  ///
  /// When [serviceUuids] is `null` or empty, scan without service filters so
  /// peripherals advertising only by name (such as `DfuTarg`) can be detected.
  Future<void> startScan({List<String>? serviceUuids});

  /// Stops an active BLE scan.
  Future<void> stopScan();

  /// Connects to the peripheral identified by [deviceId].
  Future<void> connect(String deviceId, {Duration? timeout});

  /// Disconnects from the peripheral identified by [deviceId].
  Future<void> disconnect(String deviceId);

  /// Discovers all GATT services and characteristics on [deviceId].
  Future<List<DfuGattService>> discoverServices(String deviceId);

  /// Reads the current value of a GATT characteristic.
  Future<Uint8List> readCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  );

  /// Writes [value] to a GATT characteristic.
  ///
  /// Set [withResponse] to `true` for Control Point / Buttonless writes and
  /// `false` for high-throughput DFU Packet writes.
  Future<void> writeCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value, {
    required bool withResponse,
  });

  /// Enables or disables notifications/indications on a GATT characteristic.
  ///
  /// Implementations must write the CCCD appropriately for either Notify or
  /// Indicate characteristics (Buttonless Secure DFU uses Indications).
  Future<void> setNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required bool enable,
  });

  /// Requests an ATT MTU update on [deviceId] and returns the negotiated MTU,
  /// or `null` if MTU negotiation is unsupported on the current platform.
  Future<int?> requestMtu(String deviceId, int mtu);
}
