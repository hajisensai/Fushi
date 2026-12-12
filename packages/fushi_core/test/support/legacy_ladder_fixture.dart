import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// 旧阶梯的最后一个版本。v183 要求真实的 v182 库，不能拿最新库改号后重跑。
const int legacyLadderVersion = 182;

/// 取已发布的完整建表和建索引语句。冻结的 dump 每行一条 DDL，不带入示例数据，
/// 各测试只需摘掉被测台阶的产物、写自己的存量行、最后压低 user_version。
final List<String> _v182Ddl = _readV182Ddl();

List<String> _readV182Ddl() {
  const String fileName = 'test/fixtures/v182_release.sql';
  for (final String path in <String>[
    fileName,
    '../packages/fushi_core/$fileName',
  ]) {
    final File file = File(path);
    if (!file.existsSync()) continue;
    final List<String> lines = file.readAsLinesSync();
    if (!lines.contains('PRAGMA user_version = $legacyLadderVersion;')) {
      throw StateError('旧阶梯夹具版本不符，见 $path');
    }
    return lines.where((String line) => line.startsWith('CREATE ')).toList();
  }
  throw StateError('找不到 v182 发版夹具，工作目录 ${Directory.current.path}');
}

/// 内存库与文件库共用同一份完整的 v182 形状（BUG-5801、BUG-5793）。
void seedV182Schema(CommonDatabase raw) {
  raw.execute('BEGIN');
  try {
    for (final String ddl in _v182Ddl) {
      raw.execute(ddl);
    }
    raw.execute('PRAGMA user_version = $legacyLadderVersion');
    raw.execute('COMMIT');
  } catch (_) {
    raw.execute('ROLLBACK');
    rethrow;
  }
}

/// 建空的 v182 发版库，供直接用 SQLite 改造起始形状的夹具使用。
void createV182File(String path) {
  final sqlite.Database raw = sqlite.sqlite3.open(path);
  try {
    seedV182Schema(raw);
  } finally {
    raw.close();
  }
}

/// 给只需临时库路径的阶梯测试准备空库。
String createV182In(Directory directory) {
  final String path = '${directory.path}/test.db';
  createV182File(path);
  return path;
}

/// 供需要先用 Drift 写入内容的夹具使用。
FushiDatabase createV182Database(String path) {
  createV182File(path);
  return openThroughV182(path);
}

/// 还需再次降号重跑的中间库只升至 v182。最后一次再用正常开库走完整条升级链。
FushiDatabase openThroughV182(String path) => FushiDatabase.atFile(
  path,
  isMainProcess: false,
  hostContext: ladderTo(legacyLadderVersion),
);

/// 旧版本阶梯测试（`migration_vNN_*_test.dart`）的开库上下文：升级阶梯只跑到 [version]
/// 就停（[DatabaseHostContext.migrateToVersion]）。
///
/// 断言需要某一步刚完成的旧表和旧列时，按 v[version] 的形状用原始 SQL 读。
/// 对完整升级链的验证则用默认上下文，继续迁移到当前 schema。
DatabaseHostContext ladderTo(int version) =>
    DatabaseHostContext.forTests(migrateToVersion: version);

/// 从 v182 完整发版库移除目标台阶的产物并写回旧版本。拒绝拿生产当前库降号，
/// 防止新版视图、触发器和列提前落入旧版本测试（BUG-5790）。
void forgeLegacyVersion(
  String dbPath,
  int version,
  void Function(sqlite.Database raw) strip,
) {
  final sqlite.Database raw = sqlite.sqlite3.open(dbPath);
  try {
    final int source =
        raw.select('PRAGMA user_version').single.values.first as int;
    if (source != legacyLadderVersion) {
      throw StateError('旧阶梯夹具应从 v182 开始，实际为 v$source');
    }
    strip(raw);
    raw.execute('PRAGMA user_version = $version');
  } finally {
    raw.close();
  }
}
