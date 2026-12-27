import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:reader/services/key_value_store.dart';
import 'package:reader/services/persistence/serial_executor.dart';

class SiteSessionSnapshot {
  const SiteSessionSnapshot({
    required this.token,
    required this.cookies,
    this.userId,
  });

  factory SiteSessionSnapshot.fromJson(Map<String, Object?> json) {
    return SiteSessionSnapshot(
      token: (json['token'] as String?) ?? '',
      cookies:
          ((json['cookies'] as Map<Object?, Object?>?) ??
                  const <Object?, Object?>{})
              .map(
                (Object? key, Object? value) =>
                    MapEntry(key.toString(), value?.toString() ?? ''),
              ),
      userId: json['userId'] as String?,
    );
  }

  final String token;
  final Map<String, String> cookies;
  final String? userId;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'token': token,
      'cookies': cookies,
      'userId': userId,
    };
  }
}

class SiteSession {
  SiteSession({KeyValueStore? store}) : _store = store ?? SecureKeyValueStore();

  static final SiteSession instance = SiteSession();

  static const String _sessionKey = 'easy_copy.session';

  final KeyValueStore _store;
  final SerialExecutor _writes = SerialExecutor();

  Future<void>? _initialization;
  bool _restorePending = false;
  bool _hasMissingEntitlementError = false;
  int _generation = 0;
  String? _token;
  String? _userId;
  Map<String, String> _cookies = const {};

  Future<void> ensureInitialized() {
    return _initialization ??= _initialize().catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      _initialization = null;
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  String? get token => _token;

  String? get userId => _userId;

  int get generation => _generation;

  bool get isAuthenticated => (_token ?? '').isNotEmpty;

  bool get isRestorePending => _restorePending;

  bool get hasMissingEntitlementError => _hasMissingEntitlementError;

  Map<String, String> get cookies => _cookies;

  String? _cookieHeader;
  String get cookieHeader => _cookieHeader ??= _cookies.entries
      .where((MapEntry<String, String> entry) => entry.value.trim().isNotEmpty)
      .map((MapEntry<String, String> entry) => '${entry.key}=${entry.value}')
      .join('; ');

  String get authScope {
    if (!isAuthenticated) {
      return 'guest';
    }
    if ((_userId ?? '').isNotEmpty) {
      return 'user:${_userId!}';
    }
    return 'token:${sha1.convert(utf8.encode(_token!)).toString()}';
  }

  Future<void> saveToken(
    String token, {
    Map<String, String>? cookies,
    String? userId,
  }) async {
    await ensureInitialized();
    final generation = ++_generation;
    final snapshot = SiteSessionSnapshot(
      token: token,
      cookies: {...?cookies, 'token': token},
      userId: userId,
    );
    // 显式登录写入期间，切回前台不能再读出旧账号。
    final pending = _restorePending;
    _restorePending = false;
    try {
      await _writeSnapshot(snapshot);
    } catch (_) {
      if (generation == _generation) _restorePending = pending;
      rethrow;
    }
    if (generation == _generation) _applySnapshot(snapshot);
  }

  /// Preserve account identity and reject renewal after an explicit session change.
  Future<bool> renewToken(
    String token, {
    required Map<String, String> cookies,
    required int expectedGeneration,
    required String expiredToken,
  }) async {
    await ensureInitialized();
    if (_generation != expectedGeneration || _token != expiredToken) {
      return false;
    }
    _token = token;
    _cookieHeader = null;
    _cookies = Map.unmodifiable({...cookies, 'token': token});
    await _persist();
    return _generation == expectedGeneration;
  }

  Future<void> bindUserId(String? userId, {int? expectedGeneration}) async {
    await ensureInitialized();
    if (expectedGeneration != null && _generation != expectedGeneration) return;
    final String? next = (userId ?? '').trim().isEmpty ? null : userId!.trim();
    if (_userId == next) return;
    _userId = next;
    await _persist();
  }

  Future<void> clear() async {
    _generation += 1;
    _restorePending = false;
    _hasMissingEntitlementError = false;
    _token = null;
    _userId = null;
    _cookieHeader = null;
    _cookies = const {};
    await _writes.run(() => _store.delete(_sessionKey));
  }

  Future<bool> retryPendingRestore() async {
    if (!_restorePending) return false;
    _initialization = null;
    await ensureInitialized();
    return isAuthenticated;
  }

  Future<void> _initialize() async {
    final retrying = _restorePending;
    _restorePending = false;
    final generation = _generation;
    final String? rawSnapshot;
    try {
      rawSnapshot = await _store.read(_sessionKey);
    } on SecureStorageException catch (error) {
      if (defaultTargetPlatform != TargetPlatform.iOS) rethrow;
      if (error.isMissingEntitlement) {
        // 签名缺少钥匙串权限属于持续异常，以游客继续且不再切回前台反复自动重试。
        _hasMissingEntitlementError = generation == _generation;
        return;
      }
      // iOS 锁屏期间钥匙串可能不可读（如 -25308），先以游客继续，不覆盖已有会话。
      _hasMissingEntitlementError = false;
      _restorePending = generation == _generation;
      return;
    }
    if (generation != _generation) return;
    _hasMissingEntitlementError = false;
    if ((rawSnapshot ?? '').isEmpty) {
      return;
    }
    try {
      final Object? decoded = jsonDecode(rawSnapshot!);
      if (decoded is! Map) {
        return;
      }
      final SiteSessionSnapshot snapshot = SiteSessionSnapshot.fromJson(
        decoded.map(
          (Object? key, Object? value) => MapEntry(key.toString(), value),
        ),
      );
      if (retrying) _generation++;
      _applySnapshot(snapshot);
    } catch (_) {
      // Ignore corrupted session storage.
    }
  }

  void _applySnapshot(SiteSessionSnapshot snapshot) {
    _restorePending = false;
    _hasMissingEntitlementError = false;
    _token = snapshot.token.isEmpty ? null : snapshot.token;
    _cookies = Map.unmodifiable(snapshot.cookies);
    _cookieHeader = null;
    _userId = snapshot.userId;
  }

  Future<void> _persist() => _writeSnapshot(
    SiteSessionSnapshot(
      token: _token ?? '',
      cookies: _cookies,
      userId: _userId,
    ),
  );

  Future<void> _writeSnapshot(SiteSessionSnapshot snapshot) async {
    final String encoded = jsonEncode(snapshot.toJson());
    await _writes.run(() => _store.write(_sessionKey, encoded));
  }

  static String cookieFingerprint(Map<String, String> cookies) {
    final List<String> entries =
        cookies.entries
            .map(
              (MapEntry<String, String> cookie) =>
                  '${cookie.key}=${cookie.value}',
            )
            .toList()
          ..sort();
    return entries.join(';');
  }

  static Map<String, String> parseCookieHeader(String cookieHeader) {
    final Map<String, String> cookies = <String, String>{};
    for (final String segment in cookieHeader.split(';')) {
      final String trimmed = segment.trim();
      if (trimmed.isEmpty || !trimmed.contains('=')) {
        continue;
      }
      final int separatorIndex = trimmed.indexOf('=');
      final String key = trimmed.substring(0, separatorIndex).trim();
      final String value = trimmed.substring(separatorIndex + 1).trim();
      if (key.isEmpty || value.isEmpty) {
        continue;
      }
      cookies[key] = value;
    }
    return cookies;
  }
}
