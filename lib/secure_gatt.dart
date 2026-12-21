import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Client-side Ed25519 key custody and canonical challenge signing.
/// Private key bytes never enter QR payloads, BLE advertisements, logs, or API
/// requests. The secure-storage plugin delegates persistence to Android Keystore.
class SecureGatt {
  SecureGatt({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  static const protocolVersion = 1;
  final FlutterSecureStorage _storage;
  final Ed25519 _algorithm = Ed25519();

  Future<SimpleKeyPair> _keyPair(String sessionId) async {
    final key = await _storage.read(key: 'smart_attendance.gatt.$sessionId');
    if (key == null) {
      final pair = await _algorithm.newKeyPair();
      final seed = await pair.extractPrivateKeyBytes();
      await _storage.write(key: 'smart_attendance.gatt.$sessionId', value: base64UrlEncode(seed));
      return pair;
    }
    final seed = base64Url.decode(base64Url.normalize(key));
    return _algorithm.newKeyPairFromSeed(seed);
  }

  Future<String> publicKey(String sessionId) async {
    final public = await (await _keyPair(sessionId)).extractPublicKey();
    return base64UrlEncode(public.bytes).replaceAll('=', '');
  }

  Future<String> signChallenge(String sessionId, String challengeBase64) async {
    final bytes = base64Url.decode(base64Url.normalize(challengeBase64));
    final signature = await _algorithm.sign(bytes, keyPair: await _keyPair(sessionId));
    return base64UrlEncode(signature.bytes).replaceAll('=', '');
  }

  /// Validates the server-issued challenge shape before it is sent over GATT.
  static Map<String, dynamic> decodeChallenge(String challengeBase64) {
    final bytes = base64Url.decode(base64Url.normalize(challengeBase64));
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map || value['protocol_version'] != protocolVersion) {
      throw const FormatException('Unsupported GATT challenge');
    }
    return Map<String, dynamic>.from(value);
  }

  static Uint8List challengeBytes(String challengeBase64) =>
      Uint8List.fromList(base64Url.decode(base64Url.normalize(challengeBase64)));
}
