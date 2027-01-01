import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/models/chapter_comment.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/reader/internal/reader_book_layout.dart';
import 'package:reader/reader/internal/reader_restore_target.dart';
import 'package:reader/reader/reader_controller/chapter_boundary.dart';
import 'package:reader/reader/reader_controller/comments.dart';
import 'package:reader/reader/reader_controller/zoom_state.dart';
import 'package:reader/services/app_preferences_controller.dart';
import 'package:reader/services/deferred_viewport_coordinator.dart';
import 'package:reader/services/image_cache.dart';
import 'package:reader/services/local_comic.dart';
import 'package:reader/services/reader_history_recorder.dart';
import 'package:reader/services/reader_platform_bridge.dart';
import 'package:reader/services/reader_progress_store.dart';
import 'package:reader/services/site_api_client.dart';
import 'package:reader/services/site_session.dart';

const double _pullTriggerDistance = 266;
const double _pagedTriggerDistance = 152;
const double _readerScrollProgressStep = 96;
const double _readerPagedProgressStep = 48;

typedef ReaderChapterNavigationCallback = ReaderBoundaryNavigationCallback;

String readerChapterIdForPage(ReaderPageData page) {
  if (isLocalComic(page.uri)) return '';
  final Uri uri = Uri.parse(page.uri);
  final List<String> segments = uri.pathSegments;
  final int chapterIndex = segments.indexOf('chapter');
  if (chapterIndex < 0 || chapterIndex + 1 >= segments.length) {
    return '';
  }
  return segments[chapterIndex + 1].trim();
}

class ReaderController extends ChangeNotifier {
  ReaderController({
    required this.preferencesController,
    required this.progressStore,
    required this.platformBridge,
    required this.apiClient,
    required this.session,
    required this.historyRecorder,
    required ReaderChapterNavigationCallback onRequestChapterNavigation,
    required this.onRequestAuth,
    required this.onLogoutForExpiredSession,
    required this.onShowMessage,
    required this.cancelTapGestures,
  }) {
    _comments = ReaderCommentsController(
      apiClient: apiClient,
      session: session,
      preferences: () => preferences,
      currentPage: () => _page,
      chapterIdForPage: readerChapterIdForPage,
      isDisposed: () => _disposed,
      notify: notifyListeners,
      onRequestAuth: onRequestAuth,
      onLogoutForExpiredSession: onLogoutForExpiredSession,
      onShowMessage: onShowMessage,
    );
    _zoom = ReaderZoomController();
    _chapterBoundary = ReaderChapterBoundaryController(
      triggerDistance: () => chapterTriggerDistance,
      readingDirection: () => preferences.readingDirection,
      isZoomLocked: () => isZoomGestureLocked,
      onRequestChapterNavigation: onRequestChapterNavigation,
      notify: () {
        if (!_disposed) {
          notifyListeners();
        }
      },
      notifyPull: () {
        if (!_disposed) {
          _gestureFrame.ping();
        }
      },
    );
  }

  /// 缩放、平移、章节拖拽距离这类逐帧变化只通知这里，
  /// 避免每帧重建整个阅读器（列表、图片、浮层）。
  final _GestureFrameNotifier _gestureFrame = _GestureFrameNotifier();

  Listenable get gestureFrameListenable => _gestureFrame;

  final AppPreferencesController preferencesController;
  final ReaderProgressStore progressStore;
  final ReaderPlatformBridge platformBridge;
  final SiteApiClient apiClient;
  final SiteSession session;
  final ReaderHistoryRecorder historyRecorder;
  final Future<void> Function() onRequestAuth;
  final Future<void> Function() onLogoutForExpiredSession;
  final void Function(String message) onShowMessage;
  final VoidCallback cancelTapGestures;

  PageController pageController = PageController();
  Future<void> Function(int index)? turnBook;
  double Function(int index)? imageOffset;
  final ScrollController scrollController = ScrollController();
  final GlobalKey viewportKey = GlobalKey();
  final Map<int, ScrollController> _pagedScrollControllers =
      <int, ScrollController>{};
  final Map<int, ({double offset, double fraction})> _pagedPositions = {};
  final Map<int, GlobalKey> _imageItemKeys = <int, GlobalKey>{};
  final Map<String, double> _imageAspectRatios = <String, double>{};
  List<BookSpread> _bookPages = const <BookSpread>[BookSpread(0, 0)];
  bool _bookTurning = false;
  bool _bookLayoutDirty = false;
  final DeferredViewportCoordinator restoreCoordinator =
      DeferredViewportCoordinator();
  late final ReaderCommentsController _comments;
  late final ReaderZoomController _zoom;
  late final ReaderChapterBoundaryController _chapterBoundary;

  StreamSubscription<int>? _batterySubscription;
  StreamSubscription<ReaderVolumeKeyAction>? _volumeKeySubscription;
  Timer? _progressDebounce;
  Timer? _autoTurnTimer;
  bool _disposed = false;

  ReaderPageData? _page;
  late ReaderPrefetchIndex _prefetchIndex;
  int _currentPageIndex = 0;
  int _visibleImageIndex = 0;
  ReaderPosition? _lastPersistedPosition;
  ReaderPosition? _lastScheduledProgressPosition;
  ReaderPreferences? _lastObservedPreferences;
  bool _visibleIndexUpdateQueued = false;
  Size _viewportSize = Size.zero;
  double _fitWidth = 0;
  DeferredViewportTicket? _positionTicket;
  Future<void>? _chapterVisit;
  bool _progressWriteFailed = false;
  ({bool waitingForImage, VoidCallback? realign})? _scrollRestore;
  ReaderScrollAnchor? _viewportAnchor;
  bool _viewportResizePending = false;
  bool _applyingViewportAnchor = false;

  bool _isSettingsOpen = false;
  bool _isChapterControlsVisible = false;
  final ValueNotifier<int?> batteryLevel = ValueNotifier(null);

  ReaderPageData? get page => _page;

  ReaderPreferences get preferences => preferencesController.readerPreferences;

  bool _usesBook(ReaderPreferences prefs) =>
      prefs.bookMode && _viewportSize.width > _viewportSize.height;

  bool get isBook => _usesBook(preferences);

  bool get isPaged => isBook || preferences.isPaged;

  bool get _loadingPosition =>
      _positionTicket != null && restoreCoordinator.isActive(_positionTicket!);

  bool get _emptyViewport => viewportKey.currentContext?.size?.isEmpty == true;

  void setViewport(Size size, {required double fitWidth}) {
    if (size.isEmpty || size == _viewportSize) return;
    _zoom.setViewport(size);
    _fitWidth = fitWidth;
    final ReaderPageData? page = _page;
    final bool changingBook =
        isBook != (preferences.bookMode && size.width > size.height);
    if (page == null || _loadingPosition) {
      _viewportSize = size;
      if (page != null && isBook) _updateBookPages();
      return;
    }
    if (!changingBook) {
      _viewportSize = size;
      if (isPaged || !scrollController.hasClients) return;
      // 图片解码前也要把目标图移回视口，不能从占位图重新采样。
      if (_viewportAnchor == null && scrollController.offset <= 0) return;
      final anchor = _viewportAnchor ??= _imageAtCenter();
      if (anchor == null) return;
      _viewportResizePending = true;
      final ticket = restoreCoordinator.beginRequest();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _jumpToImageIndex(
          page.uri,
          anchor.index,
          attempts: 10,
          ticket: ticket,
          alignment: 0.5,
          imageFraction: anchor.fraction,
        );
      });
      return;
    }
    _clearViewportAnchor();
    final ReaderRestoreTarget? target = captureCurrentRestoreTarget(
      page,
      preferences: preferences,
    );
    _viewportSize = size;
    final DeferredViewportTicket ticket = restoreCoordinator.beginRequest();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isActiveRestore(ticket, pageUri: page.uri)) return;
      _handlePageLoaded(
        page,
        previousUri: page.uri,
        forceRestore: true,
        preferredRestoreTarget: target,
      );
    });
  }

  void _clearViewportAnchor() {
    _viewportAnchor = null;
    _viewportResizePending = false;
  }

  int get currentPageIndex => _currentPageIndex;

  int get visibleImageIndex => _visibleImageIndex;

  bool get isSettingsOpen => _isSettingsOpen;

  bool get isChapterControlsVisible => _isChapterControlsVisible;

  TextEditingController get commentController => _comments.textController;

  ScrollController get commentScrollController => _comments.scrollController;

  bool get isNextChapterLoading => _chapterBoundary.isLoading;

  bool get isScaleGestureActive => _zoom.isScaleGestureActive;

  bool get isZoomGestureLocked => _zoom.isLocked;

  double get zoomScale => _zoom.scale;

  double get panOffsetX => _zoom.panOffsetX;

  double get panOffsetY => _zoom.panOffsetY;

  double get previousChapterPullDistance => _chapterBoundary.previousDistance;

  double get nextChapterPullDistance => _chapterBoundary.nextDistance;

  bool get previousChapterPullReady => _chapterBoundary.previousReady;

  bool get nextChapterPullReady => _chapterBoundary.nextReady;

  double get chapterTriggerDistance =>
      isPaged ? _pagedTriggerDistance : _pullTriggerDistance;

  List<ChapterComment> get chapterComments => _comments.items;

  String get commentsChapterId => _comments.chapterId;

  String get commentsError => _comments.error;

  bool get isCommentsLoading => _comments.isLoading;

  bool get isCommentSubmitting => _comments.isSubmitting;

  Map<String, double> get imageAspectRatios => _imageAspectRatios;

  List<BookSpread> get bookPages => _bookPages;

  int bookIndexFor(int image) {
    int low = 0;
    int high = _bookPages.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_bookPages[mid].start <= image) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low - 1;
  }

  void _updateBookPages() {
    if (!isBook) return;
    if (_bookTurning) {
      _bookLayoutDirty = true;
      return;
    }
    final ReaderPageData? page = _page;
    if (page == null) return;
    _bookPages = bookSpreads(
      page.imageUrls,
      _imageAspectRatios,
      comments: shouldShowCommentTailPage(page),
    );
  }

  void beginBookTurn() {
    _bookTurning = true;
    noteUserInteraction();
    cancelAutoTurn();
    hideChapterControls();
  }

  void endBookTurn() {
    _bookTurning = false;
    if (_bookLayoutDirty) {
      _bookLayoutDirty = false;
      _updateBookPages();
      if (!_disposed) notifyListeners();
    }
    restartAutoTurnAfterScroll();
  }

  ScrollController pagedScrollControllerFor(int pageIndex) {
    return _pagedScrollControllers.putIfAbsent(pageIndex, () {
      late final ScrollController controller;
      controller = ScrollController(
        initialScrollOffset: _pagedPositions[pageIndex]?.offset ?? 0,
        keepScrollOffset: false,
        onDetach: (_) {
          if (!identical(_pagedScrollControllers[pageIndex], controller)) {
            return;
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (identical(_pagedScrollControllers[pageIndex], controller) &&
                !controller.hasClients) {
              _pagedScrollControllers.remove(pageIndex);
              controller.dispose();
            }
          });
        },
      );
      controller.addListener(() => _handlePagedInnerScroll(pageIndex));
      return controller;
    });
  }

  double _pagedOffsetFor(int pageIndex) {
    final controller = _pagedScrollControllers[pageIndex];
    if (controller != null && controller.hasClients) return controller.offset;
    return _pagedPositions[pageIndex]?.offset ?? 0;
  }

  GlobalKey imageItemKeyFor(int index) {
    return _imageItemKeys.putIfAbsent(index, GlobalKey.new);
  }

  bool shouldShowCommentTailPage(ReaderPageData page) =>
      _comments.shouldShowTailPage(page);

  int readerPagedPageCount(ReaderPageData page) {
    return page.imageUrls.length + (shouldShowCommentTailPage(page) ? 1 : 0);
  }

  ReaderRestoreTarget? captureCurrentRestoreTarget(
    ReaderPageData page, {
    required ReaderPreferences preferences,
  }) {
    final bool book = _usesBook(preferences);
    if (book || preferences.isPaged) {
      final int maxPageIndex = math.max(0, readerPagedPageCount(page) - 1);
      final int pageIndex = _currentPageIndex.clamp(0, maxPageIndex);
      return ReaderRestoreTarget(
        position: ReaderPosition.paged(
          pageIndex: pageIndex,
          pageOffset: book ? 0 : _pagedOffsetFor(pageIndex),
        ),
        visibleImageIndex: page.imageUrls.isEmpty
            ? null
            : (pageIndex >= page.imageUrls.length
                  ? page.imageUrls.length - 1
                  : pageIndex),
      );
    }
    return ReaderRestoreTarget(
      position: scrollController.hasClients
          ? _scrollPosition(changingLayout: true)
          : null,
      visibleImageIndex: page.imageUrls.isEmpty
          ? null
          : _visibleImageIndex.clamp(0, page.imageUrls.length - 1),
    );
  }

  void attachPlatformSubscriptions() {
    if (platformBridge.isAndroidSupported) {
      _syncBatterySubscription();
      _volumeKeySubscription = platformBridge.volumeKeyEventStream.listen(
        _handleVolumeKeyAction,
      );
    }
    scrollController.addListener(_handleScroll);
    commentScrollController.addListener(_comments.handleScroll);
    preferencesController.addListener(_handlePreferencesChanged);
    _syncReaderControls(preferences);
  }

  void _syncBatterySubscription() {
    if (!platformBridge.isAndroidSupported) return;
    if (preferences.showBattery) {
      _batterySubscription ??= platformBridge.batteryStream.listen((level) {
        if (!_disposed) batteryLevel.value = level;
      });
    } else {
      _batterySubscription?.cancel();
      _batterySubscription = null;
    }
  }

  void setPage(
    ReaderPageData page, {
    String? previousUri,
    bool forceRestore = false,
    ReaderRestoreTarget? preferredRestoreTarget,
    bool openAtEnd = false,
  }) {
    if (!identical(_page?.imageUrls, page.imageUrls)) {
      _prefetchIndex = ReaderPrefetchIndex(page.imageUrls);
      if (_prefetchIndex.isEmpty) AppImageCaches.clearReaderPrefetchWindow();
    }
    _page = page;
    _handlePageLoaded(
      page,
      previousUri: previousUri,
      forceRestore: forceRestore,
      preferredRestoreTarget: preferredRestoreTarget,
      openAtEnd: openAtEnd,
    );
    notifyListeners();
  }

  Future<void> flushProgressPersistence() async {
    _progressDebounce?.cancel();
    _progressDebounce = null;
    _lastScheduledProgressPosition = null;
    await _persistCurrentProgress();
  }

  void _syncReaderControls(ReaderPreferences? next) {
    final previous = _lastObservedPreferences;
    _lastObservedPreferences = next;
    final keepScreenOn = next?.keepScreenOn ?? false;
    final volumePaging = next?.useVolumeKeysForPaging ?? false;
    if ((previous?.keepScreenOn ?? false) != keepScreenOn) {
      unawaited(platformBridge.setKeepScreenOn(keepScreenOn));
    }
    if ((previous?.useVolumeKeysForPaging ?? false) != volumePaging) {
      unawaited(platformBridge.setVolumePagingEnabled(volumePaging));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _syncReaderControls(null);
    AppImageCaches.clearReaderPrefetchWindow();
    _progressDebounce?.cancel();
    _autoTurnTimer?.cancel();
    _batterySubscription?.cancel();
    _volumeKeySubscription?.cancel();
    preferencesController.removeListener(_handlePreferencesChanged);
    scrollController.removeListener(_handleScroll);
    commentScrollController.removeListener(_comments.handleScroll);
    final List<ScrollController> pagedControllers = _pagedScrollControllers
        .values
        .toList(growable: false);
    _pagedScrollControllers.clear();
    for (final ScrollController controller in pagedControllers) {
      controller.dispose();
    }
    pageController.dispose();
    scrollController.dispose();
    _comments.dispose();
    _gestureFrame.dispose();
    batteryLevel.dispose();
    super.dispose();
  }

  void toggleChapterControls() {
    if (_disposed) return;
    _isChapterControlsVisible = !_isChapterControlsVisible;
    notifyListeners();
  }

  void hideChapterControls() {
    if (_disposed || !_isChapterControlsVisible) return;
    _isChapterControlsVisible = false;
    notifyListeners();
  }

  void setSettingsSheetOpen(bool open) {
    if (_isSettingsOpen == open) return;
    _isSettingsOpen = open;
    _restartAutoTurn();
    notifyListeners();
  }

  void noteUserInteraction() {
    _scrollRestore = null;
    _clearViewportAnchor();
    restoreCoordinator.noteUserInteraction();
  }

  int _stepIndex(int direction) {
    if (!isBook) return _currentPageIndex + direction;
    final int next = bookIndexFor(_currentPageIndex) + direction;
    if (next < 0) return -1;
    return next < _bookPages.length
        ? _bookPages[next].start
        : readerPagedPageCount(_page!);
  }

  Future<void> stepForward() => _step(1);

  Future<void> stepBackward() => _step(-1);

  Future<void> _step(int direction) async {
    if (isZoomGestureLocked) return;
    noteUserInteraction();
    if (!isPaged) {
      await _scrollViewport(direction, const Duration(milliseconds: 220));
      return;
    }
    final ReaderPageData? page = _page;
    if (page == null) return;
    final int index = _stepIndex(direction);
    final bool forward = direction > 0;
    if (forward ? index < readerPagedPageCount(page) : index >= 0) {
      await animateToPage(index);
    } else if ((forward ? page.nextHref : page.prevHref).trim().isEmpty) {
      onShowMessage(forward ? '已经是最后一话' : '已经是第一话');
    } else if (forward) {
      await triggerNextChapter(page);
    } else {
      await triggerPreviousChapter(page);
    }
  }

  Future<void> _scrollViewport(int direction, Duration duration) async {
    _clearViewportAnchor();
    if (!scrollController.hasClients) return;
    final ScrollPosition position = scrollController.position;
    final double delta = position.viewportDimension * direction;
    final double target = (position.pixels + delta)
        .clamp(0, position.maxScrollExtent)
        .toDouble();
    if ((target - position.pixels).abs() < 1) return;
    await scrollController.animateTo(
      target,
      duration: duration,
      curve: Curves.easeOutCubic,
    );
    _restartAutoTurn();
  }

  Future<void> scrollCurrentPageDown() => _scrollCurrentPageBy(1);

  Future<void> scrollCurrentPageUp() => _scrollCurrentPageBy(-1);

  Future<void> _scrollCurrentPageBy(int direction) async {
    if (isZoomGestureLocked || isBook) return;
    noteUserInteraction();
    final ScrollController? controller = isPaged
        ? _pagedScrollControllers[_currentPageIndex]
        : scrollController;
    if (controller == null || !controller.hasClients) return;
    final ScrollPosition position = controller.position;
    final double delta = position.viewportDimension * 0.72 * direction;
    final double targetOffset = (controller.offset + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if ((targetOffset - controller.offset).abs() < 1) return;
    await controller.animateTo(
      targetOffset,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
    );
    _restartAutoTurn();
  }

  Future<void> animateToPage(int pageIndex) async {
    if (isBook) {
      await turnBook?.call(pageIndex);
      _restartAutoTurn();
      return;
    }
    if (!pageController.hasClients) return;
    if (preferences.disablePageTransitionAnimation) {
      pageController.jumpToPage(pageIndex);
      if (_currentPageIndex != pageIndex) {
        handlePageChanged(pageIndex);
      }
      return;
    }
    await pageController.animateToPage(
      pageIndex,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    _restartAutoTurn();
  }

  void seekToImageIndex({
    required ReaderPageData page,
    required int imageIndex,
    required double estimatedScrollOffset,
  }) {
    if (isZoomGestureLocked || page.imageUrls.isEmpty) return;
    _clearViewportAnchor();
    final int clampedIndex = imageIndex.clamp(0, page.imageUrls.length - 1);
    final DeferredViewportTicket ticket = restoreCoordinator.beginRequest();

    if (isPaged) {
      _jumpToPage(page.uri, clampedIndex, attempts: 8, ticket: ticket);
      if (!isBook) {
        _jumpPageOffset(
          page.uri,
          clampedIndex,
          offset: 0,
          attempts: 8,
          ticket: ticket,
        );
      }
      return;
    }
    _jumpToOffset(page.uri, estimatedScrollOffset, attempts: 8, ticket: ticket);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumpToImageIndex(
        page.uri,
        clampedIndex,
        attempts: 8,
        ticket: ticket,
        alignment: 0,
      );
    });
  }

  void cancelAutoTurn() {
    _autoTurnTimer?.cancel();
    _autoTurnTimer = null;
  }

  void restartAutoTurnAfterScroll() {
    _restartAutoTurn();
  }

  void _restartAutoTurn() {
    _autoTurnTimer?.cancel();
    final ReaderPageData? page = _page;
    if (_disposed ||
        page == null ||
        preferences.autoPageTurnSeconds <= 0 ||
        _isSettingsOpen ||
        isZoomGestureLocked) {
      return;
    }
    _autoTurnTimer = Timer(
      Duration(seconds: preferences.autoPageTurnSeconds),
      () async {
        if (_disposed || _page == null) return;
        if (isPaged) {
          final int totalPageCount = readerPagedPageCount(page);
          final int nextPageIndex = _stepIndex(1);
          if (nextPageIndex >= totalPageCount) return;
          await animateToPage(nextPageIndex);
          return;
        }
        await _scrollViewport(1, const Duration(milliseconds: 260));
      },
    );
  }

  void _handlePageLoaded(
    ReaderPageData page, {
    String? previousUri,
    bool forceRestore = false,
    ReaderRestoreTarget? preferredRestoreTarget,
    bool openAtEnd = false,
  }) {
    final bool changedPage = previousUri != page.uri;
    final bool restore = changedPage || forceRestore;
    if (restore) {
      _scrollRestore = null;
      _clearViewportAnchor();
      _chapterBoundary.reset();
      resetZoom();
    }
    if (changedPage) {
      unawaited(historyRecorder.recordVisit(page));
      _chapterVisit = _writeProgress(page);
      _currentPageIndex = 0;
      _visibleImageIndex = 0;
      _lastScheduledProgressPosition = null;
      _visibleIndexUpdateQueued = false;
      _isChapterControlsVisible = false;
      _disposePagedScrollControllers();
      _pagedPositions.clear();
      _imageItemKeys.clear();
      _imageAspectRatios.clear();
      _bookTurning = false;
      _bookLayoutDirty = false;
      if (!isPaged && scrollController.hasClients) {
        scrollController.jumpTo(0);
      }
    }
    _updateBookPages();
    _comments.prepare(page, resetForNewChapter: changedPage);
    _restartAutoTurn();
    if (restore) {
      unawaited(
        _restorePosition(
          page,
          preferredRestoreTarget: preferredRestoreTarget,
          openAtEnd: openAtEnd,
        ),
      );
    } else {
      _refreshReaderPrefetchWindow(page, _visibleImageIndex);
    }
  }

  void _refreshReaderPrefetchWindow(
    ReaderPageData page,
    int currentImageIndex,
  ) {
    if (_prefetchIndex.isEmpty) return;
    AppImageCaches.replaceReaderPrefetchWindow(
      _prefetchIndex.after(currentImageIndex),
      referer: page.uri,
    );
  }

  Future<void> _restorePosition(
    ReaderPageData page, {
    ReaderRestoreTarget? preferredRestoreTarget,
    bool openAtEnd = false,
  }) async {
    final DeferredViewportTicket ticket = restoreCoordinator.beginRequest();
    final bool restoreAtEnd = openAtEnd && preferredRestoreTarget == null;
    ReaderPosition? savedPosition;
    if (preferredRestoreTarget == null) {
      _positionTicket = ticket;
      try {
        savedPosition = await progressStore.readPosition(
          catalogHref: page.catalogHref,
          chapterHref: page.uri,
        );
      } finally {
        if (identical(_positionTicket, ticket)) _positionTicket = null;
      }
    }
    if (!_isActiveRestore(ticket, pageUri: page.uri)) return;

    final ReaderRestoreTarget restoreTarget =
        preferredRestoreTarget ?? ReaderRestoreTarget(position: savedPosition);
    final ReaderPosition? position = restoreTarget.position;
    final int? restoreImageIndex = restoreAtEnd
        ? (page.imageUrls.isEmpty ? null : page.imageUrls.length - 1)
        : restoreTarget.imageIndexFor(page);

    if (isPaged) {
      final int maxPageIndex = math.max(0, readerPagedPageCount(page) - 1);
      final ReaderPosition? paged = !restoreAtEnd && position?.isPaged == true
          ? position
          : null;
      final int pageIndex =
          paged?.pageIndex.clamp(0, maxPageIndex) ?? restoreImageIndex ?? 0;
      final double? pageOffset = isBook ? 0 : paged?.pageOffset;
      _disposePagedScrollControllers();
      if (!isBook) _replacePageController(initialPage: pageIndex);
      _lastPersistedPosition = ReaderPosition.paged(
        pageIndex: pageIndex,
        pageOffset: pageOffset ?? 0,
      );
      _currentPageIndex = pageIndex;
      _visibleImageIndex = page.imageUrls.isEmpty
          ? 0
          : (pageIndex >= page.imageUrls.length
                ? page.imageUrls.length - 1
                : pageIndex);
      _refreshReaderPrefetchWindow(page, _visibleImageIndex);
      if (!_disposed) notifyListeners();
      if (isBook) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_isActiveRestore(ticket, pageUri: page.uri, isPaged: true)) return;
        _jumpToPage(page.uri, pageIndex, attempts: 10, ticket: ticket);
        _jumpPageOffset(
          page.uri,
          pageIndex,
          offset: pageOffset,
          attempts: 10,
          ticket: ticket,
        );
      });
      return;
    }

    final double? savedOffset = position != null && position.isScroll
        ? position.offset
        : null;
    _lastPersistedPosition = savedOffset == null ? null : position;
    _refreshReaderPrefetchWindow(page, restoreImageIndex ?? 0);
    void restoreScroll(Duration _) {
      if (!_isActiveRestore(ticket, pageUri: page.uri, isPaged: false)) return;
      // 等待有效布局再换算旧进度，避免用零尺寸下的临时偏移覆盖原位置。
      if (_emptyViewport) {
        WidgetsBinding.instance.addPostFrameCallback(restoreScroll);
        return;
      }
      final anchor = restoreAtEnd
          ? null
          : position?.anchor ??
                _legacyScrollAnchor(savedPosition, page.imageUrls.length);
      final index = anchor?.index ?? restoreImageIndex;
      if (!restoreAtEnd && savedOffset == 0) {
        _jumpToOffset(page.uri, 0, attempts: 10, ticket: ticket);
      } else if (index != null && page.imageUrls.isNotEmpty) {
        _jumpToImageIndex(
          page.uri,
          index.clamp(0, page.imageUrls.length - 1),
          attempts: 10,
          ticket: ticket,
          imageFraction: anchor?.fraction,
          alignment: restoreAtEnd
              ? 1
              : (preferredRestoreTarget == null &&
                        preferences.openingPosition == ReaderOpeningPosition.top
                    ? 0
                    : 0.5),
        );
      } else {
        _jumpToOffset(page.uri, savedOffset ?? 0, attempts: 10, ticket: ticket);
      }
      _scheduleVisibleIndexUpdate();
    }

    WidgetsBinding.instance.addPostFrameCallback(restoreScroll);
  }

  ReaderScrollAnchor? _legacyScrollAnchor(
    ReaderPosition? saved,
    int imageCount,
  ) {
    if (saved == null ||
        !saved.isScroll ||
        imageCount == 0 ||
        preferences.pageFit != ReaderPageFit.fitScreen ||
        preferences.showPageGap ||
        !scrollController.hasClients) {
      return null;
    }
    // 旧版无间隔适应屏幕固定为 8px 顶边距和 72% 屏高，每张图等高。
    final height = scrollController.position.viewportDimension;
    if (height <= 0) return null;
    final center = (saved.offset + height / 2 - 8) / (height * 0.72);
    // 先限定图片序号再计算比例，落在评论区的旧进度统一定位到末图底部。
    final index = center.floor().clamp(0, imageCount - 1);
    return (index: index, fraction: (center - index).clamp(0.0, 1.0));
  }

  bool _isActiveRestore(
    DeferredViewportTicket ticket, {
    required String pageUri,
    bool? isPaged,
  }) {
    return !_disposed &&
        restoreCoordinator.isActive(ticket) &&
        _page?.uri == pageUri &&
        (isPaged == null || this.isPaged == isPaged);
  }

  void _jumpToOffset(
    String pageUri,
    double offset, {
    required int attempts,
    required DeferredViewportTicket ticket,
  }) {
    if (!_isActiveRestore(ticket, pageUri: pageUri, isPaged: false)) return;
    if (!scrollController.hasClients ||
        (attempts > 0 && offset > scrollController.position.maxScrollExtent)) {
      if (attempts > 0) {
        Future<void>.delayed(
          const Duration(milliseconds: 250),
          () => _jumpToOffset(
            pageUri,
            offset,
            attempts: attempts - 1,
            ticket: ticket,
          ),
        );
      }
      return;
    }
    scrollController.jumpTo(
      offset.clamp(0, scrollController.position.maxScrollExtent).toDouble(),
    );
  }

  void _jumpToImageIndex(
    String pageUri,
    int imageIndex, {
    required int attempts,
    required DeferredViewportTicket ticket,
    required double alignment,
    double? imageFraction,
  }) {
    if (!_isActiveRestore(ticket, pageUri: pageUri, isPaged: false)) return;
    _scrollRestore = null;
    final BuildContext? itemContext = imageItemKeyFor(
      imageIndex,
    ).currentContext;
    final imageBox = _imageBox(itemContext);
    if (imageFraction != null) {
      _viewportAnchor = (index: imageIndex, fraction: imageFraction);
    }
    if (itemContext == null || imageBox == null) {
      double? offset = imageOffset?.call(imageIndex);
      if (offset != null && scrollController.hasClients) {
        int? anchor;
        RenderBox? box;
        for (final entry in _imageItemKeys.entries) {
          final item = _imageBox(entry.value.currentContext);
          if (item == null ||
              (anchor != null &&
                  (entry.key - imageIndex).abs() >=
                      (anchor - imageIndex).abs())) {
            continue;
          }
          anchor = entry.key;
          box = item;
        }
        if (anchor != null) {
          final RenderObject viewport = viewportKey.currentContext!
              .findRenderObject()!;
          offset +=
              scrollController.offset +
              box!.localToGlobal(Offset.zero, ancestor: viewport).dy -
              imageOffset!(anchor);
        }
        _viewportResizePending = imageFraction != null;
        scrollController.jumpTo(
          offset.clamp(0, scrollController.position.maxScrollExtent).toDouble(),
        );
      }
      if (attempts > 0) {
        if (imageFraction != null) {
          _scrollRestore = (waitingForImage: true, realign: null);
        }
        Future<void>.delayed(
          const Duration(milliseconds: 250),
          () => _jumpToImageIndex(
            pageUri,
            imageIndex,
            attempts: attempts - 1,
            ticket: ticket,
            alignment: alignment,
            imageFraction: imageFraction,
          ),
        );
      }
      return;
    }
    if (imageFraction != null) {
      final scroll = scrollController.position;
      final delta =
          _imageTop(imageBox) +
          imageBox.size.height * imageFraction -
          scroll.viewportDimension / 2;
      final target = (scroll.pixels + delta).clamp(0.0, scroll.maxScrollExtent);
      _applyingViewportAnchor = true;
      try {
        if ((target - scroll.pixels).abs() > 0.01) scroll.jumpTo(target);
      } finally {
        _applyingViewportAnchor = false;
        _viewportResizePending = false;
      }
      // 图片异步解码可能改变目标图或前面占位图的高度。
      _scrollRestore = (
        waitingForImage: !_imageAspectRatios.containsKey(
          _page!.imageUrls[imageIndex],
        ),
        realign: () => _jumpToImageIndex(
          pageUri,
          imageIndex,
          attempts: attempts,
          ticket: ticket,
          alignment: alignment,
          imageFraction: imageFraction,
        ),
      );
      return;
    }
    _viewportResizePending = false;
    Scrollable.ensureVisible(
      itemContext,
      duration: Duration.zero,
      alignment: alignment,
      alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
    );
  }

  void _jumpToPage(
    String pageUri,
    int pageIndex, {
    required int attempts,
    required DeferredViewportTicket ticket,
  }) {
    if (!_isActiveRestore(ticket, pageUri: pageUri, isPaged: true)) return;
    if (isBook) {
      handlePageChanged(pageIndex);
      return;
    }
    if (!pageController.hasClients) {
      if (attempts > 0) {
        Future<void>.delayed(
          const Duration(milliseconds: 250),
          () => _jumpToPage(
            pageUri,
            pageIndex,
            attempts: attempts - 1,
            ticket: ticket,
          ),
        );
      }
      return;
    }
    pageController.jumpToPage(pageIndex);
  }

  void _jumpPageOffset(
    String pageUri,
    int pageIndex, {
    required double? offset,
    required int attempts,
    required DeferredViewportTicket ticket,
  }) {
    if (!_isActiveRestore(ticket, pageUri: pageUri, isPaged: true)) return;
    final ScrollController? controller = _pagedScrollControllers[pageIndex];
    if (controller == null || !controller.hasClients) {
      if (attempts > 0) {
        Future<void>.delayed(
          const Duration(milliseconds: 250),
          () => _jumpPageOffset(
            pageUri,
            pageIndex,
            offset: offset,
            attempts: attempts - 1,
            ticket: ticket,
          ),
        );
      }
      return;
    }
    final center =
        offset == null &&
        preferences.openingPosition == ReaderOpeningPosition.center;
    final urls = _page!.imageUrls;
    if ((center || (offset ?? 0) > 0) &&
        preferences.pageFit == ReaderPageFit.fitWidth &&
        pageIndex < urls.length &&
        !_imageAspectRatios.containsKey(urls[pageIndex])) {
      // 图高未知时先按图宽记录原视口中心，解码期间旋转也能还原同一段。
      final centerInWidths = offset == null
          ? null
          : (offset + controller.position.viewportDimension / 2) / _fitWidth;
      _scrollRestore = (
        waitingForImage: true,
        realign: () {
          if (!_imageAspectRatios.containsKey(urls[pageIndex]) ||
              !controller.hasClients) {
            return;
          }
          _jumpPageOffset(
            pageUri,
            pageIndex,
            offset: centerInWidths == null
                ? null
                : centerInWidths * _fitWidth -
                      controller.position.viewportDimension / 2,
            attempts: attempts,
            ticket: ticket,
          );
        },
      );
      return;
    }
    _scrollRestore = null;
    final maxExtent = controller.position.maxScrollExtent;
    final target = offset ?? (center ? maxExtent * 0.5 : 0.0);
    controller.jumpTo(target.clamp(0.0, maxExtent));
  }

  // 单页长图的内容高度等于可滚动距离加视口高度。尺寸变化和翻回离屏页
  // 都会触发一次布局通知，始终用上次阅读的图内比例换算新位置。
  void alignPagedImage(int index) {
    final saved = _pagedPositions[index];
    final controller = _pagedScrollControllers[index];
    if (saved == null || controller == null || !controller.hasClients) return;
    final position = controller.position;
    final height = position.viewportDimension;
    final extent = position.maxScrollExtent;
    final target = ((extent + height) * saved.fraction - height / 2).clamp(
      0.0,
      extent,
    );
    _pagedPositions[index] = (offset: target, fraction: saved.fraction);
    if ((target - position.pixels).abs() < 0.01) return;
    _applyingViewportAnchor = true;
    try {
      controller.jumpTo(target);
    } finally {
      _applyingViewportAnchor = false;
    }
  }

  void _disposePagedScrollControllers() {
    final List<ScrollController> controllers = _pagedScrollControllers.values
        .toList(growable: false);
    _pagedScrollControllers.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final ScrollController controller in controllers) {
        controller.dispose();
      }
    });
  }

  void _replacePageController({required int initialPage}) {
    final PageController previousController = pageController;
    pageController = PageController(initialPage: initialPage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previousController.dispose();
    });
  }

  void _handleScroll() {
    final ReaderPageData? page = _page;
    if (page == null || !scrollController.hasClients || isPaged) {
      return;
    }
    if (!_applyingViewportAnchor) {
      _scrollRestore = null;
      if (!_viewportResizePending) _viewportAnchor = null;
    }
    final double currentOffset = scrollController.offset;
    if (_shouldScheduleScrollProgress(currentOffset)) {
      _lastScheduledProgressPosition = ReaderPosition.scroll(
        offset: currentOffset,
      );
      _scheduleProgressPersistence();
    }
    _scheduleVisibleIndexUpdate();
  }

  void handlePageChanged(int index) {
    if (_currentPageIndex == index) return;
    _scrollRestore = null;
    _clearViewportAnchor();
    final ReaderPageData? currentPage = _page;
    final int visibleImageIndex =
        currentPage != null && currentPage.imageUrls.isNotEmpty
        ? (index >= currentPage.imageUrls.length
              ? currentPage.imageUrls.length - 1
              : index)
        : index;
    _chapterBoundary.reset();
    _currentPageIndex = index;
    _visibleImageIndex = visibleImageIndex;
    if (currentPage != null) {
      _refreshReaderPrefetchWindow(currentPage, visibleImageIndex);
    }
    if (!_disposed) notifyListeners();
    _scheduleProgressPersistence();
    _restartAutoTurn();
  }

  void _handlePagedInnerScroll(int pageIndex) {
    final controller = _pagedScrollControllers[pageIndex];
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    final height = position.viewportDimension;
    if (!_applyingViewportAnchor && height > 0) {
      final offset = position.pixels.clamp(0.0, position.maxScrollExtent);
      if (offset == 0) {
        _pagedPositions.remove(pageIndex);
      } else {
        _pagedPositions[pageIndex] = (
          offset: offset,
          fraction: (offset + height / 2) / (position.maxScrollExtent + height),
        );
      }
    }
    if (pageIndex != _currentPageIndex) return;
    if (!_applyingViewportAnchor) _scrollRestore = null;
    if (_shouldSchedulePagedProgress(pageIndex, controller.offset)) {
      _lastScheduledProgressPosition = ReaderPosition.paged(
        pageIndex: pageIndex,
        pageOffset: controller.offset,
      );
      _scheduleProgressPersistence();
    }
  }

  void _scheduleVisibleIndexUpdate() {
    if (_visibleIndexUpdateQueued) return;
    _visibleIndexUpdateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibleIndexUpdateQueued = false;
      if (_disposed || isPaged) return;
      _updateVisibleImageIndex();
    });
  }

  bool _shouldScheduleScrollProgress(double offset) {
    final ReaderPosition? last =
        _lastScheduledProgressPosition ?? _lastPersistedPosition;
    if (last == null || !last.isScroll) return true;
    return (offset - last.offset).abs() >= _readerScrollProgressStep;
  }

  bool _shouldSchedulePagedProgress(int pageIndex, double pageOffset) {
    final ReaderPosition? last =
        _lastScheduledProgressPosition ?? _lastPersistedPosition;
    if (last == null || !last.isPaged || last.pageIndex != pageIndex) {
      return true;
    }
    return (pageOffset - last.pageOffset).abs() >= _readerPagedProgressStep;
  }

  // 整页对齐保留外层间隔，图内定位只测量实际图片区域。
  RenderBox? _imageBox(BuildContext? context) {
    final item = context?.findRenderObject();
    if (item is! RenderPadding) return null;
    final box = item.child;
    if (box == null || !box.attached || !box.hasSize || box.size.height <= 0) {
      return null;
    }
    return box;
  }

  double _imageTop(RenderBox box) => box
      .localToGlobal(Offset.zero, ancestor: RenderAbstractViewport.of(box))
      .dy;

  ReaderScrollAnchor? _imageAtCenter({bool changingLayout = false}) {
    final viewportHeight = scrollController.position.viewportDimension;
    if (viewportHeight <= 0) return null;
    final center = viewportHeight / 2;
    ReaderScrollAnchor? best;
    double bestDistance = double.infinity;
    _imageItemKeys.removeWhere((index, key) => key.currentContext == null);
    for (final entry in _imageItemKeys.entries) {
      final box = _imageBox(entry.value.currentContext);
      if (box == null) continue;
      final height = box.size.height;
      final dy = center - _imageTop(box);
      final within = dy.clamp(0.0, height);
      final distance = (dy - within).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        // 切换布局时短图仍整张居中，超过一屏的长图保留图内阅读位置。
        best = changingLayout && height <= viewportHeight
            ? null
            : (index: entry.key, fraction: within / height);
        if (distance == 0) break;
      }
    }
    return best;
  }

  ReaderPosition _scrollPosition({bool changingLayout = false}) {
    final offset = scrollController.offset;
    final anchor = _imageAtCenter(changingLayout: changingLayout);
    return ReaderPosition.scroll(offset: offset, anchor: anchor);
  }

  void _updateVisibleImageIndex() {
    if (!scrollController.hasClients) return;
    final bestIndex = _imageAtCenter()?.index ?? _visibleImageIndex;
    if (bestIndex == _visibleImageIndex) return;
    _visibleImageIndex = bestIndex;
    final ReaderPageData? currentPage = _page;
    if (currentPage != null) {
      _refreshReaderPrefetchWindow(currentPage, bestIndex);
    }
    if (!_disposed) notifyListeners();
  }

  void recordImageAspectRatio(String imageUrl, double aspectRatio) {
    if (_imageAspectRatios[imageUrl] == aspectRatio) return;
    final bool wasWide = isBookWide(_imageAspectRatios[imageUrl]);
    _imageAspectRatios[imageUrl] = aspectRatio;
    final realign = _scrollRestore?.realign;
    if (realign != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollRestore?.realign == realign) realign();
      });
    }
    if (isBook && wasWide != isBookWide(aspectRatio)) {
      _updateBookPages();
      if (!_bookTurning && !_disposed) notifyListeners();
    }
  }

  void startDoubleTapZoom(Offset fromCenter) {
    noteUserInteraction();
    _mutateZoom(() => _zoom.startDoubleTap(fromCenter));
  }

  void updateDoubleTapZoom(double progress) {
    _mutateZoom(() => _zoom.updateDoubleTap(progress));
  }

  void handlePinchZoomStart() {
    cancelTapGestures();
    noteUserInteraction();
    _mutateZoom(_zoom.startPinch);
  }

  void handlePinchZoomUpdate(double relativeScale) {
    _mutateZoom(() => _zoom.updatePinch(relativeScale));
  }

  void handlePinchZoomEnd() {
    _mutateZoom(_zoom.endPinch);
  }

  void panBy(Offset delta) {
    _mutateZoom(() => _zoom.panBy(delta));
  }

  void handleZoomedOverscroll(ReaderPageData page, double overscrollDy) {
    final bool hasPreviousChapter = page.prevHref.trim().isNotEmpty;
    final bool hasNextChapter = page.nextHref.trim().isNotEmpty;
    if (overscrollDy < -0.5 && hasNextChapter) {
      _chapterBoundary.clearPrevious();
      _chapterBoundary.addNextDistance(overscrollDy.abs());
    } else if (overscrollDy > 0.5 && hasPreviousChapter) {
      _chapterBoundary.clearNext();
      _chapterBoundary.addPreviousDistance(overscrollDy.abs());
    }
  }

  void handleZoomedPanEnd(ReaderPageData page) {
    if (previousChapterPullReady) {
      unawaited(triggerPreviousChapter(page));
    } else if (nextChapterPullReady) {
      unawaited(triggerNextChapter(page));
    } else {
      _chapterBoundary.clearPrevious();
      _chapterBoundary.clearNext();
    }
  }

  Future<void> triggerPreviousChapter(ReaderPageData page) {
    return _chapterBoundary.triggerPrevious(page);
  }

  Future<void> triggerNextChapter(ReaderPageData page) {
    return _chapterBoundary.triggerNext(page);
  }

  void handleChapterPull(
    ScrollNotification notification, {
    required ReaderPageData page,
    required ScrollController controller,
    Axis axis = Axis.vertical,
  }) {
    _chapterBoundary.handlePull(
      notification,
      page: page,
      controller: controller,
      controllerAtTop: _scrollControllerAtTop,
      controllerAtBottom: _scrollControllerAtBottom,
      axis: axis,
    );
  }

  Future<void> loadComments(ReaderPageData page, {bool append = false}) {
    return _comments.load(page, append: append);
  }

  Future<void> submitComment(ReaderPageData page) {
    return _comments.submit(page);
  }

  void resetZoom() {
    cancelTapGestures();
    _mutateZoom(_zoom.reset);
  }

  void _mutateZoom(bool Function() mutation) {
    final bool wasLocked = _zoom.isLocked;
    final bool changed = mutation();
    if (changed && !_disposed) {
      // 只有影响布局/手势结构的状态翻转才重建整棵树，其余只重绘变换层。
      if (wasLocked != _zoom.isLocked) {
        notifyListeners();
      } else {
        _gestureFrame.ping();
      }
    }
    _handleZoomLockChanged(wasLocked);
  }

  void _handleZoomLockChanged(bool wasLocked) {
    final bool isLocked = isZoomGestureLocked;
    if (wasLocked == isLocked) return;
    if (isLocked) {
      _autoTurnTimer?.cancel();
      _chapterBoundary.reset();
      hideChapterControls();
      return;
    }
    _restartAutoTurn();
  }

  bool _scrollControllerAtBottom(
    ScrollController controller, {
    double tolerance = 1,
  }) {
    if (!controller.hasClients) return false;
    return controller.position.maxScrollExtent - controller.position.pixels <=
        tolerance;
  }

  bool _scrollControllerAtTop(
    ScrollController controller, {
    double tolerance = 1,
  }) {
    if (!controller.hasClients) return false;
    return controller.position.pixels - controller.position.minScrollExtent <=
        tolerance;
  }

  void _handleVolumeKeyAction(ReaderVolumeKeyAction action) {
    if (_page == null ||
        !preferences.useVolumeKeysForPaging ||
        isZoomGestureLocked) {
      return;
    }
    switch (action) {
      case ReaderVolumeKeyAction.previous:
        unawaited(stepBackward());
      case ReaderVolumeKeyAction.next:
        unawaited(stepForward());
    }
  }

  void _scheduleProgressPersistence() {
    _progressDebounce?.cancel();
    _progressDebounce = Timer(const Duration(milliseconds: 900), () {
      _progressDebounce = null;
      unawaited(_persistCurrentProgress());
    });
  }

  Future<void> _persistCurrentProgress() async {
    final ReaderPageData? page = _page;
    if (page == null) return;
    // 快速返回也要等本章已读记录写完，但不把占位图的偏移写成阅读进度。
    if (_loadingPosition ||
        _scrollRestore?.waitingForImage == true ||
        _emptyViewport) {
      await _chapterVisit;
      return;
    }
    final ReaderPosition position;
    if (isPaged) {
      position = ReaderPosition.paged(
        pageIndex: _currentPageIndex,
        pageOffset: isBook ? 0 : _pagedOffsetFor(_currentPageIndex),
      );
    } else {
      if (!scrollController.hasClients) return;
      position = _scrollPosition();
    }
    _lastScheduledProgressPosition = position;
    await _writeProgress(page, position);
  }

  // 写入失败不能阻塞返回或换章。连续失败只提示一次，后续滚动和退出仍会尝试保存。
  Future<void> _writeProgress(
    ReaderPageData page, [
    ReaderPosition? position,
  ]) async {
    try {
      if (position == null) {
        await progressStore.markChapterOpened(
          catalogHref: page.catalogHref,
          chapterHref: page.uri,
        );
      } else {
        await progressStore.writePosition(
          position,
          catalogHref: page.catalogHref,
          chapterHref: page.uri,
        );
      }
    } catch (_) {
      if (_disposed || _page?.uri != page.uri) return;
      if (identical(_lastScheduledProgressPosition, position)) {
        _lastScheduledProgressPosition = null;
      }
      if (!_progressWriteFailed) onShowMessage('阅读进度保存失败');
      _progressWriteFailed = true;
      return;
    }
    if (_page?.uri != page.uri) return;
    _progressWriteFailed = false;
    if (position != null) _lastPersistedPosition = position;
  }

  void _handlePreferencesChanged() {
    final ReaderPreferences previousPreferences =
        _lastObservedPreferences ?? preferences;
    final ReaderPreferences nextPreferences = preferences;
    if (_disposed || identical(previousPreferences, nextPreferences)) return;
    _syncReaderControls(nextPreferences);
    if (previousPreferences.showBattery != nextPreferences.showBattery) {
      _syncBatterySubscription();
    }

    final ReaderPageData? page = _page;
    final bool loading = _loadingPosition;
    if (previousPreferences.doubleTapZoom && !nextPreferences.doubleTapZoom) {
      resetZoom();
    }
    final bool requiresReaderRestore =
        previousPreferences.bookMode != nextPreferences.bookMode ||
        previousPreferences.readingDirection !=
            nextPreferences.readingDirection ||
        previousPreferences.pageFit != nextPreferences.pageFit ||
        (!isBook &&
            previousPreferences.showPageGap != nextPreferences.showPageGap) ||
        previousPreferences.openingPosition !=
            nextPreferences.openingPosition ||
        previousPreferences.showChapterComments !=
            nextPreferences.showChapterComments;
    final readerRestoreTarget =
        requiresReaderRestore && page != null && !loading
        ? captureCurrentRestoreTarget(page, preferences: previousPreferences)
        : null;
    notifyListeners();
    if (requiresReaderRestore && page != null && !loading) {
      _handlePageLoaded(
        page,
        previousUri: page.uri,
        forceRestore: true,
        preferredRestoreTarget: readerRestoreTarget,
      );
      return;
    }
    if (previousPreferences.autoPageTurnSeconds !=
        nextPreferences.autoPageTurnSeconds) {
      _restartAutoTurn();
    }
  }
}

class _GestureFrameNotifier extends ChangeNotifier {
  void ping() => notifyListeners();
}
