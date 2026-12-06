import 'dart:convert';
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
///
/// `video_books` 上与 `video_playback_settings` 重复的四列（调轴 / 音轨 / 副字幕源 / 副字幕
/// 调轴）同段并进表再删列，逐字段取 v182 对外生效的那一份、戳沿用表里的：主合集该字段有
/// 系列值且偏好带戳时取偏好（系列写入镜像进成员偏好、不改成员行）；其余取行值——偏好里
/// 带戳的旧值（换数据根 / 搬移整理只改了行）不能胜出。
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
      // 第三个 Profile：两份快照之间，带戳字段逐字段取戳最新的那份；不带戳的字段按
      // Profile id 升序取第一份。
      raw.execute('''
        INSERT INTO profiles (id, name, uid, created_at, updated_at) VALUES
          (3, 'Third', '0193a000-0000-7000-8000-00000000000c', 1764000000000,
           1764000000000)
      ''');
      raw.execute('''
        INSERT INTO profile_settings (id, profile_id, category, key, value) VALUES
          (910, 2, 'pref', 'video_remote_delay_r-remote3', 'i:10'),
          (911, 2, 'pref', 'video_remote_delay_at_r-remote3', 'i:1764000000100'),
          (912, 2, 'pref', 'video_remote_audio_track_r-remote3', 's:a2'),
          (913, 2, 'pref', 'video_remote_audio_track_at_r-remote3', 'i:1764000000900'),
          (914, 2, 'pref', 'video_speed_r-remote3', 'd:1.1'),
          (920, 3, 'pref', 'video_remote_delay_r-remote3', 'i:30'),
          (921, 3, 'pref', 'video_remote_delay_at_r-remote3', 'i:1764000000300'),
          (922, 3, 'pref', 'video_remote_audio_track_r-remote3', 's:a3'),
          (923, 3, 'pref', 'video_remote_audio_track_at_r-remote3', 'i:1764000000200'),
          (924, 3, 'pref', 'video_speed_r-remote3', 'd:1.3')
      ''');
      raw.execute('''
        INSERT INTO preferences (key, value, updated_at) VALUES
          ('video_orientation::v-win-local-bad', 's:sideways', 1764000390000),
          ('video_remote_audio_track_v-win-local', 's:5', 1764000800000),
          ('video_remote_audio_track_at_v-win-local', 'i:1764000800000',
           1764000800000),
          ('video_remote_secondary_subtitle_v-win-local',
           's:C:\\Users\\fx\\Documents\\Fushi\\video_subtitles\\v-win-local.sub.ass',
           1764000700000),
          ('video_remote_secondary_subtitle_at_v-win-local', 'i:1764000700000',
           1764000700000),
          ('video_remote_secondary_delay_v-win-local', 's:-40', 1764000710000),
          ('video_remote_secondary_delay_at_v-win-local', 'i:1764000710000',
           1764000710000)
      ''');
      // v182 换数据根（`_rebaseVideoBooks`）/ 搬移整理（`remapVideoBookPaths`）只改写行上的
      // 副字幕路径，不碰带戳偏好：行是新路径，偏好里留着旧路径和戳。
      raw.execute(
        "UPDATE video_books SET secondary_subtitle_source = "
        r"'D:\FushiData\video_subtitles\v-win-local.sub.ass' "
        "WHERE book_uid = 'v-win-local'",
      );
      // 遗留书签（`bookmarks_<旧 bookKey>`，v182 打开书签时才惰性迁）：v183 一次并进
      // bookmarks。b-win-epub 表里已有一条与遗留重复的书签；b-win-case 只在 Profile 2 的
      // 快照里；gone-book 的书已不在库；第四个是解不出的值。
      raw.execute('''
        INSERT INTO bookmarks (book_uid, section_index, norm_char_offset, label,
          created_at, book_title, page_in_chapter, total_pages_in_chapter,
          char_offset, chapter_key) VALUES
          ('u-b-win-epub', 1, 100, 'already', 1767225600000, 'Win Book', NULL,
           NULL, -1, NULL)
      ''');
      raw.execute(r'''
        INSERT INTO preferences (key, value, updated_at) VALUES
          ('bookmarks_b-win-epub',
           '[{"sectionIndex":1,"normCharOffset":100,"label":"dup","createdAt":"2026-01-01T00:00:00.000Z"},{"sectionIndex":2,"normCharOffset":250,"label":"legacy","createdAt":"2026-01-02T00:00:00.000Z","bookKey":"b-win-epub","bookTitle":"Win Book","pageInChapter":3,"totalPagesInChapter":9},{"label":"broken"}]',
           1767312000000),
          ('bookmarks_gone-book',
           '[{"sectionIndex":0,"normCharOffset":0,"label":"x","createdAt":"2026-01-01T00:00:00.000Z"}]',
           1767312000000),
          ('bookmarks_b-ext-epub', 'not json', 1767312000000)
      ''');
      raw.execute(r'''
        INSERT INTO profile_settings (id, profile_id, category, key, value) VALUES
          (930, 2, 'pref', 'bookmarks_b-win-case',
           's:[{"sectionIndex":4,"normCharOffset":40,"label":"snap","createdAt":"2026-01-01T00:00:00.000Z"}]')
      ''');
      // 一条行上设过调轴、却没有任何偏好键的本地视频：并列时建表行。
      raw.execute(
        "UPDATE video_books SET delay_ms = -300 WHERE book_uid = 'v-src-playlist'",
      );
      // 合集成员：v182 的系列写入（updateCollection*）只改系列列，并把（系列值, T）镜像
      // 进每个成员的带戳偏好；成员行上还是旧的逐集值（0 / NULL）。v-src-nested 进合集 1，
      // 三个有系列级的字段都设过系列值。
      raw.execute(
        "UPDATE media_collections SET subtitle_delay_ms = 500, "
        "audio_track_id = 'jpn', secondary_subtitle_delay_ms = -120 "
        'WHERE id = 1',
      );
      raw.execute('''
        INSERT INTO media_collection_items (collection_id, media_type, entry_key,
          sort_index, pinned_by_user) VALUES (1, 'video', 'v-src-nested', 2, 0)
      ''');
      raw.execute('''
        INSERT INTO preferences (key, value, updated_at) VALUES
          ('video_remote_delay_v-src-nested', 'i:500', 1764000600000),
          ('video_remote_delay_at_v-src-nested', 'i:1764000600000', 1764000600000),
          ('video_remote_audio_track_v-src-nested', 's:jpn', 1764000600000),
          ('video_remote_audio_track_at_v-src-nested', 'i:1764000600000',
           1764000600000),
          ('video_remote_secondary_delay_v-src-nested', 's:-120', 1764000600000),
          ('video_remote_secondary_delay_at_v-src-nested', 'i:1764000600000',
           1764000600000)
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
    expect(
      local['volume_at'],
      1764000390000,
      reason: '活值的修改时刻搬成字段戳（设置同步的 LWW 依据，BUG-5780），不拿迁移时刻冒充',
    );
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

  test('多份 Profile 快照：带戳字段逐字段取戳最新，不带戳字段取 id 最小', () {
    final Map<String, Object?> r3 = one(
      "SELECT * FROM video_playback_settings WHERE video_uid = 'r-remote3'",
    );
    expect(r3['delay_ms'], 30, reason: 'Profile 3 的调轴戳更新');
    expect(r3['delay_at'], 1764000000300);
    expect(r3['audio_track_id'], 'a2', reason: 'Profile 2 的音轨戳更新');
    expect(r3['audio_track_at'], 1764000000900);
    expect(r3['speed'], 1.1, reason: '不带戳的字段按 Profile id 升序取第一份');
  });

  test('video_books 四列并进逐条播放设置后删列', () {
    final Map<String, Object?> local = one(
      "SELECT * FROM video_playback_settings WHERE video_uid = 'v-win-local'",
    );
    expect(local['delay_ms'], 250, reason: '没有偏好的字段取行值');
    expect(local['delay_at'], 0);
    expect(
      local['audio_track_id'],
      '1',
      reason: 'v182 本机播放读的是行值；偏好里带戳的另一个值从没生效过，不能胜出',
    );
    expect(local['audio_track_at'], 1764000800000, reason: '戳沿用表里的');
    expect(
      local['secondary_subtitle'],
      r'fushi-ext:D:\FushiData\video_subtitles\v-win-local.sub.ass',
      reason:
          '换数据根 / 搬移整理只改了行：取行里的新路径，偏好里的旧路径不胜出；'
          '随后 d2/video_playback_settings 段换成库内形态（夹具没登记该根）',
    );
    expect(local['secondary_subtitle_at'], 1764000700000, reason: '戳沿用表里的');
    expect(
      local['secondary_delay_ms'],
      isNull,
      reason: '行上的 NULL（跟随主字幕）也是 v182 生效的值，照搬',
    );
    expect(local['secondary_delay_at'], 1764000710000);
    expect(local['volume'], 0.65, reason: '同一行上偏好搬来的字段不受影响');

    final Map<String, Object?> playlist = one(
      "SELECT * FROM video_playback_settings WHERE video_uid = 'v-src-playlist'",
    );
    expect(playlist['delay_ms'], -300, reason: '没有表行但行上设过值的视频建行');
    expect(playlist['delay_at'], 0);
    expect(
      playlist['audio_track_id'],
      isNull,
      reason: '合集有系列值但偏好无戳：取行值，读口的「系列 ?? 表值」基底照样得系列值',
    );

    final Map<String, Object?> member = one(
      "SELECT * FROM video_playback_settings WHERE video_uid = 'v-src-nested'",
    );
    expect(
      member['delay_ms'],
      500,
      reason: '主合集有系列值且偏好带戳：取偏好（系列值的镜像），不取成员行上的旧值 0',
    );
    expect(member['delay_at'], 1764000600000);
    expect(member['audio_track_id'], 'jpn');
    expect(member['audio_track_at'], 1764000600000);
    expect(member['secondary_delay_ms'], -120);
    expect(member['secondary_delay_at'], 1764000600000);

    expect(
      one(
        "SELECT delay_ms FROM video_playback_settings WHERE video_uid = 'v-src-ep'",
      )['delay_ms'],
      isNull,
      reason: '行列缺省 0 记为 NULL（读口 ?? 0，同义）',
    );

    final Set<String> columns = <String>{
      for (final Map<String, Object?> r in rows(
        "SELECT name FROM pragma_table_info('video_books')",
      ))
        r['name']! as String,
    };
    for (final (String column, _, _) in kF5bDroppedVideoBookColumns) {
      expect(columns, isNot(contains(column)), reason: 'video_books.$column');
    }
  });

  test('段账本记下 dropped 计数', () {
    final Map<String, Object?> ledger = one(
      "SELECT detail_json FROM schema_migration_segments "
      "WHERE segment_id = 'f5b/state'",
    );
    final Map<String, Object?> detail =
        jsonDecode(ledger['detail_json']! as String) as Map<String, Object?>;
    expect(detail['dropped'], <String, Object?>{
      'video_orientation::': 1,
      // 书签：解不出的一条、书已不在库的一键、整值不是 JSON 的一键。
      'bookmarks_': 3,
    });
    expect(
      (detail['moved']! as Map<String, Object?>)['video_playback_settings'],
      isPositive,
    );
    expect(detail['video_books_merged'], isPositive);
  });

  test('遗留 bookmarks_ 一次并进书签表：按 epub_books.book_key 找 uid，逐条去重', () {
    expect(
      rows(
        'SELECT book_uid, section_index, norm_char_offset, label, created_at, '
        'book_title, page_in_chapter, total_pages_in_chapter, char_offset '
        'FROM bookmarks ORDER BY book_uid, created_at',
      ),
      <Map<String, Object?>>[
        <String, Object?>{
          'book_uid': 'u-b-win-case',
          'section_index': 4,
          'norm_char_offset': 40,
          'label': 'snap',
          'created_at': 1767225600000,
          'book_title': null,
          'page_in_chapter': null,
          'total_pages_in_chapter': null,
          'char_offset': -1,
        },
        <String, Object?>{
          'book_uid': 'u-b-win-epub',
          'section_index': 1,
          'norm_char_offset': 100,
          'label': 'already',
          'created_at': 1767225600000,
          'book_title': 'Win Book',
          'page_in_chapter': null,
          'total_pages_in_chapter': null,
          'char_offset': -1,
        },
        <String, Object?>{
          'book_uid': 'u-b-win-epub',
          'section_index': 2,
          'norm_char_offset': 250,
          'label': 'legacy',
          'created_at': 1767312000000,
          'book_title': 'Win Book',
          'page_in_chapter': 3,
          'total_pages_in_chapter': 9,
          'char_offset': -1,
        },
      ],
      reason:
          '表里已有的同一条（章节 + 位置 + 创建时刻）不重复插；其余补进去；'
          'Profile 快照里的也补；书不在库的丢弃',
    );
  });

  test('系列音量 / 倍速', () {
    final Map<String, Object?> c = one(
      'SELECT * FROM video_collection_playback_settings WHERE collection_id = 1',
    );
    expect(c['volume'], 0.8);
    expect(c['volume_at'], 1764000390000);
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
    expect(live['updated_at'], 1764000390000, reason: '活值的修改时刻原样带过来');
    final Map<String, Object?> other = one(
      "SELECT * FROM tts_resume_points WHERE book_key = 'b-other'",
    );
    expect(other['section'], 2);
    expect(other['audio_key'], 'k2');
    expect(other['updated_at'], 0, reason: '快照来的没有修改时刻，记 0：不在设置同步里压过别处真改过的值');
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
