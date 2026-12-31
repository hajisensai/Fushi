// v185（第 7 批唯一台阶）：造一个 184 形状的库（新装库拆掉 v185 的列 / 表 / 视频行触发器、
// user_version 置 184），种下每段要处理的存量，升级后逐段核对：
// 1. DDL：下载任务 / 订阅的字幕条目钉选列、提前入库标记列、歌单列表文件指纹表；存量行一个不丢、
//    新列为 NULL；仓层类型化入口读写往返。
// 2. 受管文件触发器按新账本声明重建（`video_path` / `playlist_json` 进视频行的入队触发器）。
// 3. 缓存根里的存量选择器副本搬进 `imported_videos`、整库改写、登记账本；系统已清掉的保留原值。
//    从真实的 v182 / v183 / v184 结构各升一次：后面台阶才建的表这时还不存在。
// 4. 互联配对列表：认领实体化 hostId（只认指纹 / 行内凭据证据）、全局回落凭据实体化后删键。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v185/pairing_credentials.dart';
import 'package:fushi_core/src/database/migrations/v185/picked_video_copies.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/schema_snapshot.dart';

const List<String> _videoBookTriggers = <String>[
  'managed_file_intake_video_book_ai',
  'managed_file_intake_video_book_au',
  'managed_file_refs_owner_video_book_au',
];

Future<int> _userVersion(FushiDatabase db) async =>
    (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
      'user_version',
    );

Future<Set<String>> _columns(FushiDatabase db, String table) async => <String>{
  for (final QueryRow row
      in await db.customSelect('PRAGMA table_info("$table")').get())
    row.read<String>('name'),
};

/// 把新装库退回 184 形状：拆 v185 的列与表，删视频行的受管文件触发器（184 的触发器不看
/// `video_path` / `playlist_json`，这里以「不在」模拟，升级后必须按新声明建回来）。
Future<void> _downgradeTo184(FushiDatabase db) async {
  for (final String trigger in _videoBookTriggers) {
    await db.customStatement('DROP TRIGGER "$trigger"');
  }
  await db.customStatement(
    'ALTER TABLE video_download_jobs DROP COLUMN subtitle_pin_json',
  );
  await db.customStatement(
    'ALTER TABLE video_download_jobs DROP COLUMN imported_early_at',
  );
  await db.customStatement(
    'ALTER TABLE video_download_subscriptions DROP COLUMN subtitle_pin_json',
  );
  await db.customStatement('DROP TABLE music_playlist_file_imports');
  await db.customStatement('DROP TABLE video_directory_seasons');
  await db.customStatement('PRAGMA user_version = 184');
}

Future<void> _job(FushiDatabase db, String jobId) => db.customStatement(
  'INSERT INTO video_download_jobs (job_id, resource_provider, '
  'selected_resource_id, media_kind, title, backend_kind, fingerprint, '
  'created_at, updated_at) '
  "VALUES (?, 'nyaa', ?, 'tv', 'T', 'embedded', ?, 1, 1)",
  <Object?>[jobId, jobId, 'fp-$jobId'],
);

Future<void> _subscription(FushiDatabase db, String id) => db.customStatement(
  'INSERT INTO video_download_subscriptions (subscription_id, '
  'resource_provider, media_kind, title, search_query, backend_kind, '
  'fingerprint, created_at, updated_at) '
  "VALUES (?, 'nyaa', 'tv', 'T', 'q', 'embedded', ?, 1, 1)",
  <Object?>[id, 'fp-$id'],
);

Future<String?> _pref(FushiDatabase db, String key) async =>
    (await db
            .customSelect(
              'SELECT value FROM preferences WHERE key = ?',
              variables: <Variable<Object>>[Variable<String>(key)],
            )
            .getSingleOrNull())
        ?.read<String>('value');

Future<void> _putPref(FushiDatabase db, String key, String value) =>
    db.customStatement(
      'INSERT INTO preferences (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>[key, value],
    );

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v185_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('DDL：钉选 / 提前入库列与歌单指纹表补齐，存量行不丢、新列为空；仓层入口往返', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await _job(seed, 'j1');
    await _job(seed, 'j2');
    await _subscription(seed, 's1');
    await seed.customStatement(
      'INSERT INTO music_playlists (playlist_uid, name, created_at, '
      "updated_at) VALUES ('pl-file-abc', 'L', 1, 1)",
    );
    await _downgradeTo184(seed);
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(
      await _columns(db, 'video_download_jobs'),
      containsAll(<String>['subtitle_pin_json', 'imported_early_at']),
    );
    expect(
      await _columns(db, 'video_download_subscriptions'),
      contains('subtitle_pin_json'),
    );
    final List<VideoDownloadJobRow> jobs = await db.getVideoDownloadJobs();
    expect(jobs.map((VideoDownloadJobRow j) => j.jobId).toSet(), <String>{
      'j1',
      'j2',
    });
    for (final VideoDownloadJobRow j in jobs) {
      expect(j.subtitlePin, isNull);
      expect(j.importedEarlyAt, isNull);
    }
    expect(await db.getMusicPlaylistFileImport('pl-file-abc'), isNull);
    expect(await db.musicPlaylistUidTaken('pl-file-abc'), isTrue);

    final VideoDownloadSubtitlePin pin = VideoDownloadSubtitlePin(
      provider: VideoSubtitlePinProvider.jimaku,
      entryId: ' 4242 ',
      language: 'ja',
    );
    expect(
      await db.setVideoDownloadJobSubtitlePin(jobId: 'j1', pin: pin, nowAt: 5),
      isTrue,
    );
    expect((await db.getVideoDownloadJob('j1'))!.subtitlePin, pin);
    expect(
      await db.setVideoDownloadJobSubtitlePin(
        jobId: 'nope',
        pin: pin,
        nowAt: 5,
      ),
      isFalse,
    );
    expect(
      await db.setVideoDownloadSubscriptionSubtitlePin(
        subscriptionId: 's1',
        pin: pin,
        nowAt: 6,
      ),
      isTrue,
    );
    expect(
      await db.markVideoDownloadJobImportedEarly(jobId: 'j2', at: 10),
      isTrue,
    );
    // 第一次的时刻不被重放覆盖。
    expect(
      await db.markVideoDownloadJobImportedEarly(jobId: 'j2', at: 20),
      isFalse,
    );
    expect((await db.getVideoDownloadJob('j2'))!.importedEarlyAt, 10);
    await db.setVideoDownloadJobSubtitlePin(jobId: 'j1', pin: null, nowAt: 7);
    expect((await db.getVideoDownloadJob('j1'))!.subtitlePin, isNull);
    // 坏值读成「没有钉选」，整行照常读得出。
    await db.customStatement(
      "UPDATE video_download_jobs SET subtitle_pin_json = '{\"provider\":"
      "\"future\",\"entryId\":\"1\",\"language\":\"ja\"}' WHERE job_id = 'j1'",
    );
    expect((await db.getVideoDownloadJob('j1'))!.subtitlePin, isNull);
    // 只钉条目（对话框里选「全部」语言）：语言缺省，读回仍是同一条钉选。
    final VideoDownloadSubtitlePin entryOnly = VideoDownloadSubtitlePin(
      provider: VideoSubtitlePinProvider.jimaku,
      entryId: '4242',
      language: ' ',
    );
    expect(entryOnly.language, isNull);
    expect(entryOnly.toJson().containsKey('language'), isFalse);
    await db.setVideoDownloadJobSubtitlePin(
      jobId: 'j1',
      pin: entryOnly,
      nowAt: 8,
    );
    expect((await db.getVideoDownloadJob('j1'))!.subtitlePin, entryOnly);
    expect(
      VideoDownloadSubtitlePin.tryFromJson(<String, Object?>{
        'provider': 'jimaku',
        'entryId': '1',
        'language': 3,
      }),
      isNull,
      reason: '语言不是字符串 = 坏值',
    );

    await db.recordMusicPlaylistFileImport(
      playlistUid: 'pl-file-abc',
      fileMtimeMs: 100,
      fileSize: 12,
      fileDigest: 'f1',
      entriesDigest: 'e1',
      at: 1,
    );
    await db.recordMusicPlaylistFileImport(
      playlistUid: 'pl-file-abc',
      fileMtimeMs: 200,
      fileSize: 13,
      fileDigest: 'f2',
      entriesDigest: 'e2',
      at: 2,
    );
    final MusicPlaylistFileImportRow? record = await db
        .getMusicPlaylistFileImport('pl-file-abc');
    expect(record?.fileDigest, 'f2');
    expect(record?.entriesDigest, 'e2');
    expect(await db.deleteMusicPlaylistFileImport('pl-file-abc'), 1);
  });

  test('选择器副本：缓存根里的存量副本搬进 imported_videos、整库改写、登记账本', () async {
    final String support = p.join(tmp.path, 'support');
    final String scratch = p.join(tmp.path, 'scratch');
    final String temp = p.join(tmp.path, 'temp');
    final String db1 = p.join(tmp.path, 'db');
    Directory(db1).createSync();
    Future<StorageRootTable> roots() async => StorageRootTable(
      <StorageRootId, String>{
        StorageRootId.support: support,
        StorageRootId.scratch: scratch,
        StorageRootId.temp: temp,
      },
      managedAreas: ManagedAreaTable(const <ManagedArea>[
        ManagedArea(
          kPickedVideoCopiesArea,
          StorageRootId.support,
          'imported_videos',
        ),
      ]),
    );
    File write(String root, String rel, String body) =>
        File(p.joinAll(<String>[root, ...rel.split('/')]))
          ..createSync(recursive: true)
          ..writeAsStringSync(body);

    // iOS tmp 副本（单视频）。
    write(scratch, 'Inbox/a.mp4', 'A');
    // 安卓缓存副本组成的播放列表，两集同名、来自不同临时子目录；外加一集用户原件。
    write(temp, 'file_picker/1/ep.mp4', 'E1');
    write(temp, 'file_picker/2/ep.mp4', 'E2');
    // 已被系统清掉的副本：保留原值。
    const String gone = 'fushi-root://scratch/Inbox/gone.mp4';
    // BUG-2863 之后运行期已收进区域的副本：只补账本。
    write(support, 'imported_videos/v3/b.mp4', 'B');

    final FushiDatabase seed = FushiDatabase(
      db1,
      hostContext: DatabaseHostContext.forTests(resolveRoots: roots),
    );
    final String playlist = jsonEncode(<Map<String, Object?>>[
      <String, Object?>{'path': 'fushi-root://temp/file_picker/1/ep.mp4'},
      <String, Object?>{'path': 'fushi-root://temp/file_picker/2/ep.mp4'},
      <String, Object?>{'path': 'fushi-ext:E:/v/own.mp4'},
    ]);
    Future<void> video(
      String uid,
      String path, {
      String? list,
    }) => seed.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path, playlist_json) '
      'VALUES (?, ?, ?, ?)',
      <Object?>[uid, uid, path, list],
    );
    await video('v1', 'fushi-root://scratch/Inbox/a.mp4');
    await video('video/playlist/p', '', list: playlist);
    await video('v2', gone);
    await video('v3', 'fushi-root://support/imported_videos/v3/b.mp4');
    await video('v4', 'fushi-ext:E:/v/own2.mp4');
    // 按视频路径记账的别的列跟着改写。
    await seed.customStatement(
      'INSERT INTO music_video_match_files (path, file_size_bytes, '
      'file_modified_at) VALUES '
      "('fushi-root://scratch/Inbox/a.mp4', 1, 1)",
    );
    await _downgradeTo184(seed);
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      db1,
      hostContext: DatabaseHostContext.forTests(resolveRoots: roots),
    );
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);

    final ManagedArea area =
        (await roots()).managedAreas.byId[kPickedVideoCopiesArea]!;
    String target(String uid, String old) => StoredPath.inRoot(
      StorageRootId.support,
      v185PickedCopyTargetRel(area, uid, StoredPath.parse(old) as RootedPath),
    ).encode();
    final Map<String, (String, String?)> rows = <String, (String, String?)>{
      for (final QueryRow r
          in await db
              .customSelect(
                'SELECT book_uid, video_path, playlist_json FROM video_books',
              )
              .get())
        r.read<String>('book_uid'): (
          r.read<String>('video_path'),
          r.readNullable<String>('playlist_json'),
        ),
    };
    expect(rows.length, 5);
    final String aTarget = target('v1', 'fushi-root://scratch/Inbox/a.mp4');
    expect(rows['v1']!.$1, aTarget);
    expect(rows['v2']!.$1, gone);
    expect(rows['v3']!.$1, 'fushi-root://support/imported_videos/v3/b.mp4');
    // 根外路径升到当前版时经 v187 段 3 收成规范形（Windows 形用反斜杠，BUG-5878）。
    expect(rows['v4']!.$1, r'fushi-ext:E:\v\own2.mp4');
    final List<String> members = <String>[
      for (final Object? e in jsonDecode(rows['video/playlist/p']!.$2!) as List)
        (e! as Map)['path']! as String,
    ];
    expect(members, <String>[
      target('video/playlist/p', 'fushi-root://temp/file_picker/1/ep.mp4'),
      target('video/playlist/p', 'fushi-root://temp/file_picker/2/ep.mp4'),
      r'fushi-ext:E:\v\own.mp4',
    ]);
    expect(members[0], isNot(members[1]));
    // 文件真的挪了过去、内容不串。
    String body(String stored) {
      final RootedPath r = StoredPath.parse(stored) as RootedPath;
      return File(
        p.joinAll(<String>[support, ...r.rel.split('/')]),
      ).readAsStringSync();
    }

    expect(body(aTarget), 'A');
    expect(body(members[0]), 'E1');
    expect(body(members[1]), 'E2');
    expect(File(p.join(scratch, 'Inbox', 'a.mp4')).existsSync(), isFalse);
    expect(
      (await db
              .customSelect('SELECT path FROM music_video_match_files')
              .getSingle())
          .read<String>('path'),
      aTarget,
    );
    // 账本：四份副本都归各自的视频行；用户原件、坏路径不登记。
    final Set<String> refs = <String>{
      for (final QueryRow r
          in await db
              .customSelect(
                'SELECT owner_kind, owner_id, root_id, rel_path FROM '
                "managed_file_refs WHERE owner_kind = 'video_book'",
              )
              .get())
        '${r.read<String>('owner_id')}->${r.read<String>('root_id')}/'
            '${r.read<String>('rel_path')}',
    };
    String rel(String stored) => (StoredPath.parse(stored) as RootedPath).rel;
    expect(refs, <String>{
      'v1->support/${rel(aTarget)}',
      'video/playlist/p->support/${rel(members[0])}',
      'video/playlist/p->support/${rel(members[1])}',
      'v3->support/imported_videos/v3/b.mp4',
    });
    // 触发器按新声明建回：视频行改值入队看 video_path / playlist_json。
    for (final String trigger in _videoBookTriggers) {
      final String sql =
          (await db
                  .customSelect(
                    "SELECT sql FROM sqlite_master WHERE type = 'trigger' "
                    'AND name = ?',
                    variables: <Variable<Object>>[Variable<String>(trigger)],
                  )
                  .getSingle())
              .read<String>('sql');
      expect(sql, contains('video_path'), reason: trigger);
      expect(sql, contains('playlist_json'), reason: trigger);
    }
  });

  // 搬盘与改库都在 v185 这一步做，库此刻只有到 v185 为止的表。[fileMoved] 是上次升级搬完文件、
  // 没改成库就中断的样子：每次开库都从这里重来，必须能走到头。
  for (final (int from, bool fileMoved) in <(int, bool)>[
    (182, false),
    (183, false),
    (184, false),
    (184, true),
  ]) {
    test(
      '选择器副本：真实 v$from 结构的库${fileMoved ? '上次搬完文件就中断，再次' : ''}升到当前版',
      () async {
        final String support = p.join(tmp.path, 'support');
        final String scratch = p.join(tmp.path, 'scratch');
        const ManagedArea area = ManagedArea(
          kPickedVideoCopiesArea,
          StorageRootId.support,
          'imported_videos',
        );
        final StorageRootTable roots = StorageRootTable(<StorageRootId, String>{
          StorageRootId.support: support,
          StorageRootId.scratch: scratch,
        }, managedAreas: ManagedAreaTable(const <ManagedArea>[area]));
        const String old = 'fushi-root://scratch/Inbox/a.mp4';
        final String targetRel = v185PickedCopyTargetRel(
          area,
          'v1',
          StoredPath.parse(old) as RootedPath,
        );
        final File source = File(p.join(scratch, 'Inbox', 'a.mp4'));
        final File target = File(
          p.joinAll(<String>[support, ...targetRel.split('/')]),
        );
        (fileMoved ? target : source)
          ..createSync(recursive: true)
          ..writeAsStringSync('A');

        final String path = p.join(tmp.path, fushiDatabaseFileName);
        createSchemaSnapshotDatabase(path, from);
        final sqlite3.Database raw = sqlite3.sqlite3.open(path);
        // v183 之前库里存本机绝对路径。
        raw.execute(
          'INSERT INTO video_books (book_uid, title, video_path) '
          "VALUES ('v1', 'v1', ?)",
          <Object?>[from < 183 ? source.path : old],
        );
        raw.close();

        final FushiDatabase db = FushiDatabase(
          tmp.path,
          hostContext: DatabaseHostContext.forTests(
            resolveRoots: () async => roots,
          ),
        );
        addTearDown(db.close);
        expect(await _userVersion(db), kFushiDbSchemaVersion);
        expect(
          (await db
                  .customSelect('SELECT video_path FROM video_books')
                  .getSingle())
              .read<String>('video_path'),
          StoredPath.inRoot(StorageRootId.support, targetRel).encode(),
        );
        expect(target.readAsStringSync(), 'A');
        expect(source.existsSync(), isFalse);
        expect(await db.select(db.videoDirectorySeasons).get(), isEmpty);
      },
    );
  }

  test('选择器副本：搬完文件、改库前崩溃，重跑按旧值算出同一落点补改写', () async {
    final String support = p.join(tmp.path, 'support');
    final String scratch = p.join(tmp.path, 'scratch');
    final ManagedArea area = const ManagedArea(
      kPickedVideoCopiesArea,
      StorageRootId.support,
      'imported_videos',
    );
    final StorageRootTable roots = StorageRootTable(<StorageRootId, String>{
      StorageRootId.support: support,
      StorageRootId.scratch: scratch,
    }, managedAreas: ManagedAreaTable(<ManagedArea>[area]));
    const String old = 'fushi-root://scratch/Inbox/a.mp4';
    final String targetRel = v185PickedCopyTargetRel(
      area,
      'v1',
      StoredPath.parse(old) as RootedPath,
    );
    // 上一次已把文件挪到落点、库还指着旧值。
    File(p.joinAll(<String>[support, ...targetRel.split('/')]))
      ..createSync(recursive: true)
      ..writeAsStringSync('A');
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path) VALUES (?, ?, ?)',
      <Object?>['v1', 'v1', old],
    );
    final V185PickedCopyReport first = await adoptCachedPickedVideoCopies(
      db,
      roots,
    );
    expect(first.alreadyMoved, 1);
    expect(first.moved, 0);
    expect(
      (await db.customSelect('SELECT video_path FROM video_books').getSingle())
          .read<String>('video_path'),
      StoredPath.inRoot(StorageRootId.support, targetRel).encode(),
    );
    // 再跑一次无事可做。
    final V185PickedCopyReport again = await adoptCachedPickedVideoCopies(
      db,
      roots,
    );
    expect(again.moved + again.alreadyMoved + again.missing, 0);
    // 根表不带区域（备份包内库）：整步跳过，不碰盘。
    expect(
      (await adoptCachedPickedVideoCopies(
        db,
        StorageRootTable(<StorageRootId, String>{
          StorageRootId.support: support,
        }),
      )).skipped,
      isTrue,
    );
  });

  test('配对列表：认领实体化 hostId（指纹 / 行内凭据），全局回落实体化后删键', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    final List<Map<String, Object?>> urls = <Map<String, Object?>>[
      // 带 hostId 的 host H1（行内凭据 S1、钉了指纹）与 H2（借全局凭据、明文）。
      <String, Object?>{
        'url': 'https://h1-lan:1',
        'hostId': 'H1',
        'token': 'S1',
        'fingerprintSha256': 'AA:BB',
      },
      <String, Object?>{'url': 'http://h2-lan:1', 'hostId': 'H2'},
      // 指纹写法不同但同一张证书 → H1（凭据不同也不看凭据）。
      <String, Object?>{
        'url': 'https://h1-ddns:1',
        'fingerprintSha256': 'aabb',
        'token': 'other',
        'lookupEnabled': false,
      },
      // 行内凭据与 H1 相等、都没钉指纹 → H1。
      <String, Object?>{'url': 'http://h1-old:1', 'token': 'S1'},
      // 借全局凭据：与 H2 的「相等」只是同借全局键，不算证据 → 不认领，只实体化凭据。
      <String, Object?>{'url': 'http://h2-old:1'},
      // 指纹对不上任何 host → 不认领，行内凭据原样。
      <String, Object?>{
        'url': 'https://x:1',
        'fingerprintSha256': 'cc',
        'token': 'S1',
      },
    ];
    await _putPref(seed, kV185PairingUrlsPrefKey, jsonEncode(urls));
    await _putPref(
      seed,
      kV185PairingFallbackTokenPrefKey,
      base64Encode(utf8.encode('G')),
    );
    await _putPref(seed, kV185PairingLegacyUrlPrefKey, 'http://legacy:1');
    await _downgradeTo184(seed);
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    final List<Map<String, Object?>> after = <Map<String, Object?>>[
      for (final Object? e
          in jsonDecode((await _pref(db, kV185PairingUrlsPrefKey))!) as List)
        (e! as Map).cast<String, Object?>(),
    ];
    expect(after.map((Map<String, Object?> r) => r['url']), <String>[
      'https://h1-lan:1',
      'http://h2-lan:1',
      'https://h1-ddns:1',
      'http://h1-old:1',
      'http://h2-old:1',
      'https://x:1',
    ]);
    expect(after.map((Map<String, Object?> r) => r['hostId']), <String?>[
      'H1',
      'H2',
      'H1',
      'H1',
      null,
      null,
    ]);
    expect(after.map((Map<String, Object?> r) => r['token']), <String>[
      'S1',
      'G',
      'other',
      'S1',
      'G',
      'S1',
    ]);
    // 认领实体化的行打上旧口径别名待归并标记（app 启动归并消费），其余行不打。
    expect(
      after.map(
        (Map<String, Object?> r) => r[kV185PairingAliasMergePendingField],
      ),
      <Object?>[null, null, true, true, null, null],
    );
    // 其余字段原样。
    expect(after[2]['lookupEnabled'], isFalse);
    expect(after[0]['fingerprintSha256'], 'AA:BB');
    expect(await _pref(db, kV185PairingFallbackTokenPrefKey), isNull);
    expect(await _pref(db, kV185PairingLegacyUrlPrefKey), isNull);
  });

  test('配对列表：只有旧单地址键时实体化成一行；列表读不出时一个键都不动', () async {
    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    await _putPref(db, kV185PairingLegacyUrlPrefKey, 'http://legacy:1');
    await _putPref(db, kV185PairingFallbackTokenPrefKey, 'not-base64!');
    final V185PairingReport seeded = await db.transaction(
      () => materializeInterconnectPairing(db),
    );
    expect(seeded.legacyUrlSeeded, isTrue);
    expect(seeded.fallbackTokenRetired, isTrue);
    expect(jsonDecode((await _pref(db, kV185PairingUrlsPrefKey))!), <Object?>[
      <String, Object?>{'url': 'http://legacy:1', 'token': 'not-base64!'},
    ]);
    expect(await _pref(db, kV185PairingLegacyUrlPrefKey), isNull);
    // 重跑无事可做。
    final V185PairingReport again = await db.transaction(
      () => materializeInterconnectPairing(db),
    );
    expect(again.credentialsMaterialized + again.hostIdsMaterialized, 0);

    await _putPref(db, kV185PairingUrlsPrefKey, '{broken');
    await _putPref(db, kV185PairingFallbackTokenPrefKey, 'Rw==');
    final V185PairingReport broken = await db.transaction(
      () => materializeInterconnectPairing(db),
    );
    expect(broken.unreadable, isTrue);
    expect(await _pref(db, kV185PairingUrlsPrefKey), '{broken');
    expect(await _pref(db, kV185PairingFallbackTokenPrefKey), 'Rw==');
  });
}
