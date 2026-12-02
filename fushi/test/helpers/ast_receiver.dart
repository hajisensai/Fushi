/// 基于 `package:analyzer` 语法树的守卫共用：调用 / 属性访问 / 下标的**接收者**。
///
/// 纯 Dart（只 import analyzer 的 AST），守卫与临时变异脚本共用。
///
/// `MethodInvocation.target` / `PropertyAccess.target` / `IndexExpression.target` 在
/// 级联段里是 null（`backend..pauseTorrent(id)` 的 `pauseTorrent(id)` 段），真正的接收者
/// 是外层 `CascadeExpression.target`。只看 `.target` 的判据会把级联调用当成不写接收者的
/// 裸调用（`x..setTorrentPaused(…)` 被认成顶层 helper），或者漏掉成员调用
/// （`backend..pauseTorrent(id)` 不算绕过）。守卫一律经这里取接收者；
/// `test/build/ast_receiver_guard_test.dart` 钉住 test/ 下的 AST 守卫不再直接读 `.target`。
library;

import 'package:analyzer/dart/ast/ast.dart';

/// [node] 的接收者：调用 / 属性访问 / 下标取 `realTarget`（级联段取级联目标），
/// 级联表达式本身取它的目标；裸调用与别的表达式返回 null。
Expression? receiverOf(Expression node) => switch (node) {
  MethodInvocation() => node.realTarget,
  PropertyAccess() => node.realTarget,
  IndexExpression() => node.realTarget,
  CascadeExpression() => node.target,
  _ => null,
};

/// [call] 是不写接收者的裸调用（顶层函数 / 本类成员 / 局部函数）；级联段
/// （`x..f()`）有接收者，不算。
bool isBareCall(MethodInvocation call) => call.realTarget == null;
