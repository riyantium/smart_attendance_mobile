import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smart_attendance_mobile/api_client.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'faculty cache survives temporary failure, never authorization failure',
    () async {
      var status = 200;
      final api = ApiClient(
        baseUrl: 'https://example.test',
        transport: MockClient((request) async {
          if (request.url.path == '/auth/login') {
            return http.Response(
              jsonEncode({
                'access_token': 'a',
                'refresh_token': 'r',
                'user': {'id': 'f1', 'role': 'faculty'},
              }),
              200,
            );
          }
          if (request.url.path == '/auth/refresh') {
            return http.Response('{}', 401);
          }
          return http.Response(
            jsonEncode({'faculty_name': 'Faculty', 'detail': 'Unavailable'}),
            status,
          );
        }),
      );
      await api.login('faculty', 'test');
      expect(
        (await api.facultyDashboard(forceRefresh: true))['faculty_name'],
        'Faculty',
      );
      status = 503;
      expect(
        (await api.facultyDashboard(forceRefresh: true))['faculty_name'],
        'Faculty',
      );
      expect(api.dashboardOffline, isTrue);
      status = 403;
      await expectLater(
        api.facultyDashboard(forceRefresh: true),
        throwsA(isA<ApiException>()),
      );
      await api.clearCredentials();
      status = 503;
      await expectLater(
        api.facultyDashboard(forceRefresh: true),
        throwsA(isA<ApiException>()),
      );
    },
  );

  test(
    'cached academic responses are isolated by account and backend',
    () async {
      var account = 's1';
      var offline = false;
      final transport = MockClient((request) async {
        if (request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode({
              'access_token': 'a',
              'refresh_token': 'r',
              'user': {'id': account, 'role': 'student'},
            }),
            200,
          );
        }
        if (offline) return http.Response('{}', 503);
        return http.Response(jsonEncode({'owner': account}), 200);
      });
      final api = ApiClient(
        baseUrl: 'https://example.test',
        transport: transport,
      );
      await api.login('one', 'test');
      await api.academicGet('analytics');
      offline = true;
      expect((await api.academicGet('analytics'))['owner'], 's1');
      await api.clearCredentials();
      account = 's2';
      await api.login('two', 'test');
      await expectLater(
        api.academicGet('analytics'),
        throwsA(isA<ApiException>()),
      );
      final other = ApiClient(
        baseUrl: 'https://other.test',
        transport: transport,
      );
      await other.login('two', 'test');
      await expectLater(
        other.academicGet('analytics'),
        throwsA(isA<ApiException>()),
      );
    },
  );
}
