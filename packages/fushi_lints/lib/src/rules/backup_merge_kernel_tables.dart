import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/backup_merge_kernel_tables.dart';
import '../ratchet.dart';

/// 备份合并不碰同步内核的表（架构重构 B7，backup-merge-reimplements-sync）。
///
/// 合集、标签、作品图谱在备份合并里与在线同步走同一个内核：读备份库用清单 loader，落地
/// 只经 `applyCollectionLocalChanges` / `applyTagManifest` / `applyMediaLinkManifest`。
/// 备份合并代码（`fushi/lib/src/sync/backup_merge/`）再自己写一份 SQL / 直接摆弄
/// drift 表 / 调写这些表的 DAO，就是又长出一份与内核分叉的合并语义。
///
/// 三种命中，各按解析结果认，不按变量名认：
/// - [BackupMergeKernelTables.sqlKind]：任何字符串表达式先做常量求值——相邻字面量、
///   `+` 拼接、插值都并起来；插值 / 拼接里引用的 `const` 变量取常量值，同单元里带
///   初始化式的 `final` 局部变量 / 顶层变量 / 字段按初始化式求；求不出的段当通配——
///   再看能不能拼出内核表的 SQL 名（词边界上、至少
///   [BackupMergeKernelTables.minLiteralChars] 个字符落在已知片段上）。`'media_' + 'links'`、
///   `'${t}_links'` 都算。
/// - [BackupMergeKernelTables.tableObjectKind]：静态类型是内核表的 drift 表类（含生成的
///   `$<名>Table`）或它的 Companion 的表达式，不论经什么变量 / 别名拿到。
/// - [BackupMergeKernelTables.daoKind]：接收者静态类型是 `FushiDatabase`（或子类型）、方法
///   名符合 [BackupMergeKernelTables.daoNamePattern] 的调用与拆下（tear-off）。
///
/// **边界**：经函数类型变量 / 动态调用间接拿到的 DAO、在作用域外的库里写好再被调用的
/// SQL，规则看不见（lint 拿不到别的库的解析结果）——落地入口本身在 fushi_engine，由那边的
/// 对拍测试守语义。
class BackupMergeKernelTablesRule extends RatchetedRule {
  BackupMergeKernelTablesRule()
    : super(BackupMergeKernelTables.ledger, description: '备份合并不碰同步内核的表');

  static const String ruleName = BackupMergeKernelTables.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Backup merge mustn't touch sync-kernel table {0} directly: {1}",
    correctionMessage:
        'Read the backup through the manifest loaders and land through '
        'applyCollectionLocalChanges / applyTagManifest / '
        'applyMediaLinkManifest.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} reference(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/backup_merge_kernel_tables.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Initializers initializers = _Initializers();
    unit.accept(initializers);
    final _Collector collector = _Collector(initializers.byElement);
    unit.accept(collector);
    return collector.sites;
  }
}

/// 同单元里带初始化式的变量（局部 / 顶层 / 字段）：元素 → 初始化式，给字符串求值用。
class _Initializers extends RecursiveAstVisitor<void> {
  final Map<Element, Expression> byElement = <Element, Expression>{};

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (element != null && init != null) byElement[element] = init;
    super.visitVariableDeclaration(node);
  }
}

/// 求值结果里的通配段。
const String _wild = '\u0000';

final RegExp _daoName = RegExp(BackupMergeKernelTables.daoNamePattern);

class _Collector extends GeneralizingAstVisitor<void> {
  _Collector(this.initializers);

  final Map<Element, Expression> initializers;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitDirective(Directive node) {}

  @override
  void visitExpression(Expression node) {
    if (_isStringExpression(node) && !_insideStringExpression(node)) {
      final String text = _evaluate(node, <Element>{});
      for (final String table in BackupMergeKernelTables.kernelTables.keys) {
        if (_spells(text, table)) {
          sites.add(
            RuleSite(
              node,
              BackupMergeKernelTables.sqlKind,
              'the string spells the table name "$table"',
            ),
          );
          break;
        }
      }
    }
    final String? table = _kernelTableOfType(node.staticType);
    if (table != null && !_parentHasSameType(node)) {
      sites.add(
        RuleSite(
          node,
          BackupMergeKernelTables.tableObjectKind,
          'this expression is the drift table / companion of "$table"',
        ),
      );
    }
    super.visitExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _checkDao(node.methodName, node.realTarget);
    super.visitMethodInvocation(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    _checkDao(node.identifier, node.prefix);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    _checkDao(node.propertyName, node.realTarget);
    super.visitPropertyAccess(node);
  }

  void _checkDao(SimpleIdentifier name, Expression? target) {
    if (target == null || !_isDatabase(target.staticType)) return;
    if (name.element is! ExecutableElement) return;
    if (!_daoName.hasMatch(name.name)) return;
    sites.add(
      RuleSite(
        name,
        BackupMergeKernelTables.daoKind,
        '${name.name} writes a sync-kernel table',
      ),
    );
  }

  // ── 字符串求值 ──

  static bool _isStringType(DartType? type) =>
      type is InterfaceType &&
      type.element.name == 'String' &&
      type.element.library.isDartCore;

  static bool _isStringExpression(AstNode node) =>
      node is StringLiteral ||
      (node is BinaryExpression &&
          node.operator.type == TokenType.PLUS &&
          _isStringType(node.staticType)) ||
      (node is ParenthesizedExpression &&
          _isStringExpression(node.unParenthesized));

  /// [node] 是不是某个更大的字符串表达式的一段（那样只在最外层求一次值）。
  static bool _insideStringExpression(AstNode node) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is InterpolationExpression ||
          p is InterpolationString ||
          p is ParenthesizedExpression) {
        continue;
      }
      if (_isStringExpression(p)) return true;
      return false;
    }
    return false;
  }

  String _evaluate(Expression e, Set<Element> seen) {
    final Expression node = e.unParenthesized;
    if (node is SimpleStringLiteral) return node.value.toLowerCase();
    if (node is AdjacentStrings) {
      return node.strings.map((StringLiteral s) => _evaluate(s, seen)).join();
    }
    if (node is StringInterpolation) {
      final StringBuffer out = StringBuffer();
      for (final InterpolationElement part in node.elements) {
        if (part is InterpolationString) {
          out.write(part.value.toLowerCase());
        } else if (part is InterpolationExpression) {
          out.write(_evaluate(part.expression, seen));
        }
      }
      return out.toString();
    }
    if (node is BinaryExpression &&
        node.operator.type == TokenType.PLUS &&
        _isStringType(node.staticType)) {
      return _evaluate(node.leftOperand, seen) +
          _evaluate(node.rightOperand, seen);
    }
    final Element? element = switch (node) {
      SimpleIdentifier() => node.element,
      PrefixedIdentifier() => node.element,
      PropertyAccess() => node.propertyName.element,
      _ => null,
    };
    final Element? variable = element is PropertyAccessorElement
        ? element.variable
        : element;
    if (variable is VariableElement) {
      final String? constant = variable.computeConstantValue()?.toStringValue();
      if (constant != null) return constant.toLowerCase();
      final Expression? init = initializers[variable];
      if (init != null && seen.add(variable)) {
        final String value = _evaluate(init, seen);
        seen.remove(variable);
        return value;
      }
    }
    return _wild;
  }

  static final RegExp _word = RegExp(r'[a-z0-9_]');

  static bool _wordChar(String c) => _word.hasMatch(c);

  /// [text]（通配段可展开成任意字符串）能不能在词边界上拼出 [table]，且至少
  /// [BackupMergeKernelTables.minLiteralChars] 个字符（表名更短时为全部）落在已知字符上。
  static bool _spells(String text, String table) {
    final int need = table.length < BackupMergeKernelTables.minLiteralChars
        ? table.length
        : BackupMergeKernelTables.minLiteralChars;
    final Map<int, int> memo = <int, int>{};
    const int impossible = -1;

    // 从 text[i] 起匹配 table[j..]，返回落在已知字符上的最多字符数；不可能时 -1。
    int best(int i, int j) {
      final int key = i * (table.length + 1) + j;
      final int? cached = memo[key];
      if (cached != null) return cached;
      int result = impossible;
      if (j == table.length) {
        // 表名之后要是词边界：串尾、通配（可以以非词字符开头）、或非词字符。
        result = (i == text.length || text[i] == _wild || !_wordChar(text[i]))
            ? 0
            : impossible;
      } else if (i < text.length) {
        final String c = text[i];
        if (c == _wild) {
          // 通配吞下 table[j..k)（k == 长度时通配之后自带边界）。
          for (int k = j; k <= table.length; k++) {
            final int rest = k == table.length ? 0 : best(i + 1, k);
            if (rest > result) result = rest;
          }
        } else if (c == table[j]) {
          final int rest = best(i + 1, j + 1);
          if (rest != impossible) result = rest + 1;
        }
      }
      memo[key] = result;
      return result;
    }

    for (int s = 0; s < text.length; s++) {
      final bool boundary =
          s == 0 ||
          text[s] == _wild ||
          text[s - 1] == _wild ||
          !_wordChar(text[s - 1]);
      if (boundary && best(s, 0) >= need) return true;
    }
    return false;
  }

  // ── 类型 ──

  static bool _inCore(Element element) =>
      element.library?.uri.toString().startsWith(
        BackupMergeKernelTables.corePackage,
      ) ??
      false;

  /// [type] 是内核表的表类 / Companion 时返回表的 SQL 名。
  static String? _kernelTableOfType(DartType? type) {
    if (type is! InterfaceType) return null;
    for (final InterfaceType t in <InterfaceType>[
      type,
      ...type.element.allSupertypes,
    ]) {
      final InterfaceElement element = t.element;
      if (!_inCore(element)) continue;
      for (final MapEntry<String, String> e
          in BackupMergeKernelTables.kernelTables.entries) {
        if (element.name == e.value || element.name == '${e.value}Companion') {
          return e.key;
        }
      }
    }
    return null;
  }

  static bool _isDatabase(DartType? type) {
    if (type is! InterfaceType) return false;
    return <InterfaceType>[type, ...type.element.allSupertypes].any(
      (InterfaceType t) =>
          t.element.name == BackupMergeKernelTables.databaseClass &&
          _inCore(t.element),
    );
  }

  /// 外层表达式的静态类型也是同一张内核表时，只在外层报一次（`_db.mediaLinks` 里的
  /// `mediaLinks`、`(t)` 里的 `t`）。
  static bool _parentHasSameType(Expression node) {
    final AstNode? parent = node.parent;
    return parent is Expression &&
        parent.staticType == node.staticType &&
        _kernelTableOfType(parent.staticType) != null;
  }
}
