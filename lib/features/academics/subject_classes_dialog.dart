// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';
import 'academic_catalog.dart';
import 'academic_entity_dialog.dart';

/// Manage class offerings without changing historical relationship identifiers.
class SubjectClassesDialog extends StatefulWidget {
  const SubjectClassesDialog({
    super.key,
    required this.api,
    required this.schema,
    required this.subject,
  });
  final ApiClient api;
  final Map<String, dynamic> schema;
  final Map<String, dynamic> subject;

  @override
  State<SubjectClassesDialog> createState() => _SubjectClassesDialogState();
}

class _SubjectClassesDialogState extends State<SubjectClassesDialog> {
  AcademicCatalog? catalog;
  String? error;
  bool busy = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final next = AcademicCatalog(widget.api, widget.schema);
      await Future.wait(['assignments', 'offerings', 'faculty'].map(next.load));
      if (mounted) {
        setState(() {
          catalog = next;
          busy = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = '$e';
          busy = false;
        });
      }
    }
  }

  Future<void> edit(
    String kind, {
    Map<String, dynamic>? existing,
    Map<String, dynamic> initial = const {},
  }) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => AcademicEntityDialog(
        api: widget.api,
        schema: widget.schema,
        kind: kind,
        existing: existing,
        initial: initial,
      ),
    );
    if (mounted && saved == true) await load();
  }

  @override
  Widget build(BuildContext context) {
    final c = catalog;
    final offers = (c?.rows['offerings'] ?? const <Map<String, dynamic>>[])
        .where((r) => r['subject_id'] == widget.subject['id']);
    return AlertDialog(
      title: Text('Classes and faculty · ${widget.subject['name']}'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Choose a division to associate its academic year and semester. Add a batch for practical classes.',
              ),
              if (busy) const LinearProgressIndicator(),
              if (error != null) ...[
                Text(error!),
                TextButton(onPressed: load, child: const Text('Retry')),
              ],
              if (!busy && c != null) ...[
                if (offers.isEmpty) const Text('No classes assigned yet.'),
                for (final offer in offers)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.label('offerings', offer),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            offer['active'] == false
                                ? 'Inactive class'
                                : 'Active class',
                          ),
                          for (final assignment
                              in (c.rows['assignments'] ?? const []).where(
                                (r) => r['offering_id'] == offer['id'],
                              ))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                c.label(
                                  'faculty',
                                  c.find('faculty', assignment['faculty_id']) ??
                                      {},
                                ),
                              ),
                              subtitle: Text(
                                '${assignment['starts_on']} – ${assignment['ends_on'] ?? 'Ongoing'}${assignment['active'] == false ? ' · Inactive' : ''}',
                              ),
                              trailing: TextButton(
                                onPressed: () =>
                                    edit('assignments', existing: assignment),
                                child: const Text('Edit'),
                              ),
                            ),
                          Wrap(
                            children: [
                              TextButton(
                                onPressed: () =>
                                    edit('offerings', existing: offer),
                                child: const Text('Edit class'),
                              ),
                              if (offer['active'] != false)
                                TextButton(
                                  onPressed: () => edit(
                                    'assignments',
                                    initial: {'offering_id': offer['id']},
                                  ),
                                  child: const Text('Assign faculty'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                FilledButton(
                  onPressed: () => edit(
                    'offerings',
                    initial: {'subject_id': widget.subject['id']},
                  ),
                  child: const Text('Add class association'),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
