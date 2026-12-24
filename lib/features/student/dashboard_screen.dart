// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';

class StudentDashboardScreen extends StatefulWidget {
  const StudentDashboardScreen({
    super.key,
    required this.api,
    required this.onMarkAttendance,
    required this.onViewAll,
  });
  final ApiClient api;
  final VoidCallback onMarkAttendance;
  final VoidCallback onViewAll;

  @override
  State<StudentDashboardScreen> createState() => StudentDashboardScreenState();
}

class StudentDashboardScreenState extends State<StudentDashboardScreen> {
  late Future<Map<String, dynamic>> dashboard = widget.api.studentDashboard();
  Map<String, dynamic>? loadedData;
  DateTime? lastRefresh;

  Future<void> refresh() async {
    setState(() {
      dashboard = widget.api.studentDashboard(forceRefresh: true);
    });
    try {
      await dashboard;
      if (mounted) setState(() => lastRefresh = DateTime.now());
    } catch (_) {}
  }

  String methodLabel(Object? method) => switch (method?.toString()) {
    'QR+BLE_GATT_ED25519' => 'Secure BLE',
    'QR+BLE_DISCOVERY_PROTOTYPE' => 'BLE Prototype',
    'FACULTY_CODE' => 'Faculty Approved',
    _ => method?.toString() ?? 'Unknown',
  };

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
    future: dashboard,
    builder: (context, snapshot) {
      final data = snapshot.hasError ? null : snapshot.data ?? loadedData;
      if (snapshot.hasError) loadedData = null;
      if (snapshot.connectionState != ConnectionState.done && data == null) {
        return const Padding(
          padding: EdgeInsets.all(48),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (snapshot.hasError && data == null) {
        return Column(
          children: [
            const ListTile(
              title: Text('Unable to load your dashboard'),
              subtitle: Text('Check the connection and pull to retry.'),
            ),
            Center(
              child: OutlinedButton.icon(
                onPressed: refresh,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ),
          ],
        );
      }
      if (snapshot.hasData) loadedData = snapshot.data;
      final dashboardData = data!;
      final records = (dashboardData['records'] as List<dynamic>? ?? const [])
          .take(5)
          .toList();
      final counts = Map<String, dynamic>.from(
        dashboardData['subject_counts'] as Map? ?? const {},
      );
      return Column(
        children: [
          if (snapshot.hasError || widget.api.dashboardOffline)
            const ListTile(
              leading: Icon(Icons.cloud_off),
              title: Text('Offline — showing last successful dashboard data'),
            ),
          Text(
            'Welcome, ${dashboardData['student_name']}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 4),
          Text(
            'Student attendance overview',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: widget.onMarkAttendance,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Mark Attendance'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _StatCard(
                  label: 'Sessions attended',
                  value: '${dashboardData['total_sessions'] ?? 0}',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _StatCard(
                  label: 'This week',
                  value: '${dashboardData['sessions_this_week'] ?? 0}',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'By subject',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (counts.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No attendance records yet.'),
                    ),
                  ...counts.entries.map(
                    (entry) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(entry.key),
                      trailing: Text('${entry.value}'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Recent attendance',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      TextButton(
                        onPressed: widget.onViewAll,
                        child: const Text('View All Attendance'),
                      ),
                    ],
                  ),
                  if (records.isEmpty) const Text('No attendance records yet.'),
                  ...records.map(
                    (row) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${row['subject']}'),
                      subtitle: Text(methodLabel(row['method'])),
                      trailing: Text(_date(row['marked_at'])),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (lastRefresh != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Last refreshed ${_date(lastRefresh!.millisecondsSinceEpoch ~/ 1000)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      );
    },
  );

  String _date(Object? value) {
    final seconds = value is DateTime
        ? value.millisecondsSinceEpoch ~/ 1000
        : int.tryParse('$value');
    if (seconds == null) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({required this.label, required this.value});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: Theme.of(context).textTheme.headlineMedium),
          Text(label),
        ],
      ),
    ),
  );
}
