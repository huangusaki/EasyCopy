import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

const double _kEdgeEpsilon = 1.0;
const double _kDefaultEdgePadding = 8.0;
const double _kIOSNotchedEdgePadding = 12.0;
const double _kCutoutGap = 6.0;
const double _kItemGap = 2.0;
const double _kFullscreenTopInset = 2.0;
const double _kNonFullscreenTopGap = 6.0;

enum ReaderStatusSlot { battery, progress, clock }

class ReaderStatusOverlayLayout {
  const ReaderStatusOverlayLayout({this.battery, this.progress, this.clock});

  final Offset? battery;
  final Offset? progress;
  final Offset? clock;
}

class _HorizontalSpan {
  const _HorizontalSpan(this.start, this.end);

  final double start;
  final double end;

  double get width => end - start;
}

/// 筛选会影响顶部状态浮层的挖孔区域（逻辑像素）。
///
/// - Android：从原生 `DisplayCutout.boundingRects` 中保留位于顶部且尚未被
///   `viewPadding.left / right` 避开的矩形（横屏时侧边挖孔已由左右安全区避开）。
/// - iOS：UIKit 不公开挖孔矩形，但刘海 / 灵动岛机型竖屏均位于顶部正中且
///   `viewPadding.top >= 44`，按系统规格推算居中避让区。
List<Rect> resolveTopDisplayCutouts({
  required Size viewportSize,
  required EdgeInsets viewPadding,
  required List<Rect> displayCutouts,
  required bool isIOS,
}) {
  if (viewportSize.isEmpty) {
    return const <Rect>[];
  }
  final List<Rect> topCutouts = <Rect>[];
  final double maxTopEdge = math.max(viewPadding.top, 24.0) + _kEdgeEpsilon;
  final double maxBottom = math.min(
    viewportSize.height * 0.5,
    math.max(viewportSize.height * 0.25, viewPadding.top + 16.0),
  );
  final double usableLeft = viewPadding.left + _kEdgeEpsilon;
  final double usableRight =
      viewportSize.width - viewPadding.right - _kEdgeEpsilon;

  for (final Rect rect in displayCutouts) {
    if (rect.isEmpty) continue;
    if (rect.top > maxTopEdge || rect.bottom > maxBottom) continue;
    if (rect.right <= usableLeft || rect.left >= usableRight) continue;
    topCutouts.add(rect);
  }

  if (topCutouts.isEmpty &&
      _isIOSNotchedPortrait(
        viewportSize: viewportSize,
        viewPadding: viewPadding,
        isIOS: isIOS,
      )) {
    // 灵动岛机型安全区顶部为 59~62pt、岛宽 126pt；经典刘海机型为 44~50pt。
    final double cutoutWidth = viewPadding.top >= 54.0
        ? math.min(126.0, viewportSize.width * 0.45)
        : math.min(210.0, viewportSize.width * 0.56);
    final double left = (viewportSize.width - cutoutWidth) / 2;
    topCutouts.add(Rect.fromLTWH(left, 0, cutoutWidth, viewPadding.top));
  }

  return topCutouts;
}

/// 计算阅读器顶部状态标签（电量、页码进度、时钟）的排布坐标。
///
/// - 非全屏：状态栏可见，整行保持在 `viewPadding.top + 6` 下方。
/// - 全屏且顶部无挖孔（含无孔屏、桌面端、横屏侧边挖孔）：紧贴顶边（`top = 2`）。
/// - 全屏且顶部有挖孔：保持在顶部挖孔带内垂直居中，仅横向避让挖孔；
///   若正中被挖孔占据，优先将页码进度并入侧边空位（1A），侧边都放不下时
///   再单独下移到挖孔正下方，避免重叠。
ReaderStatusOverlayLayout computeReaderStatusOverlayLayout({
  required Size viewportSize,
  required EdgeInsets viewPadding,
  required bool fullscreen,
  required List<Rect> displayCutouts,
  required bool isIOS,
  Size? batterySize,
  Size? progressSize,
  Size? clockSize,
}) {
  if (viewportSize.isEmpty) {
    return const ReaderStatusOverlayLayout();
  }

  final List<Rect> topCutouts = fullscreen
      ? resolveTopDisplayCutouts(
          viewportSize: viewportSize,
          viewPadding: viewPadding,
          displayCutouts: displayCutouts,
          isIOS: isIOS,
        )
      : const <Rect>[];

  final double maxLabelHeight = <double>[
    if (batterySize != null) batterySize.height,
    if (progressSize != null) progressSize.height,
    if (clockSize != null) clockSize.height,
  ].fold<double>(0.0, math.max);

  if (!fullscreen || topCutouts.isEmpty) {
    final double baseTop = fullscreen
        ? _kFullscreenTopInset
        : viewPadding.top + _kNonFullscreenTopGap;
    double rowY(Size size) => baseTop + (maxLabelHeight - size.height) / 2;

    final double safeLeft = viewPadding.left + _kDefaultEdgePadding;
    final double safeRight = math.max(
      safeLeft,
      viewportSize.width - viewPadding.right - _kDefaultEdgePadding,
    );

    return ReaderStatusOverlayLayout(
      battery: batterySize == null
          ? null
          : Offset(
              _clampX(safeLeft, batterySize.width, viewportSize.width),
              rowY(batterySize),
            ),
      clock: clockSize == null
          ? null
          : Offset(
              _clampX(
                safeRight - clockSize.width,
                clockSize.width,
                viewportSize.width,
              ),
              rowY(clockSize),
            ),
      progress: progressSize == null
          ? null
          : Offset(
              _clampX(
                (viewportSize.width - progressSize.width) / 2,
                progressSize.width,
                viewportSize.width,
              ),
              rowY(progressSize),
            ),
    );
  }

  final double edgePadding =
      _isIOSNotchedPortrait(
        viewportSize: viewportSize,
        viewPadding: viewPadding,
        isIOS: isIOS,
      )
      ? _kIOSNotchedEdgePadding
      : _kDefaultEdgePadding;
  final double safeLeft = viewPadding.left + edgePadding;
  final double safeRight = math.max(
    safeLeft,
    viewportSize.width - viewPadding.right - edgePadding,
  );

  double bandHeight = viewPadding.top;
  for (final Rect rect in topCutouts) {
    if (rect.bottom > bandHeight) {
      bandHeight = rect.bottom;
    }
  }

  double topBandY(Size size) =>
      math.max(_kFullscreenTopInset, (bandHeight - size.height) / 2);

  final List<_HorizontalSpan> cutoutBlocked = <_HorizontalSpan>[
    for (final Rect rect in topCutouts)
      _HorizontalSpan(rect.left - _kCutoutGap, rect.right + _kCutoutGap),
  ];
  final List<_HorizontalSpan> freeSpans = _subtractBlockedSpans(
    safeLeft: safeLeft,
    safeRight: safeRight,
    blocked: cutoutBlocked,
  );

  Offset? batteryOffset;
  _HorizontalSpan? batterySpan;
  if (batterySize != null) {
    final _HorizontalSpan? slot = _firstFittingSpan(
      freeSpans,
      batterySize.width,
    );
    if (slot != null) {
      batteryOffset = Offset(slot.start, topBandY(batterySize));
      batterySpan = _HorizontalSpan(slot.start, slot.start + batterySize.width);
    } else {
      batteryOffset = Offset(
        _clampX(safeLeft, batterySize.width, viewportSize.width),
        bandHeight + _kFullscreenTopInset,
      );
    }
  }

  Offset? clockOffset;
  _HorizontalSpan? clockSpan;
  if (clockSize != null) {
    final List<_HorizontalSpan> spansForClock = batterySpan == null
        ? freeSpans
        : _subtractBlockedSpans(
            safeLeft: safeLeft,
            safeRight: safeRight,
            blocked: <_HorizontalSpan>[
              ...cutoutBlocked,
              _HorizontalSpan(
                batterySpan.start - _kItemGap,
                batterySpan.end + _kItemGap,
              ),
            ],
          );
    final _HorizontalSpan? slot = _lastFittingSpan(
      spansForClock,
      clockSize.width,
    );
    if (slot != null) {
      final double clockX = slot.end - clockSize.width;
      clockOffset = Offset(clockX, topBandY(clockSize));
      clockSpan = _HorizontalSpan(clockX, slot.end);
    } else {
      clockOffset = Offset(
        _clampX(
          safeRight - clockSize.width,
          clockSize.width,
          viewportSize.width,
        ),
        bandHeight + _kFullscreenTopInset,
      );
    }
  }

  Offset? progressOffset;
  if (progressSize != null) {
    final List<_HorizontalSpan> availableForProgress = _subtractBlockedSpans(
      safeLeft: safeLeft,
      safeRight: safeRight,
      blocked: <_HorizontalSpan>[
        ...cutoutBlocked,
        if (batterySpan != null)
          _HorizontalSpan(
            batterySpan.start - _kItemGap,
            batterySpan.end + _kItemGap,
          ),
        if (clockSpan != null)
          _HorizontalSpan(
            clockSpan.start - _kItemGap,
            clockSpan.end + _kItemGap,
          ),
      ],
    );
    progressOffset = _placeProgress(
      viewportWidth: viewportSize.width,
      bandHeight: bandHeight,
      progressSize: progressSize,
      topBandY: topBandY(progressSize),
      freeSpans: freeSpans,
      availableSpans: availableForProgress,
      batterySpan: batterySpan,
      clockSpan: clockSpan,
    );
  }

  return ReaderStatusOverlayLayout(
    battery: batteryOffset,
    progress: progressOffset,
    clock: clockOffset,
  );
}

Offset _placeProgress({
  required double viewportWidth,
  required double bandHeight,
  required Size progressSize,
  required double topBandY,
  required List<_HorizontalSpan> freeSpans,
  required List<_HorizontalSpan> availableSpans,
  required _HorizontalSpan? batterySpan,
  required _HorizontalSpan? clockSpan,
}) {
  final double centerX = viewportWidth / 2;
  final double idealX = (viewportWidth - progressSize.width) / 2;
  final double idealEnd = idealX + progressSize.width;

  // 1. 正中完全空闲：直接居中显示。
  for (final _HorizontalSpan span in availableSpans) {
    if (span.start <= idealX + 0.001 && span.end >= idealEnd - 0.001) {
      return Offset(idealX, topBandY);
    }
  }

  // 2. 正中未被挖孔遮挡，仅与左右标签略微挤碰：在包含中心点的同一空段内微调。
  final _HorizontalSpan? centerFreeSpan = _spanContaining(freeSpans, centerX);
  if (centerFreeSpan != null) {
    for (final _HorizontalSpan span in availableSpans) {
      if (span.end > centerFreeSpan.start &&
          span.start < centerFreeSpan.end &&
          span.width >= progressSize.width) {
        final double clampedX = idealX
            .clamp(span.start, span.end - progressSize.width)
            .toDouble();
        return Offset(clampedX, topBandY);
      }
    }
  }

  // 3. 正中被挖孔占据（居中挖孔 / 刘海 / 灵动岛）：按 1A 并入顶部侧边空位。
  final List<_HorizontalSpan> fitting = <_HorizontalSpan>[
    for (final _HorizontalSpan span in availableSpans)
      if (span.width >= progressSize.width) span,
  ];
  final List<_HorizontalSpan> leftSpans = <_HorizontalSpan>[
    for (final _HorizontalSpan span in fitting)
      if (span.end <= centerX + _kEdgeEpsilon) span,
  ];
  final List<_HorizontalSpan> rightSpans = <_HorizontalSpan>[
    for (final _HorizontalSpan span in fitting)
      if (span.start >= centerX - _kEdgeEpsilon) span,
  ];

  final bool batteryOnLeft = batterySpan != null && batterySpan.start < centerX;
  final bool clockOnRight = clockSpan != null && clockSpan.end > centerX;

  // 优先放进完全空闲的一侧，使左右视觉对称（如 iOS 无电量时：左进度、右时钟）。
  if (!batteryOnLeft && leftSpans.isNotEmpty) {
    return Offset(leftSpans.first.start, topBandY);
  }
  if (!clockOnRight && rightSpans.isNotEmpty) {
    return Offset(rightSpans.last.end - progressSize.width, topBandY);
  }

  // 两侧都有标签时，优先并入右侧贴近时钟；右侧不够则放左侧贴近电量。
  if (rightSpans.isNotEmpty) {
    return Offset(rightSpans.last.end - progressSize.width, topBandY);
  }
  if (leftSpans.isNotEmpty) {
    return Offset(leftSpans.first.start, topBandY);
  }

  if (fitting.isNotEmpty) {
    fitting.sort((a, b) => b.width.compareTo(a.width));
    final _HorizontalSpan widest = fitting.first;
    final double clampedX = idealX
        .clamp(widest.start, widest.end - progressSize.width)
        .toDouble();
    return Offset(clampedX, topBandY);
  }

  // 4. 极端宽刘海或超大字号导致顶部所有空位都放不下：兜底单独下移到挖孔正下方。
  return Offset(
    _clampX(idealX, progressSize.width, viewportWidth),
    bandHeight + _kFullscreenTopInset,
  );
}

bool _isIOSNotchedPortrait({
  required Size viewportSize,
  required EdgeInsets viewPadding,
  required bool isIOS,
}) {
  return isIOS &&
      viewportSize.height > viewportSize.width &&
      viewPadding.top >= 44.0 &&
      viewPadding.left == 0 &&
      viewPadding.right == 0;
}

double _clampX(double x, double childWidth, double viewportWidth) {
  return x.clamp(0.0, math.max(0.0, viewportWidth - childWidth)).toDouble();
}

_HorizontalSpan? _firstFittingSpan(
  List<_HorizontalSpan> spans,
  double requiredWidth,
) {
  for (final _HorizontalSpan span in spans) {
    if (span.width >= requiredWidth) return span;
  }
  return null;
}

_HorizontalSpan? _lastFittingSpan(
  List<_HorizontalSpan> spans,
  double requiredWidth,
) {
  for (int i = spans.length - 1; i >= 0; i -= 1) {
    if (spans[i].width >= requiredWidth) return spans[i];
  }
  return null;
}

_HorizontalSpan? _spanContaining(List<_HorizontalSpan> spans, double x) {
  for (final _HorizontalSpan span in spans) {
    if (span.start <= x && span.end >= x) return span;
  }
  return null;
}

List<_HorizontalSpan> _subtractBlockedSpans({
  required double safeLeft,
  required double safeRight,
  required List<_HorizontalSpan> blocked,
}) {
  if (safeRight <= safeLeft) {
    return const <_HorizontalSpan>[];
  }
  if (blocked.isEmpty) {
    return <_HorizontalSpan>[_HorizontalSpan(safeLeft, safeRight)];
  }
  final List<_HorizontalSpan> sorted = <_HorizontalSpan>[
    for (final _HorizontalSpan span in blocked)
      if (span.end > span.start) span,
  ]..sort((a, b) => a.start.compareTo(b.start));

  final List<_HorizontalSpan> result = <_HorizontalSpan>[];
  double cursor = safeLeft;
  for (final _HorizontalSpan obstacle in sorted) {
    if (obstacle.end <= cursor) continue;
    if (obstacle.start >= safeRight) break;
    if (obstacle.start > cursor) {
      result.add(_HorizontalSpan(cursor, math.min(obstacle.start, safeRight)));
    }
    cursor = math.max(cursor, math.min(obstacle.end, safeRight));
  }
  if (cursor < safeRight) {
    result.add(_HorizontalSpan(cursor, safeRight));
  }
  return result;
}

class ReaderStatusOverlayLayoutDelegate extends MultiChildLayoutDelegate {
  ReaderStatusOverlayLayoutDelegate({
    required this.viewPadding,
    required this.fullscreen,
    required this.displayCutouts,
    required this.isIOS,
  });

  final EdgeInsets viewPadding;
  final bool fullscreen;
  final List<Rect> displayCutouts;
  final bool isIOS;

  @override
  void performLayout(Size size) {
    final BoxConstraints childConstraints = BoxConstraints.loose(size);
    final Size? batterySize = hasChild(ReaderStatusSlot.battery)
        ? layoutChild(ReaderStatusSlot.battery, childConstraints)
        : null;
    final Size? progressSize = hasChild(ReaderStatusSlot.progress)
        ? layoutChild(ReaderStatusSlot.progress, childConstraints)
        : null;
    final Size? clockSize = hasChild(ReaderStatusSlot.clock)
        ? layoutChild(ReaderStatusSlot.clock, childConstraints)
        : null;

    final ReaderStatusOverlayLayout layout = computeReaderStatusOverlayLayout(
      viewportSize: size,
      viewPadding: viewPadding,
      fullscreen: fullscreen,
      displayCutouts: displayCutouts,
      isIOS: isIOS,
      batterySize: batterySize,
      progressSize: progressSize,
      clockSize: clockSize,
    );

    if (layout.battery case final Offset offset?) {
      positionChild(ReaderStatusSlot.battery, offset);
    }
    if (layout.progress case final Offset offset?) {
      positionChild(ReaderStatusSlot.progress, offset);
    }
    if (layout.clock case final Offset offset?) {
      positionChild(ReaderStatusSlot.clock, offset);
    }
  }

  @override
  bool shouldRelayout(covariant ReaderStatusOverlayLayoutDelegate oldDelegate) {
    return oldDelegate.viewPadding != viewPadding ||
        oldDelegate.fullscreen != fullscreen ||
        oldDelegate.isIOS != isIOS ||
        !listEquals(oldDelegate.displayCutouts, displayCutouts);
  }
}
