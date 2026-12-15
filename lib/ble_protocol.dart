/// Pure Dart helpers shared by the BLE service and automated tests.
///
/// The advertisement is deliberately small: the UUID remains the primary
/// discovery key and the name is only a diagnostic/fallback hint. Neither is
/// attendance proof; the backend must still verify the session and proof.
class BleProtocol {
  static const namePrefix = 'SA-';
  static const maxAdvertisingNameBytes = 8;
  static const testServiceUuid = '0000a002-0000-1000-8000-00805f9b34fb';
  static const testAdvertisingName = 'SA-TEST';
  static const defaultAdvertisingName = 'SA-ATT';

  static String advertisingName(String sessionId) {
    final compact = sessionId
        .replaceAll(RegExp(r'[^A-Za-z0-9]'), '')
        .toUpperCase();
    final available = maxAdvertisingNameBytes - namePrefix.length;
    final suffix = compact.isEmpty
        ? 'TEST'.substring(0, available < 4 ? available : 4)
        : compact.substring(
            0,
            compact.length > available ? available : compact.length,
          );
    final name = '$namePrefix$suffix';
    validateAdvertisementName(name);
    return name;
  }

  static void validateAdvertisementName(String name) {
    final bytes = name.codeUnits;
    if (bytes.isEmpty ||
        bytes.length > maxAdvertisingNameBytes ||
        bytes.any((byte) => byte < 0x21 || byte > 0x7e)) {
      throw ArgumentError(
        'Advertising name must be 1-$maxAdvertisingNameBytes printable ASCII bytes.',
      );
    }
  }

  static void validateAdvertisement({
    required String serviceUuid,
    required String name,
  }) {
    if (serviceUuid.trim().isEmpty) {
      throw ArgumentError('Service UUID is required.');
    }
    validateAdvertisementName(name);
    // Flags (3 bytes), one complete local-name AD structure and one 128-bit
    // service UUID AD structure must fit in the 31-byte legacy payload.
    final estimatedBytes = 3 + 2 + name.codeUnits.length + 2 + 16;
    if (estimatedBytes > 31) {
      throw ArgumentError(
        'BLE advertisement exceeds the 31-byte legacy payload.',
      );
    }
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
