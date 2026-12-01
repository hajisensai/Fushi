import 'dart:io';

import 'package:sqlite3/common.dart' show CommonDatabase;

/// 在 [raw] 上铺出 v75（`kMinSupportedSchemaVersion`，最老能升级的库）的**真实**形状：
/// `fixtures/fushi_db_v75_schema.sql` 是 v75 那一版代码新装出来的 schema（来源见文件头）。
///
/// 迁移测试要「一个老库」时从这里起，再按需插行、置 `user_version`，不要手搭只含
/// 几列的局部表：开库形状对账在测试态遇到已存在表缺列会直接抛错（F8），局部表的
/// 缺列既不是真实老库的样子，也会把台阶本身的缺陷混进夹具噪声里。
void seedRealV75Schema(CommonDatabase raw) {
  raw.execute(File('test/fixtures/fushi_db_v75_schema.sql').readAsStringSync());
}
