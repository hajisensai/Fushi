import 'dart:async';

import 'package:fushi/src/media/video/seek_tracker.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit/native_seek.dart';

/// libmpv 后端的 [SeekEventSource]：把 media_kit 补丁的 `NativePlayer.seekEvents`
/// （事件队列里的命令回执、`MPV_EVENT_SEEK`、`MPV_EVENT_PLAYBACK_RESTART` 归到各条绝对
/// seek 上）原样转成 [SeekBackendEvent]。
///
/// 请求身份走 `NativePlayer.tagNextSeek`：紧接着的那次 `Player.seek` 在进入时同步认领，
/// 这条命令的每个收场事件都带回同一个对象。没有对应命令的重新起播（载入、循环、相对 /
/// 逐帧 seek）照样转成一项落地，[SeekBackendEvent.tag] 为 null。
class NativeSeekEventSource implements SeekEventSource {
  NativeSeekEventSource(this._player);

  final NativePlayer _player;

  @override
  Stream<SeekBackendEvent> get seekEvents => _player.seekEvents.map(
    (NativeSeekEvent event) => SeekBackendEvent(
      landed: event.phase == NativeSeekPhase.landed,
      tag: event.tag,
      positionMs: event.positionMs,
    ),
  );

  @override
  void tagNextSeek(Object tag) => _player.tagNextSeek(tag);
}
