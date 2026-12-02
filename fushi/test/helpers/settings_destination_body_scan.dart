/// 「设置项只声明一次」棘轮（`settings_single_declaration_ratchet_test.dart`）的结构
/// 判据：一份源码里有几处**新给出**的 `SettingsDestination` 自绘正文。
///
/// 纯 Dart，不 import flutter_test。源码用 `package:analyzer` 的 [parseString] 解析成
/// 未解析 AST，按语法树认调用，不按文本猜括号：
///
/// - 计入：构造 `SettingsDestination` 的**每一种**语法入口上的命名实参 `body:` /
///   `bodySearchEntries:`——
///   - `SettingsDestination(…)` / `SettingsDestination.<命名构造器>(…)`（带不带
///     `const` / `new` 都算）；
///   - 类体里的重定向构造 `SettingsDestination.x(…) : this(body: …)`：调用点
///     `SettingsDestination.x(1)` 不带 `body:`，正文是在重定向处给出的；
///   - 子类构造器的 `: super(body: …)`（类本身是 `final class`，库外写不出子类；
///     这里照数是让判据不依赖那个修饰符）。
///
///   以及 [kReplaceBodyMethod] 的每一处引用（数作一处 `body`）：调用
///   `….withReplacedBody(…)` 和 tear-off `base.withReplacedBody` /
///   `f().withReplacedBody` / 类内裸名 `withReplacedBody` 都算——经它给现成
///   destination 换上自绘正文和直接构造一样是新逃生口。这个方法名在仓里唯一，未解析
///   AST 上按名字认它就不会把别的类的 `copyWith(body: …)` 数进来；文档注释里的
///   `[withReplacedBody]` 引用不数。
/// - 不计：只有 `class SettingsDestination { … }` 里 [kReplaceBodyMethod] 那**一个**
///   方法声明的方法体——它把调用方传入的正文和已有字段转交给构造器，真要换正文的
///   一方是它的调用点，上一条已经数它。类体里别的任何构造（另写的 `copyWith` 之类
///   转交 `body` 的副本方法、工厂、静态实例）照数：豁免整个类体会让新增的副本方法
///   定义处与调用点都数不到，棘轮就被绕过了。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

/// 被数的类。
const String kSettingsDestinationClass = 'SettingsDestination';

/// [kSettingsDestinationClass] 上唯一能换正文的副本方法。
const String kReplaceBodyMethod = 'withReplacedBody';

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

  /// 正在访问的类声明名（嵌套只会是类成员里的局部类，取最近一层）。
  String? _enclosingClass;

  /// 正在访问的类声明的直接父类名（没有 `extends` 时为 null）。
  String? _enclosingSuperclass;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final String? outer = _enclosingClass;
    final String? outerSuper = _enclosingSuperclass;
    _enclosingClass = node.namePart.typeName.lexeme;
    _enclosingSuperclass = node.extendsClause?.superclass.name.lexeme;
    super.visitClassDeclaration(node);
    _enclosingClass = outer;
    _enclosingSuperclass = outerSuper;
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    // `SettingsDestination.x(…) : this(body: …)`：正文在重定向处给出。
    if (_enclosingClass == kSettingsDestinationClass) {
      _countIn(node.argumentList);
    }
    super.visitRedirectingConstructorInvocation(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    // `class X extends SettingsDestination { X() : super(body: …); }`。
    if (_enclosingSuperclass == kSettingsDestinationClass) {
      _countIn(node.argumentList);
    }
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    // [kReplaceBodyMethod] 的 tear-off（`base.withReplacedBody` 是
    // PrefixedIdentifier / PropertyAccess 的末段，类内裸名就是它自己）。调用形态
    // 由 [visitMethodInvocation] 数，这里跳过它的 methodName 免得重数；文档注释里
    // 的 `[withReplacedBody]` 引用不是代码。
    if (label == 'body' &&
        node.name == kReplaceBodyMethod &&
        !_isInvokedMethodName(node) &&
        node.thisOrAncestorOfType<Comment>() == null) {
      count++;
    }
    super.visitSimpleIdentifier(node);
  }

  static bool _isInvokedMethodName(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    return parent is MethodInvocation && identical(parent.methodName, node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    // 只豁免类自己的换正文方法这一个方法体（见库注释）。
    if (_enclosingClass == kSettingsDestinationClass &&
        node.name.lexeme == kReplaceBodyMethod) {
      return;
    }
    super.visitMethodDeclaration(node);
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
    final Expression? target = receiverOf(node);
    final String name = node.methodName.name;
    final bool bareConstructor =
        isBareCall(node) && name == kSettingsDestinationClass;
    // 未解析 AST 里 `SettingsDestination.named(…)` 是以类名为 target 的调用。
    final bool namedConstructor =
        target is SimpleIdentifier && target.name == kSettingsDestinationClass;
    if (bareConstructor || namedConstructor) {
      _countIn(node.argumentList);
    }
    if (name == kReplaceBodyMethod && label == 'body') count++;
    super.visitMethodInvocation(node);
  }

  void _countIn(ArgumentList args) {
    for (final Argument a in args.arguments) {
      if (a is NamedArgument && a.name.lexeme == label) count++;
    }
  }
}
