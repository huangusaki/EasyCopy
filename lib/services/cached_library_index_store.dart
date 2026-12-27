import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:reader/services/persistence/atomic_json_file.dart';

typedef IndexDirProvider = Future<Directory> Function();

class CachedLibraryIndexStore {
  CachedLibraryIndexStore({IndexDirProvider? directoryProvider})
    : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  static final CachedLibraryIndexStore instance = CachedLibraryIndexStore();

  final IndexDirProvider _directoryProvider;
  final Map<String, AtomicJsonFile<_LibraryIndex>> _files =
      <String, AtomicJsonFile<_LibraryIndex>>{};

  Future<List<Map<String, Object?>>?> read(String storageKey) async {
    final _LibraryIndex? index = await _file(_hash(storageKey)).read();
    return index?.storageKey == storageKey ? index!.entries : null;
  }

  // Old iOS container paths cannot be reconstructed from the hashed file names.
  Future<Map<String, List<Map<String, Object?>>>> readLegacyIndexes() async {
    final root = await _directoryProvider();
    final directory = Directory('${root.path}/cached_library_index');
    if (!await directory.exists()) return const {};
    final indexes = <(DateTime, _LibraryIndex)>[];
    final seen = <String>{};
    final pattern = RegExp(r'^([a-f0-9]{40})\.json(?:\.bak)?$');
    await for (final file in directory.list(followLinks: false)) {
      final hash = pattern.firstMatch(file.uri.pathSegments.last)?.group(1);
      if (hash == null || !seen.add(hash)) continue;
      final index = await _file(hash).read();
      if (index != null && _hash(index.storageKey) == hash) {
        indexes.add(((await file.stat()).modified, index));
      }
    }
    indexes.sort((a, b) => b.$1.compareTo(a.$1));
    return {for (final (_, index) in indexes) index.storageKey: index.entries};
  }

  Future<void> clear(String storageKey) => _file(_hash(storageKey)).clear();

  String _hash(String key) => sha1.convert(utf8.encode(key)).toString();

  AtomicJsonFile<_LibraryIndex> _file(String hash) {
    return _files.putIfAbsent(hash, () {
      return AtomicJsonFile<_LibraryIndex>(
        directoryProvider: _directoryProvider,
        relativePath: 'cached_library_index/$hash.json',
        decode: _LibraryIndex.fromJson,
        encode: (_LibraryIndex index) => index.toJson(),
      );
    });
  }
}

class _LibraryIndex {
  const _LibraryIndex(this.storageKey, this.entries);

  factory _LibraryIndex.fromJson(Object? value) {
    final Map<String, Object?> json = Map<String, Object?>.from(value as Map);
    return _LibraryIndex(
      (json['storageKey'] as String?)?.trim() ?? '',
      ((json['entries'] as List<Object?>?) ?? const <Object?>[])
          .whereType<Map>()
          .map((Map entry) => Map<String, Object?>.from(entry))
          .toList(growable: false),
    );
  }

  final String storageKey;
  final List<Map<String, Object?>> entries;

  Map<String, Object?> toJson() => <String, Object?>{
    'storageKey': storageKey,
    'entries': entries,
  };
}
