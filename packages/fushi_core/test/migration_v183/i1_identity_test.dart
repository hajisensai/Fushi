import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/i1_audiobook_identity_sql.dart'
    show audiobooksRowIdSql, srtBooksRowIdSql;
import 'package:fushi_core/src/database/migrations/v183/i1_identity.dart'
    show decodeV182PathListPref;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';

/// I1 有声书单一身份（设计 §3.7）：`i1/identity` 段对 v182 发版 fixture 的回填，与运行期
/// 触发器（同一组派生表达式）的行为。
void main() {
  group('i1/identity 回填 v182 fixture', () {
    late Directory tmp;
    late String dbPath;

    setUpAll(() async {
      tmp = Directory.systemTemp.createTempSync('fushi_i1_identity_');
      dbPath = materializeFixture(ReleaseFixture.v182, tmp);
      await openWithCurrentCode(tmp);
    });

    tearDownAll(() => deleteTempDir(tmp));

    Map<String, String> idsOf(String table, String keyColumn) =>
        readDatabase(dbPath, (sqlite3.Database db) {
          return <String, String>{
            for (final sqlite3.Row r in db.select(
              'SELECT $keyColumn AS k, audiobook_id AS id FROM $table',
            ))
              r['k'] as String: r['id'] as String,
          };
        });

    test('audiobooks 行 → bk:<bookKey>', () {
      expect(idsOf('audiobooks', 'book_key'), <String, String>{
        'b-audio-epub': 'bk:b-audio-epub',
        'm-audio-manga': 'bk:m-audio-manga',
      });
    });

    test('配对行跟正文书同一身份，独立字幕书 srt:<uid>', () {
      expect(idsOf('srt_books', 'uid'), <String, String>{
        'srt-solo': 'srt:srt-solo',
        'srtbook_epub_b-audio-epub': 'bk:b-audio-epub',
      });
    });

    test('每个身份一行，绑定种类与 progress_key 按规则', () {
      final List<Map<String, Object?>> rows = readDatabase(
        dbPath,
        (sqlite3.Database db) => <Map<String, Object?>>[
          for (final sqlite3.Row r in db.select(
            'SELECT audiobook_id, text_binding, book_key, srt_uid, '
            'progress_key, created_at FROM audiobook_identities '
            'ORDER BY audiobook_id',
          ))
            Map<String, Object?>.of(r),
        ],
      );
      expect(rows, <Map<String, Object?>>[
        <String, Object?>{
          'audiobook_id': 'bk:b-audio-epub',
          'text_binding': 'book',
          'book_key': 'b-audio-epub',
          'srt_uid': null,
          'progress_key': 'b-audio-epub',
          // 配对行的 imported_at（不读墙钟）。
          'created_at': 1764000000000,
        },
        <String, Object?>{
          'audiobook_id': 'bk:m-audio-manga',
          'text_binding': 'book',
          'book_key': 'm-audio-manga',
          'srt_uid': null,
          'progress_key': 'm-audio-manga',
          'created_at': rows[1]['created_at'],
        },
        <String, Object?>{
          'audiobook_id': 'srt:srt-solo',
          'text_binding': 'standalone_srt',
          'book_key': null,
          'srt_uid': 'srt-solo',
          'progress_key': 'srt-solo',
          'created_at': 1764000000000,
        },
      ]);
      expect(rows[1]['created_at'], isA<int>());
    });

    test('srt_book_* 两族进 srt_books 两列，旧键整族删除', () {
      final Map<String, Object?> solo = readDatabase(
        dbPath,
        (sqlite3.Database db) => Map<String, Object?>.of(
          db
              .select(
                'SELECT audio_missing_dismissed_paths_json AS d, '
                "detached_audio_paths_json AS p FROM srt_books WHERE uid = 'srt-solo'",
              )
              .single,
        ),
      );
      // fixture 的 dismissed 值是整数（不是 v182 写的路径 JSON）：解不出路径集，丢弃。
      expect(solo['d'], isNull);
      // 随后 d2/srt_books 段换成库内形态（夹具没登记该根 → 外部路径）。
      expect(jsonDecode(solo['p']! as String), <String>[
        r'fushi-ext:C:\Users\fx\Documents\Fushi\srt_books\srt-solo\old.mp3',
      ]);
      final int left = readDatabase(
        dbPath,
        (sqlite3.Database db) =>
            db
                    .select(
                      'SELECT (SELECT COUNT(*) FROM preferences WHERE key LIKE '
                      "'srt\\_book\\_%' ESCAPE '\\') + (SELECT COUNT(*) FROM "
                      "profile_settings WHERE key LIKE 'srt\\_book\\_%' ESCAPE "
                      "'\\') AS n",
                    )
                    .single['n']
                as int,
      );
      expect(left, 0);
    });
  });

  group('decodeV182PathListPref', () {
    test('v182 写法 s:<json>、j: 列表、空串、坏值', () {
      expect(decodeV182PathListPref('s:["/a","/b"]'), <String>['/a', '/b']);
      expect(decodeV182PathListPref('j:["/a"]'), <String>['/a']);
      expect(decodeV182PathListPref('s:'), isEmpty);
      expect(decodeV182PathListPref('i:1764000340000'), isNull);
      expect(decodeV182PathListPref('s:not json'), isNull);
      expect(decodeV182PathListPref('s:[1]'), isNull);
    });
  });

  group('运行期触发器（新装库）', () {
    late FushiDatabase db;

    setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<String> srtId(String uid) async =>
        (await db.getSrtBookByUid(uid))!.audiobookId;

    Future<List<String>> identityIds() async => <String>[
      for (final AudiobookIdentityRow r
          in await (db.select(db.audiobookIdentities)
                ..orderBy(<OrderClauseGenerator<$AudiobookIdentitiesTable>>[
                  (t) => OrderingTerm.asc(t.audiobookId),
                ]))
              .get())
        r.audiobookId,
    ];

    Future<void> insertSrt(String uid, {String bookKey = ''}) =>
        db.upsertSrtBook(
          SrtBooksCompanion.insert(
            uid: uid,
            title: uid,
            srtPath: StoredPath.external('/s/$uid.srt'),
            importedAt: 1,
            bookKey: Value<String>(bookKey),
          ),
        );

    test('独立字幕书 / 配对行 / audiobooks 行插入即带身份', () async {
      await insertSrt('solo');
      await insertSrt('srtbook_epub_K', bookKey: 'K');
      await db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: 'K',
          alignmentFormat: 'srt',
          alignmentPath: StoredPath.external('/a.srt'),
        ),
      );
      expect(await srtId('solo'), 'srt:solo');
      expect(await srtId('srtbook_epub_K'), 'bk:K');
      expect((await db.getAudiobookByBookKey('K'))!.audiobookId, 'bk:K');
      expect(await identityIds(), <String>['bk:K', 'srt:solo']);
    });

    test('BUG-4197：book_key 指向生成正文、没有 audiobooks 行的字幕书仍是 srt:<uid>', () async {
      await insertSrt('srtbook_123', bookKey: 'generated-body');
      expect(await srtId('srtbook_123'), 'srt:srtbook_123');
      final AudiobookIdentityRow row = await (db.select(
        db.audiobookIdentities,
      )).getSingle();
      expect(row.textBinding, AudiobookTextBindingKind.standaloneSrt.sqlValue);
      expect(row.progressKey, 'srtbook_123');
      expect(row.bookKey, isNull);
    });

    test('正文书的格式不进身份：漫画有声书先于 / 后于正文行落库，绑定都是 book', () async {
      Future<void> insertManga(String key) => db.customStatement(
        "INSERT INTO epub_books (book_key, title, epub_path, extract_dir, "
        "chapter_count, chapters_json, imported_at, format) VALUES "
        "('$key', '$key', '/m', '/m', 0, '[]', 1, 'manga')",
      );
      // 正文先到（本机导入）。
      await insertManga('M1');
      await db.ensureAudiobookRow('M1');
      // 有声书先到（互联 / 资产包先落、合并只勾了有声书类别），正文后到。
      await db.ensureAudiobookRow('M2');
      await insertSrt('srtbook_epub_M2', bookKey: 'M2');
      await insertManga('M2');
      final List<AudiobookIdentityRow> rows =
          await (db.select(db.audiobookIdentities)
                ..orderBy(<OrderClauseGenerator<$AudiobookIdentitiesTable>>[
                  (t) => OrderingTerm.asc(t.audiobookId),
                ]))
              .get();
      expect(
        <String, String>{
          for (final AudiobookIdentityRow r in rows)
            r.audiobookId: r.textBinding,
        },
        <String, String>{
          'bk:M1': AudiobookTextBindingKind.book.sqlValue,
          'bk:M2': AudiobookTextBindingKind.book.sqlValue,
        },
      );
    });

    test('最后一个引用行删掉才删身份行', () async {
      await insertSrt('srtbook_epub_K', bookKey: 'K');
      await db.ensureAudiobookRow('K');
      await db.deleteAudiobookByBookKey('K');
      expect(await identityIds(), <String>['bk:K']);
      await db.deleteSrtBookByUid('srtbook_epub_K');
      expect(await identityIds(), isEmpty);
    });

    test('整行覆盖保留身份；改成别的身份被拒绝', () async {
      await insertSrt('solo');
      final SrtBookRow row = (await db.getSrtBookByUid('solo'))!;
      await db.upsertSrtBook(
        SrtBooksCompanion(
          id: Value<int>(row.id),
          uid: const Value<String>('solo'),
          title: const Value<String>('renamed'),
          srtPath: Value<StoredPath?>(StoredPath.external('/s/solo.srt')),
          importedAt: const Value<int>(1),
        ),
      );
      expect(await srtId('solo'), 'srt:solo');
      await expectLater(
        db.patchSrtBook(
          'solo',
          const SrtBooksCompanion(audiobookId: Value<String>('srt:other')),
        ),
        throwsA(isA<sqlite3.SqliteException>()),
      );
    });

    // 复审 Case A：备份合并按源库的整行列清单原样插（带着源库算好的 audiobook_id），且
    // 先插 srt_books、后插 audiobooks。v182 `bookKeyOverride` 下载落下的配对行沿用对端
    // uid（`srtbook_epub_<对端键>`），落地 book_key 是本机键。
    test('合并顺序：配对行先于 audiobooks 行插入、带源库 audiobook_id，不中止', () async {
      await db.customStatement(
        "INSERT INTO srt_books (uid, title, srt_path, imported_at, book_key, "
        "audiobook_id) VALUES ('srtbook_epub_HOST', 't', 'fushi-ext:/s.srt', 1, 'LOCAL', "
        "'bk:LOCAL')",
      );
      await db.customStatement(
        "INSERT INTO audiobooks (book_key, alignment_format, alignment_path, "
        "audiobook_id) VALUES ('LOCAL', 'srt', 'fushi-ext:/a.srt', 'bk:LOCAL')",
      );
      expect(await srtId('srtbook_epub_HOST'), 'bk:LOCAL');
      expect(
        (await db.getAudiobookByBookKey('LOCAL'))!.audiobookId,
        'bk:LOCAL',
      );
      expect(await identityIds(), <String>['bk:LOCAL']);
    });

    // 复审 Case B：同一组行按不同顺序写，身份逐行相同，且等于回填表达式对这组行的结果。
    test('派生与插入顺序无关，且与回填同一结果', () async {
      final FushiDatabase other = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(other.close);
      Future<void> writeAll(
        FushiDatabase target, {
        required bool srtFirst,
      }) async {
        Future<void> srt() async {
          for (final (String uid, String bookKey) in const <(String, String)>[
            ('srtbook_1', 'GEN'),
            ('srtbook_epub_GEN', 'GEN'),
            ('srtbook_epub_HOST', 'LOCAL'),
            ('srtbook_2', ''),
          ]) {
            await target.upsertSrtBook(
              SrtBooksCompanion.insert(
                uid: uid,
                title: uid,
                srtPath: StoredPath.external('/s/$uid.srt'),
                importedAt: 1,
                bookKey: Value<String>(bookKey),
              ),
            );
          }
        }

        Future<void> ab() async {
          for (final String key in const <String>['GEN', 'LOCAL']) {
            await target.ensureAudiobookRow(key);
          }
        }

        if (srtFirst) {
          await srt();
          await ab();
        } else {
          await ab();
          await srt();
        }
      }

      await writeAll(db, srtFirst: false);
      await writeAll(other, srtFirst: true);

      Future<Map<String, String>> ids(
        FushiDatabase target,
      ) async => <String, String>{
        for (final QueryRow r
            in await target
                .customSelect(
                  'SELECT uid AS k, audiobook_id AS id, '
                  '${srtBooksRowIdSql('srt_books')} AS expected FROM srt_books',
                )
                .get())
          () {
            expect(r.read<String>('id'), r.read<String>('expected'));
            return 'srt/${r.read<String>('k')}';
          }(): r.read<String>(
            'id',
          ),
        for (final QueryRow r
            in await target
                .customSelect(
                  'SELECT book_key AS k, audiobook_id AS id, '
                  '${audiobooksRowIdSql('audiobooks')} AS expected '
                  'FROM audiobooks',
                )
                .get())
          () {
            expect(r.read<String>('id'), r.read<String>('expected'));
            return 'ab/${r.read<String>('k')}';
          }(): r.read<String>(
            'id',
          ),
      };
      Future<List<String>> identities(FushiDatabase target) async => <String>[
        for (final QueryRow r
            in await target
                .customSelect(
                  'SELECT audiobook_id, text_binding, book_key, srt_uid, '
                  'progress_key FROM audiobook_identities ORDER BY audiobook_id',
                )
                .get())
          r.data.values.join('|'),
      ];

      final Map<String, String> expected = <String, String>{
        'srt/srtbook_1': 'srt:srtbook_1',
        'srt/srtbook_epub_GEN': 'bk:GEN',
        'srt/srtbook_epub_HOST': 'bk:LOCAL',
        'srt/srtbook_2': 'srt:srtbook_2',
        'ab/GEN': 'bk:GEN',
        'ab/LOCAL': 'bk:LOCAL',
      };
      expect(await ids(db), expected);
      expect(await ids(other), expected);
      expect(await identities(other), await identities(db));
    });

    // 复审 Case C：progress_key 撞车（独立字幕书 uid 恰好等于另一本书的 bookKey）一律写入
    // 失败，与升级回填同一口径，不静默丢身份行。
    test('progress_key 撞车：写入失败，不留无身份的行', () async {
      await db.ensureAudiobookRow('X');
      await expectLater(insertSrt('X'), throwsA(anything));
      expect(await db.getSrtBookByUid('X'), isNull);
      expect(await identityIds(), <String>['bk:X']);
    });
  });

  group('i1/identity 正文书绑定的命名空间收进正文 bookKey', () {
    late Directory tmp;
    late String dbPath;

    setUpAll(() async {
      tmp = Directory.systemTemp.createTempSync('fushi_i1_namespace_');
      dbPath = materializeFixture(ReleaseFixture.v182, tmp);
      final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath);
      try {
        raw.execute('''
INSERT INTO srt_books (uid, title, audio_paths_json, srt_path, imported_at, book_key) VALUES
  ('srtbook_epub_P1', 'P1', '["/p1/a.mp3"]', '/p1/a.srt', 10, 'P1'),
  ('srtbook_epub_P2', 'P2', '["/p2/a.mp3"]', '/p2/a.srt', 10, 'P2'),
  ('srtbook_epub_P3', 'P3', '["/p3/new.mp3"]', '/p3/a.srt', 10, 'P3'),
  ('srtbook_epub_HOST', 'P4', '["/p4/a.mp3"]', '/p4/a.srt', 10, 'P4');
INSERT INTO audiobooks (book_key, audio_paths_json, alignment_format, alignment_path) VALUES
  ('P2', '["/p2/a.mp3"]', 'srt', '/p2/align.srt'),
  ('P3', '["/p3/old.mp3"]', '', ''),
  ('P4', '["/p4/a.mp3"]', 'srt', '/p4/align.srt');
INSERT INTO audio_cues (book_key, chapter_href, sentence_index, text_fragment_id, cue_text, start_ms, end_ms, audio_file_index) VALUES
  ('srtbook_epub_P1', 'srt://default', 0, 'f0', 'p1 shell', 0, 10, 0),
  ('P1', 'ch1.xhtml', 0, 'f0', 'p1 stale', 0, 10, 0),
  ('srtbook_epub_P2', 'srt://default', 0, 'f0', 'p2 shell', 0, 10, 0),
  ('P2', 'ch1.xhtml', 0, 'f0', 'p2 book', 0, 10, 0),
  ('srtbook_epub_P3', 'srt://default', 0, 'f0', 'p3 shell', 0, 10, 0);
INSERT INTO preferences (key, value, updated_at) VALUES
  ('audiobook_pos_srtbook_epub_P1', 'i:5000', 1),
  ('audiobook_pos_P1', 'i:1', 1),
  ('audiobook_speed_srtbook_epub_P1', '1.5', 1),
  ('audiobook_pos_at_srtbook_epub_P1', 'i:41', 1),
  ('audiobook_delay_srtbook_epub_P1', 'i:-250', 1),
  ('audiobook_delay_at_srtbook_epub_P1', 'i:42', 1),
  ('audiobook_volume_srtbook_epub_P1', '0.5', 1),
  ('audiobook_follow_srtbook_epub_P1', 'b:false', 1),
  ('audiobook_image_pause_srtbook_epub_P1', 'i:3', 1),
  ('audiobook_health_overlay_srtbook_epub_P3', '{"kind":"ok","pct":88,"reason":"shell","at":7}', 1),
  ('audiobook_pos_srtbook_epub_P2', 'i:7000', 1),
  ('audiobook_pos_P2', 'i:2', 1);
''');
      } finally {
        raw.close();
      }
      await openWithCurrentCode(tmp);
    });

    tearDownAll(() => deleteTempDir(tmp));

    List<String> cuesOf(String bookKey) => readDatabase(
      dbPath,
      (sqlite3.Database db) => <String>[
        for (final sqlite3.Row r in db.select(
          'SELECT cue_text FROM audio_cues WHERE book_key = ? '
          'ORDER BY sentence_index',
          <Object?>[bookKey],
        ))
          r['cue_text'] as String,
      ],
    );

    // 状态键先由 i1 段换到正文 bookKey，再由后面的 i2/state 段搬进专用表（设计 §3.8）：
    // 最终库里看的是表行，偏好表里这些族一行不剩。
    int? progressOf(String key) => readDatabase(dbPath, (sqlite3.Database db) {
      final sqlite3.ResultSet rows = db.select(
        'SELECT position_ms FROM audiobook_progress WHERE progress_key = ?',
        <Object?>[key],
      );
      return rows.isEmpty ? null : rows.single['position_ms'] as int;
    });

    double? speedOf(String key) => readDatabase(dbPath, (sqlite3.Database db) {
      final sqlite3.ResultSet rows = db.select(
        'SELECT speed FROM audiobook_playback_settings WHERE progress_key = ?',
        <Object?>[key],
      );
      return rows.isEmpty ? null : (rows.single['speed'] as num?)?.toDouble();
    });

    Map<String, String> prefsLike(String pattern) => readDatabase(
      dbPath,
      (sqlite3.Database db) => <String, String>{
        for (final sqlite3.Row r in db.select(
          'SELECT key, value FROM preferences WHERE key LIKE ?',
          <Object?>[pattern],
        ))
          r['key'] as String: r['value'] as String,
      },
    );

    test('只有配对行：uid 命名空间的 cue 与状态键整体换到正文 bookKey', () {
      expect(cuesOf('P1'), <String>['p1 shell']);
      expect(cuesOf('srtbook_epub_P1'), isEmpty);
      expect(progressOf('P1'), 5000);
      expect(speedOf('P1'), 1.5);
      expect(progressOf('srtbook_epub_P1'), isNull);
      expect(speedOf('srtbook_epub_P1'), isNull);
      expect(prefsLike('audiobook_%P1'), isEmpty);
    });

    // 拍板台 design-b3-i1-i2-order：i1 换过来的 9 种键形 i2 全部按 progressKey 搬走，
    // 没有哪一种留在退役键上（两段同取 V182AudiobookStateKey）。
    test('只有配对行：9 种状态键都经 i1 换到正文 bookKey、再由 i2 搬进表', () {
      final Map<String, Object?> progress = readDatabase(
        dbPath,
        (sqlite3.Database db) => db
            .select(
              "SELECT * FROM audiobook_progress WHERE progress_key = 'P1'",
            )
            .single,
      );
      expect(progress['position_ms'], 5000);
      expect(progress['position_at'], 41);
      final Map<String, Object?> settings = readDatabase(
        dbPath,
        (sqlite3.Database db) => db
            .select(
              'SELECT * FROM audiobook_playback_settings '
              "WHERE progress_key = 'P1'",
            )
            .single,
      );
      expect(settings['delay_ms'], -250);
      expect(settings['delay_at'], 42);
      expect(settings['speed'], 1.5);
      expect(settings['volume'], 0.5);
      expect(settings['follow_audio'], 0);
      expect(settings['image_pause_sec'], 3);
      // 健康度覆盖并回正文 bookKey 的 audiobooks 行（P3 是不带对齐的脏行，配对行驱动）。
      final Map<String, Object?> health = readDatabase(
        dbPath,
        (sqlite3.Database db) => db
            .select(
              'SELECT health_kind_raw, match_rate_pct, health_reason '
              "FROM audiobooks WHERE book_key = 'P3'",
            )
            .single,
      );
      expect(health, <String, Object?>{
        'health_kind_raw': 'ok',
        'match_rate_pct': 88,
        'health_reason': 'shell',
      });
      expect(prefsLike('audiobook_%P1'), isEmpty);
      expect(prefsLike('audiobook_%P3'), isEmpty);
    });

    test('段序：i1/identity 排在 i2/state 之前', () {
      final List<String> ids = <String>[
        for (final V183Step step in kV183Steps) step.id,
      ];
      expect(ids.indexOf('i1/identity'), greaterThanOrEqualTo(0));
      expect(ids.indexOf('i1/identity'), lessThan(ids.indexOf('i2/state')));
    });

    test('有带对齐的 audiobooks 行：正文 bookKey 原样，配对行 uid 命名空间删掉', () {
      expect(cuesOf('P2'), <String>['p2 book']);
      expect(cuesOf('srtbook_epub_P2'), isEmpty);
      expect(progressOf('P2'), 2);
      expect(progressOf('srtbook_epub_P2'), isNull);
      expect(prefsLike('audiobook_%P2'), isEmpty);
    });

    test('audioOnly 脏行：cue 换成配对行的，音频登记换成配对行那组', () {
      expect(cuesOf('P3'), <String>['p3 shell']);
      expect(cuesOf('srtbook_epub_P3'), isEmpty);
      final String audio = readDatabase(
        dbPath,
        (sqlite3.Database db) =>
            db
                    .select(
                      "SELECT audio_paths_json AS a FROM audiobooks "
                      "WHERE book_key = 'P3'",
                    )
                    .single['a']
                as String,
      );
      // d2/audiobooks 段换成库内形态。
      expect(jsonDecode(audio), <String>['fushi-ext:/p3/new.mp3']);
    });

    test('沿用对端 uid 的配对行与本机 audiobooks 行同一身份', () {
      final String id = readDatabase(
        dbPath,
        (sqlite3.Database db) =>
            db
                    .select(
                      "SELECT audiobook_id AS id FROM srt_books "
                      "WHERE uid = 'srtbook_epub_HOST'",
                    )
                    .single['id']
                as String,
      );
      expect(id, 'bk:P4');
    });
  });
}
