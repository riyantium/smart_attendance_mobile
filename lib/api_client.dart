import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import 'backend_config.dart';

import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class ApiException implements Exception {
  ApiException(this.status, this.message, {this.code});
  final int status;
  final String message;
  final String? code;
  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({
    required this.baseUrl,
    FlutterSecureStorage? storage,
    http.Client? transport,
  }) : _transport = transport ?? http.Client(),
       _storage =
           storage ??
           const FlutterSecureStorage(
             aOptions: AndroidOptions(encryptedSharedPreferences: true),
           );

  final String baseUrl;
  final FlutterSecureStorage _storage;
  final http.Client _transport;
  String? accessToken;
  String? refreshToken;
  String? _academicUser;
  String? _academicRole;
  int _cacheGeneration = 0;
  bool academicOffline = false;
  final Set<String> _offlineAcademicPaths = {};
  bool dashboardOffline = false;
  String get _credentialKey =>
      'smart_attendance.auth.${BackendConfig.normalize(baseUrl)}';
  Future<void>? _refreshing;
  Future<Map<String, dynamic>>? _studentDashboardCache;
  Future<Map<String, dynamic>>? _facultyDashboardCache;
  void Function()? onSessionExpired;

  bool _isAuthenticationError(Object? decoded) {
    if (decoded is! Map) return false;
    final detail = decoded['detail'];
    if (detail is! Map) return true;
    final code = (detail['code'] ?? decoded['code'])?.toString() ?? '';
    return code.startsWith('AUTH_');
  }

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (accessToken != null) 'Authorization': 'Bearer $accessToken',
  };

  Future<dynamic> _requestAny(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool retryAfterRefresh = true,
  }) async {
    final uri = Uri.parse('${baseUrl.replaceFirst(RegExp(r'/$'), '')}$path');
    final request = http.Request(method, uri)
      ..headers.addAll(_headers)
      ..followRedirects = false;
    if (body != null) request.body = jsonEncode(body);
    final cloud = uri.scheme == 'https';
    final coldStart = cloud && (path.startsWith('/auth/') || path == '/health');
    final timeout = Duration(seconds: coldStart ? 75 : 20);
    late http.StreamedResponse response;
    late String text;
    try {
      response = await _transport.send(request).timeout(timeout);
      text = await response.stream.bytesToString().timeout(timeout);
    } on TimeoutException {
      throw ApiException(
        0,
        'Backend connection timed out. A free server may be starting. Retry shortly.',
      );
    } on http.ClientException {
      throw ApiException(
        0,
        'Cannot reach the backend. Check your connection and retry.',
      );
    }
    dynamic decoded;
    try {
      decoded = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
    } on FormatException {
      throw ApiException(
        response.statusCode,
        'Backend is temporarily unavailable. Retry shortly.',
      );
    }
    final authenticationError = _isAuthenticationError(decoded);
    if (response.statusCode == 401 &&
        authenticationError &&
        retryAfterRefresh &&
        refreshToken != null &&
        path != '/auth/refresh' &&
        path != '/auth/login') {
      try {
        await (_refreshing ??= _refreshAccessToken().whenComplete(
          () => _refreshing = null,
        ));
        return await _requestAny(
          method,
          path,
          body: body,
          retryAfterRefresh: false,
        );
      } on ApiException catch (error) {
        // A failed refresh proves the saved authentication pair is no longer
        // usable. Business-operation 401 responses never enter this branch.
        if (error.status == 401) {
          await clearCredentials();
          onSessionExpired?.call();
        }
        rethrow;
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      if (response.statusCode == 401 &&
          !path.startsWith('/auth/') &&
          authenticationError) {
        await clearCredentials();
        onSessionExpired?.call();
      }
      throw ApiException(
        response.statusCode,
        (decoded is Map ? decoded['detail'] ?? text : text).toString(),
        code: decoded is Map
            ? ((decoded['detail'] is Map)
                  ? decoded['detail']['code']?.toString()
                  : decoded['code']?.toString())
            : null,
      );
    }
    return decoded;
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool retryAfterRefresh = true,
  }) async {
    final decoded = await _requestAny(
      method,
      path,
      body: body,
      retryAfterRefresh: retryAfterRefresh,
    );
    if (decoded is! Map) {
      throw FormatException('Expected a JSON object from $path.');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<void> _storeCredentials(Map<String, dynamic> result) async {
    final user = result['user'] as Map?;
    if (_academicUser != null &&
        (_academicUser != user?['id'] || _academicRole != user?['role'])) {
      await _invalidateAcademic();
      _cacheGeneration++;
      invalidateDashboardCache();
    }
    accessToken = result['access_token'] as String?;
    refreshToken = result['refresh_token'] as String?;
    if (accessToken == null || refreshToken == null) {
      throw const FormatException(
        'Authentication response did not contain tokens.',
      );
    }
    await _storage.write(
      key: _credentialKey,
      value: jsonEncode({
        'access': accessToken,
        'refresh': refreshToken,
        'user_id': user?['id'],
        'role': user?['role'],
      }),
    );
    _academicUser = (result['user'] as Map?)?['id'] as String?;
    _academicRole = user?['role'] as String?;
  }

  Future<void> clearCredentials() async {
    _cacheGeneration++;
    if (_academicUser != null && _academicRole != null) {
      await _invalidateAcademic();
    }
    accessToken = null;
    refreshToken = null;
    _academicUser = null;
    _academicRole = null;
    academicOffline = dashboardOffline = false;
    _offlineAcademicPaths.clear();
    await _storage.delete(key: _credentialKey);
    invalidateDashboardCache();
  }

  void invalidateDashboardCache() {
    _studentDashboardCache = null;
    _facultyDashboardCache = null;
  }

  Future<Map<String, dynamic>> login(String identifier, String password) async {
    final result = await _request(
      'POST',
      '/auth/login',
      body: {'identifier': identifier, 'password': password},
    );
    await _storeCredentials(result);
    return Map<String, dynamic>.from(result['user'] as Map);
  }

  Future<Map<String, dynamic>> demoLogin(String userId) async {
    final result = await _request(
      'POST',
      '/auth/demo-login',
      body: {'user_id': userId},
    );
    await _storeCredentials(result);
    return Map<String, dynamic>.from(result['user'] as Map);
  }

  Future<void> _refreshAccessToken() async {
    final token = refreshToken;
    if (token == null) {
      throw const FormatException('No refresh token is available.');
    }
    final result = await _request(
      'POST',
      '/auth/refresh',
      body: {'refresh_token': token},
    );
    await _storeCredentials(result);
  }

  Future<Map<String, dynamic>?> restoreSession() async {
    final saved = await _storage.read(key: _credentialKey);
    if (saved == null) return null;
    final credentials = jsonDecode(saved) as Map;
    accessToken = credentials['access'] as String?;
    refreshToken = credentials['refresh'] as String?;
    _academicUser = credentials['user_id'] as String?;
    _academicRole = credentials['role'] as String?;
    if (accessToken == null && refreshToken == null) return null;
    try {
      final result = await _request('GET', '/auth/me');
      _academicUser = result['id'] as String?;
      _academicRole = result['role'] as String?;
      return result;
    } on ApiException catch (error) {
      if (error.status != 401) rethrow;
      await clearCredentials();
      return null;
    }
  }

  Future<void> logout() async {
    final currentRefresh = refreshToken;
    try {
      await _request(
        'POST',
        '/auth/logout',
        body: currentRefresh == null ? null : {'refresh_token': currentRefresh},
        retryAfterRefresh: false,
      );
    } finally {
      await clearCredentials();
    }
  }

  Future<Map<String, dynamic>> startSession(String subject) =>
      _request('POST', '/sessions/start', body: {'subject': subject});

  Future<Map<String, dynamic>> registerGattKey({
    required String sessionId,
    required String publicKey,
  }) => _request(
    'POST',
    '/sessions/$sessionId/gatt-key',
    body: {'algorithm': 'Ed25519', 'public_key': publicKey},
  );

  Future<Map<String, dynamic>> issueProximityChallenge({
    required String sessionId,
    required String qrToken,
  }) => _request(
    'POST',
    '/sessions/$sessionId/proximity-challenges',
    body: {'qr_token': qrToken},
  );

  Future<Map<String, dynamic>> getQr(String sessionId) =>
      _request('GET', '/sessions/$sessionId/qr');

  Future<Map<String, dynamic>> verifyAttendance({
    required String qrToken,
    required String bleId,
    String? challengeId,
    String? bleSignature,
  }) async {
    final result = await _request(
      'POST',
      '/attendance/verify',
      body: {
        'qr_token': qrToken,
        'ble_id': bleId,
        'ble_challenge': '${DateTime.now().microsecondsSinceEpoch}-${_nonce()}',
        ...?challengeId == null ? null : {'challenge_id': challengeId},
        ...?bleSignature == null ? null : {'ble_signature': bleSignature},
        ...?challengeId == null ? null : {'protocol_version': 1},
      },
    );
    invalidateDashboardCache();
    await _invalidateAcademic();
    return result;
  }

  Future<bool> health() async {
    final uri = Uri.parse('${baseUrl.replaceFirst(RegExp(r'/$'), '')}/health');
    final response = await _transport
        .get(uri)
        .timeout(Duration(seconds: uri.scheme == 'https' ? 75 : 12));
    return response.statusCode == 200;
  }

  Future<String> verificationMode() async {
    final result = await _request('GET', '/health');
    return result['ble_verification_mode'] as String? ?? 'prototype';
  }

  Future<Map<String, dynamic>> requestFallback(
    String studentId, {
    String? sessionId,
  }) => _request(
    'POST',
    '/faculty-codes',
    body: {
      'student_id': studentId,
      ...?sessionId == null ? null : {'session_id': sessionId},
    },
  );

  Future<Map<String, dynamic>> submitFallback({
    required String codeId,
    required String code,
  }) => _request('POST', '/faculty-codes/$codeId/verify', body: {'code': code});

  Future<Map<String, dynamic>> submitFallbackCode(String code) =>
      _request('POST', '/faculty-codes/submit', body: {'code': code});

  Future<Map<String, dynamic>> confirmFallback(String codeId) async {
    final result = await _request('POST', '/faculty-codes/$codeId/confirm');
    invalidateDashboardCache();
    await _invalidateAcademic();
    return result;
  }

  Future<Map<String, dynamic>> rejectFallback(
    String codeId, {
    String? reason,
  }) => _request(
    'POST',
    '/faculty-codes/$codeId/reject',
    body: {
      ...?reason == null ? null : {'reason': reason},
    },
  );

  Future<List<dynamic>> pendingFallbacks(String sessionId) async =>
      (await _requestAny('GET', '/faculty-codes/pending?session_id=$sessionId'))
          as List<dynamic>;

  Future<Map<String, dynamic>> closeSession(String sessionId) async {
    final result = await _request('POST', '/sessions/$sessionId/close');
    invalidateDashboardCache();
    await _invalidateAcademic();
    return result;
  }

  Future<List<dynamic>> attendance(String sessionId) async =>
      (await _requestAny('GET', '/attendance/$sessionId')) as List<dynamic>;

  Future<List<dynamic>> facultySessions() async =>
      (await _requestAny('GET', '/sessions')) as List<dynamic>;

  Future<List<dynamic>> activeFacultySessions() async =>
      (await _requestAny('GET', '/sessions?status=active')) as List<dynamic>;

  Future<List<dynamic>> myAttendance() async =>
      (await _requestAny('GET', '/attendance/my')) as List<dynamic>;

  Future<Map<String, dynamic>> attendanceStatus(String sessionId) async =>
      _request('GET', '/attendance/status/$sessionId');

  Future<Map<String, dynamic>> studentDashboard({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _studentDashboardCache != null) {
      return _studentDashboardCache!;
    }
    final future = _cachedRead<Map<String, dynamic>>(
      'student-dashboard',
      () => _request('GET', '/attendance/dashboard'),
    );
    _studentDashboardCache = future;
    try {
      return await future;
    } catch (_) {
      if (identical(_studentDashboardCache, future)) {
        _studentDashboardCache = null;
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> facultyDashboard({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _facultyDashboardCache != null) {
      return _facultyDashboardCache!;
    }
    final future = _cachedRead<Map<String, dynamic>>(
      'faculty-dashboard',
      () => _request('GET', '/faculty/dashboard'),
    );
    _facultyDashboardCache = future;
    try {
      return await future;
    } catch (_) {
      if (identical(_facultyDashboardCache, future)) {
        _facultyDashboardCache = null;
      }
      rethrow;
    }
  }

  Future<List<dynamic>> users({
    String search = '',
    int offset = 0,
  }) async => (await _requestAny(
    'GET',
    '/admin/users?search=${Uri.encodeQueryComponent(search)}&offset=$offset',
  )) as List<dynamic>;
  Future<Map<String, dynamic>> saveUser(
    Map<String, dynamic> data, {
    String? id,
  }) => _request(
    id == null ? 'POST' : 'PATCH',
    id == null ? '/admin/users' : '/admin/users/$id',
    body: data,
  );

  String get _academicPrefix =>
      'academic.${BackendConfig.normalize(baseUrl)}.${_academicRole ?? ''}.${_academicUser ?? ''}';
  bool _temporaryFailure(ApiException error) =>
      [0, 502, 503, 504].contains(error.status);

  Future<T> _cachedRead<T>(
    String path,
    Future<T> Function() fetch, {
    bool dashboard = true,
  }) async {
    final prefix = _academicPrefix;
    final generation = _cacheGeneration;
    final canCache = _academicUser != null && _academicRole != null;
    final key = '$prefix.$path';
    try {
      final result = await fetch();
      if (generation != _cacheGeneration) {
        throw ApiException(401, 'Session changed.');
      }
      if (dashboard) {
        dashboardOffline = false;
      } else {
        _offlineAcademicPaths.remove(path);
        academicOffline = _offlineAcademicPaths.isNotEmpty;
      }
      if (canCache) await _storage.write(key: key, value: jsonEncode(result));
      return result;
    } on ApiException catch (e) {
      if (_temporaryFailure(e) && canCache && generation == _cacheGeneration) {
        final saved = await _storage.read(key: key);
        if (saved != null && generation == _cacheGeneration) {
          if (dashboard) {
            dashboardOffline = true;
          } else {
            _offlineAcademicPaths.add(path);
            academicOffline = true;
          }
          return jsonDecode(saved) as T;
        }
      }
      rethrow;
    }
  }

  Future<dynamic> academicGet(String path) async {
    if (path.startsWith('analytics') || path.startsWith('timetable')) {
      return _cachedRead(
        path,
        () => _requestAny('GET', '/academics/$path'),
        dashboard: false,
      );
    }
    return _requestAny('GET', '/academics/$path');
  }

  Future<void> _invalidateAcademic() async {
    final prefix = '$_academicPrefix.';
    final legacyPrefix = 'academic.${BackendConfig.normalize(baseUrl)}.$_academicUser.';
    final keys = (await _storage.readAll()).keys
        .where((key) => key.startsWith(prefix) || key.startsWith(legacyPrefix))
        .toList();
    for (final key in keys) {
      await _storage.delete(key: key);
    }
  }

  Future<Map<String, dynamic>> academicPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    final result = await _request('POST', '/academics/$path', body: body);
    await _invalidateAcademic();
    return result;
  }

  Future<Map<String, dynamic>> academicPatch(
    String path,
    Map<String, dynamic> body,
  ) async {
    final result = await _request('PATCH', '/academics/$path', body: body);
    await _invalidateAcademic();
    return result;
  }

  Future<Uint8List> academicExport(
    String type,
    String format, {
    Map<String, String> filters = const {},
  }) async {
    final uri = Uri.parse(
      '${baseUrl.replaceFirst(RegExp(r'/$'), '')}/academics/exports/$type',
    ).replace(queryParameters: {'format': format, ...filters});
    Future<http.Response> fetch() async => _transport
        .get(uri, headers: _headers)
        .timeout(const Duration(seconds: 90));
    var response = await fetch();
    if (response.statusCode == 401 && refreshToken != null) {
      await (_refreshing ??= _refreshAccessToken().whenComplete(
        () => _refreshing = null,
      ));
      response = await fetch();
    }
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'Report download failed.');
    }
    return response.bodyBytes;
  }

  String _nonce() => DateTime.now().millisecondsSinceEpoch.toRadixString(36);
}
