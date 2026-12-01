import 'dart:io';

import 'package:sqlite3/common.dart' show CommonDatabase;

/// v75（`kMinSupportedSchemaVersion`，最老能升级的库）的**真实** schema 夹具：v75 那一版
/// 代码新装出来的 sqlite_master（来源见文件头），一行一条语句。
///
/// 迁移测试要「一个老库」时从这里取表的真实定义，再按需插行、补后续台阶加的列、置
/// `user_version`，不要手搭只含几列的局部表：开库形状对账在测试态遇到已存在表缺列会
/// 直接抛错（F8），局部表的缺列既不是真实老库的样子，也会把台阶本身的缺陷混进夹具
/// 噪声里。fushi_core 的测试在包目录下跑，app 的测试在 `fushi/` 下跑（经相对路径
/// import 本文件），两处的工作目录都认。
const List<String> _fixtureCandidates = <String>[
  'test/fixtures/fushi_db_v75_schema.sql',
  '../packages/fushi_core/test/fixtures/fushi_db_v75_schema.sql',
];

List<String> _fixtureStatements() {
  for (final String path in _fixtureCandidates) {
    final File file = File(path);
    if (!file.existsSync()) continue;
    return <String>[
      for (final String line in file.readAsLinesSync())
        if (line.startsWith('CREATE ')) line,
    ];
  }
  throw StateError(
    '找不到 v75 schema 夹具（工作目录 ${Directory.current.path}，'
    '找过 ${_fixtureCandidates.join('、')}）',
  );
}

final RegExp _tableNameRe = RegExp(r'^CREATE TABLE "(\w+)"');
final RegExp _indexTableRe = RegExp(r'\bON\s+"?(\w+)"?\s*\(');

/// 在 [raw] 上铺出 v75 的真实形状。[tables] 为 null 时铺整库；给了就只铺这几张表
/// （连同建在它们上的索引）——起点版本高于 v75 的测试用它：只取被测的表，其余表
/// 由开库按当前形状整表新建，免得整库 v75 形状里那些被跳过的台阶本该改的表漂移。
void seedRealV75Schema(CommonDatabase raw, {Iterable<String>? tables}) {
  final Set<String>? wanted = tables?.toSet();
  final Set<String> seeded = <String>{};
  for (final String statement in _fixtureStatements()) {
    final String? table = statement.startsWith('CREATE TABLE')
        ? _tableNameRe.firstMatch(statement)?.group(1)
        : _indexTableRe.firstMatch(statement)?.group(1);
    if (wanted != null && !wanted.contains(table)) continue;
    raw.execute(statement);
    if (statement.startsWith('CREATE TABLE')) seeded.add(table!);
  }
  if (wanted != null && !seeded.containsAll(wanted)) {
    throw ArgumentError.value(
      wanted.difference(seeded).join(', '),
      'tables',
      'v75 schema 夹具里没有这些表',
    );
  }
}
