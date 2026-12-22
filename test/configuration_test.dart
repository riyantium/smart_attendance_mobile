import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:smart_attendance_mobile/backend_config.dart';
import 'package:smart_attendance_mobile/role_navigation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('backend configuration persists and normalizes', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await BackendConfig.save(' http://localhost:8000/ ');
    expect(await BackendConfig.load(), 'http://localhost:8000');
  });
  test('production and credential-bearing URLs are rejected', () {
    expect(
      () => BackendConfig.normalize('http://localhost', production: true),
      throwsFormatException,
    );
    expect(
      () => BackendConfig.normalize('https://user:password@example.com'),
      throwsFormatException,
    );
    expect(
      () => BackendConfig.normalize('https://example.com?token=x'),
      throwsFormatException,
    );
  });
  test('new cloud build selects its URL and preserves later settings', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await BackendConfig.save('http://localhost:8000');
    expect(await BackendConfig.loadForBuild('https://cloud.example'), 'https://cloud.example');
    await BackendConfig.save('http://localhost:8000');
    expect(await BackendConfig.loadForBuild('https://cloud.example'), 'http://localhost:8000');
    expect(await BackendConfig.loadForBuild('https://other.example'), 'https://other.example');
  });
  test('role destinations exclude unauthorized screens', () {
    expect(roleDestinations['student'], isNot(contains('User Management')));
    expect(roleDestinations['admin'], isNot(contains('Mark Attendance')));
    expect(roleDestinations['faculty'], isNot(contains('Mark Attendance')));
    expect(roleDestinations['unknown'], isNull);
  });
}
