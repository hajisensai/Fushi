import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/music_plugin_identity.dart';
import 'package:fushi_engine/privacy/media_lock.dart';

/// 同步不受本次会话解锁状态影响。插件身份是不可逆摘要，存在插件锁时只发布
/// 能反查到公开来源的插件曲目。未入库的曲目和专辑没有可供反查的来源。
final class MusicSyncScope {
  MusicSyncScope._(
    this._locks,
    this._pluginLocks,
    this._publicIds,
    this._lockedTracks,
  );

  final MediaLockSnapshot _locks;
  final Set<String> _pluginLocks;
  final Set<String> _publicIds;
  final Set<String> _lockedTracks;

  static Future<MusicSyncScope> load(FushiDatabase db) async {
    final MediaLockSnapshot locks = await MediaLockSnapshot.load(db);
    final Set<String> plugins = db.lockedMusicPluginIds();
    final Set<String> known = <String>{};
    final Set<String> blocked = <String>{};
    if (!locks.isEmpty) {
      for (final MusicTrackUidAliasRow alias
          in await db.select(db.musicTrackUidAliases).get()) {
        if (locks.isMusicTrackLocked(alias.trackUid)) {
          blocked.add(alias.aliasUid);
        }
      }
    }
    if (plugins.isNotEmpty) {
      final $MusicRemoteTracksTable remote = db.musicRemoteTracks;
      for (final TypedResult row
          in await (db.selectOnly(remote)
                ..addColumns(<Expression<Object>>[
                  remote.trackUid,
                  remote.sourceKey,
                  remote.albumId,
                ])
                ..where(
                  remote.kind.equals('plugin') &
                      remote.sourceKey.isNotIn(plugins),
                ))
              .get()) {
        known.add(row.read(remote.trackUid)!);
        if (row.read(remote.albumId) case final String id) {
          known.add(musicPluginAlbumUid(row.read(remote.sourceKey)!, id));
        }
      }
    }
    return MusicSyncScope._(locks, plugins, known, blocked);
  }

  bool hidesAlbum(String key) =>
      _locks.isMusicAlbumLocked(key) ||
      (_pluginLocks.isNotEmpty &&
          key.startsWith('plga') &&
          !_publicIds.contains(key));

  bool hidesTrack(String key) =>
      _locks.isMusicTrackLocked(key) ||
      _lockedTracks.contains(key) ||
      (_pluginLocks.isNotEmpty &&
          key.startsWith('plg') &&
          !_publicIds.contains(key));
}
