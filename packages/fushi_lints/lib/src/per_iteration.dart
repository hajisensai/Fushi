import 'package:analyzer/dart/ast/ast.dart';

/// 对每个元素各跑一次闭包的方法。
const Set<String> _perElementMethods = <String>{
  'forEach',
  'map',
  'asyncMap',
  'expand',
  'asyncExpand',
};

/// [node] 这处代码在循环里会重复执行：`for` / `for-in` / `while` / `do` 语句的循环体、
/// 条件与更新部分、集合字面量里的 `for` 元素，或传给 `forEach` / `map` / `asyncMap` /
/// `expand` / `asyncExpand` 的闭包。
///
/// 向外找到方法 / 函数声明为止。只执行一次的位置（`for-in` 的被迭代表达式、`for` 的
/// 初始化部分）不算。边界：循环里调的帮手函数内部的代码判不出来（那要跨函数分析）。
bool runsPerIteration(AstNode node) {
  AstNode child = node;
  for (
    AstNode? parent = node.parent;
    parent != null;
    child = parent, parent = parent.parent
  ) {
    switch (parent) {
      case MethodDeclaration():
      case ConstructorDeclaration():
      case FunctionDeclaration(parent: CompilationUnit()):
        return false;
      case ForStatement(:final AstNode body) when identical(child, body):
      case ForElement(:final AstNode body) when identical(child, body):
      case WhileStatement():
      case DoStatement():
        return true;
      case ForParts(:final NodeList<Expression> updaters, :final condition)
          when identical(child, condition) || updaters.contains(child):
        return true;
      case MethodInvocation(:final SimpleIdentifier methodName)
          when child is ArgumentList &&
              _perElementMethods.contains(methodName.name):
        return true;
      default:
    }
  }
  return false;
}
