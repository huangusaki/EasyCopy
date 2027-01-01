import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/reader/reader_screen.dart';
import 'package:reader/services/comic_download_service.dart';
import 'package:reader/services/persistence/serial_executor.dart';
import 'package:reader/utils/platform_capabilities.dart';
import 'package:webview_flutter/webview_flutter.dart';

class AppScreenUiState {
  final WebViewCookieManager? cookieManager =
      PlatformCapabilities.usesMobileWebView ? WebViewCookieManager() : null;
  final FocusNode desktopSearchFocusNode = FocusNode(
    debugLabel: 'desktop-global-search',
  );
  final FocusNode mobileSearchFocusNode = FocusNode(
    debugLabel: 'mobile-search',
  );
  final FocusNode readerShortcutFocusNode = FocusNode(
    debugLabel: 'desktop-reader-shortcuts',
  );
  final ScrollController standardScrollController = ScrollController();
  final ValueNotifier<bool> discoverFilterExpandedNotifier =
      ValueNotifier<bool>(false);

  final ValueNotifier<bool> bottomBarVisibleNotifier = ValueNotifier<bool>(
    true,
  );

  double bottomBarScrollAccumulator = 0;
  String? discoverAnchorRoute;
  GlobalKey? discoverAnchor;
  final GlobalKey<ReaderScreenState> readerScreenKey =
      GlobalKey<ReaderScreenState>();

  void dispose() {
    desktopSearchFocusNode.dispose();
    mobileSearchFocusNode.dispose();
    readerShortcutFocusNode.dispose();
    standardScrollController.dispose();
    discoverFilterExpandedNotifier.dispose();
    bottomBarVisibleNotifier.dispose();
  }
}

class AppNavigationState {
  int selectedIndex = 0;
  int activeLoadId = 0;
  int nextNavigationRequestId = 0;
  int discardedNavigationCommitCount = 0;
  int discardedCallbackCount = 0;
  int supersededRequestCount = 0;
  final Set<String> repairRouteKeys = <String>{};
}

class AppWebViewState {
  bool isPrimaryWebViewAttached = false;
  bool isDownloadWebViewAttached = false;
  Future<void>? primaryAttachment;
  Future<void>? downloadAttachment;
  bool preparingDownload = false;
  int nextDownloadId = 0;
  ({int id, Uri uri, Completer<ReaderPageData> result})? download;
}

class AppLibraryState {
  int viewedCatalogRevision = 0;
  int collectionRefreshRequest = 0;

  final ValueNotifier<List<CachedComicLibraryEntry>> cachedComicsNotifier =
      ValueNotifier<List<CachedComicLibraryEntry>>(
        const <CachedComicLibraryEntry>[],
      );
  final ValueNotifier<bool> cachedComicsLoadingNotifier = ValueNotifier<bool>(
    true,
  );
  final ValueNotifier<bool> cachedComicsFailedNotifier = ValueNotifier<bool>(
    false,
  );

  List<CachedComicLibraryEntry> get cachedComics => cachedComicsNotifier.value;

  Future<void>? refreshTask;
  CacheLibraryRefreshReason? pendingRefresh;
  bool queuedForceRescan = false;

  void dispose() {
    cachedComicsNotifier.dispose();
    cachedComicsLoadingNotifier.dispose();
    cachedComicsFailedNotifier.dispose();
  }
}

enum ShellAction { hostSettings, checkUpdates, collection }

/// 单页自动静默重连状态：约束重试次数、总等待时长和每轮最多切站一次。
class SilentRetryState {
  Timer? timer;
  int attempts = 0;
  DateTime? startedAt;
  int? tabIndex;
  String? routeKey;
  bool didFailover = false;

  bool get isTimerActive => timer != null;

  bool isPendingFor(int tabIndex, String routeKey) =>
      this.tabIndex == tabIndex && this.routeKey == routeKey;

  void beginCycle({
    required int tabIndex,
    required String routeKey,
    required DateTime startedAt,
  }) {
    if (isPendingFor(tabIndex, routeKey) && this.startedAt != null) {
      return;
    }
    pauseTimer();
    this.tabIndex = tabIndex;
    this.routeKey = routeKey;
    this.startedAt = startedAt;
    attempts = 0;
    didFailover = false;
  }

  void pauseTimer() {
    timer?.cancel();
    timer = null;
  }

  void reset() {
    pauseTimer();
    attempts = 0;
    startedAt = null;
    tabIndex = null;
    routeKey = null;
    didFailover = false;
  }
}

class AppShellState {
  final String bootId = DateTime.now().microsecondsSinceEpoch.toString();
  bool bootstrapReady = false;
  Future<void>? bootstrapTask;
  final Set<ShellAction> busyActions = {};
  NetworkPreferences? lastNetworkPrefs;
  bool isFailingOver = false;
  Object? readerExitToken;
  bool get isReaderExitTransitionActive => readerExitToken != null;
  DateTime? backToExitPromptedAt;
  String? readerShortcutFocusRouteKey;
  final SilentRetryState silentRetry = SilentRetryState();
  DateTime? currentLoadStartedAt;
  int? recoverableErrorTabIndex;
  String? recoverableErrorRouteKey;
  int resumeGeneration = 0;

  /// 目标章节 pathKey；下一次打开时定位末页，消费后清空。
  String pendingReaderOpenAtEndKey = '';

  String appVersion = '';

  /// 清除登录信息必须排在已开始的 Cookie 写入之后。
  final cookieWrites = SerialExecutor();
  String? syncedHostCookieFingerprint;

  void markRecoverableError(int tabIndex, String routeKey) {
    recoverableErrorTabIndex = tabIndex;
    recoverableErrorRouteKey = routeKey;
  }

  void clearRecoverableError() {
    recoverableErrorTabIndex = null;
    recoverableErrorRouteKey = null;
  }

  bool hasRecoverableErrorFor(int tabIndex, String routeKey) =>
      recoverableErrorTabIndex == tabIndex &&
      recoverableErrorRouteKey == routeKey;
}
