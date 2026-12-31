// tests-for-changes: fushi/integration_test/**
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';

/// BUG-1352 守卫：`packages/*/test/` 下不得再出现 schemaVersion 的**等值**断言。
///
/// 背景：`FushiDatabase.schemaVersion` 每次加迁移都 +1，而「当前恰好是第几版」
/// 的等值断言散落在两个互不相干的测试根：
///   - `fushi/test/` —— 由本仓约定的本地全量门（`flutter_test_failures.dart`
///     在 `fushi/` 下跑）覆盖，schema bump 时作者一次批量替换就全改到；
///   - `packages/*/test/` —— 只由 CI 的 `Run package tests` 步骤覆盖，本地全量
///     门根本不跑，于是同一次批量替换够不着。
///
/// 结果就是 v65 → v66（PR#663，collection_relations + video_scrape_meta
/// .episode_number）时 `packages/fushi_core/test/mihon_database_test.dart`
/// 的 `expect(database.schemaVersion, 65)` 漏改，本地 `fushi/` 全量 16771 条
/// 全绿、CI 的 `Run package tests` 跑到第 40 条就红，develop 上 `Build Release
/// APK`（本仓真正的单测合并门）连红 5 个 commit。
///
/// 修法不是「每次记得多改一处」，而是消除这个跨根漂移源：package 侧的测试只该
/// 断言「本用例依赖的表已进入 schema」，即下界 `greaterThanOrEqualTo(<引入版本>)`。
/// 「当前是第几版」的等值守卫留在迁移阶梯测试 `fushi/test/database/` 里——那儿
/// 本来就是它的家，也在同一个批量替换半径内。
void main() {
  final Directory packagesDir = Directory('../packages');

  test('packages 目录存在', () {
    expect(
      packagesDir.existsSync(),
      isTrue,
      reason: 'expected ${packagesDir.absolute.path}',
    );
  });

  test('packages/*/test 下的 schemaVersion 断言必须是下界而非等值', () {
    if (!packagesDir.existsSync()) {
      fail(
        '../packages 不存在——静默 return 会让这条守卫整条变绿（扫不到 = 没违规），'
        '这正是本轮要消灭的假绿形态。请在 fushi/ 包根下运行。',
      );
    }

    final List<String> offenders = <String>[];
    int scannedFiles = 0;

    for (final FileSystemEntity pkg in packagesDir.listSync()) {
      if (pkg is! Directory) continue;
      final Directory testDir = Directory('${pkg.path}/test');
      if (!testDir.existsSync()) continue;

      for (final FileSystemEntity entity in testDir.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        scannedFiles++;
        final String source = entity.readAsStringSync();
        if (!source.contains('schemaVersion') || !source.contains('expect')) {
          continue;
        }
        final CompilationUnit unit = parseString(
          content: source,
          throwIfDiagnostics: false,
        ).unit;
        final List<String> rawLines = source.split('\n');
        for (final MethodInvocation call in _expectCalls(unit)) {
          final List<Expression> args = _positionalArgs(call);
          if (args.length < 2) continue;
          final Expression actual = _unwrapEquals(args[0]);
          final Expression matcher = _unwrapEquals(args[1]);
          if (_isSchemaVersionExpr(actual) && matcher is IntegerLiteral) {
            final int line = unit.lineInfo.getLocation(call.offset).lineNumber;
            offenders.add(
              '${entity.path.replaceAll(r'\', '/')}:$line: '
              '${rawLines[line - 1].trim()}',
            );
          }
        }
      }
    }

    expectScanScale(
      scannedFiles,
      what: 'packages/*/test 下的 .dart',
      atLeast: 50,
      measured: 72,
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'package 侧测试跑在 CI 的 `Run package tests` 里，拿不到 fushi/test '
          '那次批量替换，schema bump 必漏改。改成下界断言，例如\n'
          '  expect(db.schemaVersion, greaterThanOrEqualTo(65),\n'
          "      reason: 'v65 = <本用例依赖的表>');\n"
          '违规位置：\n${offenders.join('\n')}',
    );
  });

  // F8（migration-ladder-patch-stack）：`FushiDatabase.schemaVersion` 就是
  // `=> kFushiDbSchemaVersion`，`expect(db.schemaVersion, kFushiDbSchemaVersion)`
  // 拿常量和它自己比，永远绿，什么都没测到；曾经散在约 96 处迁移测试里，给人
  // 「升级跑完了」的假象。升级是否真的落到当前版本要断言库里的 `user_version`
  // （`PRAGMA user_version` 读出来与 `schemaVersion` 比），升级结果的形状由
  // `packages/fushi_core/test/schema_upgrade_equivalence_test.dart` 与新装逐项对账。
  //
  // 按 `expect` 的实参判：两侧一边是 `….schemaVersion`、另一边是（可被 `equals(…)`
  // 包着的）`kFushiDbSchemaVersion` 就算，实参顺序、换行与包装写法都不影响。
  test('测试里不得拿 schemaVersion 与 kFushiDbSchemaVersion 自比（恒真断言）', () {
    final List<Directory> roots = <Directory>[
      Directory('test'),
      Directory('integration_test'),
      for (final FileSystemEntity pkg in packagesDir.listSync())
        if (pkg is Directory) Directory('${pkg.path}/test'),
    ];
    final List<String> offenders = <String>[];
    int scannedFiles = 0;
    for (final Directory root in roots) {
      if (!root.existsSync()) continue;
      for (final FileSystemEntity entity in root.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        scannedFiles++;
        final String source = entity.readAsStringSync();
        for (final int offset in schemaVersionTautologyOffsets(source)) {
          final int line = '\n'.allMatches(source.substring(0, offset)).length;
          offenders.add('${entity.path.replaceAll(r'\', '/')}:${line + 1}');
        }
      }
    }
    expectScanScale(
      scannedFiles,
      what: 'fushi/test、fushi/integration_test 与 packages/*/test 下的 .dart',
      atLeast: 6000,
      measured: 7425,
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'schemaVersion 恒等于 kFushiDbSchemaVersion，这条断言永远绿。要验升级'
          '落到当前版本就读库里的 PRAGMA user_version：\n${offenders.join('\n')}',
    );
  });

  test('恒真断言识别覆盖各种写法', () {
    expect(
      schemaVersionTautologyOffsets(
        'expect(db.schemaVersion, kFushiDbSchemaVersion);\n'
        'expect(kFushiDbSchemaVersion, db.schemaVersion);\n'
        'expect(db.schemaVersion, equals(kFushiDbSchemaVersion));\n'
        'expect(\n  equals(kFushiDbSchemaVersion),\n  a.b.schemaVersion,\n);\n'
        'expectLater(db.schemaVersion, kFushiDbSchemaVersion);\n',
      ),
      hasLength(5),
    );
    expect(
      schemaVersionTautologyOffsets(
        'expect(await userVersionOf(db), kFushiDbSchemaVersion);\n'
        'expect(db.schemaVersion, greaterThanOrEqualTo(120));\n'
        "expect(f(db.schemaVersion, kFushiDbSchemaVersion), isTrue, reason: ',(');\n",
      ),
      isEmpty,
    );
  });
}

Iterable<MethodInvocation> _expectCalls(CompilationUnit unit) =>
    nodesOf<MethodInvocation>(unit).where(
      (MethodInvocation call) =>
          isBareCall(call) &&
          (call.methodName.name == 'expect' ||
              call.methodName.name == 'expectLater'),
    );

List<Expression> _positionalArgs(MethodInvocation call) => <Expression>[
  for (final Argument arg in call.argumentList.arguments)
    if (arg is! NamedArgument) arg.argumentExpression,
];

Expression _unwrapEquals(Expression expr) {
  if (expr is ParenthesizedExpression) return _unwrapEquals(expr.expression);
  if (expr is AwaitExpression) return _unwrapEquals(expr.expression);
  if (expr is MethodInvocation &&
      isBareCall(expr) &&
      expr.methodName.name == 'equals') {
    final List<Expression> args = _positionalArgs(expr);
    if (args.length == 1) return _unwrapEquals(args.single);
  }
  return expr;
}

bool _isSchemaVersionExpr(Expression expr) => switch (expr) {
  SimpleIdentifier(name: 'schemaVersion') => true,
  PrefixedIdentifier(identifier: SimpleIdentifier(name: 'schemaVersion')) =>
    true,
  PropertyAccess(propertyName: SimpleIdentifier(name: 'schemaVersion')) => true,
  _ => false,
};

bool _isSchemaConstExpr(Expression expr) =>
    expr is SimpleIdentifier && expr.name == 'kFushiDbSchemaVersion';

/// [source] 里每条「`schemaVersion` 与 `kFushiDbSchemaVersion` 自比」的
/// `expect` / `expectLater` 调用起点（按语法树解析，注释与字符串天然不计）。
List<int> schemaVersionTautologyOffsets(String source) {
  if (!source.contains('schemaVersion') ||
      !source.contains('kFushiDbSchemaVersion')) {
    return const <int>[];
  }
  const String wrapper = 'void _() {\n';
  final ParseStringResult direct = parseString(
    content: source,
    throwIfDiagnostics: false,
  );
  CompilationUnit unit = direct.unit;
  int shift = 0;
  if (direct.errors.isNotEmpty) {
    final ParseStringResult wrapped = parseString(
      content: '$wrapper$source\n}',
      throwIfDiagnostics: false,
    );
    if (wrapped.errors.length < direct.errors.length) {
      unit = wrapped.unit;
      shift = wrapper.length;
    }
  }
  final List<int> out = <int>[];
  for (final MethodInvocation call in _expectCalls(unit)) {
    final List<Expression> args = _positionalArgs(call);
    if (args.length < 2) continue;
    final Expression a = _unwrapEquals(args[0]);
    final Expression b = _unwrapEquals(args[1]);
    final bool tautology =
        (_isSchemaVersionExpr(a) && _isSchemaConstExpr(b)) ||
        (_isSchemaVersionExpr(b) && _isSchemaConstExpr(a));
    if (tautology) out.add(call.offset - shift);
  }
  return out;
}
