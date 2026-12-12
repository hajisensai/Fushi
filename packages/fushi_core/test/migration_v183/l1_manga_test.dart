import 'dart:io';

import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';

/// `l1/manga`（设计 §3.9）：v182 发版 fixture 升级后，漫画的书级行全部搬进 / 并进章状态，
/// `reader_positions` 里一行漫画都不剩，文字书的行一字不动。
void main() {
  late Directory tmp;
  late String dbPath;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('l1_manga_');
    final Directory dir = Directory('${tmp.path}/db')..createSync();
    dbPath = materializeFixture(ReleaseFixture.v182, dir);
    await openWithCurrentCode(dir);
  });

  tearDownAll(() => deleteTempDir(tmp));

  Map<String, Object?>? state(String uid, String key) =>
      readDatabase(dbPath, (sqlite3.Database db) {
        final sqlite3.ResultSet rows = db.select(
          'SELECT last_page, last_fraction, page_count, read_at, updated_at '
          'FROM manga_chapter_states WHERE book_uid = ? AND chapter_key = ?',
          <Object?>[uid, key],
        );
        return rows.isEmpty ? null : Map<String, Object?>.of(rows.first);
      });

  test('reader_positions 里不剩漫画行，文字书的行原样', () {
    final List<String> left = readDatabase(
      dbPath,
      (sqlite3.Database db) => <String>[
        for (final sqlite3.Row r in db.select(
          'SELECT p.book_uid FROM reader_positions p '
          "JOIN epub_books b ON b.uid = p.book_uid WHERE b.format = 'manga'",
        ))
          r['book_uid'] as String,
      ],
    );
    expect(left, isEmpty);
    final Map<String, Object?> epub = readDatabase(
      dbPath,
      (sqlite3.Database db) => Map<String, Object?>.of(
        db
            .select(
              'SELECT section_index, norm_char_offset, char_offset, updated_at '
              "FROM reader_positions WHERE book_uid = 'u-b-win-epub'",
            )
            .first,
      ),
    );
    expect(epub, <String, Object?>{
      'section_index': 1,
      'norm_char_offset': 120,
      'char_offset': 130,
      'updated_at': 1764000100000,
    });
  });

  test('本地卷：书级行 → fushi:volume；读完的书带 read_at', () {
    expect(state('u-m-local', 'fushi:volume'), <String, Object?>{
      'last_page': 17,
      'last_fraction': 450,
      'page_count': null,
      // completed_at 是秒（drift DateTime 列），read_at 是毫秒。
      'read_at': 1764000500000,
      'updated_at': 1764000200000,
    });
  });

  test('互联单卷没有章状态：落到它唯一那一章（对端 bookKey），不是 fushi:volume', () {
    expect(state('u-m-single', 'host-vol-9'), <String, Object?>{
      'last_page': 8,
      'last_fraction': 120,
      'page_count': null,
      'read_at': null,
      'updated_at': 1764000400000,
    });
    expect(state('u-m-single', 'fushi:volume'), isNull);
  });

  test('互联单卷章状态比书级行旧：书级行胜出，页数沿用', () {
    expect(state('u-m-single-cloud', 'host-vol-10'), <String, Object?>{
      'last_page': 9,
      'last_fraction': 0,
      'page_count': 40,
      'read_at': null,
      'updated_at': 1764000450000,
    });
  });

  test('互联单卷章状态不比书级行旧：章状态留下，v182 的 -1（无精确偏移）收成 0', () {
    expect(state('u-m-single-synced', 'host-vol-11'), <String, Object?>{
      'last_page': 5,
      'last_fraction': 0,
      'page_count': 40,
      'read_at': null,
      'updated_at': 1764000600000,
    });
  });

  test('互联单卷停在第 0 页：迁移后不是重置标记（第 0 页 + -1），书级投影仍是 (0, 0)', () {
    expect(state('u-m-single-zero', 'host-vol-12'), <String, Object?>{
      'last_page': 0,
      'last_fraction': 0,
      'page_count': 40,
      'read_at': null,
      'updated_at': 1764000700000,
    });
  });

  test('v182 重置过的互联单卷：书级重置标记照原值搬，读完标记随重置撤掉', () {
    expect(state('u-m-single-reset', 'host-vol-13'), <String, Object?>{
      'last_page': 0,
      'last_fraction': -1,
      'page_count': 40,
      'read_at': null,
      'updated_at': 1764000800000,
    });
  });

  test('单章作品的章状态里不剩 v182 口径的 -1（只剩书级行搬来的重置标记）', () {
    final List<String> left = readDatabase(
      dbPath,
      (sqlite3.Database db) => <String>[
        for (final sqlite3.Row r in db.select(
          'SELECT book_uid FROM manga_chapter_states '
          'WHERE last_fraction < 0 ORDER BY book_uid',
        ))
          r['book_uid'] as String,
      ],
    );
    expect(left, <String>['u-m-single-reset']);
  });

  test('章节式条目（Mihon / 互联章节式）：书级派生行删掉，章状态不动、不加 fushi:volume', () {
    expect(state('u-m-chapters', 'ch-2'), <String, Object?>{
      'last_page': 4,
      'last_fraction': 133,
      'page_count': 30,
      'read_at': null,
      'updated_at': 1764000300000,
    });
    expect(state('u-m-chapters', 'fushi:volume'), isNull);
    expect(state('u-m-online', 'fushi:volume'), isNull);
    expect(
      state('u-m-online', 'https://example.org/series/1/ch/2')?['last_page'],
      2,
    );
  });

  test('阅读时刻 viewed_at 照 v182 的最近阅读回填（review-b3-l1-manga-recency）', () {
    final Map<String, Object?> viewed = readDatabase(
      dbPath,
      (sqlite3.Database db) => <String, Object?>{
        for (final sqlite3.Row r in db.select(
          'SELECT book_uid, chapter_key, viewed_at FROM manga_chapter_states '
          "WHERE book_uid LIKE 'u-m-%' ORDER BY book_uid, chapter_key",
        ))
          '${r['book_uid']}|${r['chapter_key']}': r['viewed_at'],
      },
    );
    expect(viewed, <String, Object?>{
      // 章节式：派生书级行的时刻落到它当时写的那一章（不晚于它、最近动过的一章）。
      'u-m-chapters|ch-1': null,
      'u-m-chapters|ch-2': 1764000300000,
      // 单章作品：有书级行时那一章的阅读时刻 = 书级行的时刻（搬过去或当副本删掉一样）。
      'u-m-local|fushi:volume': 1764000200000,
      'u-m-online|https://example.org/series/1/ch/2': 1764000300000,
      'u-m-single-cloud|host-vol-10': 1764000450000,
      'u-m-single-reset|host-vol-13': 1764000800000,
      'u-m-single-synced|host-vol-11': 1764000550000,
      'u-m-single-zero|host-vol-12': 1764000700000,
      'u-m-single|host-vol-9': 1764000400000,
    });
  });

  test('迁移后漫画的最近阅读 = v182 书级行时刻与各章 read_at 取大', () {
    final Map<String, Object?> at = readDatabase(
      dbPath,
      (sqlite3.Database db) => <String, Object?>{
        for (final sqlite3.Row r in db.select(
          'SELECT book_uid, MAX(MAX(COALESCE(viewed_at, 0), '
          'COALESCE(read_at, 0))) AS at FROM manga_chapter_states '
          "WHERE book_uid LIKE 'u-m-%' GROUP BY book_uid ORDER BY book_uid",
        ))
          r['book_uid'] as String: r['at'],
      },
    );
    expect(at, <String, Object?>{
      'u-m-chapters': 1764000300000,
      // 书级行 1764000200000；读完的书由 l1/manga 补上 read_at（completed_at 换成毫秒）。
      'u-m-local': 1764000500000,
      'u-m-online': 1764000300000,
      'u-m-single': 1764000400000,
      'u-m-single-cloud': 1764000450000,
      'u-m-single-reset': 1764000800000,
      'u-m-single-synced': 1764000550000,
      'u-m-single-zero': 1764000700000,
    });
  });

  test('账本记下 l1/manga 与计数', () {
    final Map<String, Object?> row = readDatabase(
      dbPath,
      (sqlite3.Database db) => Map<String, Object?>.of(
        db
            .select(
              'SELECT kind, detail_json FROM schema_migration_segments '
              "WHERE segment_id = 'l1/manga'",
            )
            .first,
      ),
    );
    expect(row['kind'], 'db');
    expect(
      row['detail_json'],
      allOf(
        contains('"moved":4'),
        contains('"dropped":4'),
        contains('"normalized":4'),
        contains('"viewed":8'),
        contains('"deleted":8'),
      ),
    );
  });
}
