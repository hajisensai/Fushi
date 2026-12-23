/// 引擎就地更新漫画卷的页表时，app 这一侧的占用口（[MangaAudioVolumeGate]，BUG-6339）：
/// 这一卷有没有任务在跑、放开正在播的文件、与手工编辑排同一条队。
///
/// 引擎装配（`engine_bindings.dart`）在每个 isolate 入口都要装，那时还没有 `AppModel`；任务表
/// 挂在 `AppModel` 上，由主界面启动时 `bindMangaAudioPageUpdates` 绑进来。没绑的 isolate
/// （弹窗、副屏、后台）里没有这些任务，不会忙，只排队。
library;

import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';

import 'package:fushi/src/media/manga/audio/manga_audio_write_gate.dart';

/// 任务表这一头：忙在什么上、怎么停掉这一卷的播放。
typedef MangaAudioVolumeActivity = ({
  String? Function(String bookKey) busyReason,
  Future<void> Function(String bookKey) stopPlayback,
});

final class AppMangaAudioVolumeGate implements MangaAudioVolumeGate {
  const AppMangaAudioVolumeGate();

  /// 主界面绑进来的任务表；null = 这个 isolate 里没有漫画有声的任务。
  static MangaAudioVolumeActivity? activity;

  @override
  String? busyReason(String bookKey) => activity?.busyReason(bookKey);

  @override
  Future<void> releaseFiles(String bookKey) async =>
      activity?.stopPlayback(bookKey);

  @override
  Future<T> serialize<T>(String bookKey, Future<T> Function() body) =>
      mangaAudioWriteGate.run(bookKey, body);
}
