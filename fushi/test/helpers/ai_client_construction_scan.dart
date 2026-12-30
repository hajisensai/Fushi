/// `AiChatClient` 构造点扫描（`test/ai/ai_chat_client_cancel_binding_guard_test.dart` 与
/// `test/ops/ai_route_guard_test.dart` 用）。
///
/// 纯 Dart（只 import analyzer 的 AST），按未解析的语法树判：注释、字符串里的字样不算。
/// 构造点三种写法：`AiChatClient(…)`（未解析树里是不写接收者的调用）、
/// `new AiChatClient(…)`，以及 tear-off `AiChatClient.new`（工厂的默认值）。命名构造
/// `AiChatClient.unbound` 的两种写法同样算。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

/// 被扫的类名。
const String kAiChatClientClass = 'AiChatClient';

/// 不绑定功能的命名构造（测试连接、互联主机代发）。
const String _kUnbound = 'unbound';

/// 构造参数里的取消信号名（`AiChatClient({Future<void>? cancelled})`）。
const String kAiChatClientCancelArg = 'cancelled';

/// 能把取消信号带进构造的工厂类型（`AiCancellableClientFactory`）。
const String kAiCancellableFactoryType = 'AiCancellableClientFactory';

/// 一个构造点。
final class AiClientConstructionSite {
  const AiClientConstructionSite({
    required this.declaration,
    required this.line,
    required this.bound,
    required this.takesCancelSignal,
    required this.feature,
    required this.unbound,
  });

  /// 所在声明：`类.成员` / 顶层函数名 / 顶层变量名（构造点在闭包里时取外层声明）。
  final String declaration;
  final int line;

  /// 已接上取消信号：调用带非 null 的 `cancelled:`，或 tear-off 是
  /// [kAiCancellableFactoryType] 型形参的 `??` 默认值（调用方经工厂把信号交进来）。
  final bool bound;

  /// 外层任一函数 / 方法 / 闭包的形参里出现了取消（名字或类型含 `cancel`）：这件
  /// 工作明摆着能被取消。
  final bool takesCancelSignal;

  /// `feature:` 实参的原文（如 `AiFeature.agent`）；tear-off 与 [unbound] 没有，为 null。
  final String? feature;

  /// 不绑功能的命名构造 `AiChatClient.unbound`。
  final bool unbound;
}

/// [source] 里全部 `AiChatClient` 构造点。
List<AiClientConstructionSite> scanAiClientConstructions(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _Scan scan = _Scan();
  unit.accept(scan);
  return <AiClientConstructionSite>[
    for (final (AstNode node, bool bound) in scan.hits)
      AiClientConstructionSite(
        declaration: _declarationOf(node),
        line: unit.lineInfo.getLocation(node.offset).lineNumber,
        bound: bound,
        takesCancelSignal: _takesCancelSignal(node),
        feature: _featureOf(node),
        unbound: _isUnbound(node),
      ),
  ];
}

final class _Scan extends RecursiveAstVisitor<void> {
  final List<(AstNode, bool)> hits = <(AstNode, bool)>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // 未解析树里命名构造长成「类名.构造名(…)」的方法调用。
    final bool named =
        node.methodName.name == _kUnbound &&
        receiverOf(node)?.toSource() == kAiChatClientClass;
    if (named ||
        node.methodName.name == kAiChatClientClass && isBareCall(node)) {
      hits.add((node, _passesCancel(node.argumentList)));
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final ConstructorName ctor = node.constructorName;
    if (ctor.type.name.lexeme == kAiChatClientClass) {
      hits.add((node, _passesCancel(node.argumentList)));
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    // 文档注释里的 `[AiChatClient.new]` 也解析成这种节点：不是构造点。
    if (node.prefix.name == kAiChatClientClass &&
        const <String>{'new', _kUnbound}.contains(node.identifier.name) &&
        node.thisOrAncestorOfType<Comment>() == null) {
      hits.add((node, _isCancellableFactoryDefault(node)));
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitConstructorReference(ConstructorReference node) {
    final ConstructorName ctor = node.constructorName;
    if (ctor.type.name.lexeme == kAiChatClientClass &&
        node.thisOrAncestorOfType<Comment>() == null) {
      hits.add((node, _isCancellableFactoryDefault(node)));
    }
    super.visitConstructorReference(node);
  }
}

String? _featureOf(AstNode node) => switch (node) {
  MethodInvocation(:final ArgumentList argumentList) ||
  InstanceCreationExpression(:final ArgumentList argumentList) =>
    argumentList.arguments
        .whereType<NamedArgument>()
        .where((NamedArgument a) => a.name.lexeme == 'feature')
        .firstOrNull
        ?.argumentExpression
        .toSource(),
  _ => null,
};

bool _isUnbound(AstNode node) => switch (node) {
  MethodInvocation() => node.methodName.name == _kUnbound,
  InstanceCreationExpression() => node.constructorName.name?.name == _kUnbound,
  PrefixedIdentifier() => node.identifier.name == _kUnbound,
  ConstructorReference() => node.constructorName.name?.name == _kUnbound,
  _ => false,
};

bool _passesCancel(ArgumentList args) => args.arguments.any(
  (Argument a) =>
      a is NamedArgument &&
      a.name.lexeme == kAiChatClientCancelArg &&
      a.argumentExpression is! NullLiteral,
);

/// tear-off 是 `factory ?? AiChatClient.new` 的右边，`factory` 是外层某个函数 /
/// 构造器的形参、类型写成 [kAiCancellableFactoryType]。
bool _isCancellableFactoryDefault(AstNode tearOff) {
  final AstNode? parent = tearOff.parent;
  if (parent is! BinaryExpression ||
      parent.operator.lexeme != '??' ||
      !identical(parent.rightOperand, tearOff)) {
    return false;
  }
  final Expression left = parent.leftOperand;
  if (left is! SimpleIdentifier) return false;
  for (AstNode? n = parent; n != null; n = n.parent) {
    final FormalParameterList? params = _paramsOf(n);
    if (params == null) continue;
    for (final FormalParameter p in params.parameters) {
      if (p.name?.lexeme != left.name) continue;
      final TypeAnnotation? type = p.type;
      return type is NamedType && type.name.lexeme == kAiCancellableFactoryType;
    }
  }
  return false;
}

FormalParameterList? _paramsOf(AstNode n) => switch (n) {
  FunctionExpression() => n.parameters,
  MethodDeclaration() => n.parameters,
  ConstructorDeclaration() => n.parameters,
  _ => null,
};

bool _takesCancelSignal(AstNode node) {
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    final FormalParameterList? params = _paramsOf(n);
    if (params == null) continue;
    for (final FormalParameter p in params.parameters) {
      if (p.toSource().toLowerCase().contains('cancel')) return true;
    }
  }
  return false;
}

String _declarationOf(AstNode node) {
  String? member;
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    switch (n) {
      case MethodDeclaration():
        member ??= n.name.lexeme;
      case ConstructorDeclaration():
        member ??= n.name?.lexeme ?? 'new';
      case FieldDeclaration():
        member ??= n.fields.variables.first.name.lexeme;
      case FunctionDeclaration() when n.parent is CompilationUnit:
        return n.name.lexeme;
      case TopLevelVariableDeclaration():
        return n.variables.variables.first.name.lexeme;
      default:
        break;
    }
  }
  return '${_ownerOf(node) ?? '?'}.${member ?? '?'}';
}

/// [node] 所在类型声明的名字；顶层声明返回 null。
String? _ownerOf(AstNode node) {
  for (AstNode? p = node.parent; p != null; p = p.parent) {
    switch (p) {
      case ClassDeclaration():
        return p.namePart.typeName.lexeme;
      case MixinDeclaration():
        return p.name.lexeme;
      case EnumDeclaration():
        return p.namePart.typeName.lexeme;
      case ExtensionDeclaration():
        return p.name?.lexeme;
      case ExtensionTypeDeclaration():
        return p.namePart.typeName.lexeme;
      default:
        break;
    }
  }
  return null;
}
