// The current Flutter UI remains on Material for Android compatibility.
// Keep this explicit until the project intentionally migrates to material_ui.
// ignore_for_file: deprecated_member_use

import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'api_client.dart';
import 'ble_protocol.dart';
import 'ble_service.dart';
import 'diagnostics_page.dart';
import 'secure_gatt.dart';

void main() => runApp(const AttendanceApp());

class AttendanceApp extends StatelessWidget {
  const AttendanceApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Smart Attendance Mobile',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      useMaterial3: true,
    ),
    home: const AttendanceHome(),
  );
}

class AttendanceHome extends StatefulWidget {
  const AttendanceHome({super.key});

  @override
  State<AttendanceHome> createState() => _AttendanceHomeState();
}

class _AttendanceHomeState extends State<AttendanceHome> {
  final baseUrl = TextEditingController(text: 'http://10.0.2.2:8000');
  final subject = TextEditingController(text: 'Data Structures');
  final qrToken = TextEditingController();
  final bleId = TextEditingController();
  ApiClient? api;
  final ble = BleService();
  final secureGatt = SecureGatt();
  Map<String, dynamic>? user;
  Map<String, dynamic>? session;
  String status = 'Configure the API URL, then choose a role.';
  bool advertising = false;
  bool scanning = false;
  String verificationMode = 'prototype';
  String? detectedBleId;
  String? fallbackCodeId;
  final fallbackCode = TextEditingController();

  void setStatus(String value) => setState(() => status = value);

  ApiClient get client => api ??= ApiClient(baseUrl: baseUrl.text.trim());

  Future<void> login(String id) async {
    try {
      final result = await client.login(id);
      verificationMode = await client.verificationMode();
      setState(() => user = result);
      setStatus('Logged in as ${result['name']} (${result['role']}).');
    } catch (e) {
      setStatus('Login failed: $e');
    }
  }

  Future<void> startSession() async {
    try {
      final result = await client.startSession(subject.text.trim());
      session = result;
      bleId.text = result['ble_id'] as String;
      await refreshQr();
      try {
        final sessionId = session!['session_id'] as String;
        Future<String> sign(Uint8List challenge) => secureGatt.signChallenge(
              sessionId,
              base64UrlEncode(challenge).replaceAll('=', ''),
            );
        if (verificationMode == 'secure_gatt') {
          try {
            await client.registerGattKey(
              sessionId: sessionId,
              publicKey: await secureGatt.publicKey(sessionId),
            );
            ble.setSecureGattRegistrationStatus('registered for current session');
          } catch (error) {
            ble.setSecureGattRegistrationStatus('failed: $error');
            rethrow;
          }
        }
        await ble.advertise(
          bleId.text,
          sessionId: sessionId,
          signChallenge: verificationMode == 'secure_gatt' ? sign : null,
        );
        advertising = true;
        setStatus('Session started. Teacher BLE advertising is active.');
      } catch (e) {
        setStatus('Session started, but BLE advertising failed: $e');
      }
      setState(() {});
    } catch (e) {
      setStatus('Could not start session: $e');
    }
  }

  Future<void> refreshQr() async {
    if (session == null) return;
    try {
      final result = await client.getQr(session!['session_id'] as String);
      qrToken.text = result['qr_token'] as String;
      setState(() {});
    } catch (e) {
      setStatus('Could not refresh QR: $e');
    }
  }

  Future<void> scanBle() async {
    if (bleId.text.isEmpty) {
      setStatus('Scan a QR first or enter the teacher BLE service UUID.');
      return;
    }
    setState(() {
      scanning = true;
      detectedBleId = null;
    });
    try {
      final id = bleId.text.trim();
      await ble.scan(
        id,
        expectedName: session == null
            ? null
            : BleProtocol.advertisingName(session!['session_id'] as String),
      );
      detectedBleId = id;
      setStatus('Teacher BLE signal found.');
    } catch (e) {
      setStatus('BLE scan failed: $e');
    } finally {
      setState(() => scanning = false);
    }
  }

  Future<void> verify() async {
    if (verificationMode == 'prototype' &&
        (detectedBleId == null || detectedBleId != bleId.text.trim())) {
      setStatus('Scan BLE near the teacher phone before verifying.');
      return;
    }
    try {
      String? challengeId;
      String? signature;
      if (verificationMode == 'secure_gatt') {
        final qrBody = jsonDecode(utf8.decode(base64Url.decode(
          base64Url.normalize(qrToken.text.split('.').first),
        ))) as Map<String, dynamic>;
        final challenge = await client.issueProximityChallenge(
          sessionId: qrBody['session_id'] as String,
          qrToken: qrToken.text.trim(),
        );
        SecureGatt.decodeChallenge(challenge['challenge'] as String);
        signature = await ble.secureGattExchange(
          serviceUuid: bleId.text.trim(),
          challenge: challenge['challenge'] as String,
        );
        challengeId = challenge['challenge_id'] as String;
      }
      final result = await client.verifyAttendance(
        qrToken: qrToken.text.trim(),
        bleId: bleId.text.trim(),
        challengeId: challengeId,
        bleSignature: signature,
      );
      setStatus(
        'Attendance result: ${result['status']} via ${result['method']}.',
      );
    } catch (e) {
      setStatus('Attendance rejected: $e');
    }
  }

  Future<void> openQrScanner() async {
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const QrScannerPage()),
    );
    if (value == null) return;
    if (!mounted) return;
    qrToken.text = value;
    detectedBleId = null;
    try {
      final body = value.split('.').first;
      final normalized = base64Url.normalize(body);
      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(normalized)),
      ) as Map<String, dynamic>;
      final id = decoded['ble_id'];
      if (id is String && id.isNotEmpty) bleId.text = id;
      setStatus(
        'QR scanned for session ${decoded['session_id']}. Now scan BLE.',
      );
    } catch (_) {
      setStatus('QR scanned. Now scan BLE.');
    }
    setState(() {});
  }

  @override
  void dispose() {
    unawaited(ble.dispose());
    baseUrl.dispose();
    subject.dispose();
    qrToken.dispose();
    bleId.dispose();
    fallbackCode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Smart Attendance Mobile')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: baseUrl,
          decoration: const InputDecoration(
            labelText: 'Backend URL',
            hintText: 'http://10.0.2.2:8000',
          ),
          onChanged: (_) => api = null,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => DiagnosticsPage(ble: ble, api: api),
              ),
            ),
            icon: const Icon(Icons.bug_report_outlined),
            label: const Text('BLE diagnostics'),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Login',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: () => login('faculty-1'),
                      child: const Text('Faculty'),
                    ),
                    OutlinedButton(
                      onPressed: () => login('student-1'),
                      child: const Text('Student 1'),
                    ),
                    OutlinedButton(
                      onPressed: () => login('student-2'),
                      child: const Text('Student 2'),
                    ),
                  ],
                ),
                if (user != null) Text('${user!['name']} - ${user!['role']}'),
              ],
            ),
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Faculty session',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                TextField(
                  controller: subject,
                  decoration: const InputDecoration(labelText: 'Subject'),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: startSession,
                      child: const Text('Start + advertise BLE'),
                    ),
                    OutlinedButton(
                      onPressed: refreshQr,
                      child: const Text('Refresh QR'),
                    ),
                  ],
                ),
                if (qrToken.text.isNotEmpty)
                  Center(child: QrImageView(data: qrToken.text, size: 240)),
                if (session != null)
                  SelectableText(
                    'BLE service: ${bleId.text}\nAdvertising: $advertising',
                  ),
              ],
            ),
          ),
        ),
        Card(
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
                      onPressed: openQrScanner,
                      child: const Text('Scan QR'),
                    ),
                    OutlinedButton(
                      onPressed: scanning ? null : scanBle,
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
                  onPressed: verify,
                  child: const Text('Verify attendance'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: user?['role'] == 'faculty' && session != null
                      ? () async {
                          try {
                            final result = await client.requestFallback(
                              'student-1',
                            );
                            fallbackCodeId = result['code_id'] as String?;
                            setStatus(
                              'Fallback request created: ${result['code_id']}. '
                              'Student code: ${result['code']}. Student must submit it, then faculty confirms.',
                            );
                          } catch (e) {
                            setStatus('Could not create fallback request: $e');
                          }
                        }
                      : null,
                  child: const Text('Create faculty-approved fallback request'),
                ),
                TextField(
                  controller: fallbackCode,
                  decoration: const InputDecoration(labelText: 'Fallback code'),
                  keyboardType: TextInputType.number,
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: fallbackCodeId == null
                          ? null
                          : () async {
                              try {
                                final result = await client.submitFallback(
                                  codeId: fallbackCodeId!,
                                  code: fallbackCode.text.trim(),
                                );
                                setStatus(
                                  'Fallback ${result['status']}. Faculty approval is required.',
                                );
                              } catch (e) {
                                setStatus('Fallback request failed: $e');
                              }
                            },
                      child: const Text('Submit fallback request'),
                    ),
                    OutlinedButton(
                      onPressed: fallbackCodeId == null
                          ? null
                          : () async {
                              try {
                                final result = await client.confirmFallback(
                                  fallbackCodeId!,
                                );
                                setStatus(
                                  'Faculty fallback result: ${result['status']}.',
                                );
                              } catch (e) {
                                setStatus('Faculty confirmation failed: $e');
                              }
                            },
                      child: const Text('Faculty approve fallback'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Card(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(status),
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Use two physical Android phones for BLE testing. The Android emulator cannot test the Bluetooth radio.',
          style: TextStyle(color: Colors.black54),
        ),
      ],
    ),
  );
}

class QrScannerPage extends StatefulWidget {
  const QrScannerPage({super.key});

  @override
  State<QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<QrScannerPage> {
  final MobileScannerController _controller = MobileScannerController();
  bool _handled = false;

  Future<void> _handleCapture(BarcodeCapture capture) async {
    if (_handled || capture.barcodes.isEmpty) return;
    final value = capture.barcodes.first.rawValue;
    if (value == null || value.isEmpty) return;

    // The camera can detect the same QR several times per second. Handle it
    // once, stop the camera, and pop only after the scanner route is stable.
    _handled = true;
    await _controller.stop();
    if (mounted) Navigator.of(context).pop(value);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan attendance QR')),
    body: MobileScanner(controller: _controller, onDetect: _handleCapture),
  );
}
