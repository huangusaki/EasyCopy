part of '../app_screen.dart';

extension _AppScreenNavigation on _AppScreenState {
  PrimaryTabRouteEntry get _currentEntry =>
      _tabSessionStore.currentEntry(_nav.selectedIndex);

  StandardPageLoadHandle<SitePage>? get _pendingPageLoad =>
      _standardPageLoadController.pendingLoad;

  Uri get _currentUri => _currentEntry.uri;

  SitePage? get _page => _currentEntry.page;

  bool get _isLoading => _currentEntry.isLoading;

  String? get _errorMessage => _currentEntry.errorMessage;

  void _invalidateSessionPages({PrimaryTabRouteEntry? visibleOfflineEntry}) {
    _navigationRepairer = ReaderNavigationRepairer();
    _setStateIfMounted(
      () => _tabSessionStore.invalidateSessionPages(
        visibleOfflineEntry: visibleOfflineEntry,
      ),
    );
  }

  void _handleBlockedContentChanged() {
    if (!mounted) {
      return;
    }
    _setStateIfMounted();
    if (isProfileUri(_currentUri) &&
        AppConfig.profileSubviewForUri(_currentUri) == ProfileSubview.blocked) {
      unawaited(_reloadCurrentRoute(bypassCache: true));
    }
  }

  String _authScopeForUri(Uri uri) {
    if (isProfileUri(uri) || _routes.isUserScopedDetailUri(uri)) {
      return _services.session.authScope;
    }
    return 'guest';
  }

  PageQueryKey _pageQueryKeyForUri(Uri uri, {String? authScope}) {
    return PageQueryKey.forUri(
      uri,
      authScope: authScope ?? _authScopeForUri(uri),
    );
  }

  NavigationRequestContext _createNavigationRequestContext(
    Uri uri, {
    required int targetTabIndex,
    required bool preserveVisiblePage,
  }) {
    return NavigationRequestContext(
      requestId: ++_nav.nextNavigationRequestId,
      targetTabIndex: targetTabIndex,
      routeKey: AppConfig.routeKeyForUri(uri),
      preserveVisiblePage: preserveVisiblePage,
    );
  }

  bool _canCommitRequest(NavigationRequestContext request) {
    return mounted &&
        !_sessionController.isLoggingOut &&
        canCommitNavigationRequest(
          currentSelectedIndex: _nav.selectedIndex,
          currentEntry: _tabSessionStore.currentEntry(request.targetTabIndex),
          request: request,
        );
  }

  void _recordSupersededRequest(
    NavigationRequestContext request, {
    required String phase,
  }) {
    if (!kDebugMode) {
      return;
    }
    _nav.supersededRequestCount += 1;
    debugPrint(
      '[nav] superseded request=${request.requestId} '
      'tab=${request.targetTabIndex} route=${request.routeKey} phase=$phase '
      'count=${_nav.supersededRequestCount}',
    );
  }

  void _recordDiscardedMutation(
    NavigationRequestContext request, {
    required String phase,
  }) {
    if (!kDebugMode) {
      return;
    }
    _nav.discardedNavigationCommitCount += 1;
    debugPrint(
      '[nav] discarded commit request=${request.requestId} '
      'tab=${request.targetTabIndex} route=${request.routeKey} phase=$phase '
      'count=${_nav.discardedNavigationCommitCount}',
    );
  }

  void _recordDiscardedCallback(
    NavigationRequestContext request, {
    required String phase,
  }) {
    if (!kDebugMode) {
      return;
    }
    _nav.discardedCallbackCount += 1;
    debugPrint(
      '[nav] discarded callback request=${request.requestId} '
      'tab=${request.targetTabIndex} route=${request.routeKey} phase=$phase '
      'count=${_nav.discardedCallbackCount}',
    );
  }

  void _abandonCurrentRequest(int tabIndex, {required String phase}) {
    if (_shell.silentRetry.tabIndex == tabIndex) {
      _shell.silentRetry.reset();
    }
    if (_shell.recoverableErrorTabIndex == tabIndex) {
      _shell.clearRecoverableError();
    }
    final PrimaryTabRouteEntry entry = _tabSessionStore.currentEntry(tabIndex);
    if (entry.activeRequestId == 0) {
      return;
    }
    _recordSupersededRequest(
      NavigationRequestContext(
        requestId: entry.activeRequestId,
        targetTabIndex: tabIndex,
        routeKey: entry.routeKey,

        preserveVisiblePage: true,
      ),
      phase: phase,
    );
    _tabSessionStore.abandonCurrentRequest(tabIndex);
  }

  void _mutateOwnedRequestEntry(
    NavigationRequestContext request,
    PrimaryTabRouteEntry Function(PrimaryTabRouteEntry entry) updater, {
    required String phase,
  }) {
    if (!_canCommitRequest(request)) {
      _recordDiscardedMutation(request, phase: phase);
      return;
    }
    _mutateSessionState(() {
      _tabSessionStore.updateCurrent(request.targetTabIndex, updater);
    });
  }
}
