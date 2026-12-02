/// 「拿正则从 Dart 源码原文里抠值」扫描（`regex_declaration_body_guard_test.dart` 的判据）。
///
/// 纯 Dart，不 import flutter_test，守卫与临时变异 / 盘点脚本共用同一份判据。
///
/// 判据认**用途**，不认 pattern 怎么写：一处 `<re>.firstMatch(s)` / `allMatches(s)` /
/// `matchAsPrefix(s)`，或 `s.replaceAllMapped(<re>, …)` / `replaceFirstMapped` /
/// `splitMapJoin`（回调拿到捕获组，正则在实参、文本在 target），
/// - `<re>` 的 pattern 里有捕获组——pattern 按数据流追到定义：字面量、插值、相邻字符串、
///   `+` 拼接、同文件变量 / 常量的初值、集合字面量的元素（for-in 逐个取）、形参（追到调用点
///   的实参）都算，`RegExp.escape(x)` 与追不到的片段按「不含组」处理；拿字符串当 Pattern
///   的没有组；整个 `<re>` 追不到 pattern 的（外部导入的正则对象）按「有组」处理；
/// - 被匹配的文本 `s` 是 **Dart 源码**——同样按数据流追来源（变量初值、赋值（含
///   `this.x = …`）、形参到调用点、for-in 的迭代对象与循环体里的过滤条件、模式解构
///   （record for-in、`final (a, b) = …`、`if (x case …)`、`switch` 分支）的被解构值、
///   类字段经构造器（`this.x` 形参绑到本文件构造调用点的实参、初始化列表），同文件函数体，
///   进函数时形参绑定到本调用点的实参，不串到别的调用点）：来源里有 `.dart` 路径字面量即是；
///   只有别的文件扩展名（`.css` / `.cpp` / `.rs` / `.pbxproj` …，正则里转义过的 `\.css`
///   不算路径）即不是；来源里读了文件、调了外部函数（含外部类型 / 对象的方法，实参里的
///   路径照记）、或是本文件追不到调用方的入口形参 / 构造器字段，却看不出扩展名的，保守
///   算是；纯内存字符串（字面量、外部导入的常量）不是。
///
/// 不带捕获组的整段匹配（`group(0)` / `stringMatch`）与存在性断言（`hasMatch`）不在判据内
/// （守卫文件头写明口径，BUG-5766 跟踪）。
///
/// 结果分两档：[RegexCapture.valueCapture] 为真的是「抠声明 / 实参的值」（锚点
/// `=` / `=>` / `{` / `label:` 后紧跟捕获组，见 [capturesValue]），守卫要求清零；其余捕获
/// 也是同一类（拿原文的正则结果断言，注释掉的诱饵照样命中），存量按文件冻结在账本里，
/// 只减不增。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// 一处「对 Dart 源码原文做正则捕获」。
typedef RegexCapture = ({int line, List<String> patterns, bool valueCapture});

/// [source]（一份测试文件）里对 Dart 源码原文做正则捕获的调用，源码顺序。
List<RegexCapture> dartSourceRegexCaptures(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _Flow flow = _Flow(unit);
  final List<RegexCapture> out = <RegexCapture>[];
  for (final MethodInvocation m in _all<MethodInvocation>(unit)) {
    if (m.target == null || m.argumentList.arguments.isEmpty) continue;
    final Expression first = m.argumentList.arguments.first.argumentExpression;
    // `<re>.firstMatch(<text>)` 一类：正则是 target；`<text>.replaceAllMapped(<re>, …)`
    // 一类：正则是第 1 个实参、文本是 target。
    final (
      Expression re,
      Expression subject,
    ) = _matchCalls.contains(m.methodName.name)
        ? (m.target!, first)
        : _mappedMatchCalls.contains(m.methodName.name)
        ? (first, m.target!)
        : (m.target!, m.target!);
    if (identical(re, subject)) continue;
    // 正则与文本都可能是所在函数的形参：逐个调用点绑定实参分别判，不把 A 处的正则
    // 与 B 处的文本拼在一起。
    final Set<String> patterns = <String>{};
    bool hit = false;
    bool value = false;
    for (final Map<AstNode, ArgumentList> bound in flow.callSiteBindings(m)) {
      final List<String>? ps = flow.patternsOf(re, bound);
      if (ps != null && !ps.any(hasCaptureGroup)) continue;
      if (!flow.isDartSource(subject, bound)) continue;
      hit = true;
      patterns.addAll(ps ?? const <String>[]);
      value = value || (ps ?? const <String>[]).any(capturesValue);
    }
    if (!hit) continue;
    out.add((
      line: unit.lineInfo.getLocation(m.offset).lineNumber,
      patterns: patterns.toList(),
      valueCapture: value,
    ));
  }
  return out;
}

/// `<re>.<call>(<text>)`：正则在 target，文本是第 1 个实参。
const Set<String> _matchCalls = <String>{
  'firstMatch',
  'allMatches',
  'matchAsPrefix',
};

/// `<text>.<call>(<re>, (m) => …)`：回调拿到每个匹配（含捕获组），正则是第 1 个实参、
/// 文本是 target。
const Set<String> _mappedMatchCalls = <String>{
  'replaceAllMapped',
  'replaceFirstMapped',
  'splitMapJoin',
};

class _All<T extends AstNode> extends GeneralizingAstVisitor<void> {
  final List<T> found = <T>[];

  @override
  void visitNode(AstNode node) {
    if (node is T) found.add(node);
    super.visitNode(node);
  }
}

List<T> _all<T extends AstNode>(AstNode scope) {
  final _All<T> v = _All<T>();
  scope.accept(v);
  return v.found;
}

/// `.dart` 路径（正则原文里转义过的 `\.dart` 不算）。
final RegExp _dartPath = RegExp(r'(?<!\\)\.dart\b');
final RegExp _otherPath = RegExp(
  r'(?<!\\)\.(?:css|s[ac]ss|js|mjs|cjs|ts|html?|h|hpp|hh|cc|cpp|cxx|c|mm|m|rs|kt|kts|'
  r'java|swift|pbxproj|xcconfig|plist|lock|podspec|gradle|yaml|yml|json|md|txt|'
  r'cmake|xml|toml|gitmodules|ps1|sh|py|arb|ini|entitlements|props|vcxproj|svg|'
  r'rc|def|manifest|iss|nsi|desktop|proto|sql|glsl|frag|vert|wgsl|metal|cs|go|'
  r'rb|bat|cmd|csv|tsv|log)\b|Podfile|CMakeLists|Makefile|Dockerfile|'
  r'\.gitattributes|\.gitignore',
);

/// 读文件 / 列文件的调用：来源里出现它们，说明文本出自磁盘。
const Set<String> _reads = <String>{
  'readAsStringSync',
  'readAsString',
  'readAsLinesSync',
  'readAsLines',
  'readAsBytesSync',
  'readAsBytes',
  'listSync',
  'list',
};

/// [_Flow.isDartSource] 的追踪状态。
class _Origin {
  final Set<String> paths = <String>{};
  final Set<(AstNode, int, bool)> seen = <(AstNode, int, bool)>{};

  /// 文本出自读文件，或是本文件追不到调用方的形参（看不出扩展名时保守算 Dart）。
  bool opaque = false;
}

/// 同文件数据流：按名字解析标识符的定义，进同文件函数时把形参绑到本调用点的实参。
class _Flow {
  _Flow(this.unit);

  final CompilationUnit unit;
  late final List<FunctionDeclaration> _functions = _all<FunctionDeclaration>(
    unit,
  );
  late final List<MethodDeclaration> _methods = _all<MethodDeclaration>(unit);
  late final List<MethodInvocation> _calls = _all<MethodInvocation>(unit);

  /// [name] 在 [at] 处的定义来源，按词法作用域从里往外找最近的声明：块里排在前面的
  /// 局部变量、`for` 的循环变量（for-in 取迭代对象与循环体里 `if` 条件中的
  /// `endsWith(...)` 扩展名过滤）、形参、字段、顶层变量；取它的初值，再加上该作用域里对它的 `=` 赋值右侧。形参追到调用点实参
  /// （[bound] 里的函数是从某个调用点走进来的，形参只取那个调用点的实参，不串到别的
  /// 调用点）。
  List<AstNode> _definitions(
    String name,
    AstNode at, [
    Map<AstNode, ArgumentList> bound = const <AstNode, ArgumentList>{},
  ]) {
    AstNode child = at;
    for (AstNode? p = at.parent; p != null; child = p, p = p.parent) {
      final List<AstNode>? found = _declaredIn(p, child, name, bound);
      if (found == null) continue;
      return <AstNode>[
        ...found,
        for (final AssignmentExpression a in _all<AssignmentExpression>(p))
          if (a.operator.lexeme == '=' && _assigns(a.leftHandSide, name))
            a.rightHandSide,
      ];
    }
    return const <AstNode>[];
  }

  /// `name = …` 或 `this.name = …` 的左侧。
  static bool _assigns(Expression lhs, String name) =>
      lhs is SimpleIdentifier && lhs.name == name ||
      lhs is PropertyAccess &&
          lhs.target is ThisExpression &&
          lhs.propertyName.name == name;

  /// 模式 [pattern] 里声明了变量 [name]（`final (String p, String src)`、`case Foo(:final x)`）。
  static bool _declaresIn(AstNode? pattern, String name) =>
      pattern != null &&
      _all<DeclaredVariablePattern>(
        pattern,
      ).any((DeclaredVariablePattern v) => v.name.lexeme == name);

  /// 类 [cls] 的字段 [name] 经构造器得到的来源：初始化列表里的 `name = …`；`this.name`
  /// 形参绑到本文件构造调用点的实参（调用点没传取默认值）。本文件里一个调用点都没有的
  /// （调用方在别的文件）留下形参本身，按「来源未知」算。构造器体 / 方法里的
  /// `this.name = …` 由 [_definitions] 的赋值扫描收。
  List<AstNode> _constructorSources(AstNode cls, String name) {
    final List<AstNode> out = <AstNode>[];
    for (final ConstructorDeclaration c in _all<ConstructorDeclaration>(cls)) {
      for (final ConstructorInitializer i in c.initializers) {
        if (i is ConstructorFieldInitializer && i.fieldName.name == name) {
          out.add(i.expression);
        }
      }
      final NodeList<FormalParameter> ps = c.parameters.parameters;
      for (int i = 0; i < ps.length; i++) {
        final FormalParameter fp = ps[i];
        if (fp is! FieldFormalParameter || fp.name.lexeme != name) continue;
        out.addAll(_constructorArguments(c, i, fp));
      }
    }
    return out;
  }

  /// 构造器 [c] 第 [i] 个形参 [fp] 在本文件全部构造调用点的实参（`C(x)`、`new C(x)`、
  /// `const C(x)`、`C.named(x)`）；调用点没传的取默认值；一个调用点都没有的留下形参本身
  /// （来源未知）。
  List<AstNode> _constructorArguments(
    ConstructorDeclaration c,
    int i,
    FormalParameter fp,
  ) {
    final String? cls =
        c.typeName?.name ??
        switch (c.parent?.parent) {
          ClassDeclaration(:final ClassNamePart namePart) =>
            namePart.typeName.lexeme,
          _ => null,
        };
    if (cls == null) return <AstNode>[fp];
    final String? ctor = c.name?.lexeme;
    final List<ArgumentList> sites = <ArgumentList>[
      for (final InstanceCreationExpression e
          in _all<InstanceCreationExpression>(unit))
        if (e.constructorName.type.name.lexeme == cls &&
            e.constructorName.name?.name == ctor)
          e.argumentList,
      for (final MethodInvocation m in _calls)
        if (ctor == null
            ? m.target == null && m.methodName.name == cls
            : m.methodName.name == ctor &&
                  m.target is SimpleIdentifier &&
                  (m.target! as SimpleIdentifier).name == cls)
          m.argumentList,
    ];
    if (sites.isEmpty) return <AstNode>[fp];
    final Expression? fallback = fp.defaultClause?.value;
    return <AstNode>[
      for (final ArgumentList a in sites) ?(_argumentAt(a, i, fp) ?? fallback),
    ];
  }

  /// [scope] 这一层声明了 [name] 时返回它的定义来源（没有初值的为空表），没声明返回
  /// null。[child] 是 [scope] 里包着引用点的那个直接子节点。
  List<AstNode>? _declaredIn(
    AstNode scope,
    AstNode child,
    String name,
    Map<AstNode, ArgumentList> bound,
  ) {
    List<AstNode>? found;
    void variable(VariableDeclaration v) {
      if (v.name.lexeme != name) return;
      found = <AstNode>[?v.initializer];
    }

    void loop(ForLoopParts parts, AstNode body) {
      if (parts is ForPartsWithDeclarations) {
        parts.variables.variables.forEach(variable);
      }
      if (parts is ForPartsWithPattern &&
          _declaresIn(parts.variables.pattern, name)) {
        found = <AstNode>[parts.variables.expression];
      }
      if (parts is ForEachPartsWithDeclaration &&
              parts.loopVariable.name.lexeme == name ||
          parts is ForEachPartsWithPattern &&
              _declaresIn(parts.pattern, name)) {
        found = <AstNode>[
          (parts as ForEachParts).iterable,
          for (final AstNode c in <AstNode>[
            for (final IfStatement s in _all<IfStatement>(body)) s.expression,
            for (final IfElement e in _all<IfElement>(body)) e.expression,
          ])
            for (final MethodInvocation m in _all<MethodInvocation>(c))
              if (m.methodName.name == 'endsWith') m,
        ];
      }
    }

    FormalParameterList? params;
    switch (scope) {
      case Block():
        for (final Statement s in scope.statements) {
          if (identical(s, child)) break;
          if (s is VariableDeclarationStatement) {
            s.variables.variables.forEach(variable);
          }
          if (s is PatternVariableDeclarationStatement &&
              _declaresIn(s.declaration.pattern, name)) {
            found = <AstNode>[s.declaration.expression];
          }
        }
      // `if (x case P)` / `switch (x) { case P: … }` 里模式声明的变量来自被匹配的那个
      // 表达式（只在 then 分支与 `when` 里可见）。
      case IfStatement(:final CaseClause caseClause)
          when (identical(child, scope.thenStatement) ||
                  identical(child, caseClause)) &&
              _declaresIn(caseClause.guardedPattern.pattern, name):
        found = <AstNode>[scope.expression];
      case IfElement(:final CaseClause caseClause)
          when (identical(child, scope.thenElement) ||
                  identical(child, caseClause)) &&
              _declaresIn(caseClause.guardedPattern.pattern, name):
        found = <AstNode>[scope.expression];
      case SwitchPatternCase(:final SwitchStatement parent)
          when _declaresIn(scope.guardedPattern.pattern, name):
        found = <AstNode>[parent.expression];
      case SwitchExpressionCase(:final SwitchExpression parent)
          when _declaresIn(scope.guardedPattern.pattern, name):
        found = <AstNode>[parent.expression];
      case ForStatement():
        loop(scope.forLoopParts, scope.body);
      case ForElement():
        loop(scope.forLoopParts, scope.body);
      case FunctionExpression():
        params = scope.parameters;
      case MethodDeclaration():
        params = scope.parameters;
      case ConstructorDeclaration():
        params = scope.parameters;
      case ClassDeclaration() ||
          MixinDeclaration() ||
          EnumDeclaration() ||
          ExtensionDeclaration():
        for (final FieldDeclaration f in _all<FieldDeclaration>(scope)) {
          for (final VariableDeclaration v in f.fields.variables) {
            if (v.name.lexeme != name) continue;
            found = <AstNode>[
              ?v.initializer,
              ..._constructorSources(scope, name),
            ];
          }
        }
      case CompilationUnit():
        for (final CompilationUnitMember d in scope.declarations) {
          if (d is TopLevelVariableDeclaration) {
            d.variables.variables.forEach(variable);
          }
        }
    }
    for (int i = 0; i < (params?.parameters.length ?? 0); i++) {
      final FormalParameter fp = params!.parameters[i];
      if (fp.name?.lexeme != name) continue;
      final ArgumentList? call = bound[_functionOf(scope)];
      final Expression? given = call == null ? null : _argumentAt(call, i, fp);
      found = <AstNode>[
        if (call == null) ..._argumentsFor(scope, i, fp),
        ?given,
        // 调用点没传（或追不到调用点）时取默认值。
        if (given == null) ?fp.defaultClause?.value,
      ];
      // 顶层函数 / 静态方法在本文件里追不到实参（调用方在别的文件，如 helpers 里的
      // 扫描器）：留下形参本身，按「来源未知」算。闭包回调与实例方法（多是替身类覆写的
      // 接口方法，由产品代码喂数据）的形参不在此列。
      if (call == null &&
          found!.isEmpty &&
          _isLibraryEntry(_functionOf(scope))) {
        found = <AstNode>[fp];
      }
    }
    return found;
  }

  /// [node] 所在具名函数 / 方法在本文件的每个调用点各给一份形参绑定；没有调用点（或
  /// 不在具名函数里）只给一份空绑定。
  List<Map<AstNode, ArgumentList>> callSiteBindings(AstNode node) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is FunctionExpression && p.parent is! FunctionDeclaration) break;
      final String? name = switch (p) {
        FunctionDeclaration() => p.name.lexeme,
        MethodDeclaration() => p.name.lexeme,
        _ => null,
      };
      if (name == null) continue;
      final List<Map<AstNode, ArgumentList>> out = <Map<AstNode, ArgumentList>>[
        for (final MethodInvocation m in _calls)
          if (m.methodName.name == name)
            <AstNode, ArgumentList>{p: m.argumentList},
      ];
      return out.isEmpty ? <Map<AstNode, ArgumentList>>[const {}] : out;
    }
    return <Map<AstNode, ArgumentList>>[const {}];
  }

  bool _isLibraryEntry(AstNode f) =>
      f is FunctionDeclaration && f.parent is CompilationUnit ||
      f is MethodDeclaration && f.isStatic;

  /// 形参列表的属主：具名函数的 [FunctionExpression] 归到 [FunctionDeclaration]。
  AstNode _functionOf(AstNode p) {
    final AstNode? parent = p.parent;
    return p is FunctionExpression && parent is FunctionDeclaration
        ? parent
        : p;
  }

  /// 第 [i] 个形参 [fp] 在全部调用点的实参；闭包（`xs.map((x) => …)`）的形参来自 target。
  List<AstNode> _argumentsFor(AstNode fn, int i, FormalParameter fp) {
    if (fn is ConstructorDeclaration) return _constructorArguments(fn, i, fp);
    String? name;
    if (fn is MethodDeclaration) name = fn.name.lexeme;
    if (fn is FunctionExpression) {
      final AstNode? parent = fn.parent;
      if (parent is FunctionDeclaration) {
        name = parent.name.lexeme;
      } else if (parent is ArgumentList) {
        final AstNode? call = parent.parent;
        return <AstNode>[
          if (call is MethodInvocation && call.target != null) call.target!,
        ];
      }
    }
    if (name == null) return const <AstNode>[];
    return <AstNode>[
      for (final MethodInvocation m in _calls)
        if (m.methodName.name == name) ?_argumentAt(m.argumentList, i, fp),
    ];
  }

  Expression? _argumentAt(ArgumentList args, int i, FormalParameter fp) {
    if (fp.isNamed) {
      for (final Argument a in args.arguments) {
        if (a is NamedArgument && a.name.lexeme == fp.name?.lexeme) {
          return a.argumentExpression;
        }
      }
      return null;
    }
    final List<Expression> positional = <Expression>[
      for (final Argument a in args.arguments)
        if (a is! NamedArgument) a.argumentExpression,
    ];
    return i < positional.length ? positional[i] : null;
  }

  List<AstNode> _localFunctions(String name) => <AstNode>[
    for (final FunctionDeclaration f in _functions)
      if (f.name.lexeme == name) f,
    for (final MethodDeclaration m in _methods)
      if (m.name.lexeme == name) m,
  ];

  /// 函数 [f] 的返回值表达式（箭头体，或块体里各条 `return` 的表达式，不含闭包里的
  /// `return`）：数据流只沿返回值走，不把函数体里别的字面量当成来源。
  List<AstNode> _returnsOf(AstNode f) {
    final FunctionBody body = f is FunctionDeclaration
        ? f.functionExpression.body
        : (f as MethodDeclaration).body;
    if (body is ExpressionFunctionBody) return <AstNode>[body.expression];
    return <AstNode>[
      for (final ReturnStatement r in _all<ReturnStatement>(body))
        if (r.expression != null && _enclosingFunctionBody(r) == body)
          r.expression!,
    ];
  }

  FunctionBody? _enclosingFunctionBody(AstNode n) {
    for (AstNode? p = n.parent; p != null; p = p.parent) {
      if (p is FunctionBody) return p;
    }
    return null;
  }

  /// [subject] 是 Dart 源码文本（判法见文件头）。
  bool isDartSource(Expression subject, Map<AstNode, ArgumentList> bound) {
    final _Origin o = _Origin();
    _source(subject, bound, 0, o);
    if (o.paths.any(_dartPath.hasMatch)) return true;
    if (o.paths.any(_otherPath.hasMatch)) return false;
    return o.opaque;
  }

  /// 按「文本」追 [n] 的来源：读文件的调用记下路径（[_path]）并记为 opaque，外部函数只记
  /// 实参里的路径，同文件函数带着本调用点的实参走进函数体。
  void _source(
    AstNode n,
    Map<AstNode, ArgumentList> bound,
    int depth,
    _Origin o,
  ) {
    if (depth > 10 || !o.seen.add((n, bound.length, false))) return;
    for (final SimpleIdentifier id in _all<SimpleIdentifier>(n)) {
      final AstNode? parent = id.parent;
      if (parent is MethodInvocation && identical(parent.methodName, id)) {
        if (_reads.contains(id.name)) {
          o.opaque = true;
          if (parent.target != null) _path(parent.target!, bound, depth + 1, o);
          continue;
        }
        final List<AstNode> local = _localFunctions(id.name);
        if (local.isEmpty && _isExternalReceiver(parent.target, bound)) {
          // 外部函数 / 外部类型或对象的方法：实参里的路径字面量
          // （`readRepoFile('lib/x.dart')`、`SourceReader.read('lib/x.dart')`）照记；没有
          // 路径的是生成文本（`buildCss(...)`），不是源码。target 是本文件里追得到的值的
          // （`src.replaceAll(…)`、`lines.map(…)`），结果取决于 target，target 作为标识符
          // 另外追，实参不当路径。
          for (final Argument a in parent.argumentList.arguments) {
            _path(a.argumentExpression, bound, depth + 1, o);
          }
        }
        for (final AstNode f in local) {
          for (final AstNode r in _returnsOf(f)) {
            _source(
              r,
              <AstNode, ArgumentList>{...bound, f: parent.argumentList},
              depth + 1,
              o,
            );
          }
        }
        continue;
      }
      if (_isMemberName(id)) continue;
      for (final AstNode d in _definitions(id.name, id, bound)) {
        if (d is FormalParameter) {
          o.opaque = true;
        } else {
          _source(d, bound, depth + 1, o);
        }
      }
      for (final AstNode f in _localFunctions(id.name)) {
        if (!_isGetter(f)) continue;
        for (final AstNode r in _returnsOf(f)) {
          _source(r, bound, depth + 1, o);
        }
      }
    }
  }

  /// 按「路径」追 [n]：来源里的字符串字面量都记成候选路径。
  void _path(
    AstNode n,
    Map<AstNode, ArgumentList> bound,
    int depth,
    _Origin o,
  ) {
    if (depth > 10 || !o.seen.add((n, bound.length, true))) return;
    for (final StringLiteral s in _all<StringLiteral>(n)) {
      if (s is SimpleStringLiteral) o.paths.add(s.value);
      if (s is StringInterpolation) {
        for (final InterpolationElement e in s.elements) {
          if (e is InterpolationString) o.paths.add(e.value);
        }
      }
    }
    for (final SimpleIdentifier id in _all<SimpleIdentifier>(n)) {
      final AstNode? parent = id.parent;
      if (parent is MethodInvocation && identical(parent.methodName, id)) {
        for (final AstNode f in _localFunctions(id.name)) {
          for (final AstNode r in _returnsOf(f)) {
            _path(
              r,
              <AstNode, ArgumentList>{...bound, f: parent.argumentList},
              depth + 1,
              o,
            );
          }
        }
        continue;
      }
      if (_isMemberName(id)) continue;
      for (final AstNode d in _definitions(id.name, id, bound)) {
        if (d is! FormalParameter) _path(d, bound, depth + 1, o);
      }
      for (final AstNode f in _localFunctions(id.name)) {
        if (!_isGetter(f)) continue;
        for (final AstNode r in _returnsOf(f)) {
          _path(r, bound, depth + 1, o);
        }
      }
    }
  }

  /// [target] 是外部的接收者：没有 target（顶层 / 外部函数），或是本文件里追不到定义的
  /// 名字（外部类型 `SourceReader.read`、导入的对象）。
  bool _isExternalReceiver(
    Expression? target,
    Map<AstNode, ArgumentList> bound,
  ) =>
      target == null ||
      target is SimpleIdentifier &&
          _definitions(target.name, target, bound).isEmpty &&
          _localFunctions(target.name).isEmpty;

  bool _isMemberName(SimpleIdentifier id) {
    final AstNode? parent = id.parent;
    return parent is PropertyAccess && identical(parent.propertyName, id) ||
        parent is PrefixedIdentifier && identical(parent.identifier, id) ||
        parent is Label;
  }

  bool _isGetter(AstNode f) =>
      f is MethodDeclaration && f.isGetter ||
      f is FunctionDeclaration && f.isGetter;

  /// [re] 可能的 pattern 文本；追不到正则对象的返回 null。
  List<String>? patternsOf(Expression re, Map<AstNode, ArgumentList> bound) {
    final List<String> out = <String>[];
    bool resolved = false;
    void walk(Expression e, int depth) {
      if (depth > 8) return;
      final Expression x = e.unParenthesized;
      final ArgumentList? args = switch (x) {
        InstanceCreationExpression(
          constructorName: ConstructorName(type: NamedType(:final name)),
        )
            when name.lexeme == 'RegExp' =>
          x.argumentList,
        MethodInvocation(
          target: null,
          methodName: SimpleIdentifier(:final name),
        )
            when name == 'RegExp' =>
          x.argumentList,
        _ => null,
      };
      if (args != null && args.arguments.isNotEmpty) {
        resolved = true;
        out.addAll(_strings(args.arguments.first.argumentExpression, bound, 0));
      } else if (x is StringLiteral) {
        // 拿字符串当 Pattern（`'a'.allMatches(s)`、`s.splitMapJoin(',', …)`）：没有组。
        resolved = true;
      } else if (x is SimpleIdentifier) {
        for (final AstNode d in _definitions(x.name, x, bound)) {
          if (d is Expression) walk(d, depth + 1);
        }
      } else if (x is ConditionalExpression) {
        walk(x.thenExpression, depth + 1);
        walk(x.elseExpression, depth + 1);
      } else if (x is TypedLiteral) {
        // 正则装在集合里、for-in 逐个取（`for (final RegExp p in <RegExp>[_a, _b])`）：
        // 循环变量的定义是迭代对象，元素逐个追。
        final Iterable<CollectionElement> elements = switch (x) {
          ListLiteral() => x.elements,
          SetOrMapLiteral() => x.elements,
          _ => const <CollectionElement>[],
        };
        for (final CollectionElement el in elements) {
          if (el is Expression) walk(el, depth + 1);
          if (el is MapLiteralEntry) walk(el.value, depth + 1);
        }
      }
    }

    walk(re, 0);
    return resolved ? out : null;
  }

  /// 字符串表达式 [e] 可能的取值；追不到的片段按源码原样（`${x}`）留着，不含组。
  List<String> _strings(
    Expression e,
    Map<AstNode, ArgumentList> bound,
    int depth,
  ) {
    final Expression x = e.unParenthesized;
    String opaque() => '\${${x.toSource()}}';
    if (depth > 8) return <String>[opaque()];
    List<String> product(List<String> a, List<String> b) => <String>[
      for (final String l in a)
        for (final String r in b) l + r,
    ].take(32).toList();
    return switch (x) {
      SimpleStringLiteral() => <String>[x.value],
      StringInterpolation() => <String>[
        <String>[
          for (final InterpolationElement el in x.elements)
            el is InterpolationString ? el.value : el.toSource(),
        ].join(),
      ],
      AdjacentStrings() => x.strings.fold(
        <String>[''],
        (List<String> acc, StringLiteral s) =>
            product(acc, _strings(s, bound, depth + 1)),
      ),
      BinaryExpression() when x.operator.lexeme == '+' => product(
        _strings(x.leftOperand, bound, depth + 1),
        _strings(x.rightOperand, bound, depth + 1),
      ),
      ConditionalExpression() => <String>[
        ..._strings(x.thenExpression, bound, depth + 1),
        ..._strings(x.elseExpression, bound, depth + 1),
      ],
      SimpleIdentifier() => () {
        final List<String> values = <String>[
          for (final AstNode d in _definitions(x.name, x, bound))
            if (d is Expression) ..._strings(d, bound, depth + 1),
        ];
        return values.isEmpty ? <String>[opaque()] : values;
      }(),
      _ => <String>[opaque()],
    };
  }
}

/// 正则原文切成词元：转义（`\x`）、字符类（`[...]`，含 `[^...]`）、其余单字符。
/// 括号配对、「锚点后是不是捕获组」都在词元上判，转义的 `\(` 与字符类里的 `(` / `)`
/// 不会被当成组边界。
List<String> regexTokens(String pattern) {
  final List<String> tokens = <String>[];
  int i = 0;
  while (i < pattern.length) {
    final String c = pattern[i];
    if (c == r'\' && i + 1 < pattern.length) {
      tokens.add(pattern.substring(i, i + 2));
      i += 2;
    } else if (c == '[') {
      int j = i + 1;
      if (j < pattern.length && pattern[j] == '^') j++;
      while (j < pattern.length && pattern[j] != ']') {
        if (pattern[j] == r'\') j++;
        j++;
      }
      final int end = j < pattern.length ? j + 1 : pattern.length;
      tokens.add(pattern.substring(i, end));
      i = end;
    } else {
      tokens.add(c);
      i++;
    }
  }
  return tokens;
}

/// [pattern] 里有捕获组（`(` 不跟 `?`，或命名组 `(?<name>`）。
bool hasCaptureGroup(String pattern) {
  final List<String> t = regexTokens(pattern);
  for (int i = 0; i < t.length; i++) {
    if (t[i] != '(') continue;
    if (i + 1 >= t.length || t[i + 1] != '?') return true;
    if (i + 3 < t.length &&
        t[i + 2] == '<' &&
        RegExp('[A-Za-z]').hasMatch(t[i + 3])) {
      return true;
    }
  }
  return false;
}

/// 空白词元。
const Set<String> _spaceTokens = <String>{' ', r'\s', r'\n', r'\t', r'\r'};

/// 锚点与捕获组之间允许隔开的空白 / 引号词元（后面可带 `* + ?` 量词）：
/// `=\s*'(...)'` 抠的是字符串初值，同样是值。
const Set<String> _gapTokens = <String>{
  ..._spaceTokens,
  "'",
  '"',
  r"\'",
  r'\"',
};

const Set<String> _quantifiers = <String>{'*', '+', '?'};

/// 能跨过空白 / 任意字符的词元：组里有它，组才可能装下一段声明体。
bool _spansText(String token) =>
    token == '.' ||
    token == r'\s' ||
    token == r'\S' ||
    token == r'\n' ||
    (token.startsWith('[') &&
        (token.startsWith('[^') ||
            token.contains(r'\s') ||
            token.contains(r'\n')));

/// 命名实参 / map 键的 `:` 前一个词元：标识符字符、`\w`（及其量词）、引号。
bool _labelEnd(List<String> t, int colon) {
  if (colon == 0) return false;
  String prev = t[colon - 1];
  if (_quantifiers.contains(prev) && colon >= 2) prev = t[colon - 2];
  return prev == r'\w' ||
      prev == "'" ||
      prev == '"' ||
      RegExp(r'^[A-Za-z0-9_]$').hasMatch(prev);
}

/// [pattern] 是「抠值」的写法：锚点（可隔空白 / 引号）后紧跟一个捕获组。
///
/// - 初值 / 箭头体：锚点是 `=`（不是 `==` / `<=` / `>=` / `!=` / `(?=` / `(?<=` 里的
///   那个）或 `=>`。`=` 至少一侧挨着空白词元（Dart 声明 `x = v` 两边有空格；
///   `bytes=(\d+)` 这类协议文本 `key=value` 不在此列），`=>` 不要求。组里是什么、组后
///   是不是 `;` 都不管。
/// - 命名实参 / map 键：锚点是前面挨着标识符字符 / `\w` / 引号的 `:`（不是 `(?:` 里的
///   那个），`label:\s*([^,]+)`、`'key':\s*(\d+)` 都算。
/// - 花括号体：锚点是 `\{`（或不构成量词的裸 `{`），但 `${` / `\$(?:\{` 是字符串插值，
///   不是体；组里含能跨空白 / 任意字符的成分（`.`、`\s`、`[^...]`、`[\s\S]`）才算，
///   `\{(\w+)\}` 这种占位符不算。
///
/// 组的边界按词元上的括号配对找。
bool capturesValue(String pattern) {
  final List<String> t = regexTokens(pattern);
  for (int i = 0; i < t.length; i++) {
    final bool brace = t[i] == r'\{' || t[i] == '{';
    final bool eq =
        t[i] == '=' &&
        (i == 0 || !const <String>{'<', '>', '!', '=', '?'}.contains(t[i - 1]));
    final bool label =
        t[i] == ':' &&
        !(i >= 2 && t[i - 1] == '?' && t[i - 2] == '(') &&
        _labelEnd(t, i);
    if (!brace && !eq && !label) continue;
    if (brace) {
      int b = i - 1;
      if (b >= 2 && t[b] == ':' && t[b - 1] == '?' && t[b - 2] == '(') b -= 3;
      if (b >= 0 && (t[b] == r'\$' || t[b] == r'$')) continue;
    }
    int j = i + 1;
    bool arrow = false;
    if (eq && j < t.length && t[j] == '>') {
      arrow = true;
      j++;
      if (j < t.length && t[j] == '?') j++;
    }
    final int gapStart = j;
    while (j < t.length &&
        (_gapTokens.contains(t[j]) ||
            (j > gapStart && _quantifiers.contains(t[j])))) {
      j++;
    }
    // `=` 两侧都没有空白（`bytes=(\d+)`、HTML 属性 `on="(...)"`）是 key=value 文本，
    // 不是 Dart 声明。
    final bool spaceBefore =
        i > 0 &&
        (_spaceTokens.contains(t[i - 1]) ||
            (i > 1 &&
                _quantifiers.contains(t[i - 1]) &&
                _spaceTokens.contains(t[i - 2])));
    final bool spaceAfter = t.sublist(gapStart, j).any(_spaceTokens.contains);
    if (eq && !arrow && !spaceBefore && !spaceAfter) continue;
    if (j >= t.length || t[j] != '(') continue;
    if (j + 1 < t.length && t[j + 1] == '?') continue;
    int depth = 0;
    int k = j;
    for (; k < t.length; k++) {
      if (t[k] == '(') depth++;
      if (t[k] == ')' && --depth == 0) break;
    }
    if (eq || label || t.sublist(j + 1, k).any(_spansText)) return true;
  }
  return false;
}
