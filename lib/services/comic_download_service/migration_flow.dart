part of '../comic_download_service.dart';

typedef _MigrationTransfer = ({
  _ResolvedStorageRoot source,
  _ResolvedStorageRoot target,
  String sourceKey,
  String sourcePath,
  String targetPath,
  _MigrationProgressController progress,
});

extension DownloadMigrationOps on ComicDownloadService {
  Future<void> verifyMigrationSource(DownloadPreferences preferences) async {
    try {
      final DownloadStorageState state = await resolveStorageState(
        preferences: preferences,
        verifyWritable: false,
      );
      if (state.errorMessage.isNotEmpty) {
        throw const DownloadSourceUnavailableException();
      }
      final _ResolvedStorageRoot root = await _resolveStorageRootFromState(
        state,
      );
      await root.listEntries('', recursive: false);
    } catch (_) {
      throw const DownloadSourceUnavailableException();
    }
  }

  Future<List<String>> migrateCacheRoot({
    required DownloadPreferences from,
    required DownloadPreferences to,
    MigrationProgressCallback? onProgress,
  }) => _transferCache(from: from, to: to, onProgress: onProgress);

  Future<void> verifyMigratedCache({
    required DownloadPreferences from,
    required DownloadPreferences to,
    required List<String> relativePaths,
  }) async {
    await _transferCache(
      from: from,
      to: to,
      relativePaths: relativePaths,
      verifyOnly: true,
    );
  }

  Future<_MigrationTransfer?> _prepareMigration(
    DownloadPreferences from,
    DownloadPreferences to,
    MigrationProgressCallback? onProgress,
  ) async {
    final DownloadStorageState fromState = await resolveStorageState(
      preferences: from,
      verifyWritable: false,
    );
    final DownloadStorageState toState = await resolveStorageState(
      preferences: to,
      verifyWritable: true,
    );
    if (!toState.isReady) {
      throw FileSystemException(
        toState.errorMessage.isEmpty ? '目标缓存目录不可用。' : toState.errorMessage,
      );
    }
    if (_sameStorageLocation(fromState, toState)) return null;
    if (_storageRootsOverlap(fromState, toState)) {
      throw const FileSystemException('目标缓存目录不能位于当前缓存目录内部，也不能包含当前缓存目录。');
    }
    await verifyMigrationSource(from);
    return (
      source: await _resolveStorageRootFromState(fromState),
      target: await _resolveStorageRootFromState(toState),
      sourceKey: _storageService.storageKeyForState(fromState),
      sourcePath: fromState.comparablePath,
      targetPath: toState.comparablePath,
      progress: _MigrationProgressController(
        fromPath: fromState.displayPath,
        toPath: toState.displayPath,
        onProgress: onProgress,
      ),
    );
  }

  Future<List<String>> _transferCache({
    required DownloadPreferences from,
    required DownloadPreferences to,
    List<String>? relativePaths,
    bool verifyOnly = false,
    MigrationProgressCallback? onProgress,
  }) async {
    final migration = await _prepareMigration(from, to, onProgress);
    if (migration == null) return const <String>[];
    final paths =
        relativePaths ??
        await _cacheFilePaths(
          migration.source,
          storageKey: migration.sourceKey,
        );
    await migration.progress.emitPreparing();
    await _migrateStorageContents(
      migration,
      relativePaths: paths,
      verifyOnly: verifyOnly,
    );
    return paths;
  }

  Future<bool> _independentMigrationRoots(_MigrationTransfer migration) async {
    if (migration.sourcePath.isEmpty || migration.targetPath.isEmpty) {
      return false;
    }
    final source = migration.source;
    final target = migration.target;
    if (source is _FileStorageRoot && target is _FileStorageRoot) {
      return !await FileSystemEntity.identical(
        migration.sourcePath,
        migration.targetPath,
      );
    }

    // A SAF grant permits access through the provider, not necessarily stat()
    // on the inferred file path. A shared marker reveals two aliases.
    final marker =
        'easycopy-check-$pid-${DateTime.now().microsecondsSinceEpoch}.json';
    if (await target.exists(marker)) return false;
    await target.writeString(marker, '{}');
    try {
      return await target.exists(marker) && !await source.exists(marker);
    } finally {
      if (!await target.deletePath(marker)) {
        throw const FileSystemException('无法移除目录校验文件。');
      }
    }
  }

  Future<String> cleanupStorageDirectory({
    required DownloadPreferences from,
    required DownloadPreferences to,
    required List<String> relativePaths,
    MigrationProgressCallback? onProgress,
  }) async {
    try {
      final migration = await _prepareMigration(from, to, onProgress);
      if (migration == null || relativePaths.isEmpty) return '';
      if (!await _independentMigrationRoots(migration)) {
        return '已切换缓存位置，无法确认两个目录是否独立，已保留原文件。';
      }
      // Recovery may follow a partially completed cleanup. Never broaden the
      // saved selection to files created after the original copy.
      final List<String> remaining = <String>[];
      for (final String path in relativePaths) {
        if (await migration.source.exists(path)) remaining.add(path);
      }
      await _migrateStorageContents(
        migration,
        relativePaths: remaining,
        verifyOnly: true,
      );
      await migration.progress.emitCleaning();
      for (final String path in remaining) {
        if (!await migration.source.deletePath(path)) {
          return '部分旧缓存未能清理，原目录中的其他文件已保留。';
        }
      }
      return '';
    } catch (_) {
      return '未清理原缓存目录，请确认新目录可用后再手动处理。';
    }
  }
}
