import 'dart:async';
import 'dart:typed_data';

import 'package:ble_peripheral_plus/ble_peripheral_plus.dart' as peripheral;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

class BleService {
  static const characteristicUuid = '0000a001-0000-1000-8000-00805f9b34fb';

  Future<void> requestPermissions(List<Permission> required) async {
    // Location is needed for BLE scanning on Android 11 and lower, but is not
    // enforced because it is not declared on newer Android versions.
    final statuses = await [
      ...required,
      Permission.locationWhenInUse,
    ].request();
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
  }

  Future<void> advertise(String serviceUuid) async {
    await requestPermissions([
      Permission.bluetoothConnect,
      Permission.bluetoothAdvertise,
    ]);
    await peripheral.BlePeripheral.initialize();
    if (!await peripheral.BlePeripheral.isSupported()) {
      throw Exception('This device does not support BLE peripheral mode.');
    }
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
      requireBonding: false,
    );
    await advertisingStarted.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw Exception('BLE advertising did not start.'),
    );
  }

  Future<void> stopAdvertising() => peripheral.BlePeripheral.stopAdvertising();

  Future<String> scan(String serviceUuid) async {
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
    final target = Guid(serviceUuid);
    final found = <String>{};
    final seen = <String>[];
    final subscription = FlutterBluePlus.onScanResults.listen((results) {
      for (final result in results) {
        final name = result.advertisementData.advName.isNotEmpty
            ? result.advertisementData.advName
            : result.device.platformName;
        final advertisedServices = result.advertisementData.serviceUuids;
        final matchesService = advertisedServices.any(
          (service) => service == target,
        );
        if (seen.length < 5) {
          final entry = '$name (${result.device.remoteId.str})';
          if (!seen.contains(entry)) seen.add(entry);
        }
        if (matchesService) {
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
    }
    if (found.isEmpty) {
      final details = seen.isEmpty
          ? 'No BLE devices were visible.'
          : seen.join('; ');
      throw Exception('No teacher BLE signal found. Nearby devices: $details');
    }
    return serviceUuid;
  }
}
