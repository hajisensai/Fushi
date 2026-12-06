// v186（第 8 批唯一台阶）：造一个 185 形状的库（新装库拆掉 v186 的列、user_version 置 185），
// 种下存量队列行，升级后核对：`web_mine_queue.primary_subtitle` / `secondary_subtitle` 补齐、
// 存量行一个不丢且新列为 NULL；新列可写可读；重跑（列已在）不抛。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

Future<int> _userVersion(FushiDatabase db) async =>
    (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
      'user_version',
    );

Future<Set<String>> _columns(FushiDatabase db, String table) async => <String>{
  for (final QueryRow row
      in await db.customSelect('PRAGMA table_info("$table")').get())
    row.read<String>('name'),
};

Future<void> _downgradeTo185(FushiDatabase db) async {
  await db.customStatement(
    'ALTER TABLE web_mine_queue DROP COLUMN primary_subtitle',
  );
  await db.customStatement(
    'ALTER TABLE web_mine_queue DROP COLUMN secondary_subtitle',
  );
  await db.customStatement('PRAGMA user_version = 185');
}

Future<void> _queueRow(FushiDatabase db, String sentence) => db.customStatement(
  'INSERT INTO web_mine_queue (book_uid, video_key, href, cue_start_ms, '
  'cue_end_ms, sentence, cue_sentence, fields_json, created_at) '
  "VALUES ('video/stream/a', '/watch/1', 'https://x/watch/1', 1000, 2000, "
  "?, ?, '{}', 1)",
  <Object?>[sentence, sentence],
);

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v186_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('DDL：web_mine_queue 主 / 副字幕原文列补齐，存量行不丢、新列为空；新列往返', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await _queueRow(seed, '一行目');
    await _queueRow(seed, '二行目');
    await _downgradeTo185(seed);
    expect(
      await _columns(seed, 'web_mine_queue'),
      isNot(contains('primary_subtitle')),
    );
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(
      await _columns(db, 'web_mine_queue'),
      containsAll(<String>['primary_subtitle', 'secondary_subtitle']),
    );
    final List<WebMineQueueRow> rows = await db.select(db.webMineQueue).get();
    expect(rows.map((WebMineQueueRow r) => r.sentence).toList(), <String>[
      '一行目',
      '二行目',
    ]);
    for (final WebMineQueueRow r in rows) {
      expect(r.primarySubtitle, isNull);
      expect(r.secondarySubtitle, isNull);
    }

    final int id = await db
        .into(db.webMineQueue)
        .insert(
          WebMineQueueCompanion.insert(
            bookUid: 'video/stream/a',
            videoKey: '/watch/2',
            href: 'https://x/watch/2',
            cueStartMs: 0,
            cueEndMs: 1,
            sentence: 's',
            fieldsJson: '{}',
            createdAt: 2,
            primarySubtitle: const Value<String?>('主'),
            secondarySubtitle: const Value<String?>('sub'),
          ),
        );
    final WebMineQueueRow row = await (db.select(
      db.webMineQueue,
    )..where(($WebMineQueueTable t) => t.id.equals(id))).getSingle();
    expect(row.primarySubtitle, '主');
    expect(row.secondarySubtitle, 'sub');
  });
}
