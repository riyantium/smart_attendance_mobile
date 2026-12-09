import 'dart:convert';

import 'package:http/http.dart' as http;

class ApiClient {
  ApiClient({required this.baseUrl});

  final String baseUrl;
  String? accessToken;

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (accessToken != null) 'Authorization': 'Bearer $accessToken',
  };

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('${baseUrl.replaceFirst(RegExp(r'/$'), '')}$path');
    final request = http.Request(method, uri)..headers.addAll(_headers);
    if (body != null) request.body = jsonEncode(body);
    final response = await request.send();
    final text = await response.stream.bytesToString();
    final decoded = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(decoded is Map ? decoded['detail'] ?? text : text);
    }
    return Map<String, dynamic>.from(decoded as Map);
  }

  Future<Map<String, dynamic>> login(String userId) async {
    final result = await _request(
      'POST',
      '/auth/demo-login',
      body: {'user_id': userId},
    );
    accessToken = result['access_token'] as String;
    return Map<String, dynamic>.from(result['user'] as Map);
  }

  Future<Map<String, dynamic>> startSession(String subject) =>
      _request('POST', '/sessions/start', body: {'subject': subject});

  Future<Map<String, dynamic>> getQr(String sessionId) =>
      _request('GET', '/sessions/$sessionId/qr');

  Future<Map<String, dynamic>> verifyAttendance({
    required String qrToken,
    required String bleId,
  }) => _request(
    'POST',
    '/attendance/verify',
    body: {
      'qr_token': qrToken,
      'ble_id': bleId,
      'ble_challenge': '${DateTime.now().microsecondsSinceEpoch}-${_nonce()}',
    },
  );

  Future<List<dynamic>> attendance(String sessionId) async =>
      (await _request('GET', '/attendance/$sessionId')) as List<dynamic>;

  String _nonce() => DateTime.now().millisecondsSinceEpoch.toRadixString(36);
}
