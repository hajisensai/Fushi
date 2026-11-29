import 'dart:async';

import 'package:fushi/src/media/video/seek_tracker.dart';

/// 站点 `<video>` 上在途 seek 的唯一记账处：播放器档（`WebVideoPlatformPlayer`）与内置
/// 网页播放页共用，都以 [SeekEventSource] 的身份把收场回报给 [SeekTracker]。
///
/// 页面 glue 的 `seek(ms, id)` 带序号；连发时 glue 只执行最后一条，所以这里只有一条
/// 在途记录（最后一次 [begin]）。它只有 [_end] 一个出口，每个出口都对应页面的一个真实
/// 事实，没有时间寿命：
///
/// - [done]：glue 的 seek 回执（成败都算收场）；
/// - [landedAt]：页面上报的位置已经到了目标（由调用方按自己的时钟判定）；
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
  /// （glue 也只执行最后一条；[SeekTracker] 那边新的记录已顶替旧记录，不另发事件）。
  int begin(int targetMs) {
    final int id = ++_seq;
    _pendingId = id;
    _pendingTargetMs = targetMs;
    _pendingTag = _nextTag;
    _nextTag = null;
    return id;
  }

  /// 序号为 [id] 的命令没发出去。已被顶替的忽略。
  void notSent(int id) {
    if (_pendingId == id) _end(landed: false);
  }

  /// glue 的 seek 回执。[id] 为 null 是不带序号的旧 glue，算在途那一条的。
  void done({required int? id, required bool ok}) {
    if (id == null || id == _pendingId) _end(landed: ok);
  }

  /// 页面上报的位置已经到了在途 seek 的目标。
  void landedAt(int positionMs) => _end(landed: true, positionMs: positionMs);

  /// 在途 seek 所在的视频 / 文档 / 渲染进程没了：它不会再有回执。
  void abort() => _end(landed: false);

  void _end({required bool landed, int? positionMs}) {
    if (_pendingId == null) return;
    _pendingId = null;
    final Object? tag = _pendingTag;
    _pendingTag = null;
    if (_events.isClosed) return;
    _events.add(
      SeekBackendEvent(landed: landed, tag: tag, positionMs: positionMs),
    );
  }

  Future<void> dispose() async {
    abort();
    await _events.close();
  }
}
