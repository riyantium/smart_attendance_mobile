// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';

class StudentHistoryScreen extends StatefulWidget {
  const StudentHistoryScreen({super.key, required this.api});
  final ApiClient api;
  @override
  State<StudentHistoryScreen> createState() => _StudentHistoryScreenState();
}

class _StudentHistoryScreenState extends State<StudentHistoryScreen> {
  late Future<List<dynamic>> records = widget.api.myAttendance();
  String subjectFilter = '';
  DateTime? dateFilter;

  Future<void> refresh() async =>
      setState(() => records = widget.api.myAttendance());

  String methodLabel(Object? method) => switch (method?.toString()) {
    'QR+BLE_GATT_ED25519' => 'Secure BLE',
    'QR+BLE_DISCOVERY_PROTOTYPE' => 'BLE Prototype',
    'FACULTY_CODE' => 'Faculty Approved',
    _ => method?.toString() ?? 'Unknown',
  };

  bool matches(Map<String, dynamic> row) {
    final subject = '${row['subject'] ?? ''}'.toLowerCase();
    if (subjectFilter.trim().isNotEmpty &&
        !subject.contains(subjectFilter.trim().toLowerCase())) {
      return false;
    }
    if (dateFilter == null) {
      return true;
    }
    final seconds = (row['marked_at'] as num?)?.toInt();
    if (seconds == null) return false;
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    return date.year == dateFilter!.year &&
        date.month == dateFilter!.month &&
        date.day == dateFilter!.day;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<dynamic>>(
    future: records,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (snapshot.hasError) {
        return Column(
          children: [
            const Text('Unable to load attendance history.'),
            OutlinedButton.icon(
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        );
      }
      final rows = (snapshot.data ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .where(matches)
          .toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Attendance history',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              IconButton(
                onPressed: refresh,
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          TextField(
            decoration: const InputDecoration(
              labelText: 'Filter by subject',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (value) => setState(() => subjectFilter = value),
          ),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                    initialDate: dateFilter ?? DateTime.now(),
                  );
                  if (picked != null && mounted) {
                    setState(() => dateFilter = picked);
                  }
                },
                icon: const Icon(Icons.event),
                label: Text(
                  dateFilter == null
                      ? 'Filter by date'
                      : '${dateFilter!.year}-${dateFilter!.month}-${dateFilter!.day}',
                ),
              ),
              if (dateFilter != null)
                TextButton(
                  onPressed: () => setState(() => dateFilter = null),
                  child: const Text('Clear date'),
                ),
            ],
          ),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No attendance records match the selected filters.'),
            ),
          ...rows.map(
            (row) => Card(
              child: ListTile(
                title: Text('${row['subject'] ?? 'Unknown subject'}'),
                subtitle: Text(
                  '${methodLabel(row['method'])} • ${_date(row['marked_at'])}',
                ),
                leading: const Icon(Icons.check_circle_outline),
              ),
            ),
          ),
        ],
      );
    },
  );

  String _date(Object? value) {
    final seconds = value is num ? value.toInt() : int.tryParse('$value');
    if (seconds == null) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }
}
