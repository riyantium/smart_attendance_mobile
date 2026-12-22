// Match the existing Android Material UI until the project migrates together.
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

class RecordPage extends StatefulWidget {
  const RecordPage({super.key, required this.load, required this.title});
  final Future<List<dynamic>> Function() load;
  final String title;
  @override
  State<RecordPage> createState() => _RecordPageState();
}

class _RecordPageState extends State<RecordPage> {
  late Future<List<dynamic>> result = widget.load();
  @override
  Widget build(BuildContext context) => Column(
    children: [
      ListTile(
        title: Text(widget.title),
        trailing: IconButton(
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh),
          onPressed: () => setState(() => result = widget.load()),
        ),
      ),
      FutureBuilder<List<dynamic>>(
        future: result,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const CircularProgressIndicator();
          }
          if (snapshot.hasError) {
            return const Text(
              'Unable to load records. Check your connection and retry.',
            );
          }
          final rows = snapshot.data ?? [];
          if (rows.isEmpty) return const Text('No records yet.');
          return Column(
            children: rows
                .map(
                  (row) => Card(
                    child: ListTile(
                      title: Text(
                        '${row['name'] ?? row['subject'] ?? row['student_id'] ?? row['session_id']}',
                      ),
                      subtitle: Text(
                        [
                          '${row['role'] ?? row['method'] ?? ''}',
                          if (row['marked_at'] != null) '${row['marked_at']}',
                        ].join(' • '),
                      ),
                    ),
                  ),
                )
                .toList(),
          );
        },
      ),
    ],
  );
}
