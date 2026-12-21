// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_core/lib/src/database/**

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';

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

  const Set<String> restorePrimitives = <String>{
    'restoreBackup',
    'mergeRestoreBackup',
    'mergeFromOverwriteSnapshot',
  };

  /// `runDatabaseSwap<…>(…)`：带类型实参的调用（与 `swapDatabaseFiles<…>(…)` 同口径）。
  bool isGenericCall(MethodInvocation call, String name) =>
      call.methodName.name == name && call.typeArguments != null;

  /// [node] 是否落在某个 `swapDatabaseFiles<…>(…)` 调用的实参里。
  bool insideSwapEntry(AstNode node) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is ArgumentList) {
        final AstNode? call = p.parent;
        if (call is MethodInvocation &&
            isGenericCall(call, 'swapDatabaseFiles')) {
          return true;
        }
      }
    }
    return false;
  }

  /// app 里调用换库原语的写法（定义处除外）：`BackupRestoreService.<原语>(`、
  /// `<x>.rollback(<RestorePointRollbackPlan>[…])`、`DataRootMigrator().migrate(`。
  bool isSwapPrimitiveCall(MethodInvocation call) {
    final String name = call.methodName.name;
    final Expression? receiver = receiverOf(call);
    if (receiver == null) return false;
    if (restorePrimitives.contains(name)) {
      return receiver is SimpleIdentifier &&
          receiver.name == 'BackupRestoreService';
    }
    if (name == 'rollback') {
      final List<Argument> args = call.argumentList.arguments;
      return args.isNotEmpty &&
          args.first is ListLiteral &&
          (args.first as ListLiteral).typeArguments?.toSource() ==
              '<RestorePointRollbackPlan>';
    }
    if (name == 'migrate') {
      return receiver is MethodInvocation &&
          isBareCall(receiver) &&
          receiver.methodName.name == 'DataRootMigrator' &&
          receiver.argumentList.arguments.isEmpty;
    }
    return false;
  }

  test('换库原语的本体都包在 runDatabaseSwap 里', () {
    final DartSource restore = DartSource.file(restorePart);
    for (final String name in restorePrimitives) {
      final AstNode method = restore.declaration(
        name,
        owner: 'BackupRestoreService',
      );
      expect(method, isA<MethodDeclaration>(), reason: name);
      final FunctionBody body = (method as MethodDeclaration).body;
      expect(
        body,
        isA<ExpressionFunctionBody>(),
        reason: '$name 的本体要写成 `=> runDatabaseSwap<…>(dbDirectory, …)`',
      );
      final Expression expression = (body as ExpressionFunctionBody).expression;
      expect(
        expression is MethodInvocation &&
            isGenericCall(expression, 'runDatabaseSwap'),
        isTrue,
        reason: '$name 的本体要写成 `=> runDatabaseSwap<…>(dbDirectory, …)`',
      );
    }
    final DartSource points = DartSource.file(restorePoints);
    for (final String name in <String>['rollback', 'settleBeforeOpen']) {
      final FunctionBody body = points.body(name, owner: 'RestorePointStore');
      expect(
        callsNamed(
          body,
          'runDatabaseSwap',
        ).whereType<MethodInvocation>().any((c) => c.typeArguments != null),
        isTrue,
        reason: '$name 要调 runDatabaseSwap<…>',
      );
    }
  });

  test('BUG-6060：先持换库锁补完覆盖导入，再开正式主库与复习库', () {
    final FunctionBody init = DartSource.file(
      appModel,
    ).body('_initialiseOnce', owner: 'AppModel');
    final Expression recovery = callsNamed(
      init,
      'recoverPendingRestore',
    ).single;
    expect(
      recovery.offset,
      lessThan(callsNamed(init, '_openDatabaseSession').first.offset),
    );
    final FunctionBody restore = DartSource.file(
      restorePart,
    ).body('recoverPendingRestore', owner: 'BackupRestoreService');
    final Expression swap = callsNamed(restore, 'runDatabaseSwap').single;
    expect(callsNamed(swap, '_recoverPendingRestoreLocked'), hasLength(1));
  });

  test('活连接持开库共享锁，关库等开库 isolate 退出', () {
    final DartSource db = DartSource.file(database);
    final FunctionBody openDb = db.body('_openDb');
    expect(
      callsNamed(openDb, 'acquireShared').whereType<MethodInvocation>().any((
        MethodInvocation c,
      ) {
        final Expression? r = receiverOf(c);
        return r is SimpleIdentifier && r.name == 'DatabaseOpenLock';
      }),
      isTrue,
      reason: '_openDb 要调 DatabaseOpenLock.acquireShared(',
    );
    expect(
      nodesOf<PropertyAccess>(openDb).any(
            (PropertyAccess e) => sameCode(e.toSource(), 'openLock.release'),
          ) ||
          nodesOf<PrefixedIdentifier>(openDb).any(
            (PrefixedIdentifier e) =>
                sameCode(e.toSource(), 'openLock.release'),
          ),
      isTrue,
      reason: '_openDb 要在连接关掉时 openLock.release',
    );
    expect(
      countExpressions(
        db.body('close', owner: 'FushiDatabase'),
        'await _openedRef?.closed',
      ),
      isPositive,
    );
  });

  test('AppModel.swapDatabaseFiles 先关本进程的库，再经 runDatabaseSwap', () {
    final DartSource src = DartSource.file(appModel);
    final FunctionBody body = src.body('swapDatabaseFiles', owner: 'AppModel');
    final List<Expression> closes = callsNamed(body, '_closeDatabaseSession');
    final List<Expression> swaps = callsNamed(body, 'runDatabaseSwap')
        .where((Expression c) => (c as MethodInvocation).typeArguments != null)
        .toList();
    expect(closes, isNotEmpty);
    expect(swaps, isNotEmpty);
    expect(swaps.first.offset, greaterThan(closes.first.offset));
  });

  test('app 里调换库原语的地方都在 swapDatabaseFiles(...) 里、不再自己关库', () {
    final List<String> offenders = <String>[];
    for (final SourceFile f in dartSourcesUnder('lib')) {
      if (f.path.endsWith(restorePart)) continue;
      // 先按文本粗筛（几千个文件逐个解析太慢）；命中才按语法树判。
      if (!f.text.contains('rollback') &&
          !f.text.contains('BackupRestoreService') &&
          !f.text.contains('DataRootMigrator')) {
        continue;
      }
      final CompilationUnit unit = parseString(
        content: f.text,
        throwIfDiagnostics: false,
      ).unit;
      final List<MethodInvocation> calls = nodesOf<MethodInvocation>(
        unit,
      ).where(isSwapPrimitiveCall).toList();
      if (calls.isEmpty) continue;
      for (final MethodInvocation call in calls) {
        if (!insideSwapEntry(call)) {
          final int line = unit.lineInfo.getLocation(call.offset).lineNumber;
          offenders.add('${f.path}:$line ${call.methodName.name}');
        }
      }
      // AppModel 自己的关库（退出、重试）不是换库；换库流程的关库收在 swapDatabaseFiles 里。
      if (!f.path.endsWith(appModel) &&
          nodesOf<MethodInvocation>(unit).any(
            (MethodInvocation c) =>
                c.methodName.name == 'closeDatabase' &&
                c.argumentList.arguments.isEmpty,
          )) {
        offenders.add(
          '${f.path}: 换库流程里自己 closeDatabase()（交给 swapDatabaseFiles）',
        );
      }
    }
    expect(offenders, isEmpty);
  });

  test('runDatabaseSwap 在 app 里只有 swapDatabaseFiles 与备份恢复原语两处调用者', () {
    final List<String> callers = <String>[
      for (final SourceFile f in dartSourcesUnder('lib'))
        if (f.text.contains('runDatabaseSwap<') &&
            nodesOf<MethodInvocation>(
              parseString(content: f.text, throwIfDiagnostics: false).unit,
            ).any((MethodInvocation c) => isGenericCall(c, 'runDatabaseSwap')))
          f.path,
    ];
    expect(callers.toSet(), <String>{appModel, restorePart});
  });
}
