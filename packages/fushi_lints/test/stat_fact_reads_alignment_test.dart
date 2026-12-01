import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:fushi_lints/src/ledger/stat_fact_reads_via_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `fushi_stat_fact_reads_via_service` 的清单对齐（真实仓库）：规则管的读取清单
/// （[StatFactReads.factReads]）是手写的，事实面（`packages/fushi_engine/lib/stats/`）
/// 加一种读取时没有东西提醒要把它加进去，守卫就静默漏掉这一类。这里枚举事实面实际
/// 调到的每个 `FushiDatabase` 实例方法，要求它在 [StatFactReads.factReads] 或
/// [StatFactReads.nonFactReads] 之一（照 `op_catalog_ratchet_guard_test` 的做法：新东西
/// 没登记就红）；反过来两份清单里的名字都得是库里真有的方法（改名后清单没跟就红）。
///
/// 判据是名字：库方法从 `fushi_core` 的 `database.dart` 及其手写 part 里的实例方法
/// 声明取（生成的 `database.g.dart` 只有表访问器与行类，不算）；事实面一侧取所有带
/// 接收者的调用 / 属性引用（`db.xxx(...)`、tear-off）。只解析不分析，零依赖、毫秒级；
/// 解析按分析器最新语言版本，旧语言版本才允许的写法（如 `final` 形参）只出语法诊断、
/// 不影响声明与调用的结构，所以不因诊断抛错。
void main() {
  // 包测试从 packages/fushi_lints 跑，仓库根在两级之上。
  final Directory repoRoot = Directory.current.parent.parent;
  final String databaseDir = p.join(
    repoRoot.path,
    'packages',
    'fushi_core',
    'lib',
    'src',
    'database',
  );
  final Set<String> databaseMethods = _databaseInstanceMethods(databaseDir);
  final Directory factsDir = Directory(
    p.join(repoRoot.path, 'packages', 'fushi_engine', 'lib', 'stats'),
  );

  test('枚举没塌', () {
    expect(databaseMethods.length, greaterThan(200), reason: '库方法没扫到');
    expect(databaseMethods, contains('getStudySegments'));
    expect(factsDir.existsSync(), isTrue);
  });

  test('事实面调到的每个库方法都登记在 factReads 或 nonFactReads', () {
    final Map<String, Set<String>> used = <String, Set<String>>{};
    for (final File f in _dartFiles(factsDir)) {
      final _ReceiverMembers v = _ReceiverMembers();
      parseFile(
        path: f.path,
        featureSet: FeatureSet.latestLanguageVersion(),
        throwIfDiagnostics: false,
      ).unit.accept(v);
      for (final String name in v.names.where(databaseMethods.contains)) {
        (used[name] ??= <String>{}).add(
          p.relative(f.path, from: repoRoot.path).replaceAll(r'\', '/'),
        );
      }
    }
    expect(used, contains('getStudySegments'), reason: '事实面调用没扫到');
    final List<String> unlisted = <String>[
      for (final MapEntry<String, Set<String>> e in used.entries)
        if (!StatFactReads.factReads.contains(e.key) &&
            !StatFactReads.nonFactReads.containsKey(e.key))
          '${e.key}（${e.value.join(', ')}）',
    ];
    expect(
      unlisted,
      isEmpty,
      reason:
          '事实面调了没登记的库方法：统计行读取加进 StatFactReads.factReads（别处的'
          '现有调用方逐条记账或迁到事实面），共享读取 / 写入 / 判据加进 '
          'StatFactReads.nonFactReads 并写理由'
          '（packages/fushi_lints/lib/src/ledger/stat_fact_reads_via_service.dart）。',
    );
  });

  test('两份清单不相交，且都是库里真有的方法', () {
    expect(
      StatFactReads.factReads.intersection(
        StatFactReads.nonFactReads.keys.toSet(),
      ),
      isEmpty,
    );
    final List<String> missing = <String>[
      for (final String name in <String>{
        ...StatFactReads.factReads,
        ...StatFactReads.nonFactReads.keys,
      })
        if (!databaseMethods.contains(name)) name,
    ];
    expect(missing, isEmpty, reason: '库里已没有这些方法：清单跟着改名 / 删除');
  });
}

Iterable<File> _dartFiles(Directory dir) => dir
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'));

/// `database.dart` 与它的手写 part 里声明的公开实例方法名。
Set<String> _databaseInstanceMethods(String databaseDir) {
  final File library = File(p.join(databaseDir, 'database.dart'));
  final CompilationUnit unit = parseFile(
    path: library.path,
    featureSet: FeatureSet.latestLanguageVersion(),
    throwIfDiagnostics: false,
  ).unit;
  final List<File> files = <File>[
    library,
    for (final PartDirective d in unit.directives.whereType<PartDirective>())
      if (d.uri.stringValue case final String uri when !uri.endsWith('.g.dart'))
        File(p.join(databaseDir, uri)),
  ];
  final Set<String> names = <String>{};
  for (final File f in files) {
    final CompilationUnit u = f.path == library.path
        ? unit
        : parseFile(
            path: f.path,
            featureSet: FeatureSet.latestLanguageVersion(),
            throwIfDiagnostics: false,
          ).unit;
    for (final CompilationUnitMember m in u.declarations) {
      final Iterable<ClassMember> members = switch (m) {
        ClassDeclaration(:final ClassBody body) => body.members,
        MixinDeclaration(:final ClassBody body) => body.members,
        _ => const <ClassMember>[],
      };
      for (final MethodDeclaration d
          in members.whereType<MethodDeclaration>()) {
        final String name = d.name.lexeme;
        if (d.isStatic || d.isGetter || d.isSetter || d.isOperator) continue;
        if (name.startsWith('_')) continue;
        names.add(name);
      }
    }
  }
  return names;
}

/// 带接收者的成员引用名：`x.m(...)`、`x.m`（tear-off）、`x?.m`。
class _ReceiverMembers extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};

  // 文档注释里的 `[FushiDatabase.xxx]` 不是调用。
  @override
  void visitComment(Comment node) {}

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target != null) names.add(node.methodName.name);
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    names.add(node.propertyName.name);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    names.add(node.identifier.name);
    super.visitPrefixedIdentifier(node);
  }
}
