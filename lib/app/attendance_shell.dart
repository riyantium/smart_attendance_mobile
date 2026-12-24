// The current Flutter UI remains on Material for Android compatibility.
// Keep this explicit until the project intentionally migrates to material_ui.
// ignore_for_file: deprecated_member_use

import 'dart:convert';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../api_client.dart';
import '../ble_protocol.dart';
import '../ble_service.dart';
import '../diagnostics_page.dart';
import '../secure_gatt.dart';
import '../backend_config.dart';
import '../role_navigation.dart';
import '../shared/profile_screen.dart';
import '../features/auth/login_screen.dart';
import '../features/student/attendance_screen.dart';
import '../features/student/dashboard_screen.dart';
import '../features/student/history_screen.dart';
import '../features/student/qr_scanner_page.dart';
import '../features/faculty/session_screen.dart';
import '../features/faculty/records_screen.dart';
import '../features/faculty/dashboard_screen.dart';
import '../features/admin/users_screen.dart';
import '../features/academics/academics_screen.dart';
import '../features/academics/academic_home_summary.dart';

class AttendanceHome extends StatefulWidget {
  const AttendanceHome({super.key, this.bleService, this.apiFactory});
  final BleService? bleService;
  final ApiClient Function(String url)? apiFactory;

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
  late final ble = widget.bleService ?? BleService();
  final secureGatt = SecureGatt();
  Map<String, dynamic>? user;
  Map<String, dynamic>? session;
  String status =
      'Configure the backend in development settings, then sign in.';
  bool advertising = false;
  bool scanning = false;
  String verificationMode = 'prototype';
  String? detectedBleId;
  String? fallbackCodeId;
  final fallbackCode = TextEditingController();
  List<Map<String, dynamic>> pendingFallbacks = <Map<String, dynamic>>[];
  bool fallbackBusy = false;
  bool authBusy = false;
  bool sessionBusy = false;
  bool obscurePassword = true;
  bool initializing = true;
  int selectedPage = 0;
  final studentDashboardKey = GlobalKey<StudentDashboardScreenState>();
  final facultyDashboardKey = GlobalKey<FacultyDashboardScreenState>();
  Timer? facultyPollTimer;
  Timer? offlineRetryTimer;
  Timer? sessionExpiryTimer;
  bool facultyPollBusy = false;
  int facultyPollGeneration = 0;
  int liveAttendanceCount = 0;
  List<Map<String, dynamic>> recoveredSessions = [];
  int recoveryGeneration = 0;

  Future<void> discoverActiveSessions() async {
    if (!isFaculty) return;
    final generation = ++recoveryGeneration;
    final owner = client;
    try {
      final rows = await owner.activeFacultySessions();
      if (!mounted ||
          generation != recoveryGeneration ||
          !isFaculty ||
          api != owner) {
        return;
      }
      setState(() {
        recoveredSessions = rows
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .where(
              (row) =>
                  row['status'] == 'active' &&
                  row['session_id'] != session?['session_id'],
            )
            .toList();
      });
    } catch (_) {
      // Keep the last known list until the connection returns.
    }
  }

  Future<void> closeRecoveredSession(String id) async {
    if (!isFaculty || sessionBusy) return;
    setState(() => sessionBusy = true);
    try {
      await client.closeSession(id);
      if (session?['session_id'] == id) await _clearLocalSession();
      await discoverActiveSessions();
      setStatus('Session closed.');
    } catch (error) {
      setStatus('Could not close session: ${friendlyError(error)}');
    } finally {
      if (mounted) setState(() => sessionBusy = false);
    }
  }

  List<String> get destinations => roleDestinations[user?['role']] ?? const [];
  String get page => destinations.isEmpty
      ? ''
      : destinations[selectedPage.clamp(0, destinations.length - 1)];

  bool get isFaculty => user?['role'] == 'faculty';
  bool get isStudent => user?['role'] == 'student';

  Future<void> refreshCurrentPage() async {
    if (isStudent && page == 'Home') {
      await studentDashboardKey.currentState?.refresh();
    }
    if (isFaculty && page == 'Home') {
      await facultyDashboardKey.currentState?.refresh();
    }
  }

  void _stopFacultyPolling() {
    facultyPollGeneration++;
    facultyPollTimer?.cancel();
    facultyPollTimer = null;
    facultyPollBusy = false;
  }

  void _syncFacultyPolling() {
    if (!isFaculty || page != 'Attendance Sessions' || session == null) {
      _stopFacultyPolling();
      return;
    }
    if (facultyPollTimer != null) return;
    final generation = facultyPollGeneration;
    unawaited(_pollFacultySession(generation));
    facultyPollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_pollFacultySession(generation));
    });
  }

  Future<void> _pollFacultySession(int generation) async {
    if (facultyPollBusy ||
        generation != facultyPollGeneration ||
        session == null) {
      return;
    }
    facultyPollBusy = true;
    final sessionId = session!['session_id'] as String;
    try {
      final results = await Future.wait<dynamic>([
        client.attendance(sessionId),
        client.pendingFallbacks(sessionId),
      ]);
      if (!mounted ||
          generation != facultyPollGeneration ||
          session?['session_id'] != sessionId) {
        return;
      }
      setState(() {
        liveAttendanceCount = (results[0] as List<dynamic>).length;
        pendingFallbacks = (results[1] as List<dynamic>)
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList();
      });
    } catch (_) {
      // A transient polling error must not stop advertising or disrupt attendance.
    } finally {
      facultyPollBusy = false;
    }
  }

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

  ApiClient get client => api ??=
      ((widget.apiFactory ?? ((url) => ApiClient(baseUrl: url)))(
          BackendConfig.normalize(baseUrl.text, production: kReleaseMode),
        )
        ..onSessionExpired = () {
          unawaited(_clearLocalSession());
          if (mounted) {
            setState(() {
              user = null;
              selectedPage = 0;
              status = 'Your session expired. Sign in again.';
            });
          }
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
      setState(() {
        user = result;
        selectedPage = 0;
      });
      password.clear();
      unawaited(discoverActiveSessions());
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
      setState(() {
        user = result;
        selectedPage = 0;
      });
      setStatus(
        'Development demo login: ${result['name']} (${result['role']}).',
      );
      unawaited(discoverActiveSessions());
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
        unawaited(discoverActiveSessions());
        setStatus('Session restored for ${restored['name']}.');
      }
    } catch (_) {
      setStatus(
        'Backend unavailable. Credentials are saved; retry when connected.',
      );
    }
  }

  Future<void> initialize() async {
    try {
      final saved = kReleaseMode
          ? configuredBackendUrl
          : await BackendConfig.loadForBuild(configuredBackendUrl);
      if (saved != null && saved.isNotEmpty) {
        baseUrl.text = BackendConfig.normalize(saved, production: kReleaseMode);
      }
      await restoreSession();
    } catch (error) {
      setStatus('Configuration could not be loaded: $error');
    } finally {
      if (mounted) setState(() => initializing = false);
    }
  }

  Future<void> configureBackend() async {
    final input = TextEditingController(text: baseUrl.text);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Development backend'),
        content: TextField(controller: input),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, input.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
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
    } catch (error) {
      setStatus('$error');
    }
  }

  Future<void> startSession({String? lectureId}) async {
    if (sessionBusy) return;
    if (!isFaculty) {
      setStatus('Only a faculty account can start an attendance session.');
      return;
    }
    if (session != null) {
      setStatus('Close the current session before starting another one.');
      return;
    }
    setState(() => sessionBusy = true);
    try {
      final result = lectureId == null
          ? await client.startSession(subject.text.trim())
          : await client.academicPost('lectures/$lectureId/start', {});
      session = result;
      _scheduleSessionExpiry();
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
            ble.setSecureGattRegistrationStatus(
              'registered for current session',
            );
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
      _syncFacultyPolling();
    } catch (e) {
      setStatus('Could not start session: $e');
    } finally {
      if (mounted) setState(() => sessionBusy = false);
    }
  }

  Future<void> closeSession() async {
    final current = session;
    if (current == null || !isFaculty) return;
    try {
      await client.closeSession(current['session_id'] as String);
      _stopFacultyPolling();
      await _clearLocalSession();
      setStatus(
        'Session closed. BLE advertising and secure GATT readiness stopped.',
      );
    } catch (e) {
      setStatus('Could not close session: $e');
    }
  }

  Future<void> _clearLocalSession() async {
    sessionExpiryTimer?.cancel();
    sessionExpiryTimer = null;
    try {
      await ble.stopScanning();
    } catch (_) {}
    try {
      await ble.stopAdvertising();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      session = null;
      recoveryGeneration++;
      recoveredSessions = [];
      liveAttendanceCount = 0;
      qrToken.clear();
      bleId.clear();
      advertising = false;
      scanning = false;
      detectedBleId = null;
      fallbackCodeId = null;
      pendingFallbacks = <Map<String, dynamic>>[];
    });
  }

  void _scheduleSessionExpiry() {
    sessionExpiryTimer?.cancel();
    final expires = session?['expires_at'];
    final id = session?['session_id'];
    if (expires is! num || id == null) return;
    final delay = DateTime.fromMillisecondsSinceEpoch(expires.toInt() * 1000)
        .difference(DateTime.now());
    sessionExpiryTimer = Timer(
      delay.isNegative ? Duration.zero : delay,
      () async {
        if (!mounted || session?['session_id'] != id) return;
        _stopFacultyPolling();
        await _clearLocalSession();
        setStatus('Session expired. Start a fresh session to advertise again.');
        unawaited(discoverActiveSessions());
      },
    );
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
      final rows = await client.pendingFallbacks(
        session!['session_id'] as String,
      );
      if (mounted) {
        setState(
          () => pendingFallbacks = rows
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList(),
        );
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
          : await client.rejectFallback(
              codeId,
              reason: 'Faculty rejected request',
            );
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
      final qrBody = jsonDecode(
        utf8.decode(
          base64Url.decode(base64Url.normalize(qrToken.text.split('.').first)),
        ),
      ) as Map<String, dynamic>;
      final qrSessionId = qrBody['session_id'] as String?;
      if (qrSessionId == null || qrSessionId.isEmpty) {
        setStatus('Attendance rejected: QR has no session identifier.');
        return;
      }
      final existing = await client.attendanceStatus(qrSessionId);
      if (existing['present'] == true) {
        _clearVerificationState();
        setStatus('Attendance is already recorded for this session.');
        unawaited(studentDashboardKey.currentState?.refresh());
        return;
      }
      String? challengeId;
      String? signature;
      if (verificationMode == 'secure_gatt') {
        final challenge = await client.issueProximityChallenge(
          sessionId: qrSessionId,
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
      _clearVerificationState();
      unawaited(studentDashboardKey.currentState?.refresh());
    } catch (e) {
      setStatus('Attendance rejected: $e');
    }
  }

  void _clearVerificationState() {
    qrToken.clear();
    bleId.clear();
    detectedBleId = null;
    if (mounted) setState(() {});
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
    offlineRetryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && client.dashboardOffline) unawaited(refreshCurrentPage());
    });
    ble.onAdvertisingStateChanged = (active) {
      if (mounted) setState(() => advertising = active);
    };
    unawaited(initialize());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(ble.stopScanning().catchError((_) {}));
      if (state == AppLifecycleState.detached) {
        unawaited(ble.stopAdvertising().catchError((_) {}));
      }
      _stopFacultyPolling();
    } else if (state == AppLifecycleState.resumed) {
      unawaited(refreshCurrentPage());
      _scheduleSessionExpiry();
      _syncFacultyPolling();
      unawaited(discoverActiveSessions());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    offlineRetryTimer?.cancel();
    _stopFacultyPolling();
    sessionExpiryTimer?.cancel();
    ble.onAdvertisingStateChanged = null;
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
    appBar: AppBar(
      title: const Text('Smart Attendance Mobile'),
      actions: [
        if (!kReleaseMode)
          IconButton(
            onPressed: configureBackend,
            icon: const Icon(Icons.settings),
            tooltip: 'Development settings',
          ),
      ],
    ),
    bottomNavigationBar: destinations.isEmpty
        ? null
        : NavigationBar(
            selectedIndex: selectedPage,
            onDestinationSelected: (index) {
              setState(() => selectedPage = index);
              _syncFacultyPolling();
              if (index < destinations.length &&
                  destinations[index] == 'Home') {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  unawaited(refreshCurrentPage());
                });
              }
            },
            destinations: destinations
                .map(
                  (label) => NavigationDestination(
                    icon: const Icon(Icons.school_outlined),
                    label: label,
                  ),
                )
                .toList(),
          ),
    body: initializing
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(
            onRefresh: refreshCurrentPage,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (user == null)
                  TextButton(
                    onPressed: restoreSession,
                    child: const Text('Retry saved session'),
                  ),
                if (!kReleaseMode && (user == null || page == 'Profile'))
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
                if (user != null && page == 'Profile')
                  ProfileScreen(user: user!, logout: logout),
                if (user == null)
                  LoginScreen(
                    username: username,
                    password: password,
                    authBusy: authBusy,
                    obscurePassword: obscurePassword,
                    user: user,
                    login: login,
                    demoLogin: demoLogin,
                    logout: logout,
                    togglePassword: () =>
                        setState(() => obscurePassword = !obscurePassword),
                  ),

                if (user != null) ...[
                  if (isStudent && page == 'Attendance History')
                    StudentHistoryScreen(
                      key: const ValueKey('history'),
                      api: client,
                    ),
                  if (isFaculty && page == 'Attendance Records')
                    FacultyRecordsScreen(
                      api: client,
                      closeSession: closeRecoveredSession,
                    ),
                  if (user?['role'] == 'admin' && page == 'User Management')
                    AdminUsersScreen(api: client),
                  if (page == 'Academics')
                    AcademicsScreen(
                      api: client,
                      role: user!['role'] as String,
                      onStart: (id) async {
                        await startSession(lectureId: id);
                        if (mounted && session != null) {
                          setState(
                            () => selectedPage = destinations.indexOf(
                              'Attendance Sessions',
                            ),
                          );
                          _syncFacultyPolling();
                        }
                      },
                    ),
                  if (page == 'Home')
                    AcademicHomeSummary(
                      api: client,
                      role: user!['role'] as String,
                      onOpen: () => setState(
                        () => selectedPage = destinations.indexOf('Academics'),
                      ),
                    ),
                  if (isStudent && page == 'Home')
                    StudentDashboardScreen(
                      key: studentDashboardKey,
                      api: client,
                      onMarkAttendance: () => setState(
                        () => selectedPage = destinations.indexOf(
                          'Mark Attendance',
                        ),
                      ),
                      onViewAll: () => setState(
                        () => selectedPage = destinations.indexOf(
                          'Attendance History',
                        ),
                      ),
                    ),
                  if (isFaculty && page == 'Home')
                    FacultyDashboardScreen(
                      key: facultyDashboardKey,
                      api: client,
                      localSession: session,
                      onStartSession: () {
                        setState(
                          () => selectedPage = destinations.indexOf(
                            'Attendance Sessions',
                          ),
                        );
                        _syncFacultyPolling();
                      },
                      onResumeSession: () {
                        setState(
                          () => selectedPage = destinations.indexOf(
                            'Attendance Sessions',
                          ),
                        );
                        _syncFacultyPolling();
                      },
                      onViewAllSessions: () => setState(
                        () => selectedPage = destinations.indexOf(
                          'Attendance Records',
                        ),
                      ),
                    ),
                  if (user?['role'] == 'admin' && page == 'Home')
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Welcome, ${user!['name']}. Choose a destination to continue.',
                        ),
                      ),
                    ),
                  if (isFaculty && page == 'Attendance Sessions')
                    FacultySessionScreen(
                      isFaculty: isFaculty,
                      advertising: advertising,
                      fallbackBusy: fallbackBusy,
                      sessionBusy: sessionBusy,
                      session: session,
                      pendingFallbacks: pendingFallbacks,
                      attendanceCount: liveAttendanceCount,
                      secureGattReady: ble.secureGattReady,
                      recoveredSessions: recoveredSessions,
                      closeRecovered: closeRecoveredSession,
                      subject: subject,
                      qrToken: qrToken,
                      bleId: bleId,
                      startSession: startSession,
                      refreshQr: refreshQr,
                      closeSession: closeSession,
                      createFallback: createFallback,
                      refreshFallbacks: refreshFallbacks,
                      decideFallback: decideFallback,
                    ),

                  if (isStudent && page == 'Mark Attendance')
                    StudentAttendanceScreen(
                      isStudent: isStudent,
                      scanning: scanning,
                      qrToken: qrToken,
                      bleId: bleId,
                      fallbackCode: fallbackCode,
                      openQrScanner: openQrScanner,
                      scanBle: scanBle,
                      verify: verify,
                      submitFallbackCode: submitFallbackCode,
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
                Text(
                  'Use two physical Android phones for BLE testing. The Android emulator cannot test the Bluetooth radio.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
  );
}
