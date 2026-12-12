import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:reader/services/site_session.dart';

class AuthSessionResult {
  const AuthSessionResult({required this.cookies});

  final Map<String, String> cookies;
}

Future<void> captureWebViewLogin(
  BuildContext context,
  Future<Object?> Function(String) evaluate,
) async {
  final Map<String, String> cookies;
  try {
    final raw = await evaluate('document.cookie');
    cookies = SiteSession.parseCookieHeader(_normalizeJavaScriptString(raw));
  } catch (_) {
    return;
  }
  if (cookies.containsKey('token') &&
      context.mounted &&
      ModalRoute.of(context)?.isCurrent == true) {
    Navigator.of(context).pop(AuthSessionResult(cookies: cookies));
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
