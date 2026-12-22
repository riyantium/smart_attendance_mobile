// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';
import '../../shared/record_page.dart';

/// History is read-only and deliberately independent of the live BLE session.
class FacultyRecordsScreen extends StatefulWidget {
  const FacultyRecordsScreen({super.key, required this.api});
  final ApiClient api;
  @override
  State<FacultyRecordsScreen> createState() => _FacultyRecordsScreenState();
}

class _FacultyRecordsScreenState extends State<FacultyRecordsScreen> {
  late Future<List<dynamic>> sessions = widget.api.facultySessions();
  String? selected;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      ListTile(
        title: const Text('Your attendance sessions'),
        trailing: IconButton(
          tooltip: 'Refresh sessions',
          icon: const Icon(Icons.refresh),
          onPressed: () => setState(() {
            selected = null;
            sessions = widget.api.facultySessions();
          }),
        ),
      ),
      FutureBuilder<List<dynamic>>(
        future: sessions,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const CircularProgressIndicator();
          }
          if (snapshot.hasError) {
            return const Text(
              'Unable to load sessions. Check your connection and refresh.',
            );
          }
          final rows = snapshot.data ?? [];
          if (rows.isEmpty) return const Text('No attendance sessions yet.');
          return Column(
            children: [
              DropdownButton<String>(
                isExpanded: true,
                value: selected,
                hint: const Text('Select a session'),
                items: rows.map((row) {
                  final date = DateTime.fromMillisecondsSinceEpoch(
                    (row['opened_at'] as num).toInt() * 1000,
                  ).toLocal();
                  return DropdownMenuItem<String>(
                    value: row['session_id'] as String,
                    child: Text(
                      '${row['subject']} • $date • ${row['status']}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }).toList(),
                onChanged: (value) => setState(() => selected = value),
              ),
              if (selected != null)
                RecordPage(
                  key: ValueKey(selected),
                  load: () => widget.api.attendance(selected!),
                  title: 'Session attendance',
                ),
            ],
          );
        },
      ),
    ],
  );
}
