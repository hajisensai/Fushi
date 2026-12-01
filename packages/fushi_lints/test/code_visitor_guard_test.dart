import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 递归进子节点、会走进文档注释的 analyzer 访问器。
const Set<String> _recursiveVisitors = <String>{
  'RecursiveAstVisitor',
  'GeneralizingAstVisitor',
  'UnifyingAstVisitor',
  'BreadthFirstVisitor',
};

/// 不进文档注释的共享基类（`lib/src/code_visitor.dart`）。
const Set<String> _codeVisitors = <String>{
  'CodeVisitor',
  'CodeGeneralizingVisitor',
};

/// `lib/` 里每个递归访问器都继承 `CodeVisitor` / `CodeGeneralizingVisitor`（不进文档注释）：文档注释里的
/// `[_onEvent]` 是 `CommentReference`，按元素判的访问器走进去会把它当成 tear-off /
/// 构造 / 读写（值流因此曾把事件处理函数的形参判成来源未知，播放意图规则误报）。
/// 按解析出的父类型判，不按类名文本。
void main() {
  test('lib/ 里的递归访问器都继承 CodeVisitor / CodeGeneralizingVisitor', () async {
    final String lib = p.normalize(p.join(Directory.current.path, 'lib'));
    final AnalysisContextCollection collection = AnalysisContextCollection(
      includedPaths: <String>[lib],
    );
    final List<String> offenders = <String>[];
    int checked = 0;
    for (final context in collection.contexts) {
      for (final String path in context.contextRoot.analyzedFiles()) {
        if (!path.endsWith('.dart')) continue;
        final SomeResolvedUnitResult result = await context.currentSession
            .getResolvedUnit(path);
        if (result is! ResolvedUnitResult) continue;
        for (final ClassDeclaration d
            in result.unit.declarations.whereType<ClassDeclaration>()) {
          final ClassElement? c = d.declaredFragment?.element;
          if (c == null) continue;
          final bool recursive = c.allSupertypes.any(
            (InterfaceType t) =>
                _recursiveVisitors.contains(t.element.name) &&
                t.element.library.uri.toString().startsWith(
                  'package:analyzer/',
                ),
          );
          if (!recursive) continue;
          checked++;
          final bool viaCodeVisitor =
              _codeVisitors.contains(c.name) ||
              c.allSupertypes.any(
                (InterfaceType t) =>
                    _codeVisitors.contains(t.element.name) &&
                    t.element.library.uri.toString() ==
                        'package:fushi_lints/src/code_visitor.dart',
              );
          if (!viaCodeVisitor) {
            offenders.add('${p.relative(path, from: lib)}: ${c.name}');
          }
        }
      }
    }
    expect(checked, greaterThan(10), reason: '没找到访问器：解析没生效');
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
