// v189 段 1（反馈 b-dEyxLcFh）：`media_collections` 加作品级内容语言与它的改动戳。
// 段 2（反馈 9NDvo0LHas）：`galgame_sessions` 加来源 `device_id`。
//
// 从已在 v188 的库（`drift_schemas/drift_schema_v188.json` 的建表语句——集成构建真跑过的那份，
// 只有书签标题 / 备注）升上来核对：三列都补上、存量行原样；重跑幂等、不清用户写的内容。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

/// 按发布快照建一个空的 v188 库。
void _createV188(String path) {
  final Map<String, Object?> snapshot =
      jsonDecode(
            File('drift_schemas/drift_schema_v188.json').readAsStringSync(),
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
    db.execute('PRAGMA user_version = 188');
  } finally {
    db.close();
  }
}

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_v189_');
    path = p.join(dir.path, 'fushi.db');
    _createV188(path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(dir.path, hostContext: DatabaseHostContext.forTests());

  Iterable<Object?> columnsOf(raw.Database db, String table) =>
      db.select("PRAGMA table_info('$table')").map((raw.Row r) => r['name']);

  test('已在 v188 的库升到 v189：三列都补上，游玩会话照常写入读出', () async {
    final raw.Database old = raw.sqlite3.open(path);
    expect(columnsOf(old, 'bookmarks'), contains('custom_title'));
    expect(
      columnsOf(old, 'media_collections'),
      isNot(contains(contains('content_language'))),
    );
    expect(columnsOf(old, 'galgame_sessions'), isNot(contains('device_id')));
    old.close();

    final FushiDatabase db = open();
    await db.insertGalgameSession(
      gameId: 'g1',
      startMs: 1000,
      endMs: 61000,
      durationSeconds: 60,
    );
    final GalgameSessionRow row = await db
        .select(db.galgameSessions)
        .getSingle();
    expect(row.deviceId, '');
    expect((row.startMs, row.endMs, row.durationSeconds), (1000, 61000, 60));
    await db.close();

    final raw.Database now = raw.sqlite3.open(path);
    expect(now.select('PRAGMA user_version').single.values.single, 189);
    expect(
      columnsOf(now, 'media_collections'),
      containsAll(<String>['content_language', 'content_language_updated_at']),
    );
    expect(columnsOf(now, 'galgame_sessions'), contains('device_id'));
    now.close();
  });

  test('段 1：存量合集的作品语言是 NULL / NULL；重跑不清用户设的', () async {
    final raw.Database old = raw.sqlite3.open(path);
    old.execute(
      'INSERT INTO media_collections (name, collection_type, created_at) '
      "VALUES ('S', 'playlist', 1)",
    );
    old.close();

    final FushiDatabase first = open();
    final MediaCollectionRow row =
        (await first.getAllMediaCollections()).single;
    expect(row.name, 'S');
    expect(row.contentLanguage, isNull);
    expect(row.contentLanguageUpdatedAt, isNull);
    await first.updateMediaCollectionContentLanguage(row.id, 'ja', nowMs: 9);
    await first.customStatement('PRAGMA user_version = 188');
    await first.close();

    final FushiDatabase again = open();
    final MediaCollectionRow kept =
        (await again.getAllMediaCollections()).single;
    expect(kept.contentLanguage, 'ja');
    expect(kept.contentLanguageUpdatedAt, 9);
    await again.close();
  });

  test('段 2：存量游玩会话的来源是空串；重跑不清补记的来源', () async {
    final raw.Database old = raw.sqlite3.open(path);
    old.execute(
      'INSERT INTO galgame_sessions (game_id, start_ms, end_ms, '
      "duration_seconds, date_key) VALUES ('g1', 1000, 61000, 60, '2026-12-01')",
    );
    old.close();

    final FushiDatabase first = open();
    final GalgameSessionRow row = await first
        .select(first.galgameSessions)
        .getSingle();
    expect(row.deviceId, '');
    expect(StudyEntryOrigin.of(row.deviceId), StudyEntryOrigin.recorded);
    expect((row.startMs, row.endMs, row.durationSeconds), (1000, 61000, 60));
    await first.customStatement(
      "UPDATE galgame_sessions SET device_id = 'manual:x'",
    );
    await first.customStatement('PRAGMA user_version = 188');
    await first.close();

    final FushiDatabase again = open();
    expect(
      (await again.select(again.galgameSessions).getSingle()).deviceId,
      'manual:x',
    );
    await again.close();
  });
}
