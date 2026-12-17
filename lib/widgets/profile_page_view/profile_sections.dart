part of '../profile_page_view.dart';

/// 设置卡：主题色板铺在卡内，其余设置各占一行，行间用分隔线。
class _SettingsCard extends StatelessWidget {
  const _SettingsCard({
    required this.themePreference,
    required this.onThemePreferenceChanged,
    required this.wallpaper,
    required this.wallpaperActions,
    required this.chineseConversionMode,
    required this.onChineseConversionModeChanged,
    required this.hostEntry,
    this.networkEntry,
    required this.versionLabel,
    required this.isCheckingForUpdates,
    required this.onCheckForUpdates,
    required this.onOpenProjectRepository,
    required this.onOpenBlockedPage,
  });

  final AppThemePreference themePreference;
  final ValueChanged<AppThemePreference>? onThemePreferenceChanged;
  final WallpaperPreferences wallpaper;
  final WallpaperEditingActions? wallpaperActions;
  final ChineseConversionMode chineseConversionMode;
  final ValueChanged<ChineseConversionMode>? onChineseConversionModeChanged;
  final Widget? hostEntry;
  final Widget? networkEntry;
  final String versionLabel;
  final bool isCheckingForUpdates;
  final VoidCallback? onCheckForUpdates;
  final VoidCallback? onOpenProjectRepository;
  final VoidCallback onOpenBlockedPage;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<Widget> rows = <Widget>[
      if (wallpaperActions != null)
        _WallpaperSettingsEntryRow(
          wallpaper: wallpaper,
          actions: wallpaperActions!,
        ),
      _SettingsEntryRow(
        label: '显示简体',
        trailing: Switch(
          value: chineseConversionMode == ChineseConversionMode.t2s,
          onChanged: onChineseConversionModeChanged == null
              ? null
              : (bool value) {
                  onChineseConversionModeChanged!(
                    value
                        ? ChineseConversionMode.t2s
                        : ChineseConversionMode.disabled,
                  );
                },
        ),
      ),
      if (hostEntry != null) hostEntry!,
      if (networkEntry != null) networkEntry!,
      _SettingsEntryRow(label: '当前版本', valueLabel: versionLabel),
      _SettingsEntryRow(
        label: '已屏蔽',
        onTap: onOpenBlockedPage,
        trailing: const Icon(Icons.chevron_right_rounded),
      ),
      _SettingsEntryRow(
        label: '检查更新',
        onTap: onCheckForUpdates,
        trailing: isCheckingForUpdates
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.chevron_right_rounded),
      ),
      _SettingsEntryRow(
        label: 'GitHub',
        onTap: onOpenProjectRepository,
        trailing: const Icon(Icons.chevron_right_rounded),
      ),
    ];

    return AppSurfaceCard(
      title: '设置',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _ThemePreferenceBlock(
            value: themePreference,
            onChanged: onThemePreferenceChanged,
          ),
          for (final Widget row in rows) ...<Widget>[
            _SettingsEntryDivider(color: colorScheme.outlineVariant),
            row,
          ],
        ],
      ),
    );
  }
}

class _SettingsEntryRow extends StatelessWidget {
  const _SettingsEntryRow({
    required this.label,
    this.valueLabel,
    this.trailing,
    this.onTap,
  });

  final String label;
  final String? valueLabel;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  valueLabel ?? '',
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colorScheme.onSurface.withValues(alpha: 0.72),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (trailing != null) ...<Widget>[
                const SizedBox(width: 8),
                IconTheme(
                  data: IconThemeData(
                    color: colorScheme.onSurface.withValues(alpha: 0.72),
                  ),
                  child: trailing!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsEntryDivider extends StatelessWidget {
  const _SettingsEntryDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Divider(height: 1, color: color.withValues(alpha: 0.56));
  }
}

class _SectionHeaderAction extends StatelessWidget {
  const _SectionHeaderAction({
    required this.metaText,
    required this.semanticLabel,
    required this.onTap,
  });

  final String metaText;
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          metaText,
          style: TextStyle(
            color: colorScheme.onSurface.withValues(alpha: 0.58),
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 10),
        _SectionActionButton(semanticLabel: semanticLabel, onTap: onTap),
      ],
    );
  }
}

class _SectionActionButton extends StatelessWidget {
  const _SectionActionButton({
    required this.semanticLabel,
    required this.onTap,
  });

  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: semanticLabel,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Ink(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.72,
              ),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Icon(
              Icons.chevron_right_rounded,
              color: colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _LibraryCard extends StatelessWidget {
  const _LibraryCard({
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.longPressLabel,
  });

  static const double _titleFontSize = 14;
  static const double _subtitleFontSize = 11;
  static const double _secondaryFontSize = 10;
  static const double _lineHeight = 1.2;
  static const double _coverHeightFactor = 1.3;

  /// 卡片总高 = 随宽度缩放的封面 + 按字号缩放的各行文字，
  /// 避免大字号（尤其安卓非线性缩放）下文字被固定高度裁掉。
  static double previewHeightFor({
    required TextScaler textScaler,
    required double width,
  }) {
    const double padding = ComicCardInk.contentPadding * 2;
    return (width - padding) * _coverHeightFactor +
        padding +
        8 +
        scaledTextBlockHeight(textScaler, _titleFontSize, lines: 2) +
        4 +
        scaledTextBlockHeight(textScaler, _subtitleFontSize) +
        3 +
        scaledTextBlockHeight(textScaler, _secondaryFontSize) +
        2;
  }

  final ComicCardData item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String? longPressLabel;

  @override
  Widget build(BuildContext context) {
    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    return ComicCardInk(
      item: item,
      longPressLabel: longPressLabel,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: ComicCardCover(
              badge: item.badge,
              child: CoverImage(imageUrl: item.coverUrl, borderRadius: 0),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: scaledTextBlockHeight(textScaler, _titleFontSize, lines: 2),
            child: Text(
              ChineseConverter.instance.convert(item.title),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: _titleFontSize,
                height: _lineHeight,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (item.subtitle.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              ChineseConverter.instance.convert(item.subtitle),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.66),
                fontSize: _subtitleFontSize,
                height: _lineHeight,
              ),
            ),
          ],
          if (item.secondaryText.isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Text(
              ChineseConverter.instance.convert(item.secondaryText),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.5),
                fontSize: _secondaryFontSize,
                height: _lineHeight,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.item, required this.onTap});

  final ProfileHistoryItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ComicCardInk(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 68,
              height: 92,
              child: CoverImage(imageUrl: item.coverUrl, borderRadius: 16),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    ChineseConverter.instance.convert(item.title),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item.chapterLabel.trim().isEmpty
                        ? '继续阅读'
                        : '继续阅读 · ${ChineseConverter.instance.convert(item.chapterLabel.trim())}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (item.visitedAt.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      item.visitedAt,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colorScheme.onSurface.withValues(alpha: 0.56),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: colorScheme.onSurface.withValues(alpha: 0.42),
            ),
          ],
        ),
      ),
    );
  }
}
