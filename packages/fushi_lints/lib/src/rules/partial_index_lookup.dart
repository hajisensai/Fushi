import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/partial_index_lookup.dart';
import '../ratchet.dart';
import 'sql_text.dart';

/// 部分索引（`CREATE INDEX … WHERE <列> != ''`，[PartialIndexLookups.keys]）的键列做等值 /
/// 集合查询必须把索引条件一起写出来。
///
/// 被守住的那类问题：SQLite 从 `uid = ?` 推不出 `uid != ''`，部分索引用不上，整表扫。
/// kind = `<表>.<列>`，两种命中：
///
/// - **drift 比较**：[_compares] 里的方法，接收者解析到键列（表访问器、闭包参数、
///   `alias(…)`、级联都一样，按列 getter 所在的表类认，不看变量名）；列写在比较的实参里
///   （`a.localUid.equalsExp(epubBooks.uid)`）同样算。同一串 `&` 里带着同一列的
///   `isNonEmptyKey` 就是写全了的，放过；
/// - **SQL 文本**：最外层字符串整串求值（[SqlTextEvaluator]），按词法单元找 `FROM` /
///   `JOIN` / `UPDATE` 点到的这张表，它所在的那层查询里键列参与 `=` / `IN`、却没有
///   `<列> != ''` / `<> ''`。`UPDATE … SET <列> = ?` 是赋值，不算查找；`= ''` 找的就是没有键
///   的行，也不算。
///
/// 迁移步骤是一次性 SQL，不计数。静态分析的边界：列先存进变量再比较、一条 SQL 的表与条件
/// 分在两个互不拼接的字符串里，判不出来。
class PartialIndexLookupRule extends RatchetedRule {
  PartialIndexLookupRule()
    : super(PartialIndexLookups.ledger, description: '部分索引的键列查找必须带索引条件');

  static const String ruleName = PartialIndexLookups.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Lookup on {0} can't use its partial index: {1}",
    correctionMessage:
        'Use equalsIndexedKey / isInIndexedKeys (or `& column.isNonEmptyKey`) '
        "from fushi_core; in raw SQL add `AND <column> != ''`.",
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} unindexed lookup(s) on {0} in this file but '
        'found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/partial_index_lookup.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final FinalInitializers finals = FinalInitializers();
    unit.accept(finals);
    final _Collector collector = _Collector(
      repoRelativePath(context)!,
      SqlTextEvaluator(finals.map),
    );
    unit.accept(collector);
    return collector.sites;
  }
}

/// 等值 / 集合比较：drift 的 `Expression` 方法与 fushi_core 的 `isInKeys`。
const Set<String> _compares = <String>{
  'equals', 'equalsExp', 'equalsNullable', 'isExp', 'isValue', //
  'isIn', 'isInExp', 'isInKeys', 'isInQuery',
};

/// 索引条件本身（fushi_core `PartialIndexKey.isNonEmptyKey`）。
const String _indexCondition = 'isNonEmptyKey';

const String _databaseDirUri = 'package:fushi_core/src/database/';

class _Collector extends CodeVisitor {
  _Collector(this.path, this.sqlText);

  final String path;
  final SqlTextEvaluator sqlText;
  final List<RuleSite> sites = <RuleSite>[];

  void _add(AstNode node, PartialIndexKey key, String detail) {
    if (PartialIndexLookups.ledger.isUncounted(path, key.kind)) return;
    sites.add(RuleSite(node, key.kind, detail));
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_compares.contains(node.methodName.name)) {
      final Expression? target = node.realTarget;
      for (final Expression side in <Expression>[
        ?target,
        for (final Argument a in node.argumentList.arguments)
          if (a is Expression) a,
      ]) {
        final PartialIndexKey? key = _keyColumn(side);
        if (key == null || _hasIndexCondition(node, side)) continue;
        _add(
          side,
          key,
          "`${node.methodName.name}` does not state `${key.column} != ''`.",
        );
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    _sql(node);
    super.visitBinaryExpression(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _sql(node);
    super.visitSimpleStringLiteral(node);
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    _sql(node);
    super.visitAdjacentStrings(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    _sql(node);
    super.visitStringInterpolation(node);
  }

  void _sql(Expression node) {
    if (!SqlTextEvaluator.isRoot(node)) return;
    final String text = sqlText.text(node);
    for (final PartialIndexKey key in PartialIndexLookups.keys) {
      if (sqlLooksUpWithoutIndexCondition(text, key)) {
        _add(
          node,
          key,
          "its SQL compares ${key.column} without `${key.column} != ''`.",
        );
      }
    }
  }
}

/// [e] 是不是某个键列：按解析出的 getter 所在的表类（声明的或 drift 生成的）认。
PartialIndexKey? _keyColumn(Expression e) {
  final Element? element = switch (e.unParenthesized) {
    final Identifier id => id.element,
    final PropertyAccess access => access.propertyName.element,
    _ => null,
  }?.baseElement;
  final Element? column = canonElement(element);
  final String? owner = column?.enclosingElement?.name;
  if (column == null ||
      owner == null ||
      !(column.library?.uri.toString().startsWith(_databaseDirUri) ?? false)) {
    return null;
  }
  for (final PartialIndexKey key in PartialIndexLookups.keys) {
    if (column.name == key.getter &&
        (owner == key.tableClass || owner == '\$${key.tableClass}Table')) {
      return key;
    }
  }
  return null;
}

/// 比较 [compare] 所在的那串 `&` 里有没有 [column] 的 `isNonEmptyKey`。
bool _hasIndexCondition(Expression compare, Expression column) {
  Expression top = compare;
  for (AstNode? p = top.parent; p != null; p = p.parent) {
    if (p is! ParenthesizedExpression && !_isAnd(p)) break;
    top = p as Expression;
  }
  final String source = column.unParenthesized.toSource();
  bool conditionIn(Expression raw) {
    final Expression e = raw.unParenthesized;
    if (e is BinaryExpression && _isAnd(e)) {
      return conditionIn(e.leftOperand) || conditionIn(e.rightOperand);
    }
    return switch (e) {
      PropertyAccess() =>
        e.propertyName.name == _indexCondition &&
            e.realTarget.unParenthesized.toSource() == source,
      PrefixedIdentifier() =>
        e.identifier.name == _indexCondition && e.prefix.toSource() == source,
      _ => false,
    };
  }

  return conditionIn(top);
}

bool _isAnd(AstNode node) =>
    node is BinaryExpression && node.operator.lexeme == '&';

/// SQL 文本 [sql] 里有没有一层查询点到了 [key] 的表、拿键列做等值 / 集合比较、却没写索引
/// 条件。
bool sqlLooksUpWithoutIndexCondition(String sql, PartialIndexKey key) {
  if (!sql.toLowerCase().contains(key.table)) return false;
  final List<SqlToken> tokens = sqlTokens(sql, keepLiterals: true);
  for (int i = 0; i < tokens.length; i++) {
    if (_isIdent(tokens[i], key.table) &&
        _inTablePosition(tokens, i) &&
        _TableRef(tokens, i, key).unindexedLookup) {
      return true;
    }
  }
  return false;
}

bool _isIdent(SqlToken t, String lowerName) =>
    t.kind == SqlTok.ident && t.text.toLowerCase() == lowerName;

/// 复合查询的分界：两边各是一条独立的查询。
const Set<String> _compound = <String>{'UNION', 'EXCEPT', 'INTERSECT'};

/// 逗号往前退到这些词之一，说明它不在 `FROM` 的表列表里。
const Set<String> _notTableList = <String>{
  'SELECT', 'WHERE', 'ON', 'SET', 'BY', 'HAVING', 'VALUES', 'USING', //
  'LIMIT', 'RETURNING',
};

/// [i] 的标识符是不是 `FROM` / `JOIN` / `UPDATE` 点到的表（可带 schema 限定）。
bool _inTablePosition(List<SqlToken> tokens, int i) {
  int p = i - 1;
  if (p >= 1 && tokens[p].kind == SqlTok.dot) p -= 2;
  if (p < 0) return false;
  final String word = _word(tokens[p]);
  if (word == 'FROM' || word == 'JOIN' || word == 'UPDATE') return true;
  // `UPDATE OR IGNORE t`。
  if (p >= 2 &&
      _word(tokens[p - 1]) == 'OR' &&
      _word(tokens[p - 2]) == 'UPDATE') {
    return true;
  }
  if (tokens[p].kind != SqlTok.comma) return false;
  int depth = 0;
  for (int j = p; j >= 0; j--) {
    final SqlToken t = tokens[j];
    if (t.kind == SqlTok.close) depth++;
    if (t.kind == SqlTok.open && --depth < 0) return false;
    if (depth != 0) continue;
    if (t.text == ';' || _notTableList.contains(_word(t))) return false;
    if (_word(t) == 'FROM') return true;
  }
  return false;
}

String _word(SqlToken t) => t.kind == SqlTok.ident ? t.upper : '';

/// 一处表引用与它所在的那层查询。
final class _TableRef {
  _TableRef(this.tokens, this.index, this.key) {
    int a = index + 1;
    if (a < tokens.length && _word(tokens[a]) == 'AS') a++;
    final SqlToken? alias = a < tokens.length ? tokens[a] : null;
    if (alias != null &&
        (alias.kind == SqlTok.placeholder ||
            alias.kind == SqlTok.ident &&
                !sqlAliasStops.contains(alias.upper))) {
      _alias = alias;
    }
    _collectScope();
  }

  final List<SqlToken> tokens;
  final int index;
  final PartialIndexKey key;
  SqlToken? _alias;

  /// 这层查询的词法单元下标（含嵌套子查询；去掉 `UPDATE … SET` 的赋值）。
  final List<int> _scope = <int>[];

  /// [_scope] 里属于嵌套子查询的那些：裸列名在那里归子查询自己的表。
  final Set<int> _nestedQuery = <int>{};

  void _collectScope() {
    bool ends(SqlToken t) => t.text == ';' || _compound.contains(_word(t));
    int start = index;
    for (int depth = 0; start > 0; start--) {
      final SqlToken t = tokens[start - 1];
      if (t.kind == SqlTok.close) depth++;
      if (t.kind == SqlTok.open && --depth < 0) break;
      if (depth == 0 && ends(t)) break;
    }
    final List<int> selectDepths = <int>[];
    bool assigning = false;
    for (int i = start, depth = 0; i < tokens.length; i++) {
      final SqlToken t = tokens[i];
      if (t.kind == SqlTok.open) {
        depth++;
        if (i + 1 < tokens.length && _word(tokens[i + 1]) == 'SELECT') {
          selectDepths.add(depth);
        }
      }
      if (t.kind == SqlTok.close) {
        if (selectDepths.lastOrNull == depth) selectDepths.removeLast();
        if (--depth < 0) break;
      }
      if (depth == 0) {
        if (ends(t)) break;
        if (_word(t) == 'SET') assigning = true;
        if (_word(t) == 'FROM' || _word(t) == 'WHERE') assigning = false;
      }
      if (assigning && depth == 0) continue;
      _scope.add(i);
      if (selectDepths.isNotEmpty) _nestedQuery.add(i);
    }
  }

  /// 键列被拿来比较、这层查询里又没有索引条件。
  bool get unindexedLookup {
    bool compared = false;
    for (final int i in _scope) {
      if (!_isKeyColumn(i)) continue;
      if (_isIndexCondition(i)) return false;
      compared = compared || _isCompared(i);
    }
    return compared;
  }

  bool _isKeyColumn(int i) {
    if (!_isIdent(tokens[i], key.column)) return false;
    if (i < 2 || tokens[i - 1].kind != SqlTok.dot) {
      return _alias == null && !_nestedQuery.contains(i);
    }
    final SqlToken owner = tokens[i - 2];
    final SqlToken? alias = _alias;
    if (alias == null) return _isIdent(owner, key.table);
    return owner.kind == alias.kind &&
        owner.text.toLowerCase() == alias.text.toLowerCase();
  }

  String _text(int i) => i >= 0 && i < tokens.length ? tokens[i].text : '';

  /// `<列> != ''` / `<列> <> ''`。
  bool _isIndexCondition(int i) =>
      (_text(i + 1) == '!' && _text(i + 2) == '=' ||
          _text(i + 1) == '<' && _text(i + 2) == '>') &&
      _text(i + 3) == "''";

  bool _isCompared(int i) {
    if (_text(i + 1).toUpperCase() == 'IN') return true;
    if (_text(i + 1) == '=') {
      return _text(_text(i + 2) == '=' ? i + 3 : i + 2) != "''";
    }
    final int before = i >= 2 && tokens[i - 1].kind == SqlTok.dot
        ? i - 3
        : i - 1;
    if (_text(before) != '=') return false;
    final int left = _text(before - 1) == '=' ? before - 2 : before - 1;
    return !const <String>{'!', '<', '>', "''"}.contains(_text(left));
  }
}
