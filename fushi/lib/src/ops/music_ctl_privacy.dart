import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:path/path.dart' as p;

/// 控制通道与 AI 不继承前台的解锁会话。
Future<MusicTrackRow> requireCtlMusicTrack(
  FushiDatabase db,
  CtlCall call,
) async {
  final String uid = call.params['uid'] ?? '';
  final MusicTrackRow? track = await db.getMusicTrack(uid);
  if (track == null ||
      track.deletedAt != null ||
      (track.albumUid != null &&
          await db.isMediaLocked(TagHostKind.musicAlbum, track.albumUid!)) ||
      (track.sourceId != null &&
          await db.isMusicSourceLocked(track.sourceId!))) {
    throw CtlFailure.notFound('曲库里没有曲目 $uid（见 music tracks）');
  }
  return track;
}

/// 作品图谱里的音乐端点（专辑或曲目，给一个）是不是上锁的；与上面同一口径，不认解锁会话。
Future<bool> ctlMusicWorkLocked(
  FushiDatabase db, {
  String? trackUid,
  String? albumUid,
}) async {
  final MediaLockSnapshot locks = await MediaLockSnapshot.load(db);
  return (trackUid != null && locks.isMusicTrackLocked(trackUid)) ||
      (albumUid != null && locks.isMusicAlbumLocked(albumUid));
}

Future<int> ctlMusicTrackCount(FushiDatabase db) async {
  final List<MusicTrackRow> tracks = await db.listMusicTracks();
  final Set<String> hidden = await db.lockedEntryKeys(TagHostKind.musicAlbum);
  return tracks.where((MusicTrackRow t) => !hidden.contains(t.albumUid)).length;
}

/// 避免以相同目录、父目录或子目录重复登记，绕过已上锁的扫描根。
Future<void> requireCtlMusicPaths(FushiDatabase db, List<String> paths) async {
  for (final MediaSourceRow row in await db.getMediaSourcesByKind(
    SourceLibraryKind.music.dbValue,
  )) {
    if (!row.isMusicLocked || row.transport != 'local') continue;
    for (final String path in paths) {
      if (p.equals(path, row.rootPath) ||
          p.isWithin(row.rootPath, path) ||
          p.isWithin(path, row.rootPath)) {
        throw CtlFailure.notFound('路径不可用');
      }
    }
  }
}
