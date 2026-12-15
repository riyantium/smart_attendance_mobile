import 'dart:async';
import 'dart:typed_data';

import 'package:ble_peripheral_plus/ble_peripheral_plus.dart' as peripheral;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'ble_protocol.dart';
import 'diagnostics.dart';

class BleService {
  static const characteristicUuid = '0000a001-0000-1000-8000-00805f9b34fb';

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

  Future<void> advertise(String serviceUuid, {String? sessionId}) async {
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

      await peripheral.BlePeripheral.addService(
        peripheral.BleService(
          uuid: serviceUuid,
          primary: true,
          characteristics: [
            peripheral.BleCharacteristic(
              uuid: characteristicUuid,
              properties: [peripheral.CharacteristicProperties.read.index],
              permissions: [peripheral.AttributePermissions.readable.index],
              descriptors: null,
              value: Uint8List.fromList('attendance'.codeUnits),
            ),
          ],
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
