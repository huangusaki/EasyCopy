import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/services/persistence/atomic_json_file.dart';
import 'package:reader/services/proxy_credentials_store.dart';

typedef AppPreferencesDirectoryProvider = Future<Directory> Function();

class AppPreferencesStore {
  AppPreferencesStore({
    AppPreferencesDirectoryProvider? directoryProvider,
    ProxyCredentialsStore? proxyCredentialsStore,
  }) : _proxyCredentialsStore =
           proxyCredentialsStore ?? ProxyCredentialsStore.instance,
       _file = AtomicJsonFile<AppPreferences>(
         directoryProvider: directoryProvider ?? getApplicationSupportDirectory,
         relativePath: 'app_preferences.json',
         decode: (Object? json) =>
             AppPreferences.fromJson(json as Map<String, Object?>),
         encode: (AppPreferences preferences) => preferences.toJson(),
       );

  final AtomicJsonFile<AppPreferences> _file;
  final ProxyCredentialsStore _proxyCredentialsStore;

  Future<AppPreferences> read() async {
    AppPreferences preferences;
    try {
      preferences = await _file.read() ?? const AppPreferences();
    } catch (_) {
      return const AppPreferences();
    }
    final NetworkPreferences network = preferences.networkPreferences;
    if (network.customProxyUrl.isEmpty ||
        NetworkPreferences.extractProxyCredentials(network.customProxyUrl) !=
            null) {
      return preferences;
    }
    try {
      final ProxyCredentials? saved = await _proxyCredentialsStore.readForProxy(
        network.customProxyUrl,
      );
      if (saved != null && !saved.isEmpty) {
        final String? mergedUrl = NetworkPreferences.applyProxyCredentials(
          network.customProxyUrl,
          saved,
        );
        if (mergedUrl != null) {
          return preferences.copyWith(
            networkPreferences: network.copyWith(customProxyUrl: mergedUrl),
          );
        }
      }
    } catch (_) {
      // 安全存储暂不可用时不阻断普通偏好读取。
    }
    return preferences;
  }

  Future<void> write(
    AppPreferences preferences, {
    bool proxyChanged = false,
  }) async {
    // 启动时可能只读到脱敏地址，保存其他偏好时不能据此清除凭据。
    if (!proxyChanged) return _file.write(preferences);
    final previous = await _file.read();
    await _file.write(preferences);
    final proxyUrl = preferences.networkPreferences.customProxyUrl;
    try {
      await _proxyCredentialsStore.save(
        proxyUrl: proxyUrl,
        credentials: NetworkPreferences.extractProxyCredentials(proxyUrl),
      );
    } catch (_) {
      // Keep the saved address paired with the credentials that still exist.
      await _file.write(previous ?? const AppPreferences());
      rethrow;
    }
  }
}
