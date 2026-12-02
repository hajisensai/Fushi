/// 路径判别原语扫描：纯 Dart（只 import analyzer 的 AST），守卫与临时变异脚本共用。
///
/// 给 `test/reader/epub_path_resolution_guard_test.dart` 用。那条守卫曾按「哪些值是根」
/// 沿数据流认路径前缀比较，连续多轮被新写法绕过（startsWith / `indexOf == 0` / 取反 /
/// `.path` / 形参 / 闭包 / tear-off…）：只要判据依赖「这个值从哪来」，就总有一种追不到
/// 的来路。这里改成**结构性**判据：不追值，只认会拿来做路径包含 / 前缀判别的**原语本身**，
/// 出现在哪个声明里就记到哪个声明上；守卫再按「文件 + 声明」查显式登记表。
///
/// 认的原语（不论接收者、实参从哪来）：
/// - 字符串前缀 / 定位 / 切分 / 替换：`startsWith`、`matchAsPrefix`、`indexOf`、
///   `lastIndexOf`、`split`、`replaceFirst`、`replaceAll`——调用与 tear-off
///   （`cs.any(root.startsWith)`）都算；只有首个实参是**惰性**时豁免（[_isInertArgument]）：
///   不含插值的相对字面量（`'data:'`、`'image/'`）、整数、纯分隔符（`'/'`，判的是「是不是
///   绝对路径」）、字面量模式的 `RegExp`。惰性字面量里写不进运行期的根，判不了「在不在
///   某个目录下」；以 `/`、`\`、盘符起头的硬编码绝对路径（`'/data/books/'`、`'/epub/'`）
///   不豁免。
/// - `contains`：`Iterable` / `Set` / `Map` 也有同名方法，未解析语法树看不出接收者类型，
///   所以只在首实参**按语法就是字符串**时才算（[_isStringExpression]：字符串字面量、插值、
///   相邻拼接、带字符串操作数的 `+` 拼接），同样走 [_isInertArgument] 豁免——
///   `c.contains('$root/')` 命中，`set.contains(x)`、`c.contains('/')` 不命中。
/// - 路径包含：`isWithin`、`relative`（path 包与任意 `Context`），调用与 tear-off。
/// - 变长前缀截取：`substring(0, <非整数字面量>)`（`c.substring(0, r.length) == r`）。
/// - `..` 段：字符串字面量（含相邻拼接 `'.' '.'`、插值串）里以分隔符 / 插值 / 串首尾
///   为界的 `..` 段（`'..'`、`'../'`、`'..${p.separator}'`、`'${sep}..'`）——`split` 后比
///   `'..'`、相对化后查前导 `..`、拒 `..` 段的 key 归一，查的都是「越没越界」。
/// - 动态正则：`RegExp(<非字面量模式>)`（`RegExp('^${RegExp.escape(root)}')`），以及
///   字面量模式锚在绝对路径上的（`RegExp(r'^/epub/')`、`r'^\/data\/'`、`r'^(?:/data/)'`，
///   见 [isAnchoredAbsolutePattern]）；`RegExp(…)`、`new RegExp(…)`、`RegExp.new(…)`
///   同一判据。
///
/// 已知边界（写明，不是漏网）：`contains` 的首实参是裸标识符 / 调用结果
/// （`c.contains(root)`）时不算——要分清 `String.contains` 与集合的 `contains` 得做带类型
/// 解析（`AnalysisContextCollection`），守卫扫整个 `fushi/lib` 与 `packages/*/lib`，整库
/// 解析一遍要几分钟，不适合放进每次都跑的守卫；同一判定换成 `startsWith` / `indexOf` /
/// `split` / `replaceFirst` 写都会命中。`split` 出段列表后按列表逐段比前缀、不经上述原语
/// 时也不算（要比的 `..` 段仍会命中）。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// 一处路径判别原语：所在声明（登记表的键）、原语名、源码形状与语法节点。
final class PathDiscrimination {
  PathDiscrimination(this.declaration, this.op, this.node)
    : shape = _shapeOf(op, node);

  /// 所在的最内层**具名成员**：顶层函数 / 变量（`foldEpubImageKey`）、类型成员
  /// （`EpubExtractRoot.resolve`、构造函数 `MangaStorage.new`），局部函数与闭包记到
  /// 外层成员上。
  final String declaration;

  /// 原语名：`startsWith` / `matchAsPrefix` / `indexOf` / `lastIndexOf` / `split` /
  /// `replaceFirst` / `replaceAll` / `contains` / `isWithin` / `relative` / `substring` /
  /// `..` / `RegExp`。
  final String op;

  /// 这一处的源码形状（登记表按它逐处对账）：调用记「原语 + 判别用的实参源码」
  /// （`startsWith('/epub/')`、`substring(0, n)`、`RegExp(pattern)`），tear-off 记引用
  /// 本身（`root.startsWith`），`..` 段记字面量源码；连续空白折成一个空格。
  final String shape;

  final AstNode node;

  @override
  String toString() => '$declaration: $op `$shape` @ `${node.toSource()}`';
}

String _shapeOf(String op, AstNode node) {
  final String raw = switch (node) {
    MethodInvocation(:final ArgumentList argumentList) when op == 'substring' =>
      'substring(0, ${_positional(argumentList)[1].toSource()})',
    MethodInvocation(:final ArgumentList argumentList) =>
      '$op(${_positional(argumentList).firstOrNull?.toSource() ?? ''})',
    InstanceCreationExpression(:final ArgumentList argumentList) =>
      'RegExp(${_positional(argumentList).firstOrNull?.toSource() ?? ''})',
    SimpleIdentifier(:final AstNode? parent)
        when parent is PrefixedIdentifier || parent is PropertyAccess =>
      parent!.toSource(),
    _ => node.toSource(),
  };
  return raw.replaceAll(_whitespace, ' ');
}

final RegExp _whitespace = RegExp(r'\s+');

/// 字符串前缀 / 定位 / 替换原语：不论实参形状都算（惰性实参除外）。
const Set<String> prefixOps = <String>{
  'startsWith',
  'matchAsPrefix',
  'indexOf',
  'lastIndexOf',
  'replaceFirst',
  'replaceAll',
};

/// 只在首实参按语法就是字符串时才算的原语：接收者不一定是字符串（`Set.contains`、
/// path 包的 `p.split(path)`），实参是裸标识符时未解析语法树分不清。
const Set<String> stringArgumentOps = <String>{'contains', 'split'};

/// 路径包含原语。
const Set<String> containmentOps = <String>{'isWithin', 'relative'};

/// [source]（Dart 源码）里的全部路径判别原语，按出现顺序。注释与 import / export /
/// part 指令里的不算。
List<PathDiscrimination> pathDiscriminations(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _Scan scan = _Scan(_declaredNames(unit));
  for (final CompilationUnitMember member in unit.declarations) {
    member.accept(scan);
  }
  return <PathDiscrimination>[...scan.hits, ...dotDotLiterals(unit)]..sort(
    (PathDiscrimination a, PathDiscrimination b) =>
        a.node.offset.compareTo(b.node.offset),
  );
}

final class _Scan extends RecursiveAstVisitor<void> {
  _Scan(this.declaredNames);

  /// 本文件声明过的变量 / 形参名：不带接收者的同名标识符是它们，不是 tear-off。
  final Set<String> declaredNames;

  final List<PathDiscrimination> hits = <PathDiscrimination>[];

  void _hit(AstNode node, String op) =>
      hits.add(PathDiscrimination(declarationOf(node), op, node));

  /// 文档注释里的 `[startsWith]` 引用不是代码。
  @override
  void visitComment(Comment node) {}

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    final List<Expression> positional = _positional(node.argumentList);
    if (prefixOps.contains(name)) {
      if (positional.isEmpty || !_isInertArgument(positional.first)) {
        _hit(node, name);
      }
    } else if (stringArgumentOps.contains(name)) {
      if (positional.isNotEmpty &&
          _isStringExpression(positional.first) &&
          !_isInertArgument(positional.first)) {
        _hit(node, name);
      }
    } else if (containmentOps.contains(name)) {
      _hit(node, name);
    } else if (name == 'substring' &&
        positional.length >= 2 &&
        _isIntLiteral(positional[0], 0) &&
        positional[1] is! IntegerLiteral &&
        !_isSuffixStrip(node, positional[1])) {
      _hit(node, name);
    } else if (_isRegExpCall(node) && !_isInertPattern(positional)) {
      _hit(node, 'RegExp');
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (node.constructorName.type.name.lexeme == 'RegExp' &&
        !_isInertPattern(_positional(node.argumentList))) {
      _hit(node, 'RegExp');
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final String name = node.name;
    if ((prefixOps.contains(name) || containmentOps.contains(name)) &&
        _isTearOff(node)) {
      _hit(node, name);
    }
    super.visitSimpleIdentifier(node);
  }

  /// [node] 是不经调用、拿去当值用的原语引用：`root.startsWith`、`p.isWithin`、
  /// `x?.startsWith`、本文件没有同名变量 / 形参时的裸 `isWithin`。调用的方法名、
  /// 命名实参标签、声明处与本文件同名变量的引用都不算。
  bool _isTearOff(SimpleIdentifier node) {
    if (node.inDeclarationContext()) return false;
    final AstNode? parent = node.parent;
    if (parent is MethodInvocation && identical(parent.methodName, node)) {
      return false;
    }
    if (parent is Label) return false;
    if (parent is PrefixedIdentifier) {
      return identical(parent.identifier, node) && !_isInvoked(parent);
    }
    if (parent is PropertyAccess) {
      return identical(parent.propertyName, node) && !_isInvoked(parent);
    }
    if (parent is ConstructorName ||
        parent is NamedType ||
        parent is FieldFormalParameter) {
      return false;
    }
    return !declaredNames.contains(node.name) && !_isInvoked(node);
  }
}

/// [node] 被直接调用（`(x.f)(…)`、`f(…)` 的函数位置）。
bool _isInvoked(Expression node) {
  final AstNode? parent = node.parent;
  return parent is FunctionExpressionInvocation &&
      identical(parent.function, node);
}

List<Expression> _positional(ArgumentList args) =>
    args.arguments.whereType<Expression>().toList();

/// `x.substring(0, x.length - k)`：截掉接收者**自己**的尾部（去后缀 / 去尾分隔符），
/// 长度由接收者自己定，拿不来比别的串的前缀。
bool _isSuffixStrip(MethodInvocation call, Expression end) {
  final Expression? receiver = call.realTarget;
  if (receiver == null) return false;
  final Expression e = end.unParenthesized;
  if (e is! BinaryExpression || e.operator.lexeme != '-') return false;
  final Expression left = e.leftOperand.unParenthesized;
  final (Expression? owner, String? property) = switch (left) {
    PropertyAccess() => (left.realTarget, left.propertyName.name),
    PrefixedIdentifier() => (left.prefix, left.identifier.name),
    _ => (null, null),
  };
  return property == 'length' &&
      owner != null &&
      owner.toSource() == receiver.toSource();
}

bool _isIntLiteral(Expression e, int value) =>
    e is IntegerLiteral && e.value == value;

/// 判不了「在不在某个根下」的惰性实参：不含插值的相对字面量、纯分隔符、整数、
/// 字面量模式的 `RegExp`。
bool _isInertArgument(Expression e) {
  final Expression x = e.unParenthesized;
  if (x is IntegerLiteral) return true;
  // 字节签名（`bytes.startsWith(<int>[0xFF, 0xD8])`）：整数字面量列表。
  if (x is ListLiteral &&
      x.elements.every((CollectionElement e) => e is IntegerLiteral)) {
    return true;
  }
  final String? text = _plainString(x);
  if (text != null) {
    return _isPureSeparator(text) ||
        (!_isAbsolute(text) && !_dotDotSegment.hasMatch(text));
  }
  if (x is InstanceCreationExpression &&
      x.constructorName.type.name.lexeme == 'RegExp') {
    return _isInertPattern(_positional(x.argumentList));
  }
  if (x is MethodInvocation && _isRegExpCall(x)) {
    return _isInertPattern(_positional(x.argumentList));
  }
  return false;
}

/// [e] 按语法就是字符串：字符串字面量（含插值、相邻拼接），或任一操作数是这类表达式
/// 的 `+` 拼接。
bool _isStringExpression(Expression e) {
  final Expression x = e.unParenthesized;
  if (x is StringLiteral) return true;
  return x is BinaryExpression &&
      x.operator.lexeme == '+' &&
      (_isStringExpression(x.leftOperand) ||
          _isStringExpression(x.rightOperand));
}

/// [call] 是 `RegExp(…)` 或 `RegExp.new(…)`（未解析语法树把不带 `new` 的构造调用当成
/// 方法调用）。
bool _isRegExpCall(MethodInvocation call) {
  final Expression? target = call.realTarget;
  return switch (call.methodName.name) {
    'RegExp' => target == null,
    'new' => target is SimpleIdentifier && target.name == 'RegExp',
    _ => false,
  };
}

/// `RegExp(…)` 的模式是字面量、且不锚在绝对路径上。
bool _isInertPattern(List<Expression> positional) {
  if (positional.isEmpty) return false;
  final String? text = _plainString(positional.first.unParenthesized);
  return text != null && !isAnchoredAbsolutePattern(text);
}

/// 正则字面量 [pattern] 锚在绝对路径上：`^` 之后剥掉开头的分组（`(`、`(?:`、
/// `(?<名>`）、把转义斜杠 `\/` 还原成 `/`，再以 `/`、`\\`、盘符（字母或 `[A-Za-z]`）
/// 加 `:` 起头。
bool isAnchoredAbsolutePattern(String pattern) {
  if (!pattern.startsWith('^')) return false;
  String rest = pattern.substring(1);
  for (
    Match? open = _groupOpen.matchAsPrefix(rest);
    open != null;
    open = _groupOpen.matchAsPrefix(rest)
  ) {
    rest = rest.substring(open.end);
  }
  return _absoluteHead.hasMatch(rest.replaceAll(r'\/', '/'));
}

final RegExp _groupOpen = RegExp(r'\((?:\?:|\?<[A-Za-z_]\w*>)?');
final RegExp _absoluteHead = RegExp(r'^(?:/|\\\\|\[A-Za-z\]:|[A-Za-z]:)');

/// 不含插值的字符串字面量（含相邻拼接）的值；别的表达式返回 null。
String? _plainString(Expression e) {
  if (e is SimpleStringLiteral) return e.value;
  if (e is AdjacentStrings) {
    final StringBuffer out = StringBuffer();
    for (final StringLiteral s in e.strings) {
      if (s is! SimpleStringLiteral) return null;
      out.write(s.value);
    }
    return out.toString();
  }
  return null;
}

bool _isPureSeparator(String text) =>
    text.isNotEmpty && RegExp(r'^[/\\]+$').hasMatch(text);

bool _isAbsolute(String text) =>
    text.startsWith('/') ||
    text.startsWith(r'\') ||
    RegExp(r'^[A-Za-z]:').hasMatch(text);

/// 插值在 [_flatten] 结果里的占位（当段边界）。
const String _hole = '\u0000';

/// 字符串字面量的值：插值换成 [_hole]，相邻拼接连起来。
String _flatten(StringLiteral node) => switch (node) {
  SimpleStringLiteral(:final String value) => value,
  StringInterpolation(:final NodeList<InterpolationElement> elements) =>
    elements
        .map(
          (InterpolationElement e) =>
              e is InterpolationString ? e.value : _hole,
        )
        .join(),
  AdjacentStrings(:final NodeList<StringLiteral> strings) =>
    strings.map(_flatten).join(),
  _ => '',
};

/// 以分隔符 / 插值 / 串首尾为界的 `..` 段。
final RegExp _dotDotSegment = RegExp(
  '(?:^|[/\\\\$_hole])\\.\\.(?:\$|[/\\\\$_hole])',
);

/// 字符串字面量里的 `..` 段（见库文档）。相邻拼接整体判一次，组成它的各段不再单独判。
final class _DotDotScan extends RecursiveAstVisitor<void> {
  _DotDotScan(this.hits);

  final List<PathDiscrimination> hits;

  void _check(StringLiteral node) {
    if (_dotDotSegment.hasMatch(_flatten(node))) {
      hits.add(PathDiscrimination(declarationOf(node), '..', node));
    }
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    if (node.parent is! AdjacentStrings) _check(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    if (node.parent is! AdjacentStrings) _check(node);
    super.visitStringInterpolation(node);
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    _check(node);
    super.visitAdjacentStrings(node);
  }
}

/// [source] 里的 `..` 段字面量（[pathDiscriminations] 的一部分，单独可测）。
List<PathDiscrimination> dotDotLiterals(CompilationUnit unit) {
  final List<PathDiscrimination> hits = <PathDiscrimination>[];
  final _DotDotScan scan = _DotDotScan(hits);
  for (final CompilationUnitMember member in unit.declarations) {
    member.accept(scan);
  }
  return hits;
}

/// 本文件里声明过的变量 / 形参名。
Set<String> _declaredNames(CompilationUnit unit) {
  final _NameCollector c = _NameCollector();
  unit.accept(c);
  return c.names;
}

final class _NameCollector extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    names.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitRegularFormalParameter(RegularFormalParameter node) {
    final String? n = node.name?.lexeme;
    if (n != null) names.add(n);
    super.visitRegularFormalParameter(node);
  }

  @override
  void visitFieldFormalParameter(FieldFormalParameter node) {
    names.add(node.name.lexeme);
    super.visitFieldFormalParameter(node);
  }

  @override
  void visitSuperFormalParameter(SuperFormalParameter node) {
    names.add(node.name.lexeme);
    super.visitSuperFormalParameter(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    names.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    names.add(node.name.lexeme);
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // 局部函数名：`bool isWithin(…) {…}` 之后的裸 `isWithin` 是它。
    if (node.parent is FunctionDeclarationStatement) {
      names.add(node.name.lexeme);
    }
    super.visitFunctionDeclaration(node);
  }
}

/// [node] 所在的最内层具名成员（见 [PathDiscrimination.declaration]）。
String declarationOf(AstNode node) {
  String? member;
  for (AstNode? n = node; n != null; n = n.parent) {
    switch (n) {
      case MethodDeclaration():
        member ??= n.name.lexeme;
      case ConstructorDeclaration():
        member ??= n.name?.lexeme ?? 'new';
      case FieldDeclaration():
        member ??= n.fields.variables.map((v) => v.name.lexeme).join(',');
      case TopLevelVariableDeclaration():
        return n.variables.variables.map((v) => v.name.lexeme).join(',');
      case FunctionDeclaration() when n.parent is CompilationUnit:
        return n.name.lexeme;
      case EnumConstantDeclaration():
        member ??= n.name.lexeme;
      case ClassDeclaration():
        return '${n.namePart.typeName.lexeme}.${member ?? '<body>'}';
      case MixinDeclaration():
        return '${n.name.lexeme}.${member ?? '<body>'}';
      case EnumDeclaration():
        return '${n.namePart.typeName.lexeme}.${member ?? '<body>'}';
      case ExtensionTypeDeclaration():
        return '${n.namePart.typeName.lexeme}.${member ?? '<body>'}';
      case ExtensionDeclaration():
        return '${n.name?.lexeme ?? '<extension>'}.${member ?? '<body>'}';
      default:
        break;
    }
  }
  return member ?? '<unit>';
}

/// 变异自测用：把语句 [statement] 插到 [source] 里名为 [member] 的方法 / 函数的块体
/// 开头（`{` 之后）。找不到带块体的同名成员时抛 [StateError]。
String insertIntoMember(String source, String member, String statement) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _MemberBody finder = _MemberBody(member);
  unit.accept(finder);
  final BlockFunctionBody? body = finder.body;
  if (body == null) throw StateError('no block-bodied member `$member`');
  final int at = body.block.leftBracket.end;
  return '${source.substring(0, at)}\n$statement\n${source.substring(at)}';
}

final class _MemberBody extends RecursiveAstVisitor<void> {
  _MemberBody(this.name);

  final String name;
  BlockFunctionBody? body;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final FunctionBody b = node.body;
    if (node.name.lexeme == name && b is BlockFunctionBody) body ??= b;
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final FunctionBody b = node.functionExpression.body;
    if (node.name.lexeme == name && b is BlockFunctionBody) body ??= b;
    super.visitFunctionDeclaration(node);
  }
}
