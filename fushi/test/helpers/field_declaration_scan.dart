/// 字段声明扫描：按语法树找「名为 X 的字段声明成什么类型」，供源码守卫断言缓存 /
/// 表这类字段的声明类型。
///
/// 纯 Dart，不 import flutter_test。源码用 `package:analyzer` 的 [parseString] 解析成
/// **未解析 AST**：字段名与类型各自是语法节点，`dart format` 怎么折行、中间夹不夹注释
/// 都不影响判据；字段名必须是声明里的那个变量本身，别处同名的局部变量、注释、字符串
/// 都不算。类型按 [TypeAnnotation.toSource] 归一（`Map<A,B>` 与 `Map<A, B>` 同形）。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// [source]（一个 Dart 编译单元）里每个名为 [name] 的类 / mixin / 扩展类型字段的声明
/// 类型，按出现顺序。没写类型（`var` / `final x = …`）的记为 `null`。
List<String?> declaredFieldTypes(String source, String name) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _FieldTypeCollector collector = _FieldTypeCollector(name);
  unit.accept(collector);
  return collector.types;
}

class _FieldTypeCollector extends RecursiveAstVisitor<void> {
  _FieldTypeCollector(this.name);

  final String name;
  final List<String?> types = <String?>[];

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    for (final VariableDeclaration variable in node.fields.variables) {
      if (variable.name.lexeme == name) {
        types.add(node.fields.type?.toSource());
      }
    }
    super.visitFieldDeclaration(node);
  }
}
