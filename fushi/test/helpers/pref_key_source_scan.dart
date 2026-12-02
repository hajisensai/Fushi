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
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';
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

/// 第一个位置实参（第一个实参是命名实参时为 null）。
Expression? _firstPositional(MethodInvocation m) {
  final NodeList<Argument> args = m.argumentList.arguments;
  if (args.isEmpty || args.first is NamedArgument) return null;
  return args.first.argumentExpression;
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

/// [source] 里偏好读写入口（[_isPrefAccess]）第一参是字符串字面量的键；插值动态键（含 `$`）跳过。
/// 注释里的调用不是 AST 节点，自然不算。
List<String> extractPrefKeyLiterals(String source) => <String>[
  for (final MethodInvocation m in _all<MethodInvocation>(_parse(source)))
    if (_isPrefAccess(m.methodName.name))
      if (_firstPositional(m) case SimpleStringLiteral(
        :final String value,
      ) when !value.contains(r'$'))
        value,
];

/// `const` 字符串声明（类型省略或是 `String`、初值是不带插值 / 转义的单个字面量）：
/// 名字 → 取值集合。
Map<String, Set<String>> extractStringConsts(String source) =>
    stringConstsOf(_parse(source));

Map<String, Set<String>> stringConstsOf(CompilationUnit unit) {
  final Map<String, Set<String>> out = <String, Set<String>>{};
  for (final VariableDeclarationList list in _all<VariableDeclarationList>(
    unit,
  )) {
    if (!list.isConst || !_isPlainStringType(list.type, allowOmitted: true)) {
      continue;
    }
    for (final VariableDeclaration v in list.variables) {
      final Expression? init = v.initializer;
      if (init is! SimpleStringLiteral || init.isMultiline) continue;
      final String lexeme = init.literal.lexeme;
      if (lexeme.contains(r'$') || lexeme.contains(r'\')) continue;
      out.putIfAbsent(v.name.lexeme, () => <String>{}).add(init.value);
    }
  }
  return out;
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

/// 调用点里以命名常量作第一参的键（`getPref(_keyFoo)`、`setPref(Other.key, …)`），解析成
/// 字符串值（[resolveNamedPrefKey]）。
List<String> resolveNamedPrefKeys(
  String source, {
  required Map<String, Set<String>> fileConsts,
  required Map<String, Set<String>> globalConsts,
}) => <String>[
  for (final MethodInvocation m in _all<MethodInvocation>(_parse(source)))
    if (_isPrefAccess(m.methodName.name))
      if (_firstPositional(m) case final Expression arg?)
        if (qualifiedName(arg) case final String expr)
          ...resolveNamedPrefKey(
            expr,
            fileConsts: fileConsts,
            globalConsts: globalConsts,
          ),
];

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
  final String name = expr.split('.').last;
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
///  - 局部变量：本文件里调用点之前最近的一次 `String x = …` 声明的初值。
/// 解析不出任何写死部分的（参数原样转发、字段、`'${base}__$id'`）不产出模式。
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
        final String name = switch (f) {
          FunctionDeclaration() => f.name.lexeme,
          MethodDeclaration() => f.name.lexeme,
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

  /// [patterns] 正在扫的文件里的 `String x = …` 声明（源码顺序）。
  List<VariableDeclaration> _stringLocals = const <VariableDeclaration>[];

  /// 嵌套解析的深度上限（键构造函数套键构造函数）。
  static const int _maxDepth = 4;

  /// 模式（`前缀*后缀`）→ 出现它的文件。
  Map<String, Set<String>> patterns() {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    _sources.forEach((String path, String source) {
      final CompilationUnit unit = _parse(source);
      _stringLocals = <VariableDeclaration>[
        for (final VariableDeclarationList list
            in _all<VariableDeclarationList>(unit))
          if (_isPlainStringType(list.type))
            for (final VariableDeclaration v in list.variables)
              if (v.initializer != null) v,
      ];
      for (final MethodInvocation m in _all<MethodInvocation>(unit)) {
        if (!isPrefLibraryEntry(m.methodName.name)) continue;
        final NodeList<Argument> args = m.argumentList.arguments;
        if (args.isEmpty) continue;
        for (final (String head, String tail) in _affixesOf(
          args.first.argumentExpression,
          path: path,
          before: m.methodName.offset,
          depth: 0,
          // 命名实参（`key: …`）只认字面量，不按名字解析。
          byName: args.first is! NamedArgument,
        )) {
          // 只有后缀时要求它够长：一两个字符的尾巴（`~`、`_`）认不出是哪个键族。
          if (head.isEmpty && tail.length < 4) continue;
          out.putIfAbsent('$head*$tail', () => <String>{}).add(path);
        }
      }
    });
    return out;
  }

  /// [expression] 能拼出的键的（写死前缀, 写死后缀）；解析不出就是空。
  List<(String, String)> _affixesOf(
    Expression expression, {
    required String path,
    required int before,
    required int depth,
    bool byName = true,
  }) {
    if (depth > _maxDepth) return const <(String, String)>[];
    final List<(String, String)> out = <(String, String)>[];
    final List<StringInterpolation> literals = <StringInterpolation>[
      for (final StringInterpolation s in _all<StringInterpolation>(expression))
        if (!_insideInterpolation(s, expression)) s,
    ];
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
        out.add((literalHead, tail));
        continue;
      }
      // 开头就是插值：它是字符串常量或另一个键构造函数时，前缀从那里来。
      final Expression first =
          (elements[holes.first] as InterpolationExpression).expression;
      final String? constant = _constantNamed(first, path);
      if (constant != null) {
        if (holes.length == 1) continue; // 整个字面量是常量，不是动态键
        out.add((constant + text(holes.first + 1), tail));
        continue;
      }
      final List<(String, String)> inner = _affixesOf(
        first,
        path: path,
        before: before,
        depth: depth + 1,
      );
      if (inner.isEmpty && tail.isNotEmpty) out.add(('', tail));
      for (final (String head, _) in inner) {
        if (head.isNotEmpty) out.add((head, tail));
      }
    }
    if (literals.isNotEmpty || !byName) return out;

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
    if (named == null) return out;
    final (String qualified, bool isCall) = named;
    final String name = qualified.split('.').last;
    if (!isCall && !qualified.contains('.')) {
      final Expression? local = _localStringNamed(name, path, before);
      if (local != null) {
        return _affixesOf(local, path: path, before: before, depth: depth + 1);
      }
    }
    for (final Expression body in _buildersNamed(
      name,
      path: path,
      receiver: qualified.contains('.') ? qualified.split('.').first : null,
      isCall: isCall,
    )) {
      out.addAll(
        _affixesOf(body, path: path, before: before, depth: depth + 1),
      );
    }
    return out;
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
    final List<String>? local = _fileBuilders[path]?[name];
    final List<String> global = _globalBuilders[name] ?? const <String>[];
    final List<String> picked = local != null
        ? local
        : receiver == null
        ? (isCall ? global : const <String>[])
        : _typeName.hasMatch(receiver) || global.length == 1
        ? global
        : const <String>[];
    return <Expression>[for (final String code in picked) _bodyNode(code)];
  }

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

  /// 正在扫的文件里位于 [before] 之前、最近的一次 `String name = …` 的初值（[path] 总是
  /// 调用点所在的文件，即 [_stringLocals] 那一份）。
  Expression? _localStringNamed(String name, String path, int before) {
    Expression? found;
    for (final VariableDeclaration v in _stringLocals) {
      if (v.offset >= before) break;
      if (v.name.lexeme == name) found = v.initializer;
    }
    return found;
  }
}
