part of '../reader_screen.dart';

extension _ReaderSettingsSheet on ReaderScreenState {
  Widget _buildReaderSettingsSheet(BuildContext context) {
    final double maxHeight = MediaQuery.sizeOf(context).height * 0.78;
    final AppPreferencesController preferencesController =
        _controller.preferencesController;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: ColoredBox(
          // 分组的不透明底色去掉之后，文字直接压在磨砂面板上，面板要稍微再实一点
          // 才能保证漫画页偏亮时的可读性。
          color: colorScheme.surface.withValues(alpha: 0.86),
          child: AnimatedBuilder(
            animation: preferencesController,
            builder: (BuildContext context, Widget? _) {
              return ReaderSheetSwipeDismissRegion(
                dismissDistance: _settingsDismissDistance,
                // 只有列表停在顶部时才允许下滑关闭，否则滚列表会被误判成关闭手势。
                canDismiss: () {
                  if (!_settingsSheetScrollController.hasClients) {
                    return true;
                  }
                  final ScrollPosition position =
                      _settingsSheetScrollController.position;
                  return position.pixels <= position.minScrollExtent;
                },
                onDismiss: () => Navigator.of(context).maybePop(),
                child: SafeArea(
                  child: SizedBox(
                    key: const ValueKey<String>('reader-settings-sheet'),
                    height: maxHeight,
                    child: Column(
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 4),
                          child: Center(
                            child: Container(
                              width: 32,
                              height: 4,
                              decoration: BoxDecoration(
                                color: colorScheme.onSurface.withValues(
                                  alpha: 0.32,
                                ),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            child: ListView(
                              controller: _settingsSheetScrollController,
                              children: _readerSettingsSections(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  List<Widget> _readerSettingsSections(BuildContext context) {
    final ReaderPreferences preferences = _controller.preferences;
    final Size size = MediaQuery.sizeOf(context);
    final bool wide = size.width > size.height;
    final bool book = preferences.bookMode && wide;
    final platform = _controller.platformBridge;

    void update(ReaderPreferences Function(ReaderPreferences) change) {
      unawaited(
        _controller.preferencesController.updateReaderPreferences(change),
      );
    }

    return <Widget>[
      SettingsSection(
        children: <Widget>[
          if (platform.supportsOrientationLock)
            SettingsSelectRow<ReaderScreenOrientation>(
              label: '屏幕方向',
              value: preferences.screenOrientation,
              items: [
                for (final value in ReaderScreenOrientation.values)
                  DropdownMenuItem(
                    value: value,
                    child: Text(
                      value == ReaderScreenOrientation.portrait ? '竖屏' : '横屏',
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value == null) return;
                update((current) => current.copyWith(screenOrientation: value));
              },
            ),
          if (wide)
            SettingsSwitchRow(
              label: '横屏书本',
              value: preferences.bookMode,
              onChanged: (value) =>
                  update((current) => current.copyWith(bookMode: value)),
            ),
          SettingsSelectRow<ReaderReadingDirection>(
            label: '阅读方向',
            value: book && !preferences.isPaged
                ? ReaderReadingDirection.leftToRight
                : preferences.readingDirection,
            items: [
              for (final value in ReaderReadingDirection.values)
                if (!book || value != ReaderReadingDirection.topToBottom)
                  DropdownMenuItem(
                    value: value,
                    child: Text(switch (value) {
                      ReaderReadingDirection.topToBottom => '从上到下',
                      ReaderReadingDirection.leftToRight => '从左到右',
                      ReaderReadingDirection.rightToLeft => '从右到左',
                    }),
                  ),
            ],
            onChanged: (value) {
              if (value == null) return;
              update((current) => current.copyWith(readingDirection: value));
            },
          ),
          if (!book) ...[
            SettingsSelectRow<ReaderPageFit>(
              label: '页面缩放',
              value: preferences.pageFit,
              items: [
                for (final value in ReaderPageFit.values)
                  DropdownMenuItem(
                    value: value,
                    child: Text(
                      value == ReaderPageFit.fitWidth ? '匹配宽度' : '适应屏幕',
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value == null) return;
                update((current) => current.copyWith(pageFit: value));
              },
            ),
            SettingsSelectRow<ReaderOpeningPosition>(
              label: '开页位置',
              value: preferences.openingPosition,
              items: [
                for (final value in ReaderOpeningPosition.values)
                  DropdownMenuItem(
                    value: value,
                    child: Text(
                      value == ReaderOpeningPosition.top ? '顶部' : '中心',
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value == null) return;
                update((current) => current.copyWith(openingPosition: value));
              },
            ),
          ],
          SettingsSliderRow(
            label: preferences.autoPageTurnSeconds == 0
                ? '自动翻页 · 关闭'
                : '自动翻页 · ${preferences.autoPageTurnSeconds} 秒',
            value: preferences.autoPageTurnSeconds.toDouble(),
            max: 10,
            divisions: 10,
            onChanged: (value) => update(
              (current) => current.copyWith(autoPageTurnSeconds: value.round()),
            ),
          ),
        ],
      ),
      const SizedBox(height: 24),
      SettingsSection(
        children: <Widget>[
          if (!isLocalComic(widget.page.uri))
            SettingsSwitchRow(
              label: '显示评论页',
              value: preferences.showChapterComments,
              onChanged: (value) => update(
                (current) => current.copyWith(showChapterComments: value),
              ),
            ),
          SettingsSwitchRow(
            label: '翻页动画',
            value: !preferences.disablePageTransitionAnimation,
            onChanged: (value) => update(
              (current) =>
                  current.copyWith(disablePageTransitionAnimation: !value),
            ),
          ),
          SettingsSwitchRow(
            label: '点击换页',
            value: preferences.tapToTurnPage,
            onChanged: (value) =>
                update((current) => current.copyWith(tapToTurnPage: value)),
          ),
          SettingsSwitchRow(
            label: '双击放大',
            value: preferences.doubleTapToZoom,
            onChanged: (value) =>
                update((current) => current.copyWith(doubleTapToZoom: value)),
          ),
          if (platform.isAndroidSupported)
            SettingsSwitchRow(
              label: '屏幕常亮',
              value: preferences.keepScreenOn,
              onChanged: (value) =>
                  update((current) => current.copyWith(keepScreenOn: value)),
            ),
          SettingsSwitchRow(
            label: '显示时钟',
            value: preferences.showClock,
            onChanged: (value) =>
                update((current) => current.copyWith(showClock: value)),
          ),
          SettingsSwitchRow(
            label: '显示进度',
            value: preferences.showProgress,
            onChanged: (value) =>
                update((current) => current.copyWith(showProgress: value)),
          ),
          if (platform.isAndroidSupported)
            SettingsSwitchRow(
              label: '显示电量',
              value: preferences.showBattery,
              onChanged: (value) =>
                  update((current) => current.copyWith(showBattery: value)),
            ),
          SettingsSwitchRow(
            label: '显示页面间隔',
            value: preferences.showPageGap,
            onChanged: (value) =>
                update((current) => current.copyWith(showPageGap: value)),
          ),
          if (platform.isAndroidSupported)
            SettingsSwitchRow(
              label: '使用音量键翻页',
              value: preferences.useVolumeKeysForPaging,
              onChanged: (value) => update(
                (current) => current.copyWith(useVolumeKeysForPaging: value),
              ),
            ),
          SettingsSwitchRow(
            label: '全屏',
            value: preferences.fullscreen,
            onChanged: (value) =>
                update((current) => current.copyWith(fullscreen: value)),
          ),
        ],
      ),
    ];
  }
}
