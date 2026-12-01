import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../code_visitor.dart';
import '../ledger/backup_merge_kernel_tables.dart';

/// 两条同步内核表规则（`fushi_backup_merge_kernel_tables`、`fushi_sync_kernel_write_marked`）
/// 共用的判据：什么算内核表对象 / Companion、字符串能不能拼出内核表名、一个声明带不带
/// 「写内核表」标注。内核表集合只在 [BackupMergeKernelTables.kernelTables] 写一次。

/// 一个表达式静态类型对应的内核表：[table] 是 SQL 名，[companion] 表示是 Companion
/// （写入载荷）而不是表对象。
typedef KernelTableType = ({String table, bool companion});

/// [element] 声明在 fushi_core 里。
bool isCoreElement(Element element) =>
    element.library?.uri.toString().startsWith(
      BackupMergeKernelTables.corePackage,
    ) ??
    false;

/// [type] 是内核表的表类（含生成的 `$<名>Table`）或它的 Companion 时返回是哪张表。
KernelTableType? kernelTableOfType(DartType? type) {
  if (type is! InterfaceType) return null;
  for (final InterfaceType t in <InterfaceType>[
    type,
    ...type.element.allSupertypes,
  ]) {
    final InterfaceElement element = t.element;
    if (!isCoreElement(element)) continue;
    for (final MapEntry<String, String> e
        in BackupMergeKernelTables.kernelTables.entries) {
      if (element.name == e.value) return (table: e.key, companion: false);
      if (element.name == '${e.value}Companion') {
        return (table: e.key, companion: true);
      }
    }
  }
  return null;
}

/// 外层表达式的静态类型也是同一张内核表时，只在外层算一次（`_db.mediaLinks` 里的
/// `mediaLinks`、`(t)` 里的 `t`）。
bool parentHasSameKernelType(Expression node) {
  final AstNode? parent = node.parent;
  return parent is Expression &&
      parent.staticType == node.staticType &&
      kernelTableOfType(parent.staticType) != null;
}

bool _isCoreAnnotation(ElementAnnotation a, String className) {
  final DartObject? value = a.computeConstantValue();
  final DartType? type = value?.type;
  return type is InterfaceType &&
      type.element.name == className &&
      isCoreElement(type.element);
}

bool _isMarkAnnotation(ElementAnnotation a) =>
    _isCoreAnnotation(a, BackupMergeKernelTables.writeMarkClass);

bool _isTableNameAnnotation(ElementAnnotation a) =>
    _isCoreAnnotation(a, BackupMergeKernelTables.tableNameMarkClass);

/// 声明本身带标注；字段 / 顶层变量的隐式 getter / setter 看变量上的标注（标注写在
/// 字段声明上）。
bool _hasMark(Element element) =>
    element.metadata.annotations.any(_isMarkAnnotation) ||
    (element is PropertyAccessorElement &&
        element.variable.metadata.annotations.any(_isMarkAnnotation));

/// [element]（被引用的方法 / 函数 / getter / setter / 构造函数，字段与顶层变量经它们的
/// 隐式 getter / setter）是否带「写内核表」标注。类成员连同
/// 它在超类型里同名的被覆盖成员一起看：子类覆盖了带标注的 DAO 却没标，引用子类成员
/// 照样算。
bool marksKernelWrite(Element? element) {
  if (element is! ExecutableElement) return false;
  if (_hasMark(element)) return true;
  final Element? owner = element.enclosingElement;
  final String? name = element.name;
  if (owner is! InterfaceElement || name == null) return false;
  for (final InterfaceType st in owner.allSupertypes) {
    final ExecutableElement? inherited = switch (element) {
      SetterElement() => st.getSetter(name),
      GetterElement() => st.getGetter(name),
      _ => st.getMethod(name),
    };
    if (inherited != null && _hasMark(inherited)) return true;
  }
  return false;
}

/// 声明自己的标注里有没有「写内核表」标注（返回那条标注，供报「多余的标注」定位）。
Annotation? writeMarkOf(NodeList<Annotation> metadata) {
  for (final Annotation a in metadata) {
    final ElementAnnotation? e = a.elementAnnotation;
    if (e != null && _isMarkAnnotation(e)) return a;
  }
  return null;
}

/// 形参声明上的「表名形参」标注（`@writtenTableName`，返回那条标注，供报「多余的
/// 标注」定位）。
Annotation? tableNameMarkOf(NodeList<Annotation> metadata) {
  for (final Annotation a in metadata) {
    final ElementAnnotation? e = a.elementAnnotation;
    if (e != null && _isTableNameAnnotation(e)) return a;
  }
  return null;
}

/// [element] 是带 `@writtenTableName` 标注的形参：通用写入 helper 的表名由它给出。
bool isWrittenTableNameParameter(Element? element) =>
    element is FormalParameterElement &&
    element.baseElement.metadata.annotations.any(_isTableNameAnnotation);

/// 调用的实参表 [arguments] 里交给被调方带 `@writtenTableName` 形参的实参（位置实参或
/// `name: value`）：实参节点、形参与实参的值表达式。
Iterable<
  ({Argument argument, FormalParameterElement parameter, Expression value})
>
writtenTableNameArguments(ArgumentList arguments) sync* {
  for (final Argument a in arguments.arguments) {
    final FormalParameterElement? parameter = a.correspondingParameter;
    if (parameter != null && isWrittenTableNameParameter(parameter)) {
      yield (argument: a, parameter: parameter, value: a.argumentExpression);
    }
  }
}

/// [node] 子树里引用到的 `@writtenTableName` 形参（SQL 的表名段由它们给出）。
Set<Element> writtenTableNameParametersIn(AstNode node) {
  final _TableNameParameters visitor = _TableNameParameters();
  node.accept(visitor);
  return visitor.found;
}

class _TableNameParameters extends CodeVisitor {
  final Set<Element> found = <Element>{};

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (isWrittenTableNameParameter(element)) found.add(element!.baseElement);
    super.visitSimpleIdentifier(node);
  }
}

/// 写语句（`INSERT [OR x] INTO` / `REPLACE INTO` / `UPDATE [OR x]` / `DELETE FROM`）后面
/// 的目标表名段（求值后的小写文本）。
final RegExp _writeTarget = RegExp(
  r'\b(?:insert(?:\s+or\s+[a-z]+)?\s+into|replace\s+into|'
  r'update(?:\s+or\s+[a-z]+)?|delete\s+from)\s+([^\s(]+)',
);

/// 求值后的 SQL [text] 里有写语句、目标表名却含求不出的段（表名运行时才定）。
bool writesTableNamedAtRunTime(String text) => _writeTarget
    .allMatches(text)
    .any((RegExpMatch m) => m.group(1)!.contains(wildcard));

/// 求值结果里的通配段。
const String wildcard = '\u0000';

bool _isStringType(DartType? type) =>
    type is InterfaceType &&
    type.element.name == 'String' &&
    type.element.library.isDartCore;

/// [node] 是字符串字面量 / `+` 拼接 / 括起来的字符串表达式。
bool isStringExpression(AstNode node) =>
    node is StringLiteral ||
    (node is BinaryExpression &&
        node.operator.type == TokenType.PLUS &&
        _isStringType(node.staticType)) ||
    (node is ParenthesizedExpression &&
        isStringExpression(node.unParenthesized));

/// [node] 是不是某个更大的字符串表达式的一段（那样只在最外层求一次值）。
bool insideStringExpression(AstNode node) {
  for (AstNode? p = node.parent; p != null; p = p.parent) {
    if (p is InterpolationExpression ||
        p is InterpolationString ||
        p is ParenthesizedExpression) {
      continue;
    }
    if (isStringExpression(p)) return true;
    return false;
  }
  return false;
}

/// 编译单元里的字符串常量求值器：相邻字面量、`+` 拼接、插值都并起来；引用的 `const`
/// 变量取常量值，同单元里带初始化式的 `final` 局部变量 / 顶层变量 / 字段按初始化式求；
/// 求不出的段当通配 [wildcard]。结果小写。
class StringEvaluator {
  StringEvaluator(CompilationUnit unit) {
    unit.accept(_Initializers(_initializers));
  }

  final Map<Element, Expression> _initializers = <Element, Expression>{};

  String evaluate(Expression e) => _evaluate(e, <Element>{});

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
      final Expression? init = _initializers[variable];
      if (init != null && seen.add(variable)) {
        final String value = _evaluate(init, seen);
        seen.remove(variable);
        return value;
      }
    }
    return wildcard;
  }
}

/// 同单元里带初始化式的变量（局部 / 顶层 / 字段）：元素 → 初始化式。
class _Initializers extends CodeVisitor {
  _Initializers(this.byElement);

  final Map<Element, Expression> byElement;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (element != null && init != null) byElement[element] = init;
    super.visitVariableDeclaration(node);
  }
}

final RegExp _word = RegExp(r'[a-z0-9_]');

bool _wordChar(String c) => _word.hasMatch(c);

/// 求值后的字符串 [text]（通配段可展开成任意字符串）里第一张能在词边界上拼出来的内核
/// 表（至少 [BackupMergeKernelTables.minLiteralChars] 个字符——表名更短时为全部——落在
/// 已知字符上）；没有返回 null。
String? spelledKernelTable(String text) {
  for (final String table in BackupMergeKernelTables.kernelTables.keys) {
    if (_spells(text, table)) return table;
  }
  return null;
}

bool _spells(String text, String table) {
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
      result = (i == text.length || text[i] == wildcard || !_wordChar(text[i]))
          ? 0
          : impossible;
    } else if (i < text.length) {
      final String c = text[i];
      if (c == wildcard) {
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
        text[s] == wildcard ||
        text[s - 1] == wildcard ||
        !_wordChar(text[s - 1]);
    if (boundary && best(s, 0) >= need) return true;
  }
  return false;
}
