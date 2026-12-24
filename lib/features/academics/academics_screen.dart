// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api_client.dart';
import 'academic_catalog.dart';
import 'academic_entity_dialog.dart';
import 'academic_value_dialog.dart';
import 'subject_classes_dialog.dart';

class AcademicsScreen extends StatefulWidget {
  const AcademicsScreen({
    super.key,
    required this.api,
    required this.role,
    required this.onStart,
  });
  final ApiClient api;
  final String role;
  final Future<void> Function(String) onStart;
  @override
  State<AcademicsScreen> createState() => _AcademicsScreenState();
}

class _AcademicsScreenState extends State<AcademicsScreen> {
  String section = 'Overview';
  String kind = 'departments';
  String report = 'student';
  int offset = 0;
  String search = '';
  String fromDate = '';
  String toDate = '';
  String studentSearch = '';
  final scopeFilters = <String, String>{};
  String? error;
  dynamic data;
  Map<String, dynamic> schema = {};
  bool loading = true;
  int generation = 0;
  bool editing = false;
  AcademicCatalog? managementCatalog;
  Timer? offlineRetry;
  static const channel = MethodChannel('smart_attendance/documents');
  static const reports = [
    'student',
    'subject',
    'lecture',
    'division',
    'batch',
    'shortage',
    'monthly',
    'semester',
  ];
  @override
  void initState() {
    super.initState();
    load();
    offlineRetry = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted &&
          !loading &&
          widget.api.academicOffline &&
          (section == 'Overview' || section == 'Timetable')) {
        load();
      }
    });
  }

  @override
  void dispose() {
    offlineRetry?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    if (!mounted) return;
    final current = ++generation;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (widget.role == 'admin' && schema.isEmpty) {
        schema = Map<String, dynamic>.from(
          await widget.api.academicGet('manage-schema') as Map,
        );
      }
      final filters = Uri(
        queryParameters: {
          ...scopeFilters,
          if (fromDate.isNotEmpty) 'from_date': fromDate,
          if (toDate.isNotEmpty) 'to_date': toDate,
          if (studentSearch.isNotEmpty) 'student_search': studentSearch,
        },
      ).query;
      final path = switch (section) {
        'Overview' => 'analytics?$filters',
        'Timetable' => 'timetable?$filters',
        'Reports' => 'reports/$report?offset=$offset&$filters',
        'Plan lecture' => 'offerings',
        _ =>
          'manage/$kind?limit=50&offset=$offset&search=${Uri.encodeQueryComponent(search)}',
      };
      final result = await widget.api.academicGet(path);
      AcademicCatalog? names;
      if (section == 'Manage' && current == generation) {
        names = AcademicCatalog(widget.api, schema);
        await names.loadReferences(kind);
      }
      if (mounted && current == generation) {
        setState(() {
          data = result;
          managementCatalog = names;
          loading = false;
        });
      }
    } catch (e) {
      if (mounted && current == generation) {
        setState(() {
          error = '$e';
          loading = false;
        });
      }
    }
  }

  void change(String value) {
    setState(() {
      section = value;
      offset = 0;
      data = null;
    });
    load();
  }

  Future<void> edit([Map<String, dynamic>? row]) async {
    if (editing) return;
    setState(() => editing = true);
    final entity = kind;
    final api = widget.api;
    final fields = Map<String, dynamic>.from(schema);
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => AcademicEntityDialog(
        api: api,
        kind: entity,
        schema: fields,
        existing: row,
      ),
    );
    if (!mounted) return;
    setState(() => editing = false);
    if (saved == true) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Academic entry saved.')));
      await load();
    }
  }

  Future<void> subjectClasses(Map<String, dynamic> subject) async {
    await showDialog<void>(
      context: context,
      builder: (_) => SubjectClassesDialog(
        api: widget.api,
        schema: schema,
        subject: subject,
      ),
    );
    if (mounted) await load();
  }

  Future<void> download(String format) async {
    try {
      final Uint8List bytes = await widget.api.academicExport(
        report,
        format,
        filters: {
          ...scopeFilters,
          if (fromDate.isNotEmpty) 'from_date': fromDate,
          if (toDate.isNotEmpty) 'to_date': toDate,
          if (studentSearch.isNotEmpty) 'student_search': studentSearch,
        },
      );
      await channel.invokeMethod<void>('saveReport', {
        'bytes': bytes,
        'name': 'attendance-$report.$format',
      });
    } catch (e) {
      if (mounted) setState(() => error = 'Download failed: $e');
    }
  }

  Future<void> filterScope() async {
    try {
      final fields = <AcademicValueField>[];
      if (widget.role == 'admin') {
        final catalog = AcademicCatalog(widget.api, schema);
        await Future.wait(
          ['offerings', 'students', 'batches'].map(catalog.load),
        );
        for (final entry in {
          'year_id': 'years',
          'semester_id': 'semesters',
          'department_id': 'departments',
          'division_id': 'divisions',
          'batch_id': 'batches',
          'offering_id': 'offerings',
          'student_id': 'students',
        }.entries) {
          fields.add(
            AcademicValueField(
              entry.key,
              academicLabels[entry.key]!,
              required: false,
              initial: scopeFilters[entry.key] ?? '',
              choices: {
                for (final r
                    in catalog.rows[entry.value] ?? <Map<String, dynamic>>[])
                  r['id'] as String: catalog.label(entry.value, r),
              },
            ),
          );
        }
      } else {
        final offers = await widget.api.academicGet('offerings') as List;
        fields.add(
          AcademicValueField(
            'offering_id',
            'Subject offering',
            required: false,
            initial: scopeFilters['offering_id'] ?? '',
            choices: {
              for (final r in offers) r['id'] as String: '${r['subject']}',
            },
          ),
        );
      }
      if (!mounted) return;
      final result = await showDialog<Map<String, String>>(
        context: context,
        builder: (_) => AcademicValueDialog(
          title: 'Academic filters',
          fields: fields,
          submit: 'Apply',
        ),
      );
      if (!mounted || result == null) return;
      scopeFilters
        ..clear()
        ..addAll(result..removeWhere((k, v) => v.isEmpty));
      offset = 0;
      await load();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> startLecture(Map item) async {
    try {
      String? id = item['id'] as String?;
      if (id == null) {
        final prepared = await widget.api.academicPost(
          'timetables/${item['timetable_id']}/prepare',
          {'local_date': item['local_date']},
        );
        id = prepared['id'] as String;
      }
      await widget.onStart(id);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> planLecture(Map item) async {
    try {
      final fields = <AcademicValueField>[
        AcademicValueField(
          'local_date',
          'Lecture date',
          type: 'date',
          initial: DateTime.now().toIso8601String().substring(0, 10),
        ),
        const AcademicValueField(
          'start_time',
          'Start time (institution timezone)',
          type: 'time',
          initial: '09:00',
        ),
        const AcademicValueField('reason', 'Reason for additional lecture'),
      ];
      if (widget.role == 'admin') {
        final catalog = AcademicCatalog(widget.api, schema);
        await catalog.load('assignments');
        final assigned = (catalog.rows['assignments'] ?? [])
            .where(
              (r) => r['offering_id'] == item['id'] && r['active'] != false,
            )
            .map((r) => r['faculty_id'])
            .toSet();
        fields.add(
          AcademicValueField(
            'faculty_id',
            'Faculty member',
            choices: {
              for (final r
                  in catalog.rows['faculty'] ?? <Map<String, dynamic>>[])
                if (assigned.contains(r['id']))
                  r['id'] as String: catalog.label('faculty', r),
            },
          ),
        );
      }
      if (!mounted) return;
      final body = await showDialog<Map<String, String>>(
        context: context,
        builder: (_) => AcademicValueDialog(
          title: 'Plan ${item['subject']}',
          fields: fields,
          submit: 'Create',
        ),
      );
      if (!mounted || body == null) return;
      await widget.api.academicPost('lectures', {
        'offering_id': item['id'],
        ...body,
      });
      if (mounted) change('Timetable');
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> lectureAction(String id, String action, {Map? student}) async {
    final fields = <AcademicValueField>[
      const AcademicValueField('reason', 'Reason'),
    ];
    if (action == 'reschedule') {
      fields.addAll([
        AcademicValueField(
          'date',
          'New date on this phone',
          type: 'date',
          initial: DateTime.now().toIso8601String().substring(0, 10),
        ),
        const AcademicValueField(
          'time',
          'New time on this phone',
          type: 'time',
          initial: '09:00',
        ),
      ]);
    }
    if (action == 'corrections') {
      fields.add(
        const AcademicValueField(
          'decision',
          'Attendance decision',
          initial: 'PRESENT',
          choices: {'PRESENT': 'Present', 'ABSENT': 'Absent'},
        ),
      );
    }
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => AcademicValueDialog(
        title: action == 'corrections'
            ? 'Correct attendance for ${student?['student_name'] ?? 'student'}'
            : 'Confirm $action',
        fields: fields,
        submit: 'Confirm',
      ),
    );
    if (!mounted || result == null) return;
    final body = <String, dynamic>{
      'reason': result['reason'],
      if (action == 'reschedule')
        'starts_at': DateTime.parse("${result['date']}T${result['time']}")
            .toUtc()
            .toIso8601String(),
      if (action == 'corrections') ...{
        'student_id': student?['student_id'],
        'decision': result['decision'],
      },
    };
    try {
      await widget.api.academicPost('lectures/$id/$action', body);
      await load();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final sections = [
      'Overview',
      'Timetable',
      'Reports',
      if (widget.role != 'student') 'Plan lecture',
      if (widget.role == 'admin') 'Manage',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Academic management',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final s in sections)
              ChoiceChip(
                label: Text(s),
                selected: section == s,
                onSelected: (_) => change(s),
              ),
          ],
        ),
        if (section == 'Manage' && schema.isNotEmpty) ...[
          DropdownButton<String>(
            value: kind,
            items: [
              for (final k in schema.keys.where((k) => k != 'offerings'))
                DropdownMenuItem(value: k, child: Text(academicNames[k] ?? k)),
            ],
            onChanged: (v) {
              if (v != null) {
                setState(() {
                  kind = v;
                  offset = 0;
                  search = '';
                });
                load();
              }
            },
          ),
          TextField(
            decoration: const InputDecoration(labelText: 'Search'),
            onSubmitted: (v) {
              search = v;
              offset = 0;
              load();
            },
          ),
          ExpansionTile(
            title: const Text('Academic setup guide'),
            children: [
              const ListTile(
                title: Text(
                  'Create user accounts in User Management before linking student or faculty profiles.',
                ),
              ),
              for (var i = 0; i < academicSetupOrder.length; i++)
                ListTile(
                  dense: true,
                  title: Text(
                    '${i + 1}. ${academicNames[academicSetupOrder[i]]}',
                  ),
                ),
              const ListTile(
                title: Text(
                  'Use Subjects → Classes & faculty to add class associations and assign faculty. Complete class enrollment before subject enrollment, then create timetables.',
                ),
              ),
            ],
          ),
          FilledButton(
            onPressed: editing || loading ? null : () => edit(),
            child: const Text('Create'),
          ),
        ],
        if (section == 'Reports') ...[
          DropdownButton<String>(
            value: report,
            items: [
              for (final r in reports)
                DropdownMenuItem(value: r, child: Text(r)),
            ],
            onChanged: (v) {
              if (v != null) {
                report = v;
                offset = 0;
                load();
              }
            },
          ),
          Wrap(
            children: [
              for (final f in ['xlsx', 'csv'])
                TextButton(
                  onPressed: () => download(f),
                  child: Text('Save $f'),
                ),
            ],
          ),
        ],
        if (section != 'Manage') ...[
          if (section != 'Plan lecture')
            TextButton(
              onPressed: filterScope,
              child: Text('Academic filters (${scopeFilters.length})'),
            ),
          TextField(
            decoration: const InputDecoration(
              labelText: 'From date (YYYY-MM-DD)',
            ),
            onSubmitted: (v) {
              fromDate = v.trim();
              offset = 0;
              load();
            },
          ),
          TextField(
            decoration: const InputDecoration(
              labelText: 'To date (YYYY-MM-DD)',
            ),
            onSubmitted: (v) {
              toDate = v.trim();
              offset = 0;
              load();
            },
          ),
          if (widget.role != 'student' && section != 'Timetable')
            TextField(
              decoration: const InputDecoration(labelText: 'Student search'),
              onSubmitted: (v) {
                studentSearch = v.trim();
                offset = 0;
                load();
              },
            ),
        ],
        if (loading) const LinearProgressIndicator(),
        if (widget.api.academicOffline)
          const Text('Offline · showing cached academic data'),
        if (error != null)
          ListTile(
            title: Text(error!),
            trailing: TextButton(onPressed: load, child: const Text('Retry')),
          ),
        if (!loading && data is Map && section == 'Overview') ...[
          Card(
            child: ListTile(
              title: Text(
                data['percentage'] == null
                    ? 'Attendance N/A'
                    : "${data['percentage']}% attendance",
              ),
              subtitle: Text(
                "Eligible ${data['total']} · Present ${data['present']} · Absent ${data['absent']} · Threshold ${data['threshold']}%",
              ),
            ),
          ),
          for (final s in (data['subjects'] as List))
            ListTile(
              title: Text('${s['subject']}'),
              subtitle: Text(
                "${s['classification']} · ${s['present']}/${s['total']}",
              ),
            ),
          if (data['overview'] is Map && (data['overview'] as Map).isNotEmpty)
            Text('Active entities: ${data['overview']}'),
          if (widget.role == 'student') ...[
            Text(
              data['total'] == 0
                  ? 'Planning needs at least one finalized eligible lecture.'
                  : data['planning']['consecutive_present_needed'] == null
                  ? 'The configured target is unreachable in a finite number of lectures.'
                  : 'Attend ${data['planning']['consecutive_present_needed']} consecutive future eligible lectures to reach the configured threshold.',
            ),
            if (data['total'] != 0)
              Text(
                'Future misses allowed: ${data['planning']['future_misses_allowed']}. Assumes all future lectures are eligible.',
              ),
          ],
          for (final period in ['weekly', 'monthly']) ...[
            Text(
              '$period trends',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final p in (data[period] as List? ?? const []).reversed.take(
              12,
            ))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Text('${p['period']}  '),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: (p['total'] as num) == 0
                            ? 0
                            : (p['present'] as num) / (p['total'] as num),
                      ),
                    ),
                    Text("  ${p['present']}/${p['total']}"),
                  ],
                ),
              ),
          ],
        ],
        if (!loading && data is List) ...[
          if ((data as List).isEmpty) const Text('No academic entries yet.'),
          for (final item in data as List)
            Card(
              child: ListTile(
                title: Text(
                  section == 'Manage' && managementCatalog != null
                      ? managementCatalog!.label(
                          kind,
                          Map<String, dynamic>.from(item as Map),
                        )
                      : '${item['name'] ?? item['subject'] ?? 'Academic entry'}',
                ),
                subtitle: Text(
                  section == 'Timetable'
                      ? "${item['local_date']} · ${item['state']}"
                      : item['active'] == false
                      ? 'Inactive'
                      : 'Active',
                ),
                trailing: section == 'Plan lecture'
                    ? TextButton(
                        onPressed: () => planLecture(item as Map),
                        child: const Text('Plan'),
                      )
                    : section == 'Manage'
                    ? Wrap(
                        children: [
                          if (kind == 'subjects')
                            TextButton(
                              onPressed: () => subjectClasses(
                                Map<String, dynamic>.from(item),
                              ),
                              child: const Text('Classes & faculty'),
                            ),
                          TextButton(
                            onPressed: () =>
                                edit(Map<String, dynamic>.from(item)),
                            child: const Text('Edit'),
                          ),
                        ],
                      )
                    : section == 'Timetable' &&
                          widget.role != 'student' &&
                          item['state'] == 'PLANNED'
                    ? PopupMenuButton<String>(
                        onSelected: (action) {
                          if (action == 'start') {
                            startLecture(item as Map);
                          } else {
                            lectureAction(item['id'] as String, action);
                          }
                        },
                        itemBuilder: (_) => [
                          if (widget.role == 'faculty')
                            const PopupMenuItem(
                              value: 'start',
                              child: Text('Start'),
                            ),
                          const PopupMenuItem(
                            value: 'cancel',
                            child: Text('Cancel lecture'),
                          ),
                          const PopupMenuItem(
                            value: 'reschedule',
                            child: Text('Reschedule'),
                          ),
                        ],
                      )
                    : section == 'Timetable' &&
                          widget.role == 'faculty' &&
                          item['state'] == 'SCHEDULED'
                    ? TextButton(
                        onPressed: () => startLecture(item as Map),
                        child: const Text('Start'),
                      )
                    : null,
              ),
            ),
        ],
        if (!loading && section == 'Reports' && data is Map)
          for (final row in data['rows'] as List)
            ListTile(
              title: Text(
                '${row['student_name'] ?? ''} · ${row['subject'] ?? report}',
              ),
              subtitle: Text(
                "${row['present']}/${row['total']} · ${row['percentage']}%",
              ),
              trailing: report == 'lecture' && widget.role != 'student'
                  ? TextButton(
                      onPressed: () => lectureAction(
                        row['lecture_id'] as String,
                        'corrections',
                        student: row as Map,
                      ),
                      child: const Text('Correct'),
                    )
                  : null,
            ),
        if (section == 'Manage' || section == 'Reports')
          Wrap(
            children: [
              TextButton(
                onPressed: offset == 0
                    ? null
                    : () {
                        offset = (offset - 50).clamp(0, 1 << 30);
                        load();
                      },
                child: const Text('Previous'),
              ),
              TextButton(
                onPressed: () {
                  offset += 50;
                  load();
                },
                child: const Text('Next'),
              ),
            ],
          ),
        TextButton(onPressed: load, child: const Text('Refresh')),
      ],
    );
  }
}
