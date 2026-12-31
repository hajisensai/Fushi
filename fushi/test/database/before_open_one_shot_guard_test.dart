// tests-for-changes: packages/fushi_core/lib/src/database/database.dart
// tests-for-changes: packages/fushi_core/lib/src/database/migrations/**
// tests-for-changes: packages/fushi_core/lib/src/storage/root_registry.dart

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// BUG-5849 余项：drift 的 `beforeOpen` / 迁移跑在开库期间的执行器 Zone 里，那个 Zone 带着
/// 只在开库作用域里有效的执行器；在那里建的长期订阅 / 定时器，开库结束后从它发出的查询
/// 永远等不到结果（迁移阶梯测试关库挂死就是这么来的）。约束：`beforeOpen` 与迁移只做一次性
/// 工作，长期订阅在开库后由宿主挂。
///
/// 盘点结论（2026-12-05）：`beforeOpen` 里只有降级 / 最低版本拒绝、形状对账、profiles 错位
/// 修复（一次性）与测试库替宿主绑根（`bindDatabaseDefinedRoots`）。绑根是唯一带长期订阅的
/// 一步，它的订阅回调不进开库 Zone（`_callbacksInDispatcher`），重读换回库的常规执行器
/// （`_refreshZone`）——下面第三条钉住这两件；迁移代码里没有订阅 / 定时器。
void main() {
  final DartSource database = DartSource.file(
    '../packages/fushi_core/lib/src/database/database.dart',
  );
  // `migration` 把升级阶梯（`_upgradeLadderMigration`）的 onUpgrade 包进跨进程升级锁
  // （runUnderUpgradeLock），onCreate / beforeOpen 原样转交；三段内容都在阶梯里。
  final Expression strategy = database.arrowExpression(
    '_upgradeLadderMigration',
    owner: 'FushiDatabase',
  );

  /// 长期订阅 / 定时器 / 后台工作的原语（方法名或构造的类型名）。
  const Set<String> longLived = <String>{
    'listen',
    'periodic',
    'Timer',
    'tableUpdates',
    'watch',
    'watchSingle',
    'watchSingleOrNull',
    'addSnapshotListener',
    'runBackgroundWork',
    'bindDatabaseDefinedRoots',
  };

  Set<String> calledNames(AstNode scope) => <String>{
    for (final MethodInvocation m in nodesOf<MethodInvocation>(scope))
      m.methodName.name,
    for (final InstanceCreationExpression c
        in nodesOf<InstanceCreationExpression>(scope))
      constructedNameOf(c).type,
  };

  test('beforeOpen 只调点名的一次性步骤（加一步 = 改这张表并说明它不留长期订阅）', () {
    final Expression beforeOpen = namedArgumentOf(strategy, 'beforeOpen')!;
    expect(
      calledNames(beforeOpen).difference(<String>{
        // 降级 / 最低版本门槛：抛出即中止开库。
        'FushiDatabaseDowngradeException',
        'UnsupportedLegacySchemaException',
        // 形状对账、profiles 列错位修复：一次性读写。
        '_reconcileSchemaShape',
        'createMigrator',
        '_repairProfilesColumnShift',
        // 测试库替宿主绑根：长期订阅不留在开库 Zone 里（见第三条）。
        'bindDatabaseDefinedRoots',
        // 上次升级的「待完成」标记作废：一次性删一个文件。
        '_settlePendingUpgradeMarker',
      }),
      isEmpty,
    );
  });

  test('onCreate / onUpgrade 与迁移段里没有长期订阅 / 定时器 / 后台工作', () {
    for (final String label in <String>['onCreate', 'onUpgrade']) {
      expect(
        calledNames(namedArgumentOf(strategy, label)!).intersection(longLived),
        isEmpty,
        reason: label,
      );
    }
    // 包阶梯的那一层只拿锁、转交，不另起订阅。
    expect(
      calledNames(
        database.body('migration', owner: 'FushiDatabase'),
      ).intersection(longLived),
      isEmpty,
      reason: 'migration',
    );
    final List<File> migrations =
        Directory('../packages/fushi_core/lib/src/database/migrations')
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'))
            .toList();
    expect(migrations, isNotEmpty);
    for (final File file in migrations) {
      final DartSource unit = DartSource.file(file.path);
      expect(
        calledNames(unit.units.single).intersection(longLived),
        isEmpty,
        reason: file.path,
      );
    }
  });

  test('绑根的订阅回调不进开库 Zone，重读换回库的常规执行器', () {
    final DartSource registry = DartSource.file(
      '../packages/fushi_core/lib/src/storage/root_registry.dart',
    );
    final FunctionBody bind = registry.body('bindDatabaseDefinedRoots');
    final Set<String> identifiers = identifiersIn(bind);
    expect(identifiers, contains('_callbacksInDispatcher'));
    expect(identifiers, contains('_refreshZone'));
  });
}
