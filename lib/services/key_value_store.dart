import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract class KeyValueStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

class SecureStorageException implements Exception {
  const SecureStorageException(this.cause);

  /// iOS Keychain `errSecInteractionNotAllowed`: 锁屏期间钥匙串不可交互。
  static const int darwinInteractionNotAllowed = -25308;

  /// iOS Keychain `errSecMissingEntitlement`: 应用签名缺少钥匙串权限。
  static const int darwinMissingEntitlement = -34018;

  final PlatformException cause;

  /// 解析 flutter_secure_storage_darwin 返回的 OSStatus 错误码。
  int? get darwinStatusCode {
    final Object? details = cause.details;
    if (details is int) return details;
    if (details is num) return details.toInt();
    if (details is String) {
      final int? parsed = int.tryParse(details.trim());
      if (parsed != null) return parsed;
    }
    return int.tryParse(cause.code.trim());
  }

  bool get isInteractionNotAllowed =>
      darwinStatusCode == darwinInteractionNotAllowed;

  bool get isMissingEntitlement =>
      darwinStatusCode == darwinMissingEntitlement;

  @override
  String toString() {
    if (isMissingEntitlement) {
      return '无法访问登录凭据，请检查应用签名后重试。';
    }
    return '登录信息暂时不可用，请重试。';
  }
}

class SecureKeyValueStore implements KeyValueStore {
  SecureKeyValueStore({FlutterSecureStorage? storage})
    : _storage =
          storage ?? const FlutterSecureStorage(aOptions: androidOptions);

  // Keep the existing namespace so v9 data can migrate before any reset.
  static const AndroidOptions androidOptions = AndroidOptions(
    resetOnError: true,
    migrateOnAlgorithmChange: true,
    migrateWithBackup: true,
  );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) {
    return _run(() => _storage.read(key: key));
  }

  @override
  Future<void> write(String key, String value) {
    return _run(() => _storage.write(key: key, value: value));
  }

  @override
  Future<void> delete(String key) {
    return _run(() => _storage.delete(key: key));
  }

  Future<T> _run<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on PlatformException catch (error) {
      throw SecureStorageException(error);
    }
  }
}
