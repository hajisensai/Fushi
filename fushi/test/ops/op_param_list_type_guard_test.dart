// 声明成字符串数组的参数，调用器会把每个元素转成字符串再交给路由。路由自己从 `call.body` 里取那个
// 数组、按对象读元素时，经操作目录 / MCP 来的调用就永远失败，而直连 HTTP 的测试照样绿
// （`game.textproc.set` 的 `pipeline` 就是这样坏掉的）。对象数组用 `OpParam.objectList` 声明。
// tests-for-changes: fushi/lib/src/ops/*
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 裸读但元素确实是字符串的：文件名:参数名。
const Set<String> _readsStrings = <String>{
  'ctl_dictionary_routes.dart:fields',
  'ctl_video_player_routes.dart:fields',
  'ctl_tts_routes.dart:pages',
  'ctl_video_subtitle_fill_routes.dart:bookUids',
};

/// [call] 是 `OpParam.stringList('名字', …)` 时给出名字。命名构造在未解析的语法树里按写法是
/// 「类名.构造名(…)」的调用（带 `const` 时是构造表达式），两种都认。
String? _stringListName(AstNode call) {
  final (String callee, ArgumentList args) = switch (call) {
    MethodInvocation() => (
      '${receiverOf(call)?.toSource()}.${call.methodName.name}',
      call.argumentList,
    ),
    InstanceCreationExpression() => (
      call.constructorName.toSource(),
      call.argumentList,
    ),
    _ => throw ArgumentError.value(call),
  };
  return callee == 'OpParam.stringList'
      ? (args.arguments.first as StringLiteral).stringValue
      : null;
}

void main() {
  test('声明成 stringList 的参数，路由不得从 body 里裸读', () {
    final Map<String, CompilationUnit> units = <String, CompilationUnit>{
      for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
        if (f is File && f.path.endsWith('.dart'))
          f.uri.pathSegments.last: DartSource.file(f.path).unit,
    };
    final Set<String> declared = <String>{
      for (final MapEntry<String, CompilationUnit> e in units.entries)
        if (e.key.startsWith('op_descriptions_'))
          for (final AstNode call in <AstNode>[
            ...nodesOf<MethodInvocation>(e.value),
            ...nodesOf<InstanceCreationExpression>(e.value),
          ])
            ?_stringListName(call),
    };
    expect(declared, isNotEmpty);
    final Set<String> bare = <String>{
      for (final MapEntry<String, CompilationUnit> e in units.entries)
        if (e.key.startsWith('ctl_'))
          for (final IndexExpression read in nodesOf<IndexExpression>(e.value))
            if (_isBody(receiverOf(read)) && read.index is StringLiteral)
              if ((read.index as StringLiteral).stringValue
                  case final String name when declared.contains(name))
                '${e.key}:$name',
    };
    expect(bare.difference(_readsStrings), isEmpty);
    expect(_readsStrings.difference(bare), isEmpty, reason: '登记过期，删掉');
  });
}

/// `body` / `x.body`。
bool _isBody(Expression? target) => switch (target) {
  SimpleIdentifier() => target.name == 'body',
  PrefixedIdentifier() => target.identifier.name == 'body',
  PropertyAccess() => target.propertyName.name == 'body',
  _ => false,
};
