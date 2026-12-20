part of '../app_screen.dart';

extension _AppScreenBootstrapActions on _AppScreenState {
  void _handlePreferencesChanged() {
    ChineseConverter.instance.setMode(
      _preferencesController.chineseConversionMode,
    );

    final DownloadPreferences previousDownloadPreferences =
        _shell.lastDownloadPrefs ?? _preferencesController.downloadPreferences;
    final DownloadPreferences nextDownloadPreferences =
        _preferencesController.downloadPreferences;
    _shell.lastDownloadPrefs = nextDownloadPreferences;

    final NetworkPreferences previousNetworkPreferences =
        _shell.lastNetworkPrefs ?? _preferencesController.networkPreferences;
    final NetworkPreferences nextNetworkPreferences =
        _preferencesController.networkPreferences;
    _shell.lastNetworkPrefs = nextNetworkPreferences;
    final bool networkPreferencesChanged =
        previousNetworkPreferences != nextNetworkPreferences;
    if (networkPreferencesChanged) {
      NetworkTransportManager.instance.applyPreferences(nextNetworkPreferences);
      if (_shell.bootstrapReady) {
        unawaited(_recoverAfterNetworkChange());
      }
    }

    if (!mounted) {
      return;
    }

    _setStateIfMounted();

    final bool downloadPreferencesChanged = !previousDownloadPreferences
        .hasSameStorageLocation(nextDownloadPreferences);
    if (downloadPreferencesChanged) {
      unawaited(_refreshDownloadStorageState());
      if (_storageMigrationProgress.value == null) {
        unawaited(
          _refreshCachedComics(
            reason: CacheLibraryRefreshReason.preferencesChanged,
          ),
        );
      }
    }
  }

  Future<void> _bootstrap({Uri? targetUri}) {
    return _shell.bootstrapTask ??= _runBootstrap(
      targetUri: targetUri,
    ).whenComplete(() => _shell.bootstrapTask = null);
  }

  Future<void> _runBootstrap({Uri? targetUri}) async {
    final Stopwatch stopwatch = Stopwatch()..start();
    try {
      await Future.wait(<Future<void>>[
        _services.hostManager.ensureInitialized(),
        _services.session.ensureInitialized(),
        _preferencesController.ensureInitialized(),
        _services.readerProgressStore.ensureInitialized(),
        _services.localLibraryStore.ensureInitialized(),
        _services.blockedContentStore.ensureInitialized(),
        _services.searchHistoryStore.ensureInitialized(),
        _services.pageCacheStore.ensureInitialized(),
      ]);
    } catch (error) {
      if (!mounted) return;
      final NavigationRequestContext request = _prepareRouteEntry(
        _currentUri,
        targetTabIndex: _nav.selectedIndex,
        intent: NavigationIntent.preserve,
        preserveVisiblePage: false,
      );
      await _handlePageLoadFailure(error, requestContext: request);
      return;
    }
    _shell.bootstrapReady = true;
    DebugTrace.log('bootstrap.initialized', <String, Object?>{
      'bootId': _shell.bootId,
      'elapsedMs': stopwatch.elapsedMilliseconds,
    });
    Uri? debugUri;
    if (kDebugMode && AppConfig.debugStartUri.trim().isNotEmpty) {
      debugUri = Uri.tryParse(AppConfig.debugStartUri.trim());
      if (debugUri != null) {
        DebugTrace.log('bootstrap.debug_start_uri', <String, Object?>{
          'bootId': _shell.bootId,
          'uri': debugUri.toString(),
        });
      }
    }
    final int initialTabIndex = _preferencesController.lastPrimaryTabIndex
        .clamp(0, appDestinations.length - 1)
        .toInt();
    final Uri homeUri =
        targetUri ?? debugUri ?? appDestinations[initialTabIndex].uri;
    if (!mounted) {
      return;
    }
    _setStateIfMounted(() {
      _setSelectedPrimaryTabIndex(tabIndexForUri(homeUri), persist: false);
    });
    _searchActions.syncFromCurrentUri();
    if (_siteMonitorInForeground) _reachability.start();
    final initialPage = _loadUri(
      homeUri,
      historyMode: NavigationIntent.resetToRoot,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_runDeferredBootstrapTasks());
    });
    await initialPage;
    DebugTrace.log('bootstrap.home_ready', <String, Object?>{
      'bootId': _shell.bootId,
      'elapsedMs': stopwatch.elapsedMilliseconds,
    });
  }

  Future<void> _runDeferredBootstrapTasks() async {
    if (!_reachability.isOffline) unawaited(_refreshHostsAfterBootstrap());
    try {
      await Future.wait(<Future<void>>[
        _refreshDownloadStorageState(),
        _downloadQueueManager.restoreQueue(),
      ]);
      await _downloadQueueManager.recoverStorageMigration();
    } catch (error) {
      if (mounted) {
        _library.cachedComicsFailedNotifier.value = true;
        _library.cachedComicsLoadingNotifier.value = false;
      }
      DebugTrace.log('bootstrap.storage_failed', {'error': error.toString()});
      return;
    }
    if (!_downloadQueueManager.shouldBypassCachedReaderLookup) {
      await _refreshCachedComics(reason: CacheLibraryRefreshReason.bootstrap);
    } else {
      DebugTrace.log('cached_library.refresh_deferred', <String, Object?>{
        'bootId': _shell.bootId,
        'reason': CacheLibraryRefreshReason.bootstrap.name,
        'deferReason': 'storage_migration_active',
      });
    }
    await _ensureDownloadQueueRunning();
    unawaited(_prefetchPrimaryTabRoots());
  }

  /// 后台预热「发现 / 排行」根页。
  Future<void> _prefetchPrimaryTabRoots() async {
    bool canPrefetch() =>
        mounted &&
        !_reachability.isOffline &&
        !_isReaderMode &&
        _pendingPageLoad == null;
    await Future<void>.delayed(const Duration(seconds: 4));
    for (final int tabIndex in <int>[1, 2]) {
      if (!canPrefetch()) return;
      final rootUri = appDestinations[tabIndex].uri;
      final PageQueryKey key = _pageQueryKeyForUri(rootUri);
      try {
        final CachedPageHit? cached = await _pageRepository.readCached(key);
        if (cached != null && !cached.envelope.isSoftExpired(DateTime.now())) {
          continue;
        }
        if (!canPrefetch()) return;
        DebugTrace.log('prefetch.tab_root', <String, Object?>{
          'bootId': _shell.bootId,
          'uri': rootUri.toString(),
        });
        await _pageRepository.loadFresh(rootUri, authScope: key.authScope);
      } catch (_) {
        // 预取失败走前台错误路径。
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }
}
