import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:reader/services/chinese_converter.dart';
import 'package:reader/services/comic_archive_files.dart';
import 'package:reader/services/comic_download_service.dart';
import 'package:reader/services/download_queue_store.dart';
import 'package:reader/services/download_storage_service.dart';
import 'package:reader/widgets/responsive_layout.dart';
import 'package:reader/widgets/settings_ui.dart';
import 'package:reader/widgets/top_notice.dart';

part 'download_management_page/cached_library_section.dart';
part 'download_management_page/queue_section.dart';
part 'download_management_page/storage_section.dart';

String _comicTitle(String title) =>
    ChineseConverter.instance.convert(title.trim().isEmpty ? '未命名漫画' : title);

String _chapterTitle(String title, {String fallback = '未命名章节'}) =>
    ChineseConverter.instance.convert(title.trim().isEmpty ? fallback : title);

class DownloadManagementEntryCard extends StatelessWidget {
  const DownloadManagementEntryCard({
    required this.statusLabel,
    required this.queueLabel,
    required this.onTap,
    required this.isLoading,
    this.noteLabel,
    super.key,
  });

  final String statusLabel;
  final String queueLabel;
  final bool isLoading;
  final String? noteLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return AppSurfaceCard(
      title: '下载管理',
      action: isLoading
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(
              '状态 $statusLabel · 队列 $queueLabel',
              style: TextStyle(
                color: colorScheme.onSurface.withValues(alpha: 0.58),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (noteLabel != null && noteLabel!.trim().isNotEmpty) ...<Widget>[
            _InfoRow(icon: Icons.sync_rounded, text: noteLabel!),
            const SizedBox(height: 16),
          ] else
            const SizedBox(height: 2),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: onTap,
              icon: const Icon(Icons.download_rounded),
              label: const Text('打开下载管理'),
            ),
          ),
        ],
      ),
    );
  }
}

class DownloadManagementPage extends StatelessWidget {
  const DownloadManagementPage({
    required this.queueListenable,
    required this.queueLoadingListenable,
    required this.storageStateListenable,
    required this.storageBusyListenable,
    required this.migrationProgressListenable,
    required this.cachedComicsListenable,
    required this.cachedComicsLoadingListenable,
    required this.cachedComicsFailedListenable,
    required this.onOpenCachedComic,
    required this.onDeleteCachedComic,
    required this.onImportArchive,
    required this.onExportComic,
    required this.supportsCustomDirs,
    required this.onPauseQueue,
    required this.onResumeQueue,
    required this.onClearQueue,
    required this.onStopComicTasks,
    required this.onRemoveComic,
    required this.onRemoveTask,
    required this.onRetryTask,
    this.onPickStorageDirectory,
    this.onResetStorageDirectory,
    this.onRescanStorageDirectory,
    super.key,
  });

  final ValueListenable<DownloadQueueSnapshot> queueListenable;
  final ValueListenable<bool> queueLoadingListenable;
  final ValueListenable<DownloadStorageState> storageStateListenable;
  final ValueListenable<bool> storageBusyListenable;
  final ValueListenable<StorageMigrationProgress?> migrationProgressListenable;
  final ValueListenable<List<CachedComicLibraryEntry>> cachedComicsListenable;
  final ValueListenable<bool> cachedComicsLoadingListenable;
  final ValueListenable<bool> cachedComicsFailedListenable;
  final ValueChanged<CachedComicLibraryEntry> onOpenCachedComic;
  final ValueChanged<CachedComicLibraryEntry> onDeleteCachedComic;
  final VoidCallback onImportArchive;
  final void Function(CachedComicLibraryEntry, ComicArchiveFormat)
  onExportComic;
  final bool supportsCustomDirs;
  final VoidCallback onPauseQueue;
  final VoidCallback onResumeQueue;
  final VoidCallback onClearQueue;
  final ValueChanged<DownloadQueueTask> onStopComicTasks;
  final ValueChanged<DownloadQueueTask> onRemoveComic;
  final ValueChanged<DownloadQueueTask> onRemoveTask;
  final ValueChanged<DownloadQueueTask> onRetryTask;
  final VoidCallback? onPickStorageDirectory;
  final VoidCallback? onResetStorageDirectory;
  final AsyncValueGetter<String>? onRescanStorageDirectory;

  bool get _canTransferArchives =>
      !storageBusyListenable.value && migrationProgressListenable.value == null;

  @override
  Widget build(BuildContext context) {
    final storageActivity = Listenable.merge([
      storageBusyListenable,
      migrationProgressListenable,
    ]);
    // 空书库不会显示“已缓存漫画”入口，固定目录也应能在这里下拉重扫。
    final pullToRescan = supportsCustomDirs ? null : onRescanStorageDirectory;
    Widget content = CustomScrollView(
      physics: pullToRescan == null
          ? null
          : const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
          sliver: SliverMainAxisGroup(
            slivers: <Widget>[
              SliverToBoxAdapter(
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    queueListenable,
                    queueLoadingListenable,
                    storageBusyListenable,
                    ChineseConverter.instance,
                  ]),
                  builder: (context, _) => _CurrentTaskSection(
                    snapshot: queueListenable.value,
                    isLoading: queueLoadingListenable.value,
                    storageBusy: storageBusyListenable.value,
                    onPauseQueue: onPauseQueue,
                    onResumeQueue: onResumeQueue,
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
              ValueListenableBuilder<List<CachedComicLibraryEntry>>(
                valueListenable: cachedComicsListenable,
                builder: (context, cachedComics, _) {
                  final cachedKeys = _cachedComicKeys(cachedComics);
                  return ListenableBuilder(
                    listenable: Listenable.merge([
                      queueListenable,
                      queueLoadingListenable,
                      ChineseConverter.instance,
                    ]),
                    builder: (context, _) => _QueueSection(
                      snapshot: queueListenable.value,
                      isLoading: queueLoadingListenable.value,
                      cachedComicKeys: cachedKeys,
                      onClearQueue: onClearQueue,
                      onStopComicTasks: onStopComicTasks,
                      onRemoveComic: onRemoveComic,
                      onRemoveTask: onRemoveTask,
                      onRetryTask: onRetryTask,
                    ),
                  );
                },
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
              SliverToBoxAdapter(
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    cachedComicsListenable,
                    cachedComicsLoadingListenable,
                    cachedComicsFailedListenable,
                    storageActivity,
                    ChineseConverter.instance,
                  ]),
                  builder: (context, _) => _CachedLibrarySection(
                    comics: cachedComicsListenable.value,
                    isLoading: cachedComicsLoadingListenable.value,
                    errorMessage: !cachedComicsFailedListenable.value
                        ? null
                        : pullToRescan != null
                        ? '读取缓存失败，请下拉刷新'
                        : '读取缓存失败，请重新扫描',
                    canExport: _canTransferArchives,
                    onOpenCachedComic: (item) {
                      Navigator.of(context).pop();
                      onOpenCachedComic(item);
                    },
                    onDeleteCachedComic: onDeleteCachedComic,
                    onExportComic: onExportComic,
                  ),
                ),
              ),
              if (supportsCustomDirs) ...[
                const SliverToBoxAdapter(child: SizedBox(height: 16)),
                SliverToBoxAdapter(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([
                      storageStateListenable,
                      storageActivity,
                    ]),
                    builder: (context, _) => _StorageSection(
                      state: storageStateListenable.value,
                      busy: storageBusyListenable.value,
                      migrationProgress: migrationProgressListenable.value,
                      onPickStorageDirectory: onPickStorageDirectory,
                      onResetStorageDirectory: onResetStorageDirectory,
                      onRescanStorageDirectory: onRescanStorageDirectory,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
    if (pullToRescan != null) {
      content = RefreshIndicator(onRefresh: pullToRescan, child: content);
    }
    if (usesWideLayout(context)) {
      content = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: content,
        ),
      );
    }
    return Scaffold(
      backgroundColor: opaquePageBackground(context),
      appBar: AppBar(
        title: const Text('下载管理'),
        actions: <Widget>[
          ListenableBuilder(
            listenable: storageActivity,
            builder: (BuildContext context, Widget? _) => TextButton.icon(
              onPressed: _canTransferArchives ? onImportArchive : null,
              icon: const Icon(Icons.file_upload_outlined),
              label: const Text('导入'),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(child: content),
    );
  }
}
