import 'dart:convert';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/d2_paths.dart';
import 'package:test/test.dart';

/// 第 3 批 D2-core：`d2/*` 段的改写规则（设计 §3.1）。
void main() {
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
      "INSERT INTO media_sources (id, label, media_kind, transport, root_path, "
      "created_at) VALUES (4, 'anime', 'video', 'local', '/mnt/anime', 1), "
      "(5, 'remote', 'video', 'sftp', 'sftp://h/anime', 1)",
    );
  });

  tearDown(() => db.close());

  V183SegmentContext ctxFor(String id) => V183SegmentContext(
    db: db,
    migrator: db.createMigrator(),
    host: host,
    segmentId: id,
  );

  Future<Map<String, Object?>> videoRow(String uid) async =>
      (await db
              .customSelect(
                'SELECT video_path, cover_path, subtitle_source, '
                'secondary_subtitle_source, playlist_json FROM video_books '
                'WHERE book_uid = ?1',
                variables: <Variable<Object>>[Variable<String>(uid)],
              )
              .getSingle())
          .data;

  test('段组按表展开成 d2/<表>，每张有路径列的表恰好一段', () async {
    final List<DbSegment> segments = await expandD2Paths(ctxFor('d2/paths'));
    final List<String> ids = segments.map((DbSegment s) => s.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(ids, contains('d2/video_books'));
    expect(ids, contains('d2/music_tracks'));
    expect(ids.every((String id) => id.startsWith('d2/')), isTrue);
  });

  test('video_books：裸路径、字幕四态、播放列表按规则改写；重入是空操作', () async {
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path, cover_path, '
      'subtitle_source, secondary_subtitle_source, playlist_json) VALUES '
      "('a', 'A', '$docs/videos/a.mkv', '$docs/video_covers/a.jpg', "
      "'$docs/video_subtitles/a.ass', 'embedded:2', ?1), "
      "('b', 'B', '/mnt/anime/s1/b.mkv', '', 'off:', NULL, NULL), "
      "('c', 'C', 'content://media/1', NULL, '', '/opt/subs/c.srt', 'not json')",
      <Object?>[
        jsonEncode(<Object?>[
          <String, Object?>{'path': '$docs/videos/a.mkv', 'title': 'x'},
          <String, Object?>{'path': 'https://h/v.mp4'},
          42,
        ]),
      ],
    );
    final List<StoredPathColumn> videoColumns = <StoredPathColumn>[
      for (final StoredPathColumn c in kStoredPathColumns)
        if (c.of(db).tableName == 'video_books') c,
    ];
    final V183SegmentContext ctx = ctxFor('d2/video_books');
    await rewriteD2Table(ctx, videoColumns);

    final Map<String, Object?> a = await videoRow('a');
    expect(a['video_path'], 'fushi-root://documents/videos/a.mkv');
    expect(a['cover_path'], 'fushi-root://documents/video_covers/a.jpg');
    expect(
      a['subtitle_source'],
      'fushi-root://documents/video_subtitles/a.ass',
    );
    expect(a['secondary_subtitle_source'], 'embedded:2');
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
    expect(c['secondary_subtitle_source'], 'fushi-ext:/opt/subs/c.srt');
    expect(c['playlist_json'], 'not json', reason: '坏 JSON 原样保留、计数');

    final Map<String, Object?> detail =
        ctx.detail['playlist_json']! as Map<String, Object?>;
    expect(detail['undecodable'], 1);
    expect(
      (ctx.detail['secondary_subtitle_source']!
          as Map<String, Object?>)['external'],
      1,
    );

    final List<Map<String, Object?>> before = <Map<String, Object?>>[
      for (final String uid in <String>['a', 'b', 'c']) await videoRow(uid),
    ];
    final V183SegmentContext again = ctxFor('d2/video_books');
    await rewriteD2Table(again, videoColumns);
    expect(<Map<String, Object?>>[
      for (final String uid in <String>['a', 'b', 'c']) await videoRow(uid),
    ], before);
    expect(
      (again.detail['video_path']! as Map<String, Object?>)['rewritten'],
      0,
    );
  });

  test('唯一键缓存列：两种旧写法归一成同一逻辑路径时留一行，不让段失败', () async {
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
    for (final String path in <String>[
      '/data/user/0/app.fushi.reader/files/v.mkv',
      '/data/data/app.fushi.reader/files/v.mkv',
    ]) {
      await db.customStatement(
        'INSERT INTO music_video_prints (path, file_size_bytes, '
        'file_modified_at, print, computed_at) VALUES (?1, 1, 1, x\'00\', 1)',
        <Object?>[path],
      );
    }
    final V183SegmentContext ctx = V183SegmentContext(
      db: db,
      migrator: db.createMigrator(),
      host: android,
      segmentId: 'd2/music_video_prints',
    );
    await rewriteD2Table(ctx, <StoredPathColumn>[
      for (final StoredPathColumn c in kStoredPathColumns)
        if (c.of(db).tableName == 'music_video_prints') c,
    ]);
    final List<QueryRow> rows = await db
        .customSelect('SELECT path FROM music_video_prints')
        .get();
    expect(rows.map((QueryRow r) => r.read<String>('path')), <String>[
      'fushi-root://support/v.mkv',
    ]);
  });

  test('d2RewriteValue：jsonStringList 只改字符串元素', () {
    final StoredPathMapper mapper = StoredPathMapper(
      roots: StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: docs,
      }),
    );
    expect(
      jsonDecode(
        d2RewriteValue(
          StoredPathShape.jsonStringList,
          jsonEncode(<Object?>['$docs/a.mp3', 3, '/x/b.mp3']),
          mapper,
        ),
      ),
      <Object?>['fushi-root://documents/a.mp3', 3, 'fushi-ext:/x/b.mp3'],
    );
    expect(
      () => d2RewriteValue(StoredPathShape.jsonStringList, '{}', mapper),
      throwsFormatException,
    );
  });
}
