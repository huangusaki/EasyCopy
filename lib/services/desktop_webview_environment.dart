import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:reader/models/network_preferences.dart';
import 'package:reader/services/host_manager.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/utils/platform_capabilities.dart';
import 'package:webview_windows/webview_windows.dart';

class DesktopWebViewUnavailableException implements Exception {
  const DesktopWebViewUnavailableException(this.message);

  final String message;

  @override
  String toString() => message;
}

class DesktopWebViewEnvironment {
  DesktopWebViewEnvironment._();

  static final DesktopWebViewEnvironment instance =
      DesktopWebViewEnvironment._();

  Future<void>? _initialization;
  bool _initialized = false;
  String? _initializedProxyFingerprint;

  /// WebView2 进程环境仅能初始化一次；若用户在初始化后修改了自定义代理配置，
  /// 返回 true 以提示用户重启应用，避免登录流量静默沿用旧代理。
  bool get hasProxyMismatch {
    if (!_initialized) {
      return false;
    }
    return _currentProxyFingerprint() != _initializedProxyFingerprint;
  }

  Future<void> ensureReady() {
    return _initialization ??= _initialize().catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      _initialization = null;
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  Future<void> clearCookies() async {
    if (!PlatformCapabilities.supportsDesktopWebView) {
      return;
    }
    try {
      // 若本进程尚未初始化 WebView2 且磁盘上也没有历史用户目录，无需提前锁定 WebView2 代理参数。
      if (!_initialized) {
        final Directory supportDirectory =
            await getApplicationSupportDirectory();
        final Directory userDataDirectory = Directory(
          '${supportDirectory.path}${Platform.pathSeparator}webview2',
        );
        if (!await userDataDirectory.exists()) {
          return;
        }
      }
      await ensureReady();
      final WebviewController controller = WebviewController();
      await controller.initialize();
      try {
        await controller.clearCookies();
        await controller.clearCache();
      } finally {
        await controller.dispose();
      }
    } on DesktopWebViewUnavailableException {
      return;
    }
  }

  String _currentProxyFingerprint() {
    final NetworkPreferences prefs =
        NetworkTransportManager.instance.preferences;
    if (prefs.mode == NetworkConnectionMode.customProxy) {
      return 'custom:${prefs.sanitizedCustomProxyUrl}';
    }
    return 'mode:${prefs.mode.name}';
  }

  Future<void> _initialize() async {
    if (!PlatformCapabilities.supportsDesktopWebView) {
      throw const DesktopWebViewUnavailableException('当前系统不支持网页登录');
    }

    final String? version = await WebviewController.getWebViewVersion();
    if ((version ?? '').trim().isEmpty) {
      throw const DesktopWebViewUnavailableException(
        '缺少 WebView2 Runtime，无法打开网页登录。',
      );
    }

    final Directory supportDirectory = await getApplicationSupportDirectory();
    final Directory userDataDirectory = Directory(
      '${supportDirectory.path}${Platform.pathSeparator}webview2',
    );
    await userDataDirectory.create(recursive: true);

    await HostManager.instance.ensureInitialized();
    final NetworkPreferences networkPrefs =
        NetworkTransportManager.instance.preferences;
    // 绝不将代理账号密码拼入进程命令行参数，仅传递脱敏后的代理地址。
    final String? customProxy =
        networkPrefs.mode == NetworkConnectionMode.customProxy &&
            networkPrefs.sanitizedCustomProxyUrl.isNotEmpty
        ? networkPrefs.sanitizedCustomProxyUrl
        : null;
    final List<String> quicOrigins =
        <String>{
              ...HostManager.instance.knownHosts,
              HostManager.instance.currentHost,
            }
            .where((String host) => host.trim().isNotEmpty)
            .map((String host) {
              return '${host.trim().toLowerCase()}:443';
            })
            .toList(growable: false)
          ..sort();
    final String additionalArguments = <String>[
      if (customProxy != null) '--proxy-server=$customProxy',
      if (networkPrefs.mode == NetworkConnectionMode.tcpOnly) ...[
        '--no-proxy-server',
        '--disable-quic',
      ] else if (customProxy == null) ...<String>[
        '--enable-quic',
        if (quicOrigins.isNotEmpty)
          '--origin-to-force-quic-on=${quicOrigins.join(',')}',
      ],
    ].join(' ');

    final String proxyFingerprint = _currentProxyFingerprint();
    try {
      await WebviewController.initializeEnvironment(
        userDataPath: userDataDirectory.path,
        additionalArguments: additionalArguments,
      );
      _initialized = true;
      _initializedProxyFingerprint = proxyFingerprint;
    } on PlatformException catch (error) {
      final String message = (error.message ?? error.code).toLowerCase();
      if (message.contains('initialized') || message.contains('initialize')) {
        _initialized = true;
        _initializedProxyFingerprint ??= proxyFingerprint;
        return;
      }
      throw DesktopWebViewUnavailableException(
        error.message ?? 'WebView2 初始化失败。',
      );
    }
  }
}
