import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show QueryRow, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'temp_dir_cleanup.dart';

/// 「音乐」备份类别（v130）：歌单 + 条目 / 歌词 / MV 绑定 / 播放流随类别走；曲库目录
/// （曲目 / 专辑 …）设备本地、从不出境。合并：歌单 / 歌词 / MV 按 updated_at LWW，
/// 播放流去重并集。
Future<void> _seedUserData(
  FushiDatabase db, {
  required String playlistName,
  required int playlistAt,
  required List<String> entries,
  required String lyricText,
  required int lyricAt,
  required List<int> playStarts,
  Map<String, int> resumeAt = const <String, int>{},
  Map<String, ({int at, bool inLibrary})> remoteAt =
      const <String, ({int at, bool inLibrary})>{},
}) async {
  // 远程曲目（v148）：trackUid → (updated_at, 是否在库)，标题带 updated_at 便于认出是哪边的。
  for (final MapEntry<String, ({int at, bool inLibrary})> r
      in remoteAt.entries) {
    await db
        .into(db.musicRemoteTracks)
        .insert(
          MusicRemoteTracksCompanion.insert(
            trackUid: r.key,
            kind: 'youtube',
            sourceKey: 'youtube',
            itemId: r.key,
            title: 'R${r.value.at}',
            // v149 三列同样带 updated_at，认得出合并后是哪边的。
            coverRef: Value<String?>('C${r.value.at}'),
            albumId: Value<String?>('A${r.value.at}'),
            artistRefs: Value<String?>('[{"name":"N${r.value.at}"}]'),
            libraryAddedAt: Value<int?>(r.value.inLibrary ? r.value.at : null),
            createdAt: 1,
            updatedAt: r.value.at,
          ),
        );
  }
  await db
      .into(db.musicPlaylists)
      .insert(
        MusicPlaylistsCompanion.insert(
          playlistUid: 'pl1',
          name: playlistName,
          createdAt: 1,
          updatedAt: playlistAt,
        ),
      );
  for (int i = 0; i < entries.length; i++) {
    await db
        .into(db.musicPlaylistEntries)
        .insert(
          MusicPlaylistEntriesCompanion.insert(
            playlistUid: 'pl1',
            trackUid: entries[i],
            position: i,
            addedAt: 1,
          ),
        );
  }
  await db
      .into(db.musicLyrics)
      .insert(
        MusicLyricsCompanion.insert(
          trackUid: 't1',
          source: 'user',
          format: 'lrc',
          raw: Uint8List.fromList(utf8.encode(lyricText)),
          updatedAt: lyricAt,
        ),
      );
  // 逐曲断点（v145）：trackUid → updated_at，位置取 updated_at × 10 便于认出是哪边的。
  for (final MapEntry<String, int> r in resumeAt.entries) {
    await db.upsertMusicResumePoint(
      r.key,
      positionMs: r.value * 10,
      updatedAt: r.value,
    );
  }
  for (final int s in playStarts) {
    await db.startMusicPlayEvent(
      trackUid: 't1',
      startedAt: s,
      snapshot: MusicPlayEventSnapshot(
        path: 'fushi-music-plugin://np/t1',
        title: 'T1',
        sourceKind: 'plugin_playlist',
        sourceId: 'np/$s',
      ),
    );
  }
}

Future<String> _backupWithMusic(
  Directory root, {
  Set<BackupCategory>? categories,
}) async {
  final String dbDir = p.join(root.path, 'support');
  Directory(dbDir).createSync(recursive: true);
  final FushiDatabase src = FushiDatabase(dbDir);
  await _seedUserData(
    src,
    playlistName: 'Backup list',
    playlistAt: 200,
    entries: <String>['t1', 't2'],
    lyricText: 'backup lyric',
    lyricAt: 50,
    playStarts: <int>[10, 20],
    resumeAt: <String, int>{'r1': 200, 'r2': 50},
    remoteAt: <String, ({int at, bool inLibrary})>{
      'srv-a': (at: 200, inLibrary: true),
      'srv-b': (at: 50, inLibrary: true),
      'srv-d': (at: 300, inLibrary: false),
    },
  );
  await src.writeMusicScanBatch(
    MusicScanBatchWrite(
      tracks: <MusicTracksCompanion>[
        MusicTracksCompanion.insert(
          trackUid: 'catalog',
          path: rootRegistry.toStored('/src/device/a.flac'),
          title: 'a',
          fileMtimeAt: 1,
          fileSize: 1,
          addedAt: 1,
          sourceId: const Value<int?>(null),
        ),
      ],
      albums: const <MusicAlbumsCompanion>[],
      artists: const <MusicArtistsCompanion>[],
      credits: const <MusicTrackCreditsCompanion>[],
    ),
  );
  final String zip = p.join(root.path, 'music.zip');
  await BackupService(
    db: src,
    dbDirectory: dbDir,
    appVersion: '3.0.0',
  ).createBackup(zip, categories: categories);
  await src.close();
  return zip;
}

Future<int> _count(FushiDatabase db, String table) async =>
    (await db.customSelect('SELECT COUNT(*) AS c FROM $table').getSingle())
        .read<int>('c');

void main() {
  test('musicUserTables 与 backupTableRules 一致：用户表 follows music，目录表设备本地', () {
    for (final String t in musicUserTables) {
      expect(backupTableRules[t]!.categories, <BackupCategory>{
        BackupCategory.music,
      }, reason: t);
    }
    for (final String t in <String>[
      'music_tracks',
      'music_track_uid_aliases',
      'music_albums',
      'music_artists',
      'music_track_credits',
      'music_disc_sources',
    ]) {
      expect(backupTableRules[t]!.fate, BackupTableFate.deviceLocal, reason: t);
    }
  });

  test('合并导入：歌单 LWW 整组换条目、歌词 LWW、播放流去重并集；目录不出境', () async {
    final Directory srcRoot = await Directory.systemTemp.createTemp('mus_src_');
    addTearDown(() => cleanupTempDir(srcRoot));
    final String zip = await _backupWithMusic(srcRoot);

    final Directory curRoot = await Directory.systemTemp.createTemp('mus_cur_');
    addTearDown(() => cleanupTempDir(curRoot));
    final String curDir = p.join(curRoot.path, 'support');
    Directory(curDir).createSync(recursive: true);
    final FushiDatabase seed = FushiDatabase(curDir);
    // 本机：歌单旧（100 < 200，备份胜出）、歌词新（90 > 50，本机胜出）、一条同刻播放。
    await _seedUserData(
      seed,
      playlistName: 'Local list',
      playlistAt: 100,
      entries: <String>['t9'],
      lyricText: 'local lyric',
      lyricAt: 90,
      playStarts: <int>[20],
      resumeAt: <String, int>{'r1': 100, 'r2': 90, 'r3': 5},
      remoteAt: <String, ({int at, bool inLibrary})>{
        'srv-a': (at: 100, inLibrary: false),
        'srv-b': (at: 90, inLibrary: true),
        'srv-c': (at: 5, inLibrary: true),
        'srv-d': (at: 100, inLibrary: true),
      },
    );
    await seed.close();

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: curDir,
      zipPath: zip,
    );

    final FushiDatabase cur = FushiDatabase(curDir);
    addTearDown(cur.close);
    final List<MusicPlaylistRow> lists = await cur.listMusicPlaylists();
    expect(lists.single.name, 'Backup list');
    final List<QueryRow> entries = await cur
        .customSelect(
          "SELECT track_uid FROM music_playlist_entries WHERE playlist_uid='pl1' "
          'ORDER BY position',
        )
        .get();
    expect(entries.map((QueryRow r) => r.read<String>('track_uid')), <String>[
      't1',
      't2',
    ]);
    final QueryRow lyric = await cur
        .customSelect("SELECT raw FROM music_lyrics WHERE track_uid='t1'")
        .getSingle();
    expect(utf8.decode(lyric.read<Uint8List>('raw')), 'local lyric');
    expect(await _count(cur, 'music_play_events'), 2, reason: '20 去重，10 并入');
    final QueryRow merged = await cur
        .customSelect(
          'SELECT path, title, source_kind, source_id FROM music_play_events '
          'WHERE started_at = 10',
        )
        .getSingle();
    expect(
      merged.read<String>('path'),
      'fushi-music-plugin://np/t1',
      reason: 'v139 快照随合并导入带过来（在线曲目的最近播放全靠它）',
    );
    expect(merged.read<String>('title'), 'T1');
    expect(merged.read<String>('source_kind'), 'plugin_playlist');
    expect(merged.read<String>('source_id'), 'np/10');
    // 断点按 updated_at 取较新：r1 备份新（200 > 100），r2 本机新（90 > 50），r3 只在本机。
    expect((await cur.getMusicResumePoint('r1'))?.positionMs, 2000);
    expect((await cur.getMusicResumePoint('r2'))?.positionMs, 900);
    expect((await cur.getMusicResumePoint('r3'))?.positionMs, 50);
    // 远程曲目（v148）按 updated_at LWW，入库状态随胜者：srv-a 备份新（200，在库）、srv-b
    // 本机新（90）、srv-c 只在本机、srv-d 备份新且已移出曲库（300 > 100）。
    final MusicRemoteTrackRow a = (await cur.getMusicRemoteTrack('srv-a'))!;
    expect(a.title, 'R200');
    expect(a.libraryAddedAt, 200);
    // v149 的服务器封面引用 / 专辑 id / 艺人引用随胜者一起走。
    expect(a.coverRef, 'C200');
    expect(a.albumId, 'A200');
    expect(a.artistRefs, '[{"name":"N200"}]');
    final MusicRemoteTrackRow b = (await cur.getMusicRemoteTrack('srv-b'))!;
    expect(b.coverRef, 'C90');
    expect(b.albumId, 'A90');
    expect((await cur.getMusicRemoteTrack('srv-b'))?.title, 'R90');
    expect((await cur.getMusicRemoteTrack('srv-c'))?.title, 'R5');
    final MusicRemoteTrackRow d = (await cur.getMusicRemoteTrack('srv-d'))!;
    expect(d.libraryAddedAt, isNull, reason: '另一台设备上「移出音乐库」随合并传过来');
    expect(
      (await cur.listMusicRemoteLibraryTracks()).map(
        (MusicRemoteTrackRow r) => r.trackUid,
      ),
      unorderedEquals(<String>['srv-a', 'srv-b', 'srv-c']),
    );
    expect(await _count(cur, 'music_tracks'), 0, reason: '曲库目录是设备本地，不随备份来');
  });

  test('合并导入：歌单列表的手动次序按自己的戳取较新的一方，与歌单内容分开（v192）', () async {
    Future<void> seed(
      FushiDatabase db,
      Map<String, ({int at, int? order, int? orderAt})> rows,
      String side,
    ) async {
      for (final MapEntry<String, ({int at, int? order, int? orderAt})> r
          in rows.entries) {
        await db
            .into(db.musicPlaylists)
            .insert(
              MusicPlaylistsCompanion.insert(
                playlistUid: r.key,
                name: '${r.key}@$side',
                createdAt: 1,
                updatedAt: r.value.at,
                sortOrder: Value<int?>(r.value.order),
                sortOrderAt: Value<int?>(r.value.orderAt),
              ),
            );
      }
    }

    final Directory srcRoot = await Directory.systemTemp.createTemp('mus_ord_');
    addTearDown(() => cleanupTempDir(srcRoot));
    final String srcDir = p.join(srcRoot.path, 'support');
    Directory(srcDir).createSync(recursive: true);
    final FushiDatabase src = FushiDatabase(srcDir);
    await seed(src, <String, ({int at, int? order, int? orderAt})>{
      'contentOnly': (at: 200, order: 9, orderAt: 10),
      'orderOnly': (at: 50, order: 8, orderAt: 300),
      'unsorted': (at: 200, order: null, orderAt: null),
      'firstOrder': (at: 50, order: 7, orderAt: 20),
      'fresh': (at: 50, order: 6, orderAt: 20),
    }, 'backup');
    final String zip = p.join(srcRoot.path, 'order.zip');
    await BackupService(
      db: src,
      dbDirectory: srcDir,
      appVersion: '3.0.0',
    ).createBackup(zip);
    await src.close();

    final Directory curRoot = await Directory.systemTemp.createTemp('mus_orc_');
    addTearDown(() => cleanupTempDir(curRoot));
    final String curDir = p.join(curRoot.path, 'support');
    Directory(curDir).createSync(recursive: true);
    final FushiDatabase local = FushiDatabase(curDir);
    await seed(local, <String, ({int at, int? order, int? orderAt})>{
      'contentOnly': (at: 100, order: 1, orderAt: 100),
      'orderOnly': (at: 100, order: 2, orderAt: 100),
      'unsorted': (at: 100, order: 3, orderAt: 100),
      'firstOrder': (at: 100, order: null, orderAt: null),
    }, 'local');
    await local.close();
    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: curDir,
      zipPath: zip,
    );

    final FushiDatabase cur = FushiDatabase(curDir);
    addTearDown(cur.close);
    expect(
      <String, (String, int?, int?)>{
        for (final MusicPlaylistRow r in await cur.listMusicPlaylists())
          r.playlistUid: (r.name, r.sortOrder, r.sortOrderAt),
      },
      <String, (String, int?, int?)>{
        'contentOnly': ('contentOnly@backup', 1, 100),
        'orderOnly': ('orderOnly@local', 8, 300),
        'unsorted': ('unsorted@backup', 3, 100),
        'firstOrder': ('firstOrder@local', 7, 20),
        'fresh': ('fresh@backup', 6, 20),
      },
    );
  });

  test('合并导入 v192 之前的旧备份（没有次序列）：歌单内容照合，本机手动次序不动', () async {
    final Directory srcRoot = await Directory.systemTemp.createTemp('mus_old_');
    addTearDown(() => cleanupTempDir(srcRoot));
    final String srcDir = p.join(srcRoot.path, 'support');
    Directory(srcDir).createSync(recursive: true);
    final FushiDatabase src = FushiDatabase(srcDir);
    final String shared = (await src.createMusicPlaylist(
      'Backup',
      at: 200,
    )).playlistUid;
    await src.createMusicPlaylist('Only in backup', at: 200);
    await src.close();
    // 倒回 v191 的形状：次序列还没有，备份自报 v191。
    final String dbPath = p.join(srcDir, fushiDatabaseFileName);
    final sqlite.Database raw = sqlite.sqlite3.open(dbPath);
    raw
      ..execute('ALTER TABLE music_playlists DROP COLUMN sort_order')
      ..execute('ALTER TABLE music_playlists DROP COLUMN sort_order_at')
      ..execute('PRAGMA user_version = 191')
      ..execute('PRAGMA wal_checkpoint(TRUNCATE)')
      ..close();
    final Uint8List dbBytes = File(dbPath).readAsBytesSync();
    final List<int> meta = utf8.encode(
      jsonEncode(
        BackupMeta(
          appVersion: '2.0.0',
          schemaVersion: 191,
          createdAt: DateTime(2026, 12, 20),
          bookCount: 0,
          statsCount: 0,
        ).toJson(),
      ),
    );
    final String zip = p.join(srcRoot.path, 'old.zip');
    File(zip).writeAsBytesSync(
      ZipEncoder().encode(
        Archive()
          ..addFile(ArchiveFile(fushiDatabaseFileName, dbBytes.length, dbBytes))
          ..addFile(ArchiveFile('backup_meta.json', meta.length, meta)),
      )!,
    );

    final Directory curRoot = await Directory.systemTemp.createTemp('mus_olc_');
    addTearDown(() => cleanupTempDir(curRoot));
    final String curDir = p.join(curRoot.path, 'support');
    Directory(curDir).createSync(recursive: true);
    final FushiDatabase local = FushiDatabase(curDir);
    await local
        .into(local.musicPlaylists)
        .insert(
          MusicPlaylistsCompanion.insert(
            playlistUid: shared,
            name: 'Local',
            createdAt: 1,
            updatedAt: 100,
            sortOrder: const Value<int?>(4),
            sortOrderAt: const Value<int?>(100),
          ),
        );
    await local.close();
    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: curDir,
      zipPath: zip,
    );
    final FushiDatabase cur = FushiDatabase(curDir);
    addTearDown(cur.close);
    expect(
      <String, int?>{
        for (final MusicPlaylistRow r in await cur.listMusicPlaylists())
          r.name: r.sortOrder,
      },
      <String, int?>{'Backup': 4, 'Only in backup': null},
    );
  });

  test('合并导入后按本机曲目 uid 别名改指（v145）：备份里挂着本机已并掉的重复曲目 uid '
      '的歌单项 / 播放记录改指胜者', () async {
    final Directory srcRoot = await Directory.systemTemp.createTemp('mus_al_');
    addTearDown(() => cleanupTempDir(srcRoot));
    // 备份：歌单 [t1, t2]，播放流挂 t1。
    final String zip = await _backupWithMusic(srcRoot);

    final Directory curRoot = await Directory.systemTemp.createTemp('mus_alc_');
    addTearDown(() => cleanupTempDir(curRoot));
    final String curDir = p.join(curRoot.path, 'support');
    Directory(curDir).createSync(recursive: true);
    final FushiDatabase seed = FushiDatabase(curDir);
    // 本机曾把重复曲目 t2 并进 win、t1 并进 win1。
    await seed.customStatement(
      'INSERT INTO music_track_uid_aliases (alias_uid, track_uid, created_at) '
      "VALUES ('t2', 'win', 1), ('t1', 'win1', 1)",
    );
    await seed.close();

    await BackupRestoreService.mergeRestoreBackup(
      dbDirectory: curDir,
      zipPath: zip,
    );

    final FushiDatabase cur = FushiDatabase(curDir);
    addTearDown(cur.close);
    final List<QueryRow> entries = await cur
        .customSelect(
          "SELECT track_uid FROM music_playlist_entries WHERE playlist_uid='pl1' "
          'ORDER BY position',
        )
        .get();
    expect(entries.map((QueryRow r) => r.read<String>('track_uid')), <String>[
      'win1',
      'win',
    ]);
    final List<QueryRow> plays = await cur
        .customSelect('SELECT DISTINCT track_uid FROM music_play_events')
        .get();
    expect(plays.map((QueryRow r) => r.read<String>('track_uid')), <String>[
      'win1',
    ]);
    expect(
      await _count(cur, 'music_track_uid_aliases'),
      2,
      reason: '别名是设备本地，合并不动它',
    );
  });

  test('导出不勾「音乐」：用户表在包里清空；导入摘要不出音乐开关', () async {
    final Directory srcRoot = await Directory.systemTemp.createTemp('mus_ex_');
    addTearDown(() => cleanupTempDir(srcRoot));
    final String zip = await _backupWithMusic(
      srcRoot,
      categories: BackupCategory.values
          .where((BackupCategory c) => c != BackupCategory.music)
          .toSet(),
    );
    final BackupContentSummary without =
        await BackupRestoreService.summarizeBackupFile(zip);
    expect(without.has(BackupCategory.music), isFalse);

    final Directory root2 = await Directory.systemTemp.createTemp('mus_ex2_');
    addTearDown(() => cleanupTempDir(root2));
    final String zipWith = await _backupWithMusic(root2);
    final BackupContentSummary withMusic =
        await BackupRestoreService.summarizeBackupFile(zipWith);
    expect(withMusic.has(BackupCategory.music), isTrue);
    expect(
      withMusic.counts[BackupCategory.music],
      11,
      reason: '1 歌单 + 2 条目 + 1 歌词 + 2 播放 + 2 断点 + 3 远程曲目（v148）',
    );
  });
}
