import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  test('来源、快照与插件派生数据在清空设备索引之前过滤，公开记录保留', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement(
      'INSERT INTO media_sources (id,label,media_kind,root_path,created_at) '
      "VALUES (1,'a','music','/one',1),(2,'b','music','/one2',1)",
    );
    await db.lockMusicSource(1);
    await db.customStatement(
      'INSERT INTO music_play_events (track_uid,started_at,path) VALUES '
      "('local',1,'fushi-src://1/file'), ('safe',2,'fushi-ext:/one2/file'), ('external',4,'fushi-ext:/one/file'),"
      "('online',3,'fushi-music-plugin://locked.example/1')",
    );
    await db.customStatement(
      'INSERT INTO music_remote_tracks (track_uid,kind,source_key,item_id,title,created_at,updated_at) VALUES '
      "('remote','plugin','locked.example','2','test',1,1),"
      "('open','plugin','other.example','2','test',1,1)",
    );
    for (final String uid in <String>[
      'local',
      'external',
      'safe',
      'online',
      'remote',
      'open',
    ]) {
      await db.upsertMusicResumePoint(uid, positionMs: 42, updatedAt: 1);
    }
    await stripLockedMusicForBackup(
      db,
      lockedPlugins: <String>{'locked.example'},
    );
    expect((await db.select(db.mediaSources).get()).single.id, 2);
    expect((await db.select(db.musicPlayEvents).get()).single.trackUid, 'safe');
    expect(
      (await db.select(db.musicRemoteTracks).get()).single.trackUid,
      'open',
    );
    expect(
      (await db.select(db.musicResumePoints).get()).map(
        (MusicResumePointRow row) => row.trackUid,
      ),
      unorderedEquals(<String>['safe', 'open']),
    );
  });
}
