// tests-for-changes: fushi/integration_test/**
// tests-for-changes: fushi/test/**

import 'dart:io';

import 'package:test/test.dart';
import 'package:analyzer/dart/ast/ast.dart';
import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 测试里**按磁盘路径读源码**的那批守卫，路径必须指得到真实文件。
///
/// 由来：#1316 把一批文件从 `fushi/lib/src/` 搬进 `packages/fushi_engine/lib/`。
/// 写成 `import 'package:fushi/src/...'` 的引用一改就编译不过、当场暴露；但
/// 写成 `File('lib/src/...').readAsStringSync()` 的**源码扫描型守卫**不一样——
/// 它在编译期毫无异样，只有真跑到那条用例时才抛 PathNotFoundException。这类
/// 守卫散在各功能目录里（stats / onnx / settings / pages …），按功能域挑定向
/// 测试结构上挑不到，于是一路漏到 CI 的真单测门才炸（`study_session_edit_test`
/// 就是这么红的）。
///
/// 这条守卫把「路径指得到」变成一次性可查的事实：一次搬家之后跑它，比逐个
/// 功能域去猜哪条守卫会踩雷快得多。
///
/// **故意指不到的除外**：有一批守卫断言的正是「这个文件已经被删掉了」
/// （旧设置页、已下线的字幕录制器等），它们的路径本就不该存在。白名单按
/// 断言已删除时，只接受同一条 expect 中直接传入 existsSync() 的写法。
void main() {
  /// 只声明了 File 对象、从没对它 readAsString 的，指不到也不会抛
  /// （那多半是拿来判存在性的）。
  bool neverRead(String source) =>
      !source.contains('readAsStringSync()') &&
      !source.contains('readAsString(') &&
      !source.contains('readAsLinesSync()');

  bool intentionallyAbsent(Expression file) {
    final AstNode? check = file.parent;
    if (check is! MethodInvocation ||
        receiverOf(check) != file ||
        check.methodName.name != 'existsSync') {
      return false;
    }
    final AstNode? args = check.parent;
    if (args is! ArgumentList ||
        args.arguments.length < 2 ||
        args.arguments.first != check) {
      return false;
    }
    final AstNode? parent = args.parent;
    if (parent is! MethodInvocation || parent.methodName.name != 'expect') {
      return false;
    }
    final String matcher = args.arguments[1].toSource();
    return matcher == 'isFalse' || matcher == 'isNot(exists)';
  }

  test('测试里 File(\'lib/src/…\') 读的源码路径都指得到（搬家后别漏改）', () {
    final List<String> offenders = <String>[];
    for (final String root in <String>['test', 'integration_test']) {
      final Directory dir = Directory(root);
      if (!dir.existsSync()) continue;
      for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;

        final String source = File(entity.path).readAsStringSync();
        if (neverRead(source) ||
            !source.contains('lib/src/') ||
            !source.contains('File')) {
          continue;
        }
        final DartSource parsed = DartSource(source);
        for (final Expression file in callsNamed(parsed.unit, 'File')) {
          final ArgumentList? arguments = switch (file) {
            MethodInvocation call when call.methodName.name == 'File' =>
              call.argumentList,
            InstanceCreationExpression call
                when constructedNameOf(call).constructor == null =>
              call.argumentList,
            _ => null,
          };
          if (arguments == null || arguments.arguments.isEmpty) continue;
          final StringLiteral? path = _leadingLiteral(
            arguments.arguments.first,
          );
          if (path == null) continue;
          final String? value = path.stringValue;
          if (value == null ||
              !value.startsWith('lib/src/') ||
              value.endsWith('/')) {
            continue;
          }
          final String rel = value.substring('lib/src/'.length);
          if (File(value).existsSync() || intentionallyAbsent(file)) continue;
          offenders.add(
            '${entity.path.replaceAll(r'\', '/')}  ->  lib/src/$rel',
          );
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些守卫按磁盘路径读源码，但路径指不到文件——多半是某次搬家只改了 import、'
          '漏了这里。编译期看不出来，跑到那条用例才 PathNotFoundException：\n'
          '${offenders.join('\n')}\n'
          '若文件确实搬走了，把路径改成新位置（如 '
          "'../packages/fushi_engine/lib/…'）；"
          '若是断言「已被删除」，让判据显式写成 existsSync(), isFalse。',
    );
  });
}

/// [argument] 最左侧的字符串字面量：`'a'.replaceAll(…)`、`'a' + b` 都从 `'a'` 开头。
StringLiteral? _leadingLiteral(Object argument) => switch (argument) {
  final StringLiteral literal => literal,
  final BinaryExpression e => _leadingLiteral(e.leftOperand),
  final ParenthesizedExpression e => _leadingLiteral(e.expression),
  final Expression e => switch (receiverOf(e)) {
    final Expression receiver => _leadingLiteral(receiver),
    null => null,
  },
  _ => null,
};
