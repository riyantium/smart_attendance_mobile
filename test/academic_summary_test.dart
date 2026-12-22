// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_attendance_mobile/api_client.dart';
import 'package:smart_attendance_mobile/features/academics/academic_home_summary.dart';

class AcademicTestApi extends ApiClient {
  AcademicTestApi({this.missingProfile = false})
    : super(baseUrl: 'https://example.test');
  final bool missingProfile;
  @override
  Future<dynamic> academicGet(String path) async {
    if (missingProfile) throw ApiException(403, 'Student profile required');
    if (path == 'timetable') {
      return [
        {
          'local_date': '2026-12-22',
          'subject': 'Networks',
          'state': 'SCHEDULED',
        },
      ];
    }
    return {
      'percentage': 50,
      'total': 2,
      'present': 1,
      'absent': 1,
      'threshold': 75,
      'planning': {'consecutive_present_needed': 2, 'future_misses_allowed': 0},
      'subjects': [
        {
          'subject': 'Networks',
          'classification': 'THEORY',
          'present': 1,
          'total': 2,
        },
      ],
      'monthly': [
        {'period': '2026-12', 'present': 1, 'total': 2},
      ],
    };
  }
}

void main() {
  testWidgets('academic summary renders actual figures and opens academics', (
    tester,
  ) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AcademicHomeSummary(
              api: AcademicTestApi(),
              role: 'student',
              onOpen: () => opened = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('50%'), findsOneWidget);
    expect(find.textContaining('2 consecutive'), findsOneWidget);
    expect(find.text('Monthly attendance'), findsOneWidget);
    await tester.ensureVisible(find.text('Open Academics'));
    await tester.tap(find.text('Open Academics'));
    expect(opened, isTrue);
  });

  testWidgets('missing profile explains setup requirement', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AcademicHomeSummary(
            api: AcademicTestApi(missingProfile: true),
            role: 'student',
            onOpen: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('administrator'), findsOneWidget);
  });
}
