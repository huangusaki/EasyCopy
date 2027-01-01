import 'dart:ui';

enum _ZoomGesture { pinch, doubleTap }

class ReaderZoomController {
  _ZoomGesture? _gesture;
  double _scale = 1.0;
  double _baseScale = 1.0;
  Offset _anchor = Offset.zero;
  Offset _halfViewport = Offset.zero;

  bool get isScaleGestureActive => _gesture != null;
  bool get isLocked => isScaleGestureActive || _scale > 1;
  double get scale => _scale;
  double get panOffsetX => _anchor.dx * (_scale - 1);
  double get panOffsetY => _anchor.dy * (_scale - 1);

  // 锚点是缩放前相对视口中心的反向位移，限制锚点即可约束任意倍率的平移。
  Offset _clamp(Offset value) => Offset(
    value.dx.clamp(-_halfViewport.dx, _halfViewport.dx),
    value.dy.clamp(-_halfViewport.dy, _halfViewport.dy),
  );

  void setViewport(Size size) {
    _halfViewport = size.center(Offset.zero);
    _anchor = _clamp(_anchor);
  }

  bool startPinch() {
    _gesture = _ZoomGesture.pinch;
    _baseScale = _scale;
    return true;
  }

  bool updatePinch(double relativeScale) {
    if (_gesture != _ZoomGesture.pinch) return false;
    final nextScale = (_baseScale * relativeScale).clamp(1.0, 4.0);
    if ((nextScale - _scale).abs() < 0.005) return false;
    _scale = nextScale;
    return true;
  }

  bool endPinch() {
    if (_gesture != _ZoomGesture.pinch) return false;
    if (_scale <= 1.02) return reset();
    _gesture = null;
    return true;
  }

  bool startDoubleTap(Offset fromCenter) {
    _gesture = _ZoomGesture.doubleTap;
    _baseScale = _scale;
    if (_scale == 1) _anchor = _clamp(-fromCenter);
    return true;
  }

  bool updateDoubleTap(double progress) {
    if (_gesture != _ZoomGesture.doubleTap) return false;
    final target = _baseScale > 1 ? 1.0 : 2.0;
    _scale = lerpDouble(_baseScale, target, progress)!;
    if (progress == 1) {
      if (target == 1) return reset();
      _gesture = null;
    }
    return true;
  }

  bool panBy(Offset delta) {
    if (isScaleGestureActive || _scale <= 1) return false;
    final next = _clamp(_anchor + delta / (_scale - 1));
    if (_anchor == next) return false;
    _anchor = next;
    return true;
  }

  bool reset() {
    if (!isLocked) return false;
    _gesture = null;
    _scale = 1.0;
    _anchor = Offset.zero;
    return true;
  }
}
