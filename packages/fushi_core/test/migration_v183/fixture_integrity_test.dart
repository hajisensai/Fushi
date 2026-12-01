import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/fixture_sql.dart';
import 'support/v182_state_key_families.dart';

/// 入库冻结的发版 fixture 本身：确实出自声明的发版 tag、`user_version` 对得上、文本形态
/// 可逆（还原再导出逐字节相同，说明没被手改成导出器写不出来的样子）。fixture 只能由
/// `tool/db_fixture/dump_release_fixture.dart` 重新生成。
void main() {
  String withoutComments(String sql) =>
      sql.split('\n').where((String l) => !l.startsWith('-- ')).join('\n');

  test('导出 / 还原对各种值无损，且导出文本没有一行跨行的字面量', () {
    final Database src = sqlite3.openInMemory();
    final Database dst = sqlite3.openInMemory();
    try {
      src.execute(
        'CREATE TABLE "t" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, '
        '"v" ANY NULL) STRICT',
      );
      src.execute(
        'CREATE TABLE "w" ("k" TEXT NOT NULL PRIMARY KEY) WITHOUT ROWID',
      );
      src.execute('CREATE INDEX "idx_t_v" ON "t" ("v")');
      final List<Object?> values = <Object?>[
        null,
        0,
        -1,
        9007199254740993,
        1.0,
        -0.5,
        1e300,
        double.infinity,
        "it's",
        'line1\nline2\r\nline3\ttab',
        '日本語 / emoji 😀',
        r'C:\Users\fx\Documents',
        Uint8List.fromList(<int>[0, 1, 2, 255]),
      ];
      for (final Object? v in values) {
        src.execute('INSERT INTO t (v) VALUES (?)', <Object?>[v]);
      }
      src.execute('DELETE FROM t WHERE id = 1');
      src.execute("INSERT INTO w VALUES ('b'), ('a')");
      final String dump = dumpDatabase(src);
      for (final String line in dump.split('\n')) {
        expect(line.contains('\r'), isFalse, reason: line);
      }
      loadDump(dst, dump);
      expect(dumpDatabase(dst), dump);
      expect(
        dst.select('SELECT v FROM t ORDER BY id').map((Row r) => r['v']),
        values.skip(1),
      );
      expect(dst.select('SELECT seq FROM sqlite_sequence').single['seq'], 13);
    } finally {
      src.close();
      dst.close();
    }
  });

  for (final ReleaseFixture fixture in ReleaseFixture.values) {
    group(fixture.fileName, () {
      late String text;
      setUpAll(() => text = fixture.file.readAsStringSync());

      test('出自声明的发版 tag 与 schema', () {
        expect(text, startsWith(kFixtureDumpMagic));
        expect(text, contains('-- source: ${fixture.releaseTag} ('));
        expect(
          text,
          contains('PRAGMA user_version = ${fixture.schemaVersion};'),
        );
      });

      test('还原再导出逐字节相同', () {
        final Database db = sqlite3.openInMemory();
        try {
          loadDump(db, text);
          expect(
            db.select('PRAGMA user_version').first.values.first,
            fixture.schemaVersion,
          );
          expect(db.select('PRAGMA foreign_key_check'), isEmpty);
          expect(withoutComments(dumpDatabase(db)), withoutComments(text));
        } finally {
          db.close();
        }
      });
    });
  }

  // 种子覆盖面（设计 §7.1 + §10.1 第 3 条的 F5b 键族）：每个迁移段都有输入。重新生成
  // fixture 时种子丢了某一类，这里先红，而不是等那一段的回填用例「零输入、零断言」地绿。
  test('v182 fixture 覆盖每个迁移面', () {
    final Database db = sqlite3.openInMemory();
    try {
      loadDump(db, ReleaseFixture.v182.file.readAsStringSync());
      int count(String sql, [List<Object?> args = const <Object?>[]]) =>
          db.select(sql, args).first.values.first! as int;

      for (final String table in <String>[
        'profiles',
        'media_sources',
        'epub_books',
        'reader_positions',
        'manga_chapter_states',
        'audiobooks',
        'srt_books',
        'video_books',
        'video_file_specs',
        'anidb_file_identities',
        'media_collections',
        'media_images',
        'item_images',
        'collection_relations',
        'collection_scrape_meta',
        'media_open_history',
        'music_tracks',
        'music_auto_source_dismissals',
        'galgames',
        'video_download_jobs',
        'video_download_job_files',
        'video_download_job_subtitles',
        'profile_settings',
      ]) {
        expect(
          count('SELECT count(*) FROM "$table"'),
          greaterThan(0),
          reason: table,
        );
      }
      for (final String prefix in <String>[
        'audiobook_pos_',
        'audiobook_pos_at_',
        'audiobook_delay_',
        'audiobook_delay_at_',
        'audiobook_speed_',
        'audiobook_volume_',
        'audiobook_follow_',
        'audiobook_image_pause_',
        'audiobook_health_overlay_',
        'srt_book_audio_missing_dismissed_',
        'srt_book_detached_audio_paths_',
        'video_remote_position_',
        'video_remote_position_at_',
        'video_remote_completed_',
        'video_remote_completed_at_',
        'video_duration_ms_',
        'media_source_scan_index_',
        'local_audio_dbs',
        'audio_source_configs',
        'download_save_root',
        'galgame_library',
        'video_remote_subtitle',
        'src:reader_fushi:font_catalog',
      ]) {
        expect(
          count(
            "SELECT count(*) FROM preferences WHERE substr(key, 1, ?) = ?",
            <Object?>[prefix.length, prefix],
          ),
          greaterThan(0),
          reason: '偏好键族 $prefix',
        );
      }
      // 远端视频按集进度、扫描索引日志覆盖、多 Profile 同名进度键、软删音乐、配对行、
      // 章节式在线漫画、iOS 旧容器 / Android 别名 / 落选根 / content:// / http(s) 路径。
      expect(
        count("SELECT count(*) FROM preferences WHERE key LIKE '%#ep%'"),
        greaterThan(0),
      );
      expect(
        count(
          "SELECT count(*) FROM preferences "
          "WHERE key LIKE 'media_source_scan_index_%~%'",
        ),
        greaterThan(0),
      );
      expect(
        count(
          'SELECT count(*) FROM (SELECT key FROM profile_settings '
          'GROUP BY key HAVING count(DISTINCT profile_id) > 1)',
        ),
        greaterThan(0),
      );
      expect(
        count('SELECT count(*) FROM music_tracks WHERE deleted_at IS NOT NULL'),
        greaterThan(0),
      );
      expect(
        count("SELECT count(*) FROM srt_books WHERE uid LIKE 'srtbook_epub_%'"),
        greaterThan(0),
      );
      expect(
        count(
          'SELECT count(*) FROM epub_books '
          "WHERE source_metadata LIKE '%\"chaptered\":true%'",
        ),
        greaterThan(0),
      );
      for (final String fragment in <String>[
        '/Containers/Data/Application/1A1A1A1A-',
        '/private/var/mobile/',
        '/data/data/app.fushi.reader/',
        '/storage/emulated/0/Android/data/',
        'content://',
        'https://',
      ]) {
        expect(
          count(
            'SELECT (SELECT count(*) FROM epub_books WHERE instr(epub_path, ?) > 0)'
            ' + (SELECT count(*) FROM video_books WHERE instr(video_path, ?) > 0'
            ' OR instr(ifnull(cover_path, \'\'), ?) > 0)',
            <Object?>[fragment, fragment, fragment],
          ),
          greaterThan(0),
          reason: '路径形态 $fragment',
        );
      }
    } finally {
      db.close();
    }
  });
  // F5b 键族（§10.1 第 3 条）：每族至少一行，且每一行（偏好表 + Profile 快照）都能被 v182
  // 读取方按它的口径解出来——键后缀指向真实实体、值编码与写入方一致。判据在
  // support/v182_state_key_families.dart，逐族注明了 v182 写入 / 读取方出处。
  test('v182 fixture 的 F5b 状态键族齐全，且每行按 v182 读取方能解出来', () {
    final Database db = sqlite3.openInMemory();
    try {
      loadDump(db, ReleaseFixture.v182.file.readAsStringSync());
      Set<String> texts(String sql) => <String>{
        for (final Row r in db.select(sql)) r.values.first! as String,
      };
      final V182SeedIdentities ids = V182SeedIdentities(
        bookKeys: texts('SELECT book_key FROM epub_books'),
        videoUids: texts('SELECT book_uid FROM video_books'),
        collectionIds: <int>{
          for (final Row r in db.select('SELECT id FROM media_collections'))
            r.values.first! as int,
        },
        musicTrackUids: texts('SELECT track_uid FROM music_tracks'),
        galgameExePaths: texts('SELECT exe_path FROM galgames'),
      );
      final Map<String, int> hits = <String, int>{
        for (final V182StateKeyFamily f in kV182StateKeyFamilies) f.prefix: 0,
      };
      final List<String> problems = <String>[];
      final ResultSet rows = db.select(
        'SELECT key, value FROM preferences UNION ALL '
        "SELECT key, value FROM profile_settings WHERE category = 'pref'",
      );
      for (final Row r in rows) {
        final String key = r['key']! as String;
        final V182StateKeyFamily? family = v182StateKeyFamilyOf(key);
        if (family == null) continue;
        hits[family.prefix] = hits[family.prefix]! + 1;
        final String suffix = family.exactKey
            ? ''
            : key.substring(family.prefix.length);
        final String? problem = family.check(
          suffix,
          r['value']! as String,
          ids,
        );
        if (problem != null) problems.add('$key → $problem');
      }
      expect(problems, isEmpty);
      for (final MapEntry<String, int> e in hits.entries) {
        expect(e.value, greaterThan(0), reason: 'F5b 键族 ${e.key} 没有种子行');
      }
    } finally {
      db.close();
    }
  });

  // 判据本身能判红：上一版种子里那几类虚构形态（uid 当 bookKey、不存在的键、错的值编码、
  // 游戏 id 当 exe 路径）每一行都要被拦下。
  test('F5b 判据拦得住虚构的键名与值编码', () {
    const V182SeedIdentities ids = V182SeedIdentities(
      bookKeys: <String>{'b-win-epub'},
      videoUids: <String>{'v-src-ep'},
      collectionIds: <int>{1},
      musicTrackUids: <String>{'t-live'},
      galgameExePaths: <String>{r'D:\Games\VN\vn.exe'},
    );
    const Map<String, String> fabricated = <String, String>{
      'tts_resume_u-b-win-epub': 's:{"s":1,"m":0,"o":0,"k":"a"}',
      'tts_resume_b-win-epub': 's:{"section":1,"offset":120}',
      'updates_last_check_github': 'i:1764000000000',
      'video_danmaku_episode/v-src-ep': 's:bilibili:123',
      'music_lyric_coverage_t-live': 'i:3',
      'spread_match:b-win-epub': 's:{"0":true}',
      'gal_capture_memory::g-1': 's:{"excludedTracks":[]}',
      r'gal_capture_memory::d:\games\vn\vn.exe': 's:{"region":[0,0,100,100]}',
      'video_watch_coverage_v-src-ep': 's:[[0,1000]]',
      'video_remote_secondary_delay_r-remote1': 'i:-80',
      'video_volume_collection_9': 'd:0.5',
      'video_orientation::v-src-ep': 's:sideways',
      'airing_calendar_cache':
          's:{"fetchedAtMs":1,"signature":"x","episodes":[{"mediaId":"21"}]}',
    };
    for (final MapEntry<String, String> e in fabricated.entries) {
      final V182StateKeyFamily? family = v182StateKeyFamilyOf(e.key);
      expect(family, isNotNull, reason: e.key);
      final String suffix = family!.exactKey
          ? ''
          : e.key.substring(family.prefix.length);
      expect(family.check(suffix, e.value, ids), isNotNull, reason: e.key);
    }
    // 不存在的键（`airing_calendar_last_seen`）不属于任何 F5b 族。
    expect(v182StateKeyFamilyOf('airing_calendar_last_seen'), isNull);
  });
}
