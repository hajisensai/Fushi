import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_remote_tracks.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';

// 控制通道 / AI 看得见哪些音乐：与书、视频同一份判据（[MediaVisibility]，app 里解锁后本次
// 会话都看得见；拍板 design-ctl-lock-session）。这里只放音乐域共用的取法，不另立口径。

Future<MusicTrackRow> requireCtlMusicTrack(FushiDatabase db, CtlCall call) =>
    CtlLibraryLookup(db).requireMusicTrack(call.params['uid'] ?? '');

extension CtlMusicVisibility on MediaVisibility {
  /// 歌单 / 队列里的一条：本地曲目按曲目判，插件曲目另看插件自己上没上锁。
  bool hidesMusicEntry(MusicLibraryEntry entry) =>
      hidesMusicTrack(entry.trackUid) ||
      (entry is MusicRemoteEntry &&
          entry.kind == MusicRemoteTrackKind.plugin &&
          hidesMusicPlugin(entry.track.sourceKey));
}

Future<int> ctlMusicTrackCount(FushiDatabase db) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  return (await db.listMusicTracks())
      .where((MusicTrackRow t) => !visibility.hidesMusicTrack(t.trackUid))
      .length;
}

/// 避免以相同目录、父目录或子目录重复登记，绕过已上锁的扫描根。
Future<void> requireCtlMusicPaths(FushiDatabase db, List<String> paths) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  for (final MediaSourceRow row in await db.getMediaSourcesByKind(
    SourceLibraryKind.music.dbValue,
  )) {
    if (!visibility.hidesMusicSource(row) || row.transport != 'local') continue;
    for (final String path in paths) {
      if (p.equals(path, row.rootPath) ||
          p.isWithin(row.rootPath, path) ||
          p.isWithin(path, row.rootPath)) {
        throw CtlFailure.notFound('路径不可用');
      }
    }
  }
}
