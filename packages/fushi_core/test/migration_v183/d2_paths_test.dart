import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/d2_paths.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/reentry_harness.dart';

/// 第 3 批 D2-core：`d2/*` 段（设计 §3.1「v183 改写规则」、§7 测试策略）。
///
/// - 段表：`d2/paths` 是段组，展开成每张有路径列的表一段 + 两段偏好，升级后都进账本；
/// - v182 发版 fixture 金样：三台设备（Windows / Android / iOS）各按自己的根升级一次，
///   逐表断言落根结果（含 iOS 换容器 UUID、Android 两种包路径别名、下载根、来源根最长
///   前缀、`fushi-ext:` 无损、URI 原样、偏好与 Profile 快照）；
/// - 故障注入：段提交前 / 段提交后 / D2 批次检查点各崩一次，重开后与一次跑完逐字节相同；
/// - 撞键合并（`music_videos` 的用户绑定行不被随机删掉）与规模计时。
void main() {
  group('段表', () {
    test('d2/paths 是段组（不是 PendingSegment）', () {
      final V183Step step = kV183Steps.singleWhere(
        (V183Step s) => s.id == 'd2/paths',
      );
      expect(step, isA<DbSegmentGroup>());
      expect(
        pendingV183Segments().where((String s) => s.startsWith('d2/paths')),
        isEmpty,
      );
    });

    test('展开出每张有路径列的表一段，外加两段偏好；段 id 不重复', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final List<DbSegment> segments = await expandD2Paths(
        V183SegmentContext(
          db: db,
          migrator: db.createMigrator(),
          host: DatabaseHostContext.forTests(),
          segmentId: 'd2/paths',
        ),
      );
      final List<String> ids = segments.map((DbSegment s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
      final Set<String> tables = <String>{
        for (final StoredPathColumn c in kStoredPathColumns)
          'd2/${c.of(db).tableName}',
      };
      expect(ids.toSet(), <String>{
        ...tables,
        kD2PreferencesSegmentId,
        kD2ProfileSettingsSegmentId,
        kD2LegacyRootLedgerSegmentId,
      });
      expect(ids.last, kD2LegacyRootLedgerSegmentId, reason: '台账要等全部换算用完才删');
    });
  });

  group('单表改写', () {
    late FushiDatabase db;
    const String docs = '/home/u/Fushi/data';
    final DatabaseHostContext host = DatabaseHostContext.forTests(
      resolveRoots: () async => StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: docs,
        StorageRootId.support: '/home/u/.local/share/fushi',
      }),
    );

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      await db.customStatement(
        'INSERT INTO media_sources (id, label, media_kind, transport, '
        "root_path, created_at) VALUES (4, 'anime', 'video', 'local', "
        "'/mnt/anime', 1), (5, 'remote', 'video', 'sftp', 'sftp://h/anime', 1)",
      );
    });

    tearDown(() => db.close());

    V183SegmentContext ctxFor(String id, [DatabaseHostContext? on]) =>
        V183SegmentContext(
          db: db,
          migrator: db.createMigrator(),
          host: on ?? host,
          segmentId: id,
        );

    List<StoredPathColumn> columnsOf(String table) => <StoredPathColumn>[
      for (final StoredPathColumn c in kStoredPathColumns)
        if (c.of(db).tableName == table) c,
    ];

    Future<Map<String, Object?>> videoRow(String uid) async =>
        (await db
                .customSelect(
                  'SELECT video_path, cover_path, subtitle_source, '
                  'playlist_json FROM video_books '
                  'WHERE book_uid = ?1',
                  variables: <Variable<Object>>[Variable<String>(uid)],
                )
                .getSingle())
            .data;

    Map<String, Object?> countsOf(V183SegmentContext ctx, String column) =>
        ctx.detail[column]! as Map<String, Object?>;

    test('video_books：裸路径、字幕四态、播放列表按规则改写；重入是空操作', () async {
      await db.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path, cover_path, '
        'subtitle_source, playlist_json) VALUES '
        "('a', 'A', '$docs/videos/a.mkv', '$docs/video_covers/a.jpg', "
        "'$docs/video_subtitles/a.ass', ?1), "
        "('b', 'B', '/mnt/anime/s1/b.mkv', '', 'off:', NULL), "
        "('c', 'C', 'content://media/1', NULL, '', 'not json')",
        <Object?>[
          jsonEncode(<Object?>[
            <String, Object?>{'path': '$docs/videos/a.mkv', 'title': 'x'},
            <String, Object?>{'path': 'https://h/v.mp4'},
            42,
          ]),
        ],
      );
      // 副字幕源（v183 起只在 video_playback_settings 上，F5b 并过来时仍是四态编码）。
      await db.customStatement(
        'INSERT OR REPLACE INTO video_playback_settings (video_uid, '
        "secondary_subtitle, updated_at) VALUES ('a', 'embedded:2', 1), "
        "('c', '/opt/subs/c.srt', 1)",
      );
      final V183SegmentContext ctx = ctxFor('d2/video_books');
      await rewriteD2Table(ctx, columnsOf('video_books'));
      final V183SegmentContext settings = ctxFor('d2/video_playback_settings');
      await rewriteD2Table(settings, columnsOf('video_playback_settings'));
      Future<Object?> secondaryOf(String uid) async =>
          (await db
                  .customSelect(
                    'SELECT secondary_subtitle FROM video_playback_settings '
                    'WHERE video_uid = ?1',
                    variables: <Variable<Object>>[Variable<String>(uid)],
                  )
                  .getSingle())
              .data['secondary_subtitle'];

      final Map<String, Object?> a = await videoRow('a');
      expect(a['video_path'], 'fushi-root://documents/videos/a.mkv');
      expect(a['cover_path'], 'fushi-root://documents/video_covers/a.jpg');
      expect(
        a['subtitle_source'],
        'fushi-root://documents/video_subtitles/a.ass',
      );
      expect(await secondaryOf('a'), 'embedded:2');
      expect(jsonDecode(a['playlist_json']! as String), <Object?>[
        <String, Object?>{
          'path': 'fushi-root://documents/videos/a.mkv',
          'title': 'x',
        },
        <String, Object?>{'path': 'https://h/v.mp4'},
        42,
      ]);

      final Map<String, Object?> b = await videoRow('b');
      expect(b['video_path'], 'fushi-src://4/s1/b.mkv');
      expect(b['cover_path'], isNull, reason: '可空裸路径列的空串 = 没有 → NULL');
      expect(b['subtitle_source'], 'off:');

      final Map<String, Object?> c = await videoRow('c');
      expect(c['video_path'], 'content://media/1');
      expect(c['subtitle_source'], '', reason: '编码列的空串不动');
      expect(await secondaryOf('c'), 'fushi-ext:/opt/subs/c.srt');
      expect(c['playlist_json'], 'not json', reason: '坏 JSON 原样保留、计数');

      expect(countsOf(ctx, 'playlist_json')['undecodable'], 1);
      expect(countsOf(settings, 'secondary_subtitle')['external'], 1);
      expect(countsOf(ctx, 'cover_path')['emptiedToNull'], 1);

      final List<Map<String, Object?>> before = <Map<String, Object?>>[
        for (final String uid in <String>['a', 'b', 'c']) await videoRow(uid),
      ];
      final V183SegmentContext again = ctxFor('d2/video_books');
      await rewriteD2Table(again, columnsOf('video_books'));
      expect(<Map<String, Object?>>[
        for (final String uid in <String>['a', 'b', 'c']) await videoRow(uid),
      ], before);
      expect(countsOf(again, 'video_path')['distinctRewritten'], 0);
      expect(countsOf(again, 'video_path')['rowsRewritten'], 0);
    });

    test('主路径为空串的合法行：仅元数据游戏 / 播放列表书原样保留，空路径曲目删掉', () async {
      await db.customStatement(
        'INSERT INTO galgames (id, name, exe_path, workdir, added_at) VALUES '
        "('meta', 'Meta only', '', '', 1), "
        "('local', 'Local', '/mnt/anime/g/game.exe', '', 1)",
      );
      await db.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path, playlist_json) '
        "VALUES ('video/playlist/p', 'P', '', ?1)",
        <Object?>[
          jsonEncode(<Object?>[
            <String, Object?>{'path': '/mnt/anime/ep1.mkv'},
          ]),
        ],
      );
      await db.customStatement(
        'INSERT INTO music_tracks (track_uid, source_id, path, title, '
        "file_mtime_at, file_size, added_at) VALUES ('t', 4, '', 'T', 1, 1, 1)",
      );

      await rewriteD2Table(ctxFor('d2/galgames'), columnsOf('galgames'));
      await rewriteD2Table(ctxFor('d2/video_books'), columnsOf('video_books'));
      final V183SegmentContext music = ctxFor('d2/music_tracks');
      await rewriteD2Table(music, columnsOf('music_tracks'));

      final Map<String, GalgameRow> games = <String, GalgameRow>{
        for (final GalgameRow g in await db.select(db.galgames).get()) g.id: g,
      };
      expect(games['meta']!.exePath, isNull, reason: '空 exe = 仅元数据，升级后不变');
      expect(games['meta']!.workdir, isNull);
      expect(games['local']!.exePath, StoredPath.inSource(4, 'g/game.exe'));

      // 播放列表列的读出换算要根注册表：这里直接读库内文本。
      final Map<String, Object?> playlist = await videoRow('video/playlist/p');
      expect(playlist['video_path'], '', reason: '播放列表书没有单一主文件：哨兵空串保留');
      expect(jsonDecode(playlist['playlist_json']! as String), <Object?>[
        <String, Object?>{'path': 'fushi-src://4/ep1.mkv'},
      ]);

      expect(await db.select(db.musicTracks).get(), isEmpty);
      expect(countsOf(music, 'path')['emptyRowsDeleted'], 1);
    });

    final DatabaseHostContext android = DatabaseHostContext.forTests(
      resolveRoots: () async => StorageRootTable(
        <StorageRootId, String>{
          StorageRootId.support: '/data/user/0/app.fushi.reader/files',
        },
        pathAliases: const <PathPrefixAlias>[
          PathPrefixAlias(
            '/data/data/app.fushi.reader',
            '/data/user/0/app.fushi.reader',
          ),
        ],
      ),
    );

    test('缓存表撞键：留最近的一行，并掉的行数记进 detail', () async {
      int at = 1;
      for (final String path in <String>[
        '/data/user/0/app.fushi.reader/files/v.mkv',
        '/data/data/app.fushi.reader/files/v.mkv',
      ]) {
        await db.customStatement(
          'INSERT INTO music_video_prints (path, file_size_bytes, '
          "file_modified_at, print, computed_at) VALUES (?1, 1, 1, x'0${at}', "
          '?2)',
          <Object?>[path, at++],
        );
      }
      final V183SegmentContext ctx = ctxFor('d2/music_video_prints', android);
      await rewriteD2Table(ctx, columnsOf('music_video_prints'));
      final List<QueryRow> rows = await db
          .customSelect('SELECT path, computed_at FROM music_video_prints')
          .get();
      expect(
        rows.map(
          (QueryRow r) => (r.read<String>('path'), r.read<int>('computed_at')),
        ),
        <(String, int)>[('fushi-root://support/v.mkv', 2)],
      );
      expect(countsOf(ctx, 'path')['collisionRowsMerged'], 1);
    });

    test('music_videos 撞键：用户绑定的行（含调过的偏移）留下，不随机删', () async {
      await db.customStatement(
        'INSERT INTO music_tracks (track_uid, source_id, path, title, '
        "file_mtime_at, file_size, added_at) VALUES ('t', 4, "
        "'/mnt/anime/a.flac', 'T', 1, 1, 1)",
      );
      // 用户绑定的那行更旧（updated_at 小）、id 更小；自动匹配的更新、id 更大。
      await db.customStatement(
        'INSERT INTO music_videos (track_uid, kind, ref, offset_ms, '
        'is_user_bound, updated_at) VALUES '
        "('t', 'local', '/data/user/0/app.fushi.reader/files/mv.mp4', 1500, "
        '1, 10), '
        "('t', 'local', '/data/data/app.fushi.reader/files/mv.mp4', 0, 0, 99), "
        "('t', 'youtube', 'dQw4w9WgXcQ', 0, 0, 5)",
      );
      final V183SegmentContext ctx = ctxFor('d2/music_videos', android);
      await rewriteD2Table(ctx, columnsOf('music_videos'));
      final List<QueryRow> rows = await db
          .customSelect(
            'SELECT kind, ref, offset_ms, is_user_bound FROM music_videos '
            'ORDER BY kind',
          )
          .get();
      expect(
        rows.map(
          (QueryRow r) => (
            r.read<String>('kind'),
            r.read<String>('ref'),
            r.read<int>('offset_ms'),
            r.read<int>('is_user_bound'),
          ),
        ),
        <(String, String, int, int)>[
          ('local', 'fushi-root://support/mv.mp4', 1500, 1),
          ('youtube', 'dQw4w9WgXcQ', 0, 0),
        ],
        reason: '非本地行（rowFilter 之外）原样；撞键时用户绑定优先',
      );
      expect(countsOf(ctx, 'ref')['collisionRowsMerged'], 1);
    });

    test('规模：1 万行视频一段改完（记耗时，不设阈值）', () async {
      await db.transaction(() async {
        for (int i = 0; i < 10000; i++) {
          await db.customStatement(
            'INSERT INTO video_books (book_uid, title, video_path, cover_path) '
            "VALUES (?1, 'x', ?2, ?3)",
            <Object?>[
              'u$i',
              i.isEven ? '$docs/videos/$i.mkv' : '/mnt/anime/s/$i.mkv',
              '$docs/video_covers/$i.jpg',
            ],
          );
        }
      });
      final Stopwatch watch = Stopwatch()..start();
      final V183SegmentContext ctx = ctxFor('d2/video_books');
      await rewriteD2Table(ctx, columnsOf('video_books'));
      watch.stop();
      // ignore: avoid_print
      print('d2/video_books 10000 rows: ${watch.elapsedMilliseconds} ms');
      expect(countsOf(ctx, 'video_path')['rowsRewritten'], 10000);
      expect(countsOf(ctx, 'cover_path')['rowsRewritten'], 10000);
      final QueryRow left = await db
          .customSelect(
            'SELECT count(*) AS n FROM video_books '
            "WHERE video_path NOT LIKE 'fushi-%'",
          )
          .getSingle();
      expect(left.read<int>('n'), 0);
    });

    test('JSON 形态只改路径元素；解不开的抛 FormatException', () {
      final StoredPathMapper mapper = StoredPathMapper(
        roots: StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: docs,
        }),
      );
      const PathValueShape list = JsonPathShape(JsonListOf(JsonPathString()));
      expect(
        jsonDecode(
          d2RewriteValue(
            list,
            jsonEncode(<Object?>['$docs/a.mp3', 3, '/x/b.mp3']),
            mapper,
          ),
        ),
        <Object?>['fushi-root://documents/a.mp3', 3, 'fushi-ext:/x/b.mp3'],
      );
      expect(() => d2RewriteValue(list, '{}', mapper), throwsFormatException);
    });
  });

  group('v182 发版 fixture 金样', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_d2_'));
    tearDown(() => deleteTempDir(tmp));

    test('Windows：受管根、来源根最长前缀、下载根、外部路径、偏好与 Profile 快照', () async {
      final String dbPath = await _upgradeFixture(tmp, FixtureDevice.windows);
      final Map<String, String> v = _readValues(dbPath, <String, String>{
        'epub.extract':
            "SELECT extract_dir FROM epub_books WHERE book_key = "
            "'b-win-epub'",
        'video.local':
            "SELECT video_path FROM video_books WHERE book_uid = "
            "'v-win-local'",
        'video.local.sub':
            "SELECT subtitle_source FROM video_books WHERE "
            "book_uid = 'v-win-local'",
        'video.src':
            "SELECT video_path FROM video_books WHERE book_uid = "
            "'v-src-playlist'",
        'video.src.playlist':
            "SELECT playlist_json FROM video_books WHERE "
            "book_uid = 'v-src-playlist'",
        'game.exe': "SELECT exe_path FROM galgames WHERE id = 'g-1'",
        'game.cover': "SELECT cover_path FROM galgames WHERE id = 'g-1'",
        'dl.observed':
            "SELECT observed_save_path FROM video_download_jobs "
            "WHERE job_id = 'job-1'",
        'dl.final':
            'SELECT final_absolute_path FROM video_download_job_files '
            'WHERE id = 1',
        'track': "SELECT path FROM music_tracks WHERE track_uid = 't-live'",
        'history.snapshot':
            "SELECT snapshot_json FROM media_open_history "
            "WHERE media_id = 'v-win-local'",
        'pref.local_audio_dbs':
            "SELECT value FROM preferences WHERE key = "
            "'local_audio_dbs'",
        'pref.audio_source_configs':
            "SELECT value FROM preferences WHERE "
            "key = 'audio_source_configs'",
        'pref.local_audio_db_path':
            "SELECT value FROM preferences WHERE "
            "key = 'local_audio_db_path'",
        'pref.font_catalog':
            "SELECT value FROM preferences WHERE key = "
            "'src:reader_fushi:font_catalog'",
        'pref.galgame_library':
            "SELECT value FROM preferences WHERE key = "
            "'galgame_library'",
        'pref.download_save_root':
            "SELECT value FROM preferences WHERE "
            "key = 'download_save_root'",
        'pref.download_save_root_history':
            "SELECT value FROM preferences "
            "WHERE key = 'download_save_root_history'",
        'profile.download_save_root':
            "SELECT value FROM profile_settings "
            "WHERE id = 11",
        'profile.font_catalog':
            'SELECT value FROM profile_settings '
            'WHERE id = 12',
      });
      expect(
        v['epub.extract'],
        'fushi-root://documents/books/b-win-epub/extracted',
      );
      expect(
        v['video.local'],
        'fushi-root://documents/videos/v-win-local/movie.mkv',
      );
      expect(
        v['video.local.sub'],
        'fushi-root://documents/video_subtitles/v-win-local.ass',
      );
      expect(v['video.src'], 'fushi-src://1/Show/S01E02.mkv');
      expect(
        (jsonDecode(v['video.src.playlist']!) as List<Object?>).map(
          (Object? e) => (e! as Map<String, Object?>)['path'],
        ),
        <String>[
          // 来源 7（D:\Media\Anime\Movies）嵌在来源 1 里：最长前缀优先。
          'fushi-src://1/Show/S01E02.mkv',
          'fushi-src://1/Show/S01E03.mkv',
          'fushi-src://7/movie.mkv',
        ],
      );
      expect(v['game.exe'], 'fushi-src://4/VN/vn.exe');
      expect(v['game.cover'], 'fushi-root://documents/game_covers/g-1.jpg');
      // 下载根只覆盖随根搬走的域（manga / music）；torrent 落点在下载根下也存原处的
      // 绝对路径——改下载根时 torrent 从不搬（TODO-1961），行跟着根走就分家了。
      expect(
        v['dl.observed'],
        r'fushi-ext:D:\Downloads\Fushi\Show',
        reason: '下载根作用域外（torrent 分类目录）是外部路径',
      );
      expect(v['dl.final'], 'fushi-src://1/Show/S01E01.mkv');
      expect(v['track'], 'fushi-src://3/Album/01.flac');
      expect(
        (jsonDecode(v['history.snapshot']!)
            as Map<String, Object?>)['imageUrl'],
        'fushi-root://documents/video_covers/v-win-local.jpg',
      );
      expect(
        _prefBody(
          v['pref.local_audio_dbs']!,
        ).map((Object? e) => (e! as Map<String, Object?>)['path']),
        <String>[
          'fushi-root://support/local_audio_1700000000000.db',
          r'fushi-ext:F:\Audio\nhk.db',
        ],
      );
      expect(
        _prefBody(
          v['pref.audio_source_configs']!,
        ).map((Object? e) => (e! as Map<String, Object?>)['path']),
        <String?>['fushi-root://support/local_audio_1700000000000.db', null],
      );
      expect(
        v['pref.local_audio_db_path'],
        's:fushi-root://support/local_audio_1600000000000.db',
      );
      expect(
        ((jsonDecode(v['pref.font_catalog']!) as Map<String, Object?>)['fonts']!
                as List<Object?>)
            .map((Object? e) => (e! as Map<String, Object?>)['path']),
        <String>['fushi-root://documents/custom_fonts/mincho.ttf'],
      );
      final Map<String, Object?> legacyGame =
          _prefBody(v['pref.galgame_library']!).single! as Map<String, Object?>;
      expect(legacyGame['exePath'], 'fushi-src://4/Old/old.exe');
      expect(legacyGame['workdir'], 'fushi-src://4/Old');
      expect(
        legacyGame['coverPath'],
        'fushi-root://documents/game_covers/legacy-1.jpg',
      );
      expect(
        v['pref.download_save_root'],
        r's:fushi-ext:D:\Downloads\Fushi',
        reason: '下载根是根的定义：不相对 downloads 自己表达',
      );
      expect(_prefBody(v['pref.download_save_root_history']!), <String>[
        'fushi-root://documents/anime_downloads/content',
        r'fushi-ext:D:\Downloads\Fushi',
      ]);
      expect(
        v['profile.download_save_root'],
        's:fushi-root://documents/anime_downloads/content',
      );
      expect(
        ((jsonDecode(v['profile.font_catalog']!)
                    as Map<String, Object?>)['fonts']!
                as List<Object?>)
            .map((Object? e) => (e! as Map<String, Object?>)['path']),
        <String>['fushi-root://documents/custom_fonts/gothic.otf'],
      );

      final Set<String> ledger = _ledgerIds(dbPath);
      expect(
        ledger,
        containsAll(<String>[
          'd2/paths',
          'd2/video_books',
          'd2/epub_books',
          kD2PreferencesSegmentId,
          kD2ProfileSettingsSegmentId,
        ]),
      );
    });

    test('开库上下文带 v182 顶层副本重定位：support 顶层的本地发音库副本落到库目录，'
        '别处同名的、外部的不动', () async {
      // app 备份包内库的开库上下文带这条（引擎 `kV182LocalAudioCopyRelocation`；本机库与
      // 服务端不带，由宿主步骤改值）；核心不认发音库，这里按同一形状自己造一条。
      final V182TopLevelRelocation relocation = V182TopLevelRelocation(
        root: StorageRootId.support,
        names: RegExp(r'^local_audio_\d+\.db(-wal|-shm)?$'),
        directory: 'local_audio',
      );
      final String dbPath = await _upgradeFixture(
        tmp,
        FixtureDevice.windows,
        relocations: <V182TopLevelRelocation>[relocation],
      );
      final Map<String, String> v = _readValues(dbPath, <String, String>{
        'pref.local_audio_dbs':
            "SELECT value FROM preferences WHERE key = 'local_audio_dbs'",
        'pref.audio_source_configs':
            "SELECT value FROM preferences WHERE "
            "key = 'audio_source_configs'",
        'pref.local_audio_db_path':
            "SELECT value FROM preferences WHERE "
            "key = 'local_audio_db_path'",
        'epub.extract':
            "SELECT extract_dir FROM epub_books WHERE book_key = "
            "'b-win-epub'",
      });
      expect(
        _prefBody(
          v['pref.local_audio_dbs']!,
        ).map((Object? e) => (e! as Map<String, Object?>)['path']),
        <String>[
          'fushi-root://support/local_audio/local_audio_1700000000000.db',
          r'fushi-ext:F:\Audio\nhk.db',
        ],
      );
      expect(
        _prefBody(
          v['pref.audio_source_configs']!,
        ).map((Object? e) => (e! as Map<String, Object?>)['path']),
        <String?>[
          'fushi-root://support/local_audio/local_audio_1700000000000.db',
          null,
        ],
      );
      expect(
        v['pref.local_audio_db_path'],
        's:fushi-root://support/local_audio/local_audio_1600000000000.db',
      );
      expect(
        v['epub.extract'],
        'fushi-root://documents/books/b-win-epub/extracted',
        reason: '名字不匹配的值不受重定位影响',
      );
    });

    test('V182TopLevelRelocation 只认同根、顶层、名字匹配的值', () {
      final V182TopLevelRelocation relocation = V182TopLevelRelocation(
        root: StorageRootId.support,
        names: RegExp(r'^local_audio_\d+\.db$'),
        directory: 'local_audio',
      );
      expect(
        relocation.relocate(
          StoredPath.inRoot(StorageRootId.support, 'local_audio_1.db'),
        ),
        StoredPath.inRoot(
          StorageRootId.support,
          'local_audio/local_audio_1.db',
        ),
      );
      for (final StoredPath untouched in <StoredPath>[
        StoredPath.inRoot(StorageRootId.support, 'x/local_audio_1.db'),
        StoredPath.inRoot(StorageRootId.documents, 'local_audio_1.db'),
        StoredPath.inRoot(StorageRootId.support, 'fushi.db'),
        StoredPath.external(r'D:\x\local_audio_1.db'),
      ]) {
        expect(relocation.relocate(untouched), untouched);
      }
    });

    test('Android：两种包路径别名归一、content:// 原样', () async {
      final String dbPath = await _upgradeFixture(tmp, FixtureDevice.android);
      final Map<String, String> v = _readValues(dbPath, <String, String>{
        'epub.extract':
            "SELECT extract_dir FROM epub_books WHERE book_key = "
            "'b-and-epub'",
        'video':
            "SELECT video_path FROM video_books WHERE book_uid = "
            "'v-and-content'",
        'video.sub':
            "SELECT subtitle_source FROM video_books WHERE "
            "book_uid = 'v-and-content'",
        'video.cover':
            "SELECT cover_path FROM video_books WHERE book_uid = "
            "'v-and-content'",
        'history.snapshot':
            "SELECT snapshot_json FROM media_open_history "
            "WHERE media_id = 'b-and-epub'",
      });
      expect(
        v['epub.extract'],
        'fushi-root://documents/books/b-and-epub/extracted',
      );
      expect(
        v['video'],
        'content://com.android.externalstorage.documents/document/'
        'primary%3AMovies%2Fa.mp4',
      );
      expect(
        v['video.sub'],
        'fushi-root://documents/video_subtitles/v-and-content.srt',
      );
      expect(
        v['video.cover'],
        'fushi-root://documents/video_covers/v-and-content.jpg',
        reason: '/data/data/<pkg> 与 /data/user/0/<pkg> 是同一处',
      );
      expect(
        (jsonDecode(v['history.snapshot']!)
            as Map<String, Object?>)['imageUrl'],
        'fushi-root://documents/books/b-and-epub/cover.png',
      );
    });

    test('iOS：升级换了容器 UUID，旧容器里的路径落到对应根', () async {
      final String dbPath = await _upgradeFixture(tmp, FixtureDevice.ios);
      final Map<String, String> v = _readValues(dbPath, <String, String>{
        'epub.extract':
            "SELECT extract_dir FROM epub_books WHERE book_key = "
            "'b-ios-old'",
        'video':
            "SELECT video_path FROM video_books WHERE book_uid = "
            "'v-ios-old'",
        'video.cover':
            "SELECT cover_path FROM video_books WHERE book_uid = "
            "'v-ios-old'",
      });
      expect(
        v['epub.extract'],
        'fushi-root://documents/books/b-ios-old/extracted',
      );
      expect(v['video'], 'fushi-root://documents/videos/v-ios-old/a.mp4');
      expect(
        v['video.cover'],
        'fushi-root://documents/video_covers/v-ios-old.jpg',
      );
    });

    test('开库时根已漂移：库里沙盒重定位台账记的旧根下的值落到对应根，不落 fushi-ext:', () async {
      final Directory dir = Directory(p.join(tmp.path, 'ledger'))
        ..createSync(recursive: true);
      final String dbPath = materializeFixture(ReleaseFixture.v182, dir);
      const String oldDocs = '/old/container/Documents';
      final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath);
      final String bookUid = (sqlite3.Database db) {
        db.execute(
          "INSERT OR REPLACE INTO preferences (key, value) "
          "VALUES ('sandbox_last_documents_root', '$oldDocs')",
        );
        final String uid =
            db
                    .select('SELECT book_uid FROM video_books LIMIT 1')
                    .single
                    .values
                    .single!
                as String;
        db.execute(
          "UPDATE video_books SET cover_path = "
          "'$oldDocs/video_covers/ledger.jpg' WHERE book_uid = '$uid'",
        );
        return uid;
      }(raw);
      raw.close();
      final DatabaseHostContext base = _hostFor(FixtureDevice.android);
      final FushiDatabase db = FushiDatabase.forTestingDirectory(
        dir.path,
        hostContext: DatabaseHostContext.forTests(
          resolveRoots: base.resolveRoots,
          prefRegistry: _pathPrefRegistry,
          legacyHints: const LegacyRootHints(
            ledgerPrefKeys: <String, StorageRootId>{
              'sandbox_last_documents_root': StorageRootId.documents,
            },
          ),
        ),
      );
      try {
        await db.customSelect('SELECT 1').get();
      } finally {
        await db.close();
      }
      expect(
        _readValues(dbPath, <String, String>{
          'cover':
              "SELECT cover_path FROM video_books WHERE book_uid = '$bookUid'",
        })['cover'],
        'fushi-root://documents/video_covers/ledger.jpg',
      );
      // 台账只为这一次换算服务：换算完由 d2/legacy_root_ledger 删掉（运行期不再写它）。
      expect(
        _readValues(dbPath, <String, String>{
          'n':
              "SELECT CAST(COUNT(*) AS TEXT) FROM preferences "
              "WHERE key IN ('sandbox_last_documents_root', "
              "'sandbox_last_support_root')",
        })['n'],
        '0',
      );
    });

    test('故障注入：段提交前 / 提交后 / D2 批次检查点崩溃后重开，与一次跑完相同', () async {
      await expectCrashReentrant<_D2Fault>(
        fixture: ReleaseFixture.v182,
        workDir: tmp,
        faultPoints: const <_D2Fault>[
          _D2Fault(MigrationFaultPoint.beforeSegmentCommit, 'd2/video_books'),
          _D2Fault(MigrationFaultPoint.afterSegmentCommit, 'd2/video_books'),
          _D2Fault(MigrationFaultPoint.segmentCheckpoint, 'd2/video_books'),
          _D2Fault(MigrationFaultPoint.beforeSegmentCommit, 'd2/preferences'),
          _D2Fault(
            MigrationFaultPoint.beforeSegmentCommit,
            'd2/profile_settings',
          ),
          _D2Fault(MigrationFaultPoint.afterSegmentCommit, 'd2/paths'),
        ],
        upgrade: (Directory dir, _D2Fault? crashAt) => _openWith(
          dir,
          FixtureDevice.windows,
          faults: crashAt == null ? null : _CrashAt(crashAt),
        ),
      );
    });
  });
}

/// 路径类偏好键的形态（与 app 的 `pref_path_shapes.dart` 登记一致；fushi_core 拿不到 app
/// 的登记表，测试按同一份声明自建）。
final PrefKeyRegistry _pathPrefRegistry = PrefKeyRegistry(<PrefKeyDef>[
  PrefKey.untyped(
    'src:reader_fushi:font_catalog',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
    pathShape: const JsonPathShape(
      JsonField('fonts', JsonListOf(JsonField('path', JsonPathString()))),
    ),
  ),
  for (final String shortKey in <String>[
    'custom_fonts',
    'app_ui_fonts',
    'dict_fonts',
    'video_sub_fonts',
    'game_lookup_fonts',
    'floating_lyric_fonts',
    'srs_card_fonts',
  ])
    PrefKey.untyped(
      'src:reader_fushi:$shortKey',
      policy: PrefPolicy.profile,
      kind: PrefKind.setting,
      pathShape: const JsonPathShape(
        JsonListOf(JsonField('path', JsonPathString())),
      ),
    ),
  PrefKey.untyped(
    'local_audio_dbs',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
    pathShape: const JsonPathShape(
      JsonListOf(JsonField('path', JsonPathString())),
    ),
  ),
  PrefKey.untyped(
    'audio_source_configs',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
    pathShape: const JsonPathShape(
      JsonListOf(
        JsonField(
          'path',
          JsonPathString(),
          whereKey: 'kind',
          whereValue: 'localAudio',
        ),
      ),
    ),
  ),
  PrefKey.untyped(
    'local_audio_db_path',
    policy: PrefPolicy.profileUnsynced,
    kind: PrefKind.setting,
    pathShape: const BarePathShape(),
  ),
  PrefKey.untyped(
    'galgame_library',
    policy: PrefPolicy.profileUnsynced,
    kind: PrefKind.setting,
    pathShape: const JsonPathShape(
      JsonListOf(
        JsonAllOf(<JsonPathNode>[
          JsonField('exePath', JsonPathString()),
          JsonField('workdir', JsonPathString()),
          JsonField('coverPath', JsonPathString()),
        ]),
      ),
    ),
  ),
  PrefKey.untyped(
    'video_remote_subtitle',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
    pathShape: const JsonPathShape(JsonMapValues(JsonSubtitleSource())),
  ),
  PrefKey.untyped(
    'video_remote_subtitle_files',
    policy: PrefPolicy.profile,
    kind: PrefKind.setting,
    pathShape: const JsonPathShape(JsonMapValues(JsonListOf(JsonPathString()))),
  ),
  const PrefKey<String>(
    'download_save_root',
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.setting,
    pathShape: RootDefinitionShape(BarePathShape()),
  ),
  const PrefKey<String>(
    'download_save_root_history',
    defaultValue: '',
    policy: PrefPolicy.local,
    kind: PrefKind.state,
    pathShape: RootDefinitionShape(JsonPathShape(JsonListOf(JsonPathString()))),
  ),
]);

/// [device] 的开库上下文（根表 + Android 包路径别名 + iOS 旧容器识别）。
DatabaseHostContext _hostFor(
  FixtureDevice device, {
  MigrationFaultInjector? faults,
  List<V182TopLevelRelocation> relocations = const <V182TopLevelRelocation>[],
}) {
  final StorageRootTable roots = StorageRootTable(
    <StorageRootId, String>{
      for (final MapEntry<String, String> e in device.roots.entries)
        StorageRootId.values.byName(e.key): e.value,
    },
    pathAliases: device == FixtureDevice.android
        ? const <PathPrefixAlias>[
            PathPrefixAlias(
              '/data/data/app.fushi.reader',
              '/data/user/0/app.fushi.reader',
            ),
          ]
        : const <PathPrefixAlias>[],
  );
  return DatabaseHostContext.forTests(
    resolveRoots: () async => roots,
    prefRegistry: _pathPrefRegistry,
    legacyHints: LegacyRootHints(
      matchIosContainers: device == FixtureDevice.ios,
    ),
    faults: faults,
    v182Relocations: relocations,
  );
}

/// 按 [device] 的上下文开 [dir] 里的库（升级）再关。
Future<void> _openWith(
  Directory dir,
  FixtureDevice device, {
  MigrationFaultInjector? faults,
  List<V182TopLevelRelocation> relocations = const <V182TopLevelRelocation>[],
}) async {
  final FushiDatabase db = FushiDatabase.forTestingDirectory(
    dir.path,
    hostContext: _hostFor(device, faults: faults, relocations: relocations),
  );
  try {
    await db.customSelect('SELECT 1').get();
  } finally {
    await db.close();
  }
}

/// 还原 v182 fixture 并按 [device] 升级，返回库文件路径。
Future<String> _upgradeFixture(
  Directory tmp,
  FixtureDevice device, {
  List<V182TopLevelRelocation> relocations = const <V182TopLevelRelocation>[],
}) async {
  final Directory dir = Directory(p.join(tmp.path, device.name))
    ..createSync(recursive: true);
  final String dbPath = materializeFixture(ReleaseFixture.v182, dir);
  await _openWith(dir, device, relocations: relocations);
  return dbPath;
}

/// 每条查询取第一行第一列（文本）。
Map<String, String> _readValues(String dbPath, Map<String, String> queries) =>
    readDatabase(dbPath, (sqlite3.Database db) {
      return <String, String>{
        for (final MapEntry<String, String> e in queries.entries)
          e.key: db.select(e.value).single.values.single! as String,
      };
    });

/// 偏好值去掉 `PrefCodec` 标签后的 JSON。
List<Object?> _prefBody(String raw) =>
    jsonDecode(raw.substring(2)) as List<Object?>;

Set<String> _ledgerIds(String dbPath) =>
    readDatabase(dbPath, (sqlite3.Database db) {
      return <String>{
        for (final sqlite3.Row r in db.select(
          'SELECT segment_id FROM schema_migration_segments',
        ))
          r['segment_id'] as String,
      };
    });

final class _D2Fault {
  const _D2Fault(this.point, this.stepId);

  final MigrationFaultPoint point;
  final String stepId;

  @override
  String toString() => '${point.name} $stepId';
}

final class _CrashAt implements MigrationFaultInjector {
  _CrashAt(this.fault);

  final _D2Fault fault;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (point == fault.point && stepId == fault.stepId) {
      throw InjectedMigrationCrash(fault);
    }
  }
}
