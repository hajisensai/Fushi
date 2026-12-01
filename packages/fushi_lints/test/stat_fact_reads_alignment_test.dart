import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:fushi_lints/src/ledger/stat_fact_reads_via_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `fushi_stat_fact_reads_via_service` 的清单对齐（真实仓库）。规则管的读取清单
/// （[StatFactReads.factReads]）是手写的，这里从两头钉住它不漏：
///
/// 1. **按表划定**：`fushi_core` 的 `database.dart` 及其手写 part 里，方法体（含它
///    经名字调到的库内方法，传递闭包）碰到统计事实表（[StatFactReads.statTables]：
///    表访问器 `studySegments` 等，或 SQL 文本里的表名 `study_segments` 等）的每个
///    公开方法，必须登记在 [StatFactReads.factReads] 或 [StatFactReads.nonFactReads]
///    （写理由）。库里新增一个统计读取方法、不登记就红——不靠「事实面调了谁」反推，
///    事实面不调的同类读取（页面自己算统计的那种）也逃不掉。
/// 2. **事实面一侧**：`packages/fushi_engine/lib/stats/` 调到的每个库方法也必须在两份
///    清单之一（事实面开始依赖一个非统计表的共享读取时，明确记一笔）。
///
/// 反过来两份清单里的名字都得是库里真有的方法（改名后清单没跟就红）。
///
/// 只解析不分析，零依赖、毫秒级；判据是名字。解析按分析器最新语言版本，旧语言版本才
/// 允许的写法（如 `final` 形参）只出语法诊断、不影响声明与调用的结构，所以不因诊断抛错。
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
  final Map<String, _DbMethod> databaseMethods = _databaseMethods(databaseDir);
  // 公开实例方法（不含 getter / 静态方法）：事实面一侧只核对这些库读取 / 写入。
  final Set<String> publicMethods = <String>{
    for (final _DbMethod m in databaseMethods.values)
      if (m.isPublic && !m.isStatic && !m.isGetter) m.name,
  };
  final Directory factsDir = Directory(
    p.join(repoRoot.path, 'packages', 'fushi_engine', 'lib', 'stats'),
  );

  test('枚举没塌', () {
    expect(publicMethods.length, greaterThan(200), reason: '库方法没扫到');
    expect(publicMethods, contains('getStudySegments'));
    expect(factsDir.existsSync(), isTrue);
  });

  test('碰到统计事实表的每个公开库方法都登记在 factReads 或 nonFactReads', () {
    final Set<String> touching = _touchingStatTables(databaseMethods);
    // 自检：直接引用表访问器的、只在 SQL 文本里写表名的两种形态都扫得到。
    expect(
      touching,
      containsAll(<String>[
        'getStudySegments',
        'getGalgameDailySecondsByGame',
        'getGalgamePlayTotals',
      ]),
    );
    final List<String> unlisted = <String>[
      for (final String name in touching.toList()..sort())
        if (databaseMethods[name]!.isPublic &&
            !StatFactReads.factReads.contains(name) &&
            !StatFactReads.nonFactReads.containsKey(name))
          name,
    ];
    expect(
      unlisted,
      isEmpty,
      reason:
          '这些库方法读 / 写统计事实表却没登记：统计行读取加进 '
          'StatFactReads.factReads（别处的现有调用方迁到事实面或逐条记账），写入 / '
          '同步原始行 / 共享判据加进 StatFactReads.nonFactReads 并写理由'
          '（packages/fushi_lints/lib/src/ledger/stat_fact_reads_via_service.dart）：\n'
          '${unlisted.join('\n')}',
    );
  });

  test('事实面调到的每个库方法都登记在 factReads 或 nonFactReads', () {
    final Map<String, Set<String>> used = <String, Set<String>>{};
    for (final File f in _dartFiles(factsDir)) {
      final _MemberNames v = _MemberNames();
      _parse(f).accept(v);
      for (final String name in v.names.where(publicMethods.contains)) {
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
        if (!(databaseMethods[name]?.isPublic ?? false)) name,
    ];
    expect(missing, isEmpty, reason: '库里已没有这些方法：清单跟着改名 / 删除');
  });

  test('成员名收集不要求显式接收者（级联、隐式 this 也算）', () {
    final CompilationUnit unit = parseString(
      content: '''
void f(dynamic db) {
  db.a();
  db..b()..c;
  d();
  db?.e;
  final Object g = db.f;
}
''',
      featureSet: FeatureSet.latestLanguageVersion(),
      throwIfDiagnostics: false,
    ).unit;
    final _MemberNames v = _MemberNames();
    unit.accept(v);
    expect(v.names, containsAll(<String>['a', 'b', 'c', 'd', 'e', 'f']));
  });
}

CompilationUnit _parse(File f) => parseFile(
  path: f.path,
  featureSet: FeatureSet.latestLanguageVersion(),
  throwIfDiagnostics: false,
).unit;

Iterable<File> _dartFiles(Directory dir) => dir
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'));

/// 库里的一个方法（含私有）：名字、方法体是否直接碰统计表、方法体里引用到的名字。
class _DbMethod {
  _DbMethod(this.name);

  final String name;
  bool isStatic = false;
  bool isGetter = false;
  bool directlyTouches = false;
  final Set<String> referenced = <String>{};

  bool get isPublic => !name.startsWith('_');
}

/// `database.dart` 与它的手写 part（生成的 `database.g.dart` 只有表访问器与行类，
/// 不算）里声明的方法 / getter（不含 setter、运算符）。同名重载按名字合并。
Map<String, _DbMethod> _databaseMethods(String databaseDir) {
  final File library = File(p.join(databaseDir, 'database.dart'));
  final CompilationUnit unit = _parse(library);
  final List<File> files = <File>[
    library,
    for (final PartDirective d in unit.directives.whereType<PartDirective>())
      if (d.uri.stringValue case final String uri when !uri.endsWith('.g.dart'))
        File(p.join(databaseDir, uri)),
  ];
  final RegExp sqlTables = RegExp(
    '\\b(${StatFactReads.statTables.values.join('|')})\\b',
  );
  final Map<String, _DbMethod> methods = <String, _DbMethod>{};
  for (final File f in files) {
    final CompilationUnit u = f.path == library.path ? unit : _parse(f);
    for (final CompilationUnitMember m in u.declarations) {
      final Iterable<ClassMember> members = switch (m) {
        ClassDeclaration(:final ClassBody body) => body.members,
        MixinDeclaration(:final ClassBody body) => body.members,
        _ => const <ClassMember>[],
      };
      for (final MethodDeclaration d
          in members.whereType<MethodDeclaration>()) {
        if (d.isSetter || d.isOperator) continue;
        final _DbMethod method = methods[d.name.lexeme] ??= _DbMethod(
          d.name.lexeme,
        );
        method
          ..isStatic = d.isStatic
          ..isGetter = d.isGetter;
        final _BodyScan scan = _BodyScan(sqlTables);
        d.body.accept(scan);
        method.referenced.addAll(scan.identifiers);
        if (scan.touchesSql ||
            scan.identifiers.any(StatFactReads.statTables.containsKey)) {
          method.directlyTouches = true;
        }
      }
    }
  }
  return methods;
}

/// 碰到统计表的方法名：直接碰，或经名字调到碰表的库内方法（传递闭包——公开方法
/// 委托给私有 helper 读表、或组合调用别的统计读取，都算它自己在读）。
Set<String> _touchingStatTables(Map<String, _DbMethod> methods) {
  final Set<String> touching = <String>{
    for (final _DbMethod m in methods.values)
      if (m.directlyTouches) m.name,
  };
  bool grew = true;
  while (grew) {
    grew = false;
    for (final _DbMethod m in methods.values) {
      if (touching.contains(m.name)) continue;
      if (m.referenced.any(touching.contains)) {
        touching.add(m.name);
        grew = true;
      }
    }
  }
  return touching;
}

/// 方法体里的全部标识符名，以及字符串字面量（SQL 文本）里是否出现统计表名。
class _BodyScan extends RecursiveAstVisitor<void> {
  _BodyScan(this.sqlTables);

  final RegExp sqlTables;
  final Set<String> identifiers = <String>{};
  bool touchesSql = false;

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    identifiers.add(node.name);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    if (sqlTables.hasMatch(node.value)) touchesSql = true;
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitInterpolationString(InterpolationString node) {
    if (sqlTables.hasMatch(node.value)) touchesSql = true;
    super.visitInterpolationString(node);
  }
}

/// 引用到的名字：`x.m(...)`、`x..m()`、隐式 this 的 `m()`、`x.m`（tear-off）、`x?.m`。
/// 调用方再与库方法名取交集；不要求显式接收者——级联段的 `target` 为 null、隐式
/// this 调用没有接收者，按接收者筛会漏。
class _MemberNames extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};

  // 文档注释里的 `[FushiDatabase.xxx]` 不是调用。
  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) names.add(node.name);
    super.visitSimpleIdentifier(node);
  }
}
