import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:reader/services/site_session.dart';

class AuthSessionResult {
  const AuthSessionResult({required this.cookies, this.webLoginUri});

  final Map<String, String> cookies;
  final Uri? webLoginUri;
}

Future<void> captureWebViewLogin(
  BuildContext context,
  Uri loginUri,
  Future<Object?> Function(String) evaluate,
) async {
  if (loginUri.scheme != 'https') return;
  final Map<String, String> cookies;
  try {
    // 同一次求值检查当前文档来源并读取 Cookie，避免页面跳转使完成回调的 URL 过期。
    final raw = await evaluate(
      'location.origin === ${jsonEncode(loginUri.origin)} ? document.cookie : ""',
    );
    cookies = SiteSession.parseCookieHeader(_normalizeJavaScriptString(raw));
  } catch (_) {
    return;
  }
  if (cookies.containsKey('token') &&
      context.mounted &&
      ModalRoute.of(context)?.isCurrent == true) {
    Navigator.of(
      context,
    ).pop(AuthSessionResult(cookies: cookies, webLoginUri: loginUri));
  }
}

String _normalizeJavaScriptString(Object? value) {
  if (value is! String) return value?.toString() ?? '';
  final String trimmed = value.trim();
  if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
    return jsonDecode(trimmed) as String;
  }
  return trimmed;
}

const webViewLoginProgress = Positioned.fill(
  child: ColoredBox(
    color: Color(0x1AFFFFFF),
    child: Center(child: CircularProgressIndicator()),
  ),
);
