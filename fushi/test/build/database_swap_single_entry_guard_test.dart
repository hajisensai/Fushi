// tests-for-changes: fushi/lib/**, packages/fushi_core/lib/src/database/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 换掉 / 挪走库文件只有一个入口（拍板 design-db-swap-handover）：fushi_core 的
/// `runDatabaseSwap`（持 `fushi.db.open.lock` 排他锁，拿不到先让 `:popup` 等交出库，还拿不到整体
/// 拒绝），app 层再经 `AppModel.swapDatabaseFiles`（先关本进程的库）。以前每条换库流程各自
/// `closeDatabase()` 后直接换文件，只关了本进程：Android 的 `:popup` 接着往挪走的旧文件里写。
///
/// 这里钉三件事：① 每个换库原语的本体都包在 `runDatabaseSwap` 里；② app 里每个调用换库原语的
/// 地方都在 `swapDatabaseFiles(...)` 的参数里、不再自己 `closeDatabase()`；③ `runDatabaseSwap`
/// 在 app 里只有这两处调用者——新加的换库流程要么复用原语，要么走 `swapDatabaseFiles`。
void main() {
  const String appModel = 'lib/src/models/app_model.dart';
  const String restorePart = 'lib/src/sync/backup_service/restore.part.dart';
  const String restorePoints =
      '../packages/fushi_core/lib/src/database/restore_points.dart';
  const String database =
      '../packages/fushi_core/lib/src/database/database.dart';

  /// app 里调用换库原语的写法（定义处除外）。
  final RegExp swapPrimitiveCall = RegExp(
    r'BackupRestoreService\.(restoreBackup|mergeRestoreBackup|mergeFromOverwriteSnapshot)\(|'
    r'\.rollback\(\s*<RestorePointRollbackPlan>|'
    r'DataRootMigrator\(\)\.migrate\(',
  );
  final RegExp swapEntry = RegExp(r'swapDatabaseFiles<[^>]*>\(');

  /// [code] 里 [openParen]（一个 `(`）对应的 `)` 的位置（字符串、注释已掩码）。
  int matchingParen(String code, int openParen) {
    int depth = 0;
    for (int i = openParen; i < code.length; i++) {
      final String c = code[i];
      if (c == '(') depth++;
      if (c == ')' && --depth == 0) return i;
    }
    return code.length;
  }

  test('换库原语的本体都包在 runDatabaseSwap 里', () {
    final String restore = maskComments(File(restorePart).readAsStringSync());
    for (final String signature in <String>[
      'static Future<void> restoreBackup({',
      'static Future<void> mergeFromOverwriteSnapshot({',
      'static Future<List<SrsBackupMergeResult>> mergeRestoreBackup({',
    ]) {
      final int at = restore.indexOf(signature);
      expect(at, isNonNegative, reason: signature);
      final int arrow = restore.indexOf('}) => runDatabaseSwap<', at);
      final int nextBrace = restore.indexOf('}) async {', at);
      expect(
        arrow,
        allOf(isNonNegative, lessThan(nextBrace)),
        reason: '$signature 的本体要写成 `=> runDatabaseSwap<…>(dbDirectory, …)`',
      );
    }
    final String points = maskComments(File(restorePoints).readAsStringSync());
    for (final String signature in <String>[
      'Future<List<RestorePoint>> rollback(',
      'Future<void> settleBeforeOpen()',
    ]) {
      expect(
        methodBody(points, signature),
        contains('runDatabaseSwap<'),
        reason: signature,
      );
    }
  });

  test('活连接持开库共享锁，关库等开库 isolate 退出', () {
    final String db = maskComments(File(database).readAsStringSync());
    final String openDb = methodBody(db, 'LazyDatabase _openDb(');
    expect(openDb, contains('DatabaseOpenLock.acquireShared('));
    expect(openDb, contains('openLock.release'));
    expect(
      methodBody(db, 'Future<void> close() async {'),
      contains('await _openedRef?.closed;'),
    );
  });

  test('AppModel.swapDatabaseFiles 先关本进程的库，再经 runDatabaseSwap', () {
    final String src = maskComments(File(appModel).readAsStringSync());
    final String body = methodBody(src, 'Future<T> swapDatabaseFiles<T>(');
    final int close = body.indexOf('_closeDatabaseSession()');
    final int swap = body.indexOf('runDatabaseSwap<T>(');
    expect(close, isNonNegative);
    expect(swap, greaterThan(close));
  });

  test('app 里调换库原语的地方都在 swapDatabaseFiles(...) 里、不再自己关库', () {
    final List<String> offenders = <String>[];
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.path.endsWith(restorePart)) continue;
      final String code = f.maskedCode;
      final List<RegExpMatch> calls = swapPrimitiveCall
          .allMatches(f.masked)
          .toList();
      if (calls.isEmpty) continue;
      final List<(int, int)> entries = <(int, int)>[
        for (final RegExpMatch m in swapEntry.allMatches(code))
          (m.end - 1, matchingParen(code, m.end - 1)),
      ];
      for (final RegExpMatch call in calls) {
        final bool inside = entries.any(
          ((int, int) e) => call.start > e.$1 && call.start < e.$2,
        );
        if (!inside) {
          final int line = '\n'
              .allMatches(code.substring(0, call.start))
              .length;
          offenders.add('${f.path}:${line + 1} ${call.group(0)}');
        }
      }
      // AppModel 自己的关库（退出、重试）不是换库；换库流程的关库收在 swapDatabaseFiles 里。
      if (!f.path.endsWith(appModel) && code.contains('closeDatabase()')) {
        offenders.add(
          '${f.path}: 换库流程里自己 closeDatabase()（交给 swapDatabaseFiles）',
        );
      }
    }
    expect(offenders, isEmpty);
  });

  test('runDatabaseSwap 在 app 里只有 swapDatabaseFiles 与备份恢复原语两处调用者', () {
    final RegExp call = RegExp(r'runDatabaseSwap<');
    final List<String> callers = <String>[
      for (final SourceFile f in dartSourcesUnder('lib'))
        if (call.hasMatch(f.maskedCode)) f.path,
    ];
    expect(callers.toSet(), <String>{appModel, restorePart});
  });
}
