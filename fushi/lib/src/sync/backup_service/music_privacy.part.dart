part of '../backup_service.dart';

/// 在导出副本清空本机索引之前解析关联键。还原点可能来自别的设备，
/// 没有可信的插件目录时（null）按全部插件受保护处理。
@visibleForTesting
Future<void> stripLockedMusicForBackup(
  FushiDatabase db, {
  required Set<String>? lockedPlugins,
  StorageRootTable? hostRoots,
}) async {
  final List<MediaSourceRow> sources = (await db.select(db.mediaSources).get())
      .where((MediaSourceRow s) => s.isMusicLocked)
      .toList();
  await db.transaction(() async {
    if (lockedPlugins?.isNotEmpty == true ||
        await db.shareableLockCredential() == null) {
      await db.customStatement('DELETE FROM media_lock_credentials');
    }
    await db.customStatement(
      'CREATE TEMP TABLE protected_tracks (uid TEXT PRIMARY KEY)',
    );
    await db.customStatement(
      'CREATE TEMP TABLE protected_albums (uid TEXT PRIMARY KEY)',
    );
    await db.customStatement(
      'INSERT OR IGNORE INTO protected_albums SELECT entry_key FROM media_locked_flags '
      "WHERE media_kind='music_album' AND locked_at IS NOT NULL "
      'AND (cleared_at IS NULL OR cleared_at <= locked_at)',
    );
    const String tracks = '(SELECT uid FROM protected_tracks)';
    const String albums = '(SELECT uid FROM protected_albums)';
    await db.customStatement(
      'INSERT OR IGNORE INTO protected_tracks SELECT track_uid FROM music_tracks '
      'WHERE album_uid IN $albums OR scan_album_uid IN $albums',
    );
    final Set<String> tokens = <String>{};
    for (final MediaSourceRow source in sources) {
      final String root = source.rootPath.replaceAll(r'\', '/');
      final String prefix = root.endsWith('/') ? root : '$root/';
      final String sourcePrefix = '${StoredPath.sourcePrefix}${source.id}/';
      tokens.addAll(<String>[root, sourcePrefix]);
      await db.customStatement(
        'INSERT OR IGNORE INTO protected_tracks SELECT track_uid FROM music_tracks WHERE source_id=?',
        <Object>[source.id],
      );
      // 已从索引消失的曲目仍可能有路径快照。按路径段匹配，避免误删同前缀目录。
      await db.customStatement(
        'INSERT OR IGNORE INTO protected_tracks SELECT track_uid FROM music_play_events '
        'WHERE instr(path, ?) = 1 OR album_uid IN $albums OR '
        "instr(lower(replace(path, char(92), '/')), lower(?)) = 1 OR "
        "instr(lower(replace(path, char(92), '/')), lower(?)) = 1",
        <Object>[sourcePrefix, '${StoredPath.externalPrefix}$prefix', prefix],
      );
      await db.customStatement(
        'DELETE FROM source_entries WHERE source_id=?',
        <Object>[source.id],
      );
      // 裸库脱敏导出不借用当前设备的托管根。
      await db.deleteMediaSource(
        source.id,
        hostRoots: hostRoots ?? StorageRootTable(<StorageRootId, String>{}),
      );
    }
    if (lockedPlugins == null) {
      tokens.add('fushi-music-plugin://');
      for (final String table in <String>['preferences', 'profile_settings']) {
        await db.customStatement(
          "DELETE FROM $table WHERE key IN ('music_online_sources','music_lyrics_providers')",
        );
      }
      await db.customStatement(
        "DELETE FROM music_lyrics WHERE source LIKE 'provider:plugin:%' OR source LIKE 'provider:lyrics:%'",
      );
      await db.customStatement(
        "INSERT OR IGNORE INTO protected_tracks SELECT track_uid FROM music_remote_tracks WHERE kind='plugin' "
        "UNION SELECT track_uid FROM music_play_events WHERE path LIKE 'fushi-music-plugin://%'",
      );
    } else {
      for (final String id in lockedPlugins) {
        tokens.addAll(<String>[
          'plugin:$id',
          'fushi-music-plugin://$id/',
          jsonEncode(id),
        ]);
        await db.customStatement(
          'DELETE FROM music_lyrics WHERE source IN (?,?)',
          <Object>['provider:plugin:$id', 'provider:lyrics:$id'],
        );
        await db.customStatement(
          "INSERT OR IGNORE INTO protected_tracks SELECT track_uid FROM music_remote_tracks WHERE kind='plugin' AND source_key=? "
          'UNION SELECT track_uid FROM music_play_events WHERE instr(lower(path), lower(?)) = 1',
          <Object>[id, 'fushi-music-plugin://$id/'],
        );
      }
    }
    await db.customStatement(
      'INSERT OR IGNORE INTO protected_tracks SELECT alias_uid FROM music_track_uid_aliases WHERE track_uid IN $tracks',
    );
    for (final String table in musicUserTables) {
      if (table != 'music_playlists') {
        await db.customStatement(
          'DELETE FROM $table WHERE track_uid IN $tracks',
        );
      }
    }
    for (final String table in <String>[
      'media_locked_flags',
      'media_privacy_flags',
      'media_nsfw_flags',
      'tag_assignments',
      'media_collection_items',
    ]) {
      final String kind = table == 'media_collection_items'
          ? 'media_type'
          : 'media_kind';
      await db.customStatement(
        "DELETE FROM $table WHERE $kind='music_album' AND entry_key IN $albums",
      );
    }
    await _stripBackupActivity(db, games: false);
    await db.customStatement(
      "DELETE FROM media_play_coverage WHERE media_type='music' AND (media_uid IN $tracks OR media_uid IN $albums)",
    );
    // 队列、最近访问和来源顺序也可能序列化在偏好或历史配置里。
    for (final String table in <String>['preferences', 'profile_settings']) {
      for (final String token in tokens.where((String s) => s.isNotEmpty)) {
        await db.customStatement(
          'DELETE FROM $table WHERE instr(lower(key),lower(?))>0 OR '
          "instr(lower(replace(replace(value,char(92)||char(92),'/'),char(92),'/')),lower(?))>0",
          <Object>[token, token],
        );
      }
    }
    await db.customStatement('DROP TABLE protected_tracks');
    await db.customStatement('DROP TABLE protected_albums');
  });
}
