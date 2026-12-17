import 'package:flutter/material.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/widgets/auth_webview_common.dart';
import 'package:reader/widgets/settings_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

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

class _AuthWebViewScreenState extends State<AuthWebViewScreen> {
  WebViewController? _controller;
  bool _isLoading = true;
  bool _blockedByCustomProxy = false;

  @override
  void initState() {
    super.initState();
    if (NetworkTransportManager.instance.enforcesCustomProxy) {
      // 移动端系统 WebView 无法应用应用内自定义代理，禁止静默发起直连请求绕过代理。
      _blockedByCustomProxy = true;
      _isLoading = false;
      return;
    }
    final WebViewController controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(widget.userAgent);
    controller
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (!mounted) {
              return;
            }
            setState(() {
              _isLoading = true;
            });
          },
          onPageFinished: (_) async {
            if (!mounted) {
              return;
            }
            setState(() {
              _isLoading = false;
            });
            await captureWebViewLogin(
              context,
              controller.runJavaScriptReturningResult,
            );
          },
        ),
      )
      ..loadRequest(widget.loginUri);
    _controller = controller;
  }

  @override
  Widget build(BuildContext context) {
    final WebViewController? controller = _controller;
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录'),
        actions: <Widget>[
          if (controller != null)
            IconButton(
              onPressed: () {
                controller.loadRequest(widget.loginUri);
              },
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: _blockedByCustomProxy || controller == null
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
                Positioned.fill(child: WebViewWidget(controller: controller)),
                if (_isLoading) webViewLoginProgress,
              ],
            ),
    );
  }
}
