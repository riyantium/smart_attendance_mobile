import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class ApiClient {
  ApiClient({required this.baseUrl, FlutterSecureStorage? storage})
    : _storage = storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
          );

  final String baseUrl;
  final FlutterSecureStorage _storage;
  String? accessToken;
  String? refreshToken;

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
    final request = http.Request(method, uri)..headers.addAll(_headers);
    if (body != null) request.body = jsonEncode(body);
    final response = await request.send().timeout(const Duration(seconds: 12));
    final text = await response.stream.bytesToString();
    final decoded = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
    if (response.statusCode == 401 &&
        retryAfterRefresh &&
        refreshToken != null &&
        path != '/auth/refresh' &&
        path != '/auth/login') {
      try {
        await _refreshAccessToken();
        return await _requestAny(
          method,
          path,
          body: body,
          retryAfterRefresh: false,
        );
      } catch (_) {
        await clearCredentials();
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(decoded is Map ? decoded['detail'] ?? text : text);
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
    accessToken = result['access_token'] as String?;
    refreshToken = result['refresh_token'] as String?;
    if (accessToken == null || refreshToken == null) {
      throw const FormatException('Authentication response did not contain tokens.');
    }
    await _storage.write(key: 'smart_attendance.access_token', value: accessToken);
    await _storage.write(key: 'smart_attendance.refresh_token', value: refreshToken);
  }

  Future<void> clearCredentials() async {
    accessToken = null;
    refreshToken = null;
    await _storage.delete(key: 'smart_attendance.access_token');
    await _storage.delete(key: 'smart_attendance.refresh_token');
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
    final result = await _request('POST', '/auth/demo-login', body: {'user_id': userId});
    await _storeCredentials(result);
    return Map<String, dynamic>.from(result['user'] as Map);
  }

  Future<void> _refreshAccessToken() async {
    final token = refreshToken;
    if (token == null) throw const FormatException('No refresh token is available.');
    final result = await _request(
      'POST',
      '/auth/refresh',
      body: {'refresh_token': token},
    );
    await _storeCredentials(result);
  }

  Future<Map<String, dynamic>?> restoreSession() async {
    accessToken = await _storage.read(key: 'smart_attendance.access_token');
    refreshToken = await _storage.read(key: 'smart_attendance.refresh_token');
    if (accessToken == null && refreshToken == null) return null;
    try {
      final result = await _request('GET', '/auth/me');
      return result;
    } catch (_) {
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
  }) => _request('POST', '/sessions/$sessionId/gatt-key', body: {
        'algorithm': 'Ed25519',
        'public_key': publicKey,
      });

  Future<Map<String, dynamic>> issueProximityChallenge({
    required String sessionId,
    required String qrToken,
  }) => _request('POST', '/sessions/$sessionId/proximity-challenges', body: {
        'qr_token': qrToken,
      });

  Future<Map<String, dynamic>> getQr(String sessionId) =>
      _request('GET', '/sessions/$sessionId/qr');

  Future<Map<String, dynamic>> verifyAttendance({
    required String qrToken,
    required String bleId,
    String? challengeId,
    String? bleSignature,
  }) => _request(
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

  Future<bool> health() async {
    final uri = Uri.parse('${baseUrl.replaceFirst(RegExp(r'/$'), '')}/health');
    final response = await http.get(uri).timeout(const Duration(seconds: 5));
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

  Future<Map<String, dynamic>> confirmFallback(String codeId) =>
      _request('POST', '/faculty-codes/$codeId/confirm');

  Future<Map<String, dynamic>> rejectFallback(
    String codeId, {
    String? reason,
  }) => _request(
    'POST',
    '/faculty-codes/$codeId/reject',
    body: {...?reason == null ? null : {'reason': reason}},
  );

  Future<List<dynamic>> pendingFallbacks(String sessionId) async =>
      (await _requestAny('GET', '/faculty-codes/pending?session_id=$sessionId'))
          as List<dynamic>;

  Future<Map<String, dynamic>> closeSession(String sessionId) =>
      _request('POST', '/sessions/$sessionId/close');

  Future<List<dynamic>> attendance(String sessionId) async =>
      (await _requestAny('GET', '/attendance/$sessionId')) as List<dynamic>;

  String _nonce() => DateTime.now().millisecondsSinceEpoch.toRadixString(36);
}

