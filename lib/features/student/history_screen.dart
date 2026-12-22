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
  List<Map<String, dynamic>>? loadedRecords;
  String subjectFilter = '';
  DateTime? dateFromFilter;
  DateTime? dateToFilter;
  String? methodFilter;
  bool newestFirst = true;
  DateTime? lastRefresh;

  Future<void> refresh() async {
    setState(() {
      records = widget.api.myAttendance();
    });
    try {
      await records;
      if (mounted) setState(() => lastRefresh = DateTime.now());
    } catch (_) {}
  }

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
    final seconds = (row['marked_at'] as num?)?.toInt();
    if (seconds == null || (dateFromFilter == null && dateToFilter == null)) {
      return dateFromFilter == null && dateToFilter == null;
    }
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    final day = DateTime(date.year, date.month, date.day);
    final from = dateFromFilter == null
        ? null
        : DateTime(dateFromFilter!.year, dateFromFilter!.month, dateFromFilter!.day);
    final to = dateToFilter == null
        ? null
        : DateTime(dateToFilter!.year, dateToFilter!.month, dateToFilter!.day)
              .add(const Duration(days: 1));
    return (from == null || !day.isBefore(from)) && (to == null || day.isBefore(to));
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<dynamic>>(
    future: records,
    builder: (context, snapshot) {
      final data = snapshot.data ?? loadedRecords;
      if (snapshot.connectionState != ConnectionState.done && data == null) {
        return const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (snapshot.hasError && data == null) {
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
      if (snapshot.hasData) {
        loadedRecords = snapshot.data!
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList();
      }
      final rows = (data ?? const [])
          .map((row) => Map<String, dynamic>.from(row))
          .where(matches)
          .where((row) => methodFilter == null || row['method'] == methodFilter)
          .toList()
        ..sort((a, b) {
          final left = (a['marked_at'] as num?)?.toInt() ?? 0;
          final right = (b['marked_at'] as num?)?.toInt() ?? 0;
          return newestFirst ? right.compareTo(left) : left.compareTo(right);
        });
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (snapshot.hasError)
            const ListTile(
              leading: Icon(Icons.cloud_off),
              title: Text('Offline — showing last successful history'),
            ),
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
            children: [
              DropdownButton<String>(
                hint: const Text('Verification method'),
                value: methodFilter,
                items: const [
                  DropdownMenuItem(value: 'QR+BLE_GATT_ED25519', child: Text('Secure BLE')),
                  DropdownMenuItem(value: 'QR+BLE_DISCOVERY_PROTOTYPE', child: Text('BLE Prototype')),
                  DropdownMenuItem(value: 'FACULTY_CODE', child: Text('Faculty Approved')),
                ],
                onChanged: (value) => setState(() => methodFilter = value),
              ),
              TextButton.icon(
                onPressed: () => setState(() => newestFirst = !newestFirst),
                icon: const Icon(Icons.sort),
                label: Text(newestFirst ? 'Newest first' : 'Oldest first'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  subjectFilter = '';
                  dateFromFilter = null;
                  dateToFilter = null;
                  methodFilter = null;
                  newestFirst = true;
                }),
                child: const Text('Clear all filters'),
              ),
            ],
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
                    initialDate: dateFromFilter ?? DateTime.now(),
                  );
                  if (picked != null && mounted) {
                    setState(() => dateFromFilter = picked);
                  }
                },
                icon: const Icon(Icons.event),
                label: Text(
                  dateFromFilter == null
                      ? 'From date'
                      : '${dateFromFilter!.year}-${dateFromFilter!.month}-${dateFromFilter!.day}',
                ),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(
                    context: context,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                    initialDate: dateToFilter ?? dateFromFilter ?? DateTime.now(),
                  );
                  if (picked != null && mounted) {
                    setState(() => dateToFilter = picked);
                  }
                },
                icon: const Icon(Icons.event_available),
                label: Text(
                  dateToFilter == null
                      ? 'To date'
                      : '${dateToFilter!.year}-${dateToFilter!.month}-${dateToFilter!.day}',
                ),
              ),
            ],
          ),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No attendance records match the selected filters.'),
            ),
          Text('${rows.length} matching record${rows.length == 1 ? '' : 's'}'),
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
          if (lastRefresh != null)
            Text('Last refreshed ${_date(lastRefresh!.millisecondsSinceEpoch ~/ 1000)}'),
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
