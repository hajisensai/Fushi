/// 一个本地发音库文件**能不能用**的唯一判据（BUG-6481）。
///
/// 导入把关、来源列表的「不可用」提示、互联 / 备份「本机已经有这份库」的判断都问这里。
/// 只看文件在不在，会把写了一半的库当成好的：查词永远没有发音，而且之后每次恢复 / 同步都
/// 因为「已存在」跳过，坏文件再也修不好。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:sqlite3/sqlite3.dart';

enum LocalAudioLibraryHealth {
  /// 打得开，有发音库的两张表，且至少有一条录音。
  usable,

  /// 打得开，但不是发音库（缺表）或里面没有录音。
  empty,

  /// 文件不完整 / 已损坏 / 根本不是 SQLite 库。不会自己好，只能换一份文件。
  damaged,

  /// 这次没读成（被占用、没有权限、IO 错误）。文件本身好坏未知，**不能**据此替换它。
  unreadable,

  /// 文件不在本机。
  missing;

  /// 必须换一份文件才能用（重新选择，或者由恢复 / 同步重新落一份）。
  bool get needsReplacement => this == missing || this == damaged;
}

/// `SQLITE_CORRUPT` / `SQLITE_NOTADB`：文件不完整或不是数据库。截断的库在第一条语句就报
/// 前者（文件比库头记的页数短）。
bool isDamagedSqliteError(SqliteException e) =>
    e.resultCode == 11 /* SQLITE_CORRUPT */ ||
    e.resultCode == 26 /* SQLITE_NOTADB */;

/// 只读查看 [dbPath]，不改动文件。同步开库：UI isolate 上用
/// [probeLocalAudioLibraryInBackground]。[error] 是没读成时的底层错误。
({LocalAudioLibraryHealth health, Object? error}) probeLocalAudioLibrary(
  String dbPath,
) {
  if (dbPath.isEmpty || !File(dbPath).existsSync()) {
    return (health: LocalAudioLibraryHealth.missing, error: null);
  }
  Database? db;
  try {
    db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    final Set<Object?> tables = <Object?>{
      for (final Row r in db.select(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name IN ('entries', 'android')",
      ))
        r['name'],
    };
    final bool usable =
        tables.length == 2 &&
        db.select('SELECT 1 FROM android LIMIT 1').isNotEmpty;
    return (
      health: usable
          ? LocalAudioLibraryHealth.usable
          : LocalAudioLibraryHealth.empty,
      error: null,
    );
  } on SqliteException catch (e) {
    return (
      health: isDamagedSqliteError(e)
          ? LocalAudioLibraryHealth.damaged
          : LocalAudioLibraryHealth.unreadable,
      error: e,
    );
  } finally {
    db?.dispose();
  }
}

/// [probeLocalAudioLibrary] 的后台 isolate 版，只回结论。
Future<LocalAudioLibraryHealth> probeLocalAudioLibraryInBackground(
  String dbPath,
) => runIsolateWithRoots(() => probeLocalAudioLibrary(dbPath).health);

/// 本机「有」[dbPath] 这份库：文件在、且不是残缺的。同步两端判断「有没有、要不要拉 / 推」
/// 都用它——残缺的库算「有」，好的那份就既不会被拉下来、也推不过去，坏的还会传给别的设备。
Future<bool> hasLocalAudioLibrary(String dbPath) async =>
    !(await probeLocalAudioLibraryInBackground(dbPath)).needsReplacement;
