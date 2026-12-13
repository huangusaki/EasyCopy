part of '../download_management_page.dart';

class _CurrentTaskSection extends StatelessWidget {
  const _CurrentTaskSection({
    required this.snapshot,
    required this.isLoading,
    required this.storageBusy,
    required this.onPauseQueue,
    required this.onResumeQueue,
  });

  final DownloadQueueSnapshot snapshot;
  final bool isLoading;
  final bool storageBusy;
  final VoidCallback onPauseQueue;
  final VoidCallback onResumeQueue;

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return const AppSurfaceCard(
        title: '当前任务',
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final DownloadQueueTask? activeTask = snapshot.activeTask;
    if (activeTask == null) {
      return const AppSurfaceCard(title: '当前任务', child: Text('队列空闲。'));
    }
    return AppSurfaceCard(
      title: '当前任务',
      action: FilledButton.tonal(
        onPressed: storageBusy
            ? null
            : (snapshot.isPaused ? onResumeQueue : onPauseQueue),
        child: Text(snapshot.isPaused ? '继续' : '暂停'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            _comicTitle(activeTask.comicTitle),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            _chapterTitle(activeTask.chapterLabel),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.74),
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            ChineseConverter.instance.convert(
              activeTask.progressLabel.isEmpty
                  ? (snapshot.isPaused ? '队列已暂停' : '准备缓存')
                  : activeTask.progressLabel,
            ),
          ),
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: activeTask.fraction > 0 ? activeTask.fraction : null,
            minHeight: 8,
            borderRadius: BorderRadius.circular(999),
          ),
        ],
      ),
    );
  }
}

class _QueueSection extends StatelessWidget {
  const _QueueSection({
    required this.snapshot,
    required this.isLoading,
    required this.cachedComicKeys,
    required this.onClearQueue,
    required this.onStopComicTasks,
    required this.onRemoveComic,
    required this.onRemoveTask,
    required this.onRetryTask,
  });

  final DownloadQueueSnapshot snapshot;
  final bool isLoading;
  final Set<String> cachedComicKeys;
  final VoidCallback onClearQueue;
  final ValueChanged<DownloadQueueTask> onStopComicTasks;
  final ValueChanged<DownloadQueueTask> onRemoveComic;
  final ValueChanged<DownloadQueueTask> onRemoveTask;
  final ValueChanged<DownloadQueueTask> onRetryTask;

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return const SliverToBoxAdapter(
        child: AppSurfaceCard(
          title: '缓存队列',
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (snapshot.isEmpty) {
      return const SliverToBoxAdapter(
        child: AppSurfaceCard(title: '缓存队列', child: Text('当前没有待处理章节。')),
      );
    }
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<_QueuedComicGroup> groups = _groupQueue(snapshot.tasks);
    return AppSliverSurface(
      title: '缓存队列',
      action: OutlinedButton.icon(
        onPressed: onClearQueue,
        icon: const Icon(Icons.delete_sweep_outlined, size: 18),
        label: const Text('清空队列'),
        style: OutlinedButton.styleFrom(
          foregroundColor: colorScheme.error,
          side: BorderSide(color: colorScheme.error.withValues(alpha: 0.6)),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          visualDensity: VisualDensity.compact,
        ),
      ),
      sliver: SliverList.builder(
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          return Padding(
            padding: EdgeInsets.only(
              bottom: index == groups.length - 1 ? 0 : 12,
            ),
            child: _QueueGroupRow(
              group: group,
              hasCachedContent: cachedComicKeys.contains(group.task.comicKey),
              onStopComicTasks: () => onStopComicTasks(group.task),
              onRemoveComic: () => onRemoveComic(group.task),
              onRemoveTask: group.singleTask == null
                  ? null
                  : () => onRemoveTask(group.singleTask!),
              onRetryTask: group.failedTask == null
                  ? null
                  : () => onRetryTask(group.failedTask!),
            ),
          );
        },
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.status});

  final DownloadQueueTaskStatus status;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ({Color background, Color foreground, String label}) config =
        switch (status) {
          DownloadQueueTaskStatus.queued => (
            background: colorScheme.surfaceContainerHighest,
            foreground: colorScheme.onSurface,
            label: '等待中',
          ),
          DownloadQueueTaskStatus.parsing => (
            background: colorScheme.secondaryContainer,
            foreground: colorScheme.onSecondaryContainer,
            label: '解析中',
          ),
          DownloadQueueTaskStatus.downloading => (
            background: colorScheme.primaryContainer,
            foreground: colorScheme.onPrimaryContainer,
            label: '下载中',
          ),
          DownloadQueueTaskStatus.paused => (
            background: colorScheme.tertiaryContainer,
            foreground: colorScheme.onTertiaryContainer,
            label: '已暂停',
          ),
          DownloadQueueTaskStatus.failed => (
            background: colorScheme.errorContainer,
            foreground: colorScheme.onErrorContainer,
            label: '失败',
          ),
        };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: config.background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          config.label,
          style: TextStyle(
            color: config.foreground,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _QueueGroupRow extends StatelessWidget {
  const _QueueGroupRow({
    required this.group,
    required this.hasCachedContent,
    required this.onStopComicTasks,
    required this.onRemoveComic,
    this.onRemoveTask,
    this.onRetryTask,
  });

  final _QueuedComicGroup group;
  final bool hasCachedContent;
  final VoidCallback onStopComicTasks;
  final VoidCallback onRemoveComic;
  final VoidCallback? onRemoveTask;
  final VoidCallback? onRetryTask;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${group.taskCount}',
              style: TextStyle(
                color: colorScheme.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _comicTitle(group.task.comicTitle),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  _chapterTitle(group.primaryChapterLabel),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colorScheme.onSurface.withValues(alpha: 0.78),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  ChineseConverter.instance.convert(group.summary),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colorScheme.onSurface.withValues(alpha: 0.68),
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              _StatusBadge(status: group.status),
              PopupMenuButton<_QueueMenuAction>(
                tooltip: '更多操作',
                onSelected: (_QueueMenuAction action) {
                  switch (action) {
                    case _QueueMenuAction.retry:
                      onRetryTask?.call();
                      break;
                    case _QueueMenuAction.removeCurrent:
                      onRemoveTask?.call();
                      break;
                    case _QueueMenuAction.removeQueue:
                      onStopComicTasks();
                      break;
                    case _QueueMenuAction.removeQueueAndCache:
                      onRemoveComic();
                      break;
                  }
                },
                itemBuilder: (BuildContext context) {
                  return <PopupMenuEntry<_QueueMenuAction>>[
                    if (onRetryTask != null)
                      const PopupMenuItem<_QueueMenuAction>(
                        value: _QueueMenuAction.retry,
                        child: Text('重试失败章节'),
                      ),
                    if (onRemoveTask != null)
                      const PopupMenuItem<_QueueMenuAction>(
                        value: _QueueMenuAction.removeCurrent,
                        child: Text('移除当前章节'),
                      ),
                    const PopupMenuItem<_QueueMenuAction>(
                      value: _QueueMenuAction.removeQueue,
                      child: Text('移出队列'),
                    ),
                    if (hasCachedContent)
                      const PopupMenuItem<_QueueMenuAction>(
                        value: _QueueMenuAction.removeQueueAndCache,
                        child: Text('删除缓存并移出队列'),
                      ),
                  ];
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _QueueMenuAction { retry, removeCurrent, removeQueue, removeQueueAndCache }

class _QueuedComicGroup {
  _QueuedComicGroup(this.task);

  final DownloadQueueTask task;
  DownloadQueueTask? activeTask;
  DownloadQueueTask? failedTask;
  int taskCount = 0;
  int queuedCount = 0;
  int failedCount = 0;

  void add(DownloadQueueTask value) {
    taskCount++;
    switch (value.status) {
      case DownloadQueueTaskStatus.queued:
        queuedCount++;
      case DownloadQueueTaskStatus.parsing:
      case DownloadQueueTaskStatus.downloading:
        activeTask ??= value;
      case DownloadQueueTaskStatus.failed:
        failedTask ??= value;
        failedCount++;
      case DownloadQueueTaskStatus.paused:
        break;
    }
  }

  DownloadQueueTask? get singleTask => taskCount == 1 ? task : null;
  DownloadQueueTask get primaryTask => activeTask ?? failedTask ?? task;
  DownloadQueueTaskStatus get status => primaryTask.status;
  String get primaryChapterLabel => primaryTask.chapterLabel;

  String get summary {
    final String progress = activeTask?.progressLabel ?? '';
    final fragments = <String>[
      if (progress.trim().isNotEmpty) progress,
      if (queuedCount > 0) '$queuedCount 话等待中',
      if (failedCount > 0) '$failedCount 话失败',
    ];
    return fragments.isEmpty ? '$taskCount 话待处理' : fragments.join(' · ');
  }
}

List<_QueuedComicGroup> _groupQueue(List<DownloadQueueTask> tasks) {
  final grouped = <String, _QueuedComicGroup>{};
  for (final task in tasks) {
    grouped.putIfAbsent(task.comicKey, () => _QueuedComicGroup(task)).add(task);
  }
  return grouped.values.toList(growable: false);
}

Set<String> _cachedComicKeys(List<CachedComicLibraryEntry> comics) {
  final result = <String>{};
  for (final CachedComicLibraryEntry entry in comics) {
    final Uri? uri = Uri.tryParse(entry.comicHref);
    if (uri == null) {
      continue;
    }
    result.add(Uri(path: uri.path).toString());
  }
  return result;
}
