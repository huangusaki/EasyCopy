import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart'
    show
        Drag,
        DragStartBehavior,
        GestureBinding,
        PointerDeviceKind,
        PointerScrollEvent,
        PointerSignalEvent,
        kDoubleTapSlop;
import 'package:flutter/material.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/models/chapter_comment.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/reader/dependencies.dart';
import 'package:reader/reader/internal/reader_book_layout.dart';
import 'package:reader/reader/internal/reader_comment_layout.dart';
import 'package:reader/reader/internal/reader_status_layout.dart';
import 'package:reader/reader/reader_book.dart';
import 'package:reader/reader/reader_controller.dart';
import 'package:reader/reader/reader_image.dart';
import 'package:reader/reader/reader_pinch_zoom.dart';
import 'package:reader/reader/reader_progress_seek_bar.dart';
import 'package:reader/reader/reader_sheet_swipe_dismiss.dart';
import 'package:reader/reader/reader_status_label.dart';
import 'package:reader/services/app_preferences_controller.dart';
import 'package:reader/services/chinese_converter.dart';
import 'package:reader/services/image_cache.dart';
import 'package:reader/services/local_comic.dart';
import 'package:reader/services/local_image_provider.dart';
import 'package:reader/services/reader_comment_utils.dart';
import 'package:reader/services/reader_history_recorder.dart';
import 'package:reader/utils/platform_capabilities.dart';
import 'package:reader/widgets/responsive_layout.dart';
import 'package:reader/widgets/settings_ui.dart';
import 'package:reader/widgets/top_notice.dart';

part 'reader_screen/chapter_boundary.dart';
part 'reader_screen/comment_cloud.dart';
part 'reader_screen/settings_sheet.dart';

const Duration _readerExitFadeDuration = Duration(milliseconds: 220);
const Duration _doubleTapWindow = Duration(milliseconds: 220);
const double _uiToggleInsetRatio = 0.075;
const double _tapTurnSideZoneRatio = 0.33;
const double _settingsDismissDistance = 72;
const double _instantPageSwipeDistance = 72;
const double _instantPageSwipeVelocity = 220;

/// 桌面端把鼠标补进可拖拽设备。
///
/// Flutter 默认的 [MaterialScrollBehavior.dragDevices] 只含触摸／触控笔／触控板，
/// 不含鼠标，所以 Windows 上按住左键拖动阅读器是完全没反应的——只能滚轮。
/// 只覆盖 dragDevices，滚动条等其它行为沿用 Material 默认。
class _ReaderMouseDragScrollBehavior extends MaterialScrollBehavior {
  const _ReaderMouseDragScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => <PointerDeviceKind>{
    ...super.dragDevices,
    PointerDeviceKind.mouse,
  };
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    required this.services,
    required this.page,
    required this.isExitTransitionActive,
    required this.onRequestChapterNavigation,
    required this.onRequestAuth,
    required this.onLogoutForExpiredSession,
    required this.onResolveHistoryCover,
    this.openAtEnd = false,
    this.onOpenAtEndConsumed,
    super.key,
  });

  final ReaderPageData page;
  final ReaderScreenServices services;
  final bool isExitTransitionActive;
  final ReaderChapterNavigationCallback onRequestChapterNavigation;
  final Future<void> Function() onRequestAuth;
  final Future<void> Function() onLogoutForExpiredSession;
  final ResolveReaderHistoryCover onResolveHistoryCover;

  /// 本章打开后定位末页。
  final bool openAtEnd;

  /// 清除末页定位意图。
  final VoidCallback? onOpenAtEndConsumed;

  @override
  State<ReaderScreen> createState() => ReaderScreenState();
}

class ReaderScreenState extends State<ReaderScreen>
    with SingleTickerProviderStateMixin {
  late final ReaderController _controller;
  late final AnimationController _doubleTapZoom;
  Timer? _singleTapTimer;
  late TapUpDetails _firstTap;
  final GlobalKey _scrollCommentKey = GlobalKey();
  final FocusNode commentFocus = FocusNode();
  final ScrollController _settingsSheetScrollController = ScrollController();
  GlobalKey<ReaderBookState> _bookKey = GlobalKey<ReaderBookState>();
  double _instantPageDragDx = 0;
  int _networkImageRevision = 0;
  bool _userScrolling = false;
  StreamSubscription<bool>? _statusBarSubscription;
  bool _statusBarVisible = false;
  List<Rect> _displayCutouts = const <Rect>[];
  Object? _displayCutoutMetricsKey;
  int _displayCutoutRequestId = 0;

  ReaderController get controller => _controller;

  void retryNetworkImages() => setState(() => _networkImageRevision++);

  @override
  void initState() {
    super.initState();
    _controller = ReaderController(
      preferencesController: widget.services.preferencesController,
      progressStore: widget.services.progressStore,
      platformBridge: widget.services.platformBridge,
      apiClient: widget.services.apiClient,
      session: widget.services.session,
      historyRecorder: ReaderHistoryRecorder(
        resolveCoverUrl: widget.onResolveHistoryCover,
        localLibraryStore: widget.services.localLibraryStore,
        session: widget.services.session,
      ),
      onRequestChapterNavigation: widget.onRequestChapterNavigation,
      onRequestAuth: widget.onRequestAuth,
      onLogoutForExpiredSession: widget.onLogoutForExpiredSession,
      onShowMessage: _showNotice,
      cancelTapGestures: _cancelTapGestures,
    );
    _doubleTapZoom =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 180),
        )..addListener(() {
          _controller.updateDoubleTapZoom(
            Curves.easeOutCubic.transform(_doubleTapZoom.value),
          );
        });
    _controller.attachPlatformSubscriptions();
    if (_controller.platformBridge.isAndroidSupported) {
      _statusBarSubscription = _controller.platformBridge.statusBarVisibility
          .listen((visible) {
            if (visible != _statusBarVisible) {
              setState(() => _statusBarVisible = visible);
            }
          });
    }
    _controller.imageOffset = (int index) =>
        _estimateOffsetForImage(context, widget.page, index);
    _controller.turnBook = (int index) async {
      await _bookKey.currentState?.turnTo(_controller.bookIndexFor(index));
    };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _controller.setPage(widget.page, openAtEnd: widget.openAtEnd);
      _consumeOpenAtEndIntent();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    _controller.setViewport(
      size,
      fitWidth: math.min(
        size.width,
        wideReaderMaxWidth(context, ReaderPageFit.fitWidth),
      ),
    );
    if (_controller.platformBridge.isAndroidSupported) {
      _syncDisplayCutouts(size);
    }
  }

  void _syncDisplayCutouts(Size size) {
    // Flutter 与本帧视口一同下发逻辑坐标，优先于缓存和异步原生查询。
    final cutouts = <Rect>[
      for (final feature in MediaQuery.displayFeaturesOf(context))
        if (feature.type == ui.DisplayFeatureType.cutout &&
            !feature.bounds.isEmpty)
          feature.bounds,
    ];
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    if (cutouts.isNotEmpty || size.isEmpty || devicePixelRatio <= 0) {
      _displayCutoutRequestId++;
      _displayCutoutMetricsKey = null;
      _displayCutouts = cutouts;
      return;
    }
    final bridge = _controller.platformBridge;
    final metricsKey = (
      size,
      MediaQuery.viewPaddingOf(context),
      devicePixelRatio,
    );
    if (_displayCutoutMetricsKey == metricsKey) {
      return;
    }
    _displayCutoutMetricsKey = metricsKey;
    _displayCutouts = bridge.cachedDisplayCutoutRects(metricsKey) ?? const [];
    final int requestId = ++_displayCutoutRequestId;
    unawaited(
      bridge
          .loadDisplayCutoutRects(
            cacheKey: metricsKey,
            devicePixelRatio: devicePixelRatio,
          )
          .then((List<Rect> rects) {
            if (!mounted || requestId != _displayCutoutRequestId) {
              return;
            }
            if (!listEquals(_displayCutouts, rects)) {
              setState(() => _displayCutouts = rects);
            }
          }),
    );
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isExitTransitionActive && !oldWidget.isExitTransitionActive) {
      _controller.resetZoom();
    }
    if (!identical(oldWidget.page, widget.page)) {
      if (oldWidget.page.uri != widget.page.uri) {
        _bookKey = GlobalKey<ReaderBookState>();
      }
      _controller.setPage(
        widget.page,
        previousUri: oldWidget.page.uri,
        openAtEnd: widget.openAtEnd,
      );
      _consumeOpenAtEndIntent();
    }
  }

  void _consumeOpenAtEndIntent() {
    // 阅读器切换到新章节后，无论本次是否使用了 openAtEnd，都通知上层清除
    // 这个一次性意图：避免加载失败 / 被其它导航打断 / 经目录等入口再次打开
    // 同一章节时，残留的 key 误判 openAtEnd 直接跳到末页。
    widget.onOpenAtEndConsumed?.call();
  }

  @override
  void dispose() {
    _statusBarSubscription?.cancel();
    _singleTapTimer?.cancel();
    _doubleTapZoom.dispose();
    commentFocus.dispose();
    _settingsSheetScrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _showNotice(String message) {
    if (!mounted) return;
    TopNotice.show(context, message, tone: TopNotice.toneForMessage(message));
  }

  Size get _viewportSize => _controller.viewportKey.currentContext!.size!;

  void _cancelTapGestures() {
    _singleTapTimer?.cancel();
    _doubleTapZoom.stop();
  }

  bool get _canHandleTap =>
      mounted &&
      !widget.isExitTransitionActive &&
      !_controller.isSettingsOpen &&
      !_controller.isNextChapterLoading &&
      !_controller.isScaleGestureActive;

  bool _isCommentTap(Offset position) {
    if (_controller.isPaged) {
      return _controller.currentPageIndex >= widget.page.imageUrls.length;
    }
    // 条漫的末图和评论可能同时可见，按实际点击位置判断。
    final box =
        _scrollCommentKey.currentContext?.findRenderObject() as RenderBox?;
    return box != null && box.size.contains(box.globalToLocal(position));
  }

  void _handleTapUp(TapUpDetails tap) {
    if (!_canHandleTap) return;
    if (!_controller.preferences.doubleTapZoom) {
      _handleSingleTap(tap);
      return;
    }
    // 只合并手势识别已确认的点击，缩短单击翻页和菜单的等待时间。
    if (_singleTapTimer?.isActive ?? false) {
      _singleTapTimer!.cancel();
      if (tap.kind == _firstTap.kind &&
          (tap.localPosition - _firstTap.localPosition).distance <=
              kDoubleTapSlop) {
        if (!_controller.isZoomGestureLocked &&
            (_isCommentTap(_firstTap.globalPosition) ||
                _isCommentTap(tap.globalPosition))) {
          return;
        }
        _controller.startDoubleTapZoom(
          tap.localPosition - _viewportSize.center(Offset.zero),
        );
        _doubleTapZoom.forward(from: 0);
        return;
      }
      _handleSingleTap(_firstTap);
      if (!_canHandleTap) return;
    }
    _firstTap = tap;
    _singleTapTimer = Timer(_doubleTapWindow, () => _handleSingleTap(tap));
  }

  void _handleSingleTap(TapUpDetails details) {
    if (!_canHandleTap || _controller.isZoomGestureLocked) return;
    final Size(:width, :height) = _viewportSize;
    final double dx = details.localPosition.dx;
    final double dy = details.localPosition.dy;
    final ReaderPreferences preferences = _controller.preferences;

    if (preferences.tapToTurnPage) {
      final double sideZoneWidth = width * _tapTurnSideZoneRatio;
      if (dx <= sideZoneWidth) {
        _handleTapPageTurn(tappedLeft: true);
        return;
      }
      if (dx >= width - sideZoneWidth) {
        _handleTapPageTurn(tappedLeft: false);
        return;
      }
      _handleReaderMenuTap(dy <= height * 0.5);
      return;
    }

    final double uiToggleInsetWidth = width * _uiToggleInsetRatio;
    if (dx <= uiToggleInsetWidth || dx >= width - uiToggleInsetWidth) {
      return;
    }
    _handleReaderMenuTap(dy <= height * 0.5);
  }

  void _handleReaderMenuTap(bool isTopHalf) {
    if (isTopHalf) {
      _controller.hideChapterControls();
      unawaited(_showReaderSettingsSheet());
      return;
    }
    _controller.toggleChapterControls();
  }

  void _handleTapPageTurn({required bool tappedLeft}) {
    _controller.hideChapterControls();
    final bool isRightToLeft =
        _controller.preferences.readingDirection ==
        ReaderReadingDirection.rightToLeft;
    _turnPage(isRightToLeft ? tappedLeft : !tappedLeft);
  }

  void _turnPage(bool forward) {
    unawaited(forward ? _controller.stepForward() : _controller.stepBackward());
  }

  Future<void> _showReaderSettingsSheet() async {
    if (_controller.isSettingsOpen) return;
    _controller.setSettingsSheetOpen(true);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: false,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: _buildReaderSettingsSheet,
    );
    if (mounted) _controller.setSettingsSheetOpen(false);
  }

  Widget _buildReaderOverlay(BuildContext context, ReaderPageData page) {
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    final ReaderPreferences preferences = _controller.preferences;
    final bool showBattery =
        _controller.platformBridge.isAndroidSupported &&
        preferences.showBattery;
    final bool showClock = preferences.showClock;
    final bool showProgress = preferences.showProgress;
    final bool hasStatusLabels = showBattery || showClock || showProgress;
    return IgnorePointer(
      child: Stack(
        children: <Widget>[
          if (hasStatusLabels)
            Positioned.fill(
              child: CustomMultiChildLayout(
                delegate: ReaderStatusOverlayLayoutDelegate(
                  viewPadding: viewPadding,
                  fullscreen: preferences.fullscreen && !_statusBarVisible,
                  displayCutouts: _displayCutouts,
                  isIOS:
                      _controller.platformBridge.isIOSSupported &&
                      !PlatformCapabilities.isIPad,
                ),
                children: <Widget>[
                  if (showBattery)
                    LayoutId(
                      id: ReaderStatusSlot.battery,
                      child: ValueListenableBuilder<int?>(
                        valueListenable: _controller.batteryLevel,
                        builder: (context, batteryLevel, _) =>
                            ReaderStatusLabel(
                              label: batteryLevel == null
                                  ? '--%'
                                  : '$batteryLevel%',
                              icon: Icons.bolt_rounded,
                              fontSize: 14,
                            ),
                      ),
                    ),
                  if (showClock)
                    LayoutId(
                      id: ReaderStatusSlot.clock,
                      child: const _ReaderClockLabel(),
                    ),
                  if (showProgress)
                    LayoutId(
                      id: ReaderStatusSlot.progress,
                      child: ReaderStatusLabel(
                        label: _readerPageCountLabel(page),
                        fontSize: 15,
                      ),
                    ),
                ],
              ),
            ),
          if (page.nextHref.trim().isNotEmpty) _buildNextChapterCue(),
        ],
      ),
    );
  }

  int _displayImageIndex(int imageCount) {
    final index = _controller.isPaged
        ? _controller.currentPageIndex
        : _controller.visibleImageIndex;
    return index.clamp(0, imageCount - 1);
  }

  String _readerPageCountLabel(ReaderPageData page) {
    if (page.imageUrls.isEmpty) return '--/--';
    final int visibleIndex = _displayImageIndex(page.imageUrls.length);
    if (_controller.isBook &&
        _controller.currentPageIndex < page.imageUrls.length) {
      final BookSpread spread =
          _controller.bookPages[_controller.bookIndexFor(visibleIndex)];
      final int first = spread.start + 1;
      final int last = spread.end;
      return '${first == last ? first : '$first–$last'}/${page.imageUrls.length}';
    }
    return '${visibleIndex + 1}/${page.imageUrls.length}';
  }

  Widget _buildReaderChapterControls(
    BuildContext context,
    ReaderPageData page,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final int imageCount = page.imageUrls.length;
    return AppSurfaceCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (imageCount > 1) ...<Widget>[
            ReaderProgressSeekBar(
              currentIndex: _displayImageIndex(imageCount),
              totalCount: imageCount,
              onInteraction: () {
                _controller.noteUserInteraction();
                _controller.cancelAutoTurn();
              },
              onSeek: (int index) =>
                  _seekReaderToImageIndex(context, page, index),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: <Widget>[
              Expanded(
                child: FilledButton.tonal(
                  onPressed: page.prevHref.isEmpty ? null : goToPreviousChapter,
                  child: const Text('上一话'),
                ),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 88, maxWidth: 120),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (page.chapterTitle.isNotEmpty)
                      Text(
                        ChineseConverter.instance.convert(page.chapterTitle),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colorScheme.onSurface.withValues(alpha: 0.66),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: page.nextHref.isEmpty ? null : goToNextChapter,
                  child: const Text('下一话'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void goToNextChapter() {
    unawaited(_controller.triggerNextChapter(widget.page));
  }

  void goToPreviousChapter() {
    unawaited(_controller.triggerPreviousChapter(widget.page));
  }

  void _seekReaderToImageIndex(
    BuildContext context,
    ReaderPageData page,
    int imageIndex,
  ) {
    if (_controller.isZoomGestureLocked || page.imageUrls.isEmpty) return;
    _bookKey.currentState?.cancelTurn();
    final int clampedIndex = imageIndex.clamp(0, page.imageUrls.length - 1);
    final double estimatedOffset = _controller.isPaged
        ? 0
        : _estimateOffsetForImage(context, page, clampedIndex);
    _controller.seekToImageIndex(
      page: page,
      imageIndex: clampedIndex,
      estimatedScrollOffset: estimatedOffset,
    );
    _controller.restartAutoTurnAfterScroll();
  }

  ({double top, double gap, BoxConstraints bounds, double? fixedHeight})
  _scrollImageLayout(BuildContext context) {
    final preferences = _controller.preferences;
    final showGap = preferences.showPageGap;
    final screenHeight = preferences.pageFit == ReaderPageFit.fitScreen
        ? MediaQuery.sizeOf(context).height * 0.72
        : null;
    // 无间隔时只限制最大高度，短图按实际比例收紧，避免上下留白。
    return (
      top: preferences.fullscreen && showGap ? 0.0 : 8.0,
      gap: showGap ? 10.0 : 0.0,
      bounds: BoxConstraints(
        maxWidth: wideReaderMaxWidth(context, preferences.pageFit),
        maxHeight: screenHeight ?? double.infinity,
      ),
      fixedHeight: showGap ? screenHeight : null,
    );
  }

  double _estimateOffsetForImage(
    BuildContext context,
    ReaderPageData page,
    int imageIndex,
  ) {
    final layout = _scrollImageLayout(context);
    if (layout.fixedHeight case final height?) {
      return layout.top + (height + layout.gap) * imageIndex;
    }

    double offset = layout.top;
    final contentWidth = layout.bounds.constrainWidth(
      MediaQuery.sizeOf(context).width,
    );
    final Map<String, double> aspectRatios = _controller.imageAspectRatios;
    for (int index = 0; index < imageIndex; index += 1) {
      final ratio = aspectRatios[page.imageUrls[index]] ?? 0.72;
      offset +=
          layout.bounds.constrainHeight(contentWidth / ratio) + layout.gap;
    }
    return offset;
  }

  Widget _buildChapterControlsOverlay(
    BuildContext context,
    ReaderPageData page,
  ) {
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    final ReaderPreferences preferences = _controller.preferences;
    final double horizontalPadding = preferences.showPageGap ? 12 : 0;
    final double bottomPadding =
        (viewPadding.bottom > 0 ? viewPadding.bottom : 0) + 12;
    return Positioned(
      left: viewPadding.left + horizontalPadding,
      right: viewPadding.right + horizontalPadding,
      bottom: bottomPadding,
      child: IgnorePointer(
        ignoring: !_controller.isChapterControlsVisible,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeOutCubic,
          transitionBuilder: (child, animation) => SlideTransition(
            position: Tween(
              begin: const Offset(0, 1.08),
              end: Offset.zero,
            ).animate(animation),
            child: FadeTransition(opacity: animation, child: child),
          ),
          child: _controller.isChapterControlsVisible
              ? Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: usesWideLayout(context)
                          ? kWideReaderControlsMaxWidth
                          : double.infinity,
                    ),
                    child: _buildReaderChapterControls(context, page),
                  ),
                )
              : null,
        ),
      ),
    );
  }

  Widget _buildReaderScrollableContent(
    BuildContext context,
    ReaderPageData page,
  ) {
    final ReaderPreferences preferences = _controller.preferences;
    final bool showGap = preferences.showPageGap;
    final layout = _scrollImageLayout(context);
    final bool showCommentTail = _controller.shouldShowCommentTailPage(page);
    final ScrollPhysics scrollPhysics = _controller.isZoomGestureLocked
        ? const NeverScrollableScrollPhysics()
        : const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics());
    return NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification notification) {
        _handleScrollLifecycle(notification);
        if (!_controller.isZoomGestureLocked) {
          _controller.handleChapterPull(
            notification,
            page: page,
            controller: _controller.scrollController,
          );
        }
        if (_isUserDrivenScrollNotification(notification)) {
          _controller.noteUserInteraction();
        }
        return false;
      },
      child: ListView.builder(
        key: ValueKey<String>(
          'reader-scroll-${page.uri}-${preferences.pageFit.name}-$showGap-$showCommentTail',
        ),
        controller: _controller.scrollController,
        physics: scrollPhysics,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.only(top: layout.top, bottom: 16),
        itemCount: page.imageUrls.length + (showCommentTail ? 1 : 0),
        itemBuilder: (BuildContext context, int index) {
          if (index >= page.imageUrls.length) {
            return _buildReaderCommentTailPage(context, page);
          }
          return Padding(
            key: _controller.imageItemKeyFor(index),
            padding: EdgeInsets.only(bottom: layout.gap),
            child: Center(
              child: ConstrainedBox(
                constraints: layout.bounds,
                child: _buildReaderImageFrame(
                  context,
                  page: page,
                  imageUrl: page.imageUrls[index],
                  viewportHeight: layout.fixedHeight,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBook(BuildContext context, ReaderPageData page) {
    final ReaderPreferences prefs = _controller.preferences;
    final int count = page.imageUrls.length;
    final List<BookSpread> pages = _controller.bookPages;
    final int index = _controller.bookIndexFor(_controller.currentPageIndex);
    final int end = pages[index].end;
    final bool reverse =
        prefs.readingDirection == ReaderReadingDirection.rightToLeft;
    return SafeArea(
      top: !prefs.fullscreen,
      bottom: !prefs.fullscreen,
      child: Padding(
        padding: EdgeInsets.all(prefs.showPageGap ? 8 : 0),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // Resolve only the next two images and reuse their decoded cache.
            Offstage(
              child: SizedBox(
                height: 1,
                child: Row(
                  children: <Widget>[
                    for (int i = end; i < math.min(end + 2, count); i++)
                      Expanded(
                        child: _buildReaderImageFrame(
                          context,
                          page: page,
                          imageUrl: page.imageUrls[i],
                          viewportHeight: 1,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            ReaderBook(
              key: _bookKey,
              index: index,
              pages: pages,
              reverse: reverse,
              enabled:
                  !_controller.isZoomGestureLocked &&
                  !_controller.isNextChapterLoading,
              animate: !prefs.disablePageTransitionAnimation,
              onStart: () {
                _singleTapTimer?.cancel();
                _controller.beginBookTurn();
              },
              onEnd: _controller.endBookTurn,
              onChanged: (int index) =>
                  _controller.handlePageChanged(pages[index].start),
              onEdge: _turnPage,
              pageBuilder: (BuildContext context, int index, bool? right) {
                final BookSpread spread = pages[index];
                final int side = right != null && right != reverse ? 1 : 0;
                return LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    if (spread.start == count &&
                        _controller.shouldShowCommentTailPage(page)) {
                      return side == 0
                          ? _buildReaderCommentTailPage(
                              context,
                              page,
                              minHeight: constraints.maxHeight,
                            )
                          : const SizedBox.expand();
                    }
                    final int image = spread.start + side;
                    if (image >= spread.end) return const SizedBox.expand();
                    return _buildReaderImageFrame(
                      context,
                      page: page,
                      imageUrl: page.imageUrls[image],
                      viewportHeight: constraints.maxHeight,
                      fit: BoxFit.contain,
                      alignment: right == null
                          ? Alignment.center
                          : right
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      color: ReaderBook.paper,
                    );
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReaderPagedContent(BuildContext context, ReaderPageData page) {
    final ReaderPreferences preferences = _controller.preferences;
    final bool reverse =
        preferences.readingDirection == ReaderReadingDirection.rightToLeft;
    final double topPadding = preferences.fullscreen && preferences.showPageGap
        ? 0
        : 8;
    final int pageCount = _controller.readerPagedPageCount(page);
    final bool showCommentTail = pageCount > page.imageUrls.length;
    final bool hasNextChapter = page.nextHref.trim().isNotEmpty;
    final bool hasPreviousChapter = page.prevHref.trim().isNotEmpty;
    final bool instantPageSwitch = preferences.disablePageTransitionAnimation;
    final ScrollPhysics pagePhysics =
        _controller.isZoomGestureLocked || instantPageSwitch
        ? const NeverScrollableScrollPhysics()
        : const BouncingScrollPhysics();
    final Widget pageView = PageView.builder(
      key: ValueKey<String>(
        'reader-paged-${page.uri}-${preferences.readingDirection.name}-${preferences.pageFit.name}-${preferences.showPageGap}-$showCommentTail',
      ),
      controller: _controller.pageController,
      physics: pagePhysics,
      reverse: reverse,
      itemCount: pageCount,
      onPageChanged: _controller.handlePageChanged,
      itemBuilder: (BuildContext context, int index) {
        final bool isCommentPage = index >= page.imageUrls.length;
        return LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget pageBody = isCommentPage
                ? _buildReaderCommentTailPage(
                    context,
                    page,
                    minHeight: constraints.maxHeight,
                  )
                : _buildReaderPagedPageBody(
                    context,
                    page: page,
                    imageUrl: page.imageUrls[index],
                    constraints: constraints,
                  );
            final Widget wrappedBody = isCommentPage
                ? pageBody
                : NotificationListener<ScrollNotification>(
                    onNotification: (ScrollNotification notification) {
                      _handleScrollLifecycle(notification);
                      if (_isUserDrivenScrollNotification(notification)) {
                        _controller.noteUserInteraction();
                      }
                      return false;
                    },
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (_) {
                        _controller.alignPagedImage(index);
                        return false;
                      },
                      child: SingleChildScrollView(
                        controller: _controller.pagedScrollControllerFor(index),
                        physics: _controller.isZoomGestureLocked
                            ? const NeverScrollableScrollPhysics()
                            : const BouncingScrollPhysics(),
                        child: pageBody,
                      ),
                    ),
                  );
            return Padding(
              padding: preferences.showPageGap
                  ? EdgeInsets.only(top: topPadding, bottom: 8)
                  : EdgeInsets.zero,
              child: wrappedBody,
            );
          },
        );
      },
    );
    return NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification notification) {
        _handleScrollLifecycle(notification);
        final bool isLastReaderPage =
            _controller.currentPageIndex >= pageCount - 1;
        final bool isFirstReaderPage = _controller.currentPageIndex <= 0;
        if (!_controller.isZoomGestureLocked &&
            ((isLastReaderPage && hasNextChapter) ||
                (isFirstReaderPage && hasPreviousChapter))) {
          _controller.handleChapterPull(
            notification,
            page: page,
            controller: _controller.pageController,
            axis: Axis.horizontal,
          );
        }
        if (_isUserDrivenScrollNotification(notification)) {
          _controller.noteUserInteraction();
        }
        return false;
      },
      child: pageView,
    );
  }

  void _handleInstantPageSwipe(DragEndDetails details) {
    final double dragDx = _instantPageDragDx;
    _instantPageDragDx = 0;
    if (_controller.isZoomGestureLocked) {
      return;
    }
    final double velocity = details.primaryVelocity ?? 0;
    final bool isFling = velocity.abs() >= _instantPageSwipeVelocity;
    final bool isDrag = dragDx.abs() >= _instantPageSwipeDistance;
    final double direction = isFling ? velocity : dragDx;
    if (!isFling && !isDrag) {
      return;
    }
    final reverse =
        _controller.preferences.readingDirection ==
        ReaderReadingDirection.rightToLeft;
    _turnPage(reverse ? direction > 0 : direction < 0);
  }

  Widget _buildReaderImageFrame(
    BuildContext context, {
    required ReaderPageData page,
    required String imageUrl,
    double? viewportHeight,
    BoxFit? fit,
    Alignment alignment = Alignment.center,
    Color? color,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ReaderPreferences preferences = _controller.preferences;
    final bool showGap = preferences.showPageGap;
    fit ??= preferences.pageFit == ReaderPageFit.fitWidth
        ? BoxFit.fitWidth
        : BoxFit.contain;
    final localProvider = localImageProvider(imageUrl);
    final ImageProvider<Object> imageProvider =
        localProvider ??
        CachedNetworkImageProvider(
          imageUrl,
          cacheManager: AppImageCaches.readerCache,
          headers: AppImageCaches.readerImageHeaders(page.uri),
        );
    final image = ReaderChapterImage(
      key: ValueKey((
        imageUrl,
        viewportHeight,
        localProvider == null ? _networkImageRevision : 0,
      )),
      imageProvider: imageProvider,
      debugUrl: imageUrl,
      fit: fit,
      alignment: alignment,
      viewportHeight: viewportHeight,
      aspectRatio: _controller.imageAspectRatios[imageUrl],
      onResolvedAspectRatio: (double aspectRatio) {
        if (_controller.page?.uri != page.uri) return;
        _controller.recordImageAspectRatio(imageUrl, aspectRatio);
      },
    );
    // 无间隔时共用阅读器底色，逐张绘制的底色会在非整像素边界盖住上一张图。
    if (!showGap && color == null) return image;
    return ColoredBox(color: color ?? colorScheme.surface, child: image);
  }

  Widget _buildReaderPagedPageBody(
    BuildContext context, {
    required ReaderPageData page,
    required String imageUrl,
    required BoxConstraints constraints,
  }) {
    final ReaderPreferences preferences = _controller.preferences;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: constraints.maxHeight),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: wideReaderMaxWidth(context, preferences.pageFit),
          ),
          child: _buildReaderImageFrame(
            context,
            page: page,
            imageUrl: imageUrl,
            viewportHeight: preferences.pageFit == ReaderPageFit.fitScreen
                ? constraints.maxHeight
                : null,
          ),
        ),
      ),
    );
  }

  Widget _buildReaderCommentTailPage(
    BuildContext context,
    ReaderPageData page, {
    double minHeight = 0,
  }) {
    final List<ChapterComment> comments =
        _controller.commentsChapterId == readerChapterIdForPage(page)
        ? _controller.chapterComments
        : const <ChapterComment>[];
    final Size screenSize = MediaQuery.sizeOf(context);
    final bool isPagedCommentPage = minHeight > 0;
    final double panelMaxHeight = isPagedCommentPage
        ? minHeight
        : screenSize.height;
    final double commentCloudMaxHeight = panelMaxHeight > 188
        ? panelMaxHeight - 108
        : 80;
    final Widget commentSection = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: commentCloudMaxHeight),
          child: _buildReaderCommentCloud(context, page, comments: comments),
        ),
        const SizedBox(height: 6),
        _buildReaderCommentComposer(context, page),
      ],
    );
    if (isPagedCommentPage) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: SizedBox(
          height: minHeight,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const SizedBox(height: 12),
              Flexible(child: commentSection),
              const SizedBox(height: 16),
            ],
          ),
        ),
      );
    }
    return Padding(
      key: _scrollCommentKey,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: screenSize.height),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const SizedBox(height: 12),
            commentSection,
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  bool _isUserDrivenScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    return switch (notification) {
      ScrollStartNotification(:final DragStartDetails? dragDetails) =>
        dragDetails != null,
      ScrollUpdateNotification(:final DragUpdateDetails? dragDetails) =>
        dragDetails != null,
      OverscrollNotification(:final DragUpdateDetails? dragDetails) =>
        dragDetails != null,
      _ => false,
    };
  }

  void _handleScrollLifecycle(ScrollNotification notification) {
    if (notification is ScrollStartNotification) _singleTapTimer?.cancel();
    if (notification.depth != 0) return;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _userScrolling = true;
      _controller.cancelAutoTurn();
      return;
    }
    // 惯性滚动停止时 dragDetails 为空，仍需恢复这次手动滚动暂停的计时器。
    if (notification is ScrollEndNotification && _userScrolling) {
      _userScrolling = false;
      _controller.restartAutoTurnAfterScroll();
    }
  }

  ScrollController get _zoomScrollController => _controller.isPaged
      ? _controller.pagedScrollControllerFor(_controller.currentPageIndex)
      : _controller.scrollController;

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    _singleTapTimer?.cancel();
    if (!_controller.isZoomGestureLocked) return;
    // 优先让内层可滚动控件消费滚轮，剩下的交给阅读器平移。
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      _panZoomed(-event.scrollDelta, wheel: true);
    });
  }

  void _panZoomed(Offset delta, {bool wheel = false}) {
    if (_controller.isScaleGestureActive) return;
    _singleTapTimer?.cancel();
    final oldY = _controller.panOffsetY;
    _controller.panBy(delta);
    var remaining = delta.dy - (_controller.panOffsetY - oldY);
    if (_controller.isBook || remaining.abs() <= 0.5) return;

    final scroll = _zoomScrollController;
    if (scroll.hasClients) {
      final start = scroll.offset;
      final target = (start - remaining / _controller.zoomScale).clamp(
        scroll.position.minScrollExtent,
        scroll.position.maxScrollExtent,
      );
      if (target != start) scroll.jumpTo(target);
      remaining -= (start - target) * _controller.zoomScale;
    }
    if (!wheel && remaining.abs() > 0.5) {
      _controller.handleZoomedOverscroll(widget.page, remaining);
    }
  }

  void _onPanEnd(DragEndDetails details) {
    if (_controller.isScaleGestureActive || _controller.isBook) {
      return;
    }
    _controller.handleZoomedPanEnd(widget.page);
    final ScrollController vc = _zoomScrollController;
    if (vc.hasClients) {
      final double vy = details.velocity.pixelsPerSecond.dy;
      if (vy.abs() > 100) {
        final double targetOffset =
            (vc.offset - vy * 0.25 / _controller.zoomScale).clamp(
              vc.position.minScrollExtent,
              vc.position.maxScrollExtent,
            );
        unawaited(
          vc.animateTo(
            targetOffset,
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? _) {
        final ReaderPageData page = widget.page;
        final ColorScheme colorScheme = Theme.of(context).colorScheme;
        final bool zoomLocked = _controller.isZoomGestureLocked;

        Widget readerContent = _controller.isBook
            ? _buildBook(context, page)
            : (_controller.isPaged
                  ? _buildReaderPagedContent(context, page)
                  : _buildReaderScrollableContent(context, page));

        if (PlatformCapabilities.isDesktop) {
          readerContent = ScrollConfiguration(
            behavior: const _ReaderMouseDragScrollBehavior(),
            child: readerContent,
          );
        }

        // 缩放/平移逐帧变化只重建这一层变换，内容子树原样复用。
        readerContent = ClipRect(
          child: ListenableBuilder(
            listenable: _controller.gestureFrameListenable,
            child: readerContent,
            builder: (BuildContext context, Widget? child) {
              return Transform.translate(
                offset: Offset(_controller.panOffsetX, _controller.panOffsetY),
                child: Transform.scale(
                  scale: _controller.zoomScale,
                  alignment: Alignment.center,
                  child: child,
                ),
              );
            },
          ),
        );

        final instantSwipe =
            !zoomLocked &&
            !_controller.isBook &&
            _controller.isPaged &&
            _controller.preferences.disablePageTransitionAnimation;
        readerContent = GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: _handleTapUp,
          onTapCancel: () => _singleTapTimer?.cancel(),
          onHorizontalDragStart: instantSwipe
              ? (_) {
                  _singleTapTimer?.cancel();
                  _instantPageDragDx = 0;
                }
              : null,
          onHorizontalDragUpdate: instantSwipe
              ? (details) => _instantPageDragDx += details.primaryDelta ?? 0
              : null,
          onHorizontalDragEnd: instantSwipe ? _handleInstantPageSwipe : null,
          onHorizontalDragCancel: instantSwipe
              ? () => _instantPageDragDx = 0
              : null,
          onPanUpdate: zoomLocked
              ? (details) => _panZoomed(details.delta)
              : null,
          onPanEnd: zoomLocked ? _onPanEnd : null,
          child: readerContent,
        );

        return AnimatedOpacity(
          opacity: widget.isExitTransitionActive ? 0 : 1,
          duration: _readerExitFadeDuration,
          curve: Curves.easeOutCubic,
          child: IgnorePointer(
            ignoring: widget.isExitTransitionActive,
            child: Scaffold(
              backgroundColor: colorScheme.surfaceContainerLowest,
              body: SizedBox(
                key: _controller.viewportKey,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Positioned.fill(
                      child: ReaderPinchZoomDetector(
                        onPointerSignal: _handlePointerSignal,
                        onPinchStart: _controller.handlePinchZoomStart,
                        onPinchUpdate: _controller.handlePinchZoomUpdate,
                        onPinchEnd: _controller.handlePinchZoomEnd,
                        child: readerContent,
                      ),
                    ),
                    _buildReaderOverlay(context, page),
                    _buildChapterControlsOverlay(context, page),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ReaderClockLabel extends StatefulWidget {
  const _ReaderClockLabel();

  @override
  State<_ReaderClockLabel> createState() => _ReaderClockLabelState();
}

class _ReaderClockLabelState extends State<_ReaderClockLabel> {
  Timer? _timer;
  late String _label;

  @override
  void initState() {
    super.initState();
    _label = _formatNow();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _label = _formatNow();
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static String _formatNow() {
    final DateTime now = DateTime.now();
    final String hour = now.hour.toString().padLeft(2, '0');
    final String minute = now.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  @override
  Widget build(BuildContext context) {
    return ReaderStatusLabel(label: _label, fontSize: 14);
  }
}
