// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';

import '../../api_client.dart';

/// Academic figures exclude unassociated legacy attendance.
class AcademicHomeSummary extends StatefulWidget {
  const AcademicHomeSummary({
    super.key,
    required this.api,
    required this.role,
    required this.onOpen,
  });
  final ApiClient api;
  final String role;
  final VoidCallback onOpen;

  @override
  State<AcademicHomeSummary> createState() => _AcademicHomeSummaryState();
}

class _AcademicHomeSummaryState extends State<AcademicHomeSummary> {
  late Future<List<dynamic>> data = load();
  Timer? retryTimer;

  @override
  void initState() {
    super.initState();
    retryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && widget.api.academicOffline) refresh();
    });
  }

  @override
  void dispose() {
    retryTimer?.cancel();
    super.dispose();
  }

  Future<List<dynamic>> load() => Future.wait([
    widget.api.academicGet('analytics'),
    widget.api.academicGet('timetable'),
  ]);

  void refresh() => setState(() => data = load());

  @override
  Widget build(BuildContext context) => FutureBuilder<List<dynamic>>(
    future: data,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator();
      }
      if (snapshot.hasError) {
        final error = snapshot.error;
        return Card(
          child: ListTile(
            title: Text(
              error is ApiException && error.status == 403
                  ? 'Ask an administrator to set up your academic profile.'
                  : 'Academic summary unavailable',
            ),
            trailing: TextButton(
              onPressed: refresh,
              child: const Text('Retry'),
            ),
          ),
        );
      }
      final analytics = Map<String, dynamic>.from(snapshot.data![0] as Map);
      final timetable =
          (snapshot.data![1] is List ? snapshot.data![1] as List : const [])
              .take(3);
      final subjects = (analytics['subjects'] as List? ?? const []).take(5);
      final periods = (analytics['monthly'] as List? ?? const []).reversed
          .take(6)
          .toList()
          .reversed;
      final plan = analytics['planning'] as Map? ?? const {};
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Academic attendance',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(
                analytics['percentage'] == null
                    ? 'N/A · no finalized opportunities'
                    : '${analytics['percentage']}% · ${analytics['present']} present · ${analytics['absent']} absent',
              ),
              Text('Configured threshold ${analytics['threshold']}%'),
              if (widget.api.academicOffline)
                const Text('Offline · cached academic data'),
              if (widget.role == 'student' && analytics['total'] != 0) ...[
                Text(
                  plan['consecutive_present_needed'] == null
                      ? 'Target cannot be reached with a finite number of lectures.'
                      : 'Attend ${plan['consecutive_present_needed']} consecutive future eligible lectures to reach the threshold.',
                ),
                Text(
                  'Future misses allowed: ${plan['future_misses_allowed']}. Assumes all intervening lectures are eligible.',
                ),
              ],
              for (final s in subjects)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${s['subject']}'),
                  subtitle: Text(
                    "${s['classification']} · ${s['present']}/${s['total']}",
                  ),
                ),
              if (periods.isNotEmpty) ...[
                Text(
                  'Monthly attendance',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                for (final p in periods)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Text('${p['period']}  '),
                        Expanded(
                          child: LinearProgressIndicator(
                            value: (p['total'] as num) == 0
                                ? 0
                                : (p['present'] as num) / (p['total'] as num),
                          ),
                        ),
                        Text("  ${p['present']}/${p['total']}"),
                      ],
                    ),
                  ),
              ],
              Text(
                'Upcoming lectures',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (timetable.isEmpty)
                const Text('No lectures in the next seven days.'),
              for (final t in timetable)
                Text('${t['local_date']} · ${t['subject']} · ${t['state']}'),
              Wrap(
                children: [
                  TextButton(
                    onPressed: widget.onOpen,
                    child: const Text('Open Academics'),
                  ),
                  TextButton(
                    onPressed: refresh,
                    child: const Text('Refresh academic data'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}
