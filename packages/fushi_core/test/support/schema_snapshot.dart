import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart' as sqlite3;

/// 按 `drift_schemas/drift_schema_v<version>.json`（那一版代码导出的真实结构）的建表语句在
/// [path] 建一个空库，`user_version` 置成 [version]。
///
/// 迁移测试要「停在第 N 版的库」时用它，不要拿当前版的新装库往回拆：后来的台阶新建的表忘了
/// 拆，旧台阶误访问它们就测不出来。
void createSchemaSnapshotDatabase(String path, int version) {
  final Map<String, Object?> snapshot =
      jsonDecode(
            File(
              'drift_schemas/drift_schema_v$version.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  final sqlite3.Database db = sqlite3.sqlite3.open(path);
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
