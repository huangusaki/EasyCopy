import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reader/services/desktop_webview_environment.dart';
import 'package:reader/widgets/auth_webview_common.dart';
import 'package:reader/widgets/settings_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_windows/webview_windows.dart';

class DesktopAuthWebViewScreen extends StatefulWidget {
  const DesktopAuthWebViewScreen({
    required this.loginUri,
    required this.userAgent,
    super.key,
  });

  final Uri loginUri;
  final String userAgent;

  @override
  State<DesktopAuthWebViewScreen> createState() =>
      _DesktopAuthWebViewScreenState();
}

class _DesktopAuthWebViewScreenState extends State<DesktopAuthWebViewScreen> {
  WebviewController? _controller;
  final List<StreamSubscription<Object?>> _subscriptions =
      <StreamSubscription<Object?>>[];
  bool _isInitializing = false;
  bool _isLoading = true;
  String _errorMessage = '';

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  @override
  void dispose() {
    for (final StreamSubscription<Object?> subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    final WebviewController? controller = _controller;
    if (controller != null) {
      unawaited(controller.dispose());
    }
    super.dispose();
  }

  Future<void> _initialize() async {
    if (_isInitializing) return;
    setState(() {
      _isInitializing = true;
      _errorMessage = '';
    });
    final WebviewController controller = WebviewController();
    bool initialized = false;
    final subscriptions = <StreamSubscription<Object?>>[];
    try {
      if (DesktopWebViewEnvironment.instance.hasProxyMismatch) {
        if (!mounted) return;
        setState(() {
          _isInitializing = false;
          _isLoading = false;
          _errorMessage = '网络代理设置已变更，为避免登录沿用旧代理，请重启应用后再使用网页登录。';
        });
        return;
      }
      await DesktopWebViewEnvironment.instance.ensureReady();
      if (!mounted) return;
      await controller.initialize();
      initialized = true;
      if (!mounted) return;
      await controller.setUserAgent(widget.userAgent);
      await controller.setPopupWindowPolicy(
        WebviewPopupWindowPolicy.sameWindow,
      );
      subscriptions.add(
        controller.loadingState.listen((LoadingState state) {
          if (!mounted) {
            return;
          }
          setState(() {
            _isLoading = state == LoadingState.loading;
            if (_isLoading) _errorMessage = '';
          });
          if (state == LoadingState.navigationCompleted) {
            unawaited(
              captureWebViewLogin(
                context,
                widget.loginUri,
                controller.executeScript,
              ),
            );
          }
        }),
      );
      subscriptions.add(
        controller.onLoadError.listen((_) {
          if (!mounted) {
            return;
          }
          setState(() {
            _isLoading = false;
            _errorMessage = '登录页面加载失败';
          });
        }),
      );
      await controller.loadUrl(widget.loginUri.toString());
      if (!mounted) {
        return;
      }
      setState(() {
        _controller = controller;
        _subscriptions.addAll(subscriptions);
        _isInitializing = false;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _isInitializing = false;
        _isLoading = false;
        _errorMessage = '网页登录不可用';
      });
    } finally {
      if (!identical(_controller, controller)) {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        if (initialized) await controller.dispose();
      }
    }
  }

  Future<void> _openExternalLogin() async {
    await launchUrl(widget.loginUri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final WebviewController? controller = _controller;
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录'),
        actions: <Widget>[
          IconButton(
            onPressed: _isInitializing
                ? null
                : controller == null
                ? _initialize
                : () => unawaited(controller.reload()),
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            onPressed: _openExternalLogin,
            icon: const Icon(Icons.open_in_new_rounded),
          ),
        ],
      ),
      body: Stack(
        children: <Widget>[
          if (controller != null && _errorMessage.isEmpty)
            Positioned.fill(child: Webview(controller))
          else if (_errorMessage.isNotEmpty)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: AppSurfaceCard(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _errorMessage,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.tonalIcon(
                        onPressed: _openExternalLogin,
                        icon: const Icon(Icons.open_in_new_rounded),
                        label: const Text('浏览器打开'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_isInitializing || _isLoading) webViewLoginProgress,
        ],
      ),
    );
  }
}
