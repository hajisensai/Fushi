// v183 `h1/progress` 段（第 3 批 H1，设计 §3.6）：v182 的视频进度三处来源——`video_books`
// 的三列、`preferences` 里的远端断点 / 看完镜像 / 片长键、各 Profile 快照里的同名键——
// 按戳合并进 `video_progress` 一张表；旧键删净、旧列删掉，读模型视图与插入触发器建好。
//
// 期望值逐条按 v182 fixture 种子（`fixtures/v182_release.sql`）手算，不从实现里抄。
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';

typedef _Progress = ({
  int positionMs,
  int positionAt,
  int? durationMs,
  int? completedAt,
  int completedStampAt,
});

Map<(String, int), _Progress> _readProgress(sqlite3.Database db) =>
    <(String, int), _Progress>{
      for (final sqlite3.Row r in db.select(
        'SELECT * FROM video_progress ORDER BY video_uid, episode_index',
      ))
        (r['video_uid'] as String, r['episode_index'] as int): (
          positionMs: r['position_ms'] as int,
          positionAt: r['position_at'] as int,
          durationMs: r['duration_ms'] as int?,
          completedAt: r['completed_at'] as int?,
          completedStampAt: r['completed_stamp_at'] as int,
        ),
    };

void main() {
  late Directory tmp;
  late String dbPath;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_h1_progress_');
    dbPath = materializeFixture(ReleaseFixture.v182, tmp);
    await openWithCurrentCode(tmp);
  });

  tearDownAll(() => deleteTempDir(tmp));

  test('本机行、preferences、各 Profile 快照按戳合并（严格较新者胜，平局保留先到的）', () {
    final Map<(String, int), _Progress> rows = readDatabase(
      dbPath,
      _readProgress,
    );

    // 本机行 3600000@…600000 被 preferences 里更新的 3700000@…650000 盖过；看完时刻
    // 由 drift 的秒口径换成毫秒，戳取看完时刻。
    expect(rows[('v-win-local', 0)], (
      positionMs: 3700000,
      positionAt: 1764000650000,
      durationMs: null,
      completedAt: 1764000600000,
      completedStampAt: 1764000600000,
    ));
    // 平局（同戳 …700000）保留先到的本机行 45000，不让 preferences 的 1000 顶替。
    expect(rows[('v-src-playlist', 0)]?.positionMs, 45000);
    expect(rows[('v-src-playlist', 0)]?.positionAt, 1764000700000);
    // 没有戳的本机断点原样搬（戳 0 = 时刻未知）。
    expect(rows[('v-src-ep', 0)]?.positionMs, 90000);
    expect(rows[('v-src-ep', 0)]?.positionAt, 0);
    expect(rows[('v-http', 0)]?.positionMs, 15000);
    expect(rows[('v-http', 0)]?.positionAt, 1764000800000);

    // 远端视频（本机没有行）：preferences 300000@…350000、Profile 1 290000@…340000、
    // Profile 2 310000@…400000 → Profile 2 最新。看完镜像与片长来自 preferences。
    expect(rows[('r-remote1', 0)], (
      positionMs: 310000,
      positionAt: 1764000400000,
      durationMs: 1440000,
      completedAt: 1764000370000,
      completedStampAt: 1764000370000,
    ));
    // `#ep3` 拆成集号 3；Profile 2 的旧值（…100000）不顶替 preferences 的 …360000。
    expect(rows[('r-remote2', 3)]?.positionMs, 42000);
    expect(rows[('r-remote2', 3)]?.positionAt, 1764000360000);
    // 显式取消看完（值 0）比 Profile 2 的旧看完标记新：看完为 null，戳保留。
    expect(rows[('r-remote2', 0)], (
      positionMs: 0,
      positionAt: 0,
      durationMs: null,
      completedAt: null,
      completedStampAt: 1764000380000,
    ));
  });

  test('每个本机视频行都有 (uid, 0) 进度行，视图与 video_books 一一对应', () {
    readDatabase(dbPath, (sqlite3.Database db) {
      final int books =
          db.select('SELECT COUNT(*) AS n FROM video_books').first['n'] as int;
      final int missing =
          db
                  .select(
                    'SELECT COUNT(*) AS n FROM video_books b WHERE NOT EXISTS '
                    '(SELECT 1 FROM video_progress p WHERE p.video_uid = '
                    'b.book_uid AND p.episode_index = 0)',
                  )
                  .first['n']
              as int;
      final int viewRows =
          db.select('SELECT COUNT(*) AS n FROM video_book_entries').first['n']
              as int;
      expect(books, greaterThan(0));
      expect(missing, 0);
      expect(viewRows, books);
      final sqlite3.Row local = db
          .select(
            "SELECT last_position_ms, last_played_at, completed_at, duration_ms "
            "FROM video_book_entries WHERE book_uid = 'v-win-local'",
          )
          .single;
      expect(local['last_position_ms'], 3700000);
      expect(local['last_played_at'], 1764000650000);
      // 视图把毫秒投影回 drift DateTime 的秒口径。
      expect(local['completed_at'], 1764000600);
      final sqlite3.Row nested = db
          .select(
            'SELECT last_position_ms, last_played_at FROM video_book_entries '
            "WHERE book_uid = 'v-src-nested'",
          )
          .single;
      // 没有断点的行不留观看时刻。
      expect(nested['last_position_ms'], 0);
      expect(nested['last_played_at'], isNull);
    });
  });

  test('退役键在 preferences 与各 Profile 快照里删净，别的键不动', () {
    readDatabase(dbPath, (sqlite3.Database db) {
      for (final String table in <String>['preferences', 'profile_settings']) {
        for (final String prefix in <String>[
          'video_remote_position_',
          'video_remote_completed_',
          'video_duration_ms_',
        ]) {
          final int n =
              db.select(
                    'SELECT COUNT(*) AS n FROM $table WHERE '
                    'substr(key, 1, ?) = ?',
                    <Object?>[prefix.length, prefix],
                  ).first['n']
                  as int;
          expect(n, 0, reason: '$table 里还有 $prefix*');
        }
      }
      expect(
        db.select(
          "SELECT 1 FROM profile_settings WHERE key = 'download_save_root'",
        ),
        isNotEmpty,
      );
    });
  });

  test('video_books 的三列删掉，插入触发器补零值进度行（已有的进度不动）', () {
    readDatabase(dbPath, (sqlite3.Database db) {
      final Set<String> columns = <String>{
        for (final sqlite3.Row r in db.select(
          "SELECT name FROM pragma_table_info('video_books')",
        ))
          r['name'] as String,
      };
      expect(
        columns.intersection(<String>{
          'last_position_ms',
          'last_played_at',
          'completed_at',
        }),
        isEmpty,
      );
      expect(
        db.select(
          "SELECT 1 FROM sqlite_master WHERE type = 'trigger' AND name = ?",
          <Object?>[kVideoBookProgressRowTriggerName],
        ),
        isNotEmpty,
      );
    });
    final sqlite3.Database db = sqlite3.sqlite3.open(dbPath);
    try {
      db.execute(
        "INSERT INTO video_books (book_uid, title, video_path, current_episode, "
        "delay_ms) VALUES ('h1-new', 'New', '/v/new.mkv', 0, 0)",
      );
      // 远端看过、后来下载入库：同 uid 的进度原样接上。
      db.execute(
        "INSERT INTO video_books (book_uid, title, video_path, current_episode, "
        "delay_ms) VALUES ('r-remote1', 'Remote', '/v/r1.mkv', 0, 0)",
      );
      final Map<(String, int), _Progress> rows = _readProgress(db);
      expect(rows[('h1-new', 0)], (
        positionMs: 0,
        positionAt: 0,
        durationMs: null,
        completedAt: null,
        completedStampAt: 0,
      ));
      expect(rows[('r-remote1', 0)]?.positionMs, 310000);
    } finally {
      db.close();
    }
  });
}
