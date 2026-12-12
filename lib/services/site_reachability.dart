import 'dart:async';

import 'package:reader/services/debug_trace.dart';

class SiteReachability {
  SiteReachability({
    required Future<bool> Function() probe,
    required void Function(bool offline) onChanged,
  }) : _probe = probe,
       _onChanged = onChanged;

  final Future<bool> Function() _probe;
  final void Function(bool offline) _onChanged;
  bool _isOffline = false;
  bool _running = false;
  int _generation = 0;
  Timer? _timer;
  Future<void>? _pending;

  bool get isOffline => _isOffline;

  void start() {
    _running = true;
    unawaited(check());
  }

  void stop() {
    _running = false;
    _generation++;
    _pending = null;
    _timer?.cancel();
  }

  Future<void> check() {
    if (!_running) return Future<void>.value();
    _timer?.cancel();
    return _pending ??= _check(_generation);
  }

  Future<void> _check(int generation) async {
    try {
      final bool offline = !await Future.sync(_probe);
      if (generation == _generation && offline != _isOffline) {
        _isOffline = offline;
        _onChanged(_isOffline);
      }
    } catch (error) {
      DebugTrace.log('host.reachability_failed', {'error': error.toString()});
    } finally {
      if (generation == _generation) {
        _pending = null;
        _timer = Timer(Duration(seconds: _isOffline ? 8 : 30), check);
      }
    }
  }
}
