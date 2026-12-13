part of '../download_management_page.dart';

class _StorageSection extends StatefulWidget {
  const _StorageSection({
    required this.state,
    required this.busy,
    required this.migrationProgress,
    required this.supportsCustomDirs,
    this.onPickStorageDirectory,
    this.onResetStorageDirectory,
    this.onRescanStorageDirectory,
  });

  final DownloadStorageState state;
  final bool busy;
  final StorageMigrationProgress? migrationProgress;
  final bool supportsCustomDirs;
  final VoidCallback? onPickStorageDirectory;
  final VoidCallback? onResetStorageDirectory;
  final AsyncValueGetter<String>? onRescanStorageDirectory;

  @override
  State<_StorageSection> createState() => _StorageSectionState();
}

class _StorageSectionState extends State<_StorageSection> {
  bool _isRescanning = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool canEdit =
        !widget.busy && widget.migrationProgress == null && !_isRescanning;
    final bool canRescan =
        canEdit &&
        widget.state.isReady &&
        widget.onRescanStorageDirectory != null;
    final String pathLabel =
        widget.migrationProgress?.toPath.trim().isNotEmpty == true
        ? widget.migrationProgress!.toPath
        : widget.state.displayPath;

    return AppSurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text(
                '缓存目录',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    pathLabel.isEmpty ? '当前目录不可用' : pathLabel,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: colorScheme.onSurface.withValues(alpha: 0.58),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (widget.state.isLoading && widget.migrationProgress == null)
            const Text('正在读取缓存目录…')
          else if (widget.state.errorMessage.isNotEmpty)
            Text(
              widget.state.errorMessage,
              style: TextStyle(color: colorScheme.error, height: 1.4),
            ),
          if (widget.supportsCustomDirs) ...<Widget>[
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: canEdit ? widget.onPickStorageDirectory : null,
                    icon: widget.busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.drive_folder_upload_rounded),
                    label: Text(widget.state.isCustom ? '更换位置' : '选择目录'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: canRescan
                        ? () => _handleRescanStorageDirectory(context)
                        : null,
                    icon: _isRescanning
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.manage_search_rounded),
                    label: Text(_isRescanning ? '扫描中…' : '扫描当前目录'),
                  ),
                ),
              ],
            ),
            if (widget.state.isCustom && widget.onResetStorageDirectory != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: canEdit ? widget.onResetStorageDirectory : null,
                  child: const Text('恢复默认'),
                ),
              ),
          ],
          if (widget.migrationProgress != null) ...<Widget>[
            const SizedBox(height: 14),
            _MigrationProgressPanel(progress: widget.migrationProgress!),
          ],
        ],
      ),
    );
  }

  Future<void> _handleRescanStorageDirectory(BuildContext context) async {
    final AsyncValueGetter<String>? callback = widget.onRescanStorageDirectory;
    if (callback == null || _isRescanning) {
      return;
    }
    setState(() {
      _isRescanning = true;
    });
    try {
      final String message = await callback();
      if (!context.mounted || message.trim().isEmpty) {
        return;
      }
      TopNotice.show(context, message, tone: _toneForMessage(message));
    } catch (error) {
      if (context.mounted) {
        TopNotice.show(context, error.toString(), tone: TopNoticeTone.error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isRescanning = false;
        });
      }
    }
  }

  TopNoticeTone _toneForMessage(String message) {
    if (message.contains('未发现')) {
      return TopNoticeTone.warning;
    }
    if (message.contains('恢复') || message.contains('已')) {
      return TopNoticeTone.success;
    }
    return TopNoticeTone.info;
  }
}

class _MigrationProgressPanel extends StatelessWidget {
  const _MigrationProgressPanel({required this.progress});

  final StorageMigrationProgress progress;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String title = switch (progress.phase) {
      DownloadStorageMigrationPhase.preparing => '准备迁移',
      DownloadStorageMigrationPhase.migrating => '迁移缓存中',
      DownloadStorageMigrationPhase.cleaning => '清理旧目录',
    };
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.sync_rounded, color: colorScheme.secondary),
              const SizedBox(width: 8),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 10),
          Text(progress.message, style: const TextStyle(height: 1.4)),
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: progress.fraction,
            minHeight: 6,
            borderRadius: BorderRadius.circular(999),
          ),
          const SizedBox(height: 10),
          _InfoRow(
            icon: Icons.folder_open_rounded,
            text: '来源：${progress.fromPath}',
          ),
          const SizedBox(height: 6),
          _InfoRow(
            icon: Icons.drive_folder_upload_rounded,
            text: '目标：${progress.toPath}',
          ),
          if (progress.currentItemPath.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            _InfoRow(
              icon: Icons.description_outlined,
              text: progress.currentItemPath,
            ),
          ],
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(icon, size: 18, color: colors.secondary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: colors.onSurface.withValues(alpha: 0.76),
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}
