import 'package:flutter/material.dart';
import 'package:reader/widgets/auth_webview_common.dart';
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
  late final WebViewController _controller;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(widget.userAgent)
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
              _controller.runJavaScriptReturningResult,
            );
          },
        ),
      )
      ..loadRequest(widget.loginUri);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录'),
        actions: <Widget>[
          IconButton(
            onPressed: () {
              _controller.loadRequest(widget.loginUri);
            },
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Stack(
        children: <Widget>[
          Positioned.fill(child: WebViewWidget(controller: _controller)),
          if (_isLoading) webViewLoginProgress,
        ],
      ),
    );
  }
}
