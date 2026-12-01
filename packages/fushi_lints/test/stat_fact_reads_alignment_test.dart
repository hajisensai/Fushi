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
/// 1. **按表划定**：`fushi_core` 数据库目录（[StatFactReads.databaseDir]）下**全部**
///    手写文件（生成的 `*.g.dart` 除外）里，碰到统计事实表（[StatFactReads.statTables]：
///    表访问器 `studySegments` 等，或字符串里的表名 `study_segments` 等）的每个对外
///    可见成员——`FushiDatabase` 及其 mixin 的方法 / getter、扩展方法、顶层函数、
///    字段与顶层常量——必须登记在 [StatFactReads.factReads] 或
///    [StatFactReads.nonFactReads]（写理由）。「碰到」按名字的传递闭包算：委托给私有
///    顶层 helper 读表、SQL 放在（静态）常量里再引用、组合调用别的统计读取，都算它
///    自己在读。库里新增一个统计读取、不登记就红；目录之外直接碰表由规则本身报。
/// 2. **事实面一侧**：`packages/fushi_engine/lib/stats/` 调到的每个库实例方法也必须在
///    两份清单之一（事实面开始依赖一个非统计表的共享读取时，明确记一笔）。
///
/// 反过来两份清单里的名字都得是库里真有的对外成员（改名后清单没跟就红）。
///
/// 只解析不分析，零依赖、毫秒级；判据是名字。解析按分析器最新语言版本，旧语言版本才
/// 允许的写法（如 `final` 形参）只出语法诊断、不影响声明与调用的结构，所以不因诊断抛错。
void main() {
  // 包测试从 packages/fushi_lints 跑，仓库根在两级之上。
  final Directory repoRoot = Directory.current.parent.parent;
  final Directory databaseDir = Directory(
    p.joinAll(<String>[
      repoRoot.path,
      ...StatFactReads.databaseDir.split('/').where((String s) => s.isNotEmpty),
    ]),
  );
  final Map<String, _Decl> decls = _scanDatabaseDir(databaseDir);
  // 对外可见的实例方法（含扩展方法，不含 getter / 静态 / 顶层函数）：事实面一侧只
  // 核对这些库读取 / 写入。
  final Set<String> instanceMethods = <String>{
    for (final _Decl d in decls.values)
      if (d.exposed && d.instanceMethod) d.name,
  };
  final Directory factsDir = Directory(
    p.join(repoRoot.path, 'packages', 'fushi_engine', 'lib', 'stats'),
  );

  test('枚举没塌', () {
    expect(instanceMethods.length, greaterThan(200), reason: '库方法没扫到');
    expect(instanceMethods, contains('getStudySegments'));
    expect(factsDir.existsSync(), isTrue);
  });

  test('碰到统计事实表的每个对外成员都登记在 factReads 或 nonFactReads', () {
    final Set<String> touching = _touchingStatTables(decls);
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
        if (decls[name]!.exposed &&
            !StatFactReads.factReads.contains(name) &&
            !StatFactReads.nonFactReads.containsKey(name))
          name,
    ];
    expect(
      unlisted,
      isEmpty,
      reason:
          '这些库成员读 / 写统计事实表却没登记：统计行读取加进 '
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
      for (final String name in v.names.where(instanceMethods.contains)) {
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

  test('两份清单不相交，且都是库里真有的对外成员', () {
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
        if (!(decls[name]?.exposed ?? false)) name,
    ];
    expect(missing, isEmpty, reason: '库里已没有这些成员：清单跟着改名 / 删除');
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

  test('碰表判据覆盖扩展方法、顶层 helper、常量里的 SQL，只认对外可见的', () {
    final Directory tmp = Directory.systemTemp.createTempSync('stat_align');
    addTearDown(() => tmp.deleteSync(recursive: true));
    void write(String name, String content) =>
        File(p.join(tmp.path, name)).writeAsStringSync(content);
    write('database.dart', '''
part 'database_stats.part.dart';

class FushiDatabase with _Stats {
  Object get studySegments => Object();
  Object select(Object t) => t;
  Object customSelect(String sql) => sql;
}

// B：扩展方法直接读表。
extension MutantExt on FushiDatabase {
  Object mutantB() => select(studySegments);
}

// 无名扩展只在本库可见，不要求登记（调用它的公开成员照样算碰表）。
extension on FushiDatabase {
  Object hiddenExt() => select(studySegments);
}

// C 的私有顶层 helper：本身不要求登记，经它读表的公开成员要。
Object _mutantHelper(FushiDatabase db) => db.select(db.studySegments);

Object publicTop(FushiDatabase db) =>
    db.customSelect('SELECT 1 FROM ' 'galgame_sessions');
''');
    write('database_stats.part.dart', '''
part of 'database.dart';

mixin _Stats {
  // A：mixin 里直接读表。
  Object mutantA(FushiDatabase db) => db.select(db.studySegments);

  // C：委托给顶层 helper。
  Object mutantC(FushiDatabase db) => _mutantHelper(db);

  // D：SQL 放在静态常量里。
  static const String _mutantSql = 'SELECT * FROM study_segments';
  Object mutantD(FushiDatabase db) => db.customSelect(_mutantSql);

  // 经私有扩展读表也算。
  Object viaHiddenExt(FushiDatabase db) => db.hiddenExt();

  Object clean() => 'study_segments_archive';
}
''');
    write('helpers.dart', '''
import 'package:drift/drift.dart';

const String kStatSql = 'SELECT * FROM activity_events';

class _Private {
  Object x() => 'study_segments';
}

class Schema extends Table {
  String get tableName => 'study_segments';
}
''');
    write('database.g.dart', '''
part of 'database.dart';
const String generated = 'study_segments';
''');
    final Map<String, _Decl> scanned = _scanDatabaseDir(tmp);
    final Set<String> touchingExposed = <String>{
      for (final String name in _touchingStatTables(scanned))
        if (scanned[name]!.exposed) name,
    };
    expect(touchingExposed, <String>{
      'mutantA',
      'mutantB',
      'mutantC',
      'mutantD',
      'viaHiddenExt',
      'publicTop',
      'kStatSql',
    });
    expect(scanned['hiddenExt']!.exposed, isFalse);
    expect(scanned['x']!.exposed, isFalse);
    expect(scanned.containsKey('tableName'), isFalse, reason: 'drift 表定义不是读取');
    expect(scanned.containsKey('generated'), isFalse, reason: '生成文件不扫');
    expect(scanned['mutantB']!.instanceMethod, isTrue);
    expect(scanned['publicTop']!.instanceMethod, isFalse);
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

/// 数据库目录里的一个声明（同名按名字合并）：是否对外可见、是否实例方法、自身
/// 是否直接碰统计表、体内 / 初始化式里引用到的名字。
class _Decl {
  _Decl(this.name);

  final String name;

  /// 库外能引用到：名字公开，且所在容器对外可见（公开类 / 有名扩展；`FushiDatabase`
  /// 的 mixin 即使私有，成员也经 `FushiDatabase` 暴露）。顶层函数 / 常量看自己的名字。
  bool exposed = false;

  /// `FushiDatabase` 上的实例方法（它自己、它的 mixin、`on FushiDatabase` 扩展里的
  /// 非静态、非 getter 方法）。别的类的同名方法（`run` 之类）不算。
  bool instanceMethod = false;

  bool directlyTouches = false;
  final Set<String> referenced = <String>{};
}

const String _database = 'FushiDatabase';

/// 扫 [dir] 下全部手写 Dart 文件（`*.g.dart` 除外）的声明：类 / mixin / 扩展 /
/// 扩展类型 / 枚举的方法、getter 与字段，顶层函数与顶层变量。drift 表定义类
/// （`extends Table`）是 schema、不是读取，跳过；构造函数不能按名字调用，不收。
Map<String, _Decl> _scanDatabaseDir(Directory dir) {
  final RegExp sqlTables = RegExp(
    '\\b(${StatFactReads.statTables.values.join('|')})\\b',
  );
  final Map<String, _Decl> decls = <String, _Decl>{};

  void record(
    String name, {
    required bool exposed,
    required bool instanceMethod,
    required AstNode? body,
  }) {
    final _Decl d = decls[name] ??= _Decl(name);
    d.exposed |= exposed;
    d.instanceMethod |= instanceMethod;
    if (body == null) return;
    final _BodyScan scan = _BodyScan(sqlTables);
    body.accept(scan);
    d.referenced.addAll(scan.identifiers);
    if (scan.touchesSql ||
        scan.identifiers.any(StatFactReads.statTables.containsKey)) {
      d.directlyTouches = true;
    }
  }

  void members(
    Iterable<ClassMember> list, {
    required bool containerExposed,
    bool onDatabase = false,
  }) {
    for (final ClassMember m in list) {
      switch (m) {
        case MethodDeclaration():
          if (m.isSetter || m.isOperator) continue;
          final String name = m.name.lexeme;
          record(
            name,
            exposed: containerExposed && !name.startsWith('_'),
            instanceMethod: onDatabase && !m.isStatic && !m.isGetter,
            body: m.body,
          );
        case FieldDeclaration():
          for (final VariableDeclaration v in m.fields.variables) {
            final String name = v.name.lexeme;
            record(
              name,
              exposed: containerExposed && !name.startsWith('_'),
              instanceMethod: false,
              body: v.initializer,
            );
          }
        default:
      }
    }
  }

  for (final File f in _dartFiles(dir)) {
    if (f.path.endsWith('.g.dart')) continue;
    for (final CompilationUnitMember m in _parse(f).declarations) {
      switch (m) {
        case ClassDeclaration(:final ClassBody body):
          final String? superName = switch (m.extendsClause?.superclass) {
            final NamedType t => t.name.lexeme,
            null => null,
          };
          if (superName == 'Table') continue;
          final String className = m.namePart.typeName.lexeme;
          members(
            body.members,
            containerExposed: !className.startsWith('_'),
            onDatabase: className == _database,
          );
        // 本目录的 mixin 都混进 `FushiDatabase`（各 part 的 `_FushiDbXxx`）。
        case MixinDeclaration(:final ClassBody body):
          members(body.members, containerExposed: true, onDatabase: true);
        case ExtensionDeclaration():
          final String? extName = m.name?.lexeme;
          final String? onType = switch (m.onClause?.extendedType) {
            final NamedType t => t.name.lexeme,
            _ => null,
          };
          members(
            m.body.members,
            containerExposed: extName != null && !extName.startsWith('_'),
            onDatabase: onType == _database,
          );
        case ExtensionTypeDeclaration():
          members(
            m.body.members,
            containerExposed: !m.namePart.typeName.lexeme.startsWith('_'),
          );
        case EnumDeclaration():
          members(
            m.body.members,
            containerExposed: !m.namePart.typeName.lexeme.startsWith('_'),
          );
        case FunctionDeclaration():
          if (m.isSetter) continue;
          record(
            m.name.lexeme,
            exposed: !m.name.lexeme.startsWith('_'),
            instanceMethod: false,
            body: m.functionExpression.body,
          );
        case TopLevelVariableDeclaration():
          for (final VariableDeclaration v in m.variables.variables) {
            record(
              v.name.lexeme,
              exposed: !v.name.lexeme.startsWith('_'),
              instanceMethod: false,
              body: v.initializer,
            );
          }
        default:
      }
    }
  }
  return decls;
}

/// 碰到统计表的声明名：直接碰，或经名字引用到碰表的声明（传递闭包——公开方法委托给
/// 私有 helper / 顶层函数读表、SQL 放在常量里再引用、组合调用别的统计读取，都算它
/// 自己在读）。
Set<String> _touchingStatTables(Map<String, _Decl> decls) {
  final Set<String> touching = <String>{
    for (final _Decl d in decls.values)
      if (d.directlyTouches) d.name,
  };
  bool grew = true;
  while (grew) {
    grew = false;
    for (final _Decl d in decls.values) {
      if (touching.contains(d.name)) continue;
      if (d.referenced.any(touching.contains)) {
        touching.add(d.name);
        grew = true;
      }
    }
  }
  return touching;
}

/// 体内 / 初始化式里的全部标识符名，以及字符串字面量（SQL 文本）里是否出现统计表名。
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

  // 相邻拼接按运行时的样子首尾相接再匹配（`'FROM study_' 'segments'`），各片段
  // 自己也照常匹配。
  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    final String? joined = node.stringValue;
    if (joined != null && sqlTables.hasMatch(joined)) touchesSql = true;
    super.visitAdjacentStrings(node);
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
