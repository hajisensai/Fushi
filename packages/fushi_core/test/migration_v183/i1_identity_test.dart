import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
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
          'text_binding': 'epub',
          'book_key': 'b-audio-epub',
          'srt_uid': null,
          'progress_key': 'b-audio-epub',
          // 配对行的 imported_at（不读墙钟）。
          'created_at': 1764000000000,
        },
        <String, Object?>{
          'audiobook_id': 'bk:m-audio-manga',
          'text_binding': 'manga',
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
      expect(jsonDecode(solo['p']! as String), <String>[
        r'C:\Users\fx\Documents\Fushi\srt_books\srt-solo\old.mp3',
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
            srtPath: '/s/$uid.srt',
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
          alignmentPath: '/a.srt',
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

    test('正文书是漫画 → manga 绑定', () async {
      await db.customStatement(
        "INSERT INTO epub_books (book_key, title, epub_path, extract_dir, "
        "chapter_count, chapters_json, imported_at, format) VALUES "
        "('M', 'M', '/m', '/m', 0, '[]', 1, 'manga')",
      );
      await db.ensureAudiobookRow('M');
      final AudiobookIdentityRow row = await (db.select(
        db.audiobookIdentities,
      )).getSingle();
      expect(row.textBinding, AudiobookTextBindingKind.manga.sqlValue);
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
          srtPath: const Value<String>('/s/solo.srt'),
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
  });
}
