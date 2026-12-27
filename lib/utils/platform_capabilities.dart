import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class PlatformCapabilities {
  PlatformCapabilities._();

  static const iosChannel = MethodChannel('easy_copy/ios');
  static bool _isIPad = false;
  static bool _supportsAvif = !Platform.isIOS;
  static bool get isIPad => _isIPad;
  static bool get supportsAvif => _supportsAvif;

  static Future<void> initialize({@visibleForTesting bool? isIOS}) async {
    if (!(isIOS ?? Platform.isIOS)) return;
    try {
      final capabilities = await iosChannel.invokeMapMethod<String, bool>(
        'capabilities',
      );
      _isIPad = capabilities?['isIPad'] == true;
      _supportsAvif = capabilities?['avif'] == true;
    } catch (_) {
      _isIPad = false;
      _supportsAvif = false;
    }
  }

  static bool get isWindows => !kIsWeb && Platform.isWindows;

  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static bool get usesMobileWebView =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static bool get supportsDesktopWebView => isWindows;
}
