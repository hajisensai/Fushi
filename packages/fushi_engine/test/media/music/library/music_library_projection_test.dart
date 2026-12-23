import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

/// 数查询：总条数、曲目表整表读（不按 uid 过滤的那条列表查询）。
class _Counter extends QueryInterceptor {
  int selects = 0;
  int fullTrackReads = 0;

  void reset() => selects = fullTrackReads = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects++;
    if (statement.startsWith('SELECT * FROM "music_tracks"') &&
        !statement.contains('"track_uid"')) {
      fullTrackReads++;
    }
    return executor.runSelect(statement, args);
  }
}

MusicTracksCompanion _track(
  String uid, {
  String? album,
  int? no,
  String? title,
  int? deletedAt,
}) => MusicTracksCompanion.insert(
  trackUid: uid,
  path: StoredPath.external('/music/$uid.flac'),
  title: title ?? 'T $uid',
  albumUid: Value<String?>(album),
  trackNo: Value<int?>(no),
  deletedAt: Value<int?>(deletedAt),
  fileMtimeAt: 1,
  fileSize: 1,
  addedAt: 1,
);

MusicAlbumsCompanion _album(String uid, {String? title}) =>
    MusicAlbumsCompanion.insert(
      albumUid: uid,
      title: title ?? 'A $uid',
      addedAt: 1,
      updatedAt: 1,
    );

MusicArtistsCompanion _artist(String uid) =>
    MusicArtistsCompanion.insert(artistUid: uid, name: 'N $uid', addedAt: 1);

MusicTrackCreditsCompanion _credit(String track, String artist) =>
    MusicTrackCreditsCompanion.insert(
      trackUid: track,
      artistUid: artist,
      role: 'artist',
      creditName: artist,
    );

Future<void> _seed(FushiDatabase db) => db.transaction(() async {
  for (final String a in <String>['a1', 'a2']) {
    await db.into(db.musicAlbums).insert(_album(a));
    await db.into(db.musicArtists).insert(_artist('ar-$a'));
    for (int i = 1; i <= 3; i++) {
      await db.into(db.musicTracks).insert(_track('$a-$i', album: a, no: i));
      await db.into(db.musicTrackCredits).insert(_credit('$a-$i', 'ar-$a'));
    }
  }
});

/// 投影的每一段都与此刻的整表读逐项相同（含排序）。
Future<void> _expectSameAsDatabase(
  FushiDatabase db,
  MusicLibraryRows rows, {
  String? reason,
}) async {
  expect(rows.tracks, await db.listMusicTracks(), reason: reason);
  expect(rows.albums, await db.listMusicAlbums(), reason: reason);
  expect(rows.artists, await db.listMusicArtists(), reason: reason);
  expect(rows.playlists, await db.listMusicPlaylists(), reason: reason);
  expect(
    rows.playlistEntryTrackUids,
    await db.musicPlaylistEntryTrackUids(),
    reason: reason,
  );
  expect(rows.discs, await db.listMusicDiscSources(), reason: reason);
  expect(
    rows.remoteTracks,
    await db.listMusicRemoteLibraryTracks(),
    reason: reason,
  );
  expect(
    rows.recentTracks,
    await db.listRecentlyPlayedMusicTracks(
      limit: MusicLibraryProjection.recentTrackLimit,
    ),
    reason: reason,
  );
}

void main() {
  late _Counter counter;
  late FushiDatabase db;
  late MusicLibraryProjection projection;

  setUp(() async {
    counter = _Counter();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    await _seed(db);
    projection = MusicLibraryProjection.of(db);
  });

  tearDown(() async {
    MusicLibraryProjection.release(db);
    await db.close();
  });

  /// 订阅并等到首份；返回收到的全部快照。
  Future<(List<MusicLibraryRows>, StreamSubscription<MusicLibraryRows>)>
  listen() async {
    final List<MusicLibraryRows> seen = <MusicLibraryRows>[];
    final StreamSubscription<MusicLibraryRows> sub = projection.watch().listen(
      seen.add,
    );
    await projection.current();
    await pumpEventQueue();
    return (seen, sub);
  }

  test('compareSqliteText 与 SQLite BINARY 同序（含代理对对 U+E000 以上）', () {
    final raw.Database memory = raw.sqlite3.openInMemory();
    addTearDown(memory.close);
    final List<String> texts = <String>[
      '',
      'a',
      'ab',
      'b',
      '\u3042',
      '\uFF21',
      '\uE000',
      '\u{1F600}',
      '\u{1F600}a',
      '\u{20000}',
    ];
    for (final String a in texts) {
      for (final String b in texts) {
        final int expected =
            memory.select('SELECT (? > ?) - (? < ?) AS c', <Object>[
                  a,
                  b,
                  a,
                  b,
                ]).single['c']
                as int;
        expect(compareSqliteText(a, b).sign, expected, reason: '"$a" vs "$b"');
      }
    }
  });

  test('任意写入之后，增量补齐的结果与整表读逐项相同', () async {
    await projection.current();
    final Random random = Random(1223);
    int next = 0;
    String anyTrack() => 'a${1 + random.nextInt(2)}-${1 + random.nextInt(3)}';
    final MusicPlaylistRow list = await db.createMusicPlaylist('mix', at: 1);
    final List<Future<void> Function()> writes = <Future<void> Function()>[
      () async {
        final String uid = 'n${next++}';
        final String album = <String>['a1', 'a2', 'a3'][random.nextInt(3)];
        await db.into(db.musicAlbums).insertOnConflictUpdate(_album(album));
        await db
            .into(db.musicTracks)
            .insert(_track(uid, album: album, no: random.nextInt(4)));
        await db.into(db.musicArtists).insertOnConflictUpdate(_artist('x$uid'));
        await db.into(db.musicTrackCredits).insert(_credit(uid, 'x$uid'));
      },
      () => db.softDeleteMusicTrack(anyTrack(), deletedAt: 5),
      () => db.customStatement(
        "UPDATE music_tracks SET deleted_at = NULL WHERE track_uid = '${anyTrack()}'",
      ),
      () => (db.delete(
        db.musicTracks,
      )..where((t) => t.trackUid.equals(anyTrack()))).go(),
      () =>
          (db.update(
            db.musicTracks,
          )..where((t) => t.trackUid.equals(anyTrack()))).write(
            MusicTracksCompanion(
              title: Value<String>('R${next++}'),
              trackNo: Value<int?>(random.nextInt(5)),
              albumUid: Value<String?>(
                <String?>['a1', 'a2', null][random.nextInt(3)],
              ),
            ),
          ),
      () => (db.update(db.musicAlbums)..where((t) => t.albumUid.equals('a1')))
          .write(MusicAlbumsCompanion(title: Value<String>('Z${next++}'))),
      () =>
          (db.update(
            db.musicArtists,
          )..where((t) => t.artistUid.equals('ar-a2'))).write(
            MusicArtistsCompanion(sortName: Value<String?>('s${next++}')),
          ),
      () => (db.delete(
        db.musicTrackCredits,
      )..where((t) => t.trackUid.equals(anyTrack()))).go(),
      () => db.writeMusicTrackLoudness(
        anyTrack(),
        gain: -next.toDouble(),
        peak: 1,
        scannedAt: next++,
      ),
      () => db.startMusicPlayEvent(trackUid: anyTrack(), startedAt: next++),
      () => db.addMusicPlaylistEntries(list.playlistUid, <String>[
        anyTrack(),
      ], at: next++),
      () => db.renameMusicPlaylist(list.playlistUid, 'mix ${next++}', at: next),
      () => db
          .into(db.musicRemoteTracks)
          .insertOnConflictUpdate(
            MusicRemoteTracksCompanion.insert(
              trackUid: 'r${random.nextInt(3)}',
              kind: 'youtube',
              sourceKey: 'yt',
              itemId: 'i',
              title: 'R${next++}',
              libraryAddedAt: Value<int?>(next),
              createdAt: 1,
              updatedAt: 1,
            ),
          ),
    ];
    counter.reset();
    for (int step = 0; step < 300; step++) {
      await writes[random.nextInt(writes.length)]();
      if (random.nextInt(3) == 0) continue;
      await _expectSameAsDatabase(
        db,
        await projection.current(),
        reason: 'step $step',
      );
    }
  });

  test('一次碰到的行太多时整段重读，结果仍一致', () async {
    await projection.current();
    counter.reset();
    await db.transaction(() async {
      for (int i = 0; i <= MusicLibraryProjection.maxPatchRows; i++) {
        await db.into(db.musicTracks).insert(_track('bulk$i', album: 'a1'));
      }
    });
    final MusicLibraryRows rows = await projection.current();
    expect(counter.fullTrackReads, 1);
    expect(
      rows.tracks.map((MusicTrackRow t) => t.trackUid).toSet(),
      (await db.listMusicTracks()).map((MusicTrackRow t) => t.trackUid).toSet(),
    );
  });

  test('测响度：行换新、曲库版本不动，一次整库读都没有', () async {
    final (
      List<MusicLibraryRows> seen,
      StreamSubscription<MusicLibraryRows> sub,
    ) = await listen();
    addTearDown(sub.cancel);
    final int library = seen.last.libraryRevision;
    counter.reset();
    for (int i = 1; i <= 3; i++) {
      await db.writeMusicTrackLoudness(
        'a1-$i',
        gain: -i.toDouble(),
        peak: 0.5,
        scannedAt: 9,
      );
    }
    await projection.current();
    await pumpEventQueue();
    expect(counter.fullTrackReads, 0);
    expect(seen.last.libraryRevision, library);
    expect(seen.last.trackByUid['a1-3']!.rgTrackGain, -3);
    await _expectSameAsDatabase(db, projection.latest!);
  });

  test('播放事件：只推进「最近播放」；已听时长的推进什么都不发', () async {
    final (
      List<MusicLibraryRows> seen,
      StreamSubscription<MusicLibraryRows> sub,
    ) = await listen();
    addTearDown(sub.cancel);
    final MusicLibraryRows before = seen.last;
    counter.reset();
    final int event = await db.startMusicPlayEvent(
      trackUid: 'a2-1',
      startedAt: 100,
    );
    await projection.current();
    await pumpEventQueue();
    expect(seen.last.recentTrackUids, <String>['a2-1']);
    expect(seen.last.recentRevision, before.recentRevision + 1);
    expect(seen.last.libraryRevision, before.libraryRevision);

    final int published = seen.length;
    await db.finishMusicPlayEvent(event, listenedMs: 5000, completed: true);
    // 又放了一遍同一首：排在最前的还是它。
    await db.startMusicPlayEvent(trackUid: 'a2-1', startedAt: 200);
    await projection.current();
    await pumpEventQueue();
    expect(seen, hasLength(published));
    expect(counter.fullTrackReads, 0);
  });

  test('重扫把整行原样写一遍不算变化', () async {
    final (
      List<MusicLibraryRows> seen,
      StreamSubscription<MusicLibraryRows> sub,
    ) = await listen();
    addTearDown(sub.cancel);
    final int published = seen.length;
    for (final MusicTrackRow t in await db.listMusicTracks()) {
      await db.into(db.musicTracks).insertOnConflictUpdate(t);
    }
    await db.into(db.musicAlbums).insertOnConflictUpdate(_album('a1'));
    await projection.current();
    await pumpEventQueue();
    expect(seen, hasLength(published));
  });

  test('在途期间的一串写入并成一轮（单飞 + 尾沿）', () async {
    final (
      List<MusicLibraryRows> seen,
      StreamSubscription<MusicLibraryRows> sub,
    ) = await listen();
    addTearDown(sub.cancel);
    final int published = seen.length;
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 30; i++)
        (db.update(db.musicTracks)..where((t) => t.trackUid.equals('a1-1')))
            .write(MusicTracksCompanion(title: Value<String>('v$i'))),
    ]);
    await projection.current();
    await pumpEventQueue();
    expect(seen.length - published, lessThan(10));
    expect(seen.last.trackByUid['a1-1']!.title, 'v29');
  });

  test('暂停（页面藏着）时一条查询都不发，恢复时补齐、只发一份', () async {
    final (
      List<MusicLibraryRows> seen,
      StreamSubscription<MusicLibraryRows> sub,
    ) = await listen();
    addTearDown(sub.cancel);
    sub.pause();
    await pumpEventQueue();
    counter.reset();
    final int published = seen.length;
    await db.softDeleteMusicTrack('a1-1', deletedAt: 5);
    await (db.update(db.musicAlbums)..where((t) => t.albumUid.equals('a2')))
        .write(const MusicAlbumsCompanion(title: Value<String>('renamed')));
    await pumpEventQueue();
    expect(counter.selects, 0);
    expect(seen, hasLength(published));

    sub.resume();
    await projection.current();
    await pumpEventQueue();
    expect(seen, hasLength(published + 1));
    expect(counter.fullTrackReads, 0, reason: '按日志增量补，不整库重读');
    await _expectSameAsDatabase(db, seen.last);

    // 暂停期间没变：恢复不重发。
    sub.pause();
    await pumpEventQueue();
    sub.resume();
    await pumpEventQueue();
    expect(seen, hasLength(published + 1));
  });

  test('暂停期间别的订阅方推进过投影：恢复时照样拿到最新一份', () async {
    final (
      List<MusicLibraryRows> seen,
      StreamSubscription<MusicLibraryRows> sub,
    ) = await listen();
    addTearDown(sub.cancel);
    sub.pause();
    await db.softDeleteMusicTrack('a1-1', deletedAt: 5);
    await projection.current();
    sub.resume();
    await pumpEventQueue();
    expect(seen.last.trackByUid.containsKey('a1-1'), isFalse);
  });

  test('轻信号：先发一次「全变了」，之后带着碰到的键；取消后不再读日志', () async {
    final List<MusicLibraryDelta?> seen = <MusicLibraryDelta?>[];
    final StreamSubscription<MusicLibraryDelta?> sub = projection
        .deltas()
        .listen(seen.add);
    await pumpEventQueue();
    expect(seen, <Object?>[null]);
    await db.writeMusicTrackLoudness('a1-1', gain: -1, peak: 1, scannedAt: 1);
    await pumpEventQueue();
    expect(seen.last!.loudnessTrackUids, <String>{'a1-1'});
    expect(seen.last!.trackUids, isEmpty);
    expect(seen.last!.memberTrackUids, isEmpty);
    await db.softDeleteMusicTrack('a1-2', deletedAt: 5);
    await pumpEventQueue();
    expect(seen.last!.memberTrackUids, <String>{'a1-2'});
    expect(seen.last!.albumUids, <String>{'a1'});
    expect(seen.last!.artistUids, <String>{'ar-a1'});
    // 第二位订阅方也从「全变了」开始。
    final List<MusicLibraryDelta?> late_ = <MusicLibraryDelta?>[];
    final StreamSubscription<MusicLibraryDelta?> second = projection
        .deltas()
        .listen(late_.add);
    await pumpEventQueue();
    expect(late_, <Object?>[null]);
    await second.cancel();
    await sub.cancel();
    counter.reset();
    await db.softDeleteMusicTrack('a1-3', deletedAt: 5);
    await pumpEventQueue();
    expect(counter.selects, 0);
  });

  group('库文件上的别的写入方', () {
    late Directory dir;
    late FushiDatabase file;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('music_projection');
      file = FushiDatabase(dir.path);
      await _seed(file);
    });

    tearDown(() async {
      MusicLibraryProjection.release(file);
      await file.close();
      await dir.delete(recursive: true);
    });

    test('后台 isolate 经 backgroundConnection 写入：按增量刷新', () async {
      final MusicLibraryProjection p = MusicLibraryProjection.of(file);
      final StreamIterator<MusicLibraryRows> seen =
          StreamIterator<MusicLibraryRows>(p.watch());
      addTearDown(seen.cancel);
      await seen.moveNext();
      await _writeInBackground(await file.backgroundConnection());
      while (seen.current.trackByUid['a1-1']?.title != 'from isolate') {
        await seen.moveNext().timeout(const Duration(seconds: 20));
      }
      await _expectSameAsDatabase(file, seen.current);
    });

    test('另一条 sqlite 连接（别的进程）写入：下一次对齐时整库重读，不停在旧值', () async {
      final MusicLibraryProjection projection = MusicLibraryProjection.of(file);
      await projection.current();
      final raw.Database other = raw.sqlite3.open(
        p.join(dir.path, fushiDatabaseFileName),
      );
      other.execute(
        "UPDATE music_albums SET title = 'elsewhere' WHERE album_uid = 'a1'",
      );
      other.close();
      final MusicLibraryRows rows = await projection.current();
      expect(rows.albumByUid['a1']!.title, 'elsewhere');
      await _expectSameAsDatabase(file, rows);
    });
  });

  test('撤掉之后：流结束、current 报错，重新取是新的一份', () async {
    final Future<List<MusicLibraryRows>> done = projection.watch().toList();
    await projection.current();
    MusicLibraryProjection.release(db);
    await done;
    await expectLater(projection.current(), throwsStateError);
    expect(
      (await MusicLibraryProjection.of(db).current()).tracks,
      hasLength(6),
    );
  });
}

Future<void> _writeInBackground(FushiSharedConnection connection) =>
    Isolate.run(() async {
      final FushiDatabase db = await connection.open();
      await (db.update(
        db.musicTracks,
      )..where((t) => t.trackUid.equals('a1-1'))).write(
        const MusicTracksCompanion(title: Value<String>('from isolate')),
      );
      await db.close();
    });
