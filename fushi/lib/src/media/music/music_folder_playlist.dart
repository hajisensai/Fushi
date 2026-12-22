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

/// 从刚扫描的来源创建独立歌单；不改专辑归属、不修改标签或已有歌单。
Future<MusicPlaylistRow?> createMusicFolderPlaylist(
  FushiDatabase db, {
  required int sourceId,
  required String root,
}) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  final List<({String id, String path, int sequence})>
  entries = <({String id, String path, int sequence})>[
    for (final MusicTrackRow row in await db.listMusicTracks(
      sourceId: sourceId,
    ))
      if (row.hiddenAt == null &&
          !visibility.hidesMusicTrack(row.trackUid) &&
          (row.albumUid == null || !visibility.hidesMusicAlbum(row.albumUid!)))
        if (rootRegistry.tryResolveNullable(row.path) case final String file)
          (id: row.trackUid, path: file, sequence: row.trackNo ?? 0),
  ];
  if (entries.isEmpty) return null;
  entries.sort((
    ({String id, String path, int sequence}) a,
    ({String id, String path, int sequence}) b,
  ) {
    final int result = compareMusicFolderPaths(a.path, b.path);
    if (result != 0) return result;
    final int order = a.sequence.compareTo(b.sequence);
    return order == 0 ? a.id.compareTo(b.id) : order;
  });
  return db.createMusicPlaylist(
    p.basename(p.normalize(root)),
    at: DateTime.now().millisecondsSinceEpoch,
    trackUids: [for (final row in entries) row.id],
  );
}
