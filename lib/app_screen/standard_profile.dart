part of '../app_screen.dart';

extension _AppScreenProfileSections on _AppScreenState {
  Future<void> _refreshCachedContinueReading() async {
    final page = _page;
    if (page is! ProfilePageData ||
        AppConfig.profileSubviewForUri(_currentUri) != ProfileSubview.root) {
      return;
    }
    final latest = await _services.localLibraryStore.latestContinueReading(
      LocalLibraryStore.continueReadingScope,
    );
    if (!mounted || !identical(page, _page) || latest == null) return;
    final previous = page.continueReading;
    if (previous?.chapterHref == latest.chapterHref &&
        previous?.visitedAt == latest.visitedAt) {
      return;
    }
    _mutateSessionState(() {
      _tabSessionStore.updateCurrent(
        _nav.selectedIndex,
        (entry) => entry.copyWith(page: page.copyWith(continueReading: latest)),
      );
    });
  }

  List<Widget> _buildProfileSections(ProfilePageData page) {
    final ProfileSubview view = AppConfig.profileSubviewForUri(_currentUri);
    final bool failed =
        _errorMessage != null ||
        (view == ProfileSubview.cached &&
            _library.cachedComicsFailedNotifier.value);
    final bool hasContent = switch (view) {
      ProfileSubview.root => true,
      ProfileSubview.cached => _library.cachedComics.isNotEmpty,
      ProfileSubview.collections => page.collections.isNotEmpty,
      ProfileSubview.history => page.history.isNotEmpty,
      ProfileSubview.blocked => page.blockedItems.isNotEmpty,
    };
    return <Widget>[
      if (failed)
        _hPaddedBox(
          AppSurfaceCard(
            child: Center(
              child: TextButton.icon(
                onPressed: () => unawaited(_retryCurrentPage()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('加载失败，重试'),
              ),
            ),
          ),
        ),
      if (!failed ||
          (hasContent &&
              AppConfig.routeKeyForUri(Uri.parse(page.uri)) ==
                  AppConfig.routeKeyForUri(_currentUri)))
        _hPaddedSliver(
          CollectionUpdateBuilder(
            items: view.showsCollections
                ? page.collections
                : const <ProfileLibraryItem>[],
            scope: _services.session.authScope,
            online: !_reachability.isOffline,
            revision: _library.viewedCatalogRevision,
            refreshRequest: _library.collectionRefreshRequest,
            store: _services.localLibraryStore,
            repository: _pageRepository,
            builder: (updatedHrefs) => ProfilePageView(
              page: page,
              updatedCollectionHrefs: updatedHrefs,
              onOpenUpdatedComic: (href) =>
                  unawaited(_openHref(href, bypassCache: true)),
              onAuthenticate: _openAuthFlow,
              onLogout: _logout,
              onOpenComic: _navigateToHref,
              onOpenHistory: (item) => unawaited(
                _openHref(item.chapterHref, catalogHref: item.comicHref),
              ),
              collectionSort: _profileSortFor(_currentUri),
              onCollectionSortChanged: (sort) {
                unawaited(
                  _preferencesController.setProfileCollectionSort(sort),
                );
                _openProfileSubview(
                  ProfileSubview.collections,
                  collectionSort: sort,
                  historyMode: NavigationIntent.preserve,
                );
              },
              onOpenCollections: () =>
                  _openProfileSubview(ProfileSubview.collections),
              onOpenHistoryPage: () =>
                  _openProfileSubview(ProfileSubview.history),
              onOpenCachedComicPage: () =>
                  _openProfileSubview(ProfileSubview.cached),
              onOpenBlockedPage: () =>
                  _openProfileSubview(ProfileSubview.blocked),
              onOpenCollectionsPage: (int page) =>
                  _openProfileSubview(ProfileSubview.collections, page: page),
              onOpenHistoryPageNumber: (int page) =>
                  _openProfileSubview(ProfileSubview.history, page: page),
              onOpenBlockedPageNumber: (int page) =>
                  _openProfileSubview(ProfileSubview.blocked, page: page),
              isLoading: _isLoading,
              isCachedComicsLoading: _library.cachedComicsLoadingNotifier.value,
              hostManager: _services.hostManager,
              isRefreshingHosts: _shell.busyActions.contains(
                ShellAction.hostSettings,
              ),
              onRefreshHosts: _refreshHostSettings,
              onUseAutomaticHostSelection: _useAutomaticHostSelection,
              onSelectHost: _selectHost,
              onAddHost: _addHost,
              onDeleteHost: _deleteHost,
              networkPreferences: _preferencesController.networkPreferences,
              onNetworkPreferencesChanged: (NetworkPreferences next) {
                return _preferencesController.updateNetworkPreferences(
                  (_) => next,
                );
              },
              chineseConversionMode:
                  _preferencesController.chineseConversionMode,
              onChineseConversionModeChanged: (ChineseConversionMode mode) {
                unawaited(
                  _preferencesController.setChineseConversionMode(mode),
                );
              },
              themePreference: _preferencesController.themePreference,
              onThemePreferenceChanged: (AppThemePreference preference) {
                unawaited(
                  _preferencesController.setThemePreference(preference),
                );
              },
              wallpaperPreferences: _preferencesController.wallpaperPreferences,
              wallpaperActions: buildWallpaperActions(
                preferencesController: _preferencesController,
                showError: (String message) {
                  if (!mounted) {
                    return;
                  }
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(message)));
                },
              ),
              versionLabel: _appVersionLabel,
              isCheckingForUpdates: _shell.busyActions.contains(
                ShellAction.checkUpdates,
              ),
              onCheckForUpdates: () {
                unawaited(_checkForUpdates());
              },
              onOpenProjectRepository: () {
                unawaited(_launchExternalUri(AppUpdateChecker.repositoryUri));
              },
              afterContinueReading: _buildDownloadManagementEntry(),
              cachedComicCards: _library.cachedComics.map(_cachedComicCard),
              cachedMetadata: view == ProfileSubview.cached
                  ? (
                      hasSubtitle: true,
                      hasSecondary: _library.cachedComics.any(
                        (comic) =>
                            comic
                                .chapters
                                .firstOrNull
                                ?.chapterTitle
                                .isNotEmpty ??
                            false,
                      ),
                    )
                  : null,
              activeSubview: view,
              onOpenCachedComic: _openCachedComicFromProfile,
              onDeleteCachedComic: _deleteCachedComicFromProfile,
              onDeleteHistory: _deleteLocalHistoryFromProfile,
              onRemoveBlocked: (BlockedContentItem item) {
                unawaited(_removeBlockedContent(item));
              },
            ),
          ),
        ),
    ];
  }

  Future<void> _recordViewedCatalog(DetailPageData page) async {
    try {
      await _services.localLibraryStore.recordViewedCatalog(
        _services.session.authScope,
        page,
      );
      if (!mounted) return;
      _library.viewedCatalogRevision++;
      if (_page is ProfilePageData) _setStateIfMounted();
    } catch (error) {
      DebugTrace.log('collection.record_catalog_failed', {
        'error': error.toString(),
      });
    }
  }

  Widget _buildDownloadManagementEntry() {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        _downloadQueueSnapshotNotifier,
        _downloadQueueManager.isRestoringNotifier,
        _downloadStorageStateNotifier,
        _storageMigrationProgress,
      ]),
      builder: (BuildContext context, Widget? _) {
        final DownloadQueueSnapshot queueSnapshot = _downloadQueueSnapshot;
        final DownloadStorageState storageState =
            _downloadStorageStateNotifier.value;
        final StorageMigrationProgress? migrationProgress =
            _storageMigrationProgress.value;
        final String statusLabel = queueSnapshot.isEmpty
            ? '空闲'
            : queueSnapshot.isPaused
            ? '已暂停'
            : '缓存中';
        return DownloadManagementEntryCard(
          isLoading: _downloadQueueManager.isRestoringNotifier.value,
          statusLabel: migrationProgress != null ? '迁移中' : statusLabel,
          queueLabel: '${queueSnapshot.remainingCount} 话',
          noteLabel:
              migrationProgress?.message ??
              (storageState.errorMessage.isNotEmpty
                  ? '目录异常：${storageState.errorMessage}'
                  : storageState.isLoading
                  ? '正在读取缓存目录…'
                  : null),
          onTap: _openDownloadManagementPage,
        );
      },
    );
  }

  void _openDownloadManagementPage() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return DownloadManagementPage(
            queueListenable: _downloadQueueSnapshotNotifier,
            queueLoadingListenable: _downloadQueueManager.isRestoringNotifier,
            storageStateListenable: _downloadStorageStateNotifier,
            storageBusyListenable: _downloadStorageBusyNotifier,
            migrationProgressListenable: _storageMigrationProgress,
            cachedComicsListenable: _library.cachedComicsNotifier,
            cachedComicsLoadingListenable: _library.cachedComicsLoadingNotifier,
            cachedComicsFailedListenable: _library.cachedComicsFailedNotifier,
            onImportArchive: () {
              unawaited(_importComicArchive());
            },
            onExportComic: (CachedComicLibraryEntry item) {
              unawaited(_exportComicArchive(item));
            },
            onOpenCachedComic: (CachedComicLibraryEntry item) {
              _openCachedComicFromProfile(_cachedComicCardKey(item));
            },
            onDeleteCachedComic: (CachedComicLibraryEntry item) {
              unawaited(_confirmDeleteCachedComic(item));
            },
            supportsCustomDirs:
                _services.downloadService.supportsCustomStorageSelection,
            onPauseQueue: () {
              unawaited(_pauseDownloadQueue());
            },
            onResumeQueue: () {
              unawaited(_resumeDownloadQueue());
            },
            onClearQueue: () {
              unawaited(_confirmClearDownloadQueue());
            },
            onStopComicTasks: (DownloadQueueTask task) {
              unawaited(_confirmRemoveQueuedComic(task));
            },
            onRemoveComic: (DownloadQueueTask task) {
              unawaited(_confirmRemoveComicCache(task));
            },
            onRemoveTask: (DownloadQueueTask task) {
              unawaited(_confirmRemoveQueuedTask(task));
            },
            onRetryTask: (DownloadQueueTask task) {
              unawaited(_retryDownloadQueueTask(task));
            },
            onPickStorageDirectory: () {
              unawaited(_pickDownloadStorageDirectory());
            },
            onResetStorageDirectory: () {
              unawaited(_resetDownloadStorageDirectory());
            },
            onRescanStorageDirectory: _rescanCurrentDownloadStorage,
          );
        },
      ),
    );
  }

  ComicCardData _cachedComicCard(CachedComicLibraryEntry item) {
    final String latestChapterTitle = item.chapters.isEmpty
        ? ''
        : item.chapters.first.chapterTitle;
    return ComicCardData(
      title: item.comicTitle,
      subtitle: '${item.cachedChapterCount}话',
      secondaryText: latestChapterTitle.isEmpty
          ? ''
          : '最近缓存：$latestChapterTitle',
      coverUrl: item.coverUrl,
      href: _cachedComicCardKey(item),
    );
  }

  String _cachedComicCardKey(CachedComicLibraryEntry item) {
    if (item.comicHref.isNotEmpty) {
      return item.comicHref;
    }
    return 'cache-title:${item.comicTitle}';
  }

  CachedComicLibraryEntry? _cachedComicByCardKey(String key) {
    return _library.cachedComics
        .where((item) => _cachedComicCardKey(item) == key)
        .firstOrNull;
  }

  void _openCachedComicFromProfile(String key) {
    final CachedComicLibraryEntry? item = _cachedComicByCardKey(key);
    if (item == null) {
      return;
    }
    final DetailPageData localPage = _services.downloadService
        .buildCachedDetailPage(item);
    final Uri targetUri = Uri.parse(localPage.uri);
    final int targetTabIndex = resolveNavigationTabIndex(
      targetUri,
      sourceTabIndex: _nav.selectedIndex,
    );
    final NavigationRequestContext requestContext = _prepareRouteEntry(
      targetUri,
      targetTabIndex: targetTabIndex,
      intent: NavigationIntent.push,
      preserveVisiblePage: false,
    );
    _applyLoadedPage(localPage, requestContext: requestContext);
    if (!_reachability.isOffline &&
        item.comicHref.trim().isNotEmpty &&
        !isLocalComic(item.comicHref)) {
      unawaited(
        _refreshCachedComicDetail(
          AppConfig.rewriteToCurrentHost(targetUri),
          requestContext,
        ),
      );
    }
  }

  void _deleteCachedComicFromProfile(String key) {
    final CachedComicLibraryEntry? item = _cachedComicByCardKey(key);
    if (item == null) {
      return;
    }
    unawaited(_confirmDeleteCachedComic(item));
  }

  void _deleteLocalHistoryFromProfile(String comicHref) {
    unawaited(_confirmDeleteLocalHistory(comicHref));
  }

  Future<void> _removeBlockedContent(BlockedContentItem item) async {
    await _services.blockedContentStore.unblock(item);
    _showNotice('已解除屏蔽');
  }

  Future<void> _confirmDeleteLocalHistory(String comicHref) async {
    final String normalizedHref = comicHref.trim();
    if (normalizedHref.isEmpty) {
      return;
    }
    final SitePage? currentPageData = _page;
    final ProfilePageData? profilePage = currentPageData is ProfilePageData
        ? currentPageData
        : null;
    if (profilePage == null ||
        profilePage.isLoggedIn ||
        _services.session.isAuthenticated) {
      _showNotice('登录账号的浏览历史暂不支持删除');
      return;
    }
    ProfileHistoryItem? targetItem;
    for (final ProfileHistoryItem item in profilePage.history) {
      if (item.comicHref.trim() == normalizedHref) {
        targetItem = item;
        break;
      }
    }
    final String title = targetItem?.title.trim() ?? '';
    if (!await _confirmDialog(
      title: '删除浏览记录',
      content: title.isEmpty ? '确认删除这条浏览记录吗？' : '确认删除《$title》的浏览记录吗？',
      confirmLabel: '删除',
    )) {
      return;
    }

    try {
      await _services.localLibraryStore.removeHistory(
        LocalLibraryStore.guestScope,
        normalizedHref,
      );
      if (!mounted) {
        return;
      }
      _showNotice('已删除浏览记录');
      final ProfileSubview activeSubview = AppConfig.profileSubviewForUri(
        _currentUri,
      );
      final int activePage = AppConfig.profilePageForUri(_currentUri);
      final bool shouldStepBack =
          activeSubview == ProfileSubview.history &&
          activePage > 1 &&
          profilePage.history.length <= 1;
      final Uri targetUri = shouldStepBack
          ? AppConfig.buildProfileUri(
              view: ProfileSubview.history,
              page: activePage - 1,
            )
          : _currentUri;
      await _loadUri(
        targetUri,
        bypassCache: true,
        preserveVisiblePage: true,
        historyMode: NavigationIntent.preserve,
      );
    } catch (_) {
      _showNotice('删除失败，请稍后重试');
    }
  }

  Future<void> _refreshCachedComicDetail(
    Uri targetUri,
    NavigationRequestContext requestContext,
  ) async {
    final preparation = _createPagePreparation(
      authScope: _authScopeForUri(targetUri),
      isRequestCurrent: () => _canCommitRequest(requestContext),
    );
    try {
      final freshPage = await preparation.prepare(
        _pageRepository.loadFresh(
          targetUri,
          authScope: preparation.authScope,
          requestContext: requestContext,
        ),
      );
      if (freshPage is! DetailPageData) return;
      _applyLoadedPage(
        freshPage,
        requestContext: requestContext,
        backgroundRefresh: true,
      );
    } catch (error) {
      if (preparation.isCurrent && error is! SupersededPageLoadException) {
        unawaited(
          _checkFailedRequest(requestContext, targetUri.host, error: error),
        );
      }
    }
  }
}
