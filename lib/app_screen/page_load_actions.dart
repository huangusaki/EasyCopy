part of '../app_screen.dart';

/// 缓存命中后延迟刷新，避开切页高峰。
const Duration _backgroundRevalidateDelay = Duration(milliseconds: 1200);
const String _missingLocalComicMessage = '本地漫画文件不存在或已损坏';
const String _unreadableLocalComicMessage = '无法读取本地漫画';
const String _blockedNavigationMessage = '已阻止跳转到站外页面';
const String _loginRequiredMessage = '请登录后查看此页';

extension _AppScreenPageLoadActions on _AppScreenState {
  String get _offlinePageMessage =>
      _reachability.offlineReason ?? '当前无网络，此页尚未缓存';

  void _setPendingLocation(
    Uri uri, {
    required StandardPageLoadHandle<SitePage> pendingLoad,
  }) {
    final Uri rewrittenUri = AppConfig.rewriteToCurrentHost(uri);
    _mutateOwnedRequestEntry(
      pendingLoad.requestContext,
      (PrimaryTabRouteEntry entry) => entry.copyWith(uri: rewrittenUri),
      phase: 'set-pending-location',
    );
  }

  void _startLoading(
    Uri uri, {
    required StandardPageLoadHandle<SitePage> pendingLoad,
  }) {
    final Uri rewrittenUri = AppConfig.rewriteToCurrentHost(uri);
    final bool preserveCurrentPage = pendingLoad.preserveCurrentPage;
    if (!preserveCurrentPage && _canCommitRequest(pendingLoad.requestContext)) {
      _scrollState.resetStandardScrollPosition();
    }
    _mutateOwnedRequestEntry(
      pendingLoad.requestContext,
      (PrimaryTabRouteEntry entry) => entry.copyWith(
        uri: rewrittenUri,
        clearPage: !preserveCurrentPage,
        isLoading: true,
        clearError: true,
        standardScrollOffset: preserveCurrentPage
            ? entry.standardScrollOffset
            : 0,
      ),
      phase: 'start-loading',
    );
  }

  NavigationRequestContext _prepareRouteEntry(
    Uri uri, {
    required int targetTabIndex,
    required NavigationIntent intent,
    required bool preserveVisiblePage,
    bool preserveSilentRetry = false,
  }) {
    if (preserveSilentRetry) {
      _shell.silentRetry.pauseTimer();
    } else {
      _shell.silentRetry.reset();
      _shell.clearRecoverableError();
      _shell.currentLoadStartedAt = _services.now();
    }
    final Uri targetUri = AppConfig.rewriteToCurrentHost(uri);
    final NavigationRequestContext requestContext =
        _createNavigationRequestContext(
          targetUri,
          targetTabIndex: targetTabIndex,
          preserveVisiblePage: preserveVisiblePage,
        );
    final SitePage? preservedPage = preserveVisiblePage
        ? _tabSessionStore.currentEntry(targetTabIndex).page
        : null;
    _mutateSessionState(() {
      if (_nav.selectedIndex != targetTabIndex) {
        _abandonCurrentRequest(
          _nav.selectedIndex,
          phase: 'activate-tab-$targetTabIndex',
        );
        _setSelectedPrimaryTabIndex(targetTabIndex);
      }
      if (intent == NavigationIntent.push) {
        _abandonCurrentRequest(targetTabIndex, phase: 'push-route');
        _tabSessionStore.push(targetTabIndex, targetUri);
      } else if (intent == NavigationIntent.resetToRoot) {
        _tabSessionStore.resetToRoot(targetTabIndex);
      }
      _tabSessionStore.updateCurrent(
        targetTabIndex,
        (PrimaryTabRouteEntry entry) => entry.copyWith(
          uri: targetUri,
          page: preservedPage,
          clearPage: !preserveVisiblePage,
          isLoading: true,
          clearError: true,
          standardScrollOffset: preserveVisiblePage
              ? entry.standardScrollOffset
              : 0,
          activeRequestId: requestContext.requestId,
        ),
      );
    });
    if (preservedPage != null && preservedPage is! ReaderPageData) {
      final entry = _currentEntry;
      _scrollState.restoreStandardScrollPosition(
        entry.standardScrollOffset,
        tabIndex: targetTabIndex,
        routeKey: entry.routeKey,
      );
    }
    return requestContext;
  }

  void _markTabEntryLoading(NavigationRequestContext request) {
    _mutateOwnedRequestEntry(
      request,
      (PrimaryTabRouteEntry entry) =>
          entry.copyWith(isLoading: true, clearError: true),
      phase: 'mark-loading',
    );
  }

  void _finishTabEntryLoading(
    NavigationRequestContext request, {
    String? message,
    bool clearPage = false,
  }) {
    _mutateOwnedRequestEntry(
      request,
      (PrimaryTabRouteEntry entry) => entry.copyWith(
        isLoading: false,
        clearPage: clearPage,
        errorMessage: message,
        clearError: message == null,
      ),
      phase: 'finish-loading',
    );
  }

  Future<SitePage> _loadStandardPageFresh(
    Uri uri, {
    required String authScope,
    NavigationRequestContext? requestContext,
  }) async {
    if (!mounted || _reachability.isOffline) {
      throw const SupersededPageLoadException();
    }
    if (requestContext != null && !_canCommitRequest(requestContext)) {
      // 返回同一路由的导航可能正在等待这次合并的请求。
      final active = _pendingPageLoad;
      if (_currentEntry.routeKey != requestContext.routeKey ||
          (active != null && _canCommitRequest(active.requestContext))) {
        throw const SupersededPageLoadException();
      }
    }
    final Uri targetUri = AppConfig.rewriteToCurrentHost(uri);
    final NavigationRequestContext loadRequestContext =
        requestContext ??
        _createNavigationRequestContext(
          targetUri,
          targetTabIndex: resolveNavigationTabIndex(targetUri),
          preserveVisiblePage: false,
        );
    final int loadId = ++_nav.activeLoadId;
    final StandardPageLoadHandle<SitePage> pendingLoad =
        StandardPageLoadHandle<SitePage>(
          requestedUri: targetUri,
          queryKey: _pageQueryKeyForUri(targetUri, authScope: authScope),
          loadId: loadId,
          requestContext: loadRequestContext,
          completer: Completer<SitePage>(),
        );
    final result = pendingLoad.completer.future
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () => throw TimeoutException('页面解析超时'),
        )
        .whenComplete(() {
          if (!_standardPageLoadController.isCurrent(pendingLoad)) return;
          _standardPageLoadController.clear(pendingLoad);
          _detachPrimaryWebViewIfIdle();
        });
    _standardPageLoadController.begin(pendingLoad);
    unawaited(_dispatchStandardPageLoad(pendingLoad, authScope: authScope));
    return result;
  }

  Future<void> _dispatchStandardPageLoad(
    StandardPageLoadHandle<SitePage> pendingLoad, {
    required String authScope,
  }) async {
    void checkPendingLoad() {
      if (mounted &&
          !_reachability.isOffline &&
          _standardPageLoadController.isCurrent(pendingLoad)) {
        return;
      }
      throw const SupersededPageLoadException();
    }

    try {
      await _syncHostCookies();
      checkPendingLoad();
      if (PlatformCapabilities.usesMobileWebView &&
          NetworkTransportManager.instance.allowsWebView()) {
        await _ensurePrimaryWebViewAttached();
        checkPendingLoad();
        if (NetworkTransportManager.instance.allowsWebView()) {
          await _primaryWebViewController.loadRequest(pendingLoad.requestedUri);
          return;
        }
      }
      final page = await _services.htmlPageSource.load(
        pendingLoad.requestedUri,
        authScope: authScope,
        requestContext: pendingLoad.requestContext,
      );
      checkPendingLoad();
      pendingLoad.completer.complete(page);
    } catch (error, stackTrace) {
      if (!pendingLoad.completer.isCompleted) {
        pendingLoad.completer.completeError(error, stackTrace);
      }
    }
  }

  PagePreparation _createPagePreparation({
    required String authScope,
    required bool Function() isRequestCurrent,
  }) {
    return PagePreparation(
      sessionController: _sessionController,
      pageRepository: _pageRepository,
      localLibraryStore: _services.localLibraryStore,
      sessionGeneration: _sessionController.generation,
      authScope: authScope,
      isRequestCurrent: () => mounted && isRequestCurrent(),
    );
  }

  bool _applyLoadedPage(
    SitePage page, {
    required NavigationRequestContext requestContext,
    Uri? visibleUri,
    DateTime? validatedAt,
    bool backgroundRefresh = false,
    bool refreshCollections = false,
  }) {
    if (!_canCommitRequest(requestContext)) {
      _recordDiscardedMutation(requestContext, phase: 'apply-page');
      return false;
    }
    _shell.silentRetry.reset();
    _shell.clearRecoverableError();
    final resolvedPage = page is ProfilePageData && visibleUri != null
        ? page.copyWith(
            uri: AppConfig.rewriteToCurrentHost(visibleUri).toString(),
          )
        : page;
    final pageUri = Uri.parse(resolvedPage.uri);
    final tabIndex = requestContext.targetTabIndex;
    final previousPage = _page;
    final keepsViewport =
        backgroundRefresh &&
        previousPage != null &&
        previousPage is! ReaderPageData &&
        _currentEntry.routeKey == AppConfig.routeKeyForUri(pageUri);
    if (keepsViewport) _scrollState.persistVisiblePageState();

    _mutateSessionState(() {
      if (refreshCollections) _library.collectionRefreshRequest++;
      _tabSessionStore.updatePage(tabIndex, resolvedPage);
      if (resolvedPage is DetailPageData) {
        _navigationRepairer.rememberCatalog(
          resolvedPage,
          _authScopeForUri(pageUri),
          validatedAt ?? DateTime.now(),
        );
        _detailChapters.sync(
          resolvedPage,
          forceReset:
              previousPage is! DetailPageData ||
              previousPage.uri != resolvedPage.uri,
        );
      }
    });

    if (resolvedPage is DetailPageData && !resolvedPage.isDownloadedCatalog) {
      unawaited(_persistCachedDetailSnapshot(resolvedPage));
      unawaited(_recordViewedCatalog(resolvedPage));
    }
    if (resolvedPage is DetailPageData && !_services.session.isAuthenticated) {
      unawaited(
        _services.localLibraryStore.recordHistoryFromDetail(
          LocalLibraryStore.guestScope,
          resolvedPage,
        ),
      );
    }
    if (resolvedPage is ReaderPageData || keepsViewport) {
      return true;
    }
    final PrimaryTabRouteEntry entry = _tabSessionStore.currentEntry(tabIndex);
    _scrollState.restoreStandardScrollPosition(
      entry.standardScrollOffset,
      tabIndex: tabIndex,
      routeKey: entry.routeKey,
    );
    return true;
  }

  void _failPendingPageLoad(Object error) {
    final StandardPageLoadHandle<SitePage>? pendingLoad = _pendingPageLoad;
    if (pendingLoad == null) {
      _detachPrimaryWebViewIfIdle();
      return;
    }
    if (!pendingLoad.completer.isCompleted) {
      pendingLoad.completer.completeError(error);
    }
    _standardPageLoadController.clear(pendingLoad);
    _detachPrimaryWebViewIfIdle();
  }

  Future<void> _loadUri(
    Uri uri, {
    bool bypassCache = false,
    bool preserveVisiblePage = false,
    bool preserveSilentRetry = false,
    bool skipPersistVisiblePageState = false,
    NavigationIntent historyMode = NavigationIntent.push,
    int? sourceTabIndex,
    int? targetTabIndexOverride,
    CachedChapterNavigationContext cachedChapterContext =
        const CachedChapterNavigationContext(),
  }) async {
    if (!mounted || _sessionController.isLoggingOut) return;
    if (!_shell.bootstrapReady) {
      await _bootstrap(targetUri: uri);
      return;
    }
    if (isLoginUri(uri)) {
      await _openAuthFlow();
      return;
    }
    final profile = isProfileUri(uri)
        ? AppConfig.profileSubviewForUri(uri)
        : null;
    final targetUri = profile == null
        ? AppConfig.rewriteToCurrentHost(uri)
        : _profileUriWithSort(uri);
    final imported = isLocalComic(targetUri.toString());
    if (!imported && !AppConfig.isAllowedNavigationUri(targetUri)) {
      _showNotice(_blockedNavigationMessage);
      return;
    }
    if (!skipPersistVisiblePageState) _scrollState.persistVisiblePageState();
    final key = _pageQueryKeyForUri(targetUri);
    if (!bypassCache &&
        !preserveVisiblePage &&
        !_isLoading &&
        _page != null &&
        _currentEntry.routeKey == key.routeKey &&
        _routes.isPrimaryTabContent) {
      _scrollState.restoreStandardScrollPosition(
        _currentEntry.standardScrollOffset,
        tabIndex: _nav.selectedIndex,
        routeKey: _currentEntry.routeKey,
      );
      return;
    }
    if (!preserveVisiblePage) _scrollState.resetStandardScrollPosition();
    final request = _prepareRouteEntry(
      targetUri,
      targetTabIndex:
          targetTabIndexOverride ??
          resolveNavigationTabIndex(targetUri, sourceTabIndex: sourceTabIndex),
      intent: historyMode,
      preserveVisiblePage: preserveVisiblePage,
      preserveSilentRetry: preserveSilentRetry,
    );
    if (imported) {
      await _loadLocalComicPage(targetUri, requestContext: request);
      return;
    }
    final preparation = _createPagePreparation(
      authScope: key.authScope,
      isRequestCurrent: () => _canCommitRequest(request),
    );
    final isReader = isReaderChapterUri(targetUri);
    final skipReaderCache =
        isReader && _downloadQueueManager.shouldBypassCachedReaderLookup;
    final chapterContext = isReader && !skipReaderCache
        ? _resolvedCachedChapterContext(
            targetUri,
            context: cachedChapterContext,
          )
        : cachedChapterContext;
    final localProfile =
        profile != null &&
        (profile.isLocalOnly || key.authScope == LocalLibraryStore.guestScope);
    final refreshCollections =
        bypassCache && profile != null && profile.showsCollections;
    String? failedHost;
    try {
      if (isReader && !skipReaderCache) {
        final opened = await _tryOpenCachedChapterReader(
          targetUri,
          requestContext: request,
          context: chapterContext,
        );
        if (opened || !preparation.isCurrent) return;
      }
      if (!localProfile &&
          !skipReaderCache &&
          (!bypassCache || _reachability.isOffline)) {
        final hit = await _pageRepository.readCached(key);
        if (!preparation.isCurrent) return;
        if (hit != null && _canShowCachedPage(targetUri, hit.page)) {
          await _showCachedPage(
            targetUri,
            hit,
            request,
            preparation,
            chapterContext,
          );
          return;
        }
      }
      if (localProfile ||
          (_reachability.isOffline && profile == ProfileSubview.root)) {
        final page = await _services.localProfilePageLoader.loadLocalProfile(
          targetUri,
          authScope: key.authScope,
        );
        _applyLoadedPage(
          page,
          requestContext: request,
          refreshCollections: refreshCollections,
        );
        return;
      }
      if (_reachability.isOffline) {
        if (AppConfig.isDetailCatalogUri(targetUri) &&
            !_downloadQueueManager.shouldBypassCachedReaderLookup) {
          await _loadLocalComicPage(targetUri, requestContext: request);
        } else {
          _finishOfflineMiss(request);
        }
        return;
      }
      final requestUri = AppConfig.rewriteToCurrentHost(targetUri);
      failedHost = requestUri.host;
      final pending = _pageRepository.loadFresh(
        requestUri,
        authScope: key.authScope,
        requestContext: request,
      );
      if (profile == ProfileSubview.root && _page == null) {
        // 远端可能先失败，先接收异常，展示本地页后再由 prepare 统一处理。
        pending.ignore();
        final ProfilePageData localPlaceholder = await _services
            .localProfilePageLoader
            .loadLocalProfile(targetUri, authScope: key.authScope);
        if (!preparation.isCurrent) return;
        _mutateOwnedRequestEntry(
          request,
          (PrimaryTabRouteEntry entry) =>
              entry.copyWith(page: localPlaceholder),
          phase: 'profile-local-placeholder',
        );
      }
      final page = await preparation.prepare(pending);
      if (page == null) return;
      _applyLoadedPage(
        page,
        requestContext: request,
        visibleUri: profile == null ? null : targetUri,
        refreshCollections: refreshCollections,
      );
    } catch (error) {
      await _handlePageLoadFailure(
        error,
        requestContext: request,
        failedHost: failedHost,
      );
    }
  }

  bool _canShowCachedPage(Uri uri, SitePage page) {
    if (isProfileUri(uri)) return page is ProfilePageData;
    if (page is! UnknownPageData) return true;
    return SitePageRoute.forUri(uri) == SitePageRoute.standard &&
        !uri.path.startsWith('/person');
  }

  Future<void> _showCachedPage(
    Uri uri,
    CachedPageHit hit,
    NavigationRequestContext request,
    PagePreparation preparation,
    CachedChapterNavigationContext chapterContext,
  ) async {
    final cached = hit.page;
    final page = cached is ReaderPageData
        ? _mergeReaderPageNavigation(cached, chapterContext)
        : await preparation.prepare(cached);
    if (page == null ||
        !_applyLoadedPage(
          page,
          requestContext: request,
          visibleUri: page is ProfilePageData ? uri : null,
          validatedAt: hit.envelope.validatedAt,
        )) {
      return;
    }
    if (page is ProfilePageData) {
      _refreshCachedContinueReading().ignore();
    }
    if (page is ReaderPageData &&
        cached is ReaderPageData &&
        page.imageUrls.isNotEmpty) {
      if (!_reachability.isOffline) {
        unawaited(
          NetworkDiagnostics.probeImageVariants(
            page.imageUrls.first,
            referer: page.uri,
            label: 'reader.first_image_page_cache',
          ),
        );
      }
      if (_didReaderNavigationChange(cached, page)) {
        unawaited(_persistReaderPageCache(page));
      }
      unawaited(
        _repairCachedReaderNavigation(
          page,
          targetUri: uri,
          context: chapterContext,
          requestContext: request,
          persistToPageCache: true,
        ),
      );
    }
    if (!_reachability.isOffline &&
        hit.envelope.isSoftExpired(DateTime.now())) {
      unawaited(_revalidateCachedPage(uri, hit, request, preparation));
    }
  }

  Future<void> _loadLocalComicPage(
    Uri uri, {
    required NavigationRequestContext requestContext,
  }) async {
    final bool imported = isLocalComic(uri.toString());
    try {
      SitePage? page;
      if (isReaderChapterUri(uri)) {
        page = await _services.downloadService.loadCachedReaderPage(
          uri.toString(),
        );
      } else {
        final List<CachedComicLibraryEntry> library = await _services
            .downloadService
            .loadCachedLibrary();
        for (final CachedComicLibraryEntry comic in library) {
          if (UriKeys.matchesCatalog(uri, comic.comicHref)) {
            page = _services.downloadService.buildCachedDetailPage(comic);
            break;
          }
        }
      }
      if (page == null) {
        if (imported) {
          await _handlePageLoadFailure(
            _missingLocalComicMessage,
            requestContext: requestContext,
          );
        } else {
          _finishOfflineMiss(requestContext);
        }
        return;
      }
      _applyLoadedPage(page, requestContext: requestContext);
    } catch (_) {
      await _handlePageLoadFailure(
        _unreadableLocalComicMessage,
        requestContext: requestContext,
      );
    }
  }

  Future<void> _revalidateCachedPage(
    Uri uri,
    CachedPageHit hit,
    NavigationRequestContext request,
    PagePreparation preparation,
  ) async {
    await Future<void>.delayed(_backgroundRevalidateDelay);
    if (!preparation.isCurrent || _reachability.isOffline) return;
    final requestUri = AppConfig.rewriteToCurrentHost(uri);
    final showLoading = !_pageRepository.renewsWithoutFetch(uri, hit.envelope);
    if (showLoading) _markTabEntryLoading(request);
    try {
      final refreshed = await _pageRepository.revalidate(
        requestUri,
        key: hit.key,
        envelope: hit.envelope,
        requestContext: request,
      );
      if (refreshed != null) {
        final page = await preparation.prepare(refreshed);
        if (page == null) return;
        _applyLoadedPage(
          page,
          requestContext: request,
          visibleUri: page is ProfilePageData ? uri : null,
          backgroundRefresh: true,
        );
        return;
      }
      if (showLoading) _finishTabEntryLoading(request);
    } catch (error) {
      if (!showLoading || !preparation.isCurrent) return;
      _finishTabEntryLoading(request);
      if (error is! SupersededPageLoadException) {
        unawaited(_checkFailedRequest(request, requestUri.host, error: error));
      }
    }
  }

  void _finishOfflineMiss(NavigationRequestContext request) {
    final page = _page;
    final hasCurrentPage =
        page != null &&
        AppConfig.routeKeyForUri(Uri.parse(page.uri)) == _currentEntry.routeKey;
    _finishTabEntryLoading(
      request,
      clearPage: !hasCurrentPage,
      message: hasCurrentPage ? null : _offlinePageMessage,
    );
  }

  Future<void> _handlePageLoadFailure(
    Object error, {
    required NavigationRequestContext requestContext,
    String? failedHost,
  }) async {
    if (!_canCommitRequest(requestContext)) {
      _recordDiscardedMutation(requestContext, phase: 'page-load-failure');
      return;
    }
    if (error is SupersededPageLoadException) {
      _finishTabEntryLoading(requestContext);
      return;
    }

    if (error.toString().contains('登录已失效')) {
      await _logout(showFeedback: false);
      if (requestContext.targetTabIndex == _nav.selectedIndex) {
        _showNotice('登录已失效，请重新登录。');
      }
      return;
    }

    final message = switch (error) {
      SecureStorageException() => error.toString(),
      SystemProxyConfigurationException() => error.displayMessage,
      TimeoutException() => '连接超时，请稍后重试。',
      ClientException() ||
      WebResourceError() ||
      SocketException() ||
      HttpException() ||
      HandshakeException() => '无法连接站点，请检查网络。',
      DesktopWebViewUnavailableException() => '网页浏览功能暂时不可用。',
      SiteHtmlPageParseException() || FormatException() => '无法读取页面内容。',
      SiteHtmlPageLoadException() => '站点暂时无法访问。',
      FileSystemException() => '无法读取本地文件。',
      _missingLocalComicMessage => _missingLocalComicMessage,
      _unreadableLocalComicMessage => _unreadableLocalComicMessage,
      _blockedNavigationMessage => _blockedNavigationMessage,
      _loginRequiredMessage => _loginRequiredMessage,
      _ => '页面暂时无法加载，请稍后重试。',
    };
    final page = _page;
    final bool isProfileRootPlaceholder =
        page is ProfilePageData &&
        page.isLoggedIn &&
        page.user == null &&
        AppConfig.profileSubviewForUri(_currentUri) == ProfileSubview.root;
    final bool isTransientError = _isTransientNetworkError(error);
    final bool shouldSilentRetry =
        (page == null || isProfileRootPlaceholder) &&
        failedHost != null &&
        !_reachability.isOffline &&
        isTransientError;
    if (shouldSilentRetry) {
      // 仅对可恢复的瞬态网络错误保持加载态静默重试，达到次数或总时长上限后自动落盘错误页。
      unawaited(
        _checkFailedRequest(
          requestContext,
          failedHost,
          error: error,
          silentRetryFallbackMessage: message,
        ),
      );
      return;
    }
    _shell.silentRetry.reset();
    if (isTransientError &&
        failedHost != null &&
        (page == null || isProfileRootPlaceholder)) {
      _shell.markRecoverableError(
        requestContext.targetTabIndex,
        requestContext.routeKey,
      );
    } else {
      _shell.clearRecoverableError();
    }
    if (page == null || page is DiscoverPageData || page is ProfilePageData) {
      _finishTabEntryLoading(requestContext, message: message);
    } else {
      _finishTabEntryLoading(requestContext);
      _showNotice(message);
    }
    if (failedHost != null) {
      unawaited(_checkFailedRequest(requestContext, failedHost, error: error));
    }
  }
}
