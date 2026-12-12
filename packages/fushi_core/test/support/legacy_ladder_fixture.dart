import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// 旧版本阶梯测试（`migration_vNN_*_test.dart`）的开库上下文：升级阶梯只跑到 [version]
/// 就停（[DatabaseHostContext.migrateToVersion]）。
///
/// 阶梯测试的夹具是 vN-1 的形状（手写局部 schema、v75 真实 schema 片段，或按当前 schema
/// 建好再退回去的近似形状），不是 v183 段唯一认的真实 v182 形状；整条阶梯走到当前版会在
/// v183 撞「no such table」「duplicate column」或读回旧形态数据时抛错（BUG-5790）。每条
/// 阶梯测试只验它守的那一步，断言按 v[version] 的形状用原始 SQL 读。
DatabaseHostContext ladderTo(int version) =>
    DatabaseHostContext.forTests(migrateToVersion: version);

/// 把按当前 schema 建好的库文件 [dbPath] 退成 v[version] 的近似形状，开库时配
/// [ladderTo]：
///  1. 摘掉全部视图与触发器。v183 之前的库没有任何视图 / 触发器（都是第 3 批 v183 建的）；
///     留着它们，退列时 SQLite 重新校验 schema，会因视图 / 触发器引用被摘的列拒绝
///     `DROP COLUMN`，阶梯里改写这些表的台阶也会误触发 v183 的触发器。
///  2. 调 [strip] 摘掉被测台阶（及之后台阶）加的表 / 列、写入旧形态的数据。
///  3. 写回 `user_version = version`。
void forgeLegacyVersion(
  String dbPath,
  int version,
  void Function(sqlite.Database raw) strip,
) {
  final sqlite.Database raw = sqlite.sqlite3.open(dbPath);
  try {
    for (final String type in <String>['view', 'trigger']) {
      final List<String> names = <String>[
        for (final sqlite.Row row in raw.select(
          'SELECT name FROM sqlite_master WHERE type = ?',
          <Object?>[type],
        ))
          row['name'] as String,
      ];
      for (final String name in names) {
        raw.execute('DROP ${type.toUpperCase()} "$name"');
      }
    }
    strip(raw);
    raw.execute('PRAGMA user_version = $version');
  } finally {
    raw.close();
  }
}
