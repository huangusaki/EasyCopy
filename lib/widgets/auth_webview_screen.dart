import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/widgets/auth_webview_common.dart';
import 'package:reader/widgets/settings_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart'
    show WebKitWebResourceError;

class AuthWebViewScreen extends StatefulWidget {
  const AuthWebViewScreen({
    required this.loginUri,
    required this.userAgent,
    super.key,
  });

  final Uri loginUri;
  final String userAgent;

  @override
  State<AuthWebViewScreen> createState() => _AuthWebViewScreenState();
}

enum _LoginPageState { loading, idle, failed }

class _AuthWebViewScreenState extends State<AuthWebViewScreen> {
  WebViewController? _controller;
  bool _isStartingLoad = false;
  _LoginPageState _state = _LoginPageState.loading;
  final bool _blockedByCustomProxy =
      NetworkTransportManager.instance.enforcesCustomProxy;

  @override
  void initState() {
    super.initState();
    if (!_blockedByCustomProxy) unawaited(_loadLogin());
  }

  void _showState(_LoginPageState state) {
    if (mounted && _state != state) setState(() => _state = state);
  }

  Future<WebViewController> _createController() async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setUserAgent(widget.userAgent);
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (_) => _showState(_LoginPageState.loading),
        onPageFinished: (_) async {
          if (!mounted || _state == _LoginPageState.failed) return;
          _showState(_LoginPageState.idle);
          await captureWebViewLogin(
            context,
            widget.loginUri,
            controller.runJavaScriptReturningResult,
          );
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame != true) return;
          // 取消不等同于登录失败。若没有后续导航，允许用户手动刷新。
          if (error is WebKitWebResourceError &&
              error.domain == 'NSURLErrorDomain' &&
              error.errorCode == -999) {
            if (_state == _LoginPageState.loading) {
              _showState(_LoginPageState.idle);
            }
            return;
          }
          _showState(_LoginPageState.failed);
        },
      ),
    );
    if (mounted) {
      setState(() => _controller = controller);
    }
    return controller;
  }

  Future<void> _loadLogin() async {
    if (_isStartingLoad) return;
    _isStartingLoad = true;
    _showState(_LoginPageState.loading);
    try {
      final controller = _controller ?? await _createController();
      if (!mounted) return;
      await controller.loadRequest(widget.loginUri);
    } catch (_) {
      _showState(_LoginPageState.failed);
    } finally {
      _isStartingLoad = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final WebViewController? controller = _controller;
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录'),
        actions: <Widget>[
          if (controller != null && _state != _LoginPageState.failed)
            IconButton(
              onPressed: _state == _LoginPageState.loading ? null : _loadLogin,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: _blockedByCustomProxy
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: AppSurfaceCard(
                    padding: const EdgeInsets.all(22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '当前已启用自定义代理，移动端系统 WebView 无法使用自定义代理。为避免绕过代理，请返回使用账号密码直接登录，或切换为系统代理后再使用网页登录。',
                          textAlign: TextAlign.center,
                          style: Theme.of(
                            context,
                          ).textTheme.bodyMedium?.copyWith(height: 1.5),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.tonal(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('返回账号密码登录'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          : Stack(
              children: <Widget>[
                if (_state == _LoginPageState.failed)
                  Center(
                    child: FilledButton.tonalIcon(
                      onPressed: _loadLogin,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('加载失败，点击重试'),
                    ),
                  )
                else if (controller != null)
                  Positioned.fill(child: WebViewWidget(controller: controller)),
                if (_state == _LoginPageState.loading) webViewLoginProgress,
              ],
            ),
    );
  }
}
