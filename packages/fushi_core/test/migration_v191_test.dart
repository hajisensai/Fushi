// v191：制卡释义拆表、反查索引、MV 匹配记录改存编号（`migrations/v191/runner.dart`）。
//
// 从已在 v190 的库（`drift_schemas/drift_schema_v190.json` 的建表语句，滚动构建真跑过的那份）
// 升上来核对：数据拼回与原来逐字节相同、v190 的手改字幕起点原样、旧列旧索引没了、中途失败
// 整段回滚、重跑幂等；停在 v188 / v189 的库一次升上来结果一样。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

void _createAt(String path, int version) {
  final Map<String, Object?> snapshot =
      jsonDecode(
            File(
              'drift_schemas/drift_schema_v$version.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  final raw.Database db = raw.sqlite3.open(path);
  try {
    // 整份建表语句一个事务：逐条自动提交要落盘几百次。
    db.execute('BEGIN');
    for (final Object? entry in snapshot['fixed_sql']! as List<Object?>) {
      for (final Object? sql
          in (entry! as Map<String, Object?>)['sql']! as List<Object?>) {
        final Map<String, Object?> one = sql! as Map<String, Object?>;
        if (one['dialect'] == 'sqlite') db.execute(one['sql']! as String);
      }
    }
    db.execute('PRAGMA user_version = $version');
    db.execute('COMMIT');
  } finally {
    db.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late String path;
  final String css = '.雪𝄞>b{color:red}' * 30;
  // 超过一批（32 行）；首尾各带不抽出的形状。
  final Map<int, String> glossaries = <int, String>{
    for (int i = 1; i <= 70; i++) i * 3: '<style>$css</style>𠮟$i',
    300: '',
    301: '<style>x</style>短',
    302: '<style>$css',
  };

  T withRaw<T>(T Function(raw.Database db) body) {
    final raw.Database db = raw.sqlite3.open(path);
    try {
      return body(db);
    } finally {
      db.close();
    }
  }

  int count(raw.Database db, String from) =>
      db.select('SELECT count(*) FROM $from').single.values.single! as int;

  /// 停在 [version] 的库，带释义、MV 配对和一行手改字幕（v190 起带改过的起点）。
  void seedAt(int version) {
    _createAt(path, version);
    withRaw((raw.Database db) {
      db.execute('BEGIN');
      for (final MapEntry<int, String> e in glossaries.entries) {
        db.execute(
          'INSERT INTO mined_sentences (id, expression, glossary, source, '
          "date_key, created_at) VALUES (?, ?, ?, 'book', '2026-12-01', ?)",
          <Object?>[e.key, 'w${e.key}', e.value, e.key],
        );
      }
      for (final (String track, String video, int size, int at)
          in <(String, String, int, int)>[
            ('t1', '/v/a.mkv', 1, 10),
            ('t2', '/v/a.mkv', 1, 11),
            // 换过文件：旧版本的配对不作数。
            ('t1', '/v/b.mkv', 1, 10),
            ('t2', '/v/b.mkv', 2, 20),
          ]) {
        db.execute(
          'INSERT INTO music_video_match_checks (track_uid, video_path, '
          'file_size_bytes, file_modified_at, checked_at) '
          'VALUES (?, ?, ?, 7, ?)',
          <Object?>[track, 'fushi-ext:$video', size, at],
        );
      }
      final String startColumn = version >= 190 ? ', edited_start_ms' : '';
      final String startValue = version >= 190 ? ', 4800' : '';
      db.execute(
        'INSERT INTO video_subtitle_text_overrides (video_key, source_key, '
        'start_ms, original_text, edited_text, edited_end_ms, '
        "updated_at$startColumn) VALUES ('v', 'file:a.srt', 5000, '原文', "
        "'改后', 7000, 1$startValue)",
      );
      db.execute('COMMIT');
    });
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_v191_');
    path = p.join(dir.path, 'fushi.db');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(dir.path, hostContext: DatabaseHostContext.forTests());

  Future<void> expectMigrated(FushiDatabase db) async {
    final List<MinedSentenceRow> rows = await db.getAllMinedSentences();
    expect(
      <int, String>{for (final MinedSentenceRow r in rows) r.id: r.expression},
      <int, String>{for (final int id in glossaries.keys) id: 'w$id'},
    );
    expect(await db.minedGlossariesOf(glossaries.keys), <int, String>{
      for (final MapEntry<int, String> e in glossaries.entries)
        if (e.value.isNotEmpty) e.key: e.value,
    });
    final StoredPath a = StoredPath.parse('fushi-ext:/v/a.mkv');
    final StoredPath b = StoredPath.parse('fushi-ext:/v/b.mkv');
    final Map<StoredPath, MusicVideoCheckedFile> checked = await db
        .musicVideoCheckedFiles(<StoredPath>[a, b]);
    expect(checked[a]!.trackUids, <String>{'t1', 't2'});
    expect(checked[b]!.trackUids, <String>{'t2'});
    expect((checked[b]!.fileSizeBytes, checked[b]!.fileModifiedAt), (2, 7));
  }

  void expectShape(raw.Database db) {
    expect(
      db.select('PRAGMA user_version').single.values.single,
      kFushiDbSchemaVersion,
    );
    expect(
      db
          .select('PRAGMA table_info(mined_sentences)')
          .map((raw.Row r) => r['name']),
      isNot(contains('glossary')),
    );
    expect(count(db, 'mined_glossary_styles'), 1);
    expect(count(db, 'mined_glossary_style_refs'), 70);
    expect(db.select('PRAGMA foreign_key_check'), isEmpty);
  }

  for (final int from in <int>[188, 189, 190]) {
    test('v$from → v191：释义逐条相同、样式只存一份、旧版本配对丢掉、手改字幕原样；重跑幂等', () async {
      seedAt(from);
      Future<void> check() async {
        final FushiDatabase db = open();
        await expectMigrated(db);
        final VideoSubtitleTextOverrideRow edit =
            (await db.getVideoSubtitleTextOverrides(
              videoKey: 'v',
              sourceKey: 'file:a.srt',
            )).single;
        expect(
          (edit.startMs, edit.editedText, edit.editedStartMs, edit.editedEndMs),
          (5000, '改后', from >= 190 ? 4800 : null, 7000),
        );
        await db.close();
        withRaw((raw.Database r) {
          expectShape(r);
          expect(
            r.select('PRAGMA user_version').single.values.single,
            kFushiDbSchemaVersion,
          );
        });
      }

      await check();
      withRaw((raw.Database r) => r.execute('PRAGMA user_version = $from'));
      await check();
    });
  }

  test('没搬完就失败：释义段整段回滚，版本不动；障碍去掉后重来能做完', () async {
    seedAt(190);
    // 释义全搬完、删旧列那一步失败（有视图还引用着它）。
    withRaw(
      (raw.Database r) => r.execute(
        'CREATE VIEW blocker AS SELECT glossary FROM mined_sentences',
      ),
    );
    final FushiDatabase broken = open();
    await expectLater(broken.getAllMinedSentences(), throwsA(anything));
    await broken.close();
    withRaw((raw.Database r) {
      expect(r.select('PRAGMA user_version').single.values.single, 190);
      expect(count(r, 'mined_sentences WHERE glossary IS NOT NULL'), 73);
      expect(
        count(r, "sqlite_master WHERE name LIKE 'mined_glossar%'"),
        0,
        reason: '建表也在同一事务里',
      );
      r.execute('DROP VIEW blocker');
    });
    final FushiDatabase db = open();
    await expectMigrated(db);
    await db.close();
    withRaw(expectShape);
  });

  test('反查走新索引；删掉 idx_audio_cues_book_key 后按书取 / 删 / 数仍走索引', () async {
    seedAt(190);
    final FushiDatabase db = open();
    await db.getAllMinedSentences();
    await db.close();
    withRaw((raw.Database r) {
      String plan(String sql) => r
          .select('EXPLAIN QUERY PLAN $sql')
          .map((raw.Row e) => e['detail'])
          .join(' | ');
      expect(
        count(r, "sqlite_master WHERE name = 'idx_audio_cues_book_key'"),
        0,
      );
      expect(
        plan(
          'SELECT * FROM media_collection_items '
          "WHERE entry_key = 'x' AND media_type = 'video'",
        ),
        contains('idx_media_collection_items_entry'),
      );
      for (final String head in <String>[
        'SELECT *',
        'DELETE',
        'SELECT count(*)',
      ]) {
        expect(
          plan("$head FROM audio_cues WHERE book_key = 'x'"),
          contains('idx_audio_cues_book_chapter_sentence'),
        );
      }
    });
  });

  test('MV 记录：换版本换新编号；最后一条配对没了视频行跟着没；编号不复用', () async {
    seedAt(190);
    final FushiDatabase db = open();
    addTearDown(db.close);
    final StoredPath a = StoredPath.parse('fushi-ext:/v/a.mkv');
    Future<int> idOf(StoredPath path) async =>
        (await db.select(db.musicVideoMatchFiles).get())
            .singleWhere((MusicVideoMatchFileRow r) => r.path == path)
            .id;
    Future<void> put(StoredPath path, int size) => db.putMusicVideoMatchCheck(
      trackUid: 't9',
      videoPath: path,
      fileSizeBytes: size,
      fileModifiedAt: 7,
    );
    final int first = await idOf(a);
    await put(a, 1);
    expect(await idOf(a), first, reason: '同一版本接着用原编号');
    await put(a, 5);
    final int second = await idOf(a);
    expect(second, greaterThan(first));
    expect(
      (await db.musicVideoCheckedFiles(<StoredPath>[a]))[a]!.trackUids,
      <String>{'t9'},
      reason: '旧版本的配对不带过来',
    );

    await db.customStatement(
      "DELETE FROM music_video_match_checks WHERE track_uid = 't9'",
    );
    expect(await db.musicVideoCheckedFiles(<StoredPath>[a]), isEmpty);
    expect(
      (await db.select(db.musicVideoMatchFiles).get()).map(
        (MusicVideoMatchFileRow r) => r.path,
      ),
      isNot(contains(a)),
    );
    await put(StoredPath.parse('fushi-ext:/v/new.mkv'), 1);
    expect(
      await idOf(StoredPath.parse('fushi-ext:/v/new.mkv')),
      greaterThan(second),
      reason: '新视频拿不到删掉的编号',
    );
  });
}
