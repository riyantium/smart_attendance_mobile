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

  BleService({DiagnosticLog? log}) : log = log ?? DiagnosticLog() {
    _adapterStateSubscription = FlutterBluePlus.adapterState.listen(
      _onAdapterStateChanged,
      onError: (Object error, StackTrace stack) {
        lastError = error.toString();
        this.log.add('Bluetooth adapter state stream failed: $error');
        this.log.add(stack.toString().split('\n').first);
      },
    );
  }

  final DiagnosticLog log;
  void Function(bool advertising)? onAdvertisingStateChanged;
  bool _scanning = false;
  bool _advertising = false;
  bool _scanCancellationRequested = false;
  int _scanGeneration = 0;
  StreamSubscription<BluetoothAdapterState>? _adapterStateSubscription;

  String? lastError;
  String? lastMatchedDeviceId;
  String? lastMatchedServiceUuid;
  int? lastMatchedRssi;
  BluetoothDevice? _lastMatchedDevice;
  final Map<String, GattFrameAssembly> _gattFrames = {};
  bool _secureGattReady = false;
  String _secureGattStatus = 'not initialized';
  String _secureGattRegistrationStatus = 'not observed';
  int? _lastGattMtu;
  List<String> _lastDiscoveredServices = const [];
  List<String> _lastDiscoveredCharacteristics = const [];

  bool get isScanning => _scanning || FlutterBluePlus.isScanningNow;
  bool get isAdvertising =>
      _advertising && FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on;
  bool get secureGattReady => _secureGattReady && isAdvertising;
  String get secureGattStatus => _secureGattStatus;
  String get secureGattRegistrationStatus => _secureGattRegistrationStatus;
  int? get lastGattMtu => _lastGattMtu;
  List<String> get lastDiscoveredServices => _lastDiscoveredServices;
  List<String> get lastDiscoveredCharacteristics => _lastDiscoveredCharacteristics;

  void _onAdapterStateChanged(BluetoothAdapterState state) {
    log.add('Bluetooth adapter state: ${state.name}');
    if (state == BluetoothAdapterState.on) return;
    final wasAdvertising = _advertising || _secureGattReady;
    _advertising = false;
    onAdvertisingStateChanged?.call(false);
    _secureGattReady = false;
    _secureGattStatus = 'Bluetooth adapter is ${state.name}; GATT unavailable';
    _gattFrames.clear();
    if (wasAdvertising) {
      log.add('BLE advertising/GATT readiness invalidated by adapter state');
      unawaited(_cleanupPeripheralState());
    }
  }

  Future<void> _cleanupPeripheralState() async {
    try {
      await peripheral.BlePeripheral.stopAdvertising().timeout(
        const Duration(seconds: 5),
      );
    } catch (error) {
      log.add('adapter-off advertising cleanup failed: $error');
    }
    try {
      await peripheral.BlePeripheral.clearServices().timeout(
        const Duration(seconds: 5),
      );
    } catch (error) {
      log.add('adapter-off GATT service cleanup failed: $error');
    }
  }

  void _onPeripheralAdvertisingState(bool on, Object? error) {
    if (error != null) {
      lastError = error.toString();
      log.add('BLE peripheral advertising state error: $error');
    }
    if (!on) {
      _advertising = false;
      onAdvertisingStateChanged?.call(false);
      _secureGattReady = false;
      _secureGattStatus = error == null
          ? 'peripheral advertising stopped'
          : 'peripheral advertising failed: $error';
      _gattFrames.clear();
      log.add('BLE peripheral stopped; secure GATT readiness invalidated');
    }
  }

  void setSecureGattRegistrationStatus(String status) {
    _secureGattRegistrationStatus = status;
    log.add('secure GATT faculty key registration: $status');
  }

  void _gattLog(String message, Stopwatch stopwatch) {
    log.add('secure GATT ${stopwatch.elapsedMilliseconds}ms $message');
  }

  String _uuidList(Iterable<String> values) =>
      values.map(BleProtocol.normalizeUuid).join(', ');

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
    _secureGattReady = false;
    _secureGattStatus = signChallenge == null ? 'advertising-only' : 'initializing';
    _gattFrames.clear();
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
      final serviceRegistered = Completer<void>();
      peripheral.BlePeripheral.setServiceAddedCallback((addedUuid, error) {
        if (!BleProtocol.uuidEquals(addedUuid, serviceUuid)) return;
        if (error != null) {
          if (!serviceRegistered.isCompleted) {
            serviceRegistered.completeError(
              StateError('BLE service registration failed: $error'),
            );
          }
        } else if (!serviceRegistered.isCompleted) {
          serviceRegistered.complete();
        }
      });
      peripheral.BlePeripheral.setConnectionStateChangeCallback((deviceId, connected) {
        log.add('secure GATT connection ${BleProtocol.redactIdentifier(deviceId)} '
            '${connected ? 'connected' : 'disconnected'}');
        if (!connected) _gattFrames.removeWhere((key, _) => key.startsWith('$deviceId:'));
      });
      peripheral.BlePeripheral.setMtuChangeCallback((deviceId, mtu) {
        log.add('secure GATT faculty MTU $mtu for ${BleProtocol.redactIdentifier(deviceId)}');
      });
      final advertisingStarted = Completer<void>();
      peripheral.BlePeripheral.setAdvertisingStatusUpdateCallback((on, error) {
        _onPeripheralAdvertisingState(on, error);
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
          if (!BleProtocol.uuidEquals(characteristicId, gattChallengeCharacteristicUuid) ||
              value == null || offset != 0) {
            return peripheral.WriteRequestResult(value: value, offset: offset, status: 0);
          }
          final frame = GattFrames.accept(_gattFrames, deviceId, value);
          if (frame == null) return peripheral.WriteRequestResult(value: value, offset: offset, status: 0);
          log.add('secure GATT challenge reassembled for ${BleProtocol.redactIdentifier(deviceId)}');
          unawaited(() async {
            try {
              log.add('secure GATT signature generation started');
              final signature = await signChallenge(frame);
              log.add('secure GATT signature generation succeeded');
              final response = GattFrames.encode(Uint8List.fromList(signature.codeUnits));
              log.add('secure GATT sending ${response.length} response frames '
                  '(max ${GattFrames.maxFrameBytes} bytes/frame)');
              for (var index = 0; index < response.length; index++) {
                await peripheral.BlePeripheral.updateCharacteristic(
                  characteristicId: gattResponseCharacteristicUuid,
                  value: response[index],
                  deviceId: deviceId,
                );
                // ble_peripheral_plus posts notifications asynchronously. A
                // short interval prevents adjacent ATT notifications from
                // being dropped on Android 23-byte MTU connections.
                if (index + 1 < response.length) {
                  await Future<void>.delayed(const Duration(milliseconds: 25));
                }
              }
              log.add('secure GATT response frames sent');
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
      await serviceRegistered.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw TimeoutException(
          'BLE service registration did not complete for ${BleProtocol.normalizeUuid(serviceUuid)}.',
        ),
      );
      _secureGattReady = signChallenge != null;
      _secureGattStatus = signChallenge == null
          ? 'service registered; discovery-only'
          : 'service and secure characteristics registered';
      log.add('BLE service registered ${BleProtocol.normalizeUuid(serviceUuid)}'
          '${signChallenge == null ? '' : ' with read/write/notify GATT characteristics'}');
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
      onAdvertisingStateChanged?.call(true);
      lastError = null;
      log.add('advertising active and connectable ($localName); '
          'secure GATT ready=$_secureGattReady');
    } catch (error, stack) {
      lastError = error.toString();
      log.add('advertising failed: $error');
      log.add(stack.toString().split('\n').first);
      _advertising = false;
      onAdvertisingStateChanged?.call(false);
      _secureGattReady = false;
      _secureGattStatus = 'failed: $error';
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
      onAdvertisingStateChanged?.call(false);
      _secureGattReady = false;
      _secureGattStatus = 'stopped';
      _gattFrames.clear();
    }
  }

  Future<String> scan(String serviceUuid, {String? expectedName}) async {
    if (_scanning || FlutterBluePlus.isScanningNow) {
      throw StateError('A BLE scan is already running.');
    }
    final operation = ++_scanGeneration;
    _scanning = true;
    _scanCancellationRequested = false;
    _lastMatchedDevice = null;
    lastMatchedDeviceId = null;
    lastMatchedServiceUuid = null;
    lastMatchedRssi = null;
    StreamSubscription<List<ScanResult>>? subscription;
    final found = <String>{};
    final seen = <String>[];
    var stopRequestedAfterMatch = false;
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
            if (!stopRequestedAfterMatch) {
              stopRequestedAfterMatch = true;
              log.add('scan matched target; stopping scan promptly');
              unawaited(FlutterBluePlus.stopScan());
            }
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
    final stopwatch = Stopwatch()..start();
    _secureGattStatus = 'scanning for secure GATT device';
    _gattLog('exchange started for service ${BleProtocol.normalizeUuid(serviceUuid)}', stopwatch);
    await scan(serviceUuid);
    final device = _lastMatchedDevice;
    if (device == null) {
      const message = 'Secure GATT scan matched no connectable device.';
      _secureGattStatus = message;
      _gattLog(message, stopwatch);
      throw StateError(message);
    }
    StreamSubscription<List<int>>? subscription;
    try {
      _secureGattStatus = 'connecting';
      _gattLog('connecting to ${BleProtocol.redactIdentifier(device.remoteId.str)}', stopwatch);
      await device.connect(
        timeout: const Duration(seconds: 10),
        license: License.nonprofit,
        mtu: 512,
      );
      _lastGattMtu = device.mtuNow;
      _secureGattStatus = 'connected; MTU $_lastGattMtu';
      _gattLog('connected; negotiated MTU $_lastGattMtu, max ATT value ${(_lastGattMtu ?? 23) - 3}', stopwatch);

      var services = await device.discoverServices(timeout: 10);
      _lastDiscoveredServices = services.map((item) => item.uuid.str128).toList(growable: false);
      _lastDiscoveredCharacteristics = services
          .expand((item) => item.characteristics)
          .map((item) => item.uuid.str128)
          .toList(growable: false);
      _gattLog('discovered services=${_uuidList(_lastDiscoveredServices)} '
          'characteristics=${_uuidList(_lastDiscoveredCharacteristics)}', stopwatch);

      BluetoothService? service;
      for (final candidate in services) {
        if (BleProtocol.uuidEquals(candidate.uuid.str128, serviceUuid)) {
          service = candidate;
          break;
        }
      }
      BluetoothCharacteristic? challengeCharacteristic;
      BluetoothCharacteristic? responseCharacteristic;
      if (service != null) {
        for (final candidate in service.characteristics) {
          if (BleProtocol.uuidEquals(candidate.uuid.str128, gattChallengeCharacteristicUuid)) {
            challengeCharacteristic = candidate;
          }
          if (BleProtocol.uuidEquals(candidate.uuid.str128, gattResponseCharacteristicUuid)) {
            responseCharacteristic = candidate;
          }
        }
      }

      // Android can return a stale cached GATT table after the faculty phone
      // replaces discovery-only services with secure characteristics. Refresh
      // once, then fail with an actionable error instead of Bad state: No element.
      if (service == null || challengeCharacteristic == null || responseCharacteristic == null) {
        _gattLog('required GATT entries missing; refreshing Android GATT cache', stopwatch);
        try {
          await device.clearGattCache().timeout(const Duration(seconds: 5));
          services = await device.discoverServices(timeout: 10);
          _lastDiscoveredServices = services.map((item) => item.uuid.str128).toList(growable: false);
          _lastDiscoveredCharacteristics = services
              .expand((item) => item.characteristics)
              .map((item) => item.uuid.str128)
              .toList(growable: false);
          service = null;
          challengeCharacteristic = null;
          responseCharacteristic = null;
          for (final candidate in services) {
            if (BleProtocol.uuidEquals(candidate.uuid.str128, serviceUuid)) {
              service = candidate;
              for (final characteristic in candidate.characteristics) {
                if (BleProtocol.uuidEquals(characteristic.uuid.str128, gattChallengeCharacteristicUuid)) {
                  challengeCharacteristic = characteristic;
                }
                if (BleProtocol.uuidEquals(characteristic.uuid.str128, gattResponseCharacteristicUuid)) {
                  responseCharacteristic = characteristic;
                }
              }
              break;
            }
          }
          _gattLog('after cache refresh services=${_uuidList(_lastDiscoveredServices)} '
              'characteristics=${_uuidList(_lastDiscoveredCharacteristics)}', stopwatch);
        } catch (error) {
          _gattLog('GATT cache refresh failed: $error', stopwatch);
        }
      }
      final missingEntry = GattDiscovery.missingEntry(
        serviceFound: service != null,
        characteristics: service?.characteristics.map((item) => item.uuid.str128) ?? const [],
      );
      if (missingEntry != null) {
        final detail = service == null
            ? '$missingEntry Expected ${BleProtocol.normalizeUuid(serviceUuid)}.'
            : missingEntry;
        throw StateError('$detail Discovered: ${_uuidList(_lastDiscoveredCharacteristics)}');
      }
      final secureChallengeCharacteristic = challengeCharacteristic!;
      final secureResponseCharacteristic = responseCharacteristic!;

      _gattFrames.removeWhere((key, _) => key.startsWith('${device.remoteId.str}:'));
      final complete = Completer<String>();
      subscription = secureResponseCharacteristic.onValueReceived.listen((value) {
        final frame = GattFrames.accept(
          _gattFrames,
          device.remoteId.str,
          Uint8List.fromList(value),
        );
        if (frame != null && !complete.isCompleted) complete.complete(String.fromCharCodes(frame));
      });
      final subscribed = await secureResponseCharacteristic.setNotifyValue(true, timeout: 10);
      _gattLog('notification subscription ${subscribed ? 'enabled' : 'failed'}', stopwatch);
      if (!subscribed) throw StateError('Secure GATT response notification subscription failed.');
      final frames = GattFrames.encode(SecureGatt.challengeBytes(challenge));
      _gattLog('sending challenge in ${frames.length} frames '
          '(max ${GattFrames.maxFrameBytes} bytes/frame)', stopwatch);
      for (var index = 0; index < frames.length; index++) {
        await secureChallengeCharacteristic.write(frames[index], timeout: 10);
        _gattLog('challenge frame ${index + 1}/${frames.length} acknowledged', stopwatch);
      }
      _secureGattStatus = 'challenge sent; waiting for faculty signature';
      _gattLog('waiting for signature response', stopwatch);
      final signature = await complete.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => throw TimeoutException(
          'Secure GATT signature response timed out after notification subscription.',
        ),
      );
      if (signature.isEmpty) throw StateError('Secure GATT returned an empty signature.');
      _secureGattStatus = 'signature received';
      _gattLog('signature response reassembled successfully', stopwatch);
      return signature;
    } catch (error, stack) {
      lastError = error.toString();
      _secureGattStatus = 'failed: $error';
      _gattLog('exchange failed: $error', stopwatch);
      log.add(stack.toString().split('\n').first);
      rethrow;
    } finally {
      await subscription?.cancel();
      _gattFrames.removeWhere((key, _) => key.startsWith('${device.remoteId.str}:'));
      try {
        await device.disconnect(timeout: 5);
      } catch (error) {
        _gattLog('disconnect failed: $error', stopwatch);
      }
      _gattLog('exchange lifecycle ended', stopwatch);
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
    await _adapterStateSubscription?.cancel();
    _adapterStateSubscription = null;
    log.dispose();
  }
}

/// Small application framing layer. It deliberately fits the default Android
/// ATT value size: MTU 23 minus the 3-byte ATT header is 20 bytes. The six-byte
/// frame header leaves 14 payload bytes, so the exchange is safe before MTU
/// negotiation and does not depend on long-write support in the peripheral.
class GattFrames {
  static const _header = 6;
  static const maxFrameBytes = 20;
  static const maxPayloadBytes = maxFrameBytes - _header;
  static int _nextMessageId = 0;

  static List<Uint8List> encode(Uint8List payload, {int? messageId}) {
    final id = messageId ?? ((_nextMessageId++) & 0xff);
    const size = maxPayloadBytes;
    final total = (payload.length / size).ceil();
    if (total == 0 || total > 255) throw ArgumentError('GATT payload too large');
    return List.generate(total, (index) {
      final start = index * size;
      final end = (start + size).clamp(0, payload.length);
      return Uint8List.fromList([
        0x53,
        0x41,
        1,
        id,
        total,
        index,
        ...payload.sublist(start, end),
      ]);
    });
  }

  static Uint8List? accept(
    Map<String, GattFrameAssembly> buffers,
    String deviceId,
    Uint8List frame,
  ) {
    purge(buffers);
    if (frame.length < _header || frame[0] != 0x53 || frame[1] != 0x41 || frame[2] != 1) return null;
    final messageId = frame[3];
    final total = frame[4];
    final index = frame[5];
    if (total == 0 || index >= total) return null;
    final key = '$deviceId:$messageId';
    final buffer = buffers.putIfAbsent(key, () => GattFrameAssembly(total));
    if (buffer.total != total) {
      buffers.remove(key);
      return null;
    }
    final chunk = Uint8List.fromList(frame.sublist(_header));
    final previous = buffer.chunks[index];
    if (previous != null) {
      if (!_sameBytes(previous, chunk)) buffers.remove(key);
      return null;
    }
    buffer.chunks[index] = chunk;
    if (buffer.chunks.length != total) return null;
    final output = <int>[];
    for (var part = 0; part < total; part++) {
      final value = buffer.chunks[part];
      if (value == null) return null;
      output.addAll(value);
    }
    buffers.remove(key);
    return Uint8List.fromList(output);
  }

  static void purge(
    Map<String, GattFrameAssembly> buffers, {
    Duration maxAge = const Duration(seconds: 15),
  }) {
    final cutoff = DateTime.now().subtract(maxAge);
    buffers.removeWhere((_, value) => value.createdAt.isBefore(cutoff));
  }

  static bool _sameBytes(List<int> left, List<int> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }
}

class GattFrameAssembly {
  GattFrameAssembly(this.total);
  final int total;
  final DateTime createdAt = DateTime.now();
  final Map<int, Uint8List> chunks = {};
}

class GattDiscovery {
  static String? missingEntry({
    required bool serviceFound,
    required Iterable<String> characteristics,
  }) {
    if (!serviceFound) {
      return 'Secure GATT session service is missing.';
    }
    if (!characteristics.any((uuid) =>
        BleProtocol.uuidEquals(uuid, BleService.gattChallengeCharacteristicUuid))) {
      return 'Secure GATT challenge characteristic '
          '${BleProtocol.normalizeUuid(BleService.gattChallengeCharacteristicUuid)} is missing.';
    }
    if (!characteristics.any((uuid) =>
        BleProtocol.uuidEquals(uuid, BleService.gattResponseCharacteristicUuid))) {
      return 'Secure GATT response characteristic '
          '${BleProtocol.normalizeUuid(BleService.gattResponseCharacteristicUuid)} is missing.';
    }
    return null;
  }
}
