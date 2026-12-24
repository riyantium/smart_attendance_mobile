// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_attendance_mobile/api_client.dart';
import 'package:smart_attendance_mobile/features/academics/academic_catalog.dart';
import 'package:smart_attendance_mobile/features/academics/academic_entity_dialog.dart';
import 'package:smart_attendance_mobile/features/academics/academics_screen.dart';
import 'package:smart_attendance_mobile/features/academics/subject_classes_dialog.dart';

/// The fixture is an API response from an isolated SQLite setup workflow.
class FormApi extends ApiClient {
  FormApi() : super(baseUrl: 'https://example.test') {
    final fixture = jsonDecode(
      File('test/fixtures/academic_forms.json').readAsStringSync(),
    ) as Map;
    schema = Map<String, dynamic>.from(fixture['schema'] as Map);
    rows = {
      for (final e in (fixture['rows'] as Map).entries)
        e.key as String: (e.value as List)
            .map((v) => Map<String, dynamic>.from(v as Map))
            .toList(),
    };
  }
  late Map<String, dynamic> schema;
  late Map<String, List<Map<String, dynamic>>> rows;
  final writes = <Map<String, dynamic>>[];
  final patches = <Map<String, dynamic>>[];
  ApiException? failure;
  bool loseResponse = false;
  Completer<void>? pendingWrite, pendingRead;
  @override
  Future<List<dynamic>> users({String search = '', int offset = 0}) async =>
      rows['users']!.skip(offset).take(100).toList();
  @override
  Future<dynamic> academicGet(String path) async {
    if (path == 'manage-schema') return schema;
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
    if (pendingRead != null) await pendingRead!.future;
    final uri = Uri.parse(path);
    final kind = uri.path.split('/').last;
    final offset = int.tryParse(uri.queryParameters['offset'] ?? '') ?? 0;
    final limit = int.tryParse(uri.queryParameters['limit'] ?? '') ?? 50;
    return rows[kind]!
        .skip(offset)
        .take(limit)
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
  }

  @override
  Future<Map<String, dynamic>> academicPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    writes.add(Map<String, dynamic>.from(body));
    if (pendingWrite != null) await pendingWrite!.future;
    final fail = failure;
    failure = null;
    if (fail != null) throw fail;
    final result = {'id': 'new-${writes.length}', ...body};
    rows[path.split('/').last]!.add(result);
    if (loseResponse) {
      loseResponse = false;
      throw ApiException(0, 'Connection lost');
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>> academicPatch(
    String path,
    Map<String, dynamic> body,
  ) async {
    patches.add(Map<String, dynamic>.from(body));
    final parts = path.split('/');
    final row = rows[parts[1]]!.singleWhere((r) => r['id'] == parts[2]);
    row.addAll(body);
    return row;
  }
}

Future<void> tap(WidgetTester tester, String label) async {
  final finder = find.text(label).last;
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, String field, String value) async {
  final finder = find.byKey(ValueKey('field-$field'));
  await tester.ensureVisible(finder);
  await tester.enterText(finder, value);
  await tester.pump();
}

Future<void> choose(WidgetTester tester, String field, String label) async {
  final menu = find.byKey(ValueKey('field-$field'));
  final input = find.descendant(of: menu, matching: find.byType(TextField));
  await tester.ensureVisible(input);
  await tester.tap(input);
  await tester.enterText(input, label);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

Future<void> form(
  WidgetTester tester,
  FormApi api,
  String kind, {
  Map<String, dynamic>? existing,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<bool>(
              context: context,
              builder: (_) => AcademicEntityDialog(
                api: api,
                kind: kind,
                schema: api.schema,
                existing: existing,
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tap(tester, 'Open');
}

Future<void> department(WidgetTester tester) async {
  await enter(tester, 'name', 'New Computing');
  await enter(tester, 'code', 'NEW');
}

void main() {
  testWidgets('subject classes retain existing faculty and preselect subject', (
    tester,
  ) async {
    final api = FormApi();
    final subject = api.rows['subjects']!.single;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => SubjectClassesDialog(
                  api: api,
                  schema: api.schema,
                  subject: subject,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, 'Open');
    expect(find.text('Assign faculty'), findsOneWidget);
    expect(find.text('Edit class'), findsOneWidget);
    await tap(tester, 'Add class association');
    expect(find.textContaining('=Networks'), findsWidgets);
    await tap(tester, 'Cancel');
    await tap(tester, 'Close');
    expect(api.writes, isEmpty);
    expect(api.rows['offerings'], hasLength(1));
    expect(api.rows['assignments'], hasLength(1));
    expect(tester.takeException(), isNull);
  });
  testWidgets('academic form remains usable with a phone keyboard open', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final api = FormApi();
    await form(tester, api, 'years');
    await enter(tester, 'name', 'Academic year');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await tap(tester, 'Cancel');
    expect(tester.takeException(), isNull);
    expect(api.writes, isEmpty);
  });

  for (final kind in academicSetupOrder) {
    testWidgets(
      '$kind repeatedly opens and closes with Cancel, back and barrier',
      (tester) async {
        final api = FormApi();
        await form(tester, api, kind);
        await tap(tester, 'Cancel');
        await tap(tester, 'Open');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tap(tester, 'Open');
        await tester.tapAt(const Offset(8, 8));
        await tester.pumpAndSettle();
        expect(find.byType(AcademicEntityDialog), findsNothing);
        expect(tester.takeException(), isNull);
        expect(api.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'create reviews and confirms once then refreshes the management list',
    (tester) async {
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
      await tap(tester, 'Manage');
      await tap(tester, 'Create');
      await department(tester);
      await tap(tester, 'Review');
      expect(api.writes, isEmpty);
      await tap(tester, 'Back to form');
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('field-name')))
            .controller!
            .text,
        'New Computing',
      );
      await tap(tester, 'Review');
      await tap(tester, 'Confirm');
      expect(api.writes.single['code'], 'NEW');
      expect(find.text('New Computing (NEW)'), findsOneWidget);
      expect(find.text('Academic entry saved.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('edit sends changed values and keeps existing associations', (
    tester,
  ) async {
    final api = FormApi();
    await form(
      tester,
      api,
      'departments',
      existing: Map.from(api.rows['departments']!.first),
    );
    await enter(tester, 'name', 'Renamed department');
    await tap(tester, 'Review');
    await tap(tester, 'Confirm');
    expect(api.patches.single, {'name': 'Renamed department'});
    expect(api.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('faculty named selections submit IDs and filter account roles', (
    tester,
  ) async {
    final api = FormApi();
    api.rows['users']!.add({
      'id': 'faculty-2',
      'name': 'Professor Two',
      'username': 'prof2',
      'role': 'faculty',
      'active': true,
    });
    await form(tester, api, 'faculty');
    await choose(tester, 'user_id', 'Professor Two (prof2)');
    await choose(tester, 'department_id', 'Computing (CS)');
    await enter(tester, 'institutional_id', 'FAC2');
    await tap(tester, 'Review');
    await tap(tester, 'Confirm');
    expect(api.writes.single['user_id'], 'faculty-2');
    expect(
      api.writes.single['department_id'],
      api.rows['departments']!.first['id'],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'program selection follows department and clears stale selection',
    (tester) async {
      final api = FormApi();
      api.rows['departments']!.add({
        'id': 'arts',
        'name': 'Arts',
        'code': 'ART',
        'active': true,
      });
      api.rows['programs']!.add({
        'id': 'arts-program',
        'department_id': 'arts',
        'name': 'Arts degree',
        'code': 'BA',
        'active': true,
      });
      await form(tester, api, 'subjects');
      await choose(tester, 'department-filter', 'Computing (CS)');
      await choose(tester, 'program_id', 'Program (P) · Computing (CS)');
      await choose(tester, 'department-filter', 'Arts (ART)');
      final menu = tester.widget<DropdownMenu<String>>(
        find.byKey(const ValueKey('field-program_id')),
      );
      expect(menu.controller!.text, isEmpty);
      expect(menu.dropdownMenuEntries.map((e) => e.value), ['arts-program']);
      await choose(tester, 'program_id', 'Arts degree (BA) · Arts (ART)');
      await tap(tester, 'Cancel');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('batch selection follows division and clears stale selection', (
    tester,
  ) async {
    final api = FormApi();
    final first = api.rows['divisions']!.first;
    api.rows['divisions']!.add({
      ...first,
      'id': 'second-division',
      'name': 'Z',
    });
    api.rows['batches']!.add({
      'id': 'batch-z',
      'division_id': 'second-division',
      'name': 'Z1',
      'active': true,
    });
    final catalog = AcademicCatalog(api, api.schema);
    await catalog.load('offerings');
    await form(tester, api, 'offerings');
    await choose(tester, 'division_id', catalog.label('divisions', first));
    await choose(
      tester,
      'batch_id',
      catalog.label('batches', api.rows['batches']!.first),
    );
    await choose(
      tester,
      'division_id',
      catalog.label('divisions', api.rows['divisions']!.last),
    );
    final menu = tester.widget<DropdownMenu<String>>(
      find.byKey(const ValueKey('field-batch_id')),
    );
    expect(menu.controller!.text, isEmpty);
    expect(menu.dropdownMenuEntries.map((e) => e.value), ['batch-z']);
    await tap(tester, 'Cancel');
    expect(tester.takeException(), isNull);
  });

  testWidgets('validation and API rejection preserve data for correction', (
    tester,
  ) async {
    final api = FormApi()..failure = ApiException(400, 'Code is invalid');
    await form(tester, api, 'departments');
    await enter(tester, 'name', 'New Computing');
    await tap(tester, 'Review');
    expect(find.text('Code is required.'), findsOneWidget);
    await enter(tester, 'code', 'NEW');
    await tap(tester, 'Review');
    await tap(tester, 'Confirm');
    expect(find.text('Code is invalid'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('field-name')))
          .controller!
          .text,
      'New Computing',
    );
    await tap(tester, 'Review');
    await tap(tester, 'Confirm');
    expect(api.rows['departments']!.where((r) => r['code'] == 'NEW').length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('existing entity prevents duplicate POST', (tester) async {
    final api = FormApi();
    await form(tester, api, 'departments');
    await enter(tester, 'name', 'Computing again');
    await enter(tester, 'code', 'CS');
    await tap(tester, 'Review');
    await tap(tester, 'Confirm');
    expect(find.textContaining('already exists'), findsOneWidget);
    expect(api.writes, isEmpty);
  });

  testWidgets('lost creation response is reconciled without second POST', (
    tester,
  ) async {
    final api = FormApi()..loseResponse = true;
    await form(tester, api, 'departments');
    await department(tester);
    await tap(tester, 'Review');
    await tap(tester, 'Confirm');
    await tap(tester, 'Check save status');
    expect(api.writes.length, 1);
    expect(find.byType(AcademicEntityDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('navigation during async save never accesses disposed widgets', (
    tester,
  ) async {
    final api = FormApi()..pendingWrite = Completer<void>();
    await form(tester, api, 'departments');
    await department(tester);
    await tap(tester, 'Review');
    await tester.tap(find.text('Confirm'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.writes.length, 1);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(AcademicEntityDialog), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    api.pendingWrite!.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('dismissal during choice loading ignores late callbacks', (
    tester,
  ) async {
    final api = FormApi()..pendingRead = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: AcademicEntityDialog(
          api: api,
          kind: 'faculty',
          schema: api.schema,
        ),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    api.pendingRead!.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('date picker cancellation preserves the form and controllers', (
    tester,
  ) async {
    final api = FormApi();
    await form(tester, api, 'years');
    await enter(tester, 'name', 'Next academic year');
    await tester.tap(find.byKey(const ValueKey('field-starts_on')));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tap(tester, 'Cancel');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('field-name')))
          .controller!
          .text,
      'Next academic year',
    );
    await tap(tester, 'Cancel');
    expect(tester.takeException(), isNull);
  });

  testWidgets('time picker stores a valid time without raw text entry', (
    tester,
  ) async {
    final api = FormApi();
    await form(tester, api, 'timetables');
    final field = find.byKey(const ValueKey('field-starts_at'));
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(find.byType(TimePickerDialog), findsOneWidget);
    await tap(tester, 'OK');
    expect(tester.widget<TextField>(field).controller!.text, '09:00:00');
    await tap(tester, 'Cancel');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'faculty form fits a phone viewport and shows missing prerequisites',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = FormApi();
      api.rows['departments']!.clear();
      await form(tester, api, 'faculty');
      expect(find.textContaining('No available departments'), findsOneWidget);
      await tap(tester, 'Cancel');
      expect(tester.takeException(), isNull);
    },
  );
}
