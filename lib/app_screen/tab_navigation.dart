part of '../app_screen.dart';

extension _AppScreenTabNavigation on _AppScreenState {
  void _setSelectedPrimaryTabIndex(int index, {bool persist = true}) {
    if (index < 0 || index >= appDestinations.length) {
      return;
    }
    if (_nav.selectedIndex == index) {
      return;
    }
    _shell.silentRetry.reset();
    _shell.clearRecoverableError();
    _nav.selectedIndex = index;
    if (persist) {
      unawaited(_preferencesController.setLastPrimaryTabIndex(index));
    }
  }

  Future<void> _retryCurrentPage() async {
    if (_reachability.isOffline && _currentPageUsesSite) {
      await _reachability.check();
      return;
    }
    final rescan =
        isProfileUri(_currentUri) &&
        AppConfig.profileSubviewForUri(_currentUri) == ProfileSubview.cached;
    await Future.wait([
      _reloadCurrentRoute(bypassCache: true),
      if (rescan) _refreshCachedComics(forceRescan: true),
    ]);
  }

  Future<void> _loadHome() async {
    await _loadUri(
      appDestinations.first.uri,
      preserveVisiblePage: true,
      historyMode: NavigationIntent.resetToRoot,
    );
  }

  ProfileCollectionSort _profileSortFor(Uri uri) {
    final sort = uri.queryParameters.containsKey('sort')
        ? AppConfig.profileCollectionSortForUri(uri)
        : _preferencesController.profileCollectionSort;
    if (_services.session.isAuthenticated &&
        sort == ProfileCollectionSort.alphabetical) {
      return AppConfig.defaultProfileCollectionSort;
    }
    return sort;
  }

  Uri _profileUriWithSort(Uri uri) {
    final Uri normalizedUri = AppConfig.rewriteToCurrentHost(uri);
    final ProfileSubview view = AppConfig.profileSubviewForUri(normalizedUri);
    if (!view.showsCollections) {
      return normalizedUri;
    }
    final Map<String, String> queryParameters = Map<String, String>.from(
      normalizedUri.queryParameters,
    );
    final sort = _profileSortFor(normalizedUri);
    queryParameters['sort'] = AppConfig.profileCollectionSortQueryValue(sort);
    if (view == ProfileSubview.root) {
      queryParameters.remove('view');
      queryParameters.remove('page');
    }
    return normalizedUri.replace(queryParameters: queryParameters);
  }

  void _openProfileSubview(
    ProfileSubview view, {
    int page = 1,
    ProfileCollectionSort? collectionSort,
    NavigationIntent historyMode = NavigationIntent.push,
  }) {
    unawaited(
      _loadUri(
        AppConfig.buildProfileUri(
          view: view,
          page: page,
          collectionSort:
              collectionSort ?? _preferencesController.profileCollectionSort,
        ),
        preserveVisiblePage: _page is ProfilePageData,
        historyMode: historyMode,
      ),
    );
  }

  void _navigateDiscoverFilter(String href, {required FilterGroupData group}) {
    if (href.trim().isEmpty) {
      return;
    }
    final SitePage? page = _page;
    if (page is! DiscoverPageData) {
      return;
    }
    final Uri targetUri = resolveDiscoverFilterUri(
      page,
      group: group,
      currentUri: _currentUri,
      href: href,
    );
    if (_currentEntry.routeKey == AppConfig.routeKeyForUri(targetUri)) {
      return;
    }
    _applyDiscoverFilter(targetUri);
    unawaited(
      _loadUri(
        targetUri,
        preserveVisiblePage: true,
        historyMode: NavigationIntent.preserve,
        targetTabIndexOverride: _nav.selectedIndex,
      ),
    );
  }

  void _navigateRankFilter(String href) {
    if (href.trim().isEmpty) {
      return;
    }
    final Uri targetUri = AppConfig.resolveNavigationUri(
      href,
      currentUri: _currentUri,
    );
    _applyRankFilter(targetUri);
    unawaited(
      _loadUri(
        targetUri,
        preserveVisiblePage: true,
        historyMode: NavigationIntent.preserve,
      ),
    );
  }

  void _applyDiscoverFilter(Uri targetUri) {
    final SitePage? page = _page;
    if (page is! DiscoverPageData) {
      return;
    }
    final DiscoverPageData nextPage = applyDiscoverFilterSelection(
      page,
      targetUri: targetUri,
    );
    if (identical(nextPage, page)) {
      return;
    }
    _mutateSessionState(() {
      _tabSessionStore.updateCurrent(
        _nav.selectedIndex,
        (PrimaryTabRouteEntry entry) => entry.copyWith(page: nextPage),
      );
    });
  }

  void _applyRankFilter(Uri targetUri) {
    final SitePage? page = _page;
    if (page is! RankPageData) {
      return;
    }
    final RankPageData nextPage = applyRankFilterSelection(
      page,
      currentUri: _currentUri,
      targetUri: targetUri,
    );
    if (identical(nextPage, page)) {
      return;
    }
    _mutateSessionState(() {
      _tabSessionStore.updateCurrent(
        _nav.selectedIndex,
        (PrimaryTabRouteEntry entry) => entry.copyWith(page: nextPage),
      );
    });
  }

  void _navigateToHref(String href) {
    unawaited(_openHref(href));
  }

  Future<void> _openHref(
    String href, {
    bool bypassCache = false,
    String prevHref = '',
    String nextHref = '',
    String catalogHref = '',
  }) async {
    if (href.trim().isEmpty) {
      return;
    }
    _ui.bottomBarVisibleNotifier.value = true;
    final Uri targetUri = AppConfig.resolveNavigationUri(
      href,
      currentUri: _currentUri,
    );
    await _loadUri(
      targetUri,
      bypassCache: bypassCache,
      sourceTabIndex: _nav.selectedIndex,
      cachedChapterContext: CachedChapterNavigationContext(
        prevHref: prevHref,
        nextHref: nextHref,
        catalogHref: catalogHref,
      ),
    );
  }

  Future<void> _toggleDetailCollection(DetailPageData page) {
    return _runExclusive(ShellAction.collection, () async {
      if (!identical(_page, page)) return;
      final int sourceTabIndex = _nav.selectedIndex;
      final sessionGeneration = _services.session.generation;
      final String routeKey = _tabSessionStore
          .currentEntry(sourceTabIndex)
          .routeKey;
      final PagePreparation preparation = _createPagePreparation(
        authScope: _authScopeForUri(Uri.parse(page.uri)),
        isRequestCurrent: () =>
            _services.session.generation == sessionGeneration &&
            _tabSessionStore.currentEntry(sourceTabIndex).routeKey == routeKey,
      );
      if (!preparation.isCurrent) return;
      final bool nextCollected = !page.isCollected;
      try {
        if (_services.session.isAuthenticated) {
          await _services.siteApiClient.setComicCollection(
            comicId: page.comicId,
            isCollected: nextCollected,
          );
        } else {
          if (nextCollected) {
            final String secondaryText = page.updatedAt.trim().isNotEmpty
                ? page.updatedAt.trim()
                : page.status.trim();
            await _services.localLibraryStore.upsertCollection(
              LocalLibraryStore.guestScope,
              ProfileLibraryItem(
                title: page.title.trim(),
                coverUrl: page.coverUrl.trim(),
                href: page.uri.trim(),
                subtitle: page.authors.trim(),
                secondaryText: secondaryText,
                updatedAt: page.updatedAt.trim(),
              ),
            );
          } else {
            await _services.localLibraryStore.removeCollection(
              LocalLibraryStore.guestScope,
              page.uri,
            );
          }
        }
        if (!preparation.isCurrent) return;
        final DetailPageData updatedPage = page.copyWith(
          isCollected: nextCollected,
        );
        _mutateSessionState(() {
          _tabSessionStore.updatePage(sourceTabIndex, updatedPage);
        }, syncSearch: sourceTabIndex == _nav.selectedIndex);
        unawaited(preparation.persistDetail(updatedPage));
        if (!PlatformCapabilities.isDesktop) {
          unawaited(HapticFeedback.lightImpact());
        }
        _showNotice(nextCollected ? '已加入书架' : '已取消收藏');
      } catch (error) {
        if (!preparation.isCurrent) return;
        final String message = error is SiteApiException
            ? error.message
            : error.toString();
        if (message.contains('登录已失效')) {
          await _logout(showFeedback: false);
        }
        _showNotice(message.isEmpty ? '收藏操作失败，请稍后重试。' : message);
      }
    });
  }

  Future<void> _openAuthFlow() async {
    final int sessionGeneration = _sessionController.generation;
    if (!_sessionController.accepts(sessionGeneration)) return;
    await _services.hostManager.ensureInitialized();
    if (!mounted || !_sessionController.accepts(sessionGeneration)) {
      return;
    }
    final AuthSessionResult? result = await Navigator.of(context).push(
      MaterialPageRoute<AuthSessionResult>(
        builder: (BuildContext context) {
          return NativeLoginScreen(
            apiClient: _services.siteApiClient,
            loginUri: AppConfig.resolvePath('/web/login/?url=person/home'),
            userAgent: AppConfig.desktopUserAgent,
          );
        },
      ),
    );
    if (result == null ||
        !mounted ||
        !_sessionController.accepts(sessionGeneration)) {
      return;
    }
    final String? token = result.cookies['token'];
    if ((token ?? '').isEmpty) {
      return;
    }
    try {
      if (result.webLoginUri case final uri?) {
        await _services.siteApiClient.acceptWebLogin(uri, result.cookies);
      } else {
        await _services.session.saveToken(token!, cookies: result.cookies);
      }
    } on SecureStorageException catch (error) {
      if (mounted) {
        _showNotice(
          error.isMissingEntitlement
              ? '无法保存登录信息，当前应用签名缺少钥匙串权限，请检查应用签名后重试。'
              : '无法保存登录信息，请解锁设备后重试。',
        );
      }
      return;
    } catch (_) {
      if (mounted) _showNotice('无法确认登录状态，请重试。');
      return;
    }
    if (!mounted || !_sessionController.accepts(sessionGeneration)) return;
    _invalidateSessionPages();
    if (result.webLoginUri == null) {
      try {
        await _services.siteApiClient.loadUserInfo(forLogin: true);
      } catch (_) {
        // 原生登录已获站点确认，暂时无法查询用户信息时保留登录态。
      }
    }
    if (!mounted || !_sessionController.accepts(sessionGeneration)) return;
    await _loadUri(
      AppConfig.profileUri,
      bypassCache: true,
      historyMode: NavigationIntent.resetToRoot,
    );
  }

  Future<void> _logout({bool showFeedback = true}) async {
    if (_sessionController.isLoggingOut) return;
    var cleanupFailed = false;
    try {
      await _sessionController.logout();
    } catch (error) {
      cleanupFailed = true;
      DebugTrace.log('session.logout_cleanup_failed', {
        'error': error.toString(),
      });
    }
    if (!mounted) return;
    await _loadUri(
      AppConfig.profileUri,
      bypassCache: true,
      historyMode: NavigationIntent.resetToRoot,
    );
    if (cleanupFailed) {
      _showNotice('当前已退出，部分本地登录数据清理失败。');
    } else if (showFeedback) {
      _showNotice('已退出登录');
    }
  }

  String get _appVersionLabel {
    if (_shell.appVersion.isEmpty) {
      return '--';
    }
    return _shell.appVersion;
  }

  void _activateRestoredPrimaryTab(int index, PrimaryTabRouteEntry entry) {
    _scrollState.persistVisiblePageState();
    _mutateSessionState(() {
      _abandonCurrentRequest(_nav.selectedIndex, phase: 'restore-tab-$index');
      _abandonCurrentRequest(index, phase: 'restore-tab-$index');
      _setSelectedPrimaryTabIndex(index);
    });
    if (entry.page is! ReaderPageData) {
      _scrollState.restoreStandardScrollPosition(
        entry.standardScrollOffset,
        tabIndex: index,
        routeKey: entry.routeKey,
      );
    }
  }

  void _stepPrimaryTab(int step, {bool cycle = false}) {
    final int index = cycle
        ? (_nav.selectedIndex + step) % appDestinations.length
        : (_nav.selectedIndex + step).clamp(0, appDestinations.length - 1);
    if (index == _nav.selectedIndex) {
      return;
    }
    final FocusNode? focus = FocusManager.instance.primaryFocus;
    if (focus?.context?.findAncestorStateOfType<EditableTextState>() != null) {
      focus!.unfocus();
    }
    if (!PlatformCapabilities.isDesktop) {
      unawaited(HapticFeedback.selectionClick());
    }
    unawaited(_onItemTapped(index));
  }

  Future<void> _onItemTapped(int index) async {
    if (index < 0 || index >= appDestinations.length) {
      return;
    }
    final Stopwatch tapStopwatch = Stopwatch()..start();
    perfLog(
      '[tab] tap index=$index selected=${_nav.selectedIndex} '
      'loading=$_isLoading',
    );
    _ui.bottomBarVisibleNotifier.value = true;
    // 请求进行中重复点当前 Tab 不重启加载；等待静默重试期间允许手动立即重置。
    if (index == _nav.selectedIndex &&
        _isLoading &&
        !_shell.silentRetry.isTimerActive) {
      perfLog('[tab] ignored re-tap while loading index=$index');
      return;
    }
    try {
      await _onItemTappedInner(index);
    } finally {
      perfLog(
        '[tab] _onItemTapped($index) done in '
        '${tapStopwatch.elapsedMilliseconds}ms',
      );
    }
  }

  Future<void> _onItemTappedInner(int index) async {
    final reset = index == _nav.selectedIndex;
    if (reset &&
        _routes.isPrimaryTabContent &&
        _page != null &&
        !_shell.silentRetry.isTimerActive) {
      await _scrollState.scrollCurrentStandardPageToTop(
        onUserInteraction: _noteViewportInteraction,
      );
      return;
    }
    final entry = _tabSessionStore.currentEntry(index);
    final targetUri = reset ? appDestinations[index].uri : entry.uri;
    final profile = isProfileUri(targetUri);
    final refreshProfile =
        profile &&
        profileNeedsRefresh(
          uri: targetUri,
          page: entry.page,
          isAuthenticated: _services.session.isAuthenticated,
        );
    if (!reset &&
        entry.page != null &&
        !refreshProfile &&
        (!entry.needsSessionRefresh || _reachability.isOffline)) {
      _activateRestoredPrimaryTab(index, entry);
      if (profile) _refreshCachedContinueReading().ignore();
      if (!profile ||
          AppConfig.profileSubviewForUri(targetUri).showsCollections) {
        unawaited(_revalidateRestoredTabIfStale(index, targetUri));
      }
      return;
    }
    await _loadUri(
      targetUri,
      preserveVisiblePage: !reset || (profile && entry.page is ProfilePageData),
      targetTabIndexOverride: index,
      historyMode: reset
          ? NavigationIntent.resetToRoot
          : NavigationIntent.preserve,
    );
  }

  /// 恢复的 Tab 已直接显示缓存页。原先这里立即重走 [_loadUri]：
  /// 屏蔽过滤每次都产出新的页面对象，整页在切换动画中途再重建一遍并重设滚动。
  /// 现在等切换动画结束，且缓存确实过期了才重新加载。
  Future<void> _revalidateRestoredTabIfStale(int index, Uri targetUri) async {
    await Future<void>.delayed(const Duration(milliseconds: 450));
    bool stillVisible() =>
        mounted &&
        !_reachability.isOffline &&
        !_isLoading &&
        _nav.selectedIndex == index &&
        _currentEntry.routeKey == AppConfig.routeKeyForUri(targetUri);
    if (!stillVisible()) return;
    final CachedPageHit? hit = await _pageRepository.readCached(
      _pageQueryKeyForUri(targetUri),
    );
    if (hit != null && !hit.envelope.isSoftExpired(DateTime.now())) return;
    if (!stillVisible()) return;
    await _loadUri(
      targetUri,
      preserveVisiblePage: true,
      skipPersistVisiblePageState: true,
      // 恢复标签页时保留该标签自己的栈归属。
      targetTabIndexOverride: index,
      historyMode: NavigationIntent.preserve,
    );
  }
}
