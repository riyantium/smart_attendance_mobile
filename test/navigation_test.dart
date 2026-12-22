// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:smart_attendance_mobile/main.dart';
import 'package:smart_attendance_mobile/api_client.dart';
import 'package:smart_attendance_mobile/backend_config.dart';
import 'package:smart_attendance_mobile/ble_service.dart';

// Hardware boundary only. The real shell, API, storage and navigation run below.
class FakeBle extends Fake implements BleService {
  @override
  void Function(bool)? onAdvertisingStateChanged;
  int starts = 0;
  int stops = 0;
  @override
  bool isAdvertising = false;
  @override
  bool secureGattReady = false;
  @override
  void setSecureGattRegistrationStatus(String status) {}
  @override
  Future<void> advertise(
    String serviceUuid, {
    String? sessionId,
    Future<String> Function(Uint8List challenge)? signChallenge,
  }) async {
    starts++;
    isAdvertising = true;
    secureGattReady = signChallenge != null;
    onAdvertisingStateChanged?.call(true);
  }

  @override
  Future<void> stopScanning() async {}
  @override
  Future<void> stopAdvertising() async {
    stops++;
    isAdvertising = secureGattReady = false;
    onAdvertisingStateChanged?.call(false);
  }

  @override
  Future<void> dispose() async {
    await stopAdvertising();
  }
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets('reopened faculty can close a session without local GATT keys', (
    tester,
  ) async {
    final ble = FakeBle();
    var closed = false;
    final transport = MockClient((request) async {
      final body = switch (request.url.path) {
        '/auth/me' => {'role': 'faculty', 'name': 'Faculty'},
        '/health' => {'ble_verification_mode': 'secure_gatt'},
        '/faculty/dashboard' => {
          'faculty_name': 'Faculty',
          'active_sessions': 1,
        },
        '/sessions' =>
          closed
              ? []
              : [
                  {
                    'session_id': 'abandoned',
                    'subject': 'Physics',
                    'status': 'active',
                    'opened_at': 100,
                  },
                ],
        '/sessions/abandoned/close' =>
          (closed = true) ? {'status': 'CLOSED'} : {},
        _ => <String, dynamic>{},
      };
      return http.Response(jsonEncode(body), 200);
    });
    await BackendConfig.save('https://saved.example');
    await BackendConfig.storage.write(
      key: 'smart_attendance.auth.https://saved.example',
      value: '{"access":"access","refresh":"refresh"}',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AttendanceHome(
          bleService: ble,
          apiFactory: (url) => ApiClient(baseUrl: url, transport: transport),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Attendance Sessions'));
    await tester.pumpAndSettle();
    expect(find.text('Physics · Active'), findsOneWidget);
    expect(ble.secureGattReady, isFalse);
    await tester.tap(find.text('Close session').first);
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(ble.starts, 0);
    expect(find.text('Physics · Active'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  for (final role in ['faculty', 'student', 'admin']) {
    testWidgets('$role restoration uses saved URL and enforces navigation', (
      tester,
    ) async {
      final ble = FakeBle();
      final requests = <String>[];
      final transport = MockClient((request) async {
        expect(request.url.host, 'saved.example');
        requests.add(request.url.path);
        final Object body = switch (request.url.path) {
          '/auth/me' => {'role': role, 'name': 'Test User'},
          '/health' => {'ble_verification_mode': 'secure_gatt'},
          '/sessions/start' => {
            'session_id': 'live',
            'ble_id': '11111111-1111-4111-8111-111111111111',
          },
          '/sessions/live/qr' => {'qr_token': 'test-qr'},
          '/sessions' when request.url.queryParameters['status'] == 'active' =>
            [],
          '/sessions' => [
            {
              'session_id': 'old',
              'subject': 'Historical subject',
              'opened_at': 100,
              'status': 'closed',
            },
            {
              'session_id': 'live',
              'subject': 'Live subject',
              'opened_at': 200,
              'status': 'active',
            },
          ],
          '/attendance/old' => [
            {'student_id': 'Historical student', 'method': 'BLE_GATT_ED25519'},
          ],
          '/attendance/live' => [],
          '/attendance/my' => [],
          '/attendance/dashboard' => {
            'student_name': 'Test User',
            'total_sessions': 2,
            'sessions_this_week': 1,
            'subject_counts': {'Testing': 2},
            'records': [],
            'timezone': 'UTC',
            'week_starts': 'Monday 00:00 UTC',
          },
          '/faculty/dashboard' => {
            'faculty_name': 'Test User',
            'total_sessions': 0,
            'sessions_today': 0,
            'active_sessions': 0,
            'closed_sessions': 0,
            'expired_sessions': 0,
            'attendance_records': 0,
            'unique_students': 0,
            'pending_fallbacks': 0,
            'timezone': 'UTC',
            'day_starts': '00:00 UTC',
            'recent_sessions': <Object>[],
          },
          '/admin/users' => [],
          _ => <String, dynamic>{},
        };
        return http.Response(jsonEncode(body), 200);
      });
      await BackendConfig.save('https://saved.example/');
      await BackendConfig.storage.write(
        key: 'smart_attendance.auth.https://saved.example',
        value: '{"access":"saved-access","refresh":"saved-refresh"}',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AttendanceHome(
            bleService: ble,
            apiFactory: (url) {
              expect(url, 'https://saved.example');
              return ApiClient(baseUrl: url, transport: transport);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests.take(2), ['/auth/me', '/health']);
      expect(
        find.text(
          role == 'student' || role == 'faculty'
              ? 'Welcome, Test User'
              : 'Welcome, Test User. Choose a destination to continue.',
        ),
        findsOneWidget,
      );
      if (role == 'faculty') {
        expect(find.text('Mark Attendance'), findsNothing);
        await tester.tap(find.text('Attendance Sessions'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Start + advertise BLE'));
        await tester.pumpAndSettle();
        expect(ble.starts, 1);
        expect(ble.secureGattReady, isTrue);
        for (final destination in ['Home', 'Profile', 'Attendance Records']) {
          await tester.tap(find.text(destination));
          await tester.pumpAndSettle();
          expect(ble.isAdvertising, isTrue);
          expect(ble.secureGattReady, isTrue);
          expect(ble.stops, 0);
        }
        await tester.tap(
          find.byKey(const ValueKey('faculty-session-selector')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Historical subject').last);
        await tester.pumpAndSettle();
        expect(find.text('Historical student'), findsOneWidget);
        expect(requests, contains('/attendance/old'));
        await tester.tap(
          find.byKey(const ValueKey('faculty-session-selector')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Live subject').last);
        await tester.pumpAndSettle();
        expect(find.text('Historical student'), findsNothing);
        expect(find.text('No records yet.'), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        expect(ble.secureGattReady, isTrue);
        await tester.tap(find.text('Attendance Sessions'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Advertising: true'), findsOneWidget);
        expect(ble.starts, 1);
        await tester.tap(find.text('Close session'));
        await tester.pumpAndSettle();
        expect(requests, contains('/sessions/live/close'));
        expect(ble.secureGattReady, isFalse);
        await tester.tap(find.text('Start + advertise BLE'));
        await tester.pumpAndSettle();
        expect(ble.secureGattReady, isTrue);
      } else {
        expect(find.text('Attendance Sessions'), findsNothing);
        expect(find.text('Attendance Records'), findsNothing);
        expect(
          find.text(role == 'student' ? 'User Management' : 'Mark Attendance'),
          findsNothing,
        );
        if (role == 'student') {
          await tester.tap(find.text('Mark Attendance').first);
          await tester.pumpAndSettle();
          expect(find.text('Student verification'), findsOneWidget);
          await tester.tap(find.text('Home'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Attendance History'));
          await tester.pumpAndSettle();
          expect(find.text('Attendance history'), findsOneWidget);
        }
      }
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Log out'));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(ble.isAdvertising, isFalse);
      expect(ble.secureGattReady, isFalse);
      expect(
        await BackendConfig.storage.read(
          key: 'smart_attendance.auth.https://saved.example',
        ),
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }
}
