import 'dart:async';

import 'package:fushi/src/media/video/seek_tracker.dart';

/// 站点 `<video>` 上在途 seek 的唯一记账处：播放器档（`WebVideoPlatformPlayer`）与内置
/// 网页播放页共用，都以 [SeekEventSource] 的身份把收场回报给 [SeekTracker]。
///
/// 页面 glue 的 `seek(ms, id)` 带序号；连发时 glue 只执行最后一条，所以这里只有一条
/// 在途记录（最后一次 [begin]）。它只有 [_end] 一个出口，每个出口都对应页面的一个真实
/// 事实，没有时间寿命：
///
/// - [begin]：下一条命令顶替了它（glue 只执行最后一条）；
/// - [done]：glue 的 seek 回执（成败都算收场）；
/// - [notSent]：命令没能交给页面；
/// - [abort]：这条 seek 所在的视频 / 文档 / 渲染进程没了（换集、整页重载、进程死亡），
///   回执不会再来。
class WebVideoSeekLedger implements SeekEventSource {
  int _seq = 0;
  int? _pendingId;
  int _pendingTargetMs = 0;
  Object? _pendingTag;
  Object? _nextTag;

  final StreamController<SeekBackendEvent> _events =
      StreamController<SeekBackendEvent>.broadcast(sync: true);

  @override
  Stream<SeekBackendEvent> get seekEvents => _events.stream;

  @override
  void tagNextSeek(Object tag) => _nextTag = tag;

  /// 有 seek 在途。
  bool get inFlight => _pendingId != null;

  /// 在途 seek 的目标；没有为 null。
  int? get pendingTargetMs => _pendingId == null ? null : _pendingTargetMs;

  /// 登记一条即将发给页面的 seek，返回要随命令带过去的序号。上一条在途的被顶替
  /// （glue 也只执行最后一条），先按它的身份发一项顶替——每条命令恰好收场一次：新这条
  /// 不带身份（回前台重建解码链的原地 seek）时，旧身份的在途记录不能没人收场。
  int begin(int targetMs) {
    _end(SeekOutcome.superseded);
    final int id = ++_seq;
    _pendingId = id;
    _pendingTargetMs = targetMs;
    _pendingTag = _nextTag;
    _nextTag = null;
    return id;
  }

  /// 序号为 [id] 的命令没发出去。已被顶替的忽略。
  void notSent(int id) {
    if (_pendingId == id) _end(SeekOutcome.failed);
  }

  /// glue 的 seek 回执。[id] 为 null 是不带序号的旧 glue，算在途那一条的。
  void done({required int? id, required bool ok}) {
    if (id == null || id == _pendingId) {
      _end(ok ? SeekOutcome.landed : SeekOutcome.failed);
    }
  }

  /// 站点在没有 seek 的情况下把一帧显示了出来（缓冲结束、帧刚变得可截）：按
  /// [SeekEventSource] 的约定发一项不带身份的落地（「新帧已在屏上」），不收场任何在途
  /// 记录。
  void framePresented() {
    if (_events.isClosed) return;
    _events.add(const SeekBackendEvent.landed());
  }

  /// 在途 seek 所在的视频 / 文档 / 渲染进程没了：它不会再有回执。
  void abort() => _end(SeekOutcome.failed);

  void _end(SeekOutcome outcome, {int? positionMs}) {
    if (_pendingId == null) return;
    _pendingId = null;
    final Object? tag = _pendingTag;
    _pendingTag = null;
    if (_events.isClosed) return;
    _events.add(SeekBackendEvent(outcome, tag: tag, positionMs: positionMs));
  }

  Future<void> dispose() async {
    abort();
    await _events.close();
  }
}
