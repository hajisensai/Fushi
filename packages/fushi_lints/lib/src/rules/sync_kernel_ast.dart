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

/// [element] 自己的声明上带「写内核表」标注（不看被它覆盖的超类成员）。
bool ownsKernelWriteMark(Element? element) =>
    element is ExecutableElement && _hasMark(element);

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

  /// 字符串 [e] 里插值引用的 for-in 循环变量迭代的是字符串常量清单（集合字面量，或
  /// `const` 的 `List<String>` / `Set<String>` 变量）时，把循环变量逐个换成清单里的值求值，
  /// 返回每种取值下的结果；没有这种循环变量返回 null。只展开一个循环变量（多个时
  /// 返回 null，按求不出算）。
  List<String>? evaluateOverLoopValues(Expression e) {
    final _LoopVariables finder = _LoopVariables();
    e.accept(finder);
    final Map<Element, List<String>> loops = <Element, List<String>>{};
    for (final SimpleIdentifier id in finder.identifiers) {
      final Element? element = id.element;
      if (element is! LocalVariableElement || loops.containsKey(element)) {
        continue;
      }
      final List<String>? values = _loopValues(id, element);
      if (values != null) loops[element] = values;
    }
    if (loops.length != 1) return null;
    final MapEntry<Element, List<String>> loop = loops.entries.single;
    return <String>[
      for (final String v in loop.value)
        _evaluate(e, <Element>{}, <Element, String>{loop.key: v}),
    ];
  }

  /// [variable] 是 for-in 循环变量、迭代字符串常量清单时返回清单里的值。
  static List<String>? _loopValues(AstNode at, LocalVariableElement variable) {
    for (AstNode? n = at.parent; n != null; n = n.parent) {
      final ForLoopParts? parts = n is ForLoop ? n.forLoopParts : null;
      if (parts is! ForEachPartsWithDeclaration ||
          parts.loopVariable.declaredFragment?.element != variable) {
        continue;
      }
      return _stringConstants(parts.iterable);
    }
    return null;
  }

  static List<String>? _stringConstants(Expression iterable) {
    final Expression e = iterable.unParenthesized;
    if (e is TypedLiteral) {
      final List<CollectionElement> elements = switch (e) {
        ListLiteral(:final NodeList<CollectionElement> elements) => elements,
        SetOrMapLiteral(:final NodeList<CollectionElement> elements) =>
          elements,
      };
      final List<String> out = <String>[];
      for (final CollectionElement c in elements) {
        if (c is! SimpleStringLiteral) return null;
        out.add(c.value.toLowerCase());
      }
      return out;
    }
    final Element? element = switch (e) {
      SimpleIdentifier() => e.element,
      PrefixedIdentifier() => e.element,
      PropertyAccess() => e.propertyName.element,
      _ => null,
    };
    final Element? variable = element is PropertyAccessorElement
        ? element.variable
        : element;
    if (variable is! VariableElement || !variable.isConst) return null;
    final DartObject? value = variable.computeConstantValue();
    final List<DartObject>? items =
        value?.toListValue() ?? value?.toSetValue()?.toList();
    if (items == null) return null;
    final List<String> out = <String>[];
    for (final DartObject item in items) {
      final String? v = item.toStringValue();
      if (v == null) return null;
      out.add(v.toLowerCase());
    }
    return out;
  }

  String _evaluate(
    Expression e,
    Set<Element> seen, [
    Map<Element, String> overrides = const <Element, String>{},
  ]) {
    final Expression node = e.unParenthesized;
    if (node is SimpleStringLiteral) return node.value.toLowerCase();
    if (node is AdjacentStrings) {
      return node.strings
          .map((StringLiteral s) => _evaluate(s, seen, overrides))
          .join();
    }
    if (node is StringInterpolation) {
      final StringBuffer out = StringBuffer();
      for (final InterpolationElement part in node.elements) {
        if (part is InterpolationString) {
          out.write(part.value.toLowerCase());
        } else if (part is InterpolationExpression) {
          out.write(_evaluate(part.expression, seen, overrides));
        }
      }
      return out.toString();
    }
    if (node is BinaryExpression &&
        node.operator.type == TokenType.PLUS &&
        _isStringType(node.staticType)) {
      return _evaluate(node.leftOperand, seen, overrides) +
          _evaluate(node.rightOperand, seen, overrides);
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
    final String? overridden = overrides[variable];
    if (overridden != null) return overridden;
    if (variable is VariableElement) {
      final String? constant = variable.computeConstantValue()?.toStringValue();
      if (constant != null) return constant.toLowerCase();
      final Expression? init = _initializers[variable];
      if (init != null && seen.add(variable)) {
        final String value = _evaluate(init, seen, overrides);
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

/// [element] 声明在标注规则管着的包里（[BackupMergeKernelTables.markedPackages]：
/// fushi_core、fushi_engine、应用本体）。这些包里写内核表的声明都必须带
/// `@writesSyncKernelTable`，被调函数的体归标注规则查。
bool isMarkedScopeElement(Element element) {
  final String? uri = element.library?.uri.toString();
  if (uri == null) return false;
  return BackupMergeKernelTables.markedPackages.any(uri.startsWith);
}

/// drift 写入口：数据库 / batch 上第一个实参是要写的表（`into(t)`、`update(t)`、
/// `delete(t)`、`batch.insert(t, …)`……），以及表对象自己的写成员（`t.insertOne(…)`、
/// `t.deleteWhere(…)`……，drift 的 `TableStatements` 扩展）。
const Set<String> driftTableWriteCalls = <String>{
  'into',
  'update',
  'delete',
  'insert',
  'insertAll',
  'insertOne',
  'insertAllOnConflictUpdate',
  'insertOnConflictUpdate',
  'insertReturning',
  'insertReturningOrNull',
  'replace',
  'replaceAll',
  'deleteWhere',
  'deleteAll',
};

/// [type] 是**没说是哪张表**的 drift 表类型：`Table` / `TableInfo<…>` /
/// `ResultSetImplementation<…>` 这类 drift 自己的泛型表接口（或以它们为上界的类型
/// 形参），不是某张具体表生成的 `$<名>Table`。拿它写，目标表在运行时才定。
bool isUnnamedDriftTable(DartType? type) {
  if (type is TypeParameterType) return isUnnamedDriftTable(type.bound);
  if (type is! InterfaceType) return false;
  if (!_isDriftElement(type.element)) return false;
  return <InterfaceType>[
    type,
    ...type.element.allSupertypes,
  ].any((InterfaceType t) => _driftTableInterfaces.contains(t.element.name));
}

const Set<String> _driftTableInterfaces = <String>{
  'Table',
  'TableInfo',
  'ResultSetImplementation',
  'HasResultSet',
};

/// [type] 是元素类型为 drift 只读结果集接口（`ResultSetImplementation` / `HasResultSet`，
/// 不是 `TableInfo` / `Table`）的集合：drift 的写入口（`into` / `update` / `delete` /
/// `batch.*`）只收 `TableInfo`，装在这种集合里的表只能拿来读（`tableUpdates`、
/// `readsFrom`、取表名）。
bool isReadOnlyResultSetCollection(DartType? type) {
  if (type is! InterfaceType || type.typeArguments.length != 1) return false;
  final DartType element = type.typeArguments.single;
  return element is InterfaceType &&
      _isDriftElement(element.element) &&
      _readOnlyResultSets.contains(element.element.name);
}

const Set<String> _readOnlyResultSets = <String>{
  'ResultSetImplementation',
  'HasResultSet',
};

bool _isDriftElement(Element element) =>
    element.library?.uri.toString().startsWith('package:drift/') ?? false;

/// [node] 交给了 drift 写入口当目标表：写入口的第一个位置实参，或写成员的接收者。
bool isDriftTableWriteTarget(Expression node) {
  AstNode child = node;
  AstNode? parent = node.parent;
  while (parent is ParenthesizedExpression) {
    child = parent;
    parent = parent.parent;
  }
  if (parent is MethodInvocation && identical(parent.target, child)) {
    return driftTableWriteCalls.contains(parent.methodName.name);
  }
  if (parent is ArgumentList) {
    final AstNode? call = parent.parent;
    return call is MethodInvocation &&
        driftTableWriteCalls.contains(call.methodName.name) &&
        parent.arguments.isNotEmpty &&
        identical(parent.arguments.first, child);
  }
  return false;
}

/// 没说是哪张表的 [node] 能不能在本单元里收窄成具体的表：它引用的 for-in 循环变量迭代
/// 的是集合字面量（`for (final TableInfo t in <TableInfo>[a, b])`），或 `final` 局部
/// 变量的初始化式直接是具体表。收窄得出时返回那组表达式（其中的内核表对象由集合字面量 /
/// 初始化式自己按写入算过），收窄不出返回 null。
List<Expression>? narrowedTableCandidates(Expression node) {
  final Expression e = node.unParenthesized;
  if (e is! SimpleIdentifier) return null;
  final Element? element = e.element;
  if (element is! LocalVariableElement) return null;
  final AstNode root = e.root;
  if (root is! CompilationUnit) return null;
  final _TableSource finder = _TableSource(element);
  root.accept(finder);
  final Expression? source = finder.source;
  if (source == null) return null;
  final Expression s = source.unParenthesized;
  if (finder.isLoop) {
    final List<CollectionElement> elements = switch (s) {
      ListLiteral(:final NodeList<CollectionElement> elements) => elements,
      SetOrMapLiteral(:final NodeList<CollectionElement> elements) => elements,
      _ => const <CollectionElement>[],
    };
    if (s is! TypedLiteral) return null;
    final List<Expression> out = <Expression>[];
    for (final CollectionElement c in elements) {
      if (c is! Expression || isUnnamedDriftTable(c.staticType)) return null;
      out.add(c);
    }
    return out;
  }
  return isUnnamedDriftTable(s.staticType) ? null : <Expression>[s];
}

class _TableSource extends CodeVisitor {
  _TableSource(this.variable);

  final LocalVariableElement variable;
  Expression? source;
  bool isLoop = false;

  @override
  void visitForEachPartsWithDeclaration(ForEachPartsWithDeclaration node) {
    if (node.loopVariable.declaredFragment?.element == variable) {
      source = node.iterable;
      isLoop = true;
    }
    super.visitForEachPartsWithDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (init != null &&
        node.isFinal &&
        node.declaredFragment?.element == variable) {
      source = init;
    }
    super.visitVariableDeclaration(node);
  }
}

/// [node] 是一次动态调用 / 取值（接收者静态类型是 `dynamic`），成员名与导入闭包里某个带
/// `@writesSyncKernelTable` 的成员同名（[markedMemberNamesVisibleFrom]，只在真遇到动态
/// 调用时才算）时返回该名字。动态调用拿不到被调声明，只能按「可能调到写内核表的成员」算。
String? dynamicCallToMarkedName(AstNode node) {
  final (Expression? target, String? name) = switch (node) {
    MethodInvocation(
      :final Expression? target,
      :final SimpleIdentifier methodName,
    ) =>
      (target, methodName.name),
    PropertyAccess(
      :final Expression? target,
      :final SimpleIdentifier propertyName,
    ) =>
      (target, propertyName.name),
    PrefixedIdentifier(
      :final SimpleIdentifier prefix,
      :final SimpleIdentifier identifier,
    ) =>
      (prefix, identifier.name),
    _ => (null, null),
  };
  if (target == null || name == null) return null;
  if (target.staticType is! DynamicType) return null;
  final AstNode root = node.root;
  if (root is! CompilationUnit) return null;
  return markedMemberNamesVisibleFrom(root).contains(name) ? name : null;
}

/// [unit] 自己与它（经 fushi 各包）导入闭包里 [isMarkedScopeElement] 各库中带
/// `@writesSyncKernelTable` 的类成员名（方法、getter、setter）。动态调用按它判
/// （[dynamicCallToMarkedName]）。
Set<String> markedMemberNamesVisibleFrom(CompilationUnit unit) {
  final LibraryElement? library = unit.declaredFragment?.element;
  if (library == null) return const <String>{};
  final Set<String>? cached = _markedNames[library];
  if (cached != null) return cached;
  final Set<String> names = <String>{};
  final Set<LibraryElement> seen = <LibraryElement>{library};
  final List<LibraryElement> queue = <LibraryElement>[library];
  while (queue.isNotEmpty) {
    final LibraryElement l = queue.removeLast();
    for (final ClassElement c in l.classes) {
      _collectMarked(c, names);
    }
    for (final MixinElement m in l.mixins) {
      _collectMarked(m, names);
    }
    for (final LibraryFragment f in l.fragments) {
      for (final LibraryElement i in f.importedLibraries) {
        if (isMarkedScopeElement(i) && seen.add(i)) queue.add(i);
      }
    }
    for (final LibraryElement e in l.exportedLibraries) {
      if (isMarkedScopeElement(e) && seen.add(e)) queue.add(e);
    }
  }
  return _markedNames[library] = names;
}

final Expando<Set<String>> _markedNames = Expando<Set<String>>();

void _collectMarked(InterfaceElement c, Set<String> names) {
  for (final ExecutableElement m in <ExecutableElement>[
    ...c.methods,
    ...c.getters,
    ...c.setters,
  ]) {
    final String? name = m.name;
    if (name != null && marksKernelWrite(m)) names.add(name);
  }
}

/// 字符串表达式里插值 / 拼接引用到的标识符。
class _LoopVariables extends CodeVisitor {
  final List<SimpleIdentifier> identifiers = <SimpleIdentifier>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    identifiers.add(node);
    super.visitSimpleIdentifier(node);
  }
}
