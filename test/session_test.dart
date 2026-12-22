import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smart_attendance_mobile/api_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test(
    'expired access refreshes and persists the rotated pair across restart',
    () async {
      var refreshes = 0;
      final transport = MockClient((request) async {
        if (request.url.path == '/auth/login') {
          return http.Response(
            '{"access_token":"old-access","refresh_token":"old-refresh","user":{}}',
            200,
          );
        }
        if (request.url.path == '/auth/refresh') {
          refreshes++;
          expect(jsonDecode(request.body)['refresh_token'], 'old-refresh');
          return http.Response(
            '{"access_token":"new-access","refresh_token":"new-refresh"}',
            200,
          );
        }
        if (request.headers['Authorization'] == 'Bearer old-access') {
          return http.Response('{"detail":"expired"}', 401);
        }
        expect(request.headers['Authorization'], 'Bearer new-access');
        return http.Response('{"role":"student"}', 200);
      });
      await ApiClient(
        baseUrl: 'https://one.example',
        transport: transport,
      ).login('student', 'password');
      for (var restart = 0; restart < 2; restart++) {
        final restored = ApiClient(
          baseUrl: 'https://one.example',
          transport: transport,
        );
        expect((await restored.restoreSession())?['role'], 'student');
        expect(restored.refreshToken, 'new-refresh');
      }
      expect(refreshes, 1);
    },
  );
  test(
    'restart restores tokens only for their backend; logout persists',
    () async {
      final transport = MockClient((request) async {
        if (request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode({
              'access_token': 'access',
              'refresh_token': 'refresh',
              'user': {'role': 'student'},
            }),
            200,
          );
        }
        if (request.url.path == '/auth/me') {
          expect(request.headers['Authorization'], 'Bearer access');
          return http.Response('{"role":"student"}', 200);
        }
        return http.Response('{}', 200);
      });
      final first = ApiClient(
        baseUrl: 'https://one.example',
        transport: transport,
      );
      await first.login('student', 'password');
      final restored = ApiClient(
        baseUrl: 'https://one.example',
        transport: transport,
      );
      expect((await restored.restoreSession())?['role'], 'student');
      expect(
        await ApiClient(
          baseUrl: 'https://two.example',
          transport: transport,
        ).restoreSession(),
        isNull,
      );
      await restored.logout();
      expect(
        await ApiClient(
          baseUrl: 'https://one.example',
          transport: transport,
        ).restoreSession(),
        isNull,
      );
    },
  );
  test(
    'network failure preserves credentials; revoked refresh clears them',
    () async {
      final login = ApiClient(
        baseUrl: 'https://one.example',
        transport: MockClient(
          (_) async => http.Response(
            '{"access_token":"access","refresh_token":"refresh","user":{}}',
            200,
          ),
        ),
      );
      await login.login('student', 'password');
      final offline = ApiClient(
        baseUrl: 'https://one.example',
        transport: MockClient(
          (_) async => throw http.ClientException('offline'),
        ),
      );
      await expectLater(
        offline.restoreSession(),
        throwsA(isA<ApiException>().having((error) => error.status, 'status', 0)),
      );
      expect(offline.refreshToken, 'refresh');
      final revoked = ApiClient(
        baseUrl: 'https://one.example',
        transport: MockClient(
          (_) async => http.Response('{"detail":"revoked"}', 401),
        ),
      );
      expect(await revoked.restoreSession(), isNull);
      expect(revoked.refreshToken, isNull);
    },
  );
}
