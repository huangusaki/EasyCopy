import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// 标签内页面共用一个 Flutter 路由，左缘手势交给应用自己的返回栈。
class IosBackGesture extends StatefulWidget {
  const IosBackGesture({
    required this.onBack,
    required this.canSwipe,
    super.key,
  });

  final VoidCallback onBack;
  final bool Function() canSwipe;

  @override
  State<IosBackGesture> createState() => _IosBackGestureState();
}

class _RightEdgeDragRecognizer extends HorizontalDragGestureRecognizer {
  _RightEdgeDragRecognizer({super.supportedDevices});

  late double _startY;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _startY = event.position.dy;
    super.addAllowedPointer(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final double slop = computeHitSlop(pointerDeviceKind, gestureSettings);
    final double dx = globalDistanceMoved;
    final double dy = (lastPosition.global.dy - _startY).abs();
    // 两轴同时越过阈值时，先判断方向，避免抢走列表的纵向滚动。
    if (dx < -slop || (dy > slop && dy >= dx)) {
      resolve(GestureDisposition.rejected);
      return false;
    }
    return dx > slop;
  }

  void abortTracking() {
    resolve(GestureDisposition.rejected);
  }
}

class _IosBackGestureState extends State<IosBackGesture> {
  final Set<int> _touchPointers = <int>{};
  Offset? _start;
  late final _RightEdgeDragRecognizer _drag = _RightEdgeDragRecognizer(
    supportedDevices: const <PointerDeviceKind>{PointerDeviceKind.touch},
  )..onEnd = _end;

  void _end(DragEndDetails details) {
    final Offset? start = _start;
    _start = null;
    if (start == null || !widget.canSwipe()) return;
    final Offset delta = details.globalPosition - start;
    if (delta.dx <= delta.dy.abs()) return;
    final double velocity = details.primaryVelocity ?? 0;
    final double threshold = (MediaQuery.sizeOf(context).width * 0.2)
        .clamp(64, 120)
        .toDouble();
    if (delta.dx >= (velocity >= 650 ? 32 : threshold) && velocity > -650) {
      widget.onBack();
    }
  }

  void _releasePointer(int pointer, {required bool clearStart}) {
    _touchPointers.remove(pointer);
    if (clearStart) {
      _start = null;
    }
  }

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double edge = math.max(20, MediaQuery.viewPaddingOf(context).left);
    return Positioned.fill(
      // 只在左缘参与向右拖动竞争，第二指落下时立刻让出给缩放等下层手势。
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (PointerDownEvent event) {
          if (event.kind != PointerDeviceKind.touch) {
            return;
          }
          _touchPointers.add(event.pointer);
          if (_touchPointers.length > 1) {
            _start = null;
            _drag.abortTracking();
            return;
          }
          if (event.localPosition.dx > edge || !widget.canSwipe()) {
            _start = null;
            return;
          }
          _start = event.position;
          _drag.addPointer(event);
        },
        onPointerUp: (PointerUpEvent event) {
          if (event.kind != PointerDeviceKind.touch) return;
          _releasePointer(event.pointer, clearStart: false);
        },
        onPointerCancel: (PointerCancelEvent event) {
          if (event.kind != PointerDeviceKind.touch) return;
          _releasePointer(event.pointer, clearStart: true);
        },
      ),
    );
  }
}
