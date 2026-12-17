import 'dart:convert';

import 'package:reader/models/network_preferences.dart';
import 'package:reader/services/key_value_store.dart';

/// 将带账号密码的自定义代理凭据加密存入系统安全存储，并与脱敏后的代理服务器地址绑定：
/// - 避免凭据明文落入 `app_preferences.json`；
/// - 切换代理后即便清理旧凭据失败，也不会把旧代理的凭据错误附加到新代理上。
class ProxyCredentialsStore {
  ProxyCredentialsStore({KeyValueStore? store})
    : _store = store ?? SecureKeyValueStore();

  static final ProxyCredentialsStore instance = ProxyCredentialsStore();
  static const String _credentialsKey = 'easy_copy.network_proxy_credentials';

  final KeyValueStore _store;

  /// 仅当安全存储中记录的 `proxyTarget` 与 [proxyUrl] 脱敏后的目标完全一致时才返回凭据。
  Future<ProxyCredentials?> readForProxy(String proxyUrl) async {
    final String? expectedTarget = NetworkPreferences.stripProxyCredentials(
      proxyUrl,
    );
    if (expectedTarget == null || expectedTarget.isEmpty) {
      return null;
    }
    final String? rawValue = await _store.read(_credentialsKey);
    if ((rawValue ?? '').trim().isEmpty) {
      return null;
    }
    try {
      final Object? decoded = jsonDecode(rawValue!);
      if (decoded is! Map) {
        return null;
      }
      final Map<String, Object?> map = decoded.map(
        (Object? key, Object? value) => MapEntry(key.toString(), value),
      );
      final String storedTarget = (map['proxyTarget'] as String?)?.trim() ?? '';
      if (storedTarget.isEmpty || storedTarget != expectedTarget) {
        return null;
      }
      final ProxyCredentials credentials = ProxyCredentials.fromJson(map);
      return credentials.isEmpty ? null : credentials;
    } catch (_) {
      return null;
    }
  }

  Future<void> save({
    required String proxyUrl,
    required ProxyCredentials? credentials,
  }) async {
    final String? target = NetworkPreferences.stripProxyCredentials(proxyUrl);
    if (target == null ||
        target.isEmpty ||
        credentials == null ||
        credentials.isEmpty) {
      await clear();
      return;
    }
    await _store.write(
      _credentialsKey,
      jsonEncode(<String, Object?>{
        'proxyTarget': target,
        ...credentials.toJson(),
      }),
    );
  }

  Future<void> clear() {
    return _store.delete(_credentialsKey);
  }
}
