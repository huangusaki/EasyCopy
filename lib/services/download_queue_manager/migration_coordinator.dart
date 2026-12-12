import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/services/app_preferences_controller.dart';
import 'package:reader/services/comic_download_service.dart';
import 'package:reader/services/debug_trace.dart';
import 'package:reader/services/download_queue_manager/migration_storage.dart';
import 'package:reader/services/download_queue_manager/retry_policy.dart';
import 'package:reader/services/download_queue_manager/storage_write_barrier.dart';
import 'package:reader/services/download_storage_service.dart';
import 'package:reader/services/storage_migration_store.dart';

abstract interface class DownloadMigrationQueue {
  bool get hasActiveDownloads;
  Future<bool> suspendForStorageSwitch();
  Future<void> resumeAfterStorageSwitch(bool wasRunning);
  void continueDownloads();
}

/// Owns migration persistence and progress independently of UI and
/// task execution. The queue and external cache edits share one write barrier.
class DownloadMigrationCoordinator {
  DownloadMigrationCoordinator({
    required AppPreferencesController preferencesController,
    required DownloadMigrationStorage storage,
    required DownloadMigrationQueue queue,
    required DownloadStorageWriteBarrier writes,
    DownloadStorageMigrationStore? migrationStore,
    required Future<void> Function(CacheLibraryRefreshReason) onLibraryChanged,
    required void Function(String) onNotice,
  }) : _preferencesController = preferencesController,
       _storage = storage,
       _queue = queue,
       _writes = writes,
       _migrationStore =
           migrationStore ?? DownloadStorageMigrationStore.instance,
       _notifyLibraryChanged = onLibraryChanged,
       _onNotice = onNotice;

  final AppPreferencesController _preferencesController;
  final DownloadMigrationStorage _storage;
  final DownloadMigrationQueue _queue;
  final DownloadStorageWriteBarrier _writes;
  final DownloadStorageMigrationStore _migrationStore;
  final Future<void> Function(CacheLibraryRefreshReason) _notifyLibraryChanged;
  final void Function(String) _onNotice;
  final ValueNotifier<DownloadStorageState> storageStateNotifier =
      ValueNotifier<DownloadStorageState>(const DownloadStorageState.loading());
  final ValueNotifier<bool> storageBusyNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<StorageMigrationProgress?> migrationProgressNotifier =
      ValueNotifier<StorageMigrationProgress?>(null);
  static const Duration _migrationProgressUiInterval = Duration(
    milliseconds: 220,
  );
  bool _disposed = false;
  bool _starting = false;
  Future<void>? _activeMigrationTask;
  Timer? _migrationFlushTimer;
  StorageMigrationProgress? _pendingMigrationProgress;
  ({StorageMigrationProgress progress, DateTime at})? _lastPublished;

  bool get isActive => _starting || _activeMigrationTask != null;

  void _checkActive() {
    if (_disposed) throw const _MigrationStoppedException();
  }

  void _notify(String message) {
    if (!_disposed) _onNotice(message);
  }

  void dispose() {
    _disposed = true;
    _migrationFlushTimer?.cancel();
    storageStateNotifier.dispose();
    storageBusyNotifier.dispose();
    migrationProgressNotifier.dispose();
  }

  Future<void> recover() async {
    await _preferencesController.ensureInitialized();
    await _migrationStore.ensureInitialized();
    final PendingDownloadStorageMigration? pendingMigration =
        await _migrationStore.read();
    if (_disposed || isActive || pendingMigration == null) {
      return;
    }
    final DownloadPreferences currentPreferences =
        _preferencesController.downloadPreferences;
    if (!currentPreferences.hasSameStorageLocation(pendingMigration.from) &&
        !currentPreferences.hasSameStorageLocation(pendingMigration.to)) {
      await _migrationStore.clear();
      return;
    }
    if (pendingMigration.phase != DownloadStorageMigrationStep.copying &&
        pendingMigration.copiedPaths == null) {
      await _migrationStore.clear();
      _notify('已保留上次迁移的两处文件，请重新选择缓存目录。');
      return;
    }
    _starting = true;
    try {
      final currentState = await _storage.resolveStorageState(
        preferences: currentPreferences,
        verifyWritable: false,
      );
      if (_disposed) return;
      storageStateNotifier.value = currentState;
      _startMigrationTask(pendingMigration, isRecovery: true);
    } finally {
      _starting = false;
    }
  }

  Future<bool> applyPreferences(
    DownloadPreferences nextPreferences, {
    bool migrateExisting = true,
  }) async {
    if (isActive) {
      throw const FileSystemException('已有缓存目录迁移正在进行中。');
    }
    _starting = true;
    try {
      await _preferencesController.ensureInitialized();
      _checkActive();
      final DownloadPreferences currentPreferences =
          _preferencesController.downloadPreferences;
      if (currentPreferences.hasSameStorageLocation(nextPreferences)) {
        return false;
      }
      final DownloadStorageState fromState = await _storage.resolveStorageState(
        preferences: currentPreferences,
        verifyWritable: false,
      );
      final DownloadStorageState toState = await _storage.resolveStorageState(
        preferences: nextPreferences,
        verifyWritable: true,
      );
      _requireReady(toState);
      if (fromState.storageIdentity.isNotEmpty &&
          fromState.storageIdentity == toState.storageIdentity) {
        return false;
      }
      if (!migrateExisting) {
        await _switchWithoutMigration(nextPreferences);
        return true;
      }
      await _storage.verifyMigrationSource(currentPreferences);
      final PendingDownloadStorageMigration pendingMigration =
          PendingDownloadStorageMigration(
            from: currentPreferences,
            to: nextPreferences,
            createdAt: DateTime.now(),
            storageKey:
                '${fromState.storageIdentity}->${toState.storageIdentity}',
            phase: DownloadStorageMigrationStep.copying,
            resumeQueueAfterMigration: _queue.hasActiveDownloads,
          );
      _checkActive();
      await _migrationStore.write(pendingMigration);
      _checkActive();
      storageStateNotifier.value = fromState;
      _publishMigrationProgress(
        StorageMigrationProgress(
          phase: DownloadStorageMigrationPhase.preparing,
          fromPath: fromState.displayPath,
          toPath: toState.displayPath,
          message: '正在后台迁移缓存目录…',
        ),
      );
      _startMigrationTask(pendingMigration, isRecovery: false);
      return true;
    } finally {
      _starting = false;
    }
  }

  void _startMigrationTask(
    PendingDownloadStorageMigration pendingMigration, {
    required bool isRecovery,
  }) {
    _activeMigrationTask =
        _runMigrationFlow(
          pendingMigration,
          isRecovery: isRecovery,
        ).whenComplete(() {
          _activeMigrationTask = null;
          if (!_disposed) {
            _queue.continueDownloads();
          }
        });
  }

  /// 偏好尚未提交时丢弃失败状态，保留两处文件并允许重新选择目录。
  Future<void> _discardFailedMigration() async {
    try {
      await _migrationStore.clear();
    } catch (_) {
      // 清理失败不覆盖原始迁移异常。
    }
  }

  Future<void> _runMigrationFlow(
    PendingDownloadStorageMigration pendingMigration, {
    required bool isRecovery,
  }) async {
    PendingDownloadStorageMigration currentMigration = pendingMigration;
    final Stopwatch stopwatch = Stopwatch()..start();
    DebugTrace.log('storage_migration.flow_start', <String, Object?>{
      'migrationId': currentMigration.storageKey,
      'phase': currentMigration.phase.name,
      'trigger': isRecovery ? 'recovery' : 'manual',
      'pendingAgeMs': DateTime.now()
          .difference(currentMigration.createdAt)
          .inMilliseconds,
    });
    bool? wasRunning;
    bool completed = false;
    try {
      _checkActive();
      storageBusyNotifier.value = true;
      wasRunning = await _queue.suspendForStorageSwitch();
      await _writes.switchStorage(() async {
        _checkActive();
        if (currentMigration.phase == DownloadStorageMigrationStep.copying) {
          currentMigration = await _runMigrationCopyPhase(currentMigration);
        }
        _checkActive();
        if (currentMigration.phase == DownloadStorageMigrationStep.switching) {
          currentMigration = await _runMigrationSwitchPhase(
            currentMigration,
            // A saved switching phase can outlive either directory's contents.
            verifySavedCopy:
                pendingMigration.phase ==
                DownloadStorageMigrationStep.switching,
          );
        }
        _checkActive();
        if (currentMigration.phase == DownloadStorageMigrationStep.cleaning) {
          await _runMigrationCleanupPhase(currentMigration);
        }
      });
      completed = true;
      await _notifyLibraryChanged(CacheLibraryRefreshReason.migrationSwitched);
      DebugTrace.log('storage_migration.flow_complete', <String, Object?>{
        'migrationId': pendingMigration.storageKey,
        'elapsedMs': stopwatch.elapsedMilliseconds,
      });
    } on _MigrationStoppedException {
      // Keep the persisted phase so a new coordinator can recover it.
    } catch (error) {
      DebugTrace.log('storage_migration.flow_failed', <String, Object?>{
        'migrationId': pendingMigration.storageKey,
        'phase': currentMigration.phase.name,
        'elapsedMs': stopwatch.elapsedMilliseconds,
        'error': error.toString(),
      });
      final bool committed = _preferencesController.downloadPreferences
          .hasSameStorageLocation(pendingMigration.to);
      if (!committed) {
        await _discardFailedMigration();
      }
      if (!_disposed) {
        storageBusyNotifier.value = false;
        _publishMigrationProgress(null);
      }
      _notify(
        committed
            ? '缓存目录已切换，原目录已保留；重启后会重试清理。'
            : '缓存目录迁移失败：${formatDownloadError(error)}',
      );
      if (!_disposed) {
        await _notifyLibraryChanged(CacheLibraryRefreshReason.migrationFailed);
      }
    } finally {
      if (!_disposed) storageBusyNotifier.value = false;
      if (wasRunning != null) {
        await _queue.resumeAfterStorageSwitch(
          wasRunning || pendingMigration.resumeQueueAfterMigration,
        );
      }
      if (completed) {
        await _migrationStore.clear();
      }
    }
  }

  Future<PendingDownloadStorageMigration> _runMigrationCopyPhase(
    PendingDownloadStorageMigration pendingMigration,
  ) async {
    DebugTrace.log('storage_migration.copy_phase_start', <String, Object?>{
      'migrationId': pendingMigration.storageKey,
      'phase': pendingMigration.phase.name,
    });
    final List<String> copiedPaths = await _storage.migrateCacheRoot(
      from: pendingMigration.from,
      to: pendingMigration.to,
      onProgress: _setMigrationProgress,
    );
    final PendingDownloadStorageMigration nextMigration = pendingMigration
        .copyWith(
          phase: DownloadStorageMigrationStep.switching,
          copiedPaths: copiedPaths,
        );
    _checkActive();
    await _migrationStore.write(nextMigration);
    DebugTrace.log('storage_migration.copy_phase_complete', <String, Object?>{
      'migrationId': pendingMigration.storageKey,
      'nextPhase': nextMigration.phase.name,
    });
    return nextMigration;
  }

  Future<void> _switchWithoutMigration(DownloadPreferences preferences) async {
    storageBusyNotifier.value = true;
    bool? wasRunning;
    try {
      wasRunning = await _queue.suspendForStorageSwitch();
      await _writes.switchStorage(() async {
        _checkActive();
        final DownloadStorageState target = await _storage.resolveStorageState(
          preferences: preferences,
          verifyWritable: true,
        );
        _requireReady(target);
        await _preferencesController.updateDownloadPreferences(
          (_) => preferences,
        );
        _checkActive();
        storageStateNotifier.value = target;
      });
      await _notifyLibraryChanged(CacheLibraryRefreshReason.migrationSwitched);
    } finally {
      if (!_disposed) storageBusyNotifier.value = false;
      if (wasRunning != null) await _queue.resumeAfterStorageSwitch(wasRunning);
    }
  }

  void _requireReady(DownloadStorageState state) {
    if (!state.isReady) {
      throw FileSystemException(
        state.errorMessage.isEmpty ? '目标缓存目录不可用。' : state.errorMessage,
      );
    }
  }

  Future<PendingDownloadStorageMigration> _runMigrationSwitchPhase(
    PendingDownloadStorageMigration pendingMigration, {
    required bool verifySavedCopy,
  }) async {
    _checkActive();
    final DownloadStorageState toState = await _storage.resolveStorageState(
      preferences: pendingMigration.to,
      verifyWritable: true,
    );
    _requireReady(toState);
    if (verifySavedCopy) {
      await _storage.verifyMigratedCache(
        from: pendingMigration.from,
        to: pendingMigration.to,
        relativePaths: pendingMigration.copiedPaths!,
      );
    }
    _checkActive();
    await _storage.copyCachedLibraryIndex(
      from: pendingMigration.from,
      to: pendingMigration.to,
    );
    _checkActive();
    await _preferencesController.updateDownloadPreferences(
      (_) => pendingMigration.to,
    );
    _checkActive();
    final PendingDownloadStorageMigration nextMigration = pendingMigration
        .copyWith(phase: DownloadStorageMigrationStep.cleaning);
    await _migrationStore.write(nextMigration);
    if (!_disposed) storageStateNotifier.value = toState;
    return nextMigration;
  }

  Future<void> _runMigrationCleanupPhase(
    PendingDownloadStorageMigration pendingMigration,
  ) async {
    DebugTrace.log('storage_migration.cleanup_phase_start', <String, Object?>{
      'migrationId': pendingMigration.storageKey,
      'fromPath': pendingMigration.from.displayPath,
    });
    _checkActive();
    final String cleanupWarning = await _storage.cleanupStorageDirectory(
      from: pendingMigration.from,
      to: pendingMigration.to,
      relativePaths: pendingMigration.copiedPaths!,
      onProgress: _setMigrationProgress,
    );
    _checkActive();

    _publishMigrationProgress(null);
    storageBusyNotifier.value = false;
    if (cleanupWarning.isNotEmpty) {
      _notify(cleanupWarning);
    }
    DebugTrace.log(
      'storage_migration.cleanup_phase_complete',
      <String, Object?>{
        'migrationId': pendingMigration.storageKey,
        'warning': cleanupWarning,
      },
    );
  }

  Future<void> _setMigrationProgress(StorageMigrationProgress progress) async {
    if (_disposed) return;
    final last = _lastPublished;
    if (last == null ||
        last.progress.phase != progress.phase ||
        last.progress.totalItems != progress.totalItems ||
        progress.completedItems <= 3 ||
        (progress.totalItems > 0 &&
            progress.completedItems >= progress.totalItems)) {
      _publishMigrationProgress(progress);
      return;
    }
    final Duration delay =
        _migrationProgressUiInterval - DateTime.now().difference(last.at);
    if (delay <= Duration.zero) {
      _publishMigrationProgress(progress);
      return;
    }
    _pendingMigrationProgress = progress;
    _migrationFlushTimer ??= Timer(
      delay,
      () => _publishMigrationProgress(_pendingMigrationProgress),
    );
  }

  void _publishMigrationProgress(StorageMigrationProgress? progress) {
    if (_disposed) return;
    _migrationFlushTimer?.cancel();
    _migrationFlushTimer = null;
    _pendingMigrationProgress = null;
    _lastPublished = progress == null
        ? null
        : (progress: progress, at: DateTime.now());
    migrationProgressNotifier.value = progress;
  }
}

class _MigrationStoppedException implements Exception {
  const _MigrationStoppedException();
}
