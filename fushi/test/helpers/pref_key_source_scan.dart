/// 偏好键守卫（`test/models/preference_keys_guard_test.dart`）的源码扫描：按**语法树**从
/// lib 下的 Dart 源码里取偏好读写入口（`getPref*` / `setPref*` / `prefOf` / `prefOrNull` …，
/// 唯一清单在 `pref_entry_points.dart`）调用点的键、`const` 字符串常量、动态键的
/// 写死前后缀。
///
/// 纯 Dart，不 import flutter_test。原先这里是一组正则（`String x = ([^;]+);`、
/// `String f(...) => ([^;]+);`、`\$\{([^}]*)\}` …）扫原文：初值 / 箭头体里含分号就截早，
/// 插值里嵌套花括号就截早，注释与字符串里的同形文本也会被当成调用（BUG-5762）。改成
/// [parseString] 的未解析 AST 后，声明、初值、插值段都按节点取，注释不是节点。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'pref_entry_points.dart';

CompilationUnit _parse(String source) =>
    parseString(content: source, throwIfDiagnostics: false).unit;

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

/// 读写偏好、第一参是键的调用名（`getPref` / `setPrefTyped` / `prefOf` / `getPreference` /
/// `_setPrefBool` …），清单见 [isPrefKeyedEntry]。
bool _isPrefAccess(String name) => isPrefKeyedEntry(name);

/// 键实参：实参列表里第一个**位置**实参。Dart 允许命名实参写在位置实参前面，
/// `getPref(defaultValue: false, 'k')` 的键仍是 `'k'`，不能因为第一个实参是命名实参就当没有键。
/// 没有位置实参时为 null。登记守卫（[prefKeyCalls]）、默认值对账（[prefDefaultLiterals]）与
/// 动态键族守卫（[DynamicPrefKeyScanner.callPatterns]）取键都走这一个函数，三边取到的是同一个
/// 实参。
Expression? _firstPositional(MethodInvocation m) {
  for (final Argument a in m.argumentList.arguments) {
    if (a is! NamedArgument) return a.argumentExpression;
  }
  return null;
}

/// 命名入口（来源短键 `getPreference(key: …)`）的键实参：只认名为 `key` 的命名实参。
Expression? _namedKeyArgument(MethodInvocation m) {
  for (final Argument a in m.argumentList.arguments) {
    if (a is NamedArgument && a.name.lexeme == 'key') {
      return a.argumentExpression;
    }
  }
  return null;
}

/// 由标识符组成的限定名（`a`、`A.b`、`this.c`）；别的表达式返回 null。
String? qualifiedName(Expression e) => switch (e) {
  SimpleIdentifier(:final String name) => name,
  PrefixedIdentifier() => e.toSource(),
  ThisExpression() => 'this',
  PropertyAccess(
    realTarget: final Expression? target,
    :final SimpleIdentifier propertyName,
  )
      when target != null && qualifiedName(target) != null =>
    '${qualifiedName(target)}.${propertyName.name}',
  _ => null,
};

/// 偏好读写入口（[_isPrefAccess]）的一处调用点，连同键实参的解析结果
/// （[resolvePrefKeyArgument]）。登记守卫与默认值对账共用这一个解析器：键经局部变量 /
/// 常量别名转一手，两边看到的是同一个键名。
class PrefKeyCall {
  const PrefKeyCall({
    required this.callOffset,
    required this.declaration,
    required this.keyExpression,
    required this.keyIsLiteral,
    required this.origin,
    required this.keys,
  });

  /// 入口方法名的偏移。
  final int callOffset;

  /// 调用点所在的声明路径（[enclosingDeclarationPath]）。
  final String declaration;

  /// 键实参的原文。
  final String keyExpression;

  /// 键实参本身就是不带插值的字符串字面量（否则是命名常量 / 常量别名 / 局部绑定转一手）。
  final bool keyIsLiteral;

  /// 键实参的来源。
  final PrefKeyOrigin origin;

  /// [origin] 是 [PrefKeyOrigin.constant] 时解析出的键名，否则为空。
  final List<String> keys;
}

/// [source] 里全部偏好读写入口（[_isPrefAccess]，读写都算）调用点；没有位置实参的（来源短键
/// `getPreference(key: …)`）跳过，键实参取第一个位置实参（[_firstPositional]）。注释里的调用不是 AST 节点，自然不算。
List<PrefKeyCall> prefKeyCalls(
  String source, {
  required Map<String, Set<String>> fileConsts,
  required Map<String, Set<String>> globalConsts,
}) => <PrefKeyCall>[
  for (final MethodInvocation call in _all<MethodInvocation>(_parse(source)))
    if (_isPrefAccess(call.methodName.name))
      if (_firstPositional(call) case final Expression keyArg?)
        if (resolvePrefKeyArgument(
              keyArg,
              fileConsts: fileConsts,
              globalConsts: globalConsts,
            )
            case (:final PrefKeyOrigin origin, :final List<String> keys))
          PrefKeyCall(
            callOffset: call.methodName.offset,
            declaration: enclosingDeclarationPath(call),
            keyExpression: keyArg.toSource(),
            keyIsLiteral:
                keyArg is SimpleStringLiteral ||
                (keyArg is AdjacentStrings && keyArg.stringValue != null),
            origin: origin,
            keys: keys,
          ),
];

/// `const` 字符串声明（类型省略或是 `String`、初值是不带插值 / 转义的单个字面量）：
/// 名字 → 取值集合。类型化键常量（`const PrefKey<bool> kFoo = PrefKey<bool>('foo', …)`）记在
/// `kFoo.name` 下。
Map<String, Set<String>> extractStringConsts(String source) =>
    stringConstsOf(_parse(source));

Map<String, Set<String>> stringConstsOf(CompilationUnit unit) {
  final Map<String, Set<String>> out = <String, Set<String>>{};
  for (final VariableDeclarationList list in _all<VariableDeclarationList>(
    unit,
  )) {
    if (!list.isConst) continue;
    final bool plainString = _isPlainStringType(list.type, allowOmitted: true);
    for (final VariableDeclaration v in list.variables) {
      final Expression? init = v.initializer;
      if (_prefKeyConstName(init) case final String key?) {
        out.putIfAbsent('${v.name.lexeme}.name', () => <String>{}).add(key);
        continue;
      }
      if (!plainString) continue;
      if (init is! SimpleStringLiteral || init.isMultiline) continue;
      final String lexeme = init.literal.lexeme;
      if (lexeme.contains(r'$') || lexeme.contains(r'\')) continue;
      out.putIfAbsent(v.name.lexeme, () => <String>{}).add(init.value);
    }
  }
  return out;
}

/// [init] 是 `PrefKey<T>('键名', …)` 常量时的键名。未解析的语法树上，省略 `const` 的构造
/// 与函数调用是同一种节点，两种都认。
String? _prefKeyConstName(Expression? init) {
  final ArgumentList args;
  switch (init) {
    case MethodInvocation(
      realTarget: null,
      methodName: SimpleIdentifier(name: 'PrefKey'),
      :final ArgumentList argumentList,
    ):
      args = argumentList;
    case InstanceCreationExpression(
          :final ConstructorName constructorName,
          :final ArgumentList argumentList,
        )
        when constructorName.type.name.lexeme == 'PrefKey' &&
            constructorName.name == null:
      args = argumentList;
    default:
      return null;
  }
  return switch (args.arguments.firstOrNull) {
    SimpleStringLiteral(:final String value) => value,
    _ => null,
  };
}

/// 类型注解是不可空的 `String`（[allowOmitted]：省略类型也算）。
bool _isPlainStringType(TypeAnnotation? type, {bool allowOmitted = false}) =>
    type == null
    ? allowOmitted
    : type is NamedType &&
          type.importPrefix == null &&
          type.name.lexeme == 'String' &&
          type.question == null &&
          type.typeArguments == null;

final RegExp _constantLikeName = RegExp(r'^_?k[A-Z]\w*$');
final RegExp _staticMemberExpr = RegExp(r'^_?[A-Z]\w*\.\w+$');
final RegExp _typeName = RegExp(r'^_?[A-Z]\w*$');

/// 限定名 [expr] 指向的字符串常量。同文件声明优先；跨文件只认「看起来就是常量」的写法
/// （`kXxx` / `Type.member`）且全仓取值唯一，避免把同名的局部变量 / 参数（`key`、
/// `prefix`）误认成某个不相干的常量。
List<String> resolveNamedPrefKey(
  String expr, {
  required Map<String, Set<String>> fileConsts,
  required Map<String, Set<String>> globalConsts,
}) {
  final List<String> parts = expr.split('.');
  final String name = parts.last;
  // `kFoo.name` / `Type.kFoo.name`：类型化键常量的键名（[_prefKeyConstName]）。
  if (name == 'name' && parts.length > 1) {
    final String constant = '${parts[parts.length - 2]}.name';
    final Set<String>? values = parts.length == 2
        ? fileConsts[constant] ?? globalConsts[constant]
        : globalConsts[constant];
    if (values != null && values.length == 1) return <String>[values.single];
  }
  final Set<String>? local = expr.contains('.') ? null : fileConsts[name];
  if (local != null) return local.toList();
  final bool constantLike =
      _constantLikeName.hasMatch(expr) || _staticMemberExpr.hasMatch(expr);
  final Set<String>? global = globalConsts[name];
  if (constantLike && global != null && global.length == 1) {
    return <String>[global.single];
  }
  return const <String>[];
}

/// 函数 / 方法 / getter [f] 声明的返回类型是不可空 `String`、体是单个表达式（箭头体，
/// 或只有一条 `return`）时返回那个表达式。
Expression? _stringBuilderBody(AstNode f) {
  final TypeAnnotation? type;
  final FunctionBody body;
  switch (f) {
    case FunctionDeclaration(isSetter: false):
      type = f.returnType;
      body = f.functionExpression.body;
    case MethodDeclaration(isSetter: false):
      type = f.returnType;
      body = f.body;
    default:
      return null;
  }
  if (!_isPlainStringType(type)) return null;
  if (body.isAsynchronous || body.isGenerator) return null;
  if (body is ExpressionFunctionBody) return body.expression;
  if (body case BlockFunctionBody(
    block: Block(
      statements: <Statement>[ReturnStatement(:final Expression expression)],
    ),
  )) {
    return expression;
  }
  return null;
}

/// 把 `preferences` 表读写调用点上的**动态键**解析成「写死的前缀 * 写死的后缀」模式。
///
/// 认得的第一参形态（都按 AST 节点）：
///  - 插值字面量 `'audiobook_pos_$bookKey'`；开头的插值若是字符串常量
///    （`'$kFooPrefix$id'`）或另一个键构造函数（`'${fooKey(id)}~'`）就继续解析下去；
///  - 键构造函数 / getter（`fooKey(id)`、`_key(legacy)`）：返回类型 `String`、体是单个表达式
///    或单条 `return`。本文件的优先，跨文件按写法收窄（见 [_buildersNamed]）；
///  - 裸名字的变量：按 [_variableBindingOf] 顺着值不会变的那条声明取初值再拆——作用域内
///    由内向外最近的局部绑定，其次所在类型声明的同名字段，再其次本文件的同名顶层变量；只有
///    `final` / `const` 且带初值的才取（[_fixedInitializerOf]，与 [resolvePrefKeyArgument]
///    同一口径），所以带插值初值的 final 字段（`final String _k = 'audiobook_pos_$id';`）
///    照样拆得出模式。
/// 解析不出任何写死部分的不产出模式：参数原样转发、形参 / 循环变量 / 模式变量、`var` 或
/// 非 final 的局部变量与字段（可重新赋值）、作用域外的同名局部变量，以及开头的插值拆不出
/// 写死前缀、后缀又不够长的（`'${base}__$id'`，`base` 是形参或可重新赋值的变量）。
///
/// 只看库层的读写入口（`getPref*` / `setPref*` / `prefOf` / `prefOrNull` / `deletePref*` /
/// `removePref*` / `watchPref*`，清单见 [isPrefLibraryEntry]）。来源自己的短键（`getPreference(key: …)`）落在开放命名空间 `src:` 里，
/// 那里的成员按设计仍由名字形状兜底管着，不在这条守卫的范围内。
final class DynamicPrefKeyScanner {
  DynamicPrefKeyScanner(Map<String, String> sources) {
    // 只留轻量的结果（常量取值、键构造函数体的源码），不把全仓几千个 AST 同时留在内存里；
    // [patterns] 逐个文件重新解析。
    _sources = sources;
    sources.forEach((String path, String source) {
      final CompilationUnit unit = _parse(source);
      final Map<String, Set<String>> consts = stringConstsOf(unit);
      _fileConsts[path] = consts;
      consts.forEach((String name, Set<String> values) {
        _globalConsts.putIfAbsent(name, () => <String>{}).addAll(values);
      });
      final Map<String, List<String>> builders = <String, List<String>>{};
      for (final AstNode f in <AstNode>[
        ..._all<FunctionDeclaration>(unit),
        ..._all<MethodDeclaration>(unit),
      ]) {
        final Expression? body = _stringBuilderBody(f);
        if (body == null) continue;
        // 调用只认带参数表的声明、不带括号的访问只认 getter（[_builderKey]）：字段读
        // `family.prefix` 不能被认成同名函数 `prefix(...)` 的调用。
        final String name = switch (f) {
          FunctionDeclaration() => _builderKey(
            f.name.lexeme,
            isCall: f.functionExpression.parameters != null,
          ),
          MethodDeclaration() => _builderKey(
            f.name.lexeme,
            isCall: f.parameters != null,
          ),
          _ => '',
        };
        final String code = body.toSource();
        builders.putIfAbsent(name, () => <String>[]).add(code);
        if (!name.startsWith('_')) {
          _globalBuilders.putIfAbsent(name, () => <String>[]).add(code);
        }
      }
      _fileBuilders[path] = builders;
    });
  }

  late final Map<String, String> _sources;
  final Map<String, Map<String, Set<String>>> _fileConsts =
      <String, Map<String, Set<String>>>{};
  final Map<String, Set<String>> _globalConsts = <String, Set<String>>{};
  final Map<String, Map<String, List<String>>> _fileBuilders =
      <String, Map<String, List<String>>>{};
  final Map<String, List<String>> _globalBuilders = <String, List<String>>{};
  final Map<String, Expression> _parsedBodies = <String, Expression>{};

  /// 嵌套解析的深度上限（键构造函数套键构造函数）。
  static const int _maxDepth = 4;

  /// 模式（`前缀*后缀`）→ 出现它的文件。由 [callPatterns] 汇总：动态键族守卫查的调用点与
  /// 登记守卫 / 默认值对账判「交给键族守卫」的调用点是同一份索引。
  Map<String, Set<String>> patterns() {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final String path in _sources.keys) {
      for (final PrefKeyCallPatterns found in callPatterns(path).values) {
        for (final String pattern in found.patterns) {
          out.putIfAbsent(pattern, () => <String>{}).add(path);
        }
      }
    }
    return out;
  }

  /// [path] 里每个库层按键入口（[isPrefLibraryEntry]：读 / 写 / 删除 / 监听）调用的键能拼出的
  /// 模式（`前缀*后缀`），按调用的方法名偏移（[PrefKeyCall.callOffset] /
  /// [PrefDefaultLiteral.callOffset] 同一口径）索引；拆不出写死部分的调用不在结果里，只拆出
  /// 一部分取值的调用 [PrefKeyCallPatterns.complete] 为 false。
  /// 动态键族守卫（[patterns]）、登记守卫与默认值对账都从这一份索引取（经 [prefKeyVerdict]）。
  Map<int, PrefKeyCallPatterns> callPatterns(String path) =>
      _callPatterns.putIfAbsent(path, () {
        final String? source = _sources[path];
        if (source == null) return const <int, PrefKeyCallPatterns>{};
        final CompilationUnit unit = _parse(source);
        final Map<int, PrefKeyCallPatterns> out = <int, PrefKeyCallPatterns>{};
        for (final MethodInvocation m in _all<MethodInvocation>(unit)) {
          if (!isPrefLibraryEntry(m.methodName.name)) continue;
          // 键实参与登记守卫 / 默认值对账同一口径（[_firstPositional]）；没有位置实参的命名入口
          // 只认 `key:`，且只认字面量，不按名字解析。
          final Expression? positional = _firstPositional(m);
          final Expression? keyArg = positional ?? _namedKeyArgument(m);
          if (keyArg == null) continue;
          final _Affixes found = _affixesOf(
            keyArg,
            path: path,
            depth: 0,
            byName: positional != null,
          );
          if (found.affixes.isEmpty) continue;
          out[m.methodName.offset] = PrefKeyCallPatterns(<String>{
            for (final (String head, String tail) in found.affixes)
              '$head*$tail',
          }, complete: found.complete);
        }
        return out;
      });

  final Map<String, Map<int, PrefKeyCallPatterns>> _callPatterns =
      <String, Map<int, PrefKeyCallPatterns>>{};

  /// [expression] 能拼出的键的（写死前缀, 写死后缀），连同「每一路取值都拆出了模式」
  /// （`complete`）。
  ///
  /// 取值分支（括号、`?:`、`??`、`switch` 表达式）逐路拆：任何一路拆不出（`o is int ?
  /// 'pos_$o' : o.toString()` 的后一路），整条就不完整——拆得出的那几路照样产出模式交给键族
  /// 守卫，但这处调用点不能算「全由键族守卫管」（[prefKeyVerdict]）。插值字面量只有自己就是
  /// 这一路的值时才算拆完；嵌在别的表达式里（`'a_$x'.trim()`、`y + 'a_$x'`、`f('a_$x')`）
  /// 拆出的前后缀不一定是键的前后缀，产出模式但不完整。
  _Affixes _affixesOf(
    Expression expression, {
    required String path,
    required int depth,
    bool byName = true,
  }) {
    if (depth > _maxDepth) return _kNoAffixes;
    final List<Expression>? branches = switch (expression) {
      ParenthesizedExpression(:final Expression expression) => <Expression>[
        expression,
      ],
      ConditionalExpression(
        :final Expression thenExpression,
        :final Expression elseExpression,
      ) =>
        <Expression>[thenExpression, elseExpression],
      BinaryExpression(
        :final Token operator,
        :final Expression leftOperand,
        :final Expression rightOperand,
      )
          when operator.type == TokenType.QUESTION_QUESTION =>
        <Expression>[leftOperand, rightOperand],
      SwitchExpression(:final NodeList<SwitchExpressionCase> cases) =>
        <Expression>[for (final SwitchExpressionCase c in cases) c.expression],
      _ => null,
    };
    if (branches != null) {
      final List<(String, String)> out = <(String, String)>[];
      bool complete = branches.isNotEmpty;
      for (final Expression branch in branches) {
        final _Affixes r = _affixesOf(
          branch,
          path: path,
          depth: depth,
          byName: byName,
        );
        out.addAll(r.affixes);
        complete = complete && r.complete;
      }
      return (affixes: out, complete: complete);
    }

    final List<(String, String)> out = <(String, String)>[];
    final List<StringInterpolation> literals = <StringInterpolation>[
      for (final StringInterpolation s in _all<StringInterpolation>(expression))
        if (!_insideInterpolation(s, expression)) s,
    ];
    // 只有一个插值字面量、且它就是整个值时才可能拆完（见上）。
    bool complete =
        literals.length == 1 && identical(literals.single, expression);
    // 只有后缀时要求它够长：一两个字符的尾巴（`~`、`_`）认不出是哪个键族。
    bool accept(String head, String tail) {
      if (head.isEmpty && tail.length < 4) return false;
      out.add((head, tail));
      return true;
    }

    for (final StringInterpolation literal in literals) {
      final List<InterpolationElement> elements = literal.elements;
      final List<int> holes = <int>[
        for (int i = 0; i < elements.length; i++)
          if (elements[i] is InterpolationExpression) i,
      ];
      String text(int i) => i >= 0 && i < elements.length
          ? switch (elements[i]) {
              InterpolationString(:final String value) => value,
              _ => '',
            }
          : '';
      final String tail = text(holes.last + 1);
      final String literalHead = text(holes.first - 1);
      if (literalHead.isNotEmpty) {
        accept(literalHead, tail);
        continue;
      }
      // 开头就是插值：它是字符串常量或另一个键构造函数时，前缀从那里来。
      final Expression first =
          (elements[holes.first] as InterpolationExpression).expression;
      final String? constant = _constantNamed(first, path);
      if (constant != null) {
        // 整个字面量就是一个常量（`'$kFoo'`）：不是动态键，也没有模式可交给键族守卫。
        if (holes.length == 1) {
          complete = false;
        } else {
          accept(constant + text(holes.first + 1), tail);
        }
        continue;
      }
      final _Affixes inner = _affixesOf(first, path: path, depth: depth + 1);
      if (inner.affixes.isEmpty) {
        if (!accept('', tail)) complete = false;
        continue;
      }
      // 前缀来自内层键构造函数：内层每一路都拆得出、且都带写死前缀，这个字面量才算拆完。
      if (!inner.complete) complete = false;
      for (final (String head, _) in inner.affixes) {
        if (head.isNotEmpty) {
          accept(head, tail);
        } else {
          complete = false;
        }
      }
    }
    if (literals.isNotEmpty || !byName) {
      return (affixes: out, complete: complete && out.isNotEmpty);
    }

    final (String, bool)? named = switch (expression) {
      MethodInvocation(
        realTarget: final Expression? target,
        :final SimpleIdentifier methodName,
        typeArguments: null,
      ) =>
        target == null
            ? (methodName.name, true)
            : switch (qualifiedName(target)) {
                final String t => ('$t.${methodName.name}', true),
                null => null,
              },
      _ => switch (qualifiedName(expression)) {
        final String q => (q, false),
        null => null,
      },
    };
    if (named == null) return _kNoAffixes;
    final (String qualified, bool isCall) = named;
    final String name = qualified.split('.').last;
    if (!isCall && !qualified.contains('.')) {
      // 裸名字是变量时只顺着「值不会变」的那条声明取初值，与 [resolvePrefKeyArgument] 同一口径
      // （[_variableBindingOf]）；可重新赋值的、作用域外的、形参 / 循环变量这类都拆不出。
      switch (_variableBindingOf(expression, name)) {
        case _FinalVariable(:final Expression initializer):
          return _affixesOf(initializer, path: path, depth: depth + 1);
        case _OpaqueVariable():
          return _kNoAffixes;
        case null:
          break;
      }
    }
    // 同名键构造函数可能有好几个（[_buildersNamed]）：每一个都拆完才算拆完。
    final List<Expression> bodies = _buildersNamed(
      name,
      path: path,
      receiver: qualified.contains('.') ? qualified.split('.').first : null,
      isCall: isCall,
    );
    bool allBodies = bodies.isNotEmpty;
    for (final Expression body in bodies) {
      final _Affixes r = _affixesOf(body, path: path, depth: depth + 1);
      out.addAll(r.affixes);
      allBodies = allBodies && r.complete;
    }
    return (affixes: out, complete: allBodies);
  }

  /// [s] 嵌在 [scope] 里另一个插值字面量的 `${…}` 里（那是外层字面量的一部分）。
  static bool _insideInterpolation(StringInterpolation s, AstNode scope) {
    for (
      AstNode? p = s.parent;
      p != null && !identical(p, scope);
      p = p.parent
    ) {
      if (p is StringInterpolation) return true;
    }
    return false;
  }

  /// 名字 [name] 的键构造函数 / getter 的函数体。认错对象比认不出更糟（`e.key`、
  /// `x.value` 会撞上全仓无数个同名 getter），所以按写法收窄：
  ///  - 本文件里声明的优先；
  ///  - 不带接收者的**调用**（顶层函数）、接收者是类型名的（静态成员）：全仓同名的都算；
  ///  - 接收者是实例的（`keys.kindEnabled(kind)`）：全仓只有一个同名声明时才算；
  ///  - 不带接收者的裸名字：只认本文件的（别处的同名 getter 与它无关）。
  List<Expression> _buildersNamed(
    String name, {
    required String path,
    required String? receiver,
    required bool isCall,
  }) {
    final String key = _builderKey(name, isCall: isCall);
    final List<String>? local = _fileBuilders[path]?[key];
    final List<String> global = _globalBuilders[key] ?? const <String>[];
    final List<String> picked =
        local ??
        (receiver == null
            ? (isCall ? global : const <String>[])
            : _typeName.hasMatch(receiver) || global.length == 1
            ? global
            : const <String>[]);
    return <Expression>[for (final String code in picked) _bodyNode(code)];
  }

  /// 键构造函数表的键：带参数表的函数 / 方法（只有调用 `name(...)` 能用到）与 getter
  /// （只有不带括号的访问 `name` / `x.name` 能用到）分开登记，同名也不串。
  static String _builderKey(String name, {required bool isCall}) =>
      isCall ? '$name()' : name;

  /// 键构造函数体（[DynamicPrefKeyScanner] 构造时存下的源码）重新解析成表达式节点。
  Expression _bodyNode(String code) => _parsedBodies.putIfAbsent(code, () {
    final CompilationUnit unit = _parse('final _ = $code;');
    return (unit.declarations.single as TopLevelVariableDeclaration)
        .variables
        .variables
        .single
        .initializer!;
  });

  /// [expression] 对应的字符串常量：本文件的声明优先；跨文件只认「看起来就是常量」的写法
  /// （`kXxx` / `Type.member`）且全仓取值唯一。
  String? _constantNamed(Expression expression, String path) {
    final String? qualified = qualifiedName(expression);
    if (qualified == null) return null;
    final List<String> segments = qualified.split('.');
    final String name = segments.last;
    if (segments.length == 1) {
      final Set<String>? local = _fileConsts[path]?[name];
      if (local != null) return local.length == 1 ? local.single : null;
    }
    final bool constantLike =
        _constantLikeName.hasMatch(name) ||
        (segments.length > 1 && _typeName.hasMatch(segments.first));
    final Set<String>? global = _globalConsts[name];
    return constantLike && global != null && global.length == 1
        ? global.single
        : null;
  }
}

/// [DynamicPrefKeyScanner._affixesOf] 的结果：拆出的（写死前缀, 写死后缀），与「每一路取值
/// 都拆出了模式」。
typedef _Affixes = ({List<(String, String)> affixes, bool complete});

const _Affixes _kNoAffixes = (affixes: <(String, String)>[], complete: false);

/// 一处动态键调用点拆出的键族模式（[DynamicPrefKeyScanner.callPatterns]）。
final class PrefKeyCallPatterns {
  const PrefKeyCallPatterns(this.patterns, {required this.complete});

  /// 拆出的模式（`前缀*后缀`），非空。动态键族守卫逐个查它们落在登记的键族里。
  final Set<String> patterns;

  /// 键实参的每一路取值都拆出了模式。只有一部分拆得出（`o is int ? 'pos_$o' :
  /// o.toString()`）时为 false：拆得出的照样交给键族守卫，但整条调用点不算「全由键族守卫管」，
  /// 不透明的那一路按解析不出计次（[prefKeyVerdict]）。
  final bool complete;
}

/// 键实参的来源（[resolvePrefKeyArgument]）。
enum PrefKeyOrigin {
  /// 解析成了常量键名（字面量、命名常量、常量别名、局部 `final` / `const` 转一手）。
  constant,

  /// 外层函数的参数原样转发（包装函数）：键由调用方决定。
  parameter,

  /// 运行时拼出来的（插值字面量、键构造函数调用 / getter），或解析不成常量的标识符 / 限定名：
  /// 要靠 [DynamicPrefKeyScanner.callPatterns] 拆出写死的前后缀交给键族守卫，拆不出就是解析
  /// 不出（[prefKeyVerdict]）。
  dynamicKey,

  /// 来源不透明：实例成员、可重新赋值的局部变量、下标、由它们转一手的局部变量……
  /// 守卫看不出键是谁。
  opaque,
}

/// 守卫对一处调用点「键解出来没有」的判定（[prefKeyVerdict]）。
enum PrefKeyVerdict {
  /// 解析成了常量键名：查登记 / 与登记的默认值比。
  named,

  /// 动态键、拆得出写死的前后缀：交给动态键族守卫（模式必须落在登记的键族里）。
  family,

  /// 解析不出：按调用点计次，收进存量名单卡住。
  unresolved,
}

/// 「这个调用点的键解出来没有」的**唯一判定**，登记守卫与默认值对账共用，口径不会分叉：
/// 动态键只有在 [DynamicPrefKeyScanner.callPatterns] 对这个调用点的**每一路**取值都拆出了
/// 模式（[PrefKeyCallPatterns.complete]）时才交给键族守卫——拆不出来的（`static final` / 实例字段作
/// 键、键构造函数体里没有字面量……）键族守卫不会报红；只拆出一部分的（键构造函数一路是插值字面量、
/// 另一路是 `o.toString()`），不透明的那一路同样没人查。两种都与参数转发、来源不透明一样算解析
/// 不出。[family] 是 `scanner.callPatterns(path)[call.callOffset]`。
PrefKeyVerdict prefKeyVerdict(
  PrefKeyOrigin origin,
  PrefKeyCallPatterns? family,
) => switch (origin) {
  PrefKeyOrigin.constant => PrefKeyVerdict.named,
  PrefKeyOrigin.dynamicKey when family?.complete ?? false =>
    PrefKeyVerdict.family,
  PrefKeyOrigin.dynamicKey ||
  PrefKeyOrigin.parameter ||
  PrefKeyOrigin.opaque => PrefKeyVerdict.unresolved,
};

/// 读入口（[isPrefReadEntry]）调用点上写死的一处字面量默认值：
/// `getPref(<键>, defaultValue: <字面量>)`，或默认值是第二个位置实参的
/// `prefOf<T>(k, v)` / `getPrefTyped<T>(k, v)`。默认值对账（偏好键守卫「默认值只有一个」）用。
class PrefDefaultLiteral {
  const PrefDefaultLiteral({
    required this.callOffset,
    required this.declaration,
    required this.keyExpression,
    required this.origin,
    required this.keys,
    required this.literal,
  });

  /// 读入口方法名的偏移（与 [DynamicPrefKeyScanner.callPatterns] 的索引同一口径）。
  final int callOffset;

  /// 调用点所在的声明路径（[enclosingDeclarationPath]，如 `Repo.load`）：与文件路径、
  /// 键实参原文一起构成调用点身份。
  final String declaration;

  /// 键实参的原文。
  final String keyExpression;

  /// 键实参的来源。
  final PrefKeyOrigin origin;

  /// [origin] 是 [PrefKeyOrigin.constant] 时解析出的键名，否则为空。
  final List<String> keys;

  /// 默认值字面量的规范写法（布尔 / 数字原文，字符串一律单引号包起来）。
  final String literal;
}

/// [source] 里全部「读入口 + 字面量默认值」调用点。键怎么写都收，连同它的来源
/// （[PrefKeyOrigin]）一起交给调用方判：按「键从哪来、能不能解析出键名」判，不按键实参的
/// 表达式形状筛（成员作键、局部变量转一手、方法调用 / 下标取键都在里面）。
List<PrefDefaultLiteral> prefDefaultLiterals(
  String source, {
  required Map<String, Set<String>> fileConsts,
  required Map<String, Set<String>> globalConsts,
}) {
  final CompilationUnit unit = _parse(source);
  return <PrefDefaultLiteral>[
    for (final MethodInvocation call in _all<MethodInvocation>(unit))
      if (isPrefReadEntry(call.methodName.name))
        if (_defaultLiteralOf(call) case final String literal)
          if (_firstPositional(call) case final Expression keyArg?)
            if (resolvePrefKeyArgument(
                  keyArg,
                  fileConsts: fileConsts,
                  globalConsts: globalConsts,
                )
                case (:final PrefKeyOrigin origin, :final List<String> keys))
              PrefDefaultLiteral(
                callOffset: call.methodName.offset,
                declaration: enclosingDeclarationPath(call),
                keyExpression: keyArg.toSource(),
                origin: origin,
                keys: keys,
                literal: literal,
              ),
  ];
}

/// 读调用 [call] 写死的字面量默认值：恰好两个实参、键是其中第一个位置实参（命名实参写在前面
/// 也一样），默认值是另一个实参——`defaultValue:` 或第二个位置实参，且是布尔 / 数字（含负号）/ 不带插值的字符串字面量。
String? _defaultLiteralOf(MethodInvocation call) {
  final NodeList<Argument> args = call.argumentList.arguments;
  if (args.length != 2) return null;
  // 键是第一个位置实参（[_firstPositional]，同一口径），默认值是另一个实参。
  final int keyIndex = args.indexWhere((Argument a) => a is! NamedArgument);
  if (keyIndex < 0) return null;
  final Expression? defaultArg = switch (args[1 - keyIndex]) {
    final NamedArgument a =>
      a.name.lexeme == 'defaultValue' ? a.argumentExpression : null,
    final Argument a => a.argumentExpression,
  };
  return switch (defaultArg) {
    final Expression e
        when e is BooleanLiteral || e is IntegerLiteral || e is DoubleLiteral =>
      e.toSource(),
    final PrefixExpression e
        when e.operator.lexeme == '-' &&
            (e.operand is IntegerLiteral || e.operand is DoubleLiteral) =>
      e.toSource(),
    SimpleStringLiteral(:final String value) => "'$value'",
    _ => null,
  };
}

/// 偏好读写调用的键实参 [keyArg] 从哪来、解析成哪些键名：
///  - 不带插值的字符串字面量、命名常量（[resolveNamedPrefKey]；本文件的常量别名
///    `static const _k = kFoo;` 顺着初值解析；本文件没有同名声明的标识符按全仓唯一取值的
///    常量解析）→ [PrefKeyOrigin.constant]；
///  - 局部绑定（[_localBindingOf]，作用域由内向外最近的胜出）：局部变量 `final` / `const`
///    且有初值就顺着初值解析（`final String k = kFoo; getPref(k, …)` 等于直接写 `kFoo`；
///    `final String k = kind.prefKey;` 等于直接写 `kind.prefKey`），否则 [PrefKeyOrigin.opaque]；
///    外层函数 / 闭包的形参 → [PrefKeyOrigin.parameter]；for-in 循环变量、模式变量、catch
///    参数 → [PrefKeyOrigin.opaque]；
///  - 插值字面量、调用、解析不成常量的标识符 / 限定名 → [PrefKeyOrigin.dynamicKey]
///    （由 [prefKeyVerdict] 按 [DynamicPrefKeyScanner.callPatterns] 再判拆不拆得出键族）；
///  - 其余（下标、`this.x`、条件表达式……）→ [PrefKeyOrigin.opaque]。
({PrefKeyOrigin origin, List<String> keys}) resolvePrefKeyArgument(
  Expression keyArg, {
  required Map<String, Set<String>> fileConsts,
  required Map<String, Set<String>> globalConsts,
}) {
  const ({PrefKeyOrigin origin, List<String> keys}) opaque = (
    origin: PrefKeyOrigin.opaque,
    keys: <String>[],
  );
  const ({PrefKeyOrigin origin, List<String> keys}) dynamicKey = (
    origin: PrefKeyOrigin.dynamicKey,
    keys: <String>[],
  );
  ({PrefKeyOrigin origin, List<String> keys}) constant(List<String> keys) =>
      (origin: PrefKeyOrigin.constant, keys: keys);

  final CompilationUnit? unit = keyArg.thisOrAncestorOfType<CompilationUnit>();
  final Set<AstNode> visited = <AstNode>{};
  ({PrefKeyOrigin origin, List<String> keys}) resolve(Expression e) {
    if (!visited.add(e)) return opaque;
    switch (e) {
      case ParenthesizedExpression(:final Expression expression):
        return resolve(expression);
      case SimpleStringLiteral(:final String value):
        return constant(<String>[value]);
      case AdjacentStrings(:final String? stringValue):
        return stringValue != null
            ? constant(<String>[stringValue])
            : dynamicKey;
      case StringInterpolation() || MethodInvocation():
        return dynamicKey;
      // 批量写（`setPrefs({k1: v1, k2: v2})`）：每一项都是普通条目、键都解析成常量时，
      // 整个字面量就是这几个常量键；有展开 / `if` / `for` 元素或解析不出的键就不透明。
      // 未解析的语法树上 `isMap` 恒为 false，按元素认：每一项都是 `k: v` 才是 Map。
      case SetOrMapLiteral(:final NodeList<CollectionElement> elements)
          when elements.isNotEmpty:
        final List<String> keys = <String>[];
        for (final CollectionElement element in elements) {
          if (element is! MapLiteralEntry) return opaque;
          final ({PrefKeyOrigin origin, List<String> keys}) key = resolve(
            element.key,
          );
          if (key.origin != PrefKeyOrigin.constant) return opaque;
          keys.addAll(key.keys);
        }
        return keys.isEmpty ? opaque : constant(keys);
      case SimpleIdentifier(:final String name):
        switch (_localBindingOf(e, name)) {
          case _LocalVariable(:final VariableDeclaration declaration):
            return switch (_fixedInitializerOf(declaration)) {
              final Expression init => resolve(init),
              null => opaque,
            };
          case _Parameter():
            return (origin: PrefKeyOrigin.parameter, keys: const <String>[]);
          case _OtherLocal():
            return opaque;
          case null:
            break;
        }
        final Set<String>? fileValues = fileConsts[name];
        if (fileValues != null) return constant(fileValues.toList());
        // 本文件的常量别名（`static const _keyFoo = kFooPref;`）：顺着初值解析。
        final List<VariableDeclaration> sameFile = unit == null
            ? const <VariableDeclaration>[]
            : <VariableDeclaration>[
                for (final VariableDeclaration v in _all<VariableDeclaration>(
                  unit,
                ))
                  if (v.name.lexeme == name && _isMemberOrTopLevel(v)) v,
              ];
        if (sameFile.length == 1 &&
            (sameFile.single.parent! as VariableDeclarationList).isConst &&
            sameFile.single.initializer != null) {
          return resolve(sameFile.single.initializer!);
        }
        // 本文件里没有任何同名声明（字段 / getter / 方法 / 顶层变量）时，它只能是 import 进来的
        // 顶层常量：全仓取值唯一就认（`dictStyleRulesPrefKey` 这类不带 k 前缀的常量）。
        final Set<String>? global = globalConsts[name];
        if (unit != null &&
            !_declaresName(unit, name) &&
            global != null &&
            global.length == 1) {
          return constant(<String>[global.single]);
        }
        final List<String> named = resolveNamedPrefKey(
          name,
          fileConsts: fileConsts,
          globalConsts: globalConsts,
        );
        return named.isNotEmpty ? constant(named) : dynamicKey;
      case PrefixedIdentifier() || PropertyAccess():
        final String? expr = qualifiedName(e);
        if (expr == null || expr.startsWith('this.')) return opaque;
        final List<String> named = resolveNamedPrefKey(
          expr,
          fileConsts: fileConsts,
          globalConsts: globalConsts,
        );
        return named.isNotEmpty ? constant(named) : dynamicKey;
      default:
        return opaque;
    }
  }

  return resolve(keyArg);
}

/// 名字在某个使用点上的最近一层局部绑定（[_localBindingOf]）。
sealed class _LocalBinding {
  const _LocalBinding();
}

/// 局部变量声明（块里的 / 普通 for 循环头里的）。
final class _LocalVariable extends _LocalBinding {
  const _LocalVariable(this.declaration);
  final VariableDeclaration declaration;
}

/// 外层函数 / 方法 / 构造函数 / 闭包的形参。
final class _Parameter extends _LocalBinding {
  const _Parameter();
}

/// 其余局部绑定：for-in 循环变量、模式变量、catch 参数、局部函数名。值来自运行时，
/// 守卫解析不出键名。
final class _OtherLocal extends _LocalBinding {
  const _OtherLocal();
}

/// [use] 处名为 [name] 的最近一层局部绑定：按作用域由内向外逐层找，最近的胜出——
/// 闭包形参遮蔽外层局部变量，for-in 循环变量 / 模式变量 / catch 参数遮蔽同名常量。
/// 没有任何局部绑定（成员、顶层、import 进来的）返回 null。
_LocalBinding? _localBindingOf(AstNode use, String name) {
  bool named(Token? t) => t?.lexeme == name;
  bool patternDeclares(AstNode? pattern) =>
      pattern != null &&
      _all<DeclaredVariablePattern>(
        pattern,
      ).any((DeclaredVariablePattern p) => named(p.name));
  bool paramsDeclare(FormalParameterList? params) =>
      params != null &&
      params.parameters.any((FormalParameter p) => named(p.name));

  // 块 / switch 分支里直接声明的局部名（Dart 的局部作用域是整个块，先用后声明编不过）。
  _LocalBinding? inStatements(NodeList<Statement> statements) {
    for (final Statement st in statements) {
      switch (st) {
        case VariableDeclarationStatement(
          variables: VariableDeclarationList(
            :final NodeList<VariableDeclaration> variables,
          ),
        ):
          for (final VariableDeclaration v in variables) {
            if (named(v.name)) return _LocalVariable(v);
          }
        case FunctionDeclarationStatement(
              :final FunctionDeclaration functionDeclaration,
            )
            when named(functionDeclaration.name):
          return const _OtherLocal();
        case PatternVariableDeclarationStatement(
              :final PatternVariableDeclaration declaration,
            )
            when patternDeclares(declaration.pattern):
          return const _OtherLocal();
        default:
          break;
      }
    }
    return null;
  }

  // for 循环头声明的名字；[child] 是从使用点往上走到循环节点前的那一层。
  _LocalBinding? inLoopParts(ForLoopParts parts, AstNode child) {
    switch (parts) {
      // 循环变量只在循环体里可见，被迭代的表达式里看不到。
      case ForEachPartsWithDeclaration(:final DeclaredIdentifier loopVariable)
          when !identical(child, parts) && named(loopVariable.name):
        return const _OtherLocal();
      case ForEachPartsWithPattern(:final DartPattern pattern)
          when !identical(child, parts) && patternDeclares(pattern):
        return const _OtherLocal();
      case ForPartsWithDeclarations(
        variables: VariableDeclarationList(
          :final NodeList<VariableDeclaration> variables,
        ),
      ):
        for (final VariableDeclaration v in variables) {
          if (named(v.name)) return _LocalVariable(v);
        }
      case ForPartsWithPattern(:final PatternVariableDeclaration variables)
          when patternDeclares(variables.pattern):
        return const _OtherLocal();
      default:
        break;
    }
    return null;
  }

  AstNode child = use;
  for (AstNode? n = use.parent; n != null; child = n, n = n.parent) {
    final _LocalBinding? found = switch (n) {
      Block(:final NodeList<Statement> statements) => inStatements(statements),
      SwitchPatternCase(:final GuardedPattern guardedPattern)
          when patternDeclares(guardedPattern.pattern) =>
        const _OtherLocal(),
      SwitchMember(:final NodeList<Statement> statements) => inStatements(
        statements,
      ),
      SwitchExpressionCase(:final GuardedPattern guardedPattern)
          when patternDeclares(guardedPattern.pattern) =>
        const _OtherLocal(),
      // `if (x case final k)`：模式变量在 guard 与 then 分支里可见，else 分支与被匹配的
      // 表达式里不可见。
      IfStatement(:final CaseClause? caseClause, :final Statement thenStatement)
          when (identical(child, thenStatement) ||
                  identical(child, caseClause)) &&
              patternDeclares(caseClause?.guardedPattern.pattern) =>
        const _OtherLocal(),
      IfElement(
        :final CaseClause? caseClause,
        :final CollectionElement thenElement,
      )
          when (identical(child, thenElement) ||
                  identical(child, caseClause)) &&
              patternDeclares(caseClause?.guardedPattern.pattern) =>
        const _OtherLocal(),
      ForStatement(:final ForLoopParts forLoopParts) => inLoopParts(
        forLoopParts,
        child,
      ),
      ForElement(:final ForLoopParts forLoopParts) => inLoopParts(
        forLoopParts,
        child,
      ),
      CatchClause(
        :final CatchClauseParameter? exceptionParameter,
        :final CatchClauseParameter? stackTraceParameter,
        :final Block body,
      )
          when identical(child, body) &&
              (named(exceptionParameter?.name) ||
                  named(stackTraceParameter?.name)) =>
        const _OtherLocal(),
      FunctionExpression(:final FormalParameterList? parameters)
          when paramsDeclare(parameters) =>
        const _Parameter(),
      MethodDeclaration(:final FormalParameterList? parameters)
          when paramsDeclare(parameters) =>
        const _Parameter(),
      ConstructorDeclaration(:final FormalParameterList parameters)
          when paramsDeclare(parameters) =>
        const _Parameter(),
      _ => null,
    };
    if (found != null) return found;
  }
  return null;
}

/// 名字作为变量取值时绑定到的那条声明（[_variableBindingOf]）。
sealed class _VariableBinding {
  const _VariableBinding();
}

/// 值不会变的变量（`final` / `const` 且带初值）：键就是它的初值。
final class _FinalVariable extends _VariableBinding {
  const _FinalVariable(this.initializer);
  final Expression initializer;
}

/// 值来自运行时或会被重新赋值的绑定（`var` / 非 `final` 的局部变量与字段、`late` 不带初值的、
/// 形参、for-in 循环变量、模式变量、catch 参数）：守卫看不出键是谁。
final class _OpaqueVariable extends _VariableBinding {
  const _OpaqueVariable();
}

/// `final` / `const` 且带初值的变量声明的初值，否则 null。局部变量与字段同一口径
/// （[resolvePrefKeyArgument] 与 [DynamicPrefKeyScanner] 都按它顺着名字取值）。
Expression? _fixedInitializerOf(VariableDeclaration declaration) {
  final AstNode? list = declaration.parent;
  return list is VariableDeclarationList && (list.isFinal || list.isConst)
      ? declaration.initializer
      : null;
}

/// 出现在 [use] 处的裸名字 [name]（不带接收者、不是调用）作为变量时绑定到哪条声明，按 Dart 的
/// 作用域由内向外：
///  1. 局部绑定（[_localBindingOf]）——作用域外的同名局部变量不算；
///  2. 所在类型（类 / mixin / enum / 扩展）声明的同名字段；
///  3. 本文件的同名顶层变量。
/// 找到的变量只有 `final` / `const` 且带初值时是 [_FinalVariable]，其余是 [_OpaqueVariable]。
/// 名字不是本文件可见的变量（getter、方法、import 进来的、继承来的）返回 null。
_VariableBinding? _variableBindingOf(Expression use, String name) {
  if (use is! SimpleIdentifier) return null;
  _VariableBinding of(VariableDeclaration v) =>
      switch (_fixedInitializerOf(v)) {
        final Expression init => _FinalVariable(init),
        null => const _OpaqueVariable(),
      };
  switch (_localBindingOf(use, name)) {
    case _LocalVariable(:final VariableDeclaration declaration):
      return of(declaration);
    case _Parameter() || _OtherLocal():
      return const _OpaqueVariable();
    case null:
      break;
  }
  // 使用点所在的顶层声明：类型声明里先找它自己的字段（Dart 没有嵌套类型，类型声明下的
  // FieldDeclaration 都是它自己的成员）。
  AstNode? top = use;
  while (top != null && top.parent is! CompilationUnit) {
    top = top.parent;
  }
  if (top == null) return null;
  if (top is! FunctionDeclaration && top is! TopLevelVariableDeclaration) {
    // 本类型里同名的是方法 / getter 时它不是变量（由键构造函数那一路处理）。
    if (_all<MethodDeclaration>(
      top,
    ).any((MethodDeclaration m) => m.name.lexeme == name)) {
      return null;
    }
    for (final VariableDeclaration v in _all<VariableDeclaration>(top)) {
      if (v.name.lexeme == name && v.parent?.parent is FieldDeclaration) {
        return of(v);
      }
    }
  }
  final CompilationUnit unit = top.parent! as CompilationUnit;
  for (final CompilationUnitMember d in unit.declarations) {
    if (d is TopLevelVariableDeclaration) {
      for (final VariableDeclaration v in d.variables.variables) {
        if (v.name.lexeme == name) return of(v);
      }
    }
  }
  return null;
}

/// 顶层变量或成员字段（不是函数体里的局部变量）。
bool _isMemberOrTopLevel(VariableDeclaration v) => switch (v.parent?.parent) {
  FieldDeclaration() || TopLevelVariableDeclaration() => true,
  _ => false,
};

/// [node] 所在的声明路径：外层类型名 + 由外到内各层具名函数（方法、构造函数、顶层 /
/// 局部函数、字段 / 顶层变量初值所属的变量名），以 `.` 连接；匿名闭包不进路径。用作调用点
/// 身份的一段，同一声明里的多处调用点由调用方按次数计。
String enclosingDeclarationPath(AstNode node) {
  final List<String> parts = <String>[];
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    final String? part = switch (n) {
      MethodDeclaration(:final Token name, :final bool isSetter) =>
        isSetter ? '${name.lexeme}=' : name.lexeme,
      ConstructorDeclaration(:final Token? name) => name?.lexeme ?? 'new',
      FunctionDeclaration(:final Token name) => name.lexeme,
      VariableDeclaration(:final Token name) when _isMemberOrTopLevel(n) =>
        name.lexeme,
      ClassDeclaration(:final ClassNamePart namePart) =>
        namePart.typeName.lexeme,
      MixinDeclaration(:final Token name) => name.lexeme,
      EnumDeclaration(:final ClassNamePart namePart) =>
        namePart.typeName.lexeme,
      ExtensionTypeDeclaration(:final ClassNamePart namePart) =>
        namePart.typeName.lexeme,
      ExtensionDeclaration(:final Token? name) => name?.lexeme ?? 'extension',
      _ => null,
    };
    if (part != null) parts.add(part);
  }
  return parts.reversed.join('.');
}

/// [unit] 里有名为 [name] 的声明（顶层 / 成员变量、函数、方法、getter）。
bool _declaresName(CompilationUnit unit, String name) =>
    _all<VariableDeclaration>(
      unit,
    ).any((VariableDeclaration v) => v.name.lexeme == name) ||
    _all<FunctionDeclaration>(
      unit,
    ).any((FunctionDeclaration f) => f.name.lexeme == name) ||
    _all<MethodDeclaration>(
      unit,
    ).any((MethodDeclaration m) => m.name.lexeme == name);
