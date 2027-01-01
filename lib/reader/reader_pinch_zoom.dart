import 'package:flutter/gestures.dart' show PointerSignalEvent;
import 'package:flutter/widgets.dart';

class ReaderPinchZoomDetector extends StatefulWidget {
  const ReaderPinchZoomDetector({
    required this.child,
    required this.onPinchStart,
    required this.onPinchUpdate,
    required this.onPinchEnd,
    required this.onPointerSignal,
    super.key,
  });

  final Widget child;
  final VoidCallback onPinchStart;
  final ValueChanged<double> onPinchUpdate;
  final VoidCallback onPinchEnd;
  final ValueChanged<PointerSignalEvent> onPointerSignal;

  @override
  State<ReaderPinchZoomDetector> createState() =>
      _ReaderPinchZoomDetectorState();
}

class _ReaderPinchZoomDetectorState extends State<ReaderPinchZoomDetector> {
  final Map<int, Offset> _pointers = <int, Offset>{};
  double? _initialDistance;

  double _pointerDistance() {
    final positions = _pointers.values.iterator..moveNext();
    final first = positions.current;
    positions.moveNext();
    return (first - positions.current).distance;
  }

  void _handlePointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.position;
    if (_pointers.length == 2 && _initialDistance == null) {
      final double distance = _pointerDistance();
      if (distance > 0) {
        _initialDistance = distance;
        widget.onPinchStart();
      }
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) {
      return;
    }
    _pointers[event.pointer] = event.position;
    final double? initial = _initialDistance;
    if (initial != null) {
      widget.onPinchUpdate(_pointerDistance() / initial);
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_initialDistance != null && _pointers.length < 2) {
      _initialDistance = null;
      widget.onPinchEnd();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: widget.onPointerSignal,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerEnd,
      onPointerCancel: _handlePointerEnd,
      child: widget.child,
    );
  }
}
