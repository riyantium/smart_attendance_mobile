// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';

class FacultyDashboardScreen extends StatefulWidget {
  const FacultyDashboardScreen({
    super.key,
    required this.api,
    required this.onStartSession,
    required this.onResumeSession,
    required this.onViewAllSessions,
    required this.localSession,
  });
  final ApiClient api;
  final VoidCallback onStartSession;
  final VoidCallback onResumeSession;
  final VoidCallback onViewAllSessions;
  final Map<String, dynamic>? localSession;

  @override
  State<FacultyDashboardScreen> createState() => FacultyDashboardScreenState();
}

class FacultyDashboardScreenState extends State<FacultyDashboardScreen> {
  late Future<Map<String, dynamic>> dashboard = widget.api.facultyDashboard();
  Map<String, dynamic>? loadedData;
  DateTime? lastRefresh;

  Future<void> refresh() async {
    setState(() {
      dashboard = widget.api.facultyDashboard(forceRefresh: true);
    });
    try {
      await dashboard;
      if (mounted) setState(() => lastRefresh = DateTime.now());
    } catch (_) {}
  }

  String _date(Object? value) {
    final seconds = value is num ? value.toInt() : int.tryParse('$value');
    if (seconds == null) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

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
              title: Text('Unable to load your faculty dashboard'),
              subtitle: Text('Check the connection and pull to retry.'),
            ),
            OutlinedButton.icon(
              onPressed: refresh,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        );
      }
      if (snapshot.connectionState == ConnectionState.done &&
          snapshot.hasData) {
        loadedData = snapshot.data;
      }
      final dashboardData = data!;
      final recent =
          (dashboardData['recent_sessions'] as List<dynamic>? ?? const []).take(
            10,
          );
      final active = (dashboardData['active_sessions'] as num?)?.toInt() ?? 0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (snapshot.hasError || widget.api.dashboardOffline)
            const ListTile(
              leading: Icon(Icons.cloud_off),
              title: Text('Offline — showing last successful dashboard data'),
            ),
          Text(
            'Welcome, ${dashboardData['faculty_name']}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          Text(
            'Faculty attendance overview',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: widget.onStartSession,
                icon: const Icon(Icons.add_circle_outline),
                label: const Text('Start Attendance Session'),
              ),
              if (widget.localSession != null && active > 0)
                OutlinedButton.icon(
                  onPressed: widget.onResumeSession,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Resume Active Session'),
                ),
              OutlinedButton.icon(
                onPressed: widget.onViewAllSessions,
                icon: const Icon(Icons.history),
                label: const Text('View All Sessions'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _StatCard(
                label: 'Sessions conducted',
                value: '${dashboardData['total_sessions'] ?? 0}',
              ),
              _StatCard(
                label: 'Today',
                value: '${dashboardData['sessions_today'] ?? 0}',
              ),
              _StatCard(
                label: 'Attendance records',
                value: '${dashboardData['attendance_records'] ?? 0}',
              ),
              _StatCard(
                label: 'Unique students',
                value: '${dashboardData['unique_students'] ?? 0}',
              ),
              _StatCard(
                label: 'Pending fallbacks',
                value: '${dashboardData['pending_fallbacks'] ?? 0}',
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
                    'Session status',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    'Active: ${dashboardData['active_sessions'] ?? 0} • Closed: ${dashboardData['closed_sessions'] ?? 0} • Expired: ${dashboardData['expired_sessions'] ?? 0}',
                  ),
                  Text(
                    'Backend session state is separate from local BLE advertising and secure GATT readiness.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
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
                  Text(
                    'Recent sessions',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (recent.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No sessions yet.'),
                    ),
                  ...recent.map(
                    (row) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${row['subject']}'),
                      subtitle: Text(
                        '${row['status']} • ${_date(row['opened_at'])}',
                      ),
                      trailing: Text('${row['attendance_count']} present'),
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
}

class _StatCard extends StatelessWidget {
  const _StatCard({required this.label, required this.value});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 145,
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(value, style: Theme.of(context).textTheme.headlineSmall),
            Text(label),
          ],
        ),
      ),
    ),
  );
}
