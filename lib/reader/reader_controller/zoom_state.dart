class ReaderZoomController {
  static const double doubleTapTargetScale = 2.2;

  bool _zoomed = false;

  bool _isScaleGestureActive = false;
  double _scale = 1.0;
  double _baseScale = 1.0;
  double _panOffsetX = 0;
  double _panOffsetY = 0;

  bool get isScaleGestureActive => _isScaleGestureActive;
  bool get isLocked => _isScaleGestureActive || _zoomed;
  double get scale => _scale;
  double get panOffsetX => _panOffsetX;
  double get panOffsetY => _panOffsetY;

  /// 计算双击放大到 [targetScale] 时，保持 [focalX]/[focalY] 在视口中原位不跳动的目标平移偏移。
  static ({double x, double y}) computeDoubleTapPanOffset({
    required double focalX,
    required double focalY,
    required double viewportWidth,
    required double viewportHeight,
    required double targetScale,
  }) {
    if (targetScale <= 1.01 || viewportWidth <= 0 || viewportHeight <= 0) {
      return (x: 0, y: 0);
    }
    final double maxPanX = viewportWidth * (targetScale - 1) / 2;
    final double maxPanY = viewportHeight * (targetScale - 1) / 2;
    final double rawX = (viewportWidth / 2 - focalX) * (targetScale - 1);
    final double rawY = (viewportHeight / 2 - focalY) * (targetScale - 1);
    return (
      x: rawX.clamp(-maxPanX, maxPanX).toDouble(),
      y: rawY.clamp(-maxPanY, maxPanY).toDouble(),
    );
  }

  bool setZoomTransform({
    required double scale,
    required double panOffsetX,
    required double panOffsetY,
    required bool zoomed,
  }) {
    final double nextScale = scale.clamp(1.0, 4.0).toDouble();
    final double nextPanX = nextScale <= 1.01 ? 0 : panOffsetX;
    final double nextPanY = nextScale <= 1.01 ? 0 : panOffsetY;
    final bool nextZoomed = zoomed && nextScale > 1.01;
    if (_scale == nextScale &&
        _panOffsetX == nextPanX &&
        _panOffsetY == nextPanY &&
        _zoomed == nextZoomed) {
      return false;
    }
    _scale = nextScale;
    _panOffsetX = nextPanX;
    _panOffsetY = nextPanY;
    _zoomed = nextZoomed;
    return true;
  }

  bool startPinch() {
    _baseScale = _scale;
    return _setScaleGestureActive(true);
  }

  bool updatePinch(double relativeScale) {
    final double nextScale = (_baseScale * relativeScale).clamp(1.0, 4.0);
    if ((nextScale - _scale).abs() < 0.005) {
      return false;
    }
    _scale = nextScale;
    return true;
  }

  bool endPinch() {
    bool changed = _setScaleGestureActive(false);
    if (_scale <= 1.02) {
      changed = _resetViewportZoom() || changed;
    } else {
      changed = !_zoomed || changed;
      _zoomed = true;
    }
    return changed;
  }

  bool updatePanOffset({required double x, required double y}) {
    if (_panOffsetX == x && _panOffsetY == y) {
      return false;
    }
    _panOffsetX = x;
    _panOffsetY = y;
    return true;
  }

  bool reset() {
    if (!_isScaleGestureActive && !_zoomed && _scale <= 1.01) {
      return false;
    }
    _isScaleGestureActive = false;
    _zoomed = false;
    _scale = 1.0;
    _panOffsetX = 0;
    _panOffsetY = 0;
    return true;
  }

  bool _setScaleGestureActive(bool value) {
    if (_isScaleGestureActive == value) {
      return false;
    }
    _isScaleGestureActive = value;
    return true;
  }

  bool _resetViewportZoom() {
    bool changed = false;
    if (_scale != 1.0) {
      _scale = 1.0;
      changed = true;
    }
    if (_panOffsetX != 0 || _panOffsetY != 0) {
      _panOffsetX = 0;
      _panOffsetY = 0;
      changed = true;
    }
    changed = _zoomed || changed;
    _zoomed = false;
    return changed;
  }
}
