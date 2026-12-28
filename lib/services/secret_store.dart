import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Encrypted credential storage backed by Android Keystore / iOS Keychain,
/// with an in-memory fallback for widget tests or unsupported environments.
class SecretStore {
  SecretStore._();

  static final SecretStore instance = SecretStore._();

  static const String _webDavPrefix = 'svplayer.webdav.pwd.';

  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final Map<String, String> _memoryFallback = {};

  Future<void> saveWebDavPassword(String serverId, String password) async {
    final key = '$_webDavPrefix$serverId';
    if (password.isEmpty) {
      await deleteWebDavPassword(serverId);
      return;
    }
    try {
      await _storage.write(key: key, value: password);
    } catch (_) {
      _memoryFallback[key] = password;
    }
  }

  Future<String> readWebDavPassword(String serverId) async {
    final key = '$_webDavPrefix$serverId';
    try {
      return await _storage.read(key: key) ?? _memoryFallback[key] ?? '';
    } catch (_) {
      return _memoryFallback[key] ?? '';
    }
  }

  Future<void> deleteWebDavPassword(String serverId) async {
    final key = '$_webDavPrefix$serverId';
    _memoryFallback.remove(key);
    try {
      await _storage.delete(key: key);
    } catch (_) {
      // Ignore deletion errors on unsupported platforms.
    }
  }
}
