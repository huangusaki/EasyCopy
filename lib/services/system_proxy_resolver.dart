import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:reader/config/app_config.dart';
import 'package:reader/models/network_preferences.dart';
import 'package:reader/utils/platform_capabilities.dart';

part 'system_proxy_resolver/windows.dart';

/// 系统代理存在但当前不受支持或配置无效（例如 iOS PAC 自动代理）。
class SystemProxyConfigurationException implements Exception {
  const SystemProxyConfigurationException(this.message);

  final String message;

  String get displayMessage =>
      message.contains('系统代理') ? message : '系统代理不可用：$message';

  @override
  String toString() => displayMessage;
}

@immutable
class SystemProxyConfig {
  const SystemProxyConfig({
    this.httpProxy,
    this.httpsProxy,
    this.allProxy,
    this.autoConfigUrl,
    this.error,
    this.bypassPatterns = const <String>[],
  });

  static const SystemProxyConfig none = SystemProxyConfig();

  final String? httpProxy;
  final String? httpsProxy;
  final String? allProxy;
  final String? autoConfigUrl;
  final String? error;
  final List<String> bypassPatterns;

  bool get hasProxy =>
      (httpsProxy ?? '').isNotEmpty ||
      (httpProxy ?? '').isNotEmpty ||
      (allProxy ?? '').isNotEmpty;

  String? get primaryDisplayUrl {
    final proxy = httpsProxy ?? httpProxy ?? allProxy;
    return proxy == null
        ? null
        : NetworkPreferences.stripProxyCredentials(proxy);
  }

  /// 返回对指定 URI 生效的代理 URL；若命中 bypass 列表或无代理返回 null。
  String? proxyForUri(Uri uri) {
    if (error != null) throw SystemProxyConfigurationException(error!);
    if (autoConfigUrl != null) {
      throw const SystemProxyConfigurationException('系统代理脚本尚未解析。');
    }
    if (!hasProxy) {
      return null;
    }
    if (shouldBypassHost(uri.host)) {
      return null;
    }
    final String scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') {
      return httpsProxy ?? allProxy ?? httpProxy;
    }
    if (scheme == 'http') {
      return httpProxy ?? allProxy ?? httpsProxy;
    }
    return allProxy ?? httpsProxy ?? httpProxy;
  }

  bool shouldBypassHost(String host) {
    final String normalizedHost = host.trim().toLowerCase();
    if (normalizedHost.isEmpty) {
      return false;
    }
    for (final String rawPattern in bypassPatterns) {
      final String pattern = rawPattern.trim().toLowerCase();
      if (pattern.isEmpty) {
        continue;
      }
      if (pattern == '<local>') {
        if (!normalizedHost.contains('.') ||
            normalizedHost == 'localhost' ||
            normalizedHost == '127.0.0.1' ||
            normalizedHost == '::1') {
          return true;
        }
        continue;
      }
      if (pattern == '*') {
        return true;
      }
      if (pattern.startsWith('*.')) {
        final String suffix = pattern.substring(1);
        final String bare = pattern.substring(2);
        if (normalizedHost == bare || normalizedHost.endsWith(suffix)) {
          return true;
        }
        continue;
      }
      if (pattern.startsWith('.')) {
        if (normalizedHost.endsWith(pattern) ||
            normalizedHost == pattern.substring(1)) {
          return true;
        }
        continue;
      }
      if (pattern.endsWith('.*')) {
        final String prefix = pattern.substring(0, pattern.length - 1);
        if (normalizedHost.startsWith(prefix)) {
          return true;
        }
        continue;
      }
      if (normalizedHost == pattern) {
        return true;
      }
    }
    return false;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is SystemProxyConfig &&
        other.httpProxy == httpProxy &&
        other.httpsProxy == httpsProxy &&
        other.allProxy == allProxy &&
        other.autoConfigUrl == autoConfigUrl &&
        other.error == error &&
        listEquals(other.bypassPatterns, bypassPatterns);
  }

  @override
  int get hashCode => Object.hash(
    httpProxy,
    httpsProxy,
    allProxy,
    autoConfigUrl,
    error,
    Object.hashAll(bypassPatterns),
  );
}

typedef SystemProxyDetector = Future<SystemProxyConfig> Function();

/// 跨平台系统代理探测器：
/// - Windows：通过 WinHTTP FFI 读取当前用户的 IE/系统代理配置；
/// - Android：通过平台方法通道读取 ConnectivityManager.defaultProxy；
/// - iOS：由 CFNetwork 按目标网址处理系统代理和例外规则；
/// - 其余平台与兜底：读取标准进程代理环境变量。
class SystemProxyResolver {
  SystemProxyResolver({
    SystemProxyDetector? detector,
    Duration cacheTtl = const Duration(seconds: 5),
    DateTime Function()? now,
    @visibleForTesting bool? isIOS,
    @visibleForTesting Future<SendPort> Function()? windowsWorkerStarter,
  }) : _detector = detector,
       _cacheTtl = cacheTtl,
       _now = now ?? DateTime.now,
       _isIOS = isIOS,
       _windows = _WindowsProxy(starter: windowsWorkerStarter);

  static final SystemProxyResolver instance = SystemProxyResolver();

  static const MethodChannel _platformChannel = MethodChannel(
    'easy_copy/reader_platform/methods',
  );
  static const int _maxTargetEntries = 64;

  final SystemProxyDetector? _detector;
  final Duration _cacheTtl;
  final DateTime Function() _now;
  final bool? _isIOS;
  final _WindowsProxy _windows;

  SystemProxyConfig _cached = SystemProxyConfig.none;
  SystemProxyConfig? _siteProxy;
  DateTime? _cachedAt;
  Future<SystemProxyConfig>? _pending;
  final Map<String, ({SystemProxyConfig config, DateTime checkedAt})>
  _targetCache = <String, ({SystemProxyConfig config, DateTime checkedAt})>{};
  final Map<String, Future<SystemProxyConfig>> _targetPending =
      <String, Future<SystemProxyConfig>>{};

  SystemProxyConfig get lastKnown => _siteProxy ?? _cached;

  void invalidate() {
    _cachedAt = null;
    _cached = SystemProxyConfig.none;
    _pending = null;
    _windows.close();
    _clearTargets();
  }

  void _clearTargets() {
    _siteProxy = null;
    _targetCache.clear();
    _targetPending.clear();
  }

  Future<SystemProxyConfig> resolve({
    bool forceRefresh = false,
    Uri? target,
  }) async {
    if ((_isIOS ?? Platform.isIOS) && _detector == null) {
      return _resolveTarget(
        target ?? AppConfig.baseUri,
        forceRefresh: forceRefresh,
      );
    }
    final settings = await _loadSettings(forceRefresh: forceRefresh);
    final script = settings.autoConfigUrl;
    if (script == null) return settings;
    return _resolveTarget(
      target ?? AppConfig.baseUri,
      forceRefresh: forceRefresh,
      script: script,
    );
  }

  Future<SystemProxyConfig> _loadSettings({bool forceRefresh = false}) {
    if (forceRefresh) {
      _cachedAt = null;
      _pending = null;
    }
    final DateTime? checkedAt = _cachedAt;
    if (checkedAt != null && _now().difference(checkedAt) < _cacheTtl) {
      return Future<SystemProxyConfig>.value(_cached);
    }
    final existing = _pending;
    if (existing != null) return existing;
    late final Future<SystemProxyConfig> pending;
    pending = _detect()
        .then<SystemProxyConfig>((settings) {
          if (!identical(_pending, pending)) {
            return _loadSettings();
          }
          if (settings != _cached) _clearTargets();
          _cached = settings;
          _cachedAt = _now();
          return settings;
        })
        .whenComplete(() {
          if (identical(_pending, pending)) {
            _pending = null;
          }
        });
    return _pending = pending;
  }

  Future<SystemProxyConfig> _resolveTarget(
    Uri uri, {
    required bool forceRefresh,
    String? script,
  }) {
    // WinHTTP hides HTTPS paths from PAC. Plain HTTP rules can depend on path and query.
    final key = script != null && uri.scheme == 'http'
        ? uri.removeFragment().toString()
        : uri.origin;
    final cached = _targetCache.remove(key);
    if (!forceRefresh) {
      if (cached != null && _now().difference(cached.checkedAt) < _cacheTtl) {
        _targetCache[key] = cached;
        return Future<SystemProxyConfig>.value(cached.config);
      }
      final existing = _targetPending[key];
      if (existing != null) {
        return existing;
      }
    }
    late final Future<SystemProxyConfig> pending;
    final lookup = script == null
        ? _resolveIos(uri)
        : _windows.resolveScript(script, uri);
    pending = lookup
        .then<SystemProxyConfig>((result) {
          // 刷新或切网后，先发后到的查询也要使用最新结果。
          if (!identical(_targetPending[key], pending)) {
            return resolve(target: uri);
          }
          final now = _now();
          if (_targetCache.length >= _maxTargetEntries) {
            _targetCache.removeWhere(
              (_, value) => now.difference(value.checkedAt) >= _cacheTtl,
            );
            if (_targetCache.length >= _maxTargetEntries) {
              _targetCache.remove(_targetCache.keys.first);
            }
          }
          _targetCache[key] = (config: result, checkedAt: now);
          if (uri.origin == AppConfig.baseUri.origin) _siteProxy = result;
          return result;
        })
        .whenComplete(() {
          if (identical(_targetPending[key], pending)) {
            _targetPending.remove(key);
          }
        });
    return _targetPending[key] = pending;
  }

  Future<SystemProxyConfig> _resolveIos(Uri uri) async {
    // 站点、图床和 DNS 可能分别命中不同的例外规则，按目标主机短期缓存并合并并发查询。
    try {
      final proxy = await PlatformCapabilities.iosChannel.invokeMethod<String>(
        'systemProxy',
        uri.toString(),
      );
      return SystemProxyConfig(allProxy: proxy);
    } on MissingPluginException {
      return SystemProxyConfig.none;
    } on PlatformException catch (error) {
      return SystemProxyConfig(error: error.message ?? '无法读取系统代理');
    }
  }

  Future<SystemProxyConfig> _detect() async {
    try {
      return await (_detector ?? _detectPlatformProxy)();
    } catch (_) {
      return const SystemProxyConfig(error: '无法读取系统代理，请检查网络设置。');
    }
  }

  Future<SystemProxyConfig> _detectPlatformProxy() async {
    if (!kIsWeb && Platform.isWindows) {
      final SystemProxyConfig winProxy = _WindowsProxy.settings();
      if (winProxy != SystemProxyConfig.none) {
        return winProxy;
      }
    } else if (!kIsWeb && Platform.isAndroid) {
      final SystemProxyConfig androidProxy = await _readAndroidSystemProxy();
      if (androidProxy.hasProxy) {
        return androidProxy;
      }
    }
    return parseEnvironmentProxy(Platform.environment);
  }

  Future<SystemProxyConfig> _readAndroidSystemProxy() async {
    try {
      final Object? raw = await _platformChannel.invokeMethod<Object?>(
        'getSystemProxy',
      );
      if (raw is! Map) {
        return SystemProxyConfig.none;
      }
      final String host = (raw['host'] as String?)?.trim() ?? '';
      final int port = (raw['port'] as num?)?.toInt() ?? 0;
      if (host.isEmpty || port <= 0 || port > 65535) {
        return SystemProxyConfig.none;
      }
      final String formattedHost = host.contains(':') && !host.startsWith('[')
          ? '[$host]'
          : host;
      final String? normalized = NetworkPreferences.normalizeProxyUrl(
        'http://$formattedHost:$port',
      );
      if (normalized == null) {
        return SystemProxyConfig.none;
      }
      final List<String> bypass =
          ((raw['exclusionList'] as List<Object?>?) ?? const <Object?>[])
              .map((Object? item) => item?.toString().trim() ?? '')
              .where((String item) => item.isNotEmpty)
              .toList(growable: false);
      return SystemProxyConfig(
        httpProxy: normalized,
        httpsProxy: normalized,
        allProxy: normalized,
        bypassPatterns: bypass,
      );
    } on MissingPluginException {
      return SystemProxyConfig.none;
    } on PlatformException {
      return SystemProxyConfig.none;
    }
  }

  @visibleForTesting
  static SystemProxyConfig parseEnvironmentProxy(
    Map<String, String> environment,
  ) {
    String? pick(List<String> keys) {
      for (final String key in keys) {
        final String? raw = environment[key];
        if (raw == null || raw.trim().isEmpty) {
          continue;
        }
        final String? normalized = NetworkPreferences.normalizeProxyUrl(raw);
        if (normalized != null) {
          return normalized;
        }
      }
      return null;
    }

    final String? httpsProxy = pick(const <String>[
      'HTTPS_PROXY',
      'https_proxy',
    ]);
    final String? httpProxy = pick(const <String>['HTTP_PROXY', 'http_proxy']);
    final String? allProxy = pick(const <String>['ALL_PROXY', 'all_proxy']);
    final String rawNoProxy =
        environment['NO_PROXY'] ?? environment['no_proxy'] ?? '';
    final List<String> bypass = rawNoProxy
        .split(RegExp(r'[,;\s]+'))
        .map((String item) => item.trim())
        .where((String item) => item.isNotEmpty)
        .toList(growable: false);
    return SystemProxyConfig(
      httpProxy: httpProxy,
      httpsProxy: httpsProxy,
      allProxy: allProxy,
      bypassPatterns: bypass,
    );
  }

  /// 解析 Windows WinHTTP `lpszProxy` / `lpszProxyBypass` 字符串。
  /// 支持 `127.0.0.1:7890` 以及 `http=127.0.0.1:7890;https=127.0.0.1:7890;socks=127.0.0.1:7891`。
  @visibleForTesting
  static SystemProxyConfig parseWindowsProxyString(
    String rawProxy, {
    String rawBypass = '',
    String autoConfigUrl = '',
  }) {
    // 自动检测开关本身不代表有代理。仅指定脚本且没有可用手动代理时，禁止回落到直连。
    final fallback = autoConfigUrl.trim().isEmpty
        ? SystemProxyConfig.none
        : SystemProxyConfig(autoConfigUrl: autoConfigUrl.trim());
    final String trimmed = rawProxy.trim();
    if (trimmed.isEmpty) {
      return fallback;
    }
    final List<String> bypass = rawBypass
        .split(RegExp(r'[;,\s]+'))
        .map((String item) => item.trim())
        .where((String item) => item.isNotEmpty)
        .toList(growable: false);

    if (!trimmed.contains('=')) {
      // WinHTTP returns an ordered list of bare endpoints for multiple PROXY entries.
      for (final endpoint in trimmed.split(RegExp(r'[;\s]+'))) {
        final normalized = NetworkPreferences.normalizeProxyUrl(endpoint);
        if (normalized == null) continue;
        return SystemProxyConfig(
          httpProxy: normalized,
          httpsProxy: normalized,
          allProxy: normalized,
          bypassPatterns: bypass,
        );
      }
      return fallback;
    }

    String? httpProxy;
    String? httpsProxy;
    String? socksProxy;
    for (final String segment in trimmed.split(RegExp(r'[;\s]+'))) {
      final int eqIndex = segment.indexOf('=');
      if (eqIndex <= 0) {
        continue;
      }
      final String key = segment.substring(0, eqIndex).trim().toLowerCase();
      final String value = segment.substring(eqIndex + 1).trim();
      if (value.isEmpty) {
        continue;
      }
      if (key == 'http') {
        httpProxy = NetworkPreferences.normalizeProxyUrl(value);
      } else if (key == 'https') {
        httpsProxy = NetworkPreferences.normalizeProxyUrl(value);
      } else if (key == 'socks' || key == 'socks5' || key == 'socks5h') {
        final String candidate = value.contains('://')
            ? value
            : 'socks5://$value';
        socksProxy = NetworkPreferences.normalizeProxyUrl(candidate);
      }
    }
    if (httpProxy == null && httpsProxy == null && socksProxy == null) {
      return fallback;
    }
    return SystemProxyConfig(
      httpProxy: httpProxy ?? socksProxy,
      httpsProxy: httpsProxy ?? httpProxy ?? socksProxy,
      allProxy: socksProxy ?? httpsProxy ?? httpProxy,
      bypassPatterns: bypass,
    );
  }
}
