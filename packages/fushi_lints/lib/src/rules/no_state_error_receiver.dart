import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/no_state_error_receiver.dart';
import '../ratchet.dart';

/// 不按 `StateError` 接运行期失败：`on StateError` catch 子句与 `is StateError` 判别都算一处。
///
/// BUG-5724：#4680 把一批运行期状态的抛出点（关库、配置行不在……）从 `throw StateError(…)` 改成类型化异常
/// （`SrsCoreClosedException`、`ProfileNotFoundException`），沿调用链靠 `on StateError` 接住它们的接收方
/// 静默漏接——远程复习关库从 409 变成 500，换背景图时配置行不在整个失败。漏接在编译期、测试期都不报，
/// 只有沿调用链逐个核对才看得出。根因在接收方：`StateError` 是 [Error]（编程错误），用它承载「运行期
/// 状态」这一分支，接收方就绑在了抛出方「恰好抛的是哪种 Error」上。所以只许接具体的异常类型
/// （`implements Exception`，或 `StateError` 的具名子类如 `PrefsNotLoadedError`——那是带名字的契约）。
///
/// 判据按已解析的类型：类型解析到 `dart:core` 的 `StateError` 本身才算；它的子类、同名的别的类不算。
/// 前缀导入（`core.StateError`）、typedef 别名都按解析后的类型认。算作「接收方」的写法：
/// - `on StateError` catch 子句（[StateErrorReceivers.onKind]）；
/// - 按类型判别（[StateErrorReceivers.isKind]）：`is` / `is!`；Dart 3 模式里的对象模式
///   `StateError()`、声明变量模式 `StateError e`、通配模式 `StateError _`（`switch` 语句 / 表达式、
///   `if (x case …)` 都走这三种模式）；类型字面量 `StateError`（`runtimeType == StateError`、
///   `case StateError:` 常量模式）；泛型调用 / 构造 / 构造 tear-off / 点简写构造 / `extends` / `with` /
///   `implements` 父类型 / 扩展覆盖的类型实参是 `StateError`、且对应的类型形参在被调方**声明签名**上处于
///   接收方位置——只出现在回调的参数位置（`future.onError((StateError e, st) => …)`、
///   `guard(() => 1, (StateError e) => 0)`），或根本不当值出现（`whereType<StateError>()`、
///   `const Filter<StateError>()`、`Filter<StateError>.new`）。泛型类按整个类的签名判（构造形参、实例方法
///   形参、实例字段）。显式写出的与推断得出的一样算。
///
/// 不算：构造 / 抛出（`throw StateError(…)`）；类型形参当值出现的泛型使用（生产方：
/// `Box(StateError('x'))`、`Future.value(StateError('x'))`、`List.filled(1, StateError('x'))`、
/// `xs.map((x) => StateError('$x'))`、`xs.fold<StateError>(StateError('a'), (acc, e) => acc)`、
/// `Completer<StateError>()`、`List<StateError>.from(…)`）——它们拿进 / 造出一个 StateError 值，不按类型
/// 挑失败；子类声明（`extends StateError`）、变量 / 字段 / 参数 /
/// 返回值的类型标注（`Catcher<StateError> c;`、`Iterable<StateError> f()`——标注本身不挑失败，真正按
/// 类型挑的那次调用 / 构造另算）、集合字面量的类型实参——这些不按类型挑出失败。
///
/// 只看签名的固有局限：类型形参在签名里当值出现、实际却只用来过滤的（`Guard<StateError>(null)`，
/// `this.fallback` 是 `E?`；`extends` 一个构造收 `E` 值的父类）判成生产方而漏报；类按自己声明的成员判，
/// 继承来的成员不看；函数体里怎么用类型形参（`e is E`）不看。
///
/// 边界：规则管的是「新增接收方」，不能跨库读被调方的函数体，所以判不了「这个 try 体里到底会不会抛
/// StateError」。存量接收方记在账里（`lib/src/ledger/no_state_error_receiver.dart`，每条写明它接的是谁
/// 明写的 StateError）：改抛出类型的人要对着账把那几处一并改接新类型；改完一处账就往下调。
class NoStateErrorReceiver extends RatchetedRule {
  NoStateErrorReceiver()
    : super(StateErrorReceivers.ledger, description: '不按 StateError 接运行期失败');

  static const String ruleName = StateErrorReceivers.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't receive failures as {0}: {1}",
    correctionMessage:
        'Have the thrower throw a typed exception (implements Exception) and '
        'catch that type; StateError is an Error, and a receiver bound to it '
        'silently stops catching once the thrower is typed (BUG-5724).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} receiver(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/no_state_error_receiver.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector();
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitCatchClause(CatchClause node) {
    final TypeAnnotation? type = node.exceptionType;
    if (type != null && _isStateError(type.type)) {
      sites.add(
        RuleSite(
          type,
          StateErrorReceivers.onKind,
          'this stops catching as soon as the thrower switches to a typed '
          'exception.',
        ),
      );
    }
    super.visitCatchClause(node);
  }

  @override
  void visitIsExpression(IsExpression node) {
    if (_isStateError(node.type.type)) {
      sites.add(
        RuleSite(
          node.type,
          StateErrorReceivers.isKind,
          'branching on StateError binds the receiver to which Error the '
          'thrower happens to use.',
        ),
      );
    }
    super.visitIsExpression(node);
  }

  @override
  void visitObjectPattern(ObjectPattern node) {
    _typeTest(node.type, 'matching StateError() in a pattern');
    super.visitObjectPattern(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    final TypeAnnotation? type = node.type;
    if (type != null) _typeTest(type, 'binding a StateError pattern variable');
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitWildcardPattern(WildcardPattern node) {
    final TypeAnnotation? type = node.type;
    if (type != null) _typeTest(type, 'matching StateError _ in a pattern');
    super.visitWildcardPattern(node);
  }

  @override
  void visitTypeLiteral(TypeLiteral node) {
    _typeTest(node.type, 'comparing against the StateError type literal');
    super.visitTypeLiteral(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _invocation(
      node.methodName.element,
      node.function.staticType,
      node.typeArgumentTypes,
      node.typeArguments,
      node.methodName,
    );
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    _invocation(
      node.element,
      node.function.staticType,
      node.typeArgumentTypes,
      node.typeArguments,
      node.function,
    );
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitFunctionReference(FunctionReference node) {
    // `es.whereType<StateError>`（显式）与 `Iterable<StateError> Function() f = es.whereType;`（隐式实例化）。
    final Expression function = node.function;
    final Element? element = switch (function) {
      Identifier(:final Element? element) => element,
      PropertyAccess(:final SimpleIdentifier propertyName) =>
        propertyName.element,
      _ => null,
    };
    _invocation(
      element,
      function.staticType,
      node.typeArgumentTypes,
      node.typeArguments,
      node,
    );
    super.visitFunctionReference(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final NamedType type = node.constructorName.type;
    _construction(
      node.constructorName.element,
      node.staticType,
      type.typeArguments,
      type,
    );
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitConstructorReference(ConstructorReference node) {
    // `Filter<StateError>.new`。
    final DartType? tearOff = node.staticType;
    final NamedType type = node.constructorName.type;
    _construction(
      node.constructorName.element,
      tearOff is FunctionType ? tearOff.returnType : type.type,
      type.typeArguments,
      type,
    );
    super.visitConstructorReference(node);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    // `Filter<StateError> f = .new();`
    final Element? element = node.constructorName.element;
    _construction(
      element is ConstructorElement ? element : null,
      node.staticType,
      node.typeArguments,
      node.constructorName,
    );
    super.visitDotShorthandConstructorInvocation(node);
  }

  @override
  void visitExtendsClause(ExtendsClause node) {
    // `class F extends Filter<StateError>`：按父类的签名判（见 [_classValueTypes]）。
    _supertype(node.superclass);
    super.visitExtendsClause(node);
  }

  @override
  void visitWithClause(WithClause node) {
    node.mixinTypes.forEach(_supertype);
    super.visitWithClause(node);
  }

  @override
  void visitImplementsClause(ImplementsClause node) {
    node.interfaces.forEach(_supertype);
    super.visitImplementsClause(node);
  }

  void _supertype(NamedType supertype) {
    final DartType? type = supertype.type;
    final Element? element = supertype.element;
    if (type is InterfaceType && element is InterfaceElement) {
      _judge(
        element.typeParameters,
        _classValueTypes(element, null),
        type.typeArguments,
        supertype.typeArguments,
        supertype,
      );
    }
  }

  @override
  void visitExtensionOverride(ExtensionOverride node) {
    // `G<StateError>(x).m()`：扩展的「值形参」就是被扩展的那个对象。
    final ExtensionElement element = node.element;
    _judge(
      element.typeParameters,
      <DartType>[element.extendedType],
      node.typeArgumentTypes,
      node.typeArguments,
      node,
    );
    super.visitExtensionOverride(node);
  }

  /// 泛型函数 / 方法的一次调用或 tear-off：按被调方**声明**的签名判（[element] 解析不到时用
  /// [functionType]，即函数值的泛型类型）。
  void _invocation(
    Element? element,
    DartType? functionType,
    List<DartType>? actuals,
    TypeArgumentList? explicit,
    AstNode inferredAt,
  ) {
    final List<TypeParameterElement> formals;
    final List<DartType> params;
    if (element is ExecutableElement) {
      final ExecutableElement declared = element.baseElement;
      formals = declared.typeParameters;
      params = <DartType>[
        for (final FormalParameterElement p in declared.formalParameters)
          p.type,
      ];
    } else if (functionType is FunctionType) {
      formals = functionType.typeParameters;
      params = <DartType>[
        for (final FormalParameterElement p in functionType.formalParameters)
          p.type,
      ];
    } else {
      return;
    }
    _judge(formals, params, actuals, explicit, inferredAt);
  }

  /// 泛型类的一次构造 / 构造 tear-off：类型形参是类的，「值形参」按整个类的签名算（见 [_classValueTypes]）。
  void _construction(
    ConstructorElement? constructor,
    DartType? created,
    TypeArgumentList? explicit,
    AstNode inferredAt,
  ) {
    if (constructor == null || created is! InterfaceType) return;
    final ConstructorElement declared = constructor.baseElement;
    final InterfaceElement owner = declared.enclosingElement;
    _judge(
      owner.typeParameters,
      _classValueTypes(owner, declared),
      created.typeArguments,
      explicit,
      inferredAt,
    );
  }

  /// 泛型类的类型形参「当值收进来」的全部位置：这次用到的构造（[constructor] 为 null 时是全部构造）的
  /// 形参、实例方法的形参、实例字段的类型。`Completer<T>`（`complete(FutureOr<T>?)`）、`List<E>`（`add(E)`）、
  /// `Box<T>`（`final T v`）由此判成生产方；`Filter<E>`（签名里不收 E）、`Pred<E>`（只在回调输入里）是接收方。
  static List<DartType> _classValueTypes(
    InterfaceElement element,
    ConstructorElement? constructor,
  ) => <DartType>[
    for (final ConstructorElement c
        in constructor == null
            ? element.constructors
            : <ConstructorElement>[constructor])
      for (final FormalParameterElement p in c.formalParameters) p.type,
    for (final MethodElement m in element.methods)
      if (!m.isStatic)
        for (final FormalParameterElement p in m.formalParameters) p.type,
    for (final FieldElement f in element.fields)
      if (!f.isStatic) f.type,
  ];

  /// 实参是 `StateError` 的那几个类型形参里，有一个在声明签名上是「接收方位置」就报：
  /// 类型形参**只**出现在回调的参数位置（`onError<E>(… Function(E, StackTrace))`），或根本不出现在值形参里
  /// （纯按类型过滤：`whereType<T>()`、`const Filter<E>()`）。只要它在任何一处当值出现——直接作为值形参类型
  /// （`T x`、`FutureOr<T>`、`E fill`、`this.v`）、回调的返回位置（`map<T>(T Function(E))`）——就是**生产方**：
  /// 拿进 / 造出一个 StateError 值，不按类型挑失败；同时出现在两处（`fold<T>(T initial, T combine(T, E))`）
  /// 也按生产方。
  void _judge(
    List<TypeParameterElement> formals,
    List<DartType> params,
    List<DartType>? actuals,
    TypeArgumentList? explicit,
    AstNode inferredAt,
  ) {
    if (actuals == null || actuals.length != formals.length) return;
    for (int i = 0; i < formals.length; i++) {
      if (!_isStateError(actuals[i])) continue;
      final TypeParameterElement formal = formals[i];
      final bool receives = !params.any((DartType t) => _asValue(t, formal));
      if (!receives) continue;
      final List<TypeAnnotation>? written = explicit?.arguments;
      if (written != null && i < written.length) {
        _typeTest(written[i], 'filtering by the StateError type argument');
        continue;
      }
      sites.add(
        RuleSite(
          inferredAt,
          StateErrorReceivers.isKind,
          'the StateError type argument (inferred here) binds the receiver to '
          'which Error the thrower happens to use.',
        ),
      );
    }
  }

  static bool _sameFormal(TypeParameterElement a, TypeParameterElement b) =>
      a.baseElement == b.baseElement;

  /// [formal] 是否在 [type] 里「当值」出现：函数类型的参数位置（回调的输入）不算，返回位置（回调的输出）算。
  static bool _asValue(DartType type, TypeParameterElement formal) =>
      switch (type) {
        TypeParameterType(:final TypeParameterElement element) => _sameFormal(
          element,
          formal,
        ),
        InterfaceType(:final List<DartType> typeArguments) => typeArguments.any(
          (DartType t) => _asValue(t, formal),
        ),
        FunctionType(:final DartType returnType) => _asValue(
          returnType,
          formal,
        ),
        RecordType() =>
          type.positionalFields.any(
                (RecordTypePositionalField f) => _asValue(f.type, formal),
              ) ||
              type.namedFields.any(
                (RecordTypeNamedField f) => _asValue(f.type, formal),
              ),
        _ => false,
      };

  void _typeTest(TypeAnnotation type, String what) {
    if (!_isStateError(type.type)) return;
    sites.add(
      RuleSite(
        type,
        StateErrorReceivers.isKind,
        '$what binds the receiver to which Error the thrower happens to use.',
      ),
    );
  }

  /// [type] 是不是 `dart:core` 的 `StateError` 本身（不含子类）。
  static bool _isStateError(DartType? type) =>
      type is InterfaceType &&
      type.element.name == 'StateError' &&
      type.element.library.uri.toString() == 'dart:core';
}
