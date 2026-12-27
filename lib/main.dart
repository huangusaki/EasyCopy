import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:reader/app.dart';
import 'package:reader/services/app_preferences_controller.dart';
import 'package:reader/services/app_runtime.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/services/wallpaper_storage.dart';
import 'package:reader/utils/platform_capabilities.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final AppPreferencesController preferencesController =
      AppPreferencesController.instance;
  await Future.wait([
    AppRuntime.ensureInitialized(),
    PlatformCapabilities.initialize(),
    preferencesController.ensureInitialized(),
    WallpaperStorage.instance.ensureReady(),
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
  ]);
  NetworkTransportManager.instance.applyPreferences(
    preferencesController.networkPreferences,
  );
  await NetworkTransportManager.instance.ensureInitialized();

  runApp(AppRoot(preferencesController: preferencesController));
}
