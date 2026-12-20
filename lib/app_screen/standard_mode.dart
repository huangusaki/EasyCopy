part of '../app_screen.dart';

extension _AppScreenStandardMode on _AppScreenState {
  Widget _buildStandardMode(BuildContext context) {
    final Widget shell = usesDesktopWindowShell(context)
        ? _buildDesktopStandardMode(context)
        : _buildMobileStandardMode(context);
    if (!PlatformCapabilities.isDesktop) {
      return shell;
    }
    return DesktopShortcuts(
      shortcuts: _preferencesController.shortcutPreferences,
      onSelectTab: (int index) => unawaited(_onItemTapped(index)),
      onStepTab: (int step) => _stepPrimaryTab(step, cycle: true),
      onRefresh: () {
        if (!_isLoading || _shell.silentRetry.isTimerActive) {
          unawaited(_retryCurrentPage());
        }
      },
      onBack: () => unawaited(_handleBackNavigation()),
      onFocusSearch: _ui.desktopSearchFocusNode.requestFocus,
      child: shell,
    );
  }

  Widget _buildMobileStandardMode(BuildContext context) {
    return Scaffold(
      key: const ValueKey<String>('standard-scaffold'),
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: _showIosBack
          ? AppBar(
              leading: BackButton(onPressed: _handleBackNavigation),
              title: _shouldShowDiscoverSearchChrome
                  ? _buildSearchField(context)
                  : Text(
                      ChineseConverter.instance.convert(
                        _routes.isDetailRoute ? '漫画详情' : _routes.pageTitle,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              actions: <Widget>[
                if (!_shouldShowDiscoverSearchChrome &&
                    _routes.shouldShowHeaderCard)
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _retryCurrentPage,
                    icon: _isLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded),
                  ),
              ],
            )
          : null,
      extendBody: true,
      bottomNavigationBar: MobileFloatingNavBar(
        selectedIndex: _nav.selectedIndex,
        destinations: appDestinations,
        onDestinationSelected: (int index) => unawaited(_onItemTapped(index)),
        visibleListenable: _ui.bottomBarVisibleNotifier,
      ),
      body: SafeArea(bottom: false, child: _buildStandardBody(context)),
    );
  }

  Widget _buildDesktopStandardMode(BuildContext context) {
    final bool wallpaperActive =
        _preferencesController.preferences.wallpaperPreferences.isActive;
    return AmbientBackdrop(
      enabled: !wallpaperActive,
      child: Scaffold(
        key: const ValueKey<String>('standard-scaffold'),
        backgroundColor: Colors.transparent,
        body: Column(
          children: <Widget>[
            DesktopTitleBar(
              shortcuts: _preferencesController.shortcutPreferences,
              showBackButton: _routes.shouldShowBackButton,
              onBack: () => unawaited(_handleBackNavigation()),
              isLoading: _isLoading,
              onRefresh: () => unawaited(_retryCurrentPage()),
              onOpenShortcuts: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => KeyboardShortcutsPage(
                    preferencesController: _preferencesController,
                  ),
                ),
              ),
              searchField: DesktopSearchField(
                controller: _searchActions.textController,
                focusNode: _ui.desktopSearchFocusNode,
                history: _searchActions.entries,
                onSubmit: _searchActions.submitVisible,
                onRemoveHistoryEntry: (String term) =>
                    unawaited(_searchActions.removeHistoryEntry(term)),
                onClearHistory: () =>
                    unawaited(_searchActions.confirmClearHistory(context)),
              ),
            ),
            Expanded(
              child: Stack(
                children: <Widget>[
                  Positioned.fill(child: _buildStandardBody(context)),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Center(
                      child: DesktopDock(
                        selectedIndex: _nav.selectedIndex,
                        destinations: appDestinations,
                        onDestinationSelected: (int index) =>
                            unawaited(_onItemTapped(index)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 只响应真实拖动，忽略程序式滚动恢复。
  void _updateBottomBarVisibility(ScrollNotification notification) {
    if (PlatformCapabilities.isDesktop || notification.depth != 0) {
      return;
    }
    if (notification is ScrollUpdateNotification) {
      final double? delta = notification.scrollDelta;
      if (notification.dragDetails == null || delta == null || delta == 0) {
        return;
      }
      if (notification.metrics.pixels <= 48) {
        _ui.bottomBarScrollAccumulator = 0;
        _ui.bottomBarVisibleNotifier.value = true;
        return;
      }
      if (delta.sign != _ui.bottomBarScrollAccumulator.sign) {
        _ui.bottomBarScrollAccumulator = 0;
      }
      _ui.bottomBarScrollAccumulator += delta;
      if (_ui.bottomBarScrollAccumulator > 24) {
        _ui.bottomBarScrollAccumulator = 0;
        _ui.bottomBarVisibleNotifier.value = false;
      } else if (_ui.bottomBarScrollAccumulator < -24) {
        _ui.bottomBarScrollAccumulator = 0;
        _ui.bottomBarVisibleNotifier.value = true;
      }
      return;
    }
    if (notification is ScrollEndNotification) {
      _ui.bottomBarScrollAccumulator = 0;
    }
  }

  Widget _buildStandardBody(BuildContext context) {
    final List<Widget> slivers = _buildStandardBodySlivers(context);

    return ContentSwitchTransition(
      contentKey: standardPageTransitionKey(
        uri: _currentUri,
        tabIndex: _nav.selectedIndex,
        routeDepth: _tabSessionStore.depth(_nav.selectedIndex),
      ),
      tabIndex: _nav.selectedIndex,
      routeDepth: _tabSessionStore.depth(_nav.selectedIndex),
      // 手势放在截图边界内，切页时旧页面从手指拖到的位置继续滑出。
      child: TabSwitchGestures(
        onStep: _stepPrimaryTab,
        canStep: (int step) {
          final int index = _nav.selectedIndex + step;
          return index >= 0 && index < appDestinations.length;
        },
        child: RefreshIndicator(
          onRefresh: () {
            if (!PlatformCapabilities.isDesktop) {
              unawaited(HapticFeedback.mediumImpact());
            }
            return _retryCurrentPage();
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: (ScrollNotification notification) {
              _updateBottomBarVisibility(notification);
              return _scrollState.handleScrollNotification(
                notification,
                onUserInteraction: _noteViewportInteraction,
              );
            },
            child: CustomScrollView(
              // 每个 Tab 独立的滚动存储：新 Tab 首帧直接按自己的位置布局，
              // 而不是先在旧 Tab 的偏移上整页构建一次、下一帧再跳转。
              key: PageStorageKey<String>('standard-tab-${_nav.selectedIndex}'),
              controller: _ui.standardScrollController,
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              slivers: slivers,
            ),
          ),
        ),
      ),
    );
  }

  Widget _hPaddedBox(Widget child) =>
      _hPaddedSliver(SliverToBoxAdapter(child: child));

  Widget _hPaddedSliver(Widget sliver) =>
      SliverPadding(padding: standardContentPadding(context), sliver: sliver);

  List<Widget> _buildStandardBodySlivers(BuildContext context) {
    final List<Widget> slivers = <Widget>[
      const SliverToBoxAdapter(child: SizedBox(height: 16)),
    ];

    final SitePage? rawPage = _page;
    if ((_errorMessage != null && rawPage == null) ||
        rawPage is UnknownPageData) {
      slivers.addAll(_buildErrorSections(_errorMessage ?? '暂不支持此页面。'));
      slivers.add(_buildBottomInsetSliver(context));
      return slivers;
    }

    slivers.addAll(_buildStandardTopContent(context));

    if (rawPage == null) {
      slivers.addAll(_buildLoadingSections(context));
    } else {
      final SitePage page = _displayFilter.apply(rawPage);
      if (page is HomePageData) {
        slivers.addAll(_buildHomeSections(page));
      } else if (page is DiscoverPageData) {
        slivers.addAll(_buildDiscoverSections(page));
      } else if (page is RankPageData) {
        slivers.addAll(_buildRankSections(page));
      } else if (page is DetailPageData) {
        slivers.addAll(_buildDetailSections(page));
      } else if (page is ProfilePageData) {
        slivers.addAll(_buildProfileSections(page));
      }
    }

    slivers.add(_buildBottomInsetSliver(context));
    return slivers;
  }

  Widget _buildBottomInsetSliver(BuildContext context) {
    return SliverToBoxAdapter(
      child: StandardBottomInset(
        isDesktop: usesDesktopWindowShell(context),
        navigationVisible: _ui.bottomBarVisibleNotifier,
        systemBottomInset: MediaQuery.viewPaddingOf(context).bottom,
        keyboardVisible: MediaQuery.viewInsetsOf(context).bottom > 0,
      ),
    );
  }

  List<Widget> _buildStandardTopContent(BuildContext context) {
    if (usesDesktopWindowShell(context) || _showIosBack) {
      return const <Widget>[];
    }

    if (_shouldShowDiscoverSearchChrome) {
      return <Widget>[
        _hPaddedBox(_buildSearchField(context)),
        _hPaddedBox(const SizedBox(height: 18)),
      ];
    }

    if (_routes.shouldShowHeaderCard) {
      return <Widget>[
        _hPaddedBox(
          _buildHeaderCard(
            context,
            title: _routes.pageTitle,
            showBackButton: _routes.shouldShowBackButton,
            showSearchBar: _routes.shouldShowSearchBar,
          ),
        ),
        _hPaddedBox(const SizedBox(height: 18)),
      ];
    }

    return const <Widget>[];
  }
}
