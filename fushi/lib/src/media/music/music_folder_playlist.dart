import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/privacy/media_visibility.dart';

/// 目录内文件先于子目录，每层独立自然排序，数字部分按数字比较。
int compareMusicFolderPaths(String left, String right) {
  final List<String> a = p.split(left);
  final List<String> b = p.split(right);
  for (int i = 0; i < a.length && i < b.length; i++) {
    final bool endA = i == a.length - 1;
    final bool endB = i == b.length - 1;
    if (endA != endB) return endA ? -1 : 1;
    final int order = naturalCompare(a[i], b[i]);
    if (order != 0) return order;
    final int tie = a[i].compareTo(b[i]);
    if (tie != 0) return tie;
  }
  return a.length.compareTo(b.length);
}

/// 目录 [root]（含子目录）下的在库曲目，按 [compareMusicFolderPaths] 的次序。目录要先扫过
/// （`MusicAudioIntake.importMusicFolder`）。[visibility] 藏起来的不算；null = 上锁的也算。
///
/// 按路径选曲、不按来源选：同一首曲目的 `sourceId` 归最后扫到它的那个来源，来源互相
/// 嵌套时目录下的曲目可能挂在上层或下层来源名下。
Future<List<String>> _musicFolderTrackUids(
  FushiDatabase db, {
  required String root,
  required MediaVisibility? visibility,
}) async {
  final String dir = p.normalize(root);
  final List<({String id, String path, int sequence})> entries =
      <({String id, String path, int sequence})>[
        for (final MusicTrackRow row in await db.listMusicTracks())
          if (row.hiddenAt == null &&
              (visibility == null ||
                  (!visibility.hidesMusicTrack(row.trackUid) &&
                      (row.albumUid == null ||
                          !visibility.hidesMusicAlbum(row.albumUid!)))))
            if (rootRegistry.tryResolveNullable(row.path) case final String file
                when p.isAbsolute(file) && p.isWithin(dir, file))
              (id: row.trackUid, path: file, sequence: row.trackNo ?? 0),
      ];
  entries.sort((
    ({String id, String path, int sequence}) a,
    ({String id, String path, int sequence}) b,
  ) {
    final int result = compareMusicFolderPaths(a.path, b.path);
    if (result != 0) return result;
    final int order = a.sequence.compareTo(b.sequence);
    return order == 0 ? a.id.compareTo(b.id) : order;
  });
  return <String>[for (final row in entries) row.id];
}

/// 用目录 [root]（含子目录）下的在库曲目创建独立歌单；不改专辑归属、不修改标签或已有
/// 歌单。目录要先扫过。没有曲目时不建、回 null。
Future<MusicPlaylistRow?> createMusicFolderPlaylist(
  FushiDatabase db, {
  required String root,
}) async {
  final List<String> uids = await _musicFolderTrackUids(
    db,
    root: root,
    visibility: await MediaVisibility.load(db),
  );
  if (uids.isEmpty) return null;
  return db.createMusicPlaylist(
    p.basename(p.normalize(root)),
    at: DateTime.now().millisecondsSinceEpoch,
    trackUids: uids,
  );
}

/// 把目录 [root]（含子目录）下的在库曲目按同一次序追加到歌单 [playlistUid] 末尾，歌单里已有
/// 的跳过，回新加的条数。上锁的也加：歌单页自己按解锁状态藏。目录要先扫过。
Future<int> appendMusicFolderToPlaylist(
  FushiDatabase db, {
  required String root,
  required String playlistUid,
}) async {
  final Set<String> existing = <String>{
    for (final MusicPlaylistEntryRow e in await db.listMusicPlaylistEntries(
      playlistUid,
    ))
      e.trackUid,
  };
  final List<String> fresh = <String>[
    for (final String uid in await _musicFolderTrackUids(
      db,
      root: root,
      visibility: null,
    ))
      if (!existing.contains(uid)) uid,
  ];
  if (fresh.isNotEmpty) {
    await db.addMusicPlaylistEntries(
      playlistUid,
      fresh,
      at: DateTime.now().millisecondsSinceEpoch,
    );
  }
  return fresh.length;
}
