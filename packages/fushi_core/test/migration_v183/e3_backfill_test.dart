import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';

/// v183 E3（设计 §3.3）：v182 的扫描索引偏好与视频 / 音乐库行回填成来源成员表
/// `source_entries`，旧索引键搬完即删。
///
/// 夹具 `v182_release.sql` 里：书来源 2 的快照 + 两条日志覆盖（一条空覆盖、一条负向）、
/// 漫画 6 / 有声书 5 / 游戏 4 的快照、视频来源 1 与嵌套在它下面的视频来源 7、音乐来源 3
/// 的一条在库曲目与一条软删曲目。
void main() {
  late Directory dir;
  late String dbPath;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('fushi_v183_e3_');
    dbPath = materializeFixture(ReleaseFixture.v182, dir);
    await openWithCurrentCode(dir);
  });

  tearDownAll(() => deleteTempDir(dir));

  List<Map<String, Object?>> entries() => readDatabase(
    dbPath,
    (sqlite3.Database db) => <Map<String, Object?>>[
      for (final sqlite3.Row row in db.select(
        'SELECT source_id, rel_path, entry_role, media_type, media_uid, '
        'unit_signature, content_fp, size_bytes, mtime_ms, state, '
        'first_missing_at, last_seen_scan_id '
        'FROM source_entries ORDER BY source_id, rel_path',
      ))
        Map<String, Object?>.of(row),
    ],
  );

  Map<String, Object?> primary(
    int sourceId,
    String rel,
    String type,
    String uid, {
    String? signature,
    int? size,
    int? mtime,
    String state = 'present',
    int? firstMissingAt,
  }) => <String, Object?>{
    'source_id': sourceId,
    'rel_path': rel,
    'entry_role': 'primary',
    'media_type': type,
    'media_uid': uid,
    'unit_signature': signature,
    'content_fp': null,
    'size_bytes': size,
    'mtime_ms': mtime,
    'state': state,
    'first_missing_at': firstMissingAt,
    'last_seen_scan_id': null,
  };

  Map<String, Object?> rejected(int sourceId, String rel, String fp) =>
      <String, Object?>{
        'source_id': sourceId,
        'rel_path': rel,
        'entry_role': 'rejected',
        'media_type': 'book',
        'media_uid': null,
        'unit_signature': null,
        'content_fp': fp,
        'size_bytes': null,
        'mtime_ms': null,
        'state': 'present',
        'first_missing_at': null,
        'last_seen_scan_id': null,
      };

  test('各种类的成员逐行回填', () {
    expect(entries(), <Map<String, Object?>>[
      // 视频来源 1：本来源的行认根下全部成员（合集里落在嵌套来源 7 下的那集也算）；
      // 外部路径、content://、http(s) 与别的来源的行不算。
      primary(1, 'Movies/movie.mkv', 'video', 'v-src-playlist'),
      primary(1, 'Show/S01E01.mkv', 'video', 'v-src-ep'),
      primary(1, 'Show/S01E02.mkv', 'video', 'v-src-playlist'),
      primary(1, 'Show/S01E03.mkv', 'video', 'v-src-playlist'),
      // 书：快照认领 + 签名；空日志覆盖不删认领（v182 日志只记「有」）；负向表里
      // 没被认领的（含日志新增的）→ rejected。
      primary(2, 'Novel/a.epub', 'book', 'u-b-src-epub', signature: 'sig-a'),
      rejected(2, 'Novel/b.epub', 'fp-b'),
      rejected(2, 'Novel/notes.epub', 'fp-notes'),
      primary(2, 'Novel/old.epub', 'book', 'u-gone'),
      // 音乐：在库曲目 present（带大小 / 修改时刻）；软删曲目 missing，缺失起点 = deleted_at。
      primary(
        3,
        'Album/01.flac',
        'music',
        't-live',
        size: 31457280,
        mtime: 1763000000000,
      ),
      primary(
        3,
        'Album/02.flac',
        'music',
        't-deleted',
        size: 30457280,
        mtime: 1763000000000,
        state: 'missing',
        firstMissingAt: 1764000900000,
      ),
      primary(4, 'VN', 'game', 'g-1'),
      primary(
        5,
        'MangaDrama',
        'audiobook',
        'm-audio-manga',
        signature: 'sig-md',
      ),
      primary(6, 'Vol1.cbz', 'manga', 'u-m-local'),
      // 嵌套来源 7 的行归 7。
      primary(7, 'movie2.mkv', 'video', 'v-src-nested'),
    ]);
  });

  test('旧扫描索引键（快照与日志，两张偏好表）搬完即删', () {
    for (final String table in <String>['preferences', 'profile_settings']) {
      expect(
        readDatabase(
          dbPath,
          (sqlite3.Database db) => db
              .select(
                'SELECT count(*) AS n FROM $table '
                "WHERE key LIKE 'media_source_scan_index_%'",
              )
              .first['n'],
        ),
        0,
        reason: table,
      );
    }
  });

  test('写入旧键族被拒（退役登记）', () {
    expect(isV183RetiredPrefKey('media_source_scan_index_2'), isTrue);
    expect(isV183RetiredPrefKey('media_source_scan_index_2~a.epub'), isTrue);
  });

  test('迁移结果可重放：同一夹具再迁一次，成员表逐行相同', () async {
    final Directory again = Directory(p.join(dir.path, 'again'))..createSync();
    final String againPath = materializeFixture(ReleaseFixture.v182, again);
    await openWithCurrentCode(again);
    expect(
      readDatabase(
        againPath,
        (sqlite3.Database db) => <Map<String, Object?>>[
          for (final sqlite3.Row row in db.select(
            'SELECT * FROM source_entries ORDER BY source_id, rel_path',
          ))
            Map<String, Object?>.of(row),
        ],
      ),
      readDatabase(
        dbPath,
        (sqlite3.Database db) => <Map<String, Object?>>[
          for (final sqlite3.Row row in db.select(
            'SELECT * FROM source_entries ORDER BY source_id, rel_path',
          ))
            Map<String, Object?>.of(row),
        ],
      ),
    );
  });
}
