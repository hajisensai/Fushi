import 'package:analyzer/dart/ast/ast.dart';

/// 调用 / 属性访问 / 下标在语法树上**直接子节点**那个接收者位置：级联段
/// （`x..f()` 的 `f()`）里是 null，接收者在外层 `CascadeExpression.target`。
///
/// 只给按树结构走子节点、判「某个子节点是不是在接收者位置」用
/// （`identical(syntacticReceiver(parent), child)`、`syntacticReceiver(n)?.accept(this)`）。
/// 要取**语义上**的接收者（判调用形状、取接收者类型、追接收者的值）一律用
/// `realTarget`：拿 `.target == null` 当「裸调用」、`.target != null` 当「成员调用」，
/// 碰到级联就判反（PR #4783 复审）。`test/code_visitor_guard_test.dart` 钉住 `lib/` 里
/// 除本文件外不直接读这三种节点的 `.target`。
Expression? syntacticReceiver(Expression node) => switch (node) {
  MethodInvocation() => node.target,
  PropertyAccess() => node.target,
  IndexExpression() => node.target,
  _ => null,
};
