// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

class AcademicValueField {
  const AcademicValueField(
    this.name,
    this.label, {
    this.initial = '',
    this.type = 'text',
    this.required = true,
    this.choices,
  });
  final String name, label, initial, type;
  final bool required;
  final Map<String, String>? choices;
}

/// Shared route-owned controls for filters, lecture planning and corrections.
class AcademicValueDialog extends StatefulWidget {
  const AcademicValueDialog({
    super.key,
    required this.title,
    required this.fields,
    required this.submit,
  });
  final String title, submit;
  final List<AcademicValueField> fields;
  @override
  State<AcademicValueDialog> createState() => _AcademicValueDialogState();
}

class _AcademicValueDialogState extends State<AcademicValueDialog> {
  final controllers = <String, TextEditingController>{};
  final selected = <String, String>{};
  final errors = <String, String>{};
  @override
  void initState() {
    super.initState();
    for (final field in widget.fields) {
      controllers[field.name] = TextEditingController(
        text: field.choices?[field.initial] ?? field.initial,
      );
      if (field.choices != null && field.initial.isNotEmpty) {
        selected[field.name] = field.initial;
      }
    }
  }

  @override
  void dispose() {
    for (final c in controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> pick(AcademicValueField field) async {
    String? value;
    if (field.type == 'date') {
      final d = await showDatePicker(
        context: context,
        initialDate:
            DateTime.tryParse(controllers[field.name]!.text) ?? DateTime.now(),
        firstDate: DateTime(1900),
        lastDate: DateTime(2200),
      );
      if (d != null) value = d.toIso8601String().substring(0, 10);
    } else {
      final t = await showTimePicker(
        context: context,
        initialTime: const TimeOfDay(hour: 9, minute: 0),
      );
      if (t != null) {
        value =
            '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
      }
    }
    if (mounted && value != null) {
      setState(() => controllers[field.name]!.text = value!);
    }
  }

  void submit() {
    errors.clear();
    final result = <String, String>{};
    for (final f in widget.fields) {
      final text = controllers[f.name]!.text.trim();
      if (f.required && text.isEmpty) {
        errors[f.name] = '${f.label} is required.';
      }
      if (f.choices != null &&
          text.isNotEmpty &&
          f.choices![selected[f.name]] != text) {
        errors[f.name] = 'Select a name from the list.';
      }
      result[f.name] = text.isEmpty
          ? ''
          : f.choices == null
          ? text
          : selected[f.name] ?? '';
    }
    if (errors.isNotEmpty) {
      setState(() {});
      return;
    }
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final f in widget.fields)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: f.choices != null
                  ? DropdownMenu<String>(
                      controller: controllers[f.name],
                      label: Text(f.label),
                      width: (MediaQuery.sizeOf(context).width - 128).clamp(
                        160.0,
                        360.0,
                      ),
                      enableFilter: true,
                      requestFocusOnTap: true,
                      enableSearch: true,
                      errorText: errors[f.name],
                      dropdownMenuEntries: [
                        for (final e in f.choices!.entries)
                          DropdownMenuEntry(value: e.key, label: e.value),
                      ],
                      onSelected: (v) {
                        if (v != null) selected[f.name] = v;
                      },
                    )
                  : TextField(
                      controller: controllers[f.name],
                      readOnly: f.type == 'date' || f.type == 'time',
                      decoration: InputDecoration(
                        labelText: f.label,
                        errorText: errors[f.name],
                      ),
                      onTap: f.type == 'text' ? null : () => pick(f),
                    ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: submit, child: Text(widget.submit)),
    ],
  );
}
