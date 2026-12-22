import 'package:flutter_test/flutter_test.dart';

import 'dart:typed_data';

import 'package:smart_attendance_mobile/ble_protocol.dart';
import 'package:smart_attendance_mobile/ble_service.dart';
import 'package:smart_attendance_mobile/diagnostics.dart';

void main() {
  test('advertising names are valid and fit the payload', () {
    expect(BleProtocol.advertisingName('session-123456789'), 'SA-SESSI');
    expect(BleProtocol.advertisingName('x'), 'SA-X');
    expect(BleProtocol.advertisingName('---'), 'SA-TEST');
    expect(BleProtocol.advertisingName(''), 'SA-TEST');
    expect(BleProtocol.testAdvertisingName.length, lessThanOrEqualTo(8));
    expect(
      () => BleProtocol.validateAdvertisement(
        serviceUuid: BleProtocol.testServiceUuid,
        name: 'TOO-LONG-NAME',
      ),
      throwsArgumentError,
    );
  });

  test('standalone test identifiers are consistent and separate', () {
    expect(BleProtocol.testAdvertisingName, 'SA-TEST');
    expect(BleProtocol.testServiceUuid, isNot(BleService.characteristicUuid));
  });

  test('matches the session UUID or expected beacon name', () {
    expect(
      BleProtocol.matches(
        expectedServiceUuid: 'ABC',
        advertisedServiceUuids: ['abc'],
      ),
      isTrue,
    );
    expect(
      BleProtocol.matches(
        expectedServiceUuid: 'ABC',
        advertisedServiceUuids: const [],
        advertisedName: 'SA-session',
        expectedName: 'SA-session',
      ),
      isTrue,
    );
    expect(
      BleProtocol.matches(
        expectedServiceUuid: 'ABC',
        advertisedServiceUuids: const [],
        advertisedName: 'random-device',
        expectedName: 'SA-session',
      ),
      isFalse,
    );
  });

  test('normalizes short and full Bluetooth UUID representations', () {
    expect(
      BleProtocol.uuidEquals(
        'a003',
        BleService.gattChallengeCharacteristicUuid,
      ),
      isTrue,
    );
    expect(
      BleProtocol.uuidEquals(
        '0xA004',
        BleService.gattResponseCharacteristicUuid,
      ),
      isTrue,
    );
    expect(BleProtocol.uuidEquals('a002', BleProtocol.testServiceUuid), isTrue);
  });

  test('GATT frames fit the default ATT value and reassemble out of order', () {
    final payload = Uint8List.fromList(
      List<int>.generate(40, (index) => index),
    );
    final frames = GattFrames.encode(payload, messageId: 17);
    expect(frames, hasLength(3));
    expect(
      frames.every((frame) => frame.length <= GattFrames.maxFrameBytes),
      isTrue,
    );

    final buffers = <String, GattFrameAssembly>{};
    expect(GattFrames.accept(buffers, 'faculty', frames[1]), isNull);
    expect(
      GattFrames.accept(buffers, 'faculty', frames[1]),
      isNull,
    ); // duplicate
    expect(GattFrames.accept(buffers, 'faculty', frames[0]), isNull);
    final result = GattFrames.accept(buffers, 'faculty', frames[2]);
    expect(result, orderedEquals(payload));
    expect(buffers, isEmpty);
  });

  test(
    'GATT frames reject conflicting duplicates and keep incomplete messages',
    () {
      final frames = GattFrames.encode(
        Uint8List.fromList(List<int>.filled(30, 7)),
        messageId: 3,
      );
      final buffers = <String, GattFrameAssembly>{};
      expect(GattFrames.accept(buffers, 'faculty', frames[0]), isNull);
      final conflicting = Uint8List.fromList(frames[0]);
      conflicting[GattFrames.maxFrameBytes - 1] = 8;
      expect(GattFrames.accept(buffers, 'faculty', conflicting), isNull);
      expect(buffers, isEmpty);
      expect(GattFrames.accept(buffers, 'faculty', frames[1]), isNull);
    },
  );

  test(
    'GATT discovery reports the missing secure characteristic explicitly',
    () {
      expect(
        GattDiscovery.missingEntry(
          serviceFound: false,
          characteristics: const [],
        ),
        contains('session service is missing'),
      );
      expect(
        GattDiscovery.missingEntry(
          serviceFound: true,
          characteristics: const [BleService.gattResponseCharacteristicUuid],
        ),
        contains('challenge characteristic'),
      );
      expect(
        GattDiscovery.missingEntry(
          serviceFound: true,
          characteristics: const [BleService.gattChallengeCharacteristicUuid],
        ),
        contains('response characteristic'),
      );
      expect(
        GattDiscovery.missingEntry(
          serviceFound: true,
          characteristics: const [
            'a003',
            '0000a004-0000-1000-8000-00805f9b34fb',
          ],
        ),
        isNull,
      );
    },
  );

  test('diagnostic log is bounded and exportable', () {
    final log = DiagnosticLog(maxEntries: 2);
    log.add('first');
    log.add('second');
    log.add('third');
    expect(log.entries, hasLength(2));
    expect(log.export(), contains('third'));
    log.dispose();
  });
}
