import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/fixture_db.dart';

/// v183 `i2/state` 段（设计 §3.8）：v182 的 `audiobook_*` 播放状态偏好搬进
/// `audiobook_progress` / `audiobook_playback_settings`，健康度覆盖并回 `audiobooks`，
/// 删 `audiobooks.follow_audio`。
///
/// 输入是入库冻结的 v182 发版 fixture，再补几行 fixture 没覆盖到的 v182 真实写法：
/// 倍速 / 音量是裸 `toString()`（v182 `updateSpeed` / `updateVolume` 的写法）、健康度覆盖
/// 是 JSON、旧 Profile 快照里的残留、只在 `follow_audio` 列上有值的书（v182 从不读该列，
/// 不得回填）、正文跟随偏好的裸值与非布尔标签（v182 `PrefCodec.decode<bool>` 口径）。
void main() {
  late Directory tmp;
  late String dbPath;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_i2_state_');
    final Directory dir = Directory(p.join(tmp.path, 'db'))..createSync();
    dbPath = materializeFixture(ReleaseFixture.v182, dir);
    final sqlite3.Database raw = sqlite3.sqlite3.open(dbPath);
    try {
      raw.execute('''
INSERT INTO preferences ("key", value, updated_at) VALUES
  ('audiobook_speed_raw-book', '1.5', 1764000500000),
  ('audiobook_volume_raw-book', '0.6', 1764000510000),
  ('audiobook_follow_raw-book', 'b:false', 1764000505000),
  ('audiobook_follow_bare-book', 'yes', 1764000506000),
  ('audiobook_follow_int-book', 'i:0', 1764000507000),
  ('audiobook_health_overlay_m-audio-manga',
   '{"kind":"ok","pct":99,"reason":"rerun","at":1764000400000}', 1764000400000),
  ('audiobook_health_overlay_ghost', '{"kind":"bad"}', 1764000400000),
  ('audiobook_speed_tagged-book', 'd:1.5', 1764000520000),
  ('audiobook_health_overlay_x-audio-noat', '{"kind":"bad","pct":5}',
   1764000530000),
  ('audiobook_health_overlay_y-audio-badtype', '{"kind":"ok","pct":"99"}',
   1764000540000);
INSERT INTO audiobooks (id, book_key, audio_root, audio_paths_json,
  alignment_format, alignment_path) VALUES
  (3, 'x-audio-noat', 'E:/x', '[]', 'srt', 'E:/x/a.srt'),
  (4, 'y-audio-badtype', 'E:/y', '[]', 'srt', 'E:/y/a.srt');
UPDATE audiobooks SET follow_audio = 0 WHERE book_key = 'm-audio-manga';
INSERT INTO profile_settings (id, profile_id, category, "key", value) VALUES
  (100, 2, 'pref', 'audiobook_speed_b-audio-epub', 'd:3.0'),
  (101, 2, 'pref', 'audiobook_material_dirs', 'j:[]');
''');
    } finally {
      raw.close();
    }
    await openWithCurrentCode(dir);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  List<Map<String, Object?>> query(String sql) => readDatabase(
    dbPath,
    (sqlite3.Database db) => <Map<String, Object?>>[
      for (final sqlite3.Row r in db.select(sql)) Map<String, Object?>.of(r),
    ],
  );

  test('位置与戳一行落进 audiobook_progress；没有戳的旧位置戳记 0', () {
    expect(
      query(
        'SELECT progress_key, position_ms, position_at FROM audiobook_progress '
        'ORDER BY progress_key',
      ),
      <Map<String, Object?>>[
        <String, Object?>{
          'progress_key': 'b-audio-epub',
          'position_ms': 61000,
          'position_at': 1764000300000,
        },
        <String, Object?>{
          'progress_key': 'remote-ab-9',
          'position_ms': 5000,
          'position_at': 0,
        },
        <String, Object?>{
          'progress_key': 'srt-solo',
          'position_ms': 12000,
          'position_at': 1764000310000,
        },
      ],
    );
  });

  test('播放设置逐本一行；读不出的值不搬（与 v182 读口一样回落缺省）', () {
    final Map<String, Map<String, Object?>> byKey =
        <String, Map<String, Object?>>{
          for (final Map<String, Object?> r in query(
            'SELECT * FROM audiobook_playback_settings',
          ))
            r['progress_key']! as String: r,
        };
    expect(
      byKey.keys.toSet(),
      <String>{'b-audio-epub', 'bare-book', 'm-audio-manga', 'raw-book'},
      reason:
          'srt-solo 只有一条读不出的倍速（s:fast）、int-book 只有一条 v182 '
          '读不出的跟随（i:0），都没有可搬的设置',
    );

    expect(
      byKey['b-audio-epub'],
      <String, Object?>{
        'progress_key': 'b-audio-epub',
        'delay_ms': -350,
        'delay_at': 1764000330000,
        'speed': null,
        'volume': null,
        'follow_audio': 1,
        'image_pause_sec': null,
        'updated_at': 1764000330000,
      },
      reason:
          '正文跟随以偏好（b:true）为准，不看 follow_audio 列的 0；fixture 的倍速 / 音量'
          '是 d:1.25 / d:0.8，v182 readSpeed / readVolume 用 double.tryParse 读不出、'
          '回落 1.0，这里同样不搬',
    );

    expect(byKey['raw-book'], <String, Object?>{
      'progress_key': 'raw-book',
      'delay_ms': null,
      'delay_at': 0,
      'speed': 1.5,
      'volume': 0.6,
      'follow_audio': 0,
      'image_pause_sec': null,
      'updated_at': 1764000510000,
    }, reason: 'v182 的倍速 / 音量是裸 toString()');

    expect(
      byKey.containsKey('tagged-book'),
      isFalse,
      reason: 'v182 readSpeed 是 double.tryParse，读 d:1.5 回落 1.0，不搬',
    );

    expect(byKey['m-audio-manga']!['image_pause_sec'], 4);
    expect(
      byKey['m-audio-manga']!['follow_audio'],
      isNull,
      reason:
          'v182 readFollowAudio 只看偏好、缺省 true，从不读 follow_audio 列；'
          '列上的 0 是死数据，回填会把用户看到的「开」改成「关」',
    );
    expect(
      byKey['bare-book']!['follow_audio'],
      0,
      reason:
          'v182 PrefCodec.decode<bool> 对不带标签的裸值取 raw == "true"，'
          'yes 读成 false',
    );
  });

  test('健康度覆盖并回 audiobooks 行；没有行的覆盖丢弃', () {
    final List<Map<String, Object?>> rows = query(
      'SELECT health_kind_raw, match_rate_pct, health_reason, '
      'health_measured_at FROM audiobooks '
      "WHERE book_key = 'm-audio-manga'",
    );
    expect(rows.single, <String, Object?>{
      'health_kind_raw': 'ok',
      'match_rate_pct': 99,
      'health_reason': 'rerun',
      'health_measured_at': 1764000400,
    });
    expect(
      query(
        "SELECT health_kind_raw FROM audiobooks WHERE book_key = 'b-audio-epub'",
      ).single['health_kind_raw'],
      'good',
      reason: '读不出的覆盖（b:true）不动行自身的健康度',
    );
    expect(
      query(
        'SELECT health_kind_raw, match_rate_pct, health_measured_at '
        "FROM audiobooks WHERE book_key = 'x-audio-noat'",
      ).single,
      <String, Object?>{
        'health_kind_raw': 'bad',
        'match_rate_pct': 5,
        'health_measured_at': null,
      },
      reason: '覆盖没记时刻写 NULL，不读墙钟（段输出要确定）',
    );
    expect(
      query(
        'SELECT health_kind_raw, match_rate_pct FROM audiobooks '
        "WHERE book_key = 'y-audio-badtype'",
      ).single,
      <String, Object?>{'health_kind_raw': null, 'match_rate_pct': null},
      reason: 'pct 不是数字：v182 的 as 抛异常、整份覆盖作废，这里同样丢弃',
    );
  });

  test('旧键从偏好与 Profile 快照里删干净，别的 audiobook_ 键不动', () {
    final List<String> prefKeys = <String>[
      for (final Map<String, Object?> r in query(
        "SELECT \"key\" FROM preferences WHERE \"key\" LIKE 'audiobook%'",
      ))
        r['key']! as String,
    ];
    expect(prefKeys, <String>['audiobook_material_dirs']);
    final List<String> profileKeys = <String>[
      for (final Map<String, Object?> r in query(
        "SELECT \"key\" FROM profile_settings WHERE \"key\" LIKE 'audiobook%'",
      ))
        r['key']! as String,
    ];
    expect(profileKeys, <String>['audiobook_material_dirs']);
  });

  test('audiobooks.follow_audio 列删掉', () {
    final List<String> columns = <String>[
      for (final Map<String, Object?> r in query(
        'PRAGMA table_info(audiobooks)',
      ))
        r['name']! as String,
    ];
    expect(columns, isNot(contains('follow_audio')));
    expect(columns, contains('health_kind_raw'));
  });

  test('账本诊断计数', () {
    final Map<String, Object?> row = query(
      'SELECT schema_version, kind, detail_json FROM schema_migration_segments '
      "WHERE segment_id = 'i2/state'",
    ).single;
    expect(row['schema_version'], 183);
    expect(row['kind'], 'db');
    final Object? detail = jsonDecode(row['detail_json']! as String);
    expect(detail, <String, Object?>{
      'prefsMoved': 23,
      'decodeFailed': 7,
      'progressRows': 3,
      'settingsRows': 4,
      'healthMerged': 2,
      'healthOrphaned': 1,
      'profileSettingsDeleted': 1,
    });
  });

  test('升级后的库经 AudiobookStateStore 读回同样的值', () async {
    final FushiDatabase db = FushiDatabase.forTestingDirectory(
      p.dirname(dbPath),
    );
    addTearDown(db.close);
    final AudiobookStateStore store = AudiobookStateStore(db);
    expect(await store.position('b-audio-epub'), (
      positionMs: 61000,
      updatedAtMs: 1764000300000,
    ));
    expect(await store.delay('b-audio-epub'), (
      delayMs: -350,
      updatedAtMs: 1764000330000,
    ));
    final AudiobookPlaybackPrefs prefs = await store.playbackPrefs('raw-book');
    expect(prefs.speed, 1.5);
    expect(prefs.volume, 0.6);
    expect(prefs.followAudio, isFalse);
    expect((await store.playbackPrefs('srt-solo')).speed, 1.0);
    expect(
      (await store.playbackPrefs('m-audio-manga')).followAudio,
      isTrue,
      reason: 'v182 对这本书显示「开」（无偏好、缺省 true），升级后不变',
    );
    expect((await store.playbackPrefs('int-book')).followAudio, isTrue);
    expect((await store.playbackPrefs('bare-book')).followAudio, isFalse);
  });
}
