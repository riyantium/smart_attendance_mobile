import 'dart:async';
import 'dart:typed_data';

import 'package:ble_peripheral_plus/ble_peripheral_plus.dart' as peripheral;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'ble_protocol.dart';
import 'diagnostics.dart';
import 'secure_gatt.dart';

class BleService {
  static const characteristicUuid = '0000a001-0000-1000-8000-00805f9b34fb';
  static const gattChallengeCharacteristicUuid = '0000a003-0000-1000-8000-00805f9b34fb';
  static const gattResponseCharacteristicUuid = '0000a004-0000-1000-8000-00805f9b34fb';

  BleService({DiagnosticLog? log}) : log = log ?? DiagnosticLog();

  final DiagnosticLog log;
  bool _scanning = false;
  bool _advertising = false;
  bool _scanCancellationRequested = false;
  int _scanGeneration = 0;

  String? lastError;
  String? lastMatchedDeviceId;
  String? lastMatchedServiceUuid;
  int? lastMatchedRssi;
  BluetoothDevice? _lastMatchedDevice;
  final Map<String, List<int>> _gattFrames = {};

  bool get isScanning => _scanning || FlutterBluePlus.isScanningNow;
  bool get isAdvertising => _advertising;

  Future<Map<Permission, PermissionStatus>> permissionStatus() async => {
    Permission.bluetoothScan: await Permission.bluetoothScan.status,
    Permission.bluetoothConnect: await Permission.bluetoothConnect.status,
    Permission.bluetoothAdvertise: await Permission.bluetoothAdvertise.status,
    Permission.locationWhenInUse: await Permission.locationWhenInUse.status,
  };

  Future<void> requestPermissions(List<Permission> required) async {
    final requested = <Permission>{...required, Permission.locationWhenInUse};
    final statuses = await requested.toList().request().timeout(
      const Duration(seconds: 15),
      onTimeout: () =>
          throw TimeoutException('Bluetooth permission request timed out.'),
    );
    final denied = statuses.entries
        .where(
          (entry) => required.contains(entry.key) && !entry.value.isGranted,
        )
        .map((entry) => entry.key.toString())
        .join(', ');
    if (denied.isNotEmpty) {
      throw Exception(
        'Bluetooth permissions are missing: $denied. Allow Nearby devices in Android Settings.',
      );
    }
    log.add('permissions granted');
  }

  Future<void> advertise(String serviceUuid, {String? sessionId,
      Future<String> Function(Uint8List challenge)? signChallenge}) async {
    if (_advertising) await stopAdvertising();
    final localName = sessionId == null
        ? BleProtocol.defaultAdvertisingName
        : BleProtocol.advertisingName(sessionId);
    BleProtocol.validateAdvertisement(
      serviceUuid: serviceUuid,
      name: localName,
    );

    try {
      await requestPermissions([
        Permission.bluetoothConnect,
        Permission.bluetoothAdvertise,
      ]);
      await peripheral.BlePeripheral.initialize().timeout(
        const Duration(seconds: 10),
        onTimeout: () =>
            throw TimeoutException('BLE peripheral initialization timed out.'),
      );
      final supported = await peripheral.BlePeripheral.isSupported().timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw TimeoutException(
          'BLE peripheral capability check timed out.',
        ),
      );
      if (!supported) {
        throw Exception('This device does not support BLE peripheral mode.');
      }

      await peripheral.BlePeripheral.stopAdvertising().timeout(
        const Duration(seconds: 5),
      );
      await peripheral.BlePeripheral.clearServices().timeout(
        const Duration(seconds: 5),
      );
      final advertisingStarted = Completer<void>();
      peripheral.BlePeripheral.setAdvertisingStatusUpdateCallback((on, error) {
        if (advertisingStarted.isCompleted) return;
        if (error != null) {
          advertisingStarted.completeError(
            Exception('Advertising failed: $error'),
          );
        } else if (on) {
          advertisingStarted.complete();
        }
      });

      final characteristics = <peripheral.BleCharacteristic>[
        peripheral.BleCharacteristic(
          uuid: characteristicUuid,
          properties: [peripheral.CharacteristicProperties.read.index],
          permissions: [peripheral.AttributePermissions.readable.index],
          descriptors: null,
          value: Uint8List.fromList('attendance'.codeUnits),
        ),
      ];
      if (signChallenge != null) {
        characteristics.addAll([
          peripheral.BleCharacteristic(
            uuid: gattChallengeCharacteristicUuid,
            properties: [
              peripheral.CharacteristicProperties.write.index,
              peripheral.CharacteristicProperties.writeWithoutResponse.index,
            ],
            permissions: [peripheral.AttributePermissions.writeable.index],
            descriptors: null,
          ),
          peripheral.BleCharacteristic(
            uuid: gattResponseCharacteristicUuid,
            properties: [
              peripheral.CharacteristicProperties.read.index,
              peripheral.CharacteristicProperties.notify.index,
            ],
            permissions: [peripheral.AttributePermissions.readable.index],
            descriptors: null,
            value: Uint8List(0),
          ),
        ]);
        peripheral.BlePeripheral.setWriteRequestCallback((deviceId, characteristicId, offset, value) {
          if (characteristicId != gattChallengeCharacteristicUuid || value == null || offset != 0) {
            return peripheral.WriteRequestResult(value: value, offset: offset, status: 0);
          }
          final frame = GattFrames.accept(_gattFrames, deviceId, value);
          if (frame == null) return peripheral.WriteRequestResult(value: value, offset: offset, status: 0);
          unawaited(() async {
            try {
              final signature = await signChallenge(frame);
              final response = GattFrames.encode(Uint8List.fromList(signature.codeUnits));
              for (final chunk in response) {
                await peripheral.BlePeripheral.updateCharacteristic(
                  characteristicId: gattResponseCharacteristicUuid,
                  value: chunk,
                  deviceId: deviceId,
                );
              }
            } catch (error) {
              log.add('secure GATT response failed: $error');
            }
          }());
          return peripheral.WriteRequestResult(value: value, offset: offset, status: 0);
        });
      }
      await peripheral.BlePeripheral.addService(
        peripheral.BleService(
          uuid: serviceUuid,
          primary: true,
          characteristics: characteristics,
        ),
      ).timeout(const Duration(seconds: 10));
      await peripheral.BlePeripheral.startAdvertising(
        services: [serviceUuid],
        localName: localName,
        requireBonding: false,
      ).timeout(const Duration(seconds: 10));
      await advertisingStarted.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            throw TimeoutException('BLE advertising did not start.'),
      );
      _advertising = true;
      lastError = null;
      log.add('advertising active ($localName)');
    } catch (error, stack) {
      lastError = error.toString();
      log.add('advertising failed: $error');
      log.add(stack.toString().split('\n').first);
      _advertising = false;
      await _cleanupAdvertisingAfterFailure();
      rethrow;
    }
  }

  Future<void> _cleanupAdvertisingAfterFailure() async {
    try {
      await peripheral.BlePeripheral.stopAdvertising().timeout(
        const Duration(seconds: 5),
      );
    } catch (error) {
      log.add('advertising stop cleanup failed: $error');
    }
    try {
      await peripheral.BlePeripheral.clearServices().timeout(
        const Duration(seconds: 5),
      );
    } catch (error) {
      log.add('advertising service cleanup failed: $error');
    }
  }

  Future<void> stopAdvertising() async {
    try {
      await peripheral.BlePeripheral.stopAdvertising().timeout(
        const Duration(seconds: 5),
      );
      await peripheral.BlePeripheral.clearServices().timeout(
        const Duration(seconds: 5),
      );
      log.add('advertising stopped');
    } catch (error, stack) {
      lastError = error.toString();
      log.add('advertising stop failed: $error');
      log.add(stack.toString().split('\n').first);
      rethrow;
    } finally {
      _advertising = false;
    }
  }

  Future<String> scan(String serviceUuid, {String? expectedName}) async {
    if (_scanning || FlutterBluePlus.isScanningNow) {
      throw StateError('A BLE scan is already running.');
    }
    final operation = ++_scanGeneration;
    _scanning = true;
    _scanCancellationRequested = false;
    StreamSubscription<List<ScanResult>>? subscription;
    final found = <String>{};
    final seen = <String>[];
    try {
      await requestPermissions([
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
      ]);
      final supported = await FlutterBluePlus.isSupported.timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            throw TimeoutException('BLE hardware check timed out.'),
      );
      if (!supported) {
        throw Exception('This device does not support Bluetooth LE.');
      }
      await FlutterBluePlus.adapterState
          .where((value) => value == BluetoothAdapterState.on)
          .first
          .timeout(
            const Duration(seconds: 10),
            onTimeout: () =>
                throw TimeoutException('Turn Bluetooth on and try again.'),
          );
      subscription = FlutterBluePlus.onScanResults.listen((results) {
        if (!_scanning || operation != _scanGeneration) return;
        for (final result in results) {
          final name = result.advertisementData.advName.isNotEmpty
              ? result.advertisementData.advName
              : result.device.platformName;
          final advertisedServices = result.advertisementData.serviceUuids;
          final matches = BleProtocol.matches(
            expectedServiceUuid: serviceUuid,
            advertisedServiceUuids: advertisedServices.map((e) => e.str),
            advertisedName: name,
            expectedName: expectedName,
          );
          if (seen.length < 5) {
            final entry =
                '$name (${BleProtocol.redactIdentifier(result.device.remoteId.str)})';
            if (!seen.contains(entry)) seen.add(entry);
          }
          log.add(
            'scan ${BleProtocol.redactIdentifier(result.device.remoteId.str)} '
            'name=$name rssi=${result.rssi} services=${advertisedServices.length}',
          );
          if (matches) {
            found.add(result.device.remoteId.str);
            _lastMatchedDevice = result.device;
            lastMatchedDeviceId = BleProtocol.redactIdentifier(
              result.device.remoteId.str,
            );
            lastMatchedServiceUuid = serviceUuid;
            lastMatchedRssi = result.rssi;
          }
        }
      });
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 15));
      await FlutterBluePlus.isScanning
          .where((value) => !value)
          .first
          .timeout(
            const Duration(seconds: 20),
            onTimeout: () {
              throw TimeoutException(
                'BLE scan did not stop within the timeout.',
              );
            },
          );
      if (_scanCancellationRequested) throw StateError('BLE scan cancelled.');
      if (found.isEmpty) {
        final details = seen.isEmpty
            ? 'No BLE devices were visible.'
            : seen.join('; ');
        throw Exception(
          'No matching BLE signal found. Nearby devices: $details',
        );
      }
      lastError = null;
      log.add('scan matched ${found.length} device(s)');
      return serviceUuid;
    } catch (error, stack) {
      lastError = error.toString();
      log.add('scan failed: $error');
      log.add(stack.toString().split('\n').first);
      rethrow;
    } finally {
      _scanning = false;
      try {
        await subscription?.cancel();
      } catch (error) {
        log.add('scan subscription cleanup failed: $error');
      }
      try {
        if (FlutterBluePlus.isScanningNow) await FlutterBluePlus.stopScan();
      } catch (error) {
        log.add('scan stop cleanup failed: $error');
      }
      log.add('scan lifecycle ended');
    }
  }

  /// Connects to the matched session beacon, sends the server-issued challenge
  /// over the secure characteristic, and returns the faculty signature. This
  /// is intentionally separate from [scan], which remains discovery-only.
  Future<String> secureGattExchange({
    required String serviceUuid,
    required String challenge,
  }) async {
    await scan(serviceUuid);
    final device = _lastMatchedDevice;
    if (device == null) throw StateError('No secure GATT beacon was matched.');
    StreamSubscription<List<int>>? subscription;
    try {
      await device.connect(timeout: const Duration(seconds: 10), license: License.nonprofit);
      final services = await device.discoverServices(timeout: 10);
      final service = services.firstWhere((item) => item.uuid.str.toLowerCase() == serviceUuid.toLowerCase());
      final challengeCharacteristic = service.characteristics.firstWhere(
        (item) => item.uuid.str.toLowerCase() == gattChallengeCharacteristicUuid,
      );
      final responseCharacteristic = service.characteristics.firstWhere(
        (item) => item.uuid.str.toLowerCase() == gattResponseCharacteristicUuid,
      );
      final complete = Completer<String>();
      subscription = responseCharacteristic.onValueReceived.listen((value) {
        final frame = GattFrames.accept(_gattFrames, device.remoteId.str, Uint8List.fromList(value));
        if (frame != null && !complete.isCompleted) complete.complete(String.fromCharCodes(frame));
      });
      await responseCharacteristic.setNotifyValue(true);
      for (final frame in GattFrames.encode(SecureGatt.challengeBytes(challenge))) {
        await challengeCharacteristic.write(frame, timeout: 10);
      }
      final signature = await complete.future.timeout(const Duration(seconds: 10));
      return signature;
    } finally {
      await subscription?.cancel();
      try {
        await device.disconnect(timeout: 5);
      } catch (error) {
        log.add('secure GATT disconnect failed: $error');
      }
    }
  }

  Future<void> stopScanning() async {
    if (!_scanning && !FlutterBluePlus.isScanningNow) return;
    _scanCancellationRequested = true;
    try {
      await FlutterBluePlus.stopScan().timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw TimeoutException('Stopping BLE scan timed out.'),
      );
      log.add('scan stop requested');
    } catch (error, stack) {
      lastError = error.toString();
      log.add('scan stop failed: $error');
      log.add(stack.toString().split('\n').first);
      rethrow;
    }
  }

  Future<void> dispose() async {
    try {
      await stopScanning();
    } catch (_) {}
    try {
      if (_advertising) await stopAdvertising();
    } catch (_) {}
    log.dispose();
  }
}

/// Small application framing layer. It avoids relying on a negotiated MTU and
/// makes partial Android write callbacks harmless. Header: SA, version, total,
/// index. Payload chunks are <=18 bytes for the default 23-byte ATT MTU.
class GattFrames {
  static const _header = 5;
  static List<Uint8List> encode(Uint8List payload) {
    const size = 18;
    final total = (payload.length / size).ceil();
    if (total == 0 || total > 255) throw ArgumentError('GATT payload too large');
    return List.generate(total, (index) {
      final start = index * size;
      final end = (start + size).clamp(0, payload.length);
      return Uint8List.fromList([0x53, 0x41, 1, total, index, ...payload.sublist(start, end)]);
    });
  }

  static Uint8List? accept(Map<String, List<int>> buffers, String deviceId, Uint8List frame) {
    if (frame.length < _header || frame[0] != 0x53 || frame[1] != 0x41 || frame[2] != 1) return null;
    final total = frame[3];
    final index = frame[4];
    if (total == 0 || index >= total) return null;
    final key = '$deviceId:$total';
    final buffer = buffers.putIfAbsent(key, () => <int>[]);
    buffer.addAll(frame.sublist(_header));
    if (index + 1 != total) return null;
    buffers.remove(key);
    return Uint8List.fromList(buffer);
  }
}
