import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:reader/config/app_config.dart';
import 'package:reader/models/network_preferences.dart';
import 'package:reader/utils/platform_capabilities.dart';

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
    this.error,
    this.bypassPatterns = const <String>[],
  });

  static const SystemProxyConfig none = SystemProxyConfig();

  final String? httpProxy;
  final String? httpsProxy;
  final String? allProxy;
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
        other.error == error &&
        listEquals(other.bypassPatterns, bypassPatterns);
  }

  @override
  int get hashCode => Object.hash(
    httpProxy,
    httpsProxy,
    allProxy,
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
  }) : _detector = detector,
       _cacheTtl = cacheTtl,
       _now = now ?? DateTime.now,
       _isIOS = isIOS;

  static final SystemProxyResolver instance = SystemProxyResolver();

  static const MethodChannel _platformChannel = MethodChannel(
    'easy_copy/reader_platform/methods',
  );
  static const int _maxIosCacheEntries = 64;

  final SystemProxyDetector? _detector;
  final Duration _cacheTtl;
  final DateTime Function() _now;
  final bool? _isIOS;

  SystemProxyConfig _cached = SystemProxyConfig.none;
  DateTime? _cachedAt;
  Future<SystemProxyConfig>? _pending;
  final Map<String, ({SystemProxyConfig config, DateTime checkedAt})>
  _iosCache = <String, ({SystemProxyConfig config, DateTime checkedAt})>{};
  final Map<String, Future<SystemProxyConfig>> _iosPending =
      <String, Future<SystemProxyConfig>>{};

  SystemProxyConfig get lastKnown => _cached;

  void invalidate() {
    _cachedAt = null;
    _iosCache.clear();
    _iosPending.clear();
  }

  Future<SystemProxyConfig> resolve({bool forceRefresh = false, Uri? target}) {
    if ((_isIOS ?? Platform.isIOS) && _detector == null) {
      return _resolveIosCached(
        target ?? AppConfig.baseUri,
        forceRefresh: forceRefresh,
      );
    }
    final DateTime? checkedAt = _cachedAt;
    if (!forceRefresh &&
        checkedAt != null &&
        _now().difference(checkedAt) < _cacheTtl) {
      return Future<SystemProxyConfig>.value(_cached);
    }
    return _pending ??= _detect().whenComplete(() => _pending = null);
  }

  static String _iosCacheKey(Uri uri) {
    final String scheme = uri.scheme.toLowerCase();
    final String host = uri.host.toLowerCase();
    final int port = uri.hasPort ? uri.port : (scheme == 'https' ? 443 : 80);
    return '$scheme://$host:$port';
  }

  Future<SystemProxyConfig> _resolveIosCached(
    Uri uri, {
    required bool forceRefresh,
  }) {
    final String key = _iosCacheKey(uri);
    if (!forceRefresh) {
      final cached = _iosCache[key];
      if (cached != null && _now().difference(cached.checkedAt) < _cacheTtl) {
        return Future<SystemProxyConfig>.value(cached.config);
      }
      final existing = _iosPending[key];
      if (existing != null) {
        return existing;
      }
    } else {
      _iosCache.remove(key);
    }
    late final Future<SystemProxyConfig> pending;
    pending = _resolveIos(uri)
        .then<SystemProxyConfig>((result) {
          // 刷新或切网后，先发后到的查询也要使用最新结果。
          if (!identical(_iosPending[key], pending)) {
            return resolve(target: uri);
          }
          if (_iosCache.length >= _maxIosCacheEntries) _iosCache.clear();
          _iosCache[key] = (config: result, checkedAt: _now());
          if (key == _iosCacheKey(AppConfig.baseUri)) _cached = result;
          return result;
        })
        .whenComplete(() {
          if (identical(_iosPending[key], pending)) {
            _iosPending.remove(key);
          }
        });
    return _iosPending[key] = pending;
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
      final SystemProxyConfig detected = _detector != null
          ? await _detector()
          : await _detectPlatformProxy();
      _cached = detected;
      _cachedAt = _now();
      return detected;
    } catch (_) {
      _cached = SystemProxyConfig.none;
      _cachedAt = _now();
      return SystemProxyConfig.none;
    }
  }

  Future<SystemProxyConfig> _detectPlatformProxy() async {
    if (!kIsWeb && Platform.isWindows) {
      final SystemProxyConfig winProxy = _readWindowsSystemProxy();
      if (winProxy.hasProxy) {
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
  }) {
    final String trimmed = rawProxy.trim();
    if (trimmed.isEmpty) {
      return SystemProxyConfig.none;
    }
    final List<String> bypass = rawBypass
        .split(RegExp(r'[;,\s]+'))
        .map((String item) => item.trim())
        .where((String item) => item.isNotEmpty)
        .toList(growable: false);

    if (!trimmed.contains('=')) {
      final String? normalized = NetworkPreferences.normalizeProxyUrl(trimmed);
      if (normalized == null) {
        return SystemProxyConfig.none;
      }
      return SystemProxyConfig(
        httpProxy: normalized,
        httpsProxy: normalized,
        allProxy: normalized,
        bypassPatterns: bypass,
      );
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
    return SystemProxyConfig(
      httpProxy: httpProxy ?? socksProxy,
      httpsProxy: httpsProxy ?? httpProxy ?? socksProxy,
      allProxy: socksProxy ?? httpsProxy ?? httpProxy,
      bypassPatterns: bypass,
    );
  }

  static SystemProxyConfig _readWindowsSystemProxy() {
    try {
      final ffi.DynamicLibrary winhttp = ffi.DynamicLibrary.open('winhttp.dll');
      final ffi.DynamicLibrary kernel32 = ffi.DynamicLibrary.open(
        'kernel32.dll',
      );
      final _WinHttpGetIeProxyDart getProxy = winhttp
          .lookupFunction<_WinHttpGetIeProxyNative, _WinHttpGetIeProxyDart>(
            'WinHttpGetIEProxyConfigForCurrentUser',
          );
      final _GlobalAllocDart globalAlloc = kernel32
          .lookupFunction<_GlobalAllocNative, _GlobalAllocDart>('GlobalAlloc');
      final _GlobalFreeDart globalFree = kernel32
          .lookupFunction<_GlobalFreeNative, _GlobalFreeDart>('GlobalFree');

      const int gptr = 0x0040;
      final ffi.Pointer<_WinHttpCurrentUserIeProxyConfig> configPtr =
          globalAlloc(
            gptr,
            ffi.sizeOf<_WinHttpCurrentUserIeProxyConfig>(),
          ).cast<_WinHttpCurrentUserIeProxyConfig>();
      if (configPtr == ffi.nullptr) {
        return SystemProxyConfig.none;
      }
      try {
        final int ok = getProxy(configPtr);
        final _WinHttpCurrentUserIeProxyConfig config = configPtr.ref;
        try {
          if (ok == 0) {
            return SystemProxyConfig.none;
          }
          final String proxyRaw = _readUtf16String(config.lpszProxy);
          final String bypassRaw = _readUtf16String(config.lpszProxyBypass);
          return parseWindowsProxyString(proxyRaw, rawBypass: bypassRaw);
        } finally {
          if (config.lpszAutoConfigUrl != ffi.nullptr) {
            globalFree(config.lpszAutoConfigUrl.cast<ffi.Void>());
          }
          if (config.lpszProxy != ffi.nullptr) {
            globalFree(config.lpszProxy.cast<ffi.Void>());
          }
          if (config.lpszProxyBypass != ffi.nullptr) {
            globalFree(config.lpszProxyBypass.cast<ffi.Void>());
          }
        }
      } finally {
        globalFree(configPtr.cast<ffi.Void>());
      }
    } catch (_) {
      return SystemProxyConfig.none;
    }
  }

  static String _readUtf16String(ffi.Pointer<ffi.Uint16> ptr) {
    if (ptr == ffi.nullptr) {
      return '';
    }
    const int maxLength = 4096;
    final List<int> units = <int>[];
    for (int index = 0; index < maxLength; index += 1) {
      final int unit = ptr[index];
      if (unit == 0) {
        break;
      }
      units.add(unit);
    }
    return String.fromCharCodes(units);
  }
}

final class _WinHttpCurrentUserIeProxyConfig extends ffi.Struct {
  @ffi.Int32()
  external int fAutoDetect;

  external ffi.Pointer<ffi.Uint16> lpszAutoConfigUrl;

  external ffi.Pointer<ffi.Uint16> lpszProxy;

  external ffi.Pointer<ffi.Uint16> lpszProxyBypass;
}

typedef _WinHttpGetIeProxyNative =
    ffi.Int32 Function(ffi.Pointer<_WinHttpCurrentUserIeProxyConfig>);
typedef _WinHttpGetIeProxyDart =
    int Function(ffi.Pointer<_WinHttpCurrentUserIeProxyConfig>);

typedef _GlobalAllocNative =
    ffi.Pointer<ffi.Void> Function(ffi.Uint32, ffi.IntPtr);
typedef _GlobalAllocDart = ffi.Pointer<ffi.Void> Function(int, int);

typedef _GlobalFreeNative =
    ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
typedef _GlobalFreeDart = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>);
