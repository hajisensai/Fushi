// 升级前快照（设计 §2.4）的判定：快照必须是升级前那份库的原样，而且不留暂存件。
//
// 并发升级用例与崩溃重入用例共用：前者验「两方同时升级只写出一份完整快照」，后者验「上次
// 升级中途崩溃时快照已在，重开不重做」（快照是 182 形态唯一可信的副本，重做就会把迁移了
// 一半的库 VACUUM 成快照）。
import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show fushiDatabaseFileName, kV183SnapshotSuffix;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'fixture_db.dart';
import 'fixture_sql.dart';

/// [fixture] 原样的整库导出（不抹任何列）。
String pristineFixtureDump(ReleaseFixture fixture) {
  final sqlite3.Database db = sqlite3.sqlite3.openInMemory();
  try {
    loadDump(db, fixture.file.readAsStringSync());
    return dumpDatabase(db);
  } finally {
    db.close();
  }
}

/// 断言 [dbDir] 里的 `fushi.db.pre-v183` 存在、完好、整库导出与 [pristineDump]（升级前
/// 那份库）逐字节相同，且目录里没有快照暂存件（`fushi.db.pre-v183.<pid>.tmp`）残留；返回
/// 快照导出，供 `expectCrashReentrant` 的 `extraState` 一并与基线比较。
String expectPristinePreV183Snapshot(
  Directory dbDir,
  String pristineDump, {
  String context = '',
}) {
  final String snapshotName = '$fushiDatabaseFileName$kV183SnapshotSuffix';
  final File snapshot = File(p.join(dbDir.path, snapshotName));
  expect(snapshot.existsSync(), isTrue, reason: '$context没有升级前快照');
  final List<String> staging = <String>[
    for (final FileSystemEntity e in dbDir.listSync())
      if (e is File &&
          p.basename(e.path).startsWith('$snapshotName.') &&
          p.basename(e.path).endsWith('.tmp'))
        p.basename(e.path),
  ];
  expect(staging, isEmpty, reason: '$context快照暂存件残留');
  readDatabase(snapshot.path, (sqlite3.Database db) {
    expect(
      db.select('PRAGMA integrity_check').first.values.first,
      'ok',
      reason: '$context快照库损坏',
    );
  });
  final String dump = dumpDatabaseFile(
    snapshot.path,
    volatileColumns: const <String>{},
  );
  expect(dump, pristineDump, reason: '$context快照不是升级前那份库的原样');
  return dump;
}
