import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/source_root_via_registry.dart';
import '../ratchet.dart';

/// 库里定义的根（来源行的 `transport` / `root_path`）只经 fushi_core 来源表的写入口改
/// （BUG-5857）。
///
/// 被守住的那类问题：根注册表（`rootRegistry`）按库里定义的根解析 `fushi-src://<id>/…`。
/// 来源表的写入口（`insertMediaSource` / `relocateMediaSourceRoot` / `deleteMediaSource`）在
/// 事务帧上登记根变化、写完即刷新注册表；绕过它们改根（服务端恢复 / 布局步骤曾用
/// `customStatement('UPDATE media_sources SET root_path = ?')`）不声明更新、不刷新，进程内
/// 已解析的路径仍按旧根解析，直到重开库。注册表的兜底订阅按「改行不改根」只认来源表增删，
/// 所以改根必须经写入口——这条规则让绕开它的写法写不出来：
///
/// - 对来源表的 drift 写入（按已解析的方法元素 + 静态类型判：方法声明在 `package:drift/`
///   里，接收者或任一实参的静态类型「指向来源表」——fushi_core 生成的 `$MediaSourcesTable`
///   或类型实参里带它的 drift 类型）：
///   - 新建 / 整行覆盖 / 删除（`into` / `insert*` / `replace*` / `delete*`）一律计；
///   - 改行（`write*` / Batch 的 `update`）在写入值里写了 `rootPath` / `transport`，或写入值
///     不是看得见列的 `MediaSourcesCompanion(...)` 字面构造（判不了写了哪些列，保守计）；
/// - 字符串字面量里的裸 SQL：`INSERT … INTO media_sources`、`REPLACE INTO media_sources`、
///   `DELETE FROM media_sources`，以及 `UPDATE media_sources SET …` 的赋值段（`WHERE`
///   之前）里出现 `root_path` / `transport`。
///
/// 写入口所在文件（[SourceRootViaRegistry.primitiveFile]）的 drift 写不计；裸 SQL 没有
/// 豁免。只改别的列（名称、扫描结果、隐私、自动扫描……）不归这条规则管。
class SourceRootViaRegistryRule extends RatchetedRule {
  SourceRootViaRegistryRule()
    : super(SourceRootViaRegistry.ledger, description: '来源根只经来源表写入口改');

  static const String ruleName = SourceRootViaRegistry.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Source roots change only through the media source write entries ({0}): '
    '{1}',
    correctionMessage:
        'Use FushiDatabase.insertMediaSource / relocateMediaSourceRoot / '
        'deleteMediaSource (packages/fushi_core/lib/src/database/'
        'database_library.part.dart): they refresh the root registry.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct source root write(s) ({0}) in this file '
        'but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/source_root_via_registry.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector(repoRelativePath(context)!);
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends CodeVisitor {
  _Collector(this.path);

  final String path;
  final List<RuleSite> sites = <RuleSite>[];

  static const String _table = r'["`]?media_sources["`]?(?![\w])';

  static final RegExp _sqlRowWrite = RegExp(
    r'\b(?:INSERT\b[^;]*?\bINTO|REPLACE\s+INTO|DELETE\s+FROM)\s+' + _table,
    caseSensitive: false,
  );

  static final RegExp _sqlRootUpdate = RegExp(
    r'\bUPDATE\s+' +
        _table +
        r'\s+SET\b(?:(?!\bWHERE\b)[^;])*?\b(?:root_path|transport)\b',
    caseSensitive: false,
  );

  /// 来源根在 drift companion 上的列。
  static const Set<String> _rootColumns = <String>{'rootPath', 'transport'};

  void _add(AstNode node, String kind, String detail) {
    if (SourceRootViaRegistry.ledger.isUncounted(path, kind)) return;
    sites.add(RuleSite(node, kind, detail));
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String? detail = _driftRootWrite(node);
    if (detail != null) _add(node, SourceRootViaRegistry.driftKind, detail);
    super.visitMethodInvocation(node);
  }

  /// 对来源表、会改根的 drift 写入：返回诊断说明；不是就 null。
  static String? _driftRootWrite(MethodInvocation node) {
    final Element? method = node.methodName.element;
    if (method is! ExecutableElement || !_inPackage(method.library, 'drift')) {
      return null;
    }
    final String name = node.methodName.name;
    final bool rowWrite =
        name == 'into' ||
        name.startsWith('insert') ||
        name.startsWith('replace') ||
        name.startsWith('delete');
    final bool columnWrite = name.startsWith('write') || name == 'update';
    if (!rowWrite && !columnWrite) return null;
    final Expression? target = node.realTarget;
    final DartType? receiver = target?.staticType;
    if (_isStatement(receiver, 'InsertStatement') ||
        _isStatement(receiver, 'DeleteStatement')) {
      // 拿到这两种语句只能经 `into(...)` / `delete(...)`，那一步已经计过。
      return null;
    }
    final List<Argument> receivers = target is ExtensionOverride
        ? target.argumentList.arguments
        : const <Argument>[];
    final bool onSources =
        _refersToMediaSources(receiver) ||
        <Argument>[...receivers, ...node.argumentList.arguments].any(
          (Argument a) =>
              _refersToMediaSources(a.argumentExpression.staticType),
        );
    if (!onSources) return null;
    if (name == 'update' && _isGeneratedDatabaseUpdate(node)) {
      // `db.update(mediaSources)` 只是拿语句，写什么看后面的 `.write(...)`。
      return null;
    }
    if (rowWrite) {
      return 'creating, replacing or deleting source rows adds, redefines or '
          'removes a root.';
    }
    final List<Expression> values = <Expression>[
      for (final Argument a in node.argumentList.arguments)
        if (!_refersToMediaSources(a.argumentExpression.staticType))
          a.argumentExpression,
    ];
    if (values.isEmpty) return null;
    for (final Expression value in values) {
      final Set<String>? columns = _companionColumns(value);
      if (columns == null) {
        return 'the written value is not a visible MediaSourcesCompanion(...) '
            'construction, so it may change the root.';
      }
      if (columns.any(_rootColumns.contains)) {
        return 'writing rootPath / transport redefines the root.';
      }
    }
    return null;
  }

  /// `MediaSourcesCompanion(...)`（含 `const`）字面构造的命名实参名；不是就 null。
  static Set<String>? _companionColumns(Expression value) {
    final Expression v = value.unParenthesized;
    final ArgumentList? args = switch (v) {
      InstanceCreationExpression(
        :final ConstructorName constructorName,
        :final ArgumentList argumentList,
      )
          when constructorName.type.name.lexeme == 'MediaSourcesCompanion' &&
              constructorName.name == null =>
        argumentList,
      _ => null,
    };
    if (args == null) return null;
    return <String>{
      for (final Argument a in args.arguments)
        if (a is NamedArgument) a.name.lexeme,
    };
  }

  /// `GeneratedDatabase.update(table)`（返回 UpdateStatement），不是 Batch 的
  /// `update(table, row)`。
  static bool _isGeneratedDatabaseUpdate(MethodInvocation node) =>
      node.argumentList.arguments.length == 1;

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _checkSql(node, node.value);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    final String text = <String>[
      for (final InterpolationElement e in node.elements)
        if (e is InterpolationString) e.value else r'$',
    ].join();
    _checkSql(node, text);
    super.visitStringInterpolation(node);
  }

  void _checkSql(StringLiteral node, String text) {
    if (!_sqlRowWrite.hasMatch(text) && !_sqlRootUpdate.hasMatch(text)) return;
    _add(
      node,
      SourceRootViaRegistry.sqlKind,
      'raw SQL on the source roots skips the root registry refresh.',
    );
  }

  static bool _inPackage(LibraryElement? library, String package) {
    final Uri? uri = library?.uri;
    return uri != null &&
        uri.isScheme('package') &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == package;
  }

  static bool _isMediaSourcesTable(DartType? type) {
    if (type is! InterfaceType) return false;
    return <InterfaceType>[type, ...type.element.allSupertypes].any(
      (InterfaceType t) =>
          t.element.name == r'$MediaSourcesTable' &&
          _inPackage(t.element.library, 'fushi_core'),
    );
  }

  static bool _refersToMediaSources(DartType? type) =>
      _isMediaSourcesTable(type) ||
      (type is InterfaceType && type.typeArguments.any(_isMediaSourcesTable));

  static bool _isStatement(DartType? type, String name) =>
      type is InterfaceType &&
      type.element.name == name &&
      _inPackage(type.element.library, 'drift');
}
