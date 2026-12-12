// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/lib/**
// 形状边界的解码回调对传进来的文档取值（PR #4679 复审）。
//
// `parseContract(context, document, parse)` / `parseUntrusted(…)` / `parseRemoteJson(…)`
// （packages/fushi_failures、packages/fushi_engine/lib/sync/remote_json.dart）把 `parse(document)`
// 包在形状边界里：回调对 document 的 `as` / 下标 / 定位访问失败才按契约违约 / 坏数据定型。回调的
// 参数就是 document，静态类型跟着 document 走（`parseContract<D, T>`）。
//
// 不变式：回调**读它的参数**。写成 `(_) => tags['tags']…` 绕回外层变量时，边界包住的是什么全看
// 外层变量碰巧是不是同一份文档；document 传 `null`、真正的取值写在回调里（`(_) { final out =
// b.run(lib); … }`）更是把边界的含义换成了「这段代码」。所以一律红：
//
// - 回调是函数字面量，参数是通配（`_`）或体里没对它取值（下标 / `as` / 成员访问 / 当实参传出 / 交给
//   `switch` 等；只写一句 `reply;`、被内层同名参数 / 局部变量遮蔽、只当成员名 `x.reply` 都不算）；
// - document 是字面量 `null`。
//
// 回调不是函数字面量（tear-off、变量）时它拿到的就是 document，不查。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

final Directory _repo = Directory.current.parent;

/// 形状边界入口（第 3 个位置实参是解码回调，第 2 个是文档）。
const Set<String> _kShapeBoundaries = <String>{
  'parseContract',
  'parseUntrusted',
  'parseRemoteJson',
};

/// 边界自己的定义（它们转手 `parse` / `document`，不是调用方）。
const Set<String> _kDefinitions = <String>{
  'packages/fushi_failures/lib/src/contract_shape.dart',
  'packages/fushi_failures/lib/src/untrusted_shape.dart',
};

Map<String, String> _libSources() {
  final Map<String, String> sources = <String, String>{};
  // app 的 lib 与各包的 lib 走共享语料。
  for (final SourceFile f in productDartSources()) {
    sources[f.path.startsWith('../')
            ? f.path.substring('../'.length)
            : 'fushi/${f.path}'] =
        f.text;
  }
  // 各包的 bin/ 不在共享语料的根里（语料只收 lib），照旧自己列。
  for (final Directory pkg in Directory(
    p.join(_repo.path, 'packages'),
  ).listSync().whereType<Directory>()) {
    final Directory bin = Directory(p.join(pkg.path, 'bin'));
    if (!bin.existsSync()) continue;
    for (final File f in bin.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      sources[p.relative(f.path, from: _repo.path).replaceAll(r'\', '/')] = f
          .readAsStringSync();
    }
  }
  return sources;
}

/// [source] 里违反不变式的调用（`行号: 原因: 调用原文的开头`）。
List<String> _offenders(String source) {
  final CompilationUnit unit = DartSource(source).unit;
  final List<String> out = <String>[];
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    if (!_kShapeBoundaries.contains(call.methodName.name)) continue;
    final List<Expression> positional = <Expression>[
      for (final Argument a in call.argumentList.arguments)
        if (a is! NamedArgument) a.argumentExpression,
    ];
    if (positional.length != 3) continue;
    final String? why = switch ((positional[1], positional[2])) {
      (NullLiteral(), _) => 'document 是 null',
      (_, final FunctionExpression parse) => _ignoresParameter(parse),
      _ => null,
    };
    if (why == null) continue;
    final int line = unit.lineInfo.getLocation(call.offset).lineNumber;
    final String head = call.toSource().split('\n').first;
    out.add('$line: $why: ${head.length > 60 ? head.substring(0, 60) : head}');
  }
  return out;
}

/// 解码回调 [parse] 没读它的参数时给出原因。
String? _ignoresParameter(FunctionExpression parse) {
  final List<FormalParameter> params =
      parse.parameters?.parameters ?? const <FormalParameter>[];
  if (params.length != 1) return '回调不是单参数';
  final String? name = params.single.name?.lexeme;
  if (name == null || RegExp(r'^_+$').hasMatch(name)) return '回调参数是通配';
  final bool reads = nodesOf<SimpleIdentifier>(parse.body).any(
    (SimpleIdentifier id) =>
        id.name == name &&
        _refersToParameter(id, parse, name) &&
        _takesValue(id),
  );
  return reads ? null : '回调体里没对参数 $name 取值';
}

/// [id] 是对 [parse] 的参数 [name] 的引用：不是成员名 / 实参标签，也没被 [parse] 里更内层的
/// 同名参数、局部变量、`catch` 变量、`for` 循环变量遮蔽。
bool _refersToParameter(
  SimpleIdentifier id,
  FunctionExpression parse,
  String name,
) {
  final AstNode? parent = id.parent;
  // `x.name` / `x?.name` / `x.name()` / `f(name: …)` 里的 name 是成员名或标签，不是变量。
  if (parent is PropertyAccess && identical(parent.propertyName, id)) {
    return false;
  }
  if (parent is PrefixedIdentifier && identical(parent.identifier, id)) {
    return false;
  }
  if (parent is MethodInvocation && identical(parent.methodName, id)) {
    return false;
  }
  if (parent is Label) return false;
  bool declares(Iterable<String?> names) => names.contains(name);
  for (AstNode? n = parent; n != null && !identical(n, parse); n = n.parent) {
    switch (n) {
      case FunctionExpression(:final FormalParameterList? parameters):
        if (declares(<String?>[
          for (final FormalParameter f
              in parameters?.parameters ?? const <FormalParameter>[])
            f.name?.lexeme,
        ])) {
          return false;
        }
      case CatchClause(
        :final CatchClauseParameter? exceptionParameter,
        :final CatchClauseParameter? stackTraceParameter,
      ):
        if (declares(<String?>[
          exceptionParameter?.name.lexeme,
          stackTraceParameter?.name.lexeme,
        ])) {
          return false;
        }
      case ForEachPartsWithDeclaration(:final DeclaredIdentifier loopVariable):
        if (loopVariable.name.lexeme == name) return false;
      case Block(:final NodeList<Statement> statements):
        for (final Statement s in statements) {
          if (s.offset >= id.offset) break;
          if (s is VariableDeclarationStatement &&
              declares(<String?>[
                for (final VariableDeclaration v in s.variables.variables)
                  v.name.lexeme,
              ])) {
            return false;
          }
          if (s is FunctionDeclarationStatement &&
              s.functionDeclaration.name.lexeme == name) {
            return false;
          }
        }
      default:
        break;
    }
  }
  return true;
}

/// 对 [id] 做了取值：下标、`as` / `is`、成员访问、`!`、级联、当实参传出、交给 `switch` /
/// 模式 / `for-in`、赋给别的变量、原样返回。只是孤零零写一句 `reply;` 不算。
bool _takesValue(SimpleIdentifier id) {
  final AstNode? parent = id.parent;
  return switch (parent) {
    final IndexExpression i => identical(receiverOf(i), id),
    AsExpression() || IsExpression() => true,
    final PropertyAccess a => identical(receiverOf(a), id),
    PrefixedIdentifier(:final SimpleIdentifier prefix) => identical(prefix, id),
    final MethodInvocation m => identical(receiverOf(m), id),
    PostfixExpression() => true,
    final BinaryExpression b => b.operator.lexeme == '??',
    SpreadElement() => true,
    CascadeExpression(:final Expression target) => identical(target, id),
    ArgumentList() || NamedArgument() => true,
    SwitchExpression() || SwitchStatement() => true,
    PatternVariableDeclaration() || PatternAssignment() => true,
    IfStatement() || IfElement() => true,
    ForEachParts() => true,
    VariableDeclaration(:final Expression? initializer) => identical(
      initializer,
      id,
    ),
    ReturnStatement() || ExpressionFunctionBody() => true,
    _ => false,
  };
}

void main() {
  test('判据自检：通配参数、没对参数取值（只碰一下 / 被同名遮蔽 / 只当成员名）、null 文档红；对参数取值、tear-off 不红', () {
    const String demo = r'''
void f(Map<String, Object?> tags, List<Object?> c, Object? doc) {
  parseContract('a', tags, (Object? _) => tags['x']);
  parseContract('b', tags, (reply) => tags['x']);
  parseContract('c', null, (_) => run());
  parseUntrusted('d', doc, (_) => decode(doc));
  parseRemoteJson('e', doc, (Object? json) => decode(doc));
  parseContract('ok1', tags, (reply) => reply['x']);
  parseContract('ok2', c, (List<Object?> reply) {
    return reply.length > 2 ? reply[2] : null;
  });
  parseUntrusted('ok3', doc, decode);
  other('x', tags, (_) => 1);
  parseContract('f', tags, (reply) {
    reply;
    return tags['x'];
  });
  parseContract('g', tags, (reply) => c.map((reply) => reply).first);
  parseContract('h', tags, (reply) {
    final Object? reply2 = other.reply;
    return tags['x'];
  });
  parseContract('i', tags, (reply) {
    try {
      return tags['x'];
    } catch (reply) {
      return reply;
    }
  });
  parseContract('j', tags, (reply) {
    final Object? reply = tags['x'];
    return reply;
  });
  parseContract('ok4', tags, (reply) => decode(reply));
  parseContract('ok5', tags, (reply) => (reply as Map<String, Object?>)['x']);
  parseContract('ok6', tags, (reply) => switch (reply) {
    {'x': final Object? x} => x,
    _ => null,
  });
  parseContract('ok7', tags, (reply) => c.map((e) => reply[e]).first);
}
''';
    expect(_offenders(demo), <String>[
      "2: 回调参数是通配: parseContract('a', tags, (Object? _) => tags['x'])",
      "3: 回调体里没对参数 reply 取值: parseContract('b', tags, (reply) => tags['x'])",
      "4: document 是 null: parseContract('c', null, (_) => run())",
      "5: 回调参数是通配: parseUntrusted('d', doc, (_) => decode(doc))",
      "6: 回调体里没对参数 json 取值: parseRemoteJson('e', doc, (Object? json) => decode(doc))",
      "13: 回调体里没对参数 reply 取值: parseContract('f', tags, (reply) {reply; return tags['x'];})",
      "17: 回调体里没对参数 reply 取值: parseContract('g', tags, (reply) => c.map((reply) => reply).",
      "18: 回调体里没对参数 reply 取值: parseContract('h', tags, (reply) {final Object? reply2 = oth",
      "22: 回调体里没对参数 reply 取值: parseContract('i', tags, (reply) {try {return tags['x'];} ca",
      "29: 回调体里没对参数 reply 取值: parseContract('j', tags, (reply) {final Object? reply = tags",
    ]);
  });

  test('app 与各包里形状边界的解码回调都对传进来的文档取值', () {
    final Map<String, String> sources = _libSources();
    int calls = 0;
    final List<String> hits = <String>[];
    for (final MapEntry<String, String> e in sources.entries) {
      if (_kDefinitions.contains(e.key)) continue;
      if (!_kShapeBoundaries.any(e.value.contains)) continue;
      calls += RegExp(
        r'\b(?:parseContract|parseUntrusted|parseRemoteJson)\s*(?:<[^>]*>)?\(',
      ).allMatches(e.value).length;
      for (final String hit in _offenders(e.value)) {
        hits.add('${e.key}:$hit');
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '解码回调写成读参数的形式（`(reply) => reply[...]`），文档作为第 2 个实参传进去；'
          '不要传 null 再在回调里自己取数据，也不要用 `_` 绕回外层变量。\n${hits.join('\n')}',
    );
    // 规模哨兵：确实扫到了这些边界的调用点。
    expect(calls, greaterThan(40));
  });
}
