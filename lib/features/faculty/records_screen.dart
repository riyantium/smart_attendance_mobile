// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';

/// Read-only historical records. It never changes the active BLE session.
class FacultyRecordsScreen extends StatefulWidget {
  const FacultyRecordsScreen({super.key, required this.api, this.closeSession});
  final ApiClient api;
  final Future<void> Function(String)? closeSession;
  @override
  State<FacultyRecordsScreen> createState() => _FacultyRecordsScreenState();
}

class _FacultyRecordsScreenState extends State<FacultyRecordsScreen> {
  late Future<List<dynamic>> sessions = widget.api.facultySessions();
  List<Map<String, dynamic>>? loadedSessions;
  String? selected;
  String search = '';
  String? statusFilter;
  bool newestFirst = true;
  DateTime? lastRefresh;

  Future<void> refresh() async {
    setState(() {
      selected = null;
      sessions = widget.api.facultySessions();
    });
    try {
      await sessions;
      if (mounted) setState(() => lastRefresh = DateTime.now());
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ListTile(
        title: const Text('Your attendance sessions'),
        trailing: IconButton(
          tooltip: 'Refresh sessions',
          icon: const Icon(Icons.refresh),
          onPressed: refresh,
        ),
      ),
      TextField(
        decoration: const InputDecoration(
          labelText: 'Search sessions by subject',
          prefixIcon: Icon(Icons.search),
        ),
        onChanged: (value) => setState(() => search = value),
      ),
      Wrap(
        spacing: 8,
        children: [
          DropdownButton<String>(
            hint: const Text('Session status'),
            value: statusFilter,
            items: const [
              DropdownMenuItem(value: 'active', child: Text('Active')),
              DropdownMenuItem(value: 'closed', child: Text('Closed')),
              DropdownMenuItem(value: 'expired', child: Text('Expired')),
            ],
            onChanged: (value) => setState(() => statusFilter = value),
          ),
          TextButton.icon(
            onPressed: () => setState(() => newestFirst = !newestFirst),
            icon: const Icon(Icons.sort),
            label: Text(newestFirst ? 'Newest first' : 'Oldest first'),
          ),
          TextButton(
            onPressed: () => setState(() {
              search = '';
              statusFilter = null;
              newestFirst = true;
            }),
            child: const Text('Clear all filters'),
          ),
        ],
      ),
      FutureBuilder<List<dynamic>>(
        future: sessions,
        builder: (context, snapshot) {
          final source = snapshot.data ?? loadedSessions;
          if (snapshot.connectionState != ConnectionState.done &&
              source == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError && source == null) {
            return Column(
              children: [
                const Text('Unable to load sessions. Check your connection.'),
                OutlinedButton.icon(
                  onPressed: refresh,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ],
            );
          }
          if (snapshot.hasData) {
            loadedSessions = snapshot.data!
                .whereType<Map>()
                .map((row) => Map<String, dynamic>.from(row))
                .toList();
          }
          final rows =
              (source ?? const [])
                  .map((row) => Map<String, dynamic>.from(row))
                  .where((row) {
                    final subject = '${row['subject'] ?? ''}'.toLowerCase();
                    return (search.trim().isEmpty ||
                            subject.contains(search.trim().toLowerCase())) &&
                        (statusFilter == null || row['status'] == statusFilter);
                  })
                  .toList()
                ..sort((a, b) {
                  final left = (a['opened_at'] as num?)?.toInt() ?? 0;
                  final right = (b['opened_at'] as num?)?.toInt() ?? 0;
                  return newestFirst
                      ? right.compareTo(left)
                      : left.compareTo(right);
                });
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (snapshot.hasError)
                const ListTile(
                  leading: Icon(Icons.cloud_off),
                  title: Text('Offline — showing last successful sessions'),
                ),
              if (rows.isEmpty)
                const Text('No attendance sessions match the filters.'),
              Text(
                '${rows.length} matching session${rows.length == 1 ? '' : 's'}',
              ),
              DropdownButton<String>(
                key: const ValueKey('faculty-session-selector'),
                isExpanded: true,
                value: rows.any((row) => row['session_id'] == selected)
                    ? selected
                    : null,
                hint: const Text('Select a session'),
                items: rows.map((row) {
                  final date = DateTime.fromMillisecondsSinceEpoch(
                    ((row['opened_at'] as num?)?.toInt() ?? 0) * 1000,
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
                if (rows.any(
                      (row) =>
                          row['session_id'] == selected &&
                          row['status'] == 'active',
                    ) &&
                    widget.closeSession != null)
                  TextButton(
                    onPressed: () async {
                      await widget.closeSession!(selected!);
                      if (mounted) await refresh();
                    },
                    child: const Text('Close session'),
                  ),
              if (selected != null)
                _SessionAttendance(
                  key: ValueKey(selected),
                  api: widget.api,
                  sessionId: selected!,
                ),
              if (lastRefresh != null)
                Text('Last refreshed ${lastRefresh!.toLocal()}'),
            ],
          );
        },
      ),
    ],
  );
}

class _SessionAttendance extends StatefulWidget {
  const _SessionAttendance({
    super.key,
    required this.api,
    required this.sessionId,
  });
  final ApiClient api;
  final String sessionId;
  @override
  State<_SessionAttendance> createState() => _SessionAttendanceState();
}

class _SessionAttendanceState extends State<_SessionAttendance> {
  late Future<List<dynamic>> records = widget.api.attendance(widget.sessionId);
  String search = '';
  String? method;

  @override
  Widget build(BuildContext context) => FutureBuilder<List<dynamic>>(
    future: records,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const CircularProgressIndicator();
      }
      if (snapshot.hasError) {
        return const Text(
          'Unable to load attendance records. Retry when online.',
        );
      }
      final rows = (snapshot.data ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .where((row) => method == null || row['method'] == method)
          .where(
            (row) =>
                search.trim().isEmpty ||
                '${row['student_name'] ?? row['student_id']}'
                    .toLowerCase()
                    .contains(search.trim().toLowerCase()),
          )
          .toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Session attendance • ${rows.length} matching records'),
          TextField(
            decoration: const InputDecoration(labelText: 'Search students'),
            onChanged: (value) => setState(() => search = value),
          ),
          DropdownButton<String>(
            hint: const Text('Verification method'),
            value: method,
            items: const [
              DropdownMenuItem(
                value: 'QR+BLE_GATT_ED25519',
                child: Text('Secure BLE'),
              ),
              DropdownMenuItem(
                value: 'QR+BLE_DISCOVERY_PROTOTYPE',
                child: Text('BLE Prototype'),
              ),
              DropdownMenuItem(
                value: 'FACULTY_CODE',
                child: Text('Faculty Approved'),
              ),
            ],
            onChanged: (value) => setState(() => method = value),
          ),
          if (rows.isEmpty) ...const [
            Text('No attendance records match the filters.'),
            Text('No records yet.'),
          ],
          ...rows.map(
            (row) => ListTile(
              title: Text('${row['student_name'] ?? row['student_id']}'),
              subtitle: Text('${row['method']} • ${row['marked_at']}'),
            ),
          ),
        ],
      );
    },
  );
}
