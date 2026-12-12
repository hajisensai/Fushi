/// 远程调试窗口（拍板台 Q-VhIhw-1v）：用户手动打开、到点强制关的那一段时间。
///
/// **「开没开」只有 [RemoteDebugWindow.isOpen] 一个判据**，它每次都拿时钟比
/// [RemoteDebugWindow.expiresAt]：到点之后哪怕定时器还没跑（手机进后台、isolate 被挂起），
/// 端点表的功能门（`remote_debug_module.dart`）与推送循环问到的也已经是「关」。定时器
/// 只负责在到点那一刻把状态落成关、通知界面刷新。
///
/// 只在内存里：进程重启 = 关（默认关）。不落盘是有意的——重启后还自动开着的调试口
/// 不是「用户手动打开」。
library;

import 'dart:async';

import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';

/// 窗口状态快照。
final class RemoteDebugWindowState {
  const RemoteDebugWindowState({this.openedAt, this.expiresAt});

  static const RemoteDebugWindowState closed = RemoteDebugWindowState();

  final DateTime? openedAt;

  /// 到期时刻；null = 关着。
  final DateTime? expiresAt;

  bool get isOpen => expiresAt != null;
}

typedef RemoteDebugTimerFactory =
    Timer Function(Duration delay, void Function() callback);

final class RemoteDebugWindow {
  RemoteDebugWindow({DateTime Function()? now, RemoteDebugTimerFactory? timer})
    : _now = now ?? DateTime.now,
      _timer = timer ?? Timer.new;

  final DateTime Function() _now;
  final RemoteDebugTimerFactory _timer;
  final StreamController<RemoteDebugWindowState> _changes =
      StreamController<RemoteDebugWindowState>.broadcast(sync: true);

  DateTime? _openedAt;
  DateTime? _expiresAt;
  Timer? _expiry;

  /// 状态变化（打开、手动关、到点关）。
  Stream<RemoteDebugWindowState> get changes => _changes.stream;

  /// 此刻的状态（到点即关，不等定时器）。
  RemoteDebugWindowState get state {
    _expireIfDue();
    final DateTime? expiresAt = _expiresAt;
    return expiresAt == null
        ? RemoteDebugWindowState.closed
        : RemoteDebugWindowState(openedAt: _openedAt, expiresAt: expiresAt);
  }

  bool get isOpen => state.isOpen;

  DateTime? get expiresAt => state.expiresAt;

  /// 剩余时长；关着回 null。
  Duration? get remaining {
    final DateTime? expiresAt = state.expiresAt;
    return expiresAt?.difference(_now());
  }

  /// 打开（或重新计时）[duration]，夹到 [kRemoteDebugMinWindow]..[kRemoteDebugMaxWindow]。
  RemoteDebugWindowState open(Duration duration) {
    final Duration clamped = duration < kRemoteDebugMinWindow
        ? kRemoteDebugMinWindow
        : (duration > kRemoteDebugMaxWindow ? kRemoteDebugMaxWindow : duration);
    final DateTime now = _now();
    _openedAt = now;
    _expiresAt = now.add(clamped);
    _expiry?.cancel();
    _expiry = _timer(clamped, _onTimer);
    final RemoteDebugWindowState s = state;
    _emit(s);
    return s;
  }

  /// 立刻关。已经关着时什么也不做。
  void close() {
    _expiry?.cancel();
    _expiry = null;
    if (_expiresAt == null) return;
    _openedAt = null;
    _expiresAt = null;
    _emit(RemoteDebugWindowState.closed);
  }

  void _onTimer() {
    _expiry = null;
    // 定时器可能比墙钟早几毫秒醒：到这里一律按到点处理。
    if (_expiresAt == null) return;
    _openedAt = null;
    _expiresAt = null;
    _emit(RemoteDebugWindowState.closed);
  }

  void _expireIfDue() {
    final DateTime? expiresAt = _expiresAt;
    if (expiresAt == null || _now().isBefore(expiresAt)) return;
    _expiry?.cancel();
    _expiry = null;
    _openedAt = null;
    _expiresAt = null;
    _emit(RemoteDebugWindowState.closed);
  }

  void _emit(RemoteDebugWindowState s) {
    if (!_changes.isClosed) _changes.add(s);
  }

  Future<void> dispose() async {
    _expiry?.cancel();
    _expiry = null;
    _openedAt = null;
    _expiresAt = null;
    await _changes.close();
  }
}
