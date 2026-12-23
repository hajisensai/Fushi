// v190 段 1：`video_subtitle_text_overrides` 加手改起点 `edited_start_ms`（字幕工作台打轴）。
//
// 从已在 v189 的库（`drift_schemas/drift_schema_v189.json` 的建表语句——滚动构建真跑过的那份）
// 升上来核对：列补上、存量手改原样；重跑幂等、不清用户改过的起点。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

/// 按发布快照建一个空的 v189 库。
void _createV189(String path) {
  final Map<String, Object?> snapshot =
      jsonDecode(
            File('drift_schemas/drift_schema_v189.json').readAsStringSync(),
          )
          as Map<String, Object?>;
  final raw.Database db = raw.sqlite3.open(path);
  try {
    for (final Object? entry in snapshot['fixed_sql']! as List<Object?>) {
      for (final Object? sql
          in (entry! as Map<String, Object?>)['sql']! as List<Object?>) {
        final Map<String, Object?> one = sql! as Map<String, Object?>;
        if (one['dialect'] == 'sqlite') db.execute(one['sql']! as String);
      }
    }
    db.execute('PRAGMA user_version = 189');
  } finally {
    db.close();
  }
}

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_v190_');
    path = p.join(dir.path, 'fushi.db');
    _createV189(path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(dir.path, hostContext: DatabaseHostContext.forTests());

  Iterable<Object?> columns(raw.Database db) => db
      .select("PRAGMA table_info('video_subtitle_text_overrides')")
      .map((raw.Row r) => r['name']);

  Future<VideoSubtitleTextOverrideRow> only(FushiDatabase db) async =>
      (await db.getVideoSubtitleTextOverrides(
        videoKey: 'v',
        sourceKey: 'file:a.srt',
      )).single;

  test('已在 v189 的库升到 v190：起点列补上，存量手改原样；重跑不清改过的起点', () async {
    final raw.Database old = raw.sqlite3.open(path);
    expect(columns(old), isNot(contains('edited_start_ms')));
    old.execute(
      'INSERT INTO video_subtitle_text_overrides (video_key, source_key, '
      'start_ms, original_text, edited_text, edited_end_ms, updated_at) '
      "VALUES ('v', 'file:a.srt', 5000, '原文', '改后', 7000, 1)",
    );
    old.close();

    final FushiDatabase first = open();
    final VideoSubtitleTextOverrideRow row = await only(first);
    expect((row.editedText, row.editedEndMs), ('改后', 7000));
    expect(row.editedStartMs, isNull);
    await first.upsertVideoSubtitleTextOverride(
      row.toCompanion(true).copyWith(editedStartMs: const Value<int?>(4800)),
    );
    await first.customStatement('PRAGMA user_version = 189');
    await first.close();

    final FushiDatabase again = open();
    expect((await only(again)).editedStartMs, 4800);
    await again.close();

    final raw.Database now = raw.sqlite3.open(path);
    expect(
      now.select('PRAGMA user_version').single.values.single,
      kFushiDbSchemaVersion,
    );
    expect(columns(now), contains('edited_start_ms'));
    now.close();
  });
}
