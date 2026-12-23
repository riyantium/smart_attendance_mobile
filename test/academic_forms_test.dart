// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_attendance_mobile/api_client.dart';
import 'package:smart_attendance_mobile/features/academics/academics_screen.dart';

class FormApi extends ApiClient {
  FormApi() : super(baseUrl: 'https://example.test');
  int writes = 0;
  @override
  Future<dynamic> academicGet(String path) async {
    if (path == 'manage-schema') {
      return {
        'departments': [
          {'name': 'name', 'type': 'str', 'required': true, 'reference': null},
          {'name': 'code', 'type': 'str', 'required': true, 'reference': null},
          {
            'name': 'active',
            'type': 'bool',
            'required': false,
            'reference': null,
          },
        ],
      };
    }
    if (path.startsWith('analytics')) {
      return {
        'percentage': null,
        'total': 0,
        'present': 0,
        'absent': 0,
        'threshold': 75,
        'subjects': [],
      };
    }
    return <dynamic>[];
  }

  @override
  Future<Map<String, dynamic>> academicPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    writes++;
    return {'id': 'department-1', ...body};
  }
}

void main() {
  for (final action in ['Cancel', 'Review']) {
    testWidgets('department $action keeps dialog lifecycle safe', (
      tester,
    ) async {
      final api = FormApi();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AcademicsScreen(
                api: api,
                role: 'admin',
                onStart: (_) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'Computing');
      await tester.enterText(fields.at(1), 'CS');
      await tester.tap(find.text(action));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(api.writes, 0);
    });
  }
}
