// 「中途崩溃可重入」的通用判定（设计 §7.4）。
//
// 判据：同一个 fixture，
// 1. 一次跑完得到基线；对已完成的库再调用一次 [upgrade]，整库导出不变——真实迁移下
//    user_version 已是新版、根本不进 onUpgrade，所以这一步只证「重开已完成的库不改数据」；
//    「整段迁移再跑一遍是空操作」由调用方的「账本全满、版本号未提交」注入点覆盖（v183 是
//    afterSegmentCommit 的 z99/verify），走第 2 条的判据；
// 2. 对每个注入点：在该点崩一次（必须真的经过该点并抛出 [InjectedMigrationCrash]），再不带
//    故障重跑到完成，最终整库导出与基线**逐字节相同**；
// 3. 可选地把磁盘上的文件树（宿主文件步骤：复制后 / 库提交后 / 删源前）一并纳入比较。
//
// 注入点的类型由调用方定（库段用 P0 的 `MigrationFaultInjector` 注入点，宿主步骤用
// `host_steps.dart` 的注入点）；本文件不依赖任何迁移实现，所以先于 P0 落地，并由
// `reentry_harness_test.dart` 用一个按段账本协议写的玩具迁移验证它既能判绿、也能判红。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show fushiDatabaseFileName;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'fixture_db.dart';
import 'fixture_sql.dart';

/// 测试注入的「崩溃」。迁移代码在注入点抛它；它穿过后台 isolate 时类型可能被包一层，
/// 所以判定按 [marker] 认，不按类型认。
///
/// 是 [Error] 而不是 [Exception]：设计 §2.5 的执行器失败契约是「`Exception` 按步骤的
/// 失败策略处理（`retryByConsumer` 的步骤隔离进 `report.failed`），`Error`（编程错误、
/// 模拟崩溃）不论策略一律原样上抛」。注入的崩溃若是 `Exception`，在 `retryByConsumer`
/// 步骤里会被当成普通失败隔离掉、不再是崩溃，重入判定就失真了。
final class InjectedMigrationCrash extends Error {
  InjectedMigrationCrash(this.point);

  /// 出现在 [toString] 里的固定标记。
  static const String marker = '[injected-migration-crash]';

  final Object point;

  @override
  String toString() => '$marker at $point';
}

/// 一次跑完 / 每个注入点各崩一次后重跑，结果都必须与基线逐字节相同。
///
/// [upgrade] 用当前代码把 `dbDir` 里的库升级到底；[crashAt] 非空时必须在该点抛
/// [InjectedMigrationCrash]。[volatileColumns]（`表.列`）是迁移写入「当前时刻」的列，比较前
/// 一律抹成 NULL——只抹账本这类诊断列；业务列里出现时刻，说明迁移该从上下文拿时钟而不是
/// 读墙钟（否则「两次结果相同」无从谈起）。[fileTree] 给出时，比较时把它返回的文件树摘要
/// 一并比（宿主文件步骤）；[prepare] 在 fixture 还原后、第一次升级前往目录里铺宿主文件
/// （旧版留下的 `state.json`、`local_audio_*.db` 等）。
Future<void> expectCrashReentrant<P extends Object>({
  required ReleaseFixture fixture,
  required Directory workDir,
  required Iterable<P> faultPoints,
  required Future<void> Function(Directory dbDir, P? crashAt) upgrade,
  Set<String> volatileColumns = const <String>{
    'schema_migration_segments.completed_at',
  },
  String Function(Directory dbDir)? fileTree,
  void Function(Directory dbDir)? prepare,
}) async {
  Directory newDbDir(String name) =>
      Directory(p.join(workDir.path, name))..createSync(recursive: true);

  String settledState(Directory dir) {
    final String dbPath = p.join(dir.path, fushiDatabaseFileName);
    final String dump = _maskedDump(dbPath, volatileColumns);
    final String files = fileTree == null ? '' : fileTree(dir);
    return '$dump\n-- files --\n$files';
  }

  final Directory baselineDir = newDbDir('baseline');
  materializeFixture(fixture, baselineDir);
  prepare?.call(baselineDir);
  await upgrade(baselineDir, null);
  final String baseline = settledState(baselineDir);

  await upgrade(baselineDir, null);
  final String rerun = settledState(baselineDir);
  _expectSameState(rerun, baseline, '重开已完成的库不改数据');

  int index = 0;
  for (final P point in faultPoints) {
    final Directory dir = newDbDir('fault_${index++}');
    materializeFixture(fixture, dir);
    prepare?.call(dir);
    Object? thrown;
    try {
      await upgrade(dir, point);
    } on Object catch (e) {
      thrown = e;
    }
    expect(
      thrown,
      isNotNull,
      reason: '注入点 $point 没有被经过（迁移没抛就跑完了）：注入点写错或这条路径没走到',
    );
    expect(
      thrown.toString(),
      contains(InjectedMigrationCrash.marker),
      reason: '在 $point 崩溃时抛出的不是注入的崩溃，而是 $thrown',
    );
    await upgrade(dir, null);
    _expectSameState(settledState(dir), baseline, '在 $point 崩溃后重跑的结果与一次跑完不同');
  }
}

/// [dir] 下文件树摘要（相对路径 + 大小 + 内容哈希，按路径排序），供 [expectCrashReentrant]
/// 的 `fileTree` 用。[exclude] 里的相对路径（含库文件本身与 `-wal` / `-shm`）不计。
String fileTreeDigest(
  Directory dir, {
  Set<String> exclude = const <String>{
    'fushi.db',
    'fushi.db-wal',
    'fushi.db-shm',
    'fushi.db-journal',
  },
}) {
  final List<String> lines = <String>[];
  for (final FileSystemEntity e in dir.listSync(recursive: true)) {
    if (e is! File) continue;
    final String rel = p.relative(e.path, from: dir.path).replaceAll(r'\', '/');
    if (exclude.contains(rel)) continue;
    final List<int> bytes = e.readAsBytesSync();
    lines.add('$rel ${bytes.length} ${_fnv1a64(bytes)}');
  }
  lines.sort();
  return lines.join('\n');
}

String _maskedDump(String dbPath, Set<String> volatileColumns) {
  final sqlite3.Database db = sqlite3.sqlite3.open(dbPath);
  try {
    for (final String tc in volatileColumns) {
      final int dot = tc.indexOf('.');
      final String table = tc.substring(0, dot);
      final String column = tc.substring(dot + 1);
      final bool exists = db.select(
        'SELECT 1 FROM pragma_table_info(?) WHERE name = ?',
        <Object?>[table, column],
      ).isNotEmpty;
      if (!exists) continue;
      // 只为比较抹掉；这些库是本次测试的一次性副本。NOT NULL 列抹成 0。
      final bool notNull =
          (db.select(
                'SELECT "notnull" FROM pragma_table_info(?) WHERE name = ?',
                <Object?>[table, column],
              ).first['notnull']
              as int) !=
          0;
      db.execute(
        'UPDATE ${quoteIdentifier(table)} SET ${quoteIdentifier(column)} = '
        '${notNull ? '0' : 'NULL'}',
      );
    }
    return dumpDatabase(db);
  } finally {
    db.close();
  }
}

void _expectSameState(String actual, String expected, String reason) {
  if (actual == expected) return;
  final List<String> a = const LineSplitter().convert(actual);
  final List<String> e = const LineSplitter().convert(expected);
  final Set<String> aSet = a.toSet();
  final Set<String> eSet = e.toSet();
  final List<String> missing = e
      .where((String l) => !aSet.contains(l))
      .toList();
  final List<String> extra = a.where((String l) => !eSet.contains(l)).toList();
  fail(
    '$reason\n'
    '基线有、实际没有（${missing.length} 行，最多列 20）：\n'
    '${missing.take(20).join('\n')}\n'
    '实际多出（${extra.length} 行，最多列 20）：\n'
    '${extra.take(20).join('\n')}',
  );
}

String _fnv1a64(List<int> bytes) {
  // 64 位 FNV-1a（原生 VM 的 int 乘法按 64 位回绕，正是 FNV 要的模 2^64）。
  int hash = 0xcbf29ce484222325;
  for (final int b in bytes) {
    hash ^= b;
    hash *= 0x100000001b3;
  }
  return hash.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}
