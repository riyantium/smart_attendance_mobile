/// Pure Dart helpers shared by the BLE service and automated tests.
///
/// The advertisement is deliberately small: the UUID remains the primary
/// discovery key and the name is only a diagnostic/fallback hint. Neither is
/// attendance proof; the backend must still verify the session and proof.
class BleProtocol {
  static const namePrefix = 'SA-';

  static String advertisingName(String sessionId) {
    final compact = sessionId.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final length = compact.length > 8 ? 8 : compact.length;
    return '$namePrefix${compact.substring(0, length)}';
  }

  static bool matches({
    required String expectedServiceUuid,
    required Iterable<String> advertisedServiceUuids,
    String? advertisedName,
    String? expectedName,
  }) {
    final expected = expectedServiceUuid.toLowerCase();
    final serviceMatch = advertisedServiceUuids.any(
      (uuid) => uuid.toLowerCase() == expected,
    );
    final nameMatch = expectedName != null && advertisedName == expectedName;
    return serviceMatch || nameMatch;
  }

  static String redactIdentifier(String value) {
    if (value.length <= 8) return 'redacted';
    return '${value.substring(0, 4)}…${value.substring(value.length - 4)}';
  }
}
