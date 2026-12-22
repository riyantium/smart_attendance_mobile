import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class BackendConfig {
  static const storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static String normalize(String value, {bool production = false}) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty ||
        !['http', 'https'].contains(uri.scheme) || uri.userInfo.isNotEmpty ||
        uri.hasQuery || uri.hasFragment || (production && uri.scheme != 'https')) {
      throw const FormatException('Enter a valid backend URL. Production requires HTTPS.');
    }
    return uri.replace(path: uri.path.replaceAll(RegExp(r'/+$'), '')).toString();
  }

  static Future<String?> load() => storage.read(key: 'backend_url');
  static Future<void> save(String url) => storage.write(key: 'backend_url', value: normalize(url));

  static Future<String?> loadForBuild(String configuredUrl) async {
    if (configuredUrl.isEmpty) return load();
    final configured = normalize(configuredUrl);
    final previous = await storage.read(key: 'backend_build_url');
    if (previous != configured) {
      await save(configured);
      await storage.write(key: 'backend_build_url', value: configured);
    }
    return load();
  }
}
