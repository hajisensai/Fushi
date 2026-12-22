/// 本地曲目 / 专辑用哪张封面（BUG-5300）：app 的曲目行、专辑页、详情页、首页速览与互联 host
/// （`EngineMusicLibraryHost.cover`）共用这一条规则——
/// 曲目优先保留自己文件里持久化的内嵌封面；没有时与专辑页一样，先目录封面再专辑代表曲目。
library;

import 'package:fushi_core/fushi_core.dart';

/// 封面来源：目录 / 远程封面路径，或「从这个音频文件读内嵌封面」。
typedef MusicCoverSource = ({String? coverPath, String? embeddedFromPath});

/// 空串当没有；两样都没有回 null（消费方据此判断「有没有封面」，不各自再判空）。
MusicCoverSource? musicCoverSourceOrNull({
  String? coverPath,
  String? embeddedFromPath,
}) {
  final String? file = coverPath == null || coverPath.isEmpty
      ? null
      : coverPath;
  final String? embedded = embeddedFromPath == null || embeddedFromPath.isEmpty
      ? null
      : embeddedFromPath;
  return file == null && embedded == null
      ? null
      : (coverPath: file, embeddedFromPath: embedded);
}

/// 纯规则：[albumEmbeddedPath] 是 [MusicAlbumRow.coverTrackUid] 那首的路径（调用方已查好，查不到为 null）。
MusicCoverSource musicCoverSourceOf({
  MusicTrackRow? track,
  MusicAlbumRow? album,
  String? albumEmbeddedPath,
}) {
  if (track != null && track.hasEmbeddedCover) {
    final String? own = rootRegistry.tryResolveNullable(track.path);
    if (own != null && own.isNotEmpty) {
      return (coverPath: null, embeddedFromPath: own);
    }
  }
  final String? dirCover = rootRegistry.tryResolveNullable(album?.coverPath);
  return (
    coverPath: dirCover == null || dirCover.isEmpty ? null : dirCover,
    embeddedFromPath: albumEmbeddedPath,
  );
}

/// 专辑选定的内嵌封面曲目的路径（[MusicAlbumRow.coverTrackUid] → 路径；没有为 null）。
Future<String?> musicAlbumEmbeddedCoverPath(
  FushiDatabase db,
  MusicAlbumRow? album,
) async {
  final String? uid = album?.coverTrackUid;
  if (uid == null) return null;
  return rootRegistry.tryResolveNullable((await db.getMusicTrack(uid))?.path);
}

/// 查库版：[track] 与它的 [album]（专辑页只给 [album]）。
Future<MusicCoverSource> loadMusicCoverSource(
  FushiDatabase db, {
  MusicTrackRow? track,
  MusicAlbumRow? album,
}) async => musicCoverSourceOf(
  track: track,
  album: album,
  albumEmbeddedPath: await musicAlbumEmbeddedCoverPath(db, album),
);
