import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:reader/app_screen/route_utils.dart' show isReaderChapterUri;
import 'package:reader/config/app_config.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/models/blocked_content.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/chinese_converter.dart';
import 'package:reader/services/desktop_webview_environment.dart';
import 'package:reader/services/host_manager.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/services/system_proxy_resolver.dart';
import 'package:reader/services/wallpaper_storage.dart';
import 'package:reader/theme/app_theme.dart';
import 'package:reader/widgets/comic_grid.dart';
import 'package:reader/widgets/cover_image.dart';
import 'package:reader/widgets/cropped_wallpaper_image.dart';
import 'package:reader/widgets/responsive_layout.dart';
import 'package:reader/widgets/settings_page_scaffold.dart';
import 'package:reader/widgets/settings_ui.dart';
import 'package:reader/widgets/top_notice.dart';

part 'profile_page_view/appearance_wallpaper.dart';
part 'profile_page_view/host_settings_page.dart';
part 'profile_page_view/network_settings_page.dart';
part 'profile_page_view/profile_sections.dart';
part 'profile_page_view/wallpaper_crop_editor.dart';

/// 壁纸设置回调，滑动时预览，结束后保存。
@immutable
class WallpaperEditingActions {
  const WallpaperEditingActions({
    required this.pickImage,
    required this.clearImage,
    required this.previewPreferences,
    required this.commitPreferences,
    this.listenable,
    this.readPreferences,
  });

  final Future<void> Function() pickImage;
  final VoidCallback clearImage;
  final ValueChanged<WallpaperPreferences> previewPreferences;
  final ValueChanged<WallpaperPreferences> commitPreferences;
  final Listenable? listenable;
  final WallpaperPreferences Function()? readPreferences;
}

class ProfilePageView extends StatelessWidget {
  const ProfilePageView({
    required this.page,
    required this.onAuthenticate,
    required this.onLogout,
    required this.onOpenComic,
    required this.onOpenHistory,
    required this.onOpenCollections,
    required this.onOpenHistoryPage,
    required this.onOpenCachedComicPage,
    required this.onOpenBlockedPage,
    this.collectionSort = AppConfig.defaultProfileCollectionSort,
    this.onCollectionSortChanged,
    this.updatedCollectionHrefs = const <String>{},
    this.onOpenUpdatedComic,
    this.onOpenCollectionsPage,
    this.onOpenHistoryPageNumber,
    this.onOpenBlockedPageNumber,
    this.onOpenCachedComic,
    this.onDeleteCachedComic,
    this.onDeleteHistory,
    this.onRemoveBlocked,
    this.isLoading = false,
    this.isCachedComicsLoading = false,
    this.versionLabel = '--',
    this.isCheckingForUpdates = false,
    this.onCheckForUpdates,
    this.onOpenProjectRepository,
    this.hostManager,
    this.isRefreshingHosts = false,
    this.onRefreshHosts,
    this.onUseAutomaticHostSelection,
    this.onSelectHost,
    this.onAddHost,
    this.onDeleteHost,
    this.networkPreferences = const NetworkPreferences(),
    this.onNetworkPreferencesChanged,
    this.themePreference = AppThemePreference.system,
    this.onThemePreferenceChanged,
    this.wallpaperPreferences = const WallpaperPreferences(),
    this.wallpaperActions,
    this.chineseConversionMode = ChineseConversionMode.disabled,
    this.onChineseConversionModeChanged,
    this.afterContinueReading,
    this.cachedMetadata,
    this.cachedComicCards = const <ComicCardData>[],
    this.activeSubview = ProfileSubview.root,
    super.key,
  });

  final ProfilePageData page;
  final VoidCallback onAuthenticate;
  final VoidCallback onLogout;
  final ValueChanged<String> onOpenComic;
  final ValueChanged<ProfileHistoryItem> onOpenHistory;
  final ProfileCollectionSort collectionSort;
  final ValueChanged<ProfileCollectionSort>? onCollectionSortChanged;
  final VoidCallback onOpenCollections;
  final VoidCallback onOpenHistoryPage;
  final VoidCallback onOpenCachedComicPage;
  final VoidCallback onOpenBlockedPage;
  final Set<String> updatedCollectionHrefs;
  final ValueChanged<String>? onOpenUpdatedComic;
  final ValueChanged<int>? onOpenCollectionsPage;
  final ValueChanged<int>? onOpenHistoryPageNumber;
  final ValueChanged<int>? onOpenBlockedPageNumber;
  final ValueChanged<String>? onOpenCachedComic;
  final ValueChanged<String>? onDeleteCachedComic;
  final ValueChanged<String>? onDeleteHistory;
  final ValueChanged<BlockedContentItem>? onRemoveBlocked;
  final bool isLoading;
  final bool isCachedComicsLoading;
  final String versionLabel;
  final bool isCheckingForUpdates;
  final VoidCallback? onCheckForUpdates;
  final VoidCallback? onOpenProjectRepository;
  final HostManager? hostManager;
  final bool isRefreshingHosts;
  final FutureOr<void> Function()? onRefreshHosts;
  final FutureOr<void> Function()? onUseAutomaticHostSelection;
  final FutureOr<void> Function(String value)? onSelectHost;
  final FutureOr<String> Function(String value)? onAddHost;
  final FutureOr<void> Function(String value)? onDeleteHost;
  final NetworkPreferences networkPreferences;
  final FutureOr<void> Function(NetworkPreferences next)?
  onNetworkPreferencesChanged;
  final AppThemePreference themePreference;
  final ValueChanged<AppThemePreference>? onThemePreferenceChanged;
  final WallpaperPreferences wallpaperPreferences;
  final WallpaperEditingActions? wallpaperActions;
  final ChineseConversionMode chineseConversionMode;
  final ValueChanged<ChineseConversionMode>? onChineseConversionModeChanged;
  final Widget? afterContinueReading;
  final Iterable<ComicCardData> cachedComicCards;
  final ({bool hasSubtitle, bool hasSecondary})? cachedMetadata;
  final ProfileSubview activeSubview;
  static const double _libraryPreviewWidth = 100;

  @override
  Widget build(BuildContext context) {
    late final collectionCards = page.collections.map(_collectionCardData);
    late final historyCards = page.history.map(_historyCardData);
    final int collectionsTotal = page.collectionsTotal > 0
        ? page.collectionsTotal
        : page.collections.length;
    final int historyTotal = page.historyTotal > 0
        ? page.historyTotal
        : page.history.length;
    final ValueChanged<String>? localHistoryDelete = page.isLoggedIn
        ? null
        : onDeleteHistory;
    late final TextScaler textScaler = MediaQuery.textScalerOf(context);
    late final double libraryPreviewWidth =
        textScaler.scale(_libraryPreviewWidth) +
        ComicCardInk.contentPadding * 2;
    late final double libraryPreviewHeight = _LibraryCard.previewHeightFor(
      textScaler: textScaler,
      width: libraryPreviewWidth,
    );

    if (activeSubview == ProfileSubview.cached) {
      return _buildComicCollectionSection(
        items: cachedComicCards,
        metadata: cachedMetadata,
        emptyMessage: '还没有缓存的漫画。',
        onTap: onOpenCachedComic ?? onOpenComic,
        onLongPress: onDeleteCachedComic,
        longPressLabel: '删除本地缓存',
        isLoading:
            isLoading || (isCachedComicsLoading && cachedComicCards.isEmpty),
      );
    }

    if (activeSubview == ProfileSubview.blocked) {
      return SliverToBoxAdapter(child: _buildBlockedSection(context));
    }

    switch (activeSubview) {
      case ProfileSubview.collections:
        return _buildComicCollectionSection(
          title: '我的收藏',
          action: _collectionSortMenu(),
          items: collectionCards,
          emptyMessage: '还没有收藏的漫画。',
          onTap: _openCollection,
          isLoading: isLoading,
          pager: page.collectionsPager,
          onOpenPage: onOpenCollectionsPage,
        );
      case ProfileSubview.history:
        return _buildComicCollectionSection(
          items: historyCards,
          emptyMessage: '还没有浏览历史。',
          onTap: onOpenComic,
          onLongPress: localHistoryDelete,
          longPressLabel: '删除浏览记录',
          isLoading: isLoading,
          pager: page.historyPager,
          onOpenPage: onOpenHistoryPageNumber,
        );
      case ProfileSubview.root:
      case ProfileSubview.cached:
      case ProfileSubview.blocked:
        break;
    }

    final account = page.isLoggedIn
        ? _buildUserCard(context, page.user)
        : _buildLoggedOutCard();
    final library = <Widget>[];
    final recent = page.continueReading;
    final chapterUri = recent == null
        ? null
        : Uri.tryParse(recent.chapterHref.trim());
    if (recent != null &&
        chapterUri != null &&
        isReaderChapterUri(chapterUri)) {
      library.add(
        AppSurfaceCard(
          child: _HistoryTile(item: recent, onTap: () => onOpenHistory(recent)),
        ),
      );
    }

    if (page.collections.isNotEmpty) {
      library.add(
        AppSurfaceCard(
          title: '我的收藏',
          action: _SectionHeaderAction(
            metaText: '$collectionsTotal 部漫画',
            semanticLabel: '查看全部收藏',
            onTap: onOpenCollections,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                height: libraryPreviewHeight,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: page.collections.length,
                  itemBuilder: (BuildContext context, int index) {
                    final ComicCardData item = _collectionCardData(
                      page.collections[index],
                    );
                    return SizedBox(
                      width: libraryPreviewWidth,
                      child: _LibraryCard(
                        item: item,
                        onTap: () => _openCollection(item.href),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (cachedComicCards.isNotEmpty) {
      library.add(
        AppSurfaceCard(
          title: '已缓存漫画',
          action: _SectionHeaderAction(
            metaText: '${cachedComicCards.length} 部漫画',
            semanticLabel: '查看全部缓存',
            onTap: onOpenCachedComicPage,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                height: libraryPreviewHeight,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: cachedComicCards.length,
                  itemBuilder: (BuildContext context, int index) {
                    final ComicCardData item = cachedComicCards.elementAt(
                      index,
                    );
                    return SizedBox(
                      width: libraryPreviewWidth,
                      child: _LibraryCard(
                        item: item,
                        onTap: () =>
                            (onOpenCachedComic ?? onOpenComic)(item.href),
                        onLongPress: onDeleteCachedComic == null
                            ? null
                            : () => onDeleteCachedComic!(item.href),
                        longPressLabel: '删除本地缓存',
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (page.history.isNotEmpty) {
      library.add(
        AppSurfaceCard(
          title: '浏览历史',
          action: _SectionHeaderAction(
            metaText: '$historyTotal 条记录',
            semanticLabel: '查看全部历史',
            onTap: onOpenHistoryPage,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                height: libraryPreviewHeight,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: page.history.length,
                  itemBuilder: (BuildContext context, int index) {
                    final ComicCardData item = _historyCardData(
                      page.history[index],
                    );
                    return SizedBox(
                      width: libraryPreviewWidth,
                      child: _LibraryCard(
                        item: item,
                        onTap: () => onOpenComic(item.href),
                        onLongPress: localHistoryDelete == null
                            ? null
                            : () => localHistoryDelete(item.href),
                        longPressLabel: '删除浏览记录',
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (afterContinueReading != null) library.add(afterContinueReading!);

    final settings = _SettingsCard(
      themePreference: themePreference,
      onThemePreferenceChanged: onThemePreferenceChanged,
      wallpaper: wallpaperPreferences,
      wallpaperActions: wallpaperActions,
      chineseConversionMode: chineseConversionMode,
      onChineseConversionModeChanged: onChineseConversionModeChanged,
      hostEntry: hostManager != null
          ? _HostSettingsEntryRow(
              manager: hostManager!,
              isRefreshing: isRefreshingHosts,
              onRefresh: onRefreshHosts,
              onUseAutomaticSelection: onUseAutomaticHostSelection,
              onSelectHost: onSelectHost,
              onAddHost: onAddHost,
              onDeleteHost: onDeleteHost,
            )
          : null,
      networkEntry: onNetworkPreferencesChanged != null
          ? _NetworkSettingsEntryRow(
              preferences: networkPreferences,
              onChanged: onNetworkPreferencesChanged!,
              hostManager: hostManager,
            )
          : null,
      versionLabel: versionLabel,
      isCheckingForUpdates: isCheckingForUpdates,
      onCheckForUpdates: onCheckForUpdates,
      onOpenProjectRepository: onOpenProjectRepository,
      onOpenBlockedPage: onOpenBlockedPage,
    );

    if (usesDesktopWindowShell(context)) {
      return SliverToBoxAdapter(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 360,
              child: Column(spacing: 18, children: [account, settings]),
            ),
            const SizedBox(width: 18),
            Expanded(child: Column(spacing: 18, children: library)),
          ],
        ),
      );
    }
    final Widget content = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: usesAndroidTabletLayout(context) ? 840 : double.infinity,
        ),
        child: Column(spacing: 18, children: [account, ...library, settings]),
      ),
    );
    return SliverToBoxAdapter(child: content);
  }

  Widget _buildBlockedSection(BuildContext context) {
    if (isLoading) {
      return const AppSurfaceCard(child: _ProfileListLoader());
    }
    final List<BlockedContentItem> comics = page.blockedItems
        .where(
          (BlockedContentItem item) => item.type == BlockedContentType.comic,
        )
        .toList(growable: false);
    final List<BlockedContentItem> authors = page.blockedItems
        .where(
          (BlockedContentItem item) => item.type == BlockedContentType.author,
        )
        .toList(growable: false);
    if (comics.isEmpty && authors.isEmpty) {
      return const AppSurfaceCard(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Center(child: Text('还没有屏蔽内容。')),
        ),
      );
    }
    return Column(
      children: <Widget>[
        if (comics.isNotEmpty) _buildBlockedGroup(context, '漫画', comics),
        if (comics.isNotEmpty && authors.isNotEmpty) const SizedBox(height: 16),
        if (authors.isNotEmpty) _buildBlockedGroup(context, '作者', authors),
        if (_shouldShowPager(page.blockedPager)) ...<Widget>[
          const SizedBox(height: 16),
          _ProfilePagerBar(
            pager: page.blockedPager,
            onOpenPage: onOpenBlockedPageNumber,
          ),
        ],
      ],
    );
  }

  Widget _buildBlockedGroup(
    BuildContext context,
    String title,
    List<BlockedContentItem> items,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return AppSurfaceCard(
      title: title,
      child: Column(
        children: <Widget>[
          for (int index = 0; index < items.length; index += 1) ...<Widget>[
            if (index > 0)
              Divider(height: 1, color: colorScheme.outlineVariant),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                items[index].label.isEmpty
                    ? items[index].key
                    : items[index].label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: '解除屏蔽',
                onPressed: onRemoveBlocked == null
                    ? null
                    : () => onRemoveBlocked!(items[index]),
                icon: const Icon(Icons.remove_circle_outline_rounded),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _openCollection(String href) {
    final open = updatedCollectionHrefs.contains(href)
        ? onOpenUpdatedComic ?? onOpenComic
        : onOpenComic;
    open(href);
  }

  ComicCardData _collectionCardData(ProfileLibraryItem item) {
    return ComicCardData(
      title: item.title,
      subtitle: item.subtitle,
      secondaryText: item.secondaryText,
      badge: updatedCollectionHrefs.contains(item.href) ? '更新' : '',
      coverUrl: item.coverUrl,
      href: item.href,
    );
  }

  ComicCardData _historyCardData(ProfileHistoryItem item) {
    final String chapterLabel = item.chapterLabel.trim();
    return ComicCardData(
      title: item.title,
      // 缺话数时也占住这一行，否则封面会被撑高、整列文字错位。
      subtitle: chapterLabel.isEmpty ? '未阅读' : chapterLabel,
      secondaryText: item.visitedAt,
      coverUrl: item.coverUrl,
      href: item.comicHref,
    );
  }

  Widget _collectionSortMenu() {
    final labels = {
      ProfileCollectionSort.latestUpdate: '最近更新',
      ProfileCollectionSort.readingTime: '阅读时间',
      if (!page.isLoggedIn) ProfileCollectionSort.alphabetical: 'A-Z',
    };
    return PopupMenuButton<ProfileCollectionSort>(
      tooltip: '排序方式',
      position: PopupMenuPosition.under,
      enabled: !isLoading && onCollectionSortChanged != null,
      initialValue: collectionSort,
      onSelected: (value) {
        if (value != collectionSort) onCollectionSortChanged!(value);
      },
      itemBuilder: (context) => [
        for (final entry in labels.entries)
          PopupMenuItem(value: entry.key, child: Text(entry.value)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(labels[collectionSort]!),
            const Icon(Icons.arrow_drop_down_rounded),
          ],
        ),
      ),
    );
  }

  Widget _buildComicCollectionSection({
    String? title,
    Widget? action,
    required Iterable<ComicCardData> items,
    ({bool hasSubtitle, bool hasSecondary})? metadata,
    required String emptyMessage,
    required ValueChanged<String> onTap,
    required bool isLoading,
    ValueChanged<String>? onLongPress,
    String? longPressLabel,
    PagerData pager = const PagerData(),
    ValueChanged<int>? onOpenPage,
  }) {
    return SliverMainAxisGroup(
      slivers: [
        AppSliverSurface(
          title: title,
          action: action,
          sliver: isLoading
              ? const SliverToBoxAdapter(child: _ProfileListLoader())
              : ComicSliverGrid(
                  items: items,
                  metadata: metadata,
                  onTap: onTap,
                  longPressLabel: longPressLabel,
                  onLongPress: onLongPress == null
                      ? null
                      : (item) => onLongPress(item.href),
                  emptyMessage: emptyMessage,
                ),
        ),
        if (!isLoading && _shouldShowPager(pager))
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: _ProfilePagerBar(pager: pager, onOpenPage: onOpenPage),
            ),
          ),
      ],
    );
  }

  bool _shouldShowPager(PagerData pager) {
    final int? totalPages = pager.totalPageCount;
    return pager.hasPrev ||
        pager.hasNext ||
        (totalPages != null && totalPages > 1);
  }

  Widget _buildLoggedOutCard() {
    final String message = page.message.trim();
    final bool showMessage =
        message.isNotEmpty &&
        message != '登录后可查看收藏与历史。' &&
        message != '登录后可查看收藏、历史和继续阅读。' &&
        message != '登录后可发表评论并查看账号信息。';

    return AppSurfaceCard(
      child: Column(
        children: <Widget>[
          const Icon(Icons.person_outline_rounded, size: 48),
          if (showMessage) ...<Widget>[
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(height: 1.6),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.icon(
                  onPressed: onAuthenticate,
                  icon: const Icon(Icons.login_rounded),
                  label: const Text('登录 / 注册'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildUserCard(BuildContext context, ProfileUserData? user) {
    final String displayName = (user?.displayName ?? '').trim().isNotEmpty
        ? user!.displayName
        : '已登录';
    return AppSurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  displayName,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton.filledTonal(
                onPressed: onLogout,
                icon: const Icon(Icons.logout_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProfileListLoader extends StatelessWidget {
  const _ProfileListLoader();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 260,
      child: Center(child: CircularProgressIndicator()),
    );
  }
}

class _ProfilePagerBar extends StatelessWidget {
  const _ProfilePagerBar({required this.pager, this.onOpenPage});

  final PagerData pager;
  final ValueChanged<int>? onOpenPage;

  @override
  Widget build(BuildContext context) {
    final int currentPage = pager.currentPageNumber ?? 1;
    final int totalPages = pager.totalPageCount ?? 1;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: FilledButton.tonal(
              onPressed: pager.hasPrev && onOpenPage != null
                  ? () => onOpenPage!(currentPage - 1)
                  : null,
              child: const Text('上一页'),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '$currentPage / $totalPages',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (pager.totalLabel.isNotEmpty)
                  Text(
                    pager.totalLabel,
                    style: TextStyle(
                      color: colorScheme.onSurface.withValues(alpha: 0.68),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: FilledButton(
              onPressed: pager.hasNext && onOpenPage != null
                  ? () => onOpenPage!(currentPage + 1)
                  : null,
              child: const Text('下一页'),
            ),
          ),
        ],
      ),
    );
  }
}
