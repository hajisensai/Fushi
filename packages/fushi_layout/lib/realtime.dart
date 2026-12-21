import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'fushi_layout.dart';
import 'session.dart';

/// 独占一个会话和当前位图。每次加载从首帧开始计时，渲染期间跳过过期的显示节拍。
final class FlPlayback extends ChangeNotifier {
  FlPlayback(this._session, TickerProvider vsync) {
    _ticker = vsync.createTicker(_onFrame);
  }
  final FlSession _session;
  late final Ticker _ticker;
  FlRaster? _frame;
  FlRaster? get frame => _frame;
  bool _closed = false, _loading = false, _pending = false, _failed = false;
  bool get playing => _ticker.isActive;
  bool get loading => _loading;
  bool get failed => _failed;
  bool get finished => _frame != null && _frame!.timeline!.next == null;
  Duration _base = Duration.zero;
  int _generation = 0;

  Future<void> load(String html, FlSettings view) async {
    if (_closed) throw StateError('播放会话已关闭');
    _ticker.stop();
    final generation = ++_generation;
    _failed = false;
    _loading = true;
    notifyListeners();
    try {
      final page = await _session.loadRealtime(html, view);
      if (_closed || generation != _generation) {
        page.image.dispose();
        return;
      }
      _replace(page);
      _base = Duration.zero;
      if (!finished) _ticker.start();
    } catch (_) {
      if (!_closed && generation == _generation) _failed = true;
    } finally {
      if (!_closed && generation == _generation) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  void pause() {
    if (_closed || !playing) return;
    _ticker.stop();
    notifyListeners();
  }

  void resume() {
    if (_closed || _loading || playing || _failed || finished || frame == null)
      return;
    _base = _frame!.timeline!.elapsed;
    _ticker.start();
    notifyListeners();
  }

  void _onFrame(Duration time) {
    final current = frame;
    if (_closed || _pending || current == null || _loading) return;
    final next = current.timeline!.next;
    final elapsed = _base + time;
    if (next == null || elapsed < next) return;
    _pending = true;
    unawaited(_advance(current, elapsed, _generation));
  }

  Future<void> _advance(
    FlRaster current,
    Duration elapsed,
    int generation,
  ) async {
    try {
      final next = await _session.tick(current, elapsed);
      if (_closed || generation != _generation) {
        next.image.dispose();
        return;
      }
      _replace(next);
      if (finished) _ticker.stop();
    } catch (_) {
      if (!_closed && generation == _generation) {
        _ticker.stop();
        _failed = true;
      }
    } finally {
      _pending = false;
      if (!_closed && generation == _generation) notifyListeners();
    }
  }

  void _replace(FlRaster page) {
    final old = _frame;
    _frame = page;
    if (old != null)
      SchedulerBinding.instance.addPostFrameCallback((_) {
        old.image.dispose();
      });
  }

  @override
  void dispose() {
    _closed = true;
    _ticker.dispose();
    _frame?.image.dispose();
    _frame = null;
    unawaited(_session.close().catchError((Object _) {}));
    super.dispose();
  }
}
