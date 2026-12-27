import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/utils/platform_capabilities.dart';
import 'package:window_manager/window_manager.dart';

enum ReaderVolumeKeyAction { previous, next }

class ReaderPlatformBridge {
  ReaderPlatformBridge({
    MethodChannel? methodChannel,
    EventChannel? batteryChannel,
    EventChannel? volumeKeyChannel,
  }) : _methodChannel =
           methodChannel ??
           const MethodChannel('easy_copy/reader_platform/methods'),
       _batteryChannel =
           batteryChannel ??
           const EventChannel('easy_copy/reader_platform/battery'),
       _volumeKeyChannel =
           volumeKeyChannel ??
           const EventChannel('easy_copy/reader_platform/volume_keys');

  static final ReaderPlatformBridge instance = ReaderPlatformBridge();

  final MethodChannel _methodChannel;
  final EventChannel _batteryChannel;
  final EventChannel _volumeKeyChannel;

  ReaderPreferences? _presentation;

  bool get isAndroidSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool get _isDesktop => PlatformCapabilities.isDesktop;

  bool get supportsOrientationLock =>
      !kIsWeb &&
      (Platform.isAndroid || (Platform.isIOS && !PlatformCapabilities.isIPad));

  bool get _isRunningInTest =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  Stream<int> get batteryStream {
    if (!isAndroidSupported) {
      return const Stream<int>.empty();
    }
    return _batteryChannel.receiveBroadcastStream().map((Object? raw) {
      return ((raw as num?) ?? 0).round().clamp(0, 100);
    });
  }

  Stream<ReaderVolumeKeyAction> get volumeKeyEventStream {
    if (!isAndroidSupported) {
      return const Stream<ReaderVolumeKeyAction>.empty();
    }
    return _volumeKeyChannel.receiveBroadcastStream().map((Object? raw) {
      return (raw as String?) == 'previous'
          ? ReaderVolumeKeyAction.previous
          : ReaderVolumeKeyAction.next;
    });
  }

  Future<void> setKeepScreenOn(bool enabled) async {
    if (!isAndroidSupported) {
      return;
    }
    await _methodChannel.invokeMethod<void>('setKeepScreenOn', enabled);
  }

  Future<void> setVolumePagingEnabled(bool enabled) async {
    if (!isAndroidSupported) {
      return;
    }
    await _methodChannel.invokeMethod<void>('setVolumePagingEnabled', enabled);
  }

  void syncPresentation(ReaderPreferences? reader) {
    final previous = _presentation;
    if (identical(previous, reader)) return;
    _presentation = reader;
    final orientation = reader?.screenOrientation;
    if (previous?.screenOrientation != orientation && supportsOrientationLock) {
      unawaited(
        SystemChrome.setPreferredOrientations([
          if (orientation != ReaderScreenOrientation.landscape)
            DeviceOrientation.portraitUp,
          if (orientation != ReaderScreenOrientation.portrait) ...[
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ],
        ]),
      );
    }
    if (previous?.fullscreen == reader?.fullscreen) return;
    final fullscreen = reader?.fullscreen ?? false;
    unawaited(
      _isDesktop
          ? _setDesktopFullscreen(fullscreen)
          : SystemChrome.setEnabledSystemUIMode(
              fullscreen
                  ? SystemUiMode.immersiveSticky
                  : SystemUiMode.edgeToEdge,
            ),
    );
  }

  Future<void> _setDesktopFullscreen(bool enabled) async {
    if (_isRunningInTest) {
      return;
    }
    if (await windowManager.isFullScreen() == enabled) {
      return;
    }
    await windowManager.setFullScreen(enabled);
  }
}
