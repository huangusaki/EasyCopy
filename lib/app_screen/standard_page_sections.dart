part of '../app_screen.dart';

extension _AppScreenPageSections on _AppScreenState {
  Widget _buildHeaderCard(
    BuildContext context, {
    required String title,
    required bool showBackButton,
    required bool showSearchBar,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return AppSurfaceCard(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (showBackButton)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: IconButton.filledTonal(
                    onPressed: _handleBackNavigation,
                    style: IconButton.styleFrom(
                      backgroundColor: colorScheme.surfaceContainerLow,
                      foregroundColor: colorScheme.onSurface,
                    ),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                ),
              Expanded(
                child: Text(
                  ChineseConverter.instance.convert(title),
                  style: TextStyle(
                    fontSize: 22,
                    height: 1.1,
                    fontWeight: FontWeight.w700,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              IconButton.filledTonal(
                onPressed: _retryCurrentPage,
                style: IconButton.styleFrom(
                  backgroundColor: colorScheme.surfaceContainerLow,
                  foregroundColor: colorScheme.primary,
                ),
                icon: _isLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          if (showSearchBar) ...<Widget>[
            const SizedBox(height: 14),
            _buildSearchField(context),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildLoadingSections(BuildContext context) {
    return <Widget>[
      SliverFillRemaining(
        // 避免 LayoutBuilder intrinsic 计算。
        hasScrollBody: true,
        child: _routes.isDetailRoute
            ? const PageSkeleton.detail()
            : const PageSkeleton.grid(),
      ),
    ];
  }

  List<Widget> _buildErrorSections(String reason) {
    final offline = _reachability.isOffline && _currentPageUsesSite;
    return <Widget>[
      _hPaddedBox(
        AppSurfaceCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: <Widget>[
              Text(
                offline ? _offlinePageMessage : reason,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: <Widget>[
                  Expanded(
                    child: FilledButton.tonal(
                      onPressed: offline
                          ? () => _openProfileSubview(ProfileSubview.cached)
                          : _loadHome,
                      child: Text(offline ? '已缓存漫画' : '回到首页'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _retryCurrentPage,
                      child: Text(offline ? '重新连接' : '重试'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ];
  }

  Widget _buildInlineLoader() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: const LinearProgressIndicator(minHeight: 6),
      ),
    );
  }

  String _rankListContentKey(RankPageData page) {
    return <String>[
      AppConfig.routeKeyForUri(Uri.parse(page.uri)),
      '${page.items.length}',
      page.items.isEmpty ? '' : page.items.first.href,
      page.items.isEmpty ? '' : page.items.last.href,
    ].join('::');
  }

  void _showComicQuickPreview(ComicCardData item) {
    unawaited(
      showComicQuickPreview(
        context,
        item: item,
        onOpenDetail: () => _navigateToHref(item.href),
        onBlockComic: () {
          unawaited(_blockComic(item));
        },
        onBlockAuthor: (LinkAction author) {
          unawaited(_blockAuthor(author));
        },
      ),
    );
  }

  Future<void> _blockComic(ComicCardData item) async {
    await _services.blockedContentStore.blockComic(
      href: item.href,
      title: item.title,
    );
    if (mounted) {
      _showNotice('已屏蔽漫画');
    }
  }

  Future<void> _blockAuthor(LinkAction author) async {
    await _services.blockedContentStore.blockAuthor(
      label: author.label,
      href: author.href,
    );
    if (mounted) {
      _showNotice('已屏蔽作者');
    }
  }

  List<Widget> _buildHomeSections(HomePageData page) {
    final List<Widget> sections = <Widget>[];

    for (final ComicSectionData section in page.sections) {
      sections.add(
        _hPaddedBox(
          SectionHeader(
            title: section.title,
            actionLabel: section.href.isNotEmpty ? '更多' : null,
            onActionTap: section.href.isNotEmpty
                ? () {
                    unawaited(_openHomeSectionHref(section.href));
                  }
                : null,
          ),
        ),
      );
      sections.add(
        _hPaddedSliver(
          ComicSliverGrid(
            items: section.items,
            onTap: _navigateToHref,
            onLongPress: _showComicQuickPreview,
          ),
        ),
      );
      sections.add(_hPaddedBox(const SizedBox(height: 22)));
    }

    return sections;
  }

  Future<void> _openHomeSectionHref(String href) async {
    if (href.trim().isEmpty) {
      return;
    }
    final Uri targetUri = AppConfig.resolveNavigationUri(
      href,
      currentUri: _currentUri,
    );
    await _loadUri(
      targetUri,
      sourceTabIndex: _nav.selectedIndex,
      targetTabIndexOverride: _nav.selectedIndex,
      historyMode: NavigationIntent.push,
    );
  }

  List<Widget> _buildDiscoverSections(DiscoverPageData page) {
    final List<Widget> sections = <Widget>[];

    if (page.filters.isNotEmpty) {
      final FilterGroupData primaryGroup = page.filters.first;
      final List<LinkAction> themeOptions = primaryGroup.options
          .where((LinkAction option) => !isDiscoverMoreCategoryOption(option))
          .toList(growable: false);
      final List<FilterGroupData> secondaryGroups = page.filters
          .skip(1)
          .toList(growable: false);

      sections.add(
        _hPaddedBox(
          ValueListenableBuilder<bool>(
            valueListenable: _ui.discoverFilterExpandedNotifier,
            builder: (BuildContext context, bool expanded, Widget? _) {
              final List<LinkAction> visibleThemeOptions = _routes
                  .visibleDiscoverThemeOptions(themeOptions);
              return AppSurfaceCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    FilterGroup(
                      group: FilterGroupData(
                        label: primaryGroup.label,
                        options: visibleThemeOptions,
                      ),
                      onTap: (String href) =>
                          _navigateDiscoverFilter(href, group: primaryGroup),
                      actionLabel: themeOptions.length > 16
                          ? (expanded ? '收起' : '全部')
                          : null,
                      actionExpanded: expanded,
                      onActionTap: themeOptions.length > 16
                          ? () {
                              _ui.discoverFilterExpandedNotifier.value =
                                  !expanded;
                            }
                          : null,
                    ),
                    if (secondaryGroups.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 18),
                      Container(
                        height: 1,
                        color: Theme.of(context).dividerColor,
                      ),
                      const SizedBox(height: 18),
                      for (final FilterGroupData group in secondaryGroups)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: FilterGroup(
                            group: group,
                            onTap: (String href) =>
                                _navigateDiscoverFilter(href, group: group),
                          ),
                        ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      );
      sections.add(_hPaddedBox(const SizedBox(height: 18)));
    }

    sections.add(
      SliverToBoxAdapter(
        child: SizedBox(key: _discoverListAnchorKey(page), height: 1),
      ),
    );

    sections.add(
      DiscoverResultsSliver(
        resultKey: AppConfig.routeKeyForUri(Uri.parse(page.uri)),
        isLoading: _isLoading,
        errorMessage: _errorMessage,
        onRetry: () => unawaited(_retryCurrentPage()),
        sliver: SliverMainAxisGroup(slivers: _buildDiscoverResults(page)),
      ),
    );
    return sections;
  }

  List<Widget> _buildDiscoverResults(DiscoverPageData page) {
    final List<Widget> sections = <Widget>[];
    final bool hasPager =
        page.pager.hasPrev ||
        page.pager.hasNext ||
        page.pager.currentLabel.isNotEmpty ||
        page.pager.totalLabel.isNotEmpty;

    if (page.items.isEmpty) {
      sections.add(
        _hPaddedBox(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(child: Text('暂时没有可展示的内容。')),
          ),
        ),
      );
    } else {
      sections.add(
        _hPaddedSliver(
          ComicSliverGrid(
            items: page.items,
            onTap: _navigateToHref,
            onLongPress: _showComicQuickPreview,
            animateItems: false,
          ),
        ),
      );
    }

    if (hasPager) {
      sections.add(_hPaddedBox(const SizedBox(height: 18)));
      sections.add(
        _hPaddedBox(
          PagerCard(
            pager: page.pager,
            onPrev: page.pager.hasPrev
                ? () {
                    unawaited(_openDiscoverPagerHref(page.pager.prevHref));
                  }
                : null,
            onNext: page.pager.hasNext
                ? () {
                    unawaited(_openDiscoverPagerHref(page.pager.nextHref));
                  }
                : null,
            onJumpToPage: (int targetPage) {
              unawaited(_jumpDiscoverToPage(page, targetPage));
            },
          ),
        ),
      );
    }

    return sections;
  }

  List<Widget> _buildRankSections(RankPageData page) {
    final List<Widget> sections = <Widget>[];

    if (page.categories.isNotEmpty || page.periods.isNotEmpty) {
      sections.add(
        _hPaddedBox(
          AppSurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (page.categories.isNotEmpty)
                  RankFilterGroup(
                    items: page.categories,
                    onTap: _navigateRankFilter,
                  ),
                if (page.categories.isNotEmpty && page.periods.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Builder(
                      builder: (BuildContext context) {
                        return Container(
                          height: 1,
                          color: Theme.of(context).dividerColor,
                        );
                      },
                    ),
                  ),
                if (page.periods.isNotEmpty)
                  RankFilterGroup(
                    items: page.periods,
                    onTap: _navigateRankFilter,
                  ),
              ],
            ),
          ),
        ),
      );
      sections.add(_hPaddedBox(const SizedBox(height: 18)));
    }

    sections.add(
      _hPaddedBox(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const SectionHeader(title: '榜单列表'),
            if (_isLoading) _buildInlineLoader(),
          ],
        ),
      ),
    );
    final desktop = usesDesktopWindowShell(context);
    final windows = Theme.of(context).platform == TargetPlatform.windows;
    final columns = desktop ? 2 : 1;
    Widget entry(RankEntryData item) => RankRow(
      item: item,
      onTap: () => _navigateToHref(item.href),
      onPreview: windows
          ? () => _showComicQuickPreview(
              ComicCardData(
                title: item.title,
                coverUrl: item.coverUrl,
                href: item.href,
                subtitle: item.authors,
                secondaryText: item.heat,
              ),
            )
          : null,
    );
    if (page.items.isNotEmpty) {
      sections.add(
        _hPaddedSliver(
          AppSliverSurface(
            padding: const EdgeInsets.all(8),
            sliver: SliverList.separated(
              key: ValueKey(_rankListContentKey(page)),
              itemCount: (page.items.length / columns).ceil(),
              addAutomaticKeepAlives: false,
              separatorBuilder: (_, _) =>
                  const Divider(height: 1, indent: 8, endIndent: 8),
              itemBuilder: (context, row) {
                final index = row * columns;
                final first = page.items[index];
                return StaggerIn(
                  key: ValueKey(first.href),
                  index: row,
                  enabled: usesWideLayout(context),
                  child: desktop
                      ? Row(
                          spacing: 20,
                          children: [
                            Expanded(child: entry(first)),
                            if (index + 1 < page.items.length)
                              Expanded(child: entry(page.items[index + 1]))
                            else
                              const Spacer(),
                          ],
                        )
                      : entry(first),
                );
              },
            ),
          ),
        ),
      );
    }

    return sections;
  }

  List<Widget> _buildDetailSections(DetailPageData page) {
    final bool local = isLocalComic(page.uri);
    final Set<String> downloadedChapterKeys = _downloadedChapterKeys(page);
    final Set<String> visitedChapterKeys = _chapterKeys.visitedKeys(page);
    final String lastReadChapterPathKey = _chapterKeys.lastReadKey(page);
    final List<DetailChapterTabData> chapterTabs = _detailChapters.tabs(page);
    final DetailChapterTabData? activeChapterTab = _detailChapters.activeTab(
      chapterTabs,
    );
    final List<ChapterData> visibleChapters = _detailChapters.visibleChapters(
      page,
      activeChapterTab,
    );
    final hero = SliverToBoxAdapter(
      child: DetailHeroCard(
        page: page,
        onReadNow: page.startReadingHref.isNotEmpty
            ? () => _openDetailChapter(page, page.startReadingHref)
            : null,
        onDownload: local ? null : () => _showDetailDownloadPicker(page),
        onToggleCollection: local || page.comicId.trim().isEmpty
            ? null
            : () => unawaited(_toggleDetailCollection(page)),
        isCollectionBusy: _shell.busyActions.contains(ShellAction.collection),
        onTagTap: _searchActions.submitFromCurrentStack,
        onAuthorTap: _navigateToHref,
      ),
    );
    final catalog = AppSliverSurface(
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: chapterTabs.isEmpty
                ? const Text('章节还在整理中，向下刷新可重试。')
                : DetailChapterToolbar(
                    tabs: chapterTabs,
                    selectedKey: activeChapterTab?.key,
                    isAscending: _detailChapters.sortAscending,
                    onSelectTab: _detailChapters.selectTab,
                    onToggleSort: visibleChapters.length > 1
                        ? _detailChapters.toggleSortOrder
                        : null,
                  ),
          ),
          if (chapterTabs.isNotEmpty)
            const SliverToBoxAdapter(child: SizedBox(height: 14)),
          if (chapterTabs.isNotEmpty && visibleChapters.isEmpty)
            const SliverToBoxAdapter(child: Text('这个分组暂时没有章节。')),
          if (visibleChapters.isNotEmpty)
            TweenAnimationBuilder<double>(
              key: ValueKey(
                _detailChapters.contentKey(
                  page,
                  activeChapterTab,
                  visibleChapters,
                ),
              ),
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              tween: Tween(begin: 0, end: 1),
              builder: (context, opacity, child) =>
                  SliverOpacity(opacity: opacity, sliver: child),
              child: ChapterGrid(
                chapters: visibleChapters,
                onTap: (href) => _openDetailChapter(page, href),
                downloadedChapterPathKeys: downloadedChapterKeys,
                visitedChapterPathKeys: visitedChapterKeys,
                lastReadChapterPathKey: lastReadChapterPathKey,
                onLayout: (constraints, delegate) =>
                    _detailChapters.scheduleAutoPosition(
                      page,
                      visibleChapters,
                      lastReadChapterPathKey,
                      constraints,
                      delegate,
                      _ui.standardScrollController,
                    ),
              ),
            ),
        ],
      ),
    );
    if (usesDesktopWindowShell(context)) {
      return [
        _hPaddedSliver(
          SliverCrossAxisGroup(
            slivers: [
              SliverConstrainedCrossAxis(maxExtent: 360, sliver: hero),
              SliverPadding(
                padding: const EdgeInsets.only(left: 18),
                sliver: catalog,
              ),
            ],
          ),
        ),
      ];
    }
    return [
      _hPaddedSliver(hero),
      const SliverToBoxAdapter(child: SizedBox(height: 18)),
      _hPaddedSliver(catalog),
    ];
  }
}
