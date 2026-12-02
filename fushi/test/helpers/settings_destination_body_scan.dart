/// 「设置项只声明一次」棘轮（`settings_single_declaration_ratchet_test.dart`）的结构
/// 判据：一份源码里有几处**新给出**的 `SettingsDestination` 自绘正文。
///
/// 纯 Dart，不 import flutter_test。源码用 `package:analyzer` 的 [parseString] 解析成
/// 未解析 AST，按语法树认调用，不按文本猜括号：
///
/// - 计入：`SettingsDestination(…)` / `SettingsDestination.<命名构造器>(…)`（带不带
///   `const` / `new` 都算）的命名实参 `body:` / `bodySearchEntries:`；以及任何
///   `….copyWith(…)` 调用的这两个命名实参——`SettingsDestination.copyWith` 能换正文，
///   经它给一个现成 destination 换上自绘正文和直接构造一样是新逃生口（没有类型信息，
///   别的类的 `copyWith(body: …)` 也会被数进来，宁多勿漏：清单与现状相等，多数的那处
///   会当场暴露）。
/// - 不计：写在 `class SettingsDestination { … }` 自己体内的构造——那是类自己的副本
///   方法（`copyWith`）把**已有**字段原样转交给构造器，不声明任何正文；真要换正文的
///   一方是 `copyWith` 的调用点，上一条已经数它。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// 被数的类。
const String kSettingsDestinationClass = 'SettingsDestination';

/// [source] 里以新给出的自绘正文身份出现的命名实参 [label]（`body` /
/// `bodySearchEntries`）有几处。
int settingsDestinationBodyArgCount(String source, String label) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _BodyArgVisitor visitor = _BodyArgVisitor(label);
  unit.accept(visitor);
  return visitor.count;
}

class _BodyArgVisitor extends RecursiveAstVisitor<void> {
  _BodyArgVisitor(this.label);

  final String label;
  int count = 0;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    // 类自己的副本方法只转交已有字段：整棵类体不数（见库注释）。
    if (node.namePart.typeName.lexeme == kSettingsDestinationClass) return;
    super.visitClassDeclaration(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    // `const SettingsDestination(…)` / `SettingsDestination.x(…)` 带关键字时。
    if (node.constructorName.type.name.lexeme == kSettingsDestinationClass) {
      _countIn(node.argumentList);
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Expression? target = node.target;
    final String name = node.methodName.name;
    final bool bareConstructor =
        target == null && name == kSettingsDestinationClass;
    // 未解析 AST 里 `SettingsDestination.named(…)` 是以类名为 target 的调用。
    final bool namedConstructor =
        target is SimpleIdentifier && target.name == kSettingsDestinationClass;
    if (bareConstructor || namedConstructor || name == 'copyWith') {
      _countIn(node.argumentList);
    }
    super.visitMethodInvocation(node);
  }

  void _countIn(ArgumentList args) {
    for (final Expression a in args.arguments) {
      if (a is NamedExpression && a.name.label.name == label) count++;
    }
  }
}
