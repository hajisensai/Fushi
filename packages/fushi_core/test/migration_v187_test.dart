// v187 的两段各自造一个 186 形状的库（新装库只拆掉本段的列、user_version 置 186），升级后核对：
// - 段 1 `web_mine_queue.primary_subtitle` / `secondary_subtitle` 补齐、存量行一个不丢且新列为 NULL；
//   新列可写可读；
// - 段 2 `galgames.cover_origin`：存量封面原样、来源是 NULL（来源没记录，fail closed）；再开一次
//   不出错（台阶按列存在性守卫，可重跑）；新列经类型化写口与指针成对往返。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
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

Future<void> _downgradeTo186(FushiDatabase db) async {
  await db.customStatement(
    'ALTER TABLE web_mine_queue DROP COLUMN primary_subtitle',
  );
  await db.customStatement(
    'ALTER TABLE web_mine_queue DROP COLUMN secondary_subtitle',
  );
  await db.customStatement('PRAGMA user_version = 186');
}

Future<void> _queueRow(FushiDatabase db, String sentence) => db.customStatement(
  'INSERT INTO web_mine_queue (book_uid, video_key, href, cue_start_ms, '
  'cue_end_ms, sentence, cue_sentence, fields_json, created_at) '
  "VALUES ('video/stream/a', '/watch/1', 'https://x/watch/1', 1000, 2000, "
  "?, ?, '{}', 1)",
  <Object?>[sentence, sentence],
);

void main() {
  group('段 1：网页档制卡队列字幕原文', _webMineQueueSubtitleColumns);
  group('段 2：游戏封面来源', _galgameCoverOrigin);
}

void _webMineQueueSubtitleColumns() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('DDL：web_mine_queue 主 / 副字幕原文列补齐，存量行不丢、新列为空；新列往返', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await _queueRow(seed, '一行目');
    await _queueRow(seed, '二行目');
    await _downgradeTo186(seed);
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

void _galgameCoverOrigin() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('migration_v187_');
    path = p.join(dir.path, 'test.db');
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  test('v186 → v187：游戏封面来源列加上，存量封面来源为 NULL；重开幂等', () async {
    // 指针直接造成根相对形，不依赖本 isolate 注册过存储根。
    final StoredPath cover = StoredPath.inRoot(
      StorageRootId.documents,
      'game_covers/g1.png',
    );
    FushiDatabase db = FushiDatabase.atFile(path);
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'g1',
        name: 'G1',
        exePath: null,
        workdir: null,
        addedAt: 1,
      ),
    );
    await db.setGalgameCover('g1', path: cover, origin: null);
    await db.close();

    // 退回 v186 的表形：去掉新列，user_version 回拨。
    final raw.Database downgrade = raw.sqlite3.open(path);
    downgrade.execute('ALTER TABLE galgames DROP COLUMN cover_origin');
    downgrade.execute('PRAGMA user_version = 186');
    downgrade.close();

    db = FushiDatabase.atFile(path);
    GalgameRow row = (await db.getGalgame('g1'))!;
    expect(row.coverPath, cover);
    expect(row.coverOrigin, isNull, reason: 'v187 之前的封面分不清是谁定的，不猜');
    await db.setGalgameCover(
      'g1',
      path: cover,
      origin: GalgameCoverOrigin.exeIcon,
    );
    await db.close();

    final raw.Database check = raw.sqlite3.open(path);
    expect(
      check.select('PRAGMA user_version').single.values.single,
      kFushiDbSchemaVersion,
    );
    expect(
      check
          .select("SELECT cover_origin FROM galgames WHERE id = 'g1'")
          .single
          .values
          .single,
      'exe_icon',
      reason: '落库值是冻结的 wire',
    );
    // 未来版本 / 坏值：读成「来源没记录」，不抛。
    check.execute("UPDATE galgames SET cover_origin = 'bogus' WHERE id = 'g1'");
    check.close();

    db = FushiDatabase.atFile(path);
    row = (await db.getGalgame('g1'))!;
    expect(row.coverOrigin, isNull);
    await db.close();
  });
}
