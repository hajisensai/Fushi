// v188 段 1（反馈 8li6TW_S6h，阅读器书签可编辑标题与备注）：`bookmarks` 加
// `custom_title` / `note` / `text_edited_at` 三列。
//
// 段 2（反馈 b-dEyxLcFh）：`media_collections` 加作品级内容语言与它的改动戳。
//
// 段 3（反馈 9NDvo0LHas）：`galgame_sessions` 加来源 `device_id`。
//
// 从 v187 的发布形状（`drift_schemas/drift_schema_v187.json` 的建表语句）升上来核对：存量
// 书签与正文批注的锚点、label 原样，新列为 NULL / NULL / 0；重跑幂等、不清用户写的内容。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

/// 按发布快照建一个空的 v187 库。
void _createV187(String path) {
  final Map<String, Object?> snapshot =
      jsonDecode(
            File('drift_schemas/drift_schema_v187.json').readAsStringSync(),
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
    db.execute('PRAGMA user_version = 187');
  } finally {
    db.close();
  }
}

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_v188_');
    path = p.join(dir.path, 'fushi.db');
    _createV187(path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  FushiDatabase open() =>
      FushiDatabase(dir.path, hostContext: DatabaseHostContext.forTests());

  test('187 → 188：存量书签与批注的锚点 / label 不动，新列为 NULL / NULL / 0', () async {
    const String annotation = '✎ 伏笔\n「吾輩は猫である」';
    final raw.Database old = raw.sqlite3.open(path);
    expect(
      old
          .select("PRAGMA table_info('bookmarks')")
          .map((raw.Row r) => r['name']),
      isNot(contains('custom_title')),
    );
    for (final (int section, String label) in <(int, String)>[
      (3, '第四章'),
      (5, annotation),
    ]) {
      old.execute(
        'INSERT INTO bookmarks (book_uid, section_index, norm_char_offset, '
        'label, created_at, char_offset) VALUES (?, ?, ?, ?, ?, ?)',
        <Object?>['b1', section, 4200, label, 1000 + section, 512],
      );
    }
    old.close();

    final FushiDatabase db = open();
    final List<BookmarkRow> rows = await (db.select(
      db.bookmarks,
    )..orderBy([($BookmarksTable t) => OrderingTerm(expression: t.id)])).get();
    expect(rows.map((BookmarkRow r) => r.label), <String>['第四章', annotation]);
    for (final BookmarkRow row in rows) {
      expect(row.normCharOffset, 4200);
      expect(row.charOffset, 512);
      expect(row.customTitle, isNull);
      expect(row.note, isNull);
      expect(row.textEditedAt, 0);
    }
    await db.close();
  });

  test('重跑 v188：列已在，不报错、不清用户写的标题与备注', () async {
    final FushiDatabase first = open();
    await first.customStatement(
      'INSERT INTO bookmarks (book_uid, section_index, norm_char_offset, '
      'label, created_at, custom_title, note, text_edited_at) '
      "VALUES ('b1', 1, 0, 'c', 1, '起的名', '备注', 77)",
    );
    await first.customStatement('PRAGMA user_version = 187');
    await first.close();

    final FushiDatabase again = open();
    final BookmarkRow row = await again.select(again.bookmarks).getSingle();
    expect(row.customTitle, '起的名');
    expect(row.note, '备注');
    expect(row.textEditedAt, 77);
    await again.close();
  });

  test('段 2：存量合集的作品语言是 NULL / NULL；重跑不清用户设的', () async {
    final raw.Database old = raw.sqlite3.open(path);
    expect(
      old
          .select("PRAGMA table_info('media_collections')")
          .map((raw.Row r) => r['name']),
      isNot(contains('content_language')),
    );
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
    await first.customStatement('PRAGMA user_version = 187');
    await first.close();

    final FushiDatabase again = open();
    final MediaCollectionRow kept =
        (await again.getAllMediaCollections()).single;
    expect(kept.contentLanguage, 'ja');
    expect(kept.contentLanguageUpdatedAt, 9);
    await again.close();
  });

  test('段 3：存量游玩会话的来源是空串；重跑不清补记的来源', () async {
    final raw.Database old = raw.sqlite3.open(path);
    expect(
      old
          .select("PRAGMA table_info('galgame_sessions')")
          .map((raw.Row r) => r['name']),
      isNot(contains('device_id')),
    );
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
    await first.customStatement('PRAGMA user_version = 187');
    await first.close();

    final FushiDatabase again = open();
    expect(
      (await again.select(again.galgameSessions).getSingle()).deviceId,
      'manual:x',
    );
    await again.close();
  });
}
