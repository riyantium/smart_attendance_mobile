import 'dart:typed_data';

import 'package:ble_peripheral_plus/ble_peripheral_plus.dart' as peripheral;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

class BleService {
  static const characteristicUuid = '0000a001-0000-1000-8000-00805f9b34fb';

  Future<void> requestPermissions() async {
    await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.bluetoothAdvertise,
    ].request();
  }

  Future<void> advertise(String serviceUuid) async {
    await requestPermissions();
    await peripheral.BlePeripheral.initialize();
    if (!await peripheral.BlePeripheral.isSupported()) {
      throw Exception('This device does not support BLE peripheral mode.');
    }
    await peripheral.BlePeripheral.clearServices();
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
      localName: 'ATTEND',
      requireBonding: false,
    );
  }

  Future<void> stopAdvertising() => peripheral.BlePeripheral.stopAdvertising();

  Future<String> scan(String serviceUuid) async {
    await requestPermissions();
    if (!await FlutterBluePlus.isSupported) {
      throw Exception('This device does not support Bluetooth LE.');
    }
    final state = await FlutterBluePlus.adapterState
        .where((value) => value == BluetoothAdapterState.on)
        .first;
    if (state != BluetoothAdapterState.on) {
      throw Exception('Bluetooth is not enabled.');
    }

    final found = <String, String>{};
    final subscription = FlutterBluePlus.onScanResults.listen((results) {
      for (final result in results) {
        found[result.device.remoteId.str] = result.device.remoteId.str;
      }
    });
    try {
      await FlutterBluePlus.startScan(
        withServices: [Guid(serviceUuid)],
        timeout: const Duration(seconds: 12),
      );
      await FlutterBluePlus.isScanning.where((value) => value == false).first;
    } finally {
      await subscription.cancel();
      await FlutterBluePlus.stopScan();
    }
    if (found.isEmpty) throw Exception('No matching teacher BLE signal found.');
    return serviceUuid;
  }
}
