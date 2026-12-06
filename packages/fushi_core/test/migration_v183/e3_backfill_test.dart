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

  test('无归属视频行按最长根归属；CUE 整轨共用文件按运行期同一选法挑代表曲目', () async {
    final Directory own = Directory(p.join(dir.path, 'unowned'))..createSync();
    final String ownPath = materializeFixture(ReleaseFixture.v182, own);
    final sqlite3.Database seed = sqlite3.sqlite3.open(ownPath);
    try {
      void insertVideo(String uid, String path, {String? playlistJson}) =>
          seed.execute(
            'INSERT INTO video_books (book_uid, title, video_path, '
            'playlist_json, source_id) VALUES (?, ?, ?, ?, NULL)',
            <Object?>[uid, uid, path, playlistJson],
          );
      insertVideo('v-unowned-outer', r'D:\Media\Anime\Loose\a.mkv');
      insertVideo('v-unowned-inner', r'D:\Media\Anime\Movies\b.mkv');
      insertVideo(
        'v-unowned-span',
        r'D:\Media\Anime\Span\c1.mkv',
        playlistJson:
            r'[{"title":"1","path":"D:\\Media\\Anime\\Span\\c1.mkv"},'
            r'{"title":"2","path":"D:\\Media\\Anime\\Movies\\c2.mkv"}]',
      );
      // CUE 整轨：两首共用一个文件，track_uid 小的那首已软删——代表曲目取未软删的那首，
      // 成员行在场（与运行期 `musicSourceMemberPrefers` 同一选法）。
      void insertTrack(String uid, {int? deletedAt}) => seed.execute(
        'INSERT INTO music_tracks (track_uid, source_id, path, title, '
        'file_mtime_at, file_size, added_at, deleted_at) '
        'VALUES (?, 3, ?, ?, 1763000000000, 1000, 1764000000000, ?)',
        <Object?>[uid, r'D:\Music\Live\cue.flac', uid, deletedAt],
      );
      insertTrack('a-cue-1', deletedAt: 1764000900000);
      insertTrack('b-cue-2');
    } finally {
      seed.close();
    }
    await openWithCurrentCode(own);

    expect(
      readDatabase(
        ownPath,
        (sqlite3.Database db) => <List<Object?>>[
          for (final sqlite3.Row row in db.select(
            'SELECT source_id, rel_path, media_uid FROM source_entries '
            "WHERE media_uid LIKE 'v-unowned-%' ORDER BY source_id, rel_path",
          ))
            <Object?>[row['source_id'], row['rel_path'], row['media_uid']],
        ],
      ),
      <List<Object?>>[
        <Object?>[1, 'Loose/a.mkv', 'v-unowned-outer'],
        <Object?>[1, 'Span/c1.mkv', 'v-unowned-span'],
        <Object?>[7, 'b.mkv', 'v-unowned-inner'],
        <Object?>[7, 'c2.mkv', 'v-unowned-span'],
      ],
    );
    expect(
      readDatabase(
        ownPath,
        (sqlite3.Database db) => <List<Object?>>[
          for (final sqlite3.Row row in db.select(
            'SELECT media_uid, state FROM source_entries '
            "WHERE source_id = 3 AND rel_path = 'Live/cue.flac'",
          ))
            <Object?>[row['media_uid'], row['state']],
        ],
      ),
      <List<Object?>>[
        <Object?>['b-cue-2', 'present'],
      ],
    );
  });

  test('musicSourceMemberPrefers：未软删优先，其次 track_uid 小的', () {
    expect(
      musicSourceMemberPrefers(
        (trackUid: 'b', softDeleted: false),
        (trackUid: 'a', softDeleted: true),
      ),
      isTrue,
    );
    expect(
      musicSourceMemberPrefers(
        (trackUid: 'a', softDeleted: true),
        (trackUid: 'b', softDeleted: false),
      ),
      isFalse,
    );
    expect(
      musicSourceMemberPrefers(
        (trackUid: 'a', softDeleted: false),
        (trackUid: 'b', softDeleted: false),
      ),
      isTrue,
    );
    expect(
      musicSourceMemberPrefers(
        (trackUid: 'b', softDeleted: true),
        (trackUid: 'a', softDeleted: true),
      ),
      isFalse,
    );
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

  test('日志键 / 孤儿键超过 SQLite 绑定变量上限时照样升级、键清零（deletePrefs 自己分块）', () async {
    // v182 `BookSourceIndex.journal` 每认领一卷写一个键、整轮 save 才清：超大书库首扫中途被
    // 杀就会留下几万个日志键；已删来源的孤儿键同理。数量取过 SQLite 默认上限 32766。
    const int bulk = 33000;
    final Directory big = Directory(p.join(dir.path, 'bulk'))..createSync();
    final String bigPath = materializeFixture(ReleaseFixture.v182, big);
    final sqlite3.Database seed = sqlite3.sqlite3.open(bigPath);
    try {
      for (final String prefix in <String>[
        'media_source_scan_index_2~bulk/', // 在册来源 2 的日志键
        'media_source_scan_index_999~bulk/', // 已删来源的孤儿键
      ]) {
        seed.execute(
          'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n '
          'WHERE i < ?) INSERT INTO preferences (key, value, updated_at) '
          "SELECT ? || i || '.epub', 's:{}', 1764000010000 FROM n",
          <Object?>[bulk, prefix],
        );
      }
    } finally {
      seed.close();
    }
    await openWithCurrentCode(big);

    expect(readUserVersion(bigPath), kFushiDbSchemaVersion);
    expect(
      readDatabase(
        bigPath,
        (sqlite3.Database db) => db
            .select(
              'SELECT count(*) AS n FROM preferences '
              "WHERE key LIKE 'media_source_scan_index_%'",
            )
            .first['n'],
      ),
      0,
    );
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
