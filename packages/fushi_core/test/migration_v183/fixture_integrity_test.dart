import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'support/fixture_db.dart';
import 'support/fixture_sql.dart';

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
        'video_remote_delay_',
        'video_remote_audio_track_',
        'video_remote_secondary_subtitle_',
        'video_remote_secondary_delay_',
        'video_volume_',
        'video_speed_',
        'tts_resume_',
        'airing_calendar_',
        'updates_last_check_',
        'video_danmaku_episode/',
        'music_lyric_coverage_',
        'spread_match:',
        'gal_',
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
}
