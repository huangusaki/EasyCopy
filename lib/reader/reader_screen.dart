import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart'
    show Drag, DragStartBehavior, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/models/chapter_comment.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/reader/dependencies.dart';
import 'package:reader/reader/internal/reader_book_layout.dart';
import 'package:reader/reader/internal/reader_comment_layout.dart';
import 'package:reader/reader/reader_book.dart';
import 'package:reader/reader/reader_controller.dart';
import 'package:reader/reader/reader_controller/zoom_state.dart';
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
const Duration _doubleTapZoomDuration = Duration(milliseconds: 220);
const Duration _doubleTapWindow = Duration(milliseconds: 180);
const double _doubleTapMaxDistance = 40;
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
  late final AnimationController _doubleTapZoomController;
  final ScrollController _settingsSheetScrollController = ScrollController();
  GlobalKey<ReaderBookState> _bookKey = GlobalKey<ReaderBookState>();
  double _instantPageDragDx = 0;
  int _networkImageRevision = 0;
  Timer? _singleTapTimer;
  Offset? _pendingSingleTapPosition;
  double _zoomAnimStartScale = 1.0;
  double _zoomAnimEndScale = 1.0;
  double _zoomAnimStartPanX = 0;
  double _zoomAnimEndPanX = 0;
  double _zoomAnimStartPanY = 0;
  double _zoomAnimEndPanY = 0;
  bool _zoomAnimTargetZoomed = false;

  ReaderController get controller => _controller;

  void retryNetworkImages() => setState(() => _networkImageRevision++);

  @override
  void initState() {
    super.initState();
    _doubleTapZoomController = AnimationController(
      vsync: this,
      duration: _doubleTapZoomDuration,
    )..addListener(_handleDoubleTapZoomTick);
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
    );
    _controller.attachPlatformSubscriptions();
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
    _controller.setViewport(MediaQuery.sizeOf(context));
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.page, widget.page)) {
      _cancelPendingSingleTap();
      _stopDoubleTapZoomAnimation();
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
    _cancelPendingSingleTap();
    _doubleTapZoomController.removeListener(_handleDoubleTapZoomTick);
    _doubleTapZoomController.dispose();
    _settingsSheetScrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _showNotice(String message) {
    if (!mounted) return;
    TopNotice.show(context, message, tone: TopNotice.toneForMessage(message));
  }

  void _cancelPendingSingleTap() {
    _singleTapTimer?.cancel();
    _singleTapTimer = null;
    _pendingSingleTapPosition = null;
  }

  void _stopDoubleTapZoomAnimation() {
    if (_doubleTapZoomController.isAnimating) {
      _doubleTapZoomController.stop();
    }
  }

  void _handlePinchZoomStart() {
    _cancelPendingSingleTap();
    _stopDoubleTapZoomAnimation();
    _controller.handlePinchZoomStart();
  }

  void _handleDoubleTapZoomTick() {
    if (!mounted) return;
    final double rawT = _doubleTapZoomController.value;
    final double t = Curves.easeOutCubic.transform(rawT);
    final double nextScale =
        ui.lerpDouble(_zoomAnimStartScale, _zoomAnimEndScale, t) ??
        _zoomAnimEndScale;
    final double nextPanX =
        ui.lerpDouble(_zoomAnimStartPanX, _zoomAnimEndPanX, t) ??
        _zoomAnimEndPanX;
    final double nextPanY =
        ui.lerpDouble(_zoomAnimStartPanY, _zoomAnimEndPanY, t) ??
        _zoomAnimEndPanY;
    final bool finished = rawT >= 1.0;
    _controller.setZoomTransform(
      scale: finished ? _zoomAnimEndScale : nextScale,
      panOffsetX: finished ? _zoomAnimEndPanX : nextPanX,
      panOffsetY: finished ? _zoomAnimEndPanY : nextPanY,
      zoomed: finished ? _zoomAnimTargetZoomed : true,
    );
  }

  void _animateDoubleTapZoom({
    required double targetScale,
    required double targetPanX,
    required double targetPanY,
    required bool targetZoomed,
  }) {
    _stopDoubleTapZoomAnimation();
    _zoomAnimStartScale = _controller.zoomScale;
    _zoomAnimEndScale = targetScale;
    _zoomAnimStartPanX = _controller.panOffsetX;
    _zoomAnimEndPanX = targetPanX;
    _zoomAnimStartPanY = _controller.panOffsetY;
    _zoomAnimEndPanY = targetPanY;
    _zoomAnimTargetZoomed = targetZoomed;
    _doubleTapZoomController.forward(from: 0);
  }

  void _triggerDoubleTapZoomIn({
    required Offset focalPoint,
    required Size viewportSize,
  }) {
    const double targetScale = ReaderZoomController.doubleTapTargetScale;
    final ({double x, double y}) targetPan =
        ReaderZoomController.computeDoubleTapPanOffset(
          focalX: focalPoint.dx,
          focalY: focalPoint.dy,
          viewportWidth: viewportSize.width,
          viewportHeight: viewportSize.height,
          targetScale: targetScale,
        );
    _animateDoubleTapZoom(
      targetScale: targetScale,
      targetPanX: targetPan.x,
      targetPanY: targetPan.y,
      targetZoomed: true,
    );
  }

  void _triggerDoubleTapZoomReset() {
    _cancelPendingSingleTap();
    _animateDoubleTapZoom(
      targetScale: 1.0,
      targetPanX: 0,
      targetPanY: 0,
      targetZoomed: false,
    );
  }

  void _handleReaderTapUp(TapUpDetails details) {
    final BuildContext? viewportContext =
        _controller.viewportKey.currentContext;
    final RenderBox? renderBox =
        viewportContext?.findRenderObject() as RenderBox?;
    final double viewportWidth = renderBox != null && renderBox.hasSize
        ? renderBox.size.width
        : MediaQuery.sizeOf(context).width;
    final double viewportHeight = renderBox != null && renderBox.hasSize
        ? renderBox.size.height
        : details.localPosition.dy * 2;
    final Size viewportSize = Size(viewportWidth, viewportHeight);
    final double dx = details.localPosition.dx;
    final double dy = details.localPosition.dy;
    final ReaderPreferences preferences = _controller.preferences;

    if (preferences.tapToTurnPage) {
      final double sideZoneWidth = viewportWidth * _tapTurnSideZoneRatio;
      if (dx <= sideZoneWidth) {
        _cancelPendingSingleTap();
        _handleTapPageTurn(tappedLeft: true);
        return;
      }
      if (dx >= viewportWidth - sideZoneWidth) {
        _cancelPendingSingleTap();
        _handleTapPageTurn(tappedLeft: false);
        return;
      }
    }

    final bool isOnCommentPage =
        _controller.isPaged &&
        _controller.currentPageIndex >= widget.page.imageUrls.length;
    final bool canDoubleTapZoom =
        preferences.doubleTapToZoom &&
        widget.page.imageUrls.isNotEmpty &&
        !isOnCommentPage;
    if (!canDoubleTapZoom) {
      _cancelPendingSingleTap();
      _dispatchNonEdgeSingleTap(
        dx: dx,
        dy: dy,
        viewportSize: viewportSize,
        preferences: preferences,
      );
      return;
    }

    final Offset? previousPos = _pendingSingleTapPosition;
    if (_singleTapTimer != null &&
        previousPos != null &&
        (previousPos - details.localPosition).distance <=
            _doubleTapMaxDistance) {
      _cancelPendingSingleTap();
      _triggerDoubleTapZoomIn(
        focalPoint: details.localPosition,
        viewportSize: viewportSize,
      );
      return;
    }

    _cancelPendingSingleTap();
    _pendingSingleTapPosition = details.localPosition;
    _singleTapTimer = Timer(_doubleTapWindow, () {
      _cancelPendingSingleTap();
      if (!mounted || _controller.isZoomGestureLocked) return;
      _dispatchNonEdgeSingleTap(
        dx: dx,
        dy: dy,
        viewportSize: viewportSize,
        preferences: _controller.preferences,
      );
    });
  }

  void _dispatchNonEdgeSingleTap({
    required double dx,
    required double dy,
    required Size viewportSize,
    required ReaderPreferences preferences,
  }) {
    if (preferences.tapToTurnPage) {
      _handleReaderMenuTap(dy <= viewportSize.height * 0.5);
      return;
    }
    final double uiToggleInsetWidth = viewportSize.width * _uiToggleInsetRatio;
    if (dx <= uiToggleInsetWidth ||
        dx >= viewportSize.width - uiToggleInsetWidth) {
      return;
    }
    _handleReaderMenuTap(dy <= viewportSize.height * 0.5);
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
    final double topOffset = preferences.fullscreen ? 2 : viewPadding.top + 6;
    return IgnorePointer(
      child: Stack(
        children: <Widget>[
          if (_controller.platformBridge.isAndroidSupported &&
              preferences.showBattery)
            Positioned(
              left: 8,
              top: topOffset,
              child: ValueListenableBuilder<int?>(
                valueListenable: _controller.batteryLevel,
                builder: (context, batteryLevel, _) => ReaderStatusLabel(
                  label: batteryLevel == null ? '--%' : '$batteryLevel%',
                  icon: Icons.bolt_rounded,
                  fontSize: 14,
                ),
              ),
            ),
          if (preferences.showClock)
            Positioned(
              right: 8,
              top: topOffset,
              child: const _ReaderClockLabel(),
            ),
          if (preferences.showProgress)
            Positioned(
              left: 0,
              right: 0,
              top: topOffset,
              child: Center(
                child: ReaderStatusLabel(
                  label: _readerPageCountLabel(page),
                  fontSize: 15,
                ),
              ),
            ),
          if (page.nextHref.trim().isNotEmpty)
            _buildNextChapterCue(context, page),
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
                  onPressed: page.prevHref.isEmpty
                      ? null
                      : () => unawaited(_navigateToHref(page.prevHref, page)),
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
                  onPressed: page.nextHref.isEmpty
                      ? null
                      : () => unawaited(_navigateToHref(page.nextHref, page)),
                  child: const Text('下一话'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _navigateToHref(String href, ReaderPageData currentPage) {
    final bool isPrev = currentPage.prevHref == href;
    return widget.onRequestChapterNavigation(
      href,
      prevHref: isPrev ? '' : currentPage.uri,
      nextHref: isPrev ? currentPage.uri : '',
      catalogHref: currentPage.catalogHref,
      openAtEnd: isPrev,
    );
  }

  void goToNextChapter() {
    final ReaderPageData page = widget.page;
    if (page.nextHref.trim().isEmpty) return;
    unawaited(_navigateToHref(page.nextHref, page));
  }

  void goToPreviousChapter() {
    final ReaderPageData page = widget.page;
    if (page.prevHref.trim().isEmpty) return;
    unawaited(_navigateToHref(page.prevHref, page));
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
  }

  double _estimateOffsetForImage(
    BuildContext context,
    ReaderPageData page,
    int imageIndex,
  ) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final ReaderPreferences preferences = _controller.preferences;
    final bool showGap = preferences.showPageGap;
    final double topPadding = preferences.fullscreen && showGap ? 0 : 8;
    final double itemSpacing = showGap ? 10 : 0;

    if (preferences.pageFit == ReaderPageFit.fitScreen) {
      final double viewportHeight = screenSize.height * 0.72;
      return topPadding + (viewportHeight + itemSpacing) * imageIndex;
    }

    double offset = topPadding;
    final double maxReaderWidth = wideReaderMaxWidth(
      context,
      preferences.pageFit,
    );
    final double contentWidth = maxReaderWidth.isFinite
        ? math.min(screenSize.width, maxReaderWidth)
        : screenSize.width;
    final Map<String, double> aspectRatios = _controller.imageAspectRatios;
    for (int index = 0; index < imageIndex; index += 1) {
      final String imageUrl = page.imageUrls[index];
      final double rawAspectRatio = aspectRatios[imageUrl] ?? 0.72;
      final double safeAspectRatio =
          rawAspectRatio.isFinite && rawAspectRatio > 0.05
          ? rawAspectRatio
          : 0.72;
      offset += (contentWidth / safeAspectRatio) + itemSpacing;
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
      left: horizontalPadding,
      right: horizontalPadding,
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
    final double topPadding = preferences.fullscreen && showGap ? 0 : 8;
    final bool showCommentTail = _controller.shouldShowCommentTailPage(page);
    final bool hasNextChapter = page.nextHref.trim().isNotEmpty;
    final ScrollPhysics scrollPhysics =
        (_controller.isScaleGestureActive || _controller.zoomScale > 1.01)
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
        padding: EdgeInsets.only(top: topPadding, bottom: 16),
        itemCount:
            page.imageUrls.length + (showCommentTail || hasNextChapter ? 1 : 0),
        itemBuilder: (BuildContext context, int index) {
          if (index >= page.imageUrls.length) {
            return showCommentTail
                ? _buildReaderCommentTailPage(context, page)
                : _buildReaderNextChapterFooter(context, page);
          }
          return Padding(
            key: _controller.imageItemKeyFor(index),
            padding: EdgeInsets.only(bottom: showGap ? 10 : 0),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: wideReaderMaxWidth(context, preferences.pageFit),
                ),
                child: _buildReaderImageFrame(
                  context,
                  page: page,
                  imageUrl: page.imageUrls[index],
                  viewportHeight: preferences.pageFit == ReaderPageFit.fitScreen
                      ? MediaQuery.sizeOf(context).height * 0.72
                      : null,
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
              onStart: _controller.beginBookTurn,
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
                    showNextChapterFooter:
                        !showCommentTail &&
                        hasNextChapter &&
                        index == page.imageUrls.length - 1,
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
                    child: SingleChildScrollView(
                      controller: _controller.pagedScrollControllerFor(index),
                      physics: _controller.isZoomGestureLocked
                          ? const NeverScrollableScrollPhysics()
                          : const BouncingScrollPhysics(),
                      child: pageBody,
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
    final Widget pagedContent = instantPageSwitch
        ? GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) => _instantPageDragDx = 0,
            onHorizontalDragUpdate: (DragUpdateDetails details) {
              _instantPageDragDx += details.primaryDelta ?? 0;
            },
            onHorizontalDragEnd: (DragEndDetails details) =>
                _handleInstantPageSwipe(details, reverse: reverse),
            onHorizontalDragCancel: () => _instantPageDragDx = 0,
            child: pageView,
          )
        : pageView;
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
      child: pagedContent,
    );
  }

  void _handleInstantPageSwipe(
    DragEndDetails details, {
    required bool reverse,
  }) {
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
    return ColoredBox(
      color:
          color ??
          (showGap ? colorScheme.surface : colorScheme.surfaceContainerLowest),
      child: ReaderChapterImage(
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
      ),
    );
  }

  Widget _buildReaderPagedPageBody(
    BuildContext context, {
    required ReaderPageData page,
    required String imageUrl,
    required BoxConstraints constraints,
    required bool showNextChapterFooter,
  }) {
    final ReaderPreferences preferences = _controller.preferences;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: constraints.maxHeight),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: wideReaderMaxWidth(context, preferences.pageFit),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildReaderImageFrame(
                context,
                page: page,
                imageUrl: imageUrl,
                viewportHeight: preferences.pageFit == ReaderPageFit.fitScreen
                    ? constraints.maxHeight
                    : null,
              ),
              if (showNextChapterFooter)
                _buildReaderNextChapterFooter(context, page),
            ],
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
    if (notification.depth != 0) return;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _controller.cancelAutoTurn();
      return;
    }
    if (notification is ScrollEndNotification &&
        notification.dragDetails != null) {
      _controller.restartAutoTurnAfterScroll();
    }
  }

  ScrollController get _zoomScrollController => _controller.isPaged
      ? _controller.pagedScrollControllerFor(_controller.currentPageIndex)
      : _controller.scrollController;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? _) {
        final ReaderPageData page = widget.page;
        final ColorScheme colorScheme = Theme.of(context).colorScheme;
        final bool isZoomed = _controller.zoomScale > 1.01;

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
                offset: _controller.zoomScale > 1.01
                    ? Offset(_controller.panOffsetX, _controller.panOffsetY)
                    : Offset.zero,
                child: Transform.scale(
                  scale: _controller.zoomScale,
                  alignment: Alignment.center,
                  child: child,
                ),
              );
            },
          ),
        );

        if (isZoomed) {
          readerContent = GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onDoubleTap: _controller.preferences.doubleTapToZoom
                ? _triggerDoubleTapZoomReset
                : null,
            onPanUpdate: (DragUpdateDetails details) {
              if (_controller.isScaleGestureActive) return;
              _stopDoubleTapZoomAnimation();
              final Size screenSize = MediaQuery.sizeOf(context);
              final double maxPanX =
                  screenSize.width * (_controller.zoomScale - 1) / 2;
              final double maxPanY =
                  screenSize.height * (_controller.zoomScale - 1) / 2;
              final double dy = details.delta.dy;
              final double proposedPanY = _controller.panOffsetY + dy;
              final double clampedPanY = proposedPanY.clamp(-maxPanY, maxPanY);
              final double consumedDy = clampedPanY - _controller.panOffsetY;
              final double remainingDy = dy - consumedDy;
              double overscrollDy = 0;
              if (!_controller.isBook && remainingDy.abs() > 0.5) {
                final ScrollController vc = _zoomScrollController;
                if (vc.hasClients) {
                  final double oldOffset = vc.offset;
                  final double rawOffset =
                      oldOffset - remainingDy / _controller.zoomScale;
                  final double newOffset = rawOffset.clamp(
                    vc.position.minScrollExtent,
                    vc.position.maxScrollExtent,
                  );
                  vc.jumpTo(newOffset);
                  final double scrolledScreen =
                      (oldOffset - newOffset) * _controller.zoomScale;
                  overscrollDy = remainingDy - scrolledScreen;
                } else {
                  overscrollDy = remainingDy;
                }
              }
              if (overscrollDy.abs() > 0.5) {
                _controller.handleZoomedOverscroll(page, overscrollDy);
              }
              _controller.updatePanOffset(
                x: (_controller.panOffsetX + details.delta.dx).clamp(
                  -maxPanX,
                  maxPanX,
                ),
                y: clampedPanY,
              );
            },
            onPanEnd: (DragEndDetails details) {
              if (_controller.isScaleGestureActive || _controller.isBook) {
                return;
              }
              _controller.handleZoomedPanEnd(page);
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
            },
            child: readerContent,
          );
        } else {
          readerContent = GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapUp: _controller.isZoomGestureLocked
                ? null
                : _handleReaderTapUp,
            child: readerContent,
          );
        }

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
                        onPinchStart: _handlePinchZoomStart,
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
