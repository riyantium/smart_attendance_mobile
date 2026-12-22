// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

class StudentAttendanceScreen extends StatelessWidget {
  const StudentAttendanceScreen({
    super.key,
    required this.isStudent,
    required this.scanning,
    required this.qrToken,
    required this.bleId,
    required this.fallbackCode,
    required this.openQrScanner,
    required this.scanBle,
    required this.verify,
    required this.submitFallbackCode,
  });
  final bool isStudent;
  final bool scanning;
  final TextEditingController qrToken;
  final TextEditingController bleId;
  final TextEditingController fallbackCode;
  final VoidCallback openQrScanner;
  final VoidCallback scanBle;
  final VoidCallback verify;
  final VoidCallback submitFallbackCode;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Student verification',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: isStudent ? openQrScanner : null,
                child: const Text('Scan QR'),
              ),
              OutlinedButton(
                onPressed: !isStudent || scanning ? null : scanBle,
                child: Text(scanning ? 'Scanning...' : 'Scan BLE'),
              ),
            ],
          ),
          TextField(
            controller: qrToken,
            decoration: const InputDecoration(labelText: 'QR token'),
          ),
          TextField(
            controller: bleId,
            decoration: const InputDecoration(
              labelText: 'Teacher BLE service UUID',
            ),
          ),
          FilledButton(
            onPressed: isStudent ? verify : null,
            child: const Text('Verify attendance'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: fallbackCode,
            decoration: const InputDecoration(labelText: 'Fallback code'),
            keyboardType: TextInputType.number,
          ),
          OutlinedButton(
            onPressed: isStudent ? submitFallbackCode : null,
            child: const Text('Submit fallback code'),
          ),
        ],
      ),
    ),
  );
}
