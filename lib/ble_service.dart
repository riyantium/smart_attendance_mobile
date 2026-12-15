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

  bool get isScanning => _scanning;
  bool get isAdvertising => _advertising;

  Future<void> requestPermissions(List<Permission> required) async {
    // Location is needed for BLE scanning on Android 11 and lower, but is not
    // enforced because it is not declared on newer Android versions.
    final requested = <Permission>{...required};
    // Android 11 and below require location for BLE scans. permission_handler
    // safely reports this as unavailable on newer Android versions.
    requested.add(Permission.locationWhenInUse);
    final statuses = await requested.toList().request();
    final denied = statuses.entries
        .where(
          (entry) => required.contains(entry.key) && !entry.value.isGranted,
        )
        .map((entry) => entry.key.toString())
        .join(', ');
    if (denied.isNotEmpty) {
      throw Exception(
        'Bluetooth permissions are missing: $denied. '
        'Allow Nearby devices in Android Settings.',
      );
    }
    log.add('permissions granted');
  }

  Future<void> advertise(String serviceUuid, {String? sessionId}) async {
    if (_advertising) await stopAdvertising();
    await requestPermissions([
      Permission.bluetoothConnect,
      Permission.bluetoothAdvertise,
    ]);
    await peripheral.BlePeripheral.initialize();
    if (!await peripheral.BlePeripheral.isSupported()) {
      throw Exception('This device does not support BLE peripheral mode.');
    }
    final localName = sessionId == null
        ? 'SmartAttendance'
        : BleProtocol.advertisingName(sessionId);
    await peripheral.BlePeripheral.stopAdvertising();
    await peripheral.BlePeripheral.clearServices();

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
    );
    await peripheral.BlePeripheral.startAdvertising(
      services: [serviceUuid],
      localName: localName,
      requireBonding: false,
    );
    await advertisingStarted.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw Exception('BLE advertising did not start.'),
    );
    _advertising = true;
    log.add('advertising active ($localName)');
  }

  Future<void> stopAdvertising() async {
    await peripheral.BlePeripheral.stopAdvertising();
    _advertising = false;
    log.add('advertising stopped');
  }

  Future<String> scan(String serviceUuid, {String? expectedName}) async {
    if (_scanning) throw StateError('A BLE scan is already running.');
    _scanning = true;
    await requestPermissions([
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ]);
    if (!await FlutterBluePlus.isSupported) {
      throw Exception('This device does not support Bluetooth LE.');
    }
    await FlutterBluePlus.adapterState
        .where((value) => value == BluetoothAdapterState.on)
        .first
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw Exception('Turn Bluetooth on and try again.'),
        );
    final found = <String>{};
    final seen = <String>[];
    final subscription = FlutterBluePlus.onScanResults.listen((results) {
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
          final entry = '$name (${result.device.remoteId.str})';
          if (!seen.contains(entry)) seen.add(entry);
        }
        log.add('scan ${BleProtocol.redactIdentifier(result.device.remoteId.str)} '
            'name=$name rssi=${result.rssi} services=${advertisedServices.length}');
        if (matches) {
          found.add(result.device.remoteId.str);
        }
      }
    });
    try {
      // Scan broadly instead of relying on Android's hardware UUID filter;
      // several devices do not expose custom service UUIDs consistently.
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 15));
      await FlutterBluePlus.isScanning.where((value) => value == false).first;
    } finally {
      await subscription.cancel();
      await FlutterBluePlus.stopScan();
      _scanning = false;
    }
    if (found.isEmpty) {
      final details = seen.isEmpty
          ? 'No BLE devices were visible.'
          : seen.join('; ');
      throw Exception('No teacher BLE signal found. Nearby devices: $details');
    }
    return serviceUuid;
  }

  Future<void> dispose() async {
    if (_scanning) await FlutterBluePlus.stopScan();
    if (_advertising) await stopAdvertising();
    log.dispose();
  }
}
