// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';
import 'academic_catalog.dart';

/// The route owns its controllers through its entire dismissal animation.
class AcademicEntityDialog extends StatefulWidget {
  const AcademicEntityDialog({
    super.key,
    required this.api,
    required this.kind,
    required this.schema,
    this.existing,
    this.initial = const {},
  });
  final ApiClient api;
  final String kind;
  final Map<String, dynamic> schema;
  final Map<String, dynamic>? existing;
  final Map<String, dynamic> initial;
  @override
  State<AcademicEntityDialog> createState() => _AcademicEntityDialogState();
}

class _AcademicEntityDialogState extends State<AcademicEntityDialog> {
  final controllers = <String, TextEditingController>{};
  final values = <String, dynamic>{};
  final errors = <String, String>{};
  late final List<Map<String, dynamic>> fields;
  late AcademicCatalog catalog;
  bool loading = true, saving = false, reviewing = false, uncertain = false;
  String? error, department;
  bool oneTime = false;

  @override
  void initState() {
    super.initState();
    fields = (widget.schema[widget.kind] as List)
        .map((v) => Map<String, dynamic>.from(v as Map))
        .toList();
    values.addAll(widget.initial);
    values.addAll(widget.existing ?? {});
    values['active'] ??= true;
    oneTime = values['one_date'] != null;
    for (final f in fields) {
      if (f['name'] != 'active') {
        controllers[f['name'] as String] = TextEditingController(
          text: f['reference'] == null ? '${values[f['name']] ?? ''}' : '',
        );
      }
    }
    load();
  }

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
      _catalogLoaded = false;
    });
    try {
      final next = AcademicCatalog(widget.api, widget.schema);
      await next.load(widget.kind);
      if (widget.kind == 'timetables') await next.load('assignments');
      if (!mounted) return;
      catalog = next;
      _catalogLoaded = true;
      for (final f in fields.where((f) => f['reference'] != null)) {
        final row = catalog.find(f['reference'], values[f['name']]);
        if (row != null) {
          controllers[f['name']]!.text = catalog.label(f['reference'], row);
        }
      }
      setState(() => loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = 'Could not load form choices. $e';
        });
      }
    }
  }

  bool locked(Map<String, dynamic> f) =>
      widget.initial.containsKey(f['name']) ||
      widget.existing != null &&
          (f['reference'] != null ||
              ([
                    'enrollments',
                    'class_enrollments',
                    'assignments',
                  ].contains(widget.kind) &&
                  !['active', 'ends_on'].contains(f['name'])));

  List<Map<String, dynamic>> choices(Map<String, dynamic> field) {
    final ref = field['reference'] as String;
    final name = field['name'] as String;
    var rows = (catalog.rows[ref] ?? const <Map<String, dynamic>>[]).where(
      (r) => r['active'] != false || r['id'] == values[name],
    );
    if (ref == 'users') {
      rows = rows.where(
        (r) =>
            r['role'] == (widget.kind == 'faculty' ? 'faculty' : 'student') &&
            (!(catalog.rows[widget.kind] ?? []).any(
                  (p) => p['user_id'] == r['id'],
                ) ||
                values[name] == r['id']),
      );
    }
    if (ref == 'programs' && department != null) {
      rows = rows.where((r) => r['department_id'] == department);
    }
    if (ref == 'batches') {
      rows = rows.where(
        (r) =>
            values['division_id'] != null &&
            r['division_id'] == values['division_id'],
      );
    }
    if (ref == 'subjects' && values['division_id'] != null) {
      final division = catalog.find('divisions', values['division_id']);
      final semester = catalog.find('semesters', division?['semester_id']);
      rows = rows.where((r) => r['program_id'] == semester?['program_id']);
    }
    if (ref == 'faculty' && widget.kind == 'timetables') {
      final assigned = (catalog.rows['assignments'] ?? [])
          .where(
            (r) =>
                r['active'] != false &&
                r['offering_id'] == values['offering_id'],
          )
          .map((r) => r['faculty_id'])
          .toSet();
      rows = rows.where(
        (r) =>
            assigned.contains(r['id']) ||
            widget.existing != null && r['id'] == values[name],
      );
    }
    return rows.toList()
      ..sort((a, b) => catalog.label(ref, a).compareTo(catalog.label(ref, b)));
  }

  void select(String name, String? id) {
    setState(() {
      values[name] = id;
      errors.remove(name);
      // A parent change must not leave a child ID from a different class.
      for (var pass = 0; pass < fields.length; pass++) {
        for (final f in fields.where(
          (f) => f['reference'] != null && !locked(f),
        )) {
          final key = f['name'] as String;
          if (values[key] != null &&
              !choices(f).any((r) => r['id'] == values[key])) {
            values[key] = null;
            controllers[key]!.clear();
          }
        }
      }
    });
  }

  String day(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  Future<void> pickDate(String name) async {
    final date = DateTime.tryParse(controllers[name]!.text) ?? DateTime.now();
    final result = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
    );
    if (!mounted || result == null) return;
    setState(() {
      controllers[name]!.text = day(result);
      errors.remove(name);
    });
  }

  Future<void> pickTime(String name) async {
    final pieces = controllers[name]!.text.split(':');
    final initial = pieces.length >= 2
        ? TimeOfDay(
            hour: int.tryParse(pieces[0]) ?? 9,
            minute: int.tryParse(pieces[1]) ?? 0,
          )
        : const TimeOfDay(hour: 9, minute: 0);
    final result = await showTimePicker(context: context, initialTime: initial);
    if (!mounted || result == null) return;
    setState(() {
      controllers[name]!.text =
          '${result.hour.toString().padLeft(2, '0')}:${result.minute.toString().padLeft(2, '0')}:00';
      errors.remove(name);
    });
  }

  bool visible(Map<String, dynamic> f) =>
      widget.kind != 'timetables' ||
      (f['name'] != 'weekday' || !oneTime) &&
          (f['name'] != 'one_date' || oneTime);

  Map<String, dynamic>? validated() {
    errors.clear();
    final body = <String, dynamic>{'active': values['active']};
    for (final f in fields.where((f) => f['name'] != 'active')) {
      final name = f['name'] as String;
      final raw = controllers[name]!.text.trim();
      dynamic value;
      if (!visible(f)) {
        value = null;
      } else if (f['reference'] != null) {
        value = values[name];
        final choice = catalog.find(f['reference'], value);
        if (raw.isNotEmpty &&
            (choice == null || raw != catalog.label(f['reference'], choice))) {
          errors[name] = 'Select an entry from the list.';
        }
        if (raw.isEmpty) value = null;
      } else if (f['type'] == 'int') {
        value = name == 'weekday' ? values[name] : int.tryParse(raw);
        if (raw.isNotEmpty && value == null ||
            value is int && name != 'weekday' && value < 1) {
          errors[name] = 'Enter a positive whole number.';
        }
      } else {
        value = raw.isEmpty ? null : raw;
      }
      if (visible(f) &&
          (f['required'] == true ||
              name == 'one_date' && oneTime ||
              name == 'weekday' && !oneTime) &&
          value == null) {
        errors[name] = '${academicLabels[name] ?? 'This field'} is required.';
      }
      if (value is String && value.length > 200) {
        errors[name] = 'Use 200 characters or fewer.';
      }
      body[name] = value;
    }
    final start = body['starts_on'] as String?;
    final end = body['ends_on'] as String?;
    if (start != null &&
        end != null &&
        (start.compareTo(end) > 0 || widget.kind == 'years' && start == end)) {
      errors['ends_on'] = 'Choose an end date after the start date.';
    }
    if (body['starts_at'] != null &&
        body['ends_at'] != null &&
        (body['starts_at'] as String).compareTo(body['ends_at'] as String) >=
            0) {
      errors['ends_at'] = 'Choose an end time after the start time.';
    }
    if (body['one_date'] != null &&
        start != null &&
        end != null &&
        ((body['one_date'] as String).compareTo(start) < 0 ||
            (body['one_date'] as String).compareTo(end) > 0)) {
      errors['one_date'] = 'Choose a lecture date within the effective dates.';
    }
    if (errors.isNotEmpty) {
      setState(() {});
      return null;
    }
    return body;
  }

  Future<void> save() async {
    if (saving) return;
    final body = validated();
    if (body == null) {
      setState(() => reviewing = false);
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    var sent = false;
    try {
      if (widget.existing == null) {
        final existing = await catalog.fetch(widget.kind);
        if (!mounted) return;
        final duplicate = catalog.duplicate(widget.kind, body, existing);
        if (duplicate != null) {
          if (uncertain) {
            Navigator.of(context).pop(true);
            return;
          }
          throw ApiException(
            409,
            'An entry with these details already exists. Close this form and edit the existing entry.',
          );
        }
        if (uncertain) {
          setState(() {
            saving = false;
            error = 'No saved entry was found. Refresh the list before starting another creation attempt.';
          });
          return;
        }
        sent = true;
        await widget.api.academicPost('manage/${widget.kind}', body);
      } else {
        final changes = Map<String, dynamic>.from(body)
          ..removeWhere(
            (k, v) => '${widget.existing![k] ?? ''}' == '${v ?? ''}',
          );
        if (changes.isNotEmpty) {
          await widget.api.academicPatch(
            'manage/${widget.kind}/${widget.existing!['id']}',
            changes,
          );
        }
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        saving = false;
        uncertain =
            widget.existing == null &&
            sent &&
            e is ApiException &&
            (e.status == 0 || e.status >= 500);
        reviewing = uncertain;
        error = uncertain
            ? 'The save result is uncertain. Check save status before retrying to avoid duplicates.'
            : '$e';
      });
    }
  }

  Widget input(Map<String, dynamic> f) {
    final name = f['name'] as String;
    final label = academicLabels[name] ?? name.replaceAll('_', ' ');
    final required = f['required'] == true;
    final disabled = saving || locked(f);
    if (name == 'active') {
      return SwitchListTile(
        title: const Text('Active'),
        value: values['active'] as bool,
        onChanged: saving ? null : (v) => setState(() => values['active'] = v),
      );
    }
    if (f['reference'] != null) {
      final options = choices(f);
      final ref = f['reference'] as String;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownMenu<String>(
            key: ValueKey('field-$name'),
            controller: controllers[name],
            label: Text('$label${required ? ' *' : ''}'),
            width: (MediaQuery.sizeOf(context).width - 128).clamp(160.0, 360.0),
            menuHeight: 240,
            enabled: !disabled,
            enableFilter: true,
            enableSearch: true,
            requestFocusOnTap: true,
            errorText: errors[name],
            helperText: locked(f)
                ? 'This relationship is preserved for historical records.'
                : options.isEmpty
                ? (name == 'batch_id' && values['division_id'] == null
                      ? 'Choose a division first.'
                      : 'No available ${academicNames[ref]?.toLowerCase() ?? 'entries'}. Complete the prerequisites first.')
                : 'Type to search, then select a name.',
            dropdownMenuEntries: [
              for (final row in options)
                DropdownMenuEntry(
                  value: row['id'] as String,
                  label: catalog.label(ref, row),
                ),
            ],
            onSelected: (id) => select(name, id),
          ),
          if (!required && !disabled && values[name] != null)
            TextButton(
              onPressed: () {
                controllers[name]!.clear();
                select(name, null);
              },
              child: Text('Clear $label'),
            ),
        ],
      );
    }
    if (name == 'classification' || name == 'weekday') {
      final options = name == 'classification'
          ? {
              'theory': 'Theory',
              'practical': 'Practical',
              'tutorial': 'Tutorial',
            }
          : {
              '0': 'Monday',
              '1': 'Tuesday',
              '2': 'Wednesday',
              '3': 'Thursday',
              '4': 'Friday',
              '5': 'Saturday',
              '6': 'Sunday',
            };
      return DropdownMenu<String>(
        key: ValueKey('field-$name'),
        label: Text(label),
        width: (MediaQuery.sizeOf(context).width - 128).clamp(160.0, 360.0),
        enabled: !disabled,
        errorText: errors[name],
        initialSelection: values[name]?.toString(),
        dropdownMenuEntries: [
          for (final e in options.entries)
            DropdownMenuEntry(value: e.key, label: e.value),
        ],
        onSelected: (v) => setState(() {
          values[name] = name == 'weekday' ? int.tryParse(v ?? '') : v;
          controllers[name]!.text = v ?? '';
          errors.remove(name);
        }),
      );
    }
    final date = f['type'] == 'date';
    final time = f['type'] == 'time';
    return TextField(
      key: ValueKey('field-$name'),
      controller: controllers[name],
      enabled: !disabled,
      readOnly: date || time,
      keyboardType: f['type'] == 'int'
          ? TextInputType.number
          : TextInputType.text,
      decoration: InputDecoration(
        labelText: '$label${required ? ' *' : ''}',
        errorText: errors[name],
        helperText: locked(f)
            ? 'Create a new enrollment or assignment to change this value.'
            : name == 'ends_on' && !required
            ? 'Leave empty for no end date.'
            : null,
        suffixIcon: date || time
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!required &&
                      !disabled &&
                      controllers[name]!.text.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear $label',
                      onPressed: () =>
                          setState(() => controllers[name]!.clear()),
                      icon: const Icon(Icons.clear),
                    ),
                  IconButton(
                    onPressed: disabled
                        ? null
                        : () => date ? pickDate(name) : pickTime(name),
                    icon: Icon(date ? Icons.calendar_month : Icons.schedule),
                  ),
                ],
              )
            : null,
      ),
      onTap: disabled
          ? null
          : date
          ? () => pickDate(name)
          : time
          ? () => pickTime(name)
          : null,
      onChanged: (_) {
        if (errors.containsKey(name)) setState(() => errors.remove(name));
      },
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: AlertDialog(
      title: Text(
        '${reviewing
            ? 'Review'
            : widget.existing == null
            ? 'Create'
            : 'Edit'} ${academicNames[widget.kind] ?? widget.kind}',
      ),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (loading) const LinearProgressIndicator(),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(error!, key: const ValueKey('form-error')),
                ),
              if (!loading && !catalogReady)
                TextButton(
                  onPressed: load,
                  child: const Text('Retry loading choices'),
                ),
              if (!loading && catalogReady) ...[
                if (reviewing) ...[
                  const Text('Check these values before saving.'),
                  for (final f in fields.where(visible))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(academicLabels[f['name']] ?? f['name']),
                      subtitle: Text(
                        f['name'] == 'active'
                            ? values['active'] == true
                                  ? 'Active'
                                  : 'Inactive'
                            : controllers[f['name']]?.text ?? '',
                      ),
                    ),
                ] else ...[
                  if (fields.any((f) => f['reference'] == 'programs') &&
                      widget.existing == null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: DropdownMenu<String>(
                        key: const ValueKey('field-department-filter'),
                        label: const Text('Filter programs by department'),
                        requestFocusOnTap: true,
                        width: (MediaQuery.sizeOf(context).width - 128).clamp(
                          160.0,
                          360.0,
                        ),
                        enableFilter: true,
                        enableSearch: true,
                        dropdownMenuEntries: [
                          for (final r
                              in catalog.rows['departments'] ??
                                  <Map<String, dynamic>>[])
                            DropdownMenuEntry(
                              value: r['id'] as String,
                              label: catalog.label('departments', r),
                            ),
                        ],
                        onSelected: (v) {
                          department = v;
                          select('_departmentFilter', v);
                        },
                      ),
                    ),
                  if (widget.kind == 'timetables')
                    SwitchListTile(
                      title: const Text('One-time lecture'),
                      value: oneTime,
                      onChanged: saving
                          ? null
                          : (v) => setState(() {
                              oneTime = v;
                              errors.clear();
                            }),
                    ),
                  for (final f in fields.where(visible))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: input(f),
                    ),
                ],
              ],
              if (saving) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        if (reviewing && !uncertain)
          TextButton(
            onPressed: saving ? null : () => setState(() => reviewing = false),
            child: const Text('Back to form'),
          ),
        if (!loading && catalogReady)
          FilledButton(
            onPressed: saving
                ? null
                : reviewing
                ? save
                : () {
                    if (validated() != null) {
                      FocusScope.of(context).unfocus();
                      setState(() => reviewing = true);
                    }
                  },
            child: Text(
              saving
                  ? 'Saving…'
                  : uncertain
                  ? 'Check save status'
                  : reviewing
                  ? 'Confirm'
                  : 'Review',
            ),
          ),
      ],
    ),
  );

  bool get catalogReady => !loading && _catalogLoaded;
  bool _catalogLoaded = false;
}
