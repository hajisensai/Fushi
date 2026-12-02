import 'dart:io';

import 'package:fushi_core/src/database/migrations/v183/f5b_state.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/v182_state_key_families.dart';

/// F5b（设计 §10.1 第 3 条）回填金样：v182 发版 fixture 升到 v183 后，状态键族逐族落进
/// P0 定的专用表，旧键在 `preferences` 与 `profile_settings` 里一行不剩。
///
/// 冲突口径（拍板台 `design-b3-f5b-backup-sync` 的代拍）：当前 Profile（live 偏好）的值胜；
/// 其它 Profile 的快照只补空缺；带戳四字段补空缺时取戳最新的快照。解不出来的行计入
/// `dropped` 并照删（不留半搬状态）。
void main() {
  late Directory dir;
  late String dbPath;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('f5b_backfill_');
    dbPath = materializeFixture(ReleaseFixture.v182, dir);
    // 种子之外补几行，钉住快照补空缺 / 当前 Profile 胜 / 坏行丢弃三条口径。
    final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath);
    try {
      raw.execute('''
        INSERT INTO profile_settings (id, profile_id, category, key, value) VALUES
          (900, 2, 'pref', 'video_speed_r-remote1', 'd:2.0'),
          (901, 2, 'pref', 'video_remote_delay_r-remote2', 'i:500'),
          (902, 2, 'pref', 'video_remote_delay_at_r-remote2', 'i:1764000500000'),
          (903, 2, 'pref', 'video_remote_delay_r-remote1', 'i:999'),
          (904, 2, 'pref', 'video_remote_delay_at_r-remote1', 'i:1764000999999'),
          (905, 2, 'pref', 'tts_resume_b-other', 's:{"s":2,"m":7,"o":0,"k":"k2"}')
      ''');
      raw.execute('''
        INSERT INTO preferences (key, value, updated_at) VALUES
          ('video_orientation::v-win-local-bad', 's:sideways', 1764000390000)
      ''');
    } finally {
      raw.close();
    }
    await openWithCurrentCode(dir);
  });

  tearDownAll(() => deleteTempDir(dir));

  List<Map<String, Object?>> rows(String sql) => readDatabase(
    dbPath,
    (sqlite3.Database db) => <Map<String, Object?>>[
      for (final sqlite3.Row r in db.select(sql)) <String, Object?>{...r},
    ],
  );

  Map<String, Object?> one(String sql) {
    final List<Map<String, Object?>> got = rows(sql);
    expect(got, hasLength(1), reason: sql);
    return got.single;
  }

  test('生产判据覆盖 v182 每个状态键族（不漏族）', () {
    for (final V182StateKeyFamily family in kV182StateKeyFamilies) {
      expect(
        kF5bStateFamilies.any(
          (F5bStateFamily f) =>
              family.prefix.startsWith(f.prefix) &&
              f.table.split(' / ').contains(family.table),
        ),
        isTrue,
        reason: '${family.prefix} → ${family.table}',
      );
    }
  });

  test('旧键在 preferences / profile_settings 一行不剩', () {
    for (final F5bStateFamily f in kF5bStateFamilies) {
      final String like = '${f.prefix.replaceAll('_', r'\_')}%';
      expect(
        rows("SELECT key FROM preferences WHERE key LIKE '$like' ESCAPE '\\'"),
        isEmpty,
        reason: f.prefix,
      );
      expect(
        rows(
          "SELECT key FROM profile_settings WHERE key LIKE '$like' ESCAPE '\\'",
        ),
        isEmpty,
        reason: f.prefix,
      );
    }
  });

  test('逐条视频播放设置：带戳四字段 + 音量 / 倍速 / 方向 / 弹幕', () {
    final Map<String, Object?> r1 = one(
      "SELECT * FROM video_playback_settings WHERE video_uid = 'r-remote1'",
    );
    expect(r1['delay_ms'], 120, reason: '当前 Profile 的值胜过戳更新的快照');
    expect(r1['delay_at'], 1764000390000);
    expect(r1['audio_track_id'], '2');
    expect(r1['audio_track_at'], 1764000390000);
    expect(r1['secondary_subtitle'], 'embedded:3');
    expect(r1['secondary_subtitle_at'], 1764000390000);
    expect(r1['secondary_delay_ms'], -80, reason: 'v182 存字符串，搬成整数');
    expect(r1['secondary_delay_at'], 1764000390000);
    expect(r1['speed'], 2.0, reason: '当前 Profile 没有的字段由快照补');

    final Map<String, Object?> r2 = one(
      "SELECT * FROM video_playback_settings WHERE video_uid = 'r-remote2'",
    );
    expect(r2['secondary_delay_ms'], isNull, reason: '空串 = 显式清除');
    expect(r2['secondary_delay_at'], 1764000395000, reason: '清除的戳要留着');
    expect(r2['delay_ms'], 500, reason: '带戳字段的空缺由快照补');
    expect(r2['delay_at'], 1764000500000);

    final Map<String, Object?> local = one(
      "SELECT * FROM video_playback_settings WHERE video_uid = 'v-win-local'",
    );
    expect(local['volume'], 0.65, reason: '快照里的 0.3 不覆盖当前 Profile');
    expect(local['speed'], 1.5);
    expect(local['orientation'], 'portrait');

    expect(
      one(
        "SELECT danmaku_episode_id FROM video_playback_settings "
        "WHERE video_uid = 'v-src-ep'",
      )['danmaku_episode_id'],
      1234,
    );
    expect(
      rows(
        "SELECT * FROM video_playback_settings "
        "WHERE video_uid = 'v-win-local-bad'",
      ),
      isEmpty,
      reason: '方向值解不出来的行丢弃',
    );
  });

  test('系列音量 / 倍速', () {
    final Map<String, Object?> c = one(
      'SELECT * FROM video_collection_playback_settings WHERE collection_id = 1',
    );
    expect(c['volume'], 0.8);
    expect(c['speed'], 1.25);
  });

  test('覆盖并集（视频含按集身份、音乐）', () {
    expect(
      rows(
        'SELECT media_type, media_uid, coverage_json FROM media_play_coverage '
        'ORDER BY media_type, media_uid',
      ),
      <Map<String, Object?>>[
        <String, Object?>{
          'media_type': 'music',
          'media_uid': 't-live',
          'coverage_json': '[[0,30000],[45000,90000]]',
        },
        <String, Object?>{
          'media_type': 'video',
          'media_uid': 'r-remote2#ep3',
          'coverage_json': '[[0,42000]]',
        },
        <String, Object?>{
          'media_type': 'video',
          'media_uid': 'v-win-local',
          'coverage_json': '[[0,600000],[1200000,1800000]]',
        },
      ],
    );
  });

  test('TTS 断点（快照补当前 Profile 没有的书）', () {
    final Map<String, Object?> live = one(
      "SELECT * FROM tts_resume_points WHERE book_key = 'b-win-epub'",
    );
    expect(live['section'], 1);
    expect(live['match_start'], 120);
    expect(live['offset_ms'], 2500);
    expect(live['audio_key'], 'tts-audio-key-1');
    final Map<String, Object?> other = one(
      "SELECT * FROM tts_resume_points WHERE book_key = 'b-other'",
    );
    expect(other['section'], 2);
    expect(other['audio_key'], 'k2');
  });

  test('番剧日历缓存 / 更新检查时刻 / 跨页配对 / galgame 两族', () {
    final Map<String, Object?> airing = one(
      'SELECT * FROM airing_calendar_cache',
    );
    expect(airing['signature'], '1763856000|ids:21,9253');
    expect(airing['fetched_at'], 1764000000000);
    expect(airing['episodes_json'], startsWith('[{"mediaId":21'));

    expect(
      rows(
        'SELECT feed_kind, last_checked_at FROM update_feed_checks '
        'ORDER BY feed_kind',
      ),
      <Map<String, Object?>>[
        <String, Object?>{
          'feed_kind': 'appRelease',
          'last_checked_at': 1764000100000,
        },
        <String, Object?>{
          'feed_kind': 'videoEpisode',
          'last_checked_at': 1764000000000,
        },
      ],
    );

    expect(
      one(
        "SELECT matches_json FROM epub_spread_cache WHERE book_id = 'b-win-epub'",
      )['matches_json'],
      '{"0":true,"2":false}',
    );
    expect(
      one(
        'SELECT exe_key, memory_json FROM galgame_capture_memories',
      )['exe_key'],
      r'd:\games\vn\vn.exe',
    );
    expect(
      one(
        'SELECT exe_key, profile_json FROM galgame_lookup_surfaces',
      )['exe_key'],
      r'd:\games\vn\vn.exe',
    );
  });
}
