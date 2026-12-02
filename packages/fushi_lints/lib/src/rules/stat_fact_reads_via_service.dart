import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/stat_fact_reads_via_service.dart';
import '../ratchet.dart';

/// 统计只经事实面读（架构重构 Q2，stat-facts-no-resident-state）：统计事实表
/// （[StatFactReads.statTables]）只许经 `fushi_core` 数据库目录里登记过的方法碰，
/// 喂统计的那批读取（[StatFactReads.factReads]：legacy 四表、学习段、游玩、计数面、
/// 活动流）只在统计模块里调，别处要统计一律 `loadStatFacts` / `StatFactsService`
/// （fushi_engine `stats/stat_facts.dart`）。
///
/// 被守住的那类问题：页面 / 服务自己扫一遍统计表、自己累加——每个消费者各读一遍全
/// 历史、各派生一遍（事实面有共享缓存与在途合并，自己读的绕过了它），口径（Profile
/// 隔离、legacy 可见性、身份回退）还各写一份。
///
/// 判据按**表**划定，两类命中（kind）：
/// - **统计读取方法**：引用解析到 `fushi_core` 数据库目录
///   （`package:fushi_core/src/database/`：`FushiDatabase` 及其 part 里的 mixin /
///   扩展、同目录的顶层函数）里、名字在 [StatFactReads.factReads] 的可执行成员——
///   调用、tear-off、经子类 / 别名 / 级联的引用都算；kind = 方法名。
/// - **直接碰表**：引用解析到数据库目录里、名字在 [StatFactReads.statTables] 的表
///   访问器（`db.select(db.studySegments)`、`TableUpdateQuery.onTable(...)`），
///   类型位置写了数据库目录里 drift 生成的表类（`$StudySegmentsTable`：
///   `db.allTables.whereType<$GalgameSessionsTable>()` 这类按类型取表），或
///   字符串里出现统计表名（`customSelect('... FROM study_segments')`；相邻拼接、
///   插值与 `+` 拼接按最外层整串算一处，一串里的每张表各算一处）；kind = SQL
///   表名。import / part 的 URI 与注释不算。
///
/// 判据只看单个表达式里的字面文本，不做数据流 / 常量求值：表名经运行时计算才拼成
/// 的 SQL——经变量分几条语句拼（`sql += ...`）、集合拼（`[..].join()`）、字符码
/// 构造（`String.fromCharCodes`）、`replaceAll` 等字符串变换——都不在判据内。这些
/// 写法都是为了绕开规则，代码审查里按绕规则处理，不靠本规则兜。
///
/// 数据库目录是这些读取与表的定义处，两类都不计数（目录里碰表的公开成员都得登记，
/// 由 `test/stat_fact_reads_alignment_test.dart` 按表枚举钉住）；统计模块
/// （[StatFactReads.statsModules]）只有统计读取方法不计数，直接碰表照样计。豁免按
/// 「文件 × kind」计数。
class StatFactReadsViaService extends RatchetedRule {
  StatFactReadsViaService()
    : super(StatFactReads.ledger, description: '统计只经事实面读');

  static const String ruleName = StatFactReads.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't read {0} directly: {1}",
    correctionMessage:
        'Read statistics through loadStatFacts / StatFactsService '
        '(packages/fushi_engine/lib/stats/stat_facts.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct {0} read(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/stat_fact_reads_via_service.dart.',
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

/// `FushiDatabase` 及其 part、同目录辅助库所在的目录（库 URI 前缀）。
const String _databaseDirUri = 'package:fushi_core/src/database/';

/// 字符串里出现统计表名：整词匹配（`study_segments_x` 这类更长的名字不算）。
final RegExp _statTableNames = RegExp(
  '\\b(${StatFactReads.statTables.values.join('|')})\\b',
);

/// drift 生成的表类名（`$StudySegmentsTable`）→ SQL 表名：生成规则是
/// `$` + 首字母大写的访问器名 + `Table`。
final Map<String, String> _statTableClasses = <String, String>{
  for (final MapEntry<String, String> e in StatFactReads.statTables.entries)
    '\$${e.key[0].toUpperCase()}${e.key.substring(1)}Table': e.value,
};

/// `a + b` 的字符串拼接（也可能是数值加法；数值加法里没有字符串字面量，不会命中）。
bool _isPlus(AstNode node) =>
    node is BinaryExpression && node.operator.lexeme == '+';

/// [node] 在某个更外层的整串里：祖先里有字符串字面量（相邻拼接 / 插值）或 `+`
/// 拼接。整串只在最外层那一处算。
bool _insideOuterString(AstNode node) {
  for (AstNode? p = node.parent; p != null; p = p.parent) {
    if (p is StringLiteral || _isPlus(p)) return true;
  }
  return false;
}

class _Collector extends CodeVisitor {
  _Collector(this.path);

  /// 正在看的文件（仓库相对路径）。
  final String path;
  final List<RuleSite> sites = <RuleSite>[];

  void _add(AstNode node, String kind, String detail) {
    if (StatFactReads.ledger.isUncounted(path, kind)) return;
    sites.add(RuleSite(node, kind, detail));
  }

  // import / export / part 的 URI 是文件名，不是 SQL。
  @override
  void visitImportDirective(ImportDirective node) {}

  @override
  void visitExportDirective(ExportDirective node) {}

  @override
  void visitPartDirective(PartDirective node) {}

  @override
  void visitPartOfDirective(PartOfDirective node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final String name = node.name;
    final String? table = StatFactReads.statTables[name];
    if (table == null && !StatFactReads.factReads.contains(name)) return;
    if (node.inDeclarationContext()) return;
    final Element? element = node.element;
    if (element is! ExecutableElement) return;
    final String? library = element.baseElement.library?.uri.toString();
    if (library == null || !library.startsWith(_databaseDirUri)) return;
    if (table != null) {
      _add(
        node,
        table,
        'it touches the stat fact table `$table` directly instead of a '
        'registered fushi_core database method.',
      );
    } else {
      _add(
        node,
        name,
        'it bypasses the shared stat facts (cache, in-flight merge, profile '
        'and legacy visibility rules).',
      );
    }
  }

  @override
  void visitNamedType(NamedType node) {
    final String? table = _statTableClasses[node.name.lexeme];
    final String? library = node.element?.library?.uri.toString();
    if (table != null &&
        library != null &&
        library.startsWith(_databaseDirUri)) {
      _add(
        node,
        table,
        'it names the drift table class of `$table` to reach the stat fact '
        'table directly instead of a registered fushi_core database method.',
      );
    }
    super.visitNamedType(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (_isPlus(node)) _string(node);
    super.visitBinaryExpression(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _string(node);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    _string(node);
    super.visitAdjacentStrings(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    _string(node);
    super.visitStringInterpolation(node);
  }

  /// 最外层的一整串字符串（字面量、相邻拼接、插值、`+` 拼接链）里出现的每张统计
  /// 表各算一处；内层片段（相邻拼接的成员、`+` 的操作数、插值表达式里的字符串）
  /// 已算进外层整串，跳过。表达式照常往下访问。
  void _string(Expression node) {
    if (_insideOuterString(node)) return;
    final _StringText text = _StringText();
    node.accept(text);
    final Set<String> tables = <String>{
      for (final Match m in _statTableNames.allMatches(text.buffer.toString()))
        m[1]!,
    };
    for (final String table in tables.toList()..sort()) {
      _add(
        node,
        table,
        'its SQL text names the stat fact table `$table`; read it through a '
        'registered fushi_core database method.',
      );
    }
  }
}

/// 一整串字符串的字面文本：相邻拼接的片段、`+` 两侧的字面量与插值两侧的文字按
/// 运行时的样子首尾相接（`'FROM study_' 'segments'`、`'FROM study_' + 'segments'`
/// 拼出来就是表名）；值不可知的表达式（插值表达式、`+` 的非字面量操作数）处断开，
/// 表达式里再出现的字符串字面量也收进来。
class _StringText extends CodeVisitor {
  final StringBuffer buffer = StringBuffer();

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) =>
      buffer.write(node.value);

  @override
  void visitInterpolationString(InterpolationString node) =>
      buffer.write(node.value);

  @override
  void visitInterpolationExpression(InterpolationExpression node) {
    buffer.write('\n');
    super.visitInterpolationExpression(node);
    buffer.write('\n');
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (!_isPlus(node)) {
      _opaque(() => super.visitBinaryExpression(node));
      return;
    }
    _operand(node.leftOperand);
    _operand(node.rightOperand);
  }

  /// `+` 的操作数：字面量 / 内层 `+` 链（括号不改拼接结果）首尾相接，其余断开。
  void _operand(Expression operand) {
    final Expression e = operand.unParenthesized;
    if (e is StringLiteral || _isPlus(e)) {
      e.accept(this);
    } else {
      _opaque(() => e.accept(this));
    }
  }

  void _opaque(void Function() visit) {
    buffer.write('\n');
    visit();
    buffer.write('\n');
  }
}
