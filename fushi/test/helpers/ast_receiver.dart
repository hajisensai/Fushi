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
///
/// 构造名同理有个未解析树的坑，一律经 [constructedNameOf] 取，见那里的说明。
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

/// [node]（调用 / 属性访问 / 下标）在**同一条选择子链**里的上一环：`a?.b.c()` 的
/// `c()` 取 `a?.b`。级联段返回 null——级联截断选择子链，`a?.b..c()` 里 `a?.b` 的 `?.`
/// 不会把 `..c()` 一起短路（`a` 为 null 时 `..c()` 照样对 null 求值）。
///
/// 只给「空安全短路沿链传播」这类按链结构判的分析用；问「谁是接收者」一律用
/// [receiverOf]（级联段取级联目标）。
Expression? chainReceiverOf(Expression node) => switch (node) {
  MethodInvocation(:final bool isCascaded) ||
  PropertyAccess(:final bool isCascaded) ||
  IndexExpression(:final bool isCascaded) when isCascaded => null,
  _ => receiverOf(node),
};

/// 构造表达式 [node] 构造的类名与命名构造名（无名构造为 null）。
///
/// 未解析的语法树分不清 `const Radius.circular(8)` 与 `const prefix.Card()`：两者都落成
/// `NamedType(importPrefix: 前段, name: 后段)`、`constructorName.name` 为 null。直接读
/// `constructorName.type.name` 会把前者认成在构造 `circular`，守卫就漏掉一切带
/// `const` / `new` 的命名构造。按 Dart 命名约定消歧：前段是大写开头（允许前导 `_`）的是
/// 类名，否则是 import 前缀。
({String type, String? constructor}) constructedNameOf(
  InstanceCreationExpression node,
) {
  final ConstructorName ctor = node.constructorName;
  final String last = ctor.type.name.lexeme;
  final String? prefix = ctor.type.importPrefix?.name.lexeme;
  if (ctor.name == null && prefix != null && _looksLikeTypeName(prefix)) {
    return (type: prefix, constructor: last);
  }
  return (type: last, constructor: ctor.name?.name);
}

bool _looksLikeTypeName(String name) {
  for (final int unit in name.codeUnits) {
    if (unit == 0x5F || unit == 0x24) continue;
    return unit >= 0x41 && unit <= 0x5A;
  }
  return false;
}
