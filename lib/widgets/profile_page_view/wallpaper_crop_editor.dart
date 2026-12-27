part of '../profile_page_view.dart';

/// 壁纸裁剪选区编辑器，返回 0~1 的归一化 Rect。
class WallpaperCropEditorPage extends StatefulWidget {
  const WallpaperCropEditorPage({
    required this.imagePath,
    required this.initialCrop,
    super.key,
  });

  final String imagePath;
  final Rect initialCrop;

  @override
  State<WallpaperCropEditorPage> createState() =>
      _WallpaperCropEditorPageState();
}

enum _CropDragMode { none, move, topLeft, topRight, bottomLeft, bottomRight }

class _WallpaperCropEditorPageState extends State<WallpaperCropEditorPage> {
  static const double _handleHitRadius = 30;
  static const double _minExtent = WallpaperPreferences.minCropExtent;

  ui.Image? _image;
  bool _failed = false;
  late final ImageStream _stream;
  late final ImageStreamListener _streamListener;

  late double _left;
  late double _top;
  late double _width;
  late double _height;

  Rect _displayRect = Rect.zero;
  _CropDragMode _dragMode = _CropDragMode.none;
  Offset _lastPanPosition = Offset.zero;

  @override
  void initState() {
    super.initState();
    _width = widget.initialCrop.width.clamp(_minExtent, 1.0);
    _height = widget.initialCrop.height.clamp(_minExtent, 1.0);
    _left = widget.initialCrop.left.clamp(0.0, 1.0 - _width);
    _top = widget.initialCrop.top.clamp(0.0, 1.0 - _height);
    _resolveImage();
  }

  @override
  void dispose() {
    _stream.removeListener(_streamListener);
    _image?.dispose();
    super.dispose();
  }

  void _resolveImage() {
    _stream = wallpaperImageProvider(
      widget.imagePath,
    ).resolve(ImageConfiguration.empty);
    _streamListener = ImageStreamListener(
      (ImageInfo info, bool _) {
        if (!mounted) {
          info.dispose();
          return;
        }
        setState(() {
          _image?.dispose();
          _image = info.image;
        });
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!mounted) {
          return;
        }
        setState(() => _failed = true);
      },
    );
    _stream.addListener(_streamListener);
  }

  Rect _computeDisplayRect(Size stage, ui.Image image) {
    final double imageAspect = image.width / image.height;
    final double stageAspect = stage.width / stage.height;
    double w;
    double h;
    if (imageAspect > stageAspect) {
      w = stage.width;
      h = w / imageAspect;
    } else {
      h = stage.height;
      w = h * imageAspect;
    }
    final double dx = (stage.width - w) / 2;
    final double dy = (stage.height - h) / 2;
    return Rect.fromLTWH(dx, dy, w, h);
  }

  Rect get _selectionPx {
    return Rect.fromLTWH(
      _displayRect.left + _left * _displayRect.width,
      _displayRect.top + _top * _displayRect.height,
      _width * _displayRect.width,
      _height * _displayRect.height,
    );
  }

  void _onPanStart(DragStartDetails details) {
    if (_displayRect.isEmpty) {
      return;
    }
    final Offset position = details.localPosition;
    final Rect selection = _selectionPx;
    _dragMode = _resolveDragMode(position, selection);
    _lastPanPosition = position;
  }

  _CropDragMode _resolveDragMode(Offset position, Rect selection) {
    bool near(Offset corner) =>
        (position - corner).distance <= _handleHitRadius;
    if (near(selection.topLeft)) {
      return _CropDragMode.topLeft;
    }
    if (near(selection.topRight)) {
      return _CropDragMode.topRight;
    }
    if (near(selection.bottomLeft)) {
      return _CropDragMode.bottomLeft;
    }
    if (near(selection.bottomRight)) {
      return _CropDragMode.bottomRight;
    }
    if (selection.contains(position)) {
      return _CropDragMode.move;
    }
    return _CropDragMode.none;
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (_dragMode == _CropDragMode.none || _displayRect.isEmpty) {
      return;
    }
    final Offset position = details.localPosition;
    if (_dragMode == _CropDragMode.move) {
      final Offset delta = position - _lastPanPosition;
      _lastPanPosition = position;
      setState(() {
        _left = (_left + delta.dx / _displayRect.width).clamp(
          0.0,
          1.0 - _width,
        );
        _top = (_top + delta.dy / _displayRect.height).clamp(
          0.0,
          1.0 - _height,
        );
      });
      return;
    }
    // 拖动角点，固定对角。
    final double nx = ((position.dx - _displayRect.left) / _displayRect.width)
        .clamp(0.0, 1.0);
    final double ny = ((position.dy - _displayRect.top) / _displayRect.height)
        .clamp(0.0, 1.0);
    final bool dragLeft =
        _dragMode == _CropDragMode.topLeft ||
        _dragMode == _CropDragMode.bottomLeft;
    final bool dragTop =
        _dragMode == _CropDragMode.topLeft ||
        _dragMode == _CropDragMode.topRight;
    setState(() {
      final double right = dragLeft
          ? _left + _width
          : nx.clamp(_left + _minExtent, 1.0);
      final double bottom = dragTop
          ? _top + _height
          : ny.clamp(_top + _minExtent, 1.0);
      if (dragLeft) _left = nx.clamp(0.0, right - _minExtent);
      if (dragTop) _top = ny.clamp(0.0, bottom - _minExtent);
      _width = right - _left;
      _height = bottom - _top;
    });
  }

  void _onPanEnd(DragEndDetails details) {
    _dragMode = _CropDragMode.none;
  }

  void _resetCrop() {
    setState(() {
      _left = 0;
      _top = 0;
      _width = 1;
      _height = 1;
    });
  }

  void _confirm() {
    Navigator.of(context).pop(Rect.fromLTWH(_left, _top, _width, _height));
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ui.Image? image = _image;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('调整壁纸选区'),
        actions: <Widget>[
          if (image != null)
            TextButton(
              onPressed: _resetCrop,
              child: const Text('重置', style: TextStyle(color: Colors.white)),
            ),
          if (image != null)
            TextButton(
              onPressed: _confirm,
              child: Text(
                '完成',
                style: TextStyle(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
      body: _failed
          ? const Center(
              child: Text('无法加载图片', style: TextStyle(color: Colors.white70)),
            )
          : image == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: <Widget>[
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: LayoutBuilder(
                      builder:
                          (BuildContext context, BoxConstraints constraints) {
                            _displayRect = _computeDisplayRect(
                              constraints.biggest,
                              image,
                            );
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onPanStart: _onPanStart,
                              onPanUpdate: _onPanUpdate,
                              onPanEnd: _onPanEnd,
                              child: Stack(
                                fit: StackFit.expand,
                                children: <Widget>[
                                  Positioned.fromRect(
                                    rect: _displayRect,
                                    child: RawImage(
                                      image: image,
                                      fit: BoxFit.fill,
                                    ),
                                  ),
                                  Positioned.fill(
                                    child: CustomPaint(
                                      painter: _CropOverlayPainter(
                                        selection: _selectionPx,
                                        accent: colorScheme.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                    ),
                  ),
                ),
                SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: Text(
                    '拖动选区移动，拖动四角调整大小。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  _CropOverlayPainter({required this.selection, required this.accent});

  final Rect selection;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect full = Offset.zero & size;
    final Path scrim = Path.combine(
      PathOperation.difference,
      Path()..addRect(full),
      Path()..addRect(selection),
    );
    canvas.drawPath(
      scrim,
      Paint()..color = Colors.black.withValues(alpha: 0.55),
    );

    canvas.drawRect(
      selection,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = accent,
    );

    final Paint gridPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6
      ..color = Colors.white.withValues(alpha: 0.5);
    for (int i = 1; i < 3; i += 1) {
      final double dx = selection.left + selection.width * i / 3;
      final double dy = selection.top + selection.height * i / 3;
      canvas.drawLine(
        Offset(dx, selection.top),
        Offset(dx, selection.bottom),
        gridPaint,
      );
      canvas.drawLine(
        Offset(selection.left, dy),
        Offset(selection.right, dy),
        gridPaint,
      );
    }

    final Paint handlePaint = Paint()..color = accent;
    const double r = 7;
    for (final Offset corner in <Offset>[
      selection.topLeft,
      selection.topRight,
      selection.bottomLeft,
      selection.bottomRight,
    ]) {
      canvas.drawCircle(corner, r, handlePaint);
    }
  }

  @override
  bool shouldRepaint(_CropOverlayPainter oldDelegate) {
    return oldDelegate.selection != selection || oldDelegate.accent != accent;
  }
}
