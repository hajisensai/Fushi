/// 本地歌单列表的排序（反馈 E6JyQQf6Qy，拍板台 E6JyQQf6Qy-playlist）。
///
/// 选哪种排序是偏好（[kMusicPlaylistSortPref]）；手动次序存在库里（`music_playlists.sort_order`，
/// v192）。所有列歌单的面——曲库页、加入歌单对话框、伴屏、控制通道、互联 host——都经
/// [sortMusicPlaylists] / [listMusicPlaylistsSorted]，看到的是同一份次序。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;

/// 歌单列表的排序方式。
enum MusicPlaylistSort {
  /// 名称（数字按数值：「第 2 卷」在「第 10 卷」前）。
  name('name'),

  /// 创建时间，新的在前。
  created('created'),

  /// 最近修改（改名 / 增删 / 重排曲目），新的在前。
  updated('updated'),

  /// 用户拖出来的次序。
  manual('manual');

  const MusicPlaylistSort(this.wire);

  /// 落库 / 控制通道的值（冻结）。
  final String wire;

  /// 不认识的值（更新版本写的）回到默认的按名称。
  static MusicPlaylistSort fromWire(String? value) =>
      MusicPlaylistSort.values.firstWhere(
        (MusicPlaylistSort s) => s.wire == value,
        orElse: () => MusicPlaylistSort.name,
      );
}

/// [kMusicPlaylistSortPref] 的键名。
const String kMusicPlaylistSortPrefName = 'music_playlist_sort';

/// 歌单列表用哪种排序（[MusicPlaylistSort.wire]）。
const PrefKey<String> kMusicPlaylistSortPref = PrefKey<String>(
  kMusicPlaylistSortPrefName,
  defaultValue: 'name',
  policy: PrefPolicy.profile,
  kind: PrefKind.setting,
);

int _compareNames(MusicPlaylistRow a, MusicPlaylistRow b) {
  int c = naturalCompare(a.name, b.name);
  if (c == 0) c = a.name.compareTo(b.name);
  return c == 0 ? a.playlistUid.compareTo(b.playlistUid) : c;
}

/// [rows] 按 [sort] 排好的新列表；同值按名字、再按 uid 定死。
List<MusicPlaylistRow> sortMusicPlaylists(
  Iterable<MusicPlaylistRow> rows,
  MusicPlaylistSort sort,
) => rows.toList()
  ..sort(switch (sort) {
    MusicPlaylistSort.name => _compareNames,
    MusicPlaylistSort.created => (MusicPlaylistRow a, MusicPlaylistRow b) {
      final int c = b.createdAt.compareTo(a.createdAt);
      return c == 0 ? _compareNames(a, b) : c;
    },
    MusicPlaylistSort.updated => (MusicPlaylistRow a, MusicPlaylistRow b) {
      final int c = b.updatedAt.compareTo(a.updatedAt);
      return c == 0 ? _compareNames(a, b) : c;
    },
    MusicPlaylistSort.manual => compareMusicPlaylistsManually,
  });

/// [db] 里用户现在选的排序。
Future<MusicPlaylistSort> readMusicPlaylistSort(FushiDatabase db) async =>
    MusicPlaylistSort.fromWire(
      kMusicPlaylistSortPref.decode(
        await db.getPref(kMusicPlaylistSortPrefName),
      ),
    );

/// 全部歌单，按用户选的排序。
Future<List<MusicPlaylistRow>> listMusicPlaylistsSorted(
  FushiDatabase db,
) async => sortMusicPlaylists(
  await db.listMusicPlaylists(),
  await readMusicPlaylistSort(db),
);

/// 换排序（曲库页与操作 `music.playlist.sort` 共用）。第一次切到「手动」（没有一个歌单排过）
/// 时先把 [current] 下的次序记成手动次序，切过去的列表不会自己变样。[write] 落偏好。
Future<void> switchMusicPlaylistSort(
  FushiDatabase db, {
  required MusicPlaylistSort current,
  required MusicPlaylistSort next,
  required int at,
  required Future<void> Function(MusicPlaylistSort sort) write,
}) async {
  if (next == current) return;
  if (next == MusicPlaylistSort.manual) {
    final List<MusicPlaylistRow> rows = await db.listMusicPlaylists();
    if (rows.every((MusicPlaylistRow p) => p.sortOrder == null)) {
      await db.reorderMusicPlaylists(<String>[
        for (final MusicPlaylistRow p in sortMusicPlaylists(rows, current))
          p.playlistUid,
      ], at: at);
    }
  }
  await write(next);
}
