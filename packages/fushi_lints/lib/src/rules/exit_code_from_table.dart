import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/exit_code_from_table.dart';
import '../ratchet.dart';

/// CLI 的退出码只取 `cli_output.dart` 的表：表外的值变不成 `ExitCode`。
///
/// `ExitCode` 是构造函数私有的 extension type（`implements int`）：静态类型是 int 的值交不进去，
/// 各 CLI 包开着的 `strict-casts` 又堵住了 `dynamic` 的隐式向下转换。剩下的路都是**运行期按类型
/// 认值**——extension type 运行期就是 int，凡是「检查一下是不是 ExitCode」的地方都只查 `is int`，
/// 于是任何 int 都过得去。本规则按已解析的类型（typedef 别名、前缀导入都按解析结果认）把这类
/// 路全部判红，不看文本写法：
/// - [ExitCodeFromTable.typeTest]：`as` / `is` / 模式里的类型 / `on … catch`，被检查的类型任何一层
///   含 `ExitCode`、且被检查的值静态上还不是那个类型（已经是的不会在运行期认值，不算）；
/// - [ExitCodeFromTable.uncheckedInstantiation]：泛型实例化（显式 / 推断一样算）把某个类型形参定成
///   含 `ExitCode` 的类型，而被调方**声明**的值形参里它一处都不当值出现——交出来的 `ExitCode` 不是
///   从 `ExitCode` 类型的入参来的，只能是被调方内部未检查地转出来的（`List<ExitCode>.from(ints)`、
///   `ints.cast<ExitCode>()`、`Set.castFrom<int, ExitCode>(…)`、`ints.whereType<ExitCode>()`，
///   `T id<T>(Object? x) => x as T` 的 `id<ExitCode>(70)` 与按返回类型推断出的 `id(70)`）。
///   当值出现指：直接是值形参的类型（`T x`、`FutureOr<T>`、`Iterable<T>`），或回调的返回位置
///   （`map<T>(T Function(E))`）；只在回调的参数位置不算。构造按**这一个构造**的形参判
///   （`List.from(Iterable elements)` 不收 `E`，`List.filled(n, E fill)` 收）。SDK 的被调方体不可见，
///   同样按签名判（fail-closed），只是省掉的可选形参不算喂值（`fromIterable` / `generate` 省掉回调时
///   按恒等转），点名的空容器构造（`Completer<ExitCode>()`、`StreamController<T>()`、`List<T>.empty()`
///   等，元素以后只能经 `T` 类型的入口写入）不算。
///   `Future.value(kExitOk)`、`then((_) => kExitOk)`、`fold<ExitCode>(kExitOk, …)` 都是拿进
///   `ExitCode` 值，不算；
/// - [ExitCodeFromTable.typeParameterTest]：作用域内「未检查地转成类型形参」——这是上一条里
///   「被调方内部未检查地转」在作用域内的声明处，不论谁来实例化都判。两种写法：对类型形参做
///   运行期检查（`x as T`、`x is T`、`T t` 模式），以及把类型形参交给上一条那种不收它当值的
///   泛型（`<Object?>[y].cast<T>()`、`List<T>.from(ys)`、`Iterable.castFrom<Object?, T>(ys)`、
///   `ys.whereType<T>()`）。所以在签名里另收一个 `T seed` 当幌子（`launder<ExitCode>(kExitOk, 70)`
///   在调用点看是拿进了 `ExitCode` 值）也躲不过：体内那次转换在声明处就判了；
/// - [ExitCodeFromTable.processExit]：`dart:io` 的 `exit(…)` / `exitCode = …` 收的值静态类型不是
///   `ExitCode`（绕过表直接给进程设数字）。
///
/// 不算：类型标注（返回类型 `Future<ExitCode>`、`ExitCode Function(…)` 签名、变量 / 字段 / 形参
/// 的类型）、集合字面量的类型实参（`<ExitCode>[…]`，元素静态检查）——这些都不在运行期认值。
///
/// 边界：被调方声明在作用域**外**（体不在扫描范围）、又特意在签名里多收一个 `T` 当幌子
/// （`T id<T>(Object? x, [T? _])`）再在体内转的，按签名判不出来；作用域外的这种帮手需要专门
/// 写，本仓没有。
class ExitCodeFromTableRule extends RatchetedRule {
  ExitCodeFromTableRule()
    : super(ExitCodeFromTable.ledger, description: '退出码只取 cli_output.dart 的表');

  static const String ruleName = ExitCodeFromTable.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't forge an ExitCode ({0}): {1}",
    correctionMessage:
        'Use a kExit* constant from package:fushi_cli/cli_output.dart (or '
        'CommandIo.fail / usage); parse foreign values at the boundary by '
        'mapping them to table constants.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/exit_code_from_table.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector(context.typeSystem);
    unit.accept(collector);
    return collector.sites;
  }

  /// [type] 是不是 `cli_output.dart` 的 `ExitCode` 本身（typedef 别名解析后一样认）。
  static bool isExitCode(DartType? type) {
    if (type is! InterfaceType) return false;
    final InterfaceElement element = type.element;
    return element is ExtensionTypeElement &&
        element.name == ExitCodeFromTable.exitCodeType &&
        element.library.uri.toString() == ExitCodeFromTable.exitCodeLibrary;
  }

  /// [type] 的任何一层是否满足 [test]（类型实参、函数签名、记录字段、`FutureOr` 都往里看）。
  static bool anyLayer(DartType? type, bool Function(DartType t) test) {
    if (type == null) return false;
    if (test(type)) return true;
    return switch (type) {
      InterfaceType(:final List<DartType> typeArguments) => typeArguments.any(
        (DartType t) => anyLayer(t, test),
      ),
      FunctionType(
        :final DartType returnType,
        :final List<FormalParameterElement> formalParameters,
      ) =>
        anyLayer(returnType, test) ||
            formalParameters.any(
              (FormalParameterElement p) => anyLayer(p.type, test),
            ),
      RecordType() =>
        type.positionalFields.any(
              (RecordTypePositionalField f) => anyLayer(f.type, test),
            ) ||
            type.namedFields.any(
              (RecordTypeNamedField f) => anyLayer(f.type, test),
            ),
      _ => false,
    };
  }

  static bool containsExitCode(DartType? type) => anyLayer(type, isExitCode);

  static bool containsTypeParameter(DartType? type) =>
      anyLayer(type, (DartType t) => t is TypeParameterType);
}

class _Collector extends CodeVisitor {
  _Collector(this.typeSystem);

  final TypeSystem typeSystem;
  final List<RuleSite> sites = <RuleSite>[];

  // ── 运行期类型检查 ──

  @override
  void visitAsExpression(AsExpression node) {
    _typeTest(node.type, node.expression.staticType, '`as`');
    super.visitAsExpression(node);
  }

  @override
  void visitIsExpression(IsExpression node) {
    _typeTest(node.type, node.expression.staticType, '`is` (promotion)');
    super.visitIsExpression(node);
  }

  @override
  void visitCastPattern(CastPattern node) {
    _typeTest(node.type, node.matchedValueType, 'a cast pattern');
    super.visitCastPattern(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    final TypeAnnotation? type = node.type;
    if (type != null) {
      _typeTest(type, node.matchedValueType, 'a typed variable pattern');
    }
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitWildcardPattern(WildcardPattern node) {
    final TypeAnnotation? type = node.type;
    if (type != null) {
      _typeTest(type, node.matchedValueType, 'a typed wildcard pattern');
    }
    super.visitWildcardPattern(node);
  }

  @override
  void visitObjectPattern(ObjectPattern node) {
    _typeTest(node.type, node.matchedValueType, 'an object pattern');
    super.visitObjectPattern(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    final TypeAnnotation? type = node.exceptionType;
    // 被抛出的值静态上没有类型可比：`on` 子句一律是运行期认值。
    if (type != null) _typeTest(type, null, 'an `on` catch clause');
    super.visitCatchClause(node);
  }

  /// 运行期按 [annotation] 认值：值的静态类型 [operand] 已经是它的子类型时不会真的认值，跳过。
  void _typeTest(TypeAnnotation annotation, DartType? operand, String what) {
    final DartType? tested = annotation.type;
    if (tested == null) return;
    if (operand != null && typeSystem.isSubtypeOf(operand, tested)) return;
    if (ExitCodeFromTableRule.containsExitCode(tested)) {
      sites.add(
        RuleSite(
          annotation,
          ExitCodeFromTable.typeTest,
          '$what checks ExitCode at run time, where it is just `is int`, so '
          'any int passes.',
        ),
      );
    } else if (ExitCodeFromTableRule.containsTypeParameter(tested)) {
      sites.add(
        RuleSite(
          annotation,
          ExitCodeFromTable.typeParameterTest,
          '$what checks a type parameter at run time; instantiated with '
          'ExitCode it lets any int through.',
        ),
      );
    }
  }

  // ── 泛型实例化 ──

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _invocation(
      node.methodName.element,
      node.function.staticType,
      node.typeArgumentTypes,
      node.typeArguments,
      node.methodName,
      node.argumentList,
    );
    _processExitCall(node);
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
      node.argumentList,
    );
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitFunctionReference(FunctionReference node) {
    // `ints.cast<ExitCode>`（显式）与 `ExitCode Function(Object?) f = id;`（隐式实例化）。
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
      null,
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
      node.argumentList,
    );
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitConstructorReference(ConstructorReference node) {
    // `List<ExitCode>.from`。
    final DartType? tearOff = node.staticType;
    final NamedType type = node.constructorName.type;
    _construction(
      node.constructorName.element,
      tearOff is FunctionType ? tearOff.returnType : type.type,
      type.typeArguments,
      type,
      null,
    );
    super.visitConstructorReference(node);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    // `List<ExitCode> l = .from(ints);`
    final Element? element = node.constructorName.element;
    _construction(
      element is ConstructorElement ? element : null,
      node.staticType,
      node.typeArguments,
      node.constructorName,
      node.argumentList,
    );
    super.visitDotShorthandConstructorInvocation(node);
  }

  @override
  void visitDotShorthandInvocation(DotShorthandInvocation node) {
    // `Iterable<ExitCode> i = .castFrom(ints);`
    _invocation(
      node.memberName.element,
      node.memberName.staticType,
      node.typeArgumentTypes,
      node.typeArguments,
      node.memberName,
      node.argumentList,
    );
    super.visitDotShorthandInvocation(node);
  }

  /// 泛型函数 / 方法的一次调用或 tear-off：按被调方**声明**的签名判（[element] 解析不到时用
  /// [functionType]，即函数值的泛型类型）。[args] 是调用点的实参（tear-off 为 null）。
  void _invocation(
    Element? element,
    DartType? functionType,
    List<DartType>? actuals,
    TypeArgumentList? explicit,
    AstNode inferredAt,
    ArgumentList? args,
  ) {
    if (element is ExecutableElement) {
      final ExecutableElement declared = element.baseElement;
      _judge(
        declared,
        declared.typeParameters,
        declared.formalParameters,
        actuals,
        explicit,
        inferredAt,
        args,
      );
    } else if (functionType is FunctionType) {
      _judge(
        null,
        functionType.typeParameters,
        functionType.formalParameters,
        actuals,
        explicit,
        inferredAt,
        args,
      );
    }
  }

  /// 泛型类的一次构造 / 构造 tear-off：类型形参是类的，「值形参」只看**这一个构造**的形参——
  /// 构造出来的对象里现成的元素只可能来自它们（`List.from(Iterable elements)` 不收 `E`）。
  void _construction(
    ConstructorElement? constructor,
    DartType? created,
    TypeArgumentList? explicit,
    AstNode inferredAt,
    ArgumentList? args,
  ) {
    if (constructor == null || created is! InterfaceType) return;
    final ConstructorElement declared = constructor.baseElement;
    _judge(
      declared,
      declared.enclosingElement.typeParameters,
      declared.formalParameters,
      created.typeArguments,
      explicit,
      inferredAt,
      args,
    );
  }

  /// 被调方声明的某个类型形参在值形参里一处都不当值出现（交出来的这类值只能是被调方内部
  /// 未检查地转出来的），而调用点给它的实参：
  /// - 含 `ExitCode` → [ExitCodeFromTable.uncheckedInstantiation]（这一次就是伪造）；
  /// - 含作用域内的类型形参（`<Object?>[y].cast<T>()`、`List<T>.from(ys)`、`whereType<T>()`）→
  ///   [ExitCodeFromTable.typeParameterTest]：与 `x as T` 同一判据，在声明处管，不论谁来把 T
  ///   定成 `ExitCode`（外层再拿一个 `T seed` 当幌子也躲不过）。
  ///
  /// [callee] 声明在 SDK（`dart:` 库）时同样按签名判（fail-closed：不认识的 SDK 泛型照判），只有两处
  /// 不同：
  /// - 「当值喂到」只算必填形参与调用点 [args] 真给了的可选形参（tear-off 的 [args] 为 null，只算
  ///   必填）：`Iterable<E>.generate(n)`、`Map<K, V>.fromIterable(xs)` 签名里有返回 `E` / `V` 的
  ///   回调，省掉它时 SDK 按恒等未检查地转；
  /// - [_sdkEmptyContainers] 里点名的构造不判：它们造的是空容器（或只带错误的 future / stream），之后
  ///   的元素只能经 `T` 类型的入口（`complete`、`add`）写进来，没有转换。
  /// 别的 SDK 泛型一律按签名判：`Stream<T>.eventTransformed(source, …)`、
  /// `StreamTransformer<S, T>.fromHandlers()` 里 `T` 只在回调的参数位置，照样报。作用域内的被调方
  /// 照旧按签名判：它们体内的转换另由 `as T` / `is T` 在声明处管。
  void _judge(
    Element? callee,
    List<TypeParameterElement> formals,
    List<FormalParameterElement> params,
    List<DartType>? actuals,
    TypeArgumentList? explicit,
    AstNode inferredAt,
    ArgumentList? args,
  ) {
    if (actuals == null || actuals.length != formals.length) return;
    final bool sdk = callee?.library?.uri.isScheme('dart') ?? false;
    if (sdk && _isSdkEmptyContainer(callee!)) return;
    final Set<Element> supplied = <Element>{
      for (final Argument arg in args?.arguments ?? const <Argument>[])
        ?arg.correspondingParameter?.baseElement,
    };
    bool feeds(FormalParameterElement p, TypeParameterElement formal) =>
        (!sdk || !p.isOptional || supplied.contains(p.baseElement)) &&
        _asValue(p.type, formal);
    for (int i = 0; i < formals.length; i++) {
      final DartType actual = actuals[i];
      final bool forged = ExitCodeFromTableRule.containsExitCode(actual);
      if (!forged && !ExitCodeFromTableRule.containsTypeParameter(actual)) {
        continue;
      }
      final TypeParameterElement formal = formals[i];
      if (params.any((FormalParameterElement p) => feeds(p, formal))) {
        continue;
      }
      final List<TypeAnnotation>? written = explicit?.arguments;
      final bool isWritten = written != null && i < written.length;
      final String where = isWritten ? '' : ' (inferred here)';
      sites.add(
        forged
            ? RuleSite(
                isWritten ? written[i] : inferredAt,
                ExitCodeFromTable.uncheckedInstantiation,
                'the ExitCode type argument$where is not fed by any '
                "ExitCode-typed parameter, so the callee's ExitCode values "
                'come from an unchecked cast.',
              )
            : RuleSite(
                isWritten ? written[i] : inferredAt,
                ExitCodeFromTable.typeParameterTest,
                'the type-parameter type argument$where is not fed by any '
                'parameter of that type, so the callee converts values to it '
                'unchecked; instantiated with ExitCode it lets any int '
                'through.',
              ),
      );
    }
  }

  /// SDK 里造空容器（或只带错误）的构造：`<类>.<构造>`，无名构造写 `new`。造出来的对象里没有现成的
  /// 元素，之后的值只能经 `T` 类型的入口写入，不是转换。只列确认如此的构造——不在表里的 SDK 被调方
  /// 一律按签名判（fail-closed）。
  static const Set<String> _sdkEmptyContainers = <String>{
    'Completer.new',
    'Completer.sync',
    'StreamController.new',
    'StreamController.broadcast',
    'List.empty',
    'Iterable.empty',
    'Stream.empty',
    'Future.error',
    'Stream.error',
    'Set.new',
    'Set.identity',
    'Map.new',
    'Map.identity',
    'HashSet.new',
    'HashSet.identity',
    'LinkedHashSet.new',
    'LinkedHashSet.identity',
    'SplayTreeSet.new',
    'HashMap.new',
    'HashMap.identity',
    'LinkedHashMap.new',
    'LinkedHashMap.identity',
    'SplayTreeMap.new',
    'Queue.new',
    'ListQueue.new',
    'DoubleLinkedQueue.new',
    'Expando.new',
  };

  static bool _isSdkEmptyContainer(Element callee) {
    if (callee is! ConstructorElement) return false;
    final String? name = callee.name;
    final String ctor = name == null || name.isEmpty ? 'new' : name;
    return _sdkEmptyContainers.contains(
      '${callee.enclosingElement.name}.$ctor',
    );
  }

  static bool _sameFormal(TypeParameterElement a, TypeParameterElement b) =>
      a.baseElement == b.baseElement;

  /// [formal] 是否在 [type] 里「当值」出现：函数类型的参数位置（回调的输入）不算，返回位置
  /// （回调的输出）算。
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

  // ── 进程退出码 ──

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Element? setter = node.writeElement;
    if (_isDartIo(setter, 'exitCode')) {
      _processExit(node.rightHandSide, '`exitCode = …`');
    }
    super.visitAssignmentExpression(node);
  }

  void _processExitCall(MethodInvocation node) {
    if (!_isDartIo(node.methodName.element, 'exit')) return;
    final NodeList<Argument> args = node.argumentList.arguments;
    if (args.isNotEmpty) {
      _processExit(args.first.argumentExpression, '`exit(…)`');
    }
  }

  void _processExit(Expression value, String what) {
    if (ExitCodeFromTableRule.isExitCode(value.staticType)) return;
    sites.add(
      RuleSite(
        value,
        ExitCodeFromTable.processExit,
        '$what takes a bare int here, bypassing the exit-code table.',
      ),
    );
  }

  static bool _isDartIo(Element? element, String name) {
    if (element == null) return false;
    final Element target = element is PropertyAccessorElement
        ? element.variable
        : element;
    return target.name == name &&
        target.enclosingElement is LibraryElement &&
        target.library?.uri.toString() == 'dart:io';
  }
}
