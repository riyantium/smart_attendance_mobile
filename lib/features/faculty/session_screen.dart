// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

class FacultySessionScreen extends StatelessWidget {
  const FacultySessionScreen({
    super.key,
    required this.isFaculty,
    required this.advertising,
    required this.fallbackBusy,
    required this.sessionBusy,
    required this.session,
    required this.pendingFallbacks,
    required this.attendanceCount,
    required this.secureGattReady,
    this.recoveredSessions = const [],
    this.closeRecovered,
    required this.subject,
    required this.qrToken,
    required this.bleId,
    required this.startSession,
    required this.refreshQr,
    required this.closeSession,
    required this.createFallback,
    required this.refreshFallbacks,
    required this.decideFallback,
  });
  final bool isFaculty;
  final bool advertising;
  final bool fallbackBusy;
  final bool sessionBusy;
  final Map<String, dynamic>? session;
  final List<Map<String, dynamic>> pendingFallbacks;
  final int attendanceCount;
  final bool secureGattReady;
  final List<Map<String, dynamic>> recoveredSessions;
  final void Function(String)? closeRecovered;
  final TextEditingController subject;
  final TextEditingController qrToken;
  final TextEditingController bleId;
  final VoidCallback startSession;
  final VoidCallback refreshQr;
  final VoidCallback closeSession;
  final VoidCallback createFallback;
  final VoidCallback refreshFallbacks;
  final void Function(String, {required bool approve}) decideFallback;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Faculty session',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          for (final recovered in recoveredSessions)
            ListTile(
              title: Text('${recovered['subject']} · Active'),
              subtitle: const Text(
                'Session recovered from the server. Local BLE keys are unavailable. Close it and start a fresh session.',
              ),
              trailing: TextButton(
                onPressed: sessionBusy || closeRecovered == null
                    ? null
                    : () => closeRecovered!(recovered['session_id'] as String),
                child: const Text('Close session'),
              ),
            ),
          TextField(
            controller: subject,
            decoration: const InputDecoration(labelText: 'Subject'),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed:
                    isFaculty &&
                        session == null &&
                        recoveredSessions.isEmpty &&
                        !sessionBusy
                    ? startSession
                    : null,
                child: const Text('Start + advertise BLE'),
              ),
              OutlinedButton(
                onPressed: isFaculty && session != null ? refreshQr : null,
                child: const Text('Refresh QR'),
              ),
              OutlinedButton(
                onPressed: isFaculty && session != null ? closeSession : null,
                child: const Text('Close session'),
              ),
            ],
          ),
          if (qrToken.text.isNotEmpty)
            Center(
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(16),
                child: QrImageView(
                  data: qrToken.text,
                  size: 240,
                  backgroundColor: Colors.white,
                  gapless: true,
                  errorCorrectionLevel: QrErrorCorrectLevel.M,
                  eyeStyle: const QrEyeStyle(
                    eyeShape: QrEyeShape.square,
                    color: Colors.black,
                  ),
                  dataModuleStyle: const QrDataModuleStyle(
                    dataModuleShape: QrDataModuleShape.square,
                    color: Colors.black,
                  ),
                ),
              ),
            ),
          if (session != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  'Session status: active\nAttendance recorded: $attendanceCount\nBLE service: ${bleId.text}\nAdvertising: $advertising\nSecure GATT ready: $secureGattReady',
                ),
                if (session!['expires_at'] != null)
                  Text(
                    'Expires: ${DateTime.fromMillisecondsSinceEpoch(((session!['expires_at'] as num).toInt()) * 1000).toLocal()}',
                  ),
              ],
            ),
          if (isFaculty && session != null) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: fallbackBusy ? null : createFallback,
              child: const Text('Generate fallback code for Student 1'),
            ),
            OutlinedButton(
              onPressed: fallbackBusy ? null : refreshFallbacks,
              child: const Text('Refresh pending fallback requests'),
            ),
            ...pendingFallbacks.map(
              (request) => ListTile(
                dense: true,
                title: Text('Student ${request['student_id']}'),
                subtitle: Text(
                  'Pending faculty approval (${request['code_id']})',
                ),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Approve fallback',
                      onPressed: fallbackBusy
                          ? null
                          : () => decideFallback(
                              request['code_id'] as String,
                              approve: true,
                            ),
                      icon: const Icon(Icons.check),
                    ),
                    IconButton(
                      tooltip: 'Reject fallback',
                      onPressed: fallbackBusy
                          ? null
                          : () => decideFallback(
                              request['code_id'] as String,
                              approve: false,
                            ),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}
