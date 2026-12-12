import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:reader/models/app_preferences.dart';
import 'package:reader/models/page_models.dart';

typedef ReaderBoundaryNavigationCallback =
    Future<void> Function(
      String href, {
      String prevHref,
      String nextHref,
      String catalogHref,
      bool openAtEnd,
    });

class ReaderChapterBoundaryController {
  ReaderChapterBoundaryController({
    required this.triggerDistance,
    required this.readingDirection,
    required this.isZoomLocked,
    required this.flushProgress,
    required this.onRequestChapterNavigation,
    required this.notify,
    required this.notifyPull,
  });

  final double Function() triggerDistance;
  final ReaderReadingDirection Function() readingDirection;
  final bool Function() isZoomLocked;
  final Future<void> Function() flushProgress;
  final ReaderBoundaryNavigationCallback onRequestChapterNavigation;
  final VoidCallback notify;

  /// 拖拽距离逐帧变化，只需刷新提示浮层。
  final VoidCallback notifyPull;

  bool _isLoading = false;
  double _previousDistance = 0;
  double _nextDistance = 0;

  bool get isLoading => _isLoading;
  double get previousDistance => _previousDistance;
  double get nextDistance => _nextDistance;
  bool get previousReady => _previousDistance >= triggerDistance();
  bool get nextReady => _nextDistance >= triggerDistance();

  void clearPrevious() {
    if (_previousDistance <= 0) return;
    _previousDistance = 0;
    notifyPull();
  }

  void clearNext() {
    if (_nextDistance <= 0) return;
    _nextDistance = 0;
    notifyPull();
  }

  void reset() {
    if (_previousDistance <= 0 && _nextDistance <= 0 && !_isLoading) {
      return;
    }
    final bool wasLoading = _isLoading;
    _previousDistance = 0;
    _nextDistance = 0;
    _isLoading = false;
    wasLoading ? notify() : notifyPull();
  }

  Future<void> triggerPrevious(ReaderPageData page) =>
      _trigger(page, previous: true);

  Future<void> triggerNext(ReaderPageData page) =>
      _trigger(page, previous: false);

  Future<void> _trigger(ReaderPageData page, {required bool previous}) async {
    final String href = (previous ? page.prevHref : page.nextHref).trim();
    if (href.isEmpty || _isLoading) {
      previous ? clearPrevious() : clearNext();
      return;
    }
    _isLoading = true;
    notify();
    try {
      await flushProgress();
      if (previous) {
        await onRequestChapterNavigation(
          href,
          nextHref: page.uri,
          catalogHref: page.catalogHref,
          openAtEnd: true,
        );
      } else {
        await onRequestChapterNavigation(
          href,
          prevHref: page.uri,
          catalogHref: page.catalogHref,
        );
      }
    } finally {
      reset();
    }
  }

  void handlePull(
    ScrollNotification notification, {
    required ReaderPageData page,
    required ScrollController controller,
    required bool Function(ScrollController controller, {double tolerance})
    controllerAtTop,
    required bool Function(ScrollController controller, {double tolerance})
    controllerAtBottom,
    Axis axis = Axis.vertical,
  }) {
    if (_isLoading) return;
    final bool hasPreviousChapter = page.prevHref.trim().isNotEmpty;
    final bool hasNextChapter = page.nextHref.trim().isNotEmpty;
    if ((!hasPreviousChapter && !hasNextChapter) ||
        isZoomLocked() ||
        notification.depth != 0 ||
        notification.metrics.axis != axis) {
      clearPrevious();
      clearNext();
      return;
    }

    final bool nearChapterStart =
        hasPreviousChapter &&
        (notification.metrics.extentBefore <= _pullActivationExtent ||
            controllerAtTop(controller, tolerance: _pullActivationExtent));
    final bool nearChapterEnd =
        hasNextChapter &&
        (notification.metrics.extentAfter <= _pullActivationExtent ||
            controllerAtBottom(controller, tolerance: _pullActivationExtent));

    if (notification is OverscrollNotification) {
      _handleDragDelta(
        notification.dragDetails?.primaryDelta ?? 0,
        axis: axis,
        nearChapterStart: nearChapterStart,
        nearChapterEnd: nearChapterEnd,
      );
      return;
    }

    if (notification is ScrollUpdateNotification) {
      final DragUpdateDetails? dragDetails = notification.dragDetails;
      if (dragDetails == null) {
        if (!controllerAtTop(controller)) {
          clearPrevious();
        }
        if (!controllerAtBottom(controller)) {
          clearNext();
        }
        return;
      }
      _handleDragDelta(
        dragDetails.primaryDelta ?? 0,
        axis: axis,
        nearChapterStart: nearChapterStart,
        nearChapterEnd: nearChapterEnd,
      );
      return;
    }

    if (notification is ScrollEndNotification ||
        (notification is UserScrollNotification &&
            notification.direction == ScrollDirection.idle)) {
      if (previousReady) {
        unawaited(triggerPrevious(page));
      } else if (nextReady) {
        unawaited(triggerNext(page));
      } else {
        clearPrevious();
        clearNext();
      }
      return;
    }

    if (!nearChapterStart) clearPrevious();
    if (!nearChapterEnd) clearNext();
  }

  void addNextDistance(double distance) {
    _updateDistance(_nextDistance + distance, previous: false);
  }

  void addPreviousDistance(double distance) {
    _updateDistance(_previousDistance + distance, previous: true);
  }

  void _handleDragDelta(
    double dragDelta, {
    required Axis axis,
    required bool nearChapterStart,
    required bool nearChapterEnd,
  }) {
    final double delta = axis == Axis.vertical
        ? dragDelta
        : switch (readingDirection()) {
            ReaderReadingDirection.leftToRight => dragDelta,
            ReaderReadingDirection.rightToLeft => -dragDelta,
            ReaderReadingDirection.topToBottom => 0,
          };
    if (delta < 0 && nearChapterEnd) {
      clearPrevious();
      addNextDistance(-delta);
    } else if (delta > 0 && nearChapterStart) {
      clearNext();
      addPreviousDistance(delta);
    } else if (delta > 0 && _nextDistance > 0) {
      addNextDistance(-delta);
    } else if (delta < 0 && _previousDistance > 0) {
      addPreviousDistance(delta);
    } else {
      if (!nearChapterStart) clearPrevious();
      if (!nearChapterEnd) clearNext();
    }
  }

  void _updateDistance(double distance, {required bool previous}) {
    final double threshold = triggerDistance();
    final double current = previous ? _previousDistance : _nextDistance;
    final double clamped = distance.clamp(0, threshold * 1.6).toDouble();
    if ((current - clamped).abs() < 0.5 &&
        (current >= threshold) == (clamped >= threshold)) {
      return;
    }
    if (previous) {
      _previousDistance = clamped;
    } else {
      _nextDistance = clamped;
    }
    notifyPull();
  }
}

const double _pullActivationExtent = 100;
