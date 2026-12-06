// v187（第 8 批唯一台阶）：`galgames.cover_origin`——游戏封面来源。造一个 186 形状的库（新装库
// 拆掉新列、user_version 置 186），种一个有封面的游戏，升级后：存量封面原样、来源是 NULL
// （来源没记录，fail closed）；再开一次不出错（台阶按列存在性守卫，可重跑）；新列经类型化
// 写口与指针成对往返。
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

void main() {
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
