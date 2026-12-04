import 'package:fushi_core/fushi_core.dart'
    show StoredPlaylistEntry, rootRegistry;

/// 测试夹具：按本机路径写出的播放列表各集 → 库内的 `playlist_json` 值（各集路径经写入
/// 边界 [RootRegistry.toStored] 换成逻辑路径，与生产写入同一个换算）。
List<StoredPlaylistEntry> storedPlaylist(
  List<({String title, String path})> episodes,
) => <StoredPlaylistEntry>[
  for (final ({String title, String path}) e in episodes)
    StoredPlaylistEntry(title: e.title, path: rootRegistry.toStored(e.path)),
];

/// [storedPlaylist] 的简写：每集标题即路径。
List<StoredPlaylistEntry> storedPlaylistOfPaths(List<String> paths) =>
    storedPlaylist(<({String title, String path})>[
      for (final String path in paths) (title: path, path: path),
    ]);
