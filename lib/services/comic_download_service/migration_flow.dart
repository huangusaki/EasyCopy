part of '../comic_download_service.dart';

typedef _MigrationTransfer = ({
  _ResolvedStorageRoot source,
  _ResolvedStorageRoot target,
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
    final List<String> paths =
        relativePaths ?? await _cacheFilePaths(migration.source);
    await migration.progress.emitPreparing();
    await _migrateStorageContents(
      migration,
      relativePaths: paths,
      verifyOnly: verifyOnly,
    );
    return paths;
  }

  Future<String> cleanupStorageDirectory({
    required DownloadPreferences from,
    required DownloadPreferences to,
    required List<String> relativePaths,
    MigrationProgressCallback? onProgress,
  }) async {
    try {
      final migration = await _prepareMigration(from, to, onProgress);
      if (migration == null) return '';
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
