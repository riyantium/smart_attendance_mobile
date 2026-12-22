// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../api_client.dart';

class AcademicsScreen extends StatefulWidget {
  const AcademicsScreen({super.key, required this.api, required this.role, required this.onStart});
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
  static const channel = MethodChannel('smart_attendance/documents');
  static const reports = ['student','subject','lecture','division','batch','shortage','monthly','semester'];
  @override
  void initState() { super.initState(); load(); }

  Future<void> load() async {
    final current = ++generation;
    setState(() { loading = true; error = null; });
    try {
      if (widget.role == 'admin' && schema.isEmpty) {
        schema = Map<String, dynamic>.from(await widget.api.academicGet('manage-schema') as Map);
      }
      final filters = Uri(queryParameters: {
        ...scopeFilters,
        if (fromDate.isNotEmpty) 'from_date': fromDate,
        if (toDate.isNotEmpty) 'to_date': toDate,
        if (studentSearch.isNotEmpty) 'student_search': studentSearch,
      }).query;
      final path = switch (section) {
        'Overview' => 'analytics?$filters',
        'Timetable' => 'timetable?$filters',
        'Reports' => 'reports/$report?offset=$offset&$filters',
        'Plan lecture' => 'offerings',
        _ => 'manage/$kind?limit=50&offset=$offset&search=${Uri.encodeQueryComponent(search)}',
      };
      final result = await widget.api.academicGet(path);
      if (mounted && current == generation) setState(() { data = result; loading = false; });
    } catch (e) {
      if (mounted && current == generation) setState(() { error = '$e'; loading = false; });
    }
  }

  void change(String value) {
    setState(() { section = value; offset = 0; data = null; });
    load();
  }

  Future<void> edit([Map<String, dynamic>? row]) async {
    final fields = (schema[kind] as List).map((v) => Map<String,dynamic>.from(v as Map)).toList();
    final controllers = <String, TextEditingController>{};
    bool active = row?['active'] as bool? ?? true;
    for (final f in fields) {
      final name = f['name'] as String;
      if (name != 'active') controllers[name] = TextEditingController(text: row?[name]?.toString() ?? '');
    }
    final result = await showDialog<Map<String,dynamic>>(context: context, builder: (context) => StatefulBuilder(
      builder: (context, setDialog) => AlertDialog(
        title: Text('${row == null ? 'Create' : 'Edit'} $kind'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final f in fields)
            if (f['name'] != 'active')
              TextField(controller: controllers[f['name']], decoration: InputDecoration(
                labelText: '${f['name']}${f['required'] == true ? ' *' : ''}',
                helperText: f['reference'] == null ? '${f['type']}' : 'ID of ${f['reference']}')),
          SwitchListTile(title: const Text('Active'), value: active, onChanged: (v) => setDialog(() => active = v)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, {'active': active, for (final e in controllers.entries)
            if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim()}), child: const Text('Review')),
        ],
      ),
    ));
    for (final c in controllers.values) { c.dispose(); }
    if (result == null || !mounted) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Confirm academic changes?'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm'))],
    ));
    if (confirmed != true) return;
    try {
      if (row == null) { await widget.api.academicPost('manage/$kind', result); }
      else {
        final changes = Map<String,dynamic>.from(result)
          ..removeWhere((key, value) => row[key]?.toString() == value.toString());
        if (changes.isNotEmpty) await widget.api.academicPatch('manage/$kind/${row['id']}', changes);
      }
      await load();
    } catch (e) { if (mounted) setState(() => error = '$e'); }
  }

  Future<void> download(String format) async {
    try {
      final Uint8List bytes = await widget.api.academicExport(report, format, filters: {
        ...scopeFilters,
        if (fromDate.isNotEmpty) 'from_date': fromDate,
        if (toDate.isNotEmpty) 'to_date': toDate,
        if (studentSearch.isNotEmpty) 'student_search': studentSearch,
      });
      await channel.invokeMethod<void>('saveReport', {'bytes': bytes, 'name': 'attendance-$report.$format'});
    } catch (e) { if (mounted) setState(() => error = 'Download failed: $e'); }
  }

  Future<void> filterScope() async {
    final keys = ['year_id', 'semester_id', 'department_id', 'division_id', 'batch_id',
      'offering_id', 'student_id', 'lecture_id'];
    final fields = {for (final key in keys) key: TextEditingController(text: scopeFilters[key])};
    final apply = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Academic filters'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final key in keys) TextField(controller: fields[key], decoration: InputDecoration(labelText: key)),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Apply'))],
    ));
    if (apply == true) {
      scopeFilters.clear();
      for (final key in keys) {
        final value = fields[key]!.text.trim();
        if (value.isNotEmpty) scopeFilters[key] = value;
      }
    }
    for (final field in fields.values) { field.dispose(); }
    if (apply == true && mounted) { offset = 0; await load(); }
  }

  Future<void> startLecture(Map item) async {
    try {
      String? id = item['id'] as String?;
      if (id == null) {
        final prepared = await widget.api.academicPost('timetables/${item['timetable_id']}/prepare',
          {'local_date': item['local_date']});
        id = prepared['id'] as String;
      }
      await widget.onStart(id);
    } catch (e) { if (mounted) setState(() => error = '$e'); }
  }

  Future<void> planLecture(Map item) async {
    final day = TextEditingController(text: DateTime.now().toIso8601String().substring(0, 10));
    final time = TextEditingController(text: '09:00');
    final reason = TextEditingController();
    final faculty = TextEditingController();
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: Text('Plan ${item['subject']}'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: day, decoration: const InputDecoration(labelText: 'Date YYYY-MM-DD')),
        TextField(controller: time, decoration: const InputDecoration(labelText: 'Local time HH:MM')),
        TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason')),
        if (widget.role == 'admin') TextField(controller: faculty, decoration: const InputDecoration(labelText: 'Faculty profile ID')),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Create'))],
    ));
    final body = {'offering_id': item['id'], 'local_date': day.text.trim(), 'start_time': time.text.trim(),
      'reason': reason.text.trim(), if (widget.role == 'admin') 'faculty_id': faculty.text.trim()};
    day.dispose(); time.dispose(); reason.dispose(); faculty.dispose();
    if (confirmed != true) return;
    try { await widget.api.academicPost('lectures', body); change('Timetable'); }
    catch (e) { if (mounted) setState(() => error = '$e'); }
  }

  Future<void> lectureAction(String id, String action) async {
    final reason = TextEditingController();
    final value = TextEditingController();
    String decision = 'PRESENT';
    final confirmed = await showDialog<bool>(context: context, builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text('Confirm $action'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: reason, decoration: const InputDecoration(labelText: 'Reason')),
          if (action == 'reschedule') TextField(controller: value,
            decoration: const InputDecoration(labelText: 'New ISO timestamp with timezone offset')),
          if (action == 'corrections') ...[
            TextField(controller: value, decoration: const InputDecoration(labelText: 'Student profile ID')),
            DropdownButton<String>(value: decision, items: [for (final d in ['PRESENT','ABSENT'])
              DropdownMenuItem(value: d, child: Text(d))], onChanged: (v) => update(() => decision = v!)),
          ],
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm'))],
      ),
    ));
    final body = <String,dynamic>{'reason': reason.text.trim(),
      if (action == 'reschedule') 'starts_at': value.text.trim(),
      if (action == 'corrections') ...{'student_id': value.text.trim(), 'decision': decision}};
    reason.dispose(); value.dispose();
    if (confirmed != true) return;
    try { await widget.api.academicPost('lectures/$id/$action', body); await load(); }
    catch (e) { if (mounted) setState(() => error = '$e'); }
  }

  @override
  Widget build(BuildContext context) {
    final sections = ['Overview', 'Timetable', 'Reports', if (widget.role != 'student') 'Plan lecture',
      if (widget.role == 'admin') 'Manage'];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Academic management', style: Theme.of(context).textTheme.headlineSmall),
      Wrap(spacing: 8, children: [for (final s in sections)
        ChoiceChip(label: Text(s), selected: section == s, onSelected: (_) => change(s))]),
      if (section == 'Manage' && schema.isNotEmpty) ...[
        DropdownButton<String>(value: kind, items: [for (final k in schema.keys) DropdownMenuItem(value: k, child: Text(k))],
          onChanged: (v) { if (v != null) { setState(() { kind = v; offset = 0; search = ''; }); load(); } }),
        TextField(decoration: const InputDecoration(labelText: 'Search'), onSubmitted: (v) { search = v; offset = 0; load(); }),
        FilledButton(onPressed: () => edit(), child: const Text('Create')),
      ],
      if (section == 'Reports') ...[
        DropdownButton<String>(value: report, items: [for (final r in reports) DropdownMenuItem(value: r, child: Text(r))],
          onChanged: (v) { if (v != null) { report = v; offset = 0; load(); } }),
        Wrap(children: [for (final f in ['xlsx','csv']) TextButton(onPressed: () => download(f), child: Text('Save $f'))]),
      ],
      if (section != 'Manage') ...[
        if (section != 'Plan lecture') TextButton(onPressed: filterScope,
          child: Text('Academic filters (${scopeFilters.length})')),
        TextField(decoration: const InputDecoration(labelText: 'From date (YYYY-MM-DD)'),
          onSubmitted: (v) { fromDate = v.trim(); offset = 0; load(); }),
        TextField(decoration: const InputDecoration(labelText: 'To date (YYYY-MM-DD)'),
          onSubmitted: (v) { toDate = v.trim(); offset = 0; load(); }),
        if (widget.role != 'student' && section != 'Timetable')
          TextField(decoration: const InputDecoration(labelText: 'Student search'),
            onSubmitted: (v) { studentSearch = v.trim(); offset = 0; load(); }),
      ],
      if (loading) const LinearProgressIndicator(),
      if (widget.api.academicOffline) const Text('Offline · showing cached academic data'),
      if (error != null) ListTile(title: Text(error!), trailing: TextButton(onPressed: load, child: const Text('Retry'))),
      if (!loading && data is Map && section == 'Overview') ...[
        Card(child: ListTile(title: Text(data['percentage'] == null ? 'Attendance N/A' : "${data['percentage']}% attendance"),
          subtitle: Text("Eligible ${data['total']} · Present ${data['present']} · Absent ${data['absent']} · Threshold ${data['threshold']}%"))),
        for (final s in (data['subjects'] as List)) ListTile(title: Text('${s['subject']}'), subtitle: Text("${s['classification']} · ${s['present']}/${s['total']}")),
        if (data['overview'] is Map && (data['overview'] as Map).isNotEmpty)
          Text('Active entities: ${data['overview']}'),
        if (widget.role == 'student') ...[
          Text(data['total'] == 0 ? 'Planning needs at least one finalized eligible lecture.' :
            data['planning']['consecutive_present_needed'] == null ? 'The configured target is unreachable in a finite number of lectures.' :
            'Attend ${data['planning']['consecutive_present_needed']} consecutive future eligible lectures to reach the configured threshold.'),
          if (data['total'] != 0) Text('Future misses allowed: ${data['planning']['future_misses_allowed']}. Assumes all future lectures are eligible.'),
        ],
        for (final period in ['weekly', 'monthly']) ...[
          Text('$period trends', style: Theme.of(context).textTheme.titleMedium),
          for (final p in (data[period] as List? ?? const []).reversed.take(12))
            Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(children: [
              Text('${p['period']}  '),
              Expanded(child: LinearProgressIndicator(value: (p['total'] as num) == 0 ? 0 :
                (p['present'] as num) / (p['total'] as num))),
              Text("  ${p['present']}/${p['total']}"),
            ])),
        ],
      ],
      if (!loading && data is List) ...[
        if ((data as List).isEmpty) const Text('No academic entries yet.'),
        for (final item in data as List) Card(child: ListTile(
          title: Text('${item['name'] ?? item['subject'] ?? item['student_id'] ?? item['id']}'),
          subtitle: Text(section == 'Timetable' ? "${item['local_date']} · ${item['state']}" : '${item['id']}'),
          trailing: section == 'Plan lecture' ? TextButton(onPressed: () => planLecture(item as Map), child: const Text('Plan'))
            : section == 'Manage' ? TextButton(onPressed: () => edit(Map<String,dynamic>.from(item)), child: const Text('Edit'))
            : section == 'Timetable' && widget.role != 'student' && item['state'] == 'PLANNED'
              ? PopupMenuButton<String>(onSelected: (action) {
                  if (action == 'start') { startLecture(item as Map); }
                  else { lectureAction(item['id'] as String, action); }
                }, itemBuilder: (_) => [
                  if (widget.role == 'faculty') const PopupMenuItem(value: 'start', child: Text('Start')),
                  const PopupMenuItem(value: 'cancel', child: Text('Cancel lecture')),
                  const PopupMenuItem(value: 'reschedule', child: Text('Reschedule')),
                ])
            : section == 'Timetable' && widget.role == 'faculty' && item['state'] == 'SCHEDULED'
              ? TextButton(onPressed: () => startLecture(item as Map), child: const Text('Start')) : null)),
      ],
      if (!loading && section == 'Reports' && data is Map)
        for (final row in data['rows'] as List) ListTile(title: Text('${row['student_name'] ?? ''} · ${row['subject'] ?? report}'),
          subtitle: Text("${row['present']}/${row['total']} · ${row['percentage']}%"),
          trailing: report == 'lecture' && widget.role != 'student'
            ? TextButton(onPressed: () => lectureAction(row['lecture_id'] as String, 'corrections'), child: const Text('Correct')) : null),
      if (section == 'Manage' || section == 'Reports') Wrap(children: [
        TextButton(onPressed: offset == 0 ? null : () { offset = (offset - 50).clamp(0, 1 << 30); load(); }, child: const Text('Previous')),
        TextButton(onPressed: () { offset += 50; load(); }, child: const Text('Next')),
      ]),
      TextButton(onPressed: load, child: const Text('Refresh')),
    ]);
  }
}
