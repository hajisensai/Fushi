import 'dart:async';

import 'package:fushi/src/media/video/seek_tracker.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';

import 'best_known_position.dart';

/// 测试里扮演播放后端的 [SeekEventSource]：单测不起 Player（宿主没有 libmpv），控制器
/// 的 seek 收场只听后端事件，所以由测试自己回报「落地 / 没发生」。
///
/// 控制器下发前把请求交过来（[tagNextSeek]），这里按下发顺序记在 [commands] 里；回报时
/// 带回同一个对象——与真后端一样按请求身份对账，不按目标毫秒数。
class FakeSeekBackend implements SeekEventSource {
  final StreamController<SeekBackendEvent> _events =
      StreamController<SeekBackendEvent>.broadcast(sync: true);

  /// 交给后端的命令（各自的请求身份），按下发顺序。
  final List<Object> commands = <Object>[];

  @override
  Stream<SeekBackendEvent> get seekEvents => _events.stream;

  @override
  void tagNextSeek(Object tag) => commands.add(tag);

  /// 回报 [tag] 那条命令落地了。
  void land(Object? tag, {int? positionMs}) =>
      _events.add(SeekBackendEvent.landed(tag: tag, positionMs: positionMs));

  /// 回报 [tag] 那条命令没发生（被拒 / 媒体被换掉）。
  void fail(Object? tag) => _events.add(SeekBackendEvent.failed(tag: tag));

  /// 一次不属于任何绝对 seek 的重新起播（载入、循环、相对 / 逐帧 seek）。
  void restartWithoutSeek({int? positionMs}) =>
      land(null, positionMs: positionMs);
}

final Expando<FakeSeekBackend> _backends = Expando<FakeSeekBackend>();

/// 一只没有 Player、接了 [FakeSeekBackend] 的控制器。
VideoPlayerController trackedVideoController() {
  final VideoPlayerController c = VideoPlayerController();
  final FakeSeekBackend backend = FakeSeekBackend();
  _backends[c] = backend;
  c.bindSeekBackend(backend);
  return c;
}

/// [trackedVideoController] 造出来的控制器所接的假后端。
FakeSeekBackend seekBackendOf(VideoPlayerController c) => _backends[c]!;

/// 扮演播放后端：在途的那次 seek 落地了（落点默认就是目标：在途期间的最佳已知位置
/// [VideoPlayerController.resumePositionMs] 就是它）。
void landSeek(VideoPlayerController c, {int? positionMs}) {
  final SeekRequest request = c.seekRequestInFlight!;
  seekBackendOf(
    c,
  ).land(request, positionMs: positionMs ?? bestKnownMs(c.resumePositionMs));
}

/// 扮演播放后端：在途的那次 seek 没发生（命令被拒 / 媒体被换掉）。
void failSeek(VideoPlayerController c) =>
    seekBackendOf(c).fail(c.seekRequestInFlight!);
