import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart'
    show musicLyricsTrackRefOf;
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart'
    show MusicLyricsTrackRef;
import 'package:fushi/src/media/music/music_library_data.dart'
    show musicPlayItemOf;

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

/// 曲目行 → 歌词解析所需的信息，与播放这首时用的同一份。
Future<MusicLyricsTrackRef> ctlMusicLyricsRef(
  FushiDatabase db,
  MusicTrackRow track,
) async {
  final String? albumUid = track.albumUid;
  return musicLyricsTrackRefOf(
    musicPlayItemOf(
      track,
      album: albumUid == null ? null : await db.getMusicAlbum(albumUid),
    ),
  );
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
