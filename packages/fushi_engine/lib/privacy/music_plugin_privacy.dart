import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/music_plugin_identity.dart';

/// 入库记录与仅播放过的快照都能反查到来源。只认插件地址中的完整主机名。
Future<Set<String>> collectLockedPluginMusic(
  FushiDatabase db, {
  required Set<String> tracks,
  required Set<String> albums,
  Set<String>? titles,
}) async {
  final Set<String> plugins = db.lockedMusicPluginIds();
  if (plugins.isEmpty) return plugins;
  for (final MusicRemoteTrackRow row
      in await (db.select(db.musicRemoteTracks)..where(
            ($MusicRemoteTracksTable t) =>
                t.kind.equals('plugin') & t.sourceKey.isIn(plugins),
          ))
          .get()) {
    tracks.add(row.trackUid);
    titles?.add(row.title);
    if (row.albumId case final String id) {
      albums.add(musicPluginAlbumUid(row.sourceKey, id));
    }
  }
  final $MusicPlayEventsTable events = db.musicPlayEvents;
  for (final TypedResult row
      in await (db.selectOnly(events, distinct: true)
            ..addColumns(<Expression<Object>>[
              events.trackUid,
              events.path,
              events.albumUid,
              events.title,
            ])
            ..where(events.path.like('$kMusicPluginScheme://%')))
          .get()) {
    final String? id = switch (row.readWithConverter<StoredPath?, String>(
      events.path,
    )) {
      UriPath(:final String uri) => parseMusicPluginTrackPath(uri)?.pluginId,
      _ => null,
    };
    if (id == null || !plugins.contains(id)) continue;
    tracks.add(row.read(events.trackUid)!);
    if (row.read(events.albumUid) case final String album) albums.add(album);
    if (row.read(events.title) case final String title) titles?.add(title);
  }
  return plugins;
}
