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
// - 回调是函数字面量，参数是通配（`_`）或体里没读它；
// - document 是字面量 `null`。
//
// 回调不是函数字面量（tear-off、变量）时它拿到的就是 document，不查。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart';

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
  final List<Directory> roots = <Directory>[
    Directory(p.join(_repo.path, 'fushi', 'lib')),
    for (final Directory pkg in Directory(
      p.join(_repo.path, 'packages'),
    ).listSync().whereType<Directory>())
      for (final String sub in const <String>['lib', 'bin'])
        Directory(p.join(pkg.path, sub)),
  ];
  for (final Directory root in roots) {
    if (!root.existsSync()) continue;
    for (final File f in root.listSync(recursive: true).whereType<File>()) {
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
  final bool reads = nodesOf<SimpleIdentifier>(
    parse.body,
  ).any((SimpleIdentifier id) => id.name == name);
  return reads ? null : '回调体里没读参数 $name';
}

void main() {
  test('判据自检：通配参数、没读参数、null 文档红；读参数、tear-off 不红', () {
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
}
''';
    expect(_offenders(demo), <String>[
      "2: 回调参数是通配: parseContract('a', tags, (Object? _) => tags['x'])",
      "3: 回调体里没读参数 reply: parseContract('b', tags, (reply) => tags['x'])",
      "4: document 是 null: parseContract('c', null, (_) => run())",
      "5: 回调参数是通配: parseUntrusted('d', doc, (_) => decode(doc))",
      "6: 回调体里没读参数 json: parseRemoteJson('e', doc, (Object? json) => decode(doc))",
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
