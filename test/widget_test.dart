import 'package:flutter_test/flutter_test.dart';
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
