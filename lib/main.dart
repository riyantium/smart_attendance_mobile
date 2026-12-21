// The current Flutter UI remains on Material for Android compatibility.
// Keep this explicit until the project intentionally migrates to material_ui.
// ignore_for_file: deprecated_member_use

import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'api_client.dart';
import 'ble_protocol.dart';
import 'ble_service.dart';
import 'diagnostics_page.dart';
import 'secure_gatt.dart';
import 'backend_config.dart';
import 'role_navigation.dart';
import 'record_page.dart';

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
    darkTheme: ThemeData(useMaterial3: true, colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo, brightness: Brightness.dark)),
  );
}

class AttendanceHome extends StatefulWidget {
  const AttendanceHome({super.key});

  @override
  State<AttendanceHome> createState() => _AttendanceHomeState();
}

class _AttendanceHomeState extends State<AttendanceHome>
    with WidgetsBindingObserver {
  static const configuredBackendUrl = String.fromEnvironment('BACKEND_URL');
  final baseUrl = TextEditingController(
    text: kReleaseMode
        ? configuredBackendUrl
        : (configuredBackendUrl.isEmpty
              ? 'http://10.0.2.2:8000'
              : configuredBackendUrl),
  );
  final subject = TextEditingController(text: 'Data Structures');
  final qrToken = TextEditingController();
  final bleId = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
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
  List<Map<String, dynamic>> pendingFallbacks = <Map<String, dynamic>>[];
  bool fallbackBusy = false;
  bool authBusy = false;
  bool obscurePassword = true;
  bool initializing = true;
  int selectedPage = 0;
  List<String> get destinations => roleDestinations[user?['role']] ?? const [];
  String get page => destinations.isEmpty ? '' : destinations[selectedPage.clamp(0, destinations.length - 1)];

  bool get isFaculty => user?['role'] == 'faculty';
  bool get isStudent => user?['role'] == 'student';

  String friendlyError(Object error) {
    final message = error.toString().replaceFirst('Exception: ', '');
    final lower = message.toLowerCase();
    if (lower.contains('already marked') || lower.contains('duplicate')) {
      return 'Attendance was already recorded for this session and student.';
    }
    if (lower.contains('expired') || lower.contains('not found')) {
      return 'The QR, session, challenge or fallback code has expired. Refresh and try again.';
    }
    if (lower.contains('signature')) {
      return 'Secure GATT signature verification failed. Keep both phones nearby and retry.';
    }
    if (lower.contains('bluetooth') || lower.contains('ble')) {
      return 'Bluetooth failed: $message. Enable Bluetooth and Nearby-device permissions, then retry.';
    }
    return message;
  }

  void setStatus(String value) {
    if (mounted) setState(() => status = value);
  }

  ApiClient get client => api ??= (ApiClient(baseUrl: BackendConfig.normalize(baseUrl.text, production: kReleaseMode))
    ..onSessionExpired = () {
      unawaited(_clearLocalSession());
      if (mounted) setState(() { user = null; selectedPage = 0; status = 'Your session expired. Sign in again.'; });
    });

  Future<void> login(String identifier, String secret) async {
    if (authBusy) return;
    if (baseUrl.text.trim().isEmpty) {
      setStatus('Enter the backend URL before signing in.');
      return;
    }
    setState(() => authBusy = true);
    try {
      if (user != null && user!['username'] != identifier) {
        await _clearLocalSession();
      }
      final result = await client.login(identifier.trim(), secret);
      verificationMode = await client.verificationMode();
      setState(() { user = result; selectedPage = 0; });
      password.clear();
      setStatus('Logged in as ${result['name']} (${result['role']}).');
    } catch (e) {
      setStatus('Login failed: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => authBusy = false);
    }
  }

  Future<void> demoLogin(String id) async {
    if (!kDebugMode || authBusy) return;
    setState(() => authBusy = true);
    try {
      await _clearLocalSession();
      final result = await client.demoLogin(id);
      verificationMode = await client.verificationMode();
      setState(() { user = result; selectedPage = 0; });
      setStatus('Development demo login: ${result['name']} (${result['role']}).');
    } catch (e) {
      setStatus('Demo login failed: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => authBusy = false);
    }
  }

  Future<void> restoreSession() async {
    if (baseUrl.text.trim().isEmpty) return;
    try {
      final restored = await client.restoreSession();
      if (restored != null && mounted) {
        verificationMode = await client.verificationMode();
        setState(() => user = restored);
        setStatus('Session restored for ${restored['name']}.');
      }
    } catch (_) {
      setStatus('Backend unavailable. Credentials are saved; retry when connected.');
    }
  }

  Future<void> initialize() async {
    try {
      final saved = kReleaseMode ? configuredBackendUrl : await BackendConfig.load();
      if (saved != null && saved.isNotEmpty) baseUrl.text = BackendConfig.normalize(saved, production: kReleaseMode);
      await restoreSession();
    } catch (error) {
      setStatus('Configuration could not be loaded: $error');
    } finally {
      if (mounted) setState(() => initializing = false);
    }
  }

  Future<void> configureBackend() async {
    final input = TextEditingController(text: baseUrl.text);
    final value = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Development backend'), content: TextField(controller: input),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, input.text), child: const Text('Save'))],
    ));
    if (value == null) return;
    try {
      final normalized = BackendConfig.normalize(value);
      if (normalized != baseUrl.text) {
        await logout();
        await BackendConfig.save(normalized);
        baseUrl.text = normalized;
        api = null;
      }
      await restoreSession();
    } catch (error) { setStatus('$error'); }
  }

  Future<void> startSession() async {
    if (!isFaculty) {
      setStatus('Only a faculty account can start an attendance session.');
      return;
    }
    if (session != null) {
      setStatus('Close the current session before starting another one.');
      return;
    }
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

  Future<void> closeSession() async {
    final current = session;
    if (current == null || !isFaculty) return;
    try {
      await client.closeSession(current['session_id'] as String);
      await _clearLocalSession();
      setStatus('Session closed. BLE advertising and secure GATT readiness stopped.');
    } catch (e) {
      setStatus('Could not close session: $e');
    }
  }

  Future<void> _clearLocalSession() async {
    try {
      await ble.stopScanning();
    } catch (_) {}
    try {
      await ble.stopAdvertising();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      session = null;
      qrToken.clear();
      bleId.clear();
      advertising = false;
      scanning = false;
      detectedBleId = null;
      fallbackCodeId = null;
      pendingFallbacks = <Map<String, dynamic>>[];
    });
  }

  Future<void> createFallback() async {
    if (!isFaculty || session == null || fallbackBusy) return;
    setState(() => fallbackBusy = true);
    try {
      final result = await client.requestFallback(
        'student-1',
        sessionId: session!['session_id'] as String,
      );
      fallbackCodeId = result['code_id'] as String?;
      setStatus(
        'Fallback code for student-1: ${result['code']}. '
        'Share it with that student; approval remains on this faculty device.',
      );
      await refreshFallbacks();
    } catch (e) {
      setStatus('Could not create fallback request: $e');
    } finally {
      if (mounted) setState(() => fallbackBusy = false);
    }
  }

  Future<void> refreshFallbacks() async {
    if (!isFaculty || session == null) return;
    try {
      final rows = await client.pendingFallbacks(session!['session_id'] as String);
      if (mounted) {
        setState(() => pendingFallbacks = rows
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList());
      }
    } catch (e) {
      setStatus('Could not refresh fallback requests: $e');
    }
  }

  Future<void> decideFallback(String codeId, {required bool approve}) async {
    if (!isFaculty || fallbackBusy) return;
    setState(() => fallbackBusy = true);
    try {
      final result = approve
          ? await client.confirmFallback(codeId)
          : await client.rejectFallback(codeId, reason: 'Faculty rejected request');
      setStatus('Fallback request ${result['status']}.');
      await refreshFallbacks();
    } catch (e) {
      setStatus('Fallback decision failed: $e');
    } finally {
      if (mounted) setState(() => fallbackBusy = false);
    }
  }

  Future<void> submitFallbackCode() async {
    if (!isStudent) return;
    try {
      final result = await client.submitFallbackCode(fallbackCode.text.trim());
      setStatus('Fallback ${result['status']}. Waiting for faculty approval.');
    } catch (e) {
      setStatus('Fallback submission failed: ${friendlyError(e)}');
    }
  }

  Future<void> logout() async {
    await _clearLocalSession();
    try {
      await api?.logout();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      user = null;
    });
    setStatus('Logged out. Sign in to continue.');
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
    if (!isStudent) {
      setStatus('Only a student account can scan for attendance.');
      return;
    }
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
    if (!isStudent) {
      setStatus('Only a student account can verify attendance.');
      return;
    }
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
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ble.onAdvertisingStateChanged = (active) {
      if (mounted) setState(() => advertising = active);
    };
    unawaited(initialize());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      unawaited(ble.stopScanning().catchError((_) {}));
      if (state == AppLifecycleState.detached) {
        unawaited(ble.stopAdvertising().catchError((_) {}));
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(ble.dispose());
    baseUrl.dispose();
    subject.dispose();
    qrToken.dispose();
    bleId.dispose();
    fallbackCode.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Smart Attendance Mobile'), actions: [
      if (!kReleaseMode) IconButton(onPressed: configureBackend, icon: const Icon(Icons.settings), tooltip: 'Development settings'),
    ]),
    bottomNavigationBar: destinations.isEmpty ? null : NavigationBar(
      selectedIndex: selectedPage,
      onDestinationSelected: (index) => setState(() => selectedPage = index),
      destinations: destinations.map((label) => NavigationDestination(icon: const Icon(Icons.school_outlined), label: label)).toList(),
    ),
    body: initializing ? const Center(child: CircularProgressIndicator()) : ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (user == null) TextButton(onPressed: restoreSession, child: const Text('Retry saved session')),
        if (!kReleaseMode && (user == null || page == 'Profile')) Align(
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
        if (user == null || page == 'Profile') Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Sign in',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                TextField(
                  controller: username,
                  enabled: !authBusy,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Username or email',
                  ),
                ),
                TextField(
                  controller: password,
                  enabled: !authBusy,
                  obscureText: obscurePassword,
                  onSubmitted: (_) => login(username.text, password.text),
                  decoration: InputDecoration(
                    labelText: 'Password',
                    suffixIcon: IconButton(
                      tooltip: obscurePassword ? 'Show password' : 'Hide password',
                      onPressed: authBusy
                          ? null
                          : () => setState(() => obscurePassword = !obscurePassword),
                      icon: Icon(obscurePassword ? Icons.visibility : Icons.visibility_off),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: authBusy ? null : () => login(username.text, password.text),
                  icon: authBusy
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.login),
                  label: Text(authBusy ? 'Signing in...' : 'Sign in'),
                ),
                if (kDebugMode) ...[
                  const Divider(),
                  const Text('Development-only demo login'),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(onPressed: authBusy ? null : () => demoLogin('faculty-1'), child: const Text('Demo faculty')),
                      OutlinedButton(onPressed: authBusy ? null : () => demoLogin('student-1'), child: const Text('Demo student')),
                    ],
                  ),
                ],
                if (user != null) ...[
                  Text('${user!['name']} - ${user!['role']}'),
                  TextButton(onPressed: authBusy ? null : logout, child: const Text('Log out')),
                ],
              ],
            ),
          ),
        ),
        if (user != null) ...[
        if (isStudent && page == 'Attendance History') RecordPage(key: const ValueKey('history'), load: client.myAttendance, title: 'My attendance'),
        if (isFaculty && page == 'Attendance Records')
          if (session == null) const Text('Open a session to view its attendance records.')
          else RecordPage(key: ValueKey(session!['session_id']), load: () => client.attendance(session!['session_id'] as String), title: 'Session attendance'),
        if (user?['role'] == 'admin' && page == 'User Management') RecordPage(key: const ValueKey('users'), load: client.users, title: 'Accounts — editing remains available through the admin API'),
        if (page == 'Home') Card(child: Padding(padding: const EdgeInsets.all(16), child: Text('Welcome, ${user!['name']}. Choose a destination to continue.'))),
        if (isFaculty && page == 'Attendance Sessions') Card(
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
                      onPressed: isFaculty ? startSession : null,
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
                  Center(child: QrImageView(data: qrToken.text, size: 240)),
                if (session != null)
                  SelectableText(
                    'BLE service: ${bleId.text}\nAdvertising: $advertising',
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
                      subtitle: Text('Pending faculty approval (${request['code_id']})'),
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
        ),
        if (isStudent && page == 'Mark Attendance') Card(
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
        ),
        ],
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


