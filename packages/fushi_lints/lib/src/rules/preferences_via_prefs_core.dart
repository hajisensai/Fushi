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
/// * `sql`：字符串字面量（含插值的每一段）里以 `preferences` 为表的 SQL。
/// * `all-tables`：`allTables` / `allSchemaEntities`——不点名也能碰到这张表。
/// * `seed-rows`：`PrefsCore.seedRows`（不装载、直接把几行塞进连接缓存，测试夹具专用）。
///
/// 管不到的：运行期拼出来的表名（`'FROM $table'`）、`TableUpdateQuery.onTableName`
/// 这类按字符串点名的 drift API。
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

  static final RegExp sqlTable = RegExp(
    r'(?:\bFROM|\bJOIN|\bINTO|\bUPDATE(?:\s+OR\s+\w+)?|'
    r'\bTABLE(?:\s+IF\s+(?:NOT\s+)?EXISTS)?)\s+["`\[]?preferences\b',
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
    final _Collector collector = _Collector(repoRelativePath(context)!);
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

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path);

  final String path;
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
    _sql(node, node.value);
  }

  @override
  void visitInterpolationString(InterpolationString node) {
    _sql(node, node.value);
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

  /// [getter] 声明在 drift 的数据库基类或 fushi_core 的数据库库里。
  static bool _isDatabaseMember(GetterElement getter) {
    final Uri uri = getter.library.uri;
    return uri == PreferencesViaPrefsCoreRule.databaseLibrary ||
        (uri.isScheme('package') &&
            uri.pathSegments.isNotEmpty &&
            uri.pathSegments.first == 'drift');
  }
}
