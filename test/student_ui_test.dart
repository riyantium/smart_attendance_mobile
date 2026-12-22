// ignore_for_file: deprecated_member_use
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:smart_attendance_mobile/api_client.dart';
import 'package:smart_attendance_mobile/features/faculty/session_screen.dart';
import 'package:smart_attendance_mobile/features/student/dashboard_screen.dart';
import 'package:smart_attendance_mobile/features/student/history_screen.dart';

ApiClient clientFor(Object response) => ApiClient(
  baseUrl: 'https://attendance.example',
  transport: MockClient(
    (request) async => http.Response(jsonEncode(response), 200),
  ),
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('student dashboard renders authenticated summaries and labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SingleChildScrollView(
          child: StudentDashboardScreen(
            api: clientFor({
              'student_name': 'Aarav Patil',
              'total_sessions': 3,
              'sessions_this_week': 2,
              'subject_counts': {'Mathematics': 2, 'Physics': 1},
              'records': [
                {
                  'subject': 'Mathematics',
                  'method': 'QR+BLE_DISCOVERY_PROTOTYPE',
                  'marked_at': 1700000000,
                },
                {
                  'subject': 'Physics',
                  'method': 'FACULTY_CODE',
                  'marked_at': 1700000100,
                },
                {
                  'subject': 'Physics',
                  'method': 'QR+BLE_GATT_ED25519',
                  'marked_at': 1700000200,
                },
              ],
            }),
            onMarkAttendance: () {},
            onViewAll: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Welcome, Aarav Patil'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    expect(find.text('BLE Prototype'), findsOneWidget);
    expect(find.text('Faculty Approved'), findsOneWidget);
    expect(find.text('Mathematics'), findsWidgets);
  });

  testWidgets(
    'history filters by subject and displays readable methods in both themes',
    (tester) async {
      final history = StudentHistoryScreen(
        api: clientFor([
          {
            'subject': 'Mathematics',
            'method': 'QR+BLE_DISCOVERY_PROTOTYPE',
            'marked_at': 1700000000,
          },
          {
            'subject': 'Physics',
            'method': 'QR+BLE_GATT_ED25519',
            'marked_at': 1700000100,
          },
        ]),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: ThemeMode.dark,
          home: Scaffold(body: SingleChildScrollView(child: history)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Physics');
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Text && widget.data == 'Physics',
        ),
        findsOneWidget,
      );
      expect(find.text('Mathematics'), findsNothing);
    },
  );

  testWidgets('faculty QR uses a white container and explicit QrImageView', (
    tester,
  ) async {
    final token = TextEditingController(text: 'signed-dynamic-qr-token');
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: FacultySessionScreen(
              isFaculty: true,
              advertising: true,
              fallbackBusy: false,
              sessionBusy: false,
              attendanceCount: 0,
              secureGattReady: true,
              session: {'session_id': 'session-1'},
              pendingFallbacks: const [],
              subject: TextEditingController(text: 'Mathematics'),
              qrToken: token,
              bleId: TextEditingController(text: 'ble-1'),
              startSession: () {},
              refreshQr: () {},
              closeSession: () {},
              createFallback: () {},
              refreshFallbacks: () {},
              decideFallback: (id, {required approve}) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    final container = tester.widget<Container>(
      find
          .ancestor(
            of: find.byType(QrImageView),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(container.color, Colors.white);
  });
}
