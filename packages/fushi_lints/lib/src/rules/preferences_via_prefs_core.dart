import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/preferences_via_prefs_core.dart';
import '../ratchet.dart';

/// `preferences` 表只经偏好的单一入口读写（架构重构 F2 / F4）。
///
/// 进程内偏好只有一份缓存（`PrefsCore`，每条连接一份），它只由整表装载与连接的提交报告
/// 推进。活连接上任何绕开入口的读写都会让缓存与库分叉：不报告地改行 = 缓存留着旧值；
/// 自己扫表装一份 = 第二份会过期的副本；直接订表变化 = 第二条变化通道。入口是
/// `FushiDatabase` 的偏好 API 与 `PrefsCore` 的持久层适配，全在
/// [PreferencesViaPrefsCore.entry] 一个文件里（账本里登记为不计数）。
///
/// 按**机制**认，不按写法认——写法换成 `batch` / `all().get()` / `deleteAll()` /
/// `managers` / `insertOnConflictUpdate` / `REPLACE INTO` 都绕不开：
///
/// * `table`：引用解析到 drift 为这张表生成的访问器——getter 的返回类型是生成的表类
///   `$PreferencesTable` 或它的 manager（判解析出的类型及其声明库，不判标识符名字）。
///   任何对这张表的 drift 读写都得先拿到它；lambda 形参 `(t) => t.key...` 不是 getter，
///   不重复计数。
/// * `sql`：一整条字符串表达式**求值后**的 SQL 以 `preferences` 为表。按最外层的字符串
///   表达式整串认：相邻字面量（`'DELETE FROM ' 'preferences'`）、插值、字符串 `+` 先拼成
///   一串；插值 / 操作数是 const 变量就代入常量值，是同一文件里有初始化式的 final 变量
///   就代入初始化式求值的结果，其余（运行期的值）换成占位记号。表名前允许 schema 限定
///   （`main.preferences`、`"main"."preferences"`、`$alias.preferences`——占位后跟
///   `.preferences` 也算）。每个最外层表达式只看一次，里面的片段不重复计数。
/// * `all-tables`：`allTables` / `allSchemaEntities`——不点名也能碰到这张表。
/// * `seed-rows`：`PrefsCore.seedRows`（不装载、直接把几行塞进连接缓存，测试夹具专用）。
/// * `ready-check`：引用解析到 `AppModel.isPreferencesReady` / `AppModel.prefsCoreOrNull`
///   ——「偏好还没装载时走另一条路」的分支点。偏好只在初始化完成后的界面与服务里读，
///   那里一律直接读 `prefsRepo`（没装载就抛）；只有生产上真会在装载前跑到的地方才判，
///   每处在账本里写明生产路径（拿默认值冒充用户设置是 BUG-207 一类）。
///
/// 管不到的：表名本身运行期才知道（`'FROM $table'`，`table` 不是常量、也不是本文件里
/// 有初始化式的 final 变量）、`TableUpdateQuery.onTableName` 这类按字符串点名的
/// drift API。
class PreferencesViaPrefsCoreRule extends RatchetedRule {
  PreferencesViaPrefsCoreRule()
    : super(
        PreferencesViaPrefsCore.ledger,
        description: 'preferences 表只经偏好入口读写',
      );

  static const String ruleName = PreferencesViaPrefsCore.ruleName;

  /// drift 为 `preferences` 生成的、能读写这张表的类（声明在 fushi_core 的库文件里）。
  static const Set<String> tableClasses = <String>{
    r'$PreferencesTable',
    r'$$PreferencesTableTableManager',
  };

  /// 生成表类所在的库（`database.g.dart` 是它的 part）。
  static final Uri databaseLibrary = Uri.parse(
    'package:fushi_core/src/database/database.dart',
  );

  static final Uri prefsCoreLibrary = Uri.parse(
    'package:fushi_core/src/prefs/prefs_core.dart',
  );

  /// 求值时代替运行期值的占位记号（源码里的 SQL 不会含 NUL）。
  static const String runtimeValue = '\u0000';

  static final RegExp sqlTable = RegExp(
    r'(?:\bFROM|\bJOIN|\bINTO|\bUPDATE(?:\s+OR\s+\w+)?|'
    r'\bTABLE(?:\s+IF\s+(?:NOT\s+)?EXISTS)?)\s+'
    // 可选的 schema 限定：引号 / 反引号 / 方括号标识符、裸标识符或运行期值。
    r'(?:(?:"[^"]+"|`[^`]+`|\[[^\]]+\]|[\w$]+|\u0000)\s*\.\s*)?'
    r'["`\[]?preferences\b',
    caseSensitive: false,
  );

  static const LintCode code = LintCode(
    ruleName,
    "Don't touch the preferences table outside the preference entry ({0}): {1}",
    correctionMessage:
        'Read and write preferences through FushiDatabase.getPref / '
        'getPrefsByPrefix / setPref / putPrefStateRow / deletePrefStateRows / '
        'writePrefRowsDirect / watchPref* (database_prefs_media.part.dart), or '
        'through PrefsCore (appPrefsCore(db) / prefsRepo / prefProvider).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} preferences-table access(es) of kind {0} in this '
        'file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/preferences_via_prefs_core.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    return sitesIn(unit, repoRelativePath(context)!);
  }

  /// [unit]（仓库相对路径 [path]）里的全部命中，豁免前（不计数的位置已排除）。
  static List<RuleSite> sitesIn(CompilationUnit unit, String path) {
    final _FinalInitializers finals = _FinalInitializers();
    unit.accept(finals);
    final _Collector collector = _Collector(path, finals.map);
    unit.accept(collector);
    return collector.sites;
  }

  /// [type] 是不是生成的 `preferences` 表类 / manager（按声明库认）。
  static bool isTableType(DartType? type) {
    if (type is! InterfaceType) return false;
    final InterfaceElement element = type.element;
    return tableClasses.contains(element.name) &&
        element.library.uri == databaseLibrary;
  }
}

/// 本文件里声明的 final（非 late、非 const）变量 → 初始化式：数据流上它的值就是这个
/// 表达式（const 变量直接取常量值，不走这里）。
class _FinalInitializers extends RecursiveAstVisitor<void> {
  final Map<Element, Expression> map = <Element, Expression>{};

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (element is VariableElement &&
        init != null &&
        element.isFinal &&
        !element.isLate &&
        !element.isConst) {
      map[element] = init;
    }
    super.visitVariableDeclaration(node);
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path, this.finals);

  final String path;
  final Map<Element, Expression> finals;
  final List<RuleSite> sites = <RuleSite>[];

  void _add(AstNode node, String kind, String detail) {
    if (PreferencesViaPrefsCore.ledger.isUncounted(path, kind)) return;
    sites.add(RuleSite(node, kind, detail));
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is GetterElement) {
      if (_isAppModelReadyCheck(element)) {
        _add(
          node,
          PreferencesViaPrefsCore.readyCheck,
          'branching on "preferences not loaded yet" outside a production '
          'pre-load path serves defaults as if they were user settings',
        );
        return;
      }
      if (PreferencesViaPrefsCoreRule.isTableType(element.returnType)) {
        _add(
          node,
          PreferencesViaPrefsCore.table,
          'drift access to the preferences table bypasses the preference '
          'cache and its commit reports',
        );
        return;
      }
      if ((element.name == 'allTables' ||
              element.name == 'allSchemaEntities') &&
          _isDatabaseMember(element)) {
        _add(
          node,
          PreferencesViaPrefsCore.allTables,
          'iterating every table reaches preferences without naming it',
        );
      }
      return;
    }
    if (element is MethodElement && element.name == 'seedRows') {
      final Element? owner = element.enclosingElement;
      if (owner is! ClassElement ||
          owner.name != 'PrefsCore' ||
          owner.library.uri != PreferencesViaPrefsCoreRule.prefsCoreLibrary) {
        return;
      }
      _add(
        node,
        PreferencesViaPrefsCore.seedRows,
        'seedRows marks a live cache loaded without reading the table '
        '(test fixtures only)',
      );
    }
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _sqlRoot(node);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    _sqlRoot(node);
    super.visitAdjacentStrings(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    _sqlRoot(node);
    super.visitStringInterpolation(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (_isConcat(node)) _sqlRoot(node);
    super.visitBinaryExpression(node);
  }

  /// [node] 是最外层的字符串表达式时，整串求值后匹配一次；它的片段（相邻字面量的
  /// 一段、插值里的表达式、`+` 的操作数）不是最外层，不会再算。
  void _sqlRoot(Expression node) {
    AstNode? parent = node.parent;
    while (parent is ParenthesizedExpression) {
      parent = parent.parent;
    }
    if (parent is AdjacentStrings ||
        parent is InterpolationExpression ||
        (parent is BinaryExpression && _isConcat(parent))) {
      return;
    }
    _sql(node, _text(node, <Element>{}));
  }

  static bool _isConcat(BinaryExpression node) =>
      node.operator.lexeme == '+' &&
      (node.staticType?.isDartCoreString ?? false);

  /// [node] 求值后的字符串；运行期才知道的部分换成占位记号。
  String _text(Expression node, Set<Element> visiting) {
    final Expression e = node.unParenthesized;
    if (e is SimpleStringLiteral) return e.value;
    if (e is AdjacentStrings) {
      return <String>[
        for (final StringLiteral s in e.strings) _text(s, visiting),
      ].join();
    }
    if (e is StringInterpolation) {
      return <String>[
        for (final InterpolationElement part in e.elements)
          switch (part) {
            InterpolationString() => part.value,
            InterpolationExpression() => _text(part.expression, visiting),
          },
      ].join();
    }
    if (e is BinaryExpression && _isConcat(e)) {
      return _text(e.leftOperand, visiting) + _text(e.rightOperand, visiting);
    }
    return _variableText(e, visiting) ??
        PreferencesViaPrefsCoreRule.runtimeValue;
  }

  /// [e] 引用的变量的字符串值：const 取常量值，本文件里有初始化式的 final 取初始化式
  /// 求值的结果。别的（参数、可变变量、调用……）返回 null。
  String? _variableText(Expression e, Set<Element> visiting) {
    final Element? referenced = switch (e) {
      Identifier() => e.element,
      PropertyAccess() => e.propertyName.element,
      _ => null,
    };
    final Element? variable = referenced is PropertyAccessorElement
        ? referenced.variable
        : referenced;
    if (variable is! VariableElement) return null;
    if (variable.isConst) {
      return variable.computeConstantValue()?.toStringValue();
    }
    final Expression? init = finals[variable];
    if (init == null || !visiting.add(variable)) return null;
    try {
      return _text(init, visiting);
    } finally {
      visiting.remove(variable);
    }
  }

  void _sql(AstNode node, String text) {
    final int n = PreferencesViaPrefsCoreRule.sqlTable.allMatches(text).length;
    for (int i = 0; i < n; i++) {
      _add(
        node,
        PreferencesViaPrefsCore.sql,
        'raw SQL on the preferences table bypasses the preference cache',
      );
    }
  }

  /// [getter] 是 `AppModel`（声明在 `.../src/models/app_model.dart`）的
  /// `isPreferencesReady` / `prefsCoreOrNull`。
  static bool _isAppModelReadyCheck(GetterElement getter) {
    if (getter.name != 'isPreferencesReady' &&
        getter.name != 'prefsCoreOrNull') {
      return false;
    }
    final Element? owner = getter.enclosingElement;
    if (owner is! ClassElement || owner.name != 'AppModel') return false;
    final List<String> path = owner.library.uri.pathSegments;
    return path.length >= 3 &&
        path[path.length - 3] == 'src' &&
        path[path.length - 2] == 'models' &&
        path.last == 'app_model.dart';
  }

  /// [getter] 声明在 drift 的数据库基类或 fushi_core 的数据库库里。
  static bool _isDatabaseMember(GetterElement getter) {
    final Uri uri = getter.library.uri;
    return uri == PreferencesViaPrefsCoreRule.databaseLibrary ||
        (uri.isScheme('package') &&
            uri.pathSegments.isNotEmpty &&
            uri.pathSegments.first == 'drift');
  }
}
