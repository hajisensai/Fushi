import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/scope.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';

import '../code_visitor.dart';
import '../generated_source.dart';
import '../syntactic_receiver.dart';

/// 装载状态标记 `LoadState`、`ThrowsUntilLoaded` 与失败类型 `PrefsNotLoadedError` 的
/// 声明库。
final Uri loadStateLibrary = Uri.parse(
  'package:fushi_core/src/prefs/load_state.dart',
);

/// [element] 上类名为 [marker] 的 fushi_core 标记注解的类型（注解常量的静态类型按类名与
/// 声明库认）；没有 = null。显式 getter 的标记在 getter 上，字段的标记在字段上：两边都看。
InterfaceType? markerOn(Element? element, String marker) {
  final Element? base = element?.baseElement;
  final List<Element?> candidates = <Element?>[
    base,
    if (base is PropertyAccessorElement) base.variable,
    if (base is PropertyInducingElement) base.getter,
  ];
  for (final Element? e in candidates) {
    if (e == null) continue;
    for (final ElementAnnotation a in e.metadata.annotations) {
      final DartType? type = a.computeConstantValue()?.type;
      if (type is InterfaceType &&
          type.element.name == marker &&
          type.element.library.uri == loadStateLibrary) {
        return type;
      }
    }
  }
  return null;
}

/// [element] 带不带 `@loadState`（fushi_core 的 `LoadState`）。
bool hasLoadState(Element? element) => markerOn(element, 'LoadState') != null;

/// [element] 带不带 `@throwsUntilLoaded`（fushi_core 的 `ThrowsUntilLoaded`）。
bool hasThrowsMarker(Element? element) =>
    markerOn(element, 'ThrowsUntilLoaded') != null;

/// [element] 带不带 `@failureOutlet`（fushi_core 的 `FailureOutlet`）。
bool hasFailureOutletMarker(Element? element) =>
    markerOn(element, 'FailureOutlet') != null;

/// catch 子句体 [handler] 是不是只把失败交给失败出口：整块只有一句表达式语句（可带
/// `await`），是对带 `@failureOutlet` 成员的调用。只认已解析的 AST（出口的计数在声明处，
/// 见 fushi_core 的 `FailureOutlet`）。
bool handlerHandsToOutlet(Block handler) {
  if (handler.statements.length != 1) return false;
  final Statement statement = handler.statements.single;
  if (statement is! ExpressionStatement) return false;
  Expression e = statement.expression.unParenthesized;
  if (e is AwaitExpression) e = e.expression.unParenthesized;
  final Element? target = switch (e) {
    MethodInvocation(:final SimpleIdentifier methodName) => methodName.element,
    FunctionExpressionInvocation(:final Element? element) => element,
    _ => null,
  };
  return hasFailureOutletMarker(target);
}

/// [type] 是不是 fushi_core 的 `PrefsNotLoadedError`（或它的子类型）。
bool isPrefsNotLoaded(DartType? type) {
  if (type is! InterfaceType) return false;
  bool named(InterfaceType t) =>
      t.element.name == 'PrefsNotLoadedError' &&
      t.element.library.uri == loadStateLibrary;
  return named(type) || type.allSupertypes.any(named);
}

/// riverpod 的库（`ProviderScope` 系列只认从这里解析到的）。
bool isRiverpodLibrary(Uri uri) =>
    uri.isScheme('package') &&
    uri.pathSegments.isNotEmpty &&
    const <String>{
      'riverpod',
      'flutter_riverpod',
      'hooks_riverpod',
    }.contains(uri.pathSegments.first);

/// riverpod 的 `ProviderScope.containerOf`（外部访问器，改不了源码；取不到宿主抛
/// `StateError`）。
bool isContainerOf(Element? element) {
  final Element? e = element?.baseElement;
  if (e is! MethodElement || !e.isStatic) return false;
  final Element? owner = e.enclosingElement;
  return e.name == 'containerOf' &&
      owner is InterfaceElement &&
      owner.name == 'ProviderScope' &&
      isRiverpodLibrary(e.library.uri);
}

/// 按调用图派生的失败种类。各自一套派生：`catch` 接不接得住只看失败类型，与派生结果无关，
/// 所以派生图的边是确定的。
///
/// * [prefs] / [container]：两种「没就绪就抛」——偏好没装载（`PrefsNotLoadedError`）与取不到
///   riverpod 宿主（`ProviderScope.containerOf` 的 `StateError`）。
/// * [runtime]：运行期失败以 `Error` 抛出（BUG-5657）——显式 `throw` 一个不是编程错误的
///   `Error`（[isRuntimeError]），或不可信数据上的强转（[isUntypedOperand]：`dynamic` /
///   `Object` 上的 `as`、`dynamic` 上的 `!`）。只在本仓库的库里派生（[isRepoLibrary]）。
///
/// * [runtimeBeyondShape]：[runtime] 里**不全是**解析层（`parseUntrusted` / `parseContract`）
///   接得住的那几种（[shapeErrorTypes]）的部分——显式抛出的 `Error`、`.first` 的 `StateError`
///   这类。只在判「交给只接一部分 Error 的被调方的闭包里，一次派生调用是不是已被接住」时用
///   （[_coveredDerivedCall]），不单独报告。
enum DerivedFailure {
  prefs,
  container,
  runtime,
  runtimeBeyondShape;

  /// 「没就绪就抛」的两种（ready-check 认的）。
  static const List<DerivedFailure> notLoaded = <DerivedFailure>[
    prefs,
    container,
  ];
}

/// [uri] 是不是本仓库自己的包（`package:fushi` / `package:fushi_*`）：运行期失败只往这里派生
/// （SDK、Flutter 与第三方包的 `Error` 是它们的契约，不在这里改）。
bool isRepoLibrary(Uri uri) =>
    uri.isScheme('package') &&
    uri.pathSegments.isNotEmpty &&
    (uri.pathSegments.first == 'fushi' ||
        uri.pathSegments.first.startsWith('fushi_'));

/// [library] 是不是本仓库**签出里**的手写库：包名是本仓库的（[isRepoLibrary]），源码也不在 pub
/// 缓存里。上游仓库发布、按名字也叫 `fushi_*` 的包（`fushi_asr_core` 等，经 pub / git 依赖进来，
/// 源码在 pub 缓存；或经 patched pub 链进 `.dart_tool/fushi_patched/`，实体在
/// `%LOCALAPPDATA%/fushi/patched-pub/`）是它们自己的契约，与第三方包一样不派生——要改去上游改。
bool isRepoSource(LibraryElement library) {
  if (!isRepoLibrary(library.uri)) return false;
  final String path = library.firstFragment.source.fullName
      .replaceAll('\\', '/')
      .toLowerCase();
  return !path.contains('/pub/cache/') &&
      !path.contains('/.pub-cache/') &&
      !path.contains('/.dart_tool/fushi_patched/') &&
      !path.contains('/fushi/patched-pub/');
}

/// 原生库加载失败的公共基类型 `NativeLibraryUnavailableError` 的声明库。
final Uri nativeLibraryUnavailableLibrary = Uri.parse(
  'package:fushi_failures/src/native_library_unavailable.dart',
);

/// [t] 是不是 fushi_failures 的 `NativeLibraryUnavailableError`（按声明库 + 类名认，不按类名
/// 后缀：运行期状态起名带 `Unavailable` 很自然，按名字认会让它们绕过守卫）。
bool _isNativeLibraryUnavailable(InterfaceType t) =>
    t.element.name == 'NativeLibraryUnavailableError' &&
    t.element.library.uri == nativeLibraryUnavailableLibrary;

/// fushi_failures 的编程错误声明类型（`InvariantError` / `ContractError`）的声明库。
final Uri programmingErrorsLibrary = Uri.parse(
  'package:fushi_failures/src/programming_errors.dart',
);

/// [t] 是不是 fushi_failures 声明的编程错误类型（按声明库 + 类名认）。
bool _isDeclaredProgrammingError(InterfaceType t) =>
    (t.element.name == 'InvariantError' || t.element.name == 'ContractError') &&
    t.element.library.uri == programmingErrorsLibrary;

/// [type] 是不是「运行期失败却以 `Error` 抛出」：`Error` 的子类型，且不是编程错误白名单里的
/// 类型——装载状态（`PrefsNotLoadedError`）、fushi_failures 声明的编程错误（`InvariantError` /
/// `ContractError`）、`UnimplementedError`、`AssertionError`、原生库加载失败
/// （`NativeLibraryUnavailableError` 的子类型：原生库是硬依赖，加载失败落初始化失败屏，见
/// 原生库无回退守卫）。白名单一律按类型（声明库 + 类名）认。其余 `StateError` /
/// `ArgumentError` / `RangeError` / `UnsupportedError` 一律算：表达运行期状态（库不可用、对端
/// 没回、数据不符合预期）的改抛领域 `Exception`，确属编程错误的改抛声明类型。
bool isRuntimeError(DartType? type) {
  if (type is! InterfaceType) return false;
  final List<InterfaceType> chain = <InterfaceType>[
    type,
    ...type.allSupertypes,
  ];
  bool core(InterfaceType t, String name) =>
      t.element.name == name && t.element.library.isDartCore;
  if (!chain.any((InterfaceType t) => core(t, 'Error'))) return false;
  if (isPrefsNotLoaded(type)) return false;
  return !chain.any(
    (InterfaceType t) =>
        core(t, 'UnimplementedError') ||
        core(t, 'AssertionError') ||
        _isNativeLibraryUnavailable(t) ||
        _isDeclaredProgrammingError(t),
  );
}

/// [type] 是不是「没有静态类型担保」的值：`dynamic`，或 `Object` / `Object?`。在它上面
/// `as` 成具体类型（`dynamic` 上还有 `!`），形状不符就是运行期 `TypeError`——不可信数据
/// （`jsonDecode` 结果、`fromJson` 入参、平台通道回包）的典型形状。
bool isUntypedOperand(DartType? type) =>
    type is DynamicType || (type is InterfaceType && type.isDartCoreObject);

/// `as` 的目标 [type] 是不是真的收窄（转成 `dynamic` / `Object?` 不会失败）。
bool _narrows(DartType? type) =>
    type != null &&
    type is! DynamicType &&
    !(type is InterfaceType &&
        type.isDartCoreObject &&
        type.nullabilitySuffix != NullabilitySuffix.none);

/// 结果「在不在」由外部数据决定的 SDK 查找 / 解析：`!` 在它们的结果上，输入不合预期就是运行期
/// `TypeError`（`int.tryParse(s)!`、`re.firstMatch(s)!`）。
const Set<String> _dataLookups = <String>{
  'tryParse',
  'firstMatch',
  'stringMatch',
  'matchAsPrefix',
};

/// 内容由进程外决定的 SDK 映射（`uri.queryParameters`、`Platform.environment`）：键在不在是
/// 外部数据决定的。
const Set<String> _externalMaps = <String>{'queryParameters', 'environment'};

/// [type] 是不是 JSON 形状的映射：值类型没有静态担保（`dynamic` / `Object` / `Object?`）——
/// 解码结果、平台通道回包的典型类型。
bool _jsonShapedMap(DartType? type) =>
    type is InterfaceType &&
    type.element.name == 'Map' &&
    type.element.library.isDartCore &&
    type.typeArguments.length == 2 &&
    isUntypedOperand(type.typeArguments[1]);

/// [type] 是不是 JSON 形状的列表：元素类型没有静态担保（`List<dynamic>` / `List<Object?>`）——
/// 与 [_jsonShapedMap] 对称，元素个数由外部数据决定。
bool _jsonShapedList(DartType? type) =>
    type is InterfaceType &&
    type.element.name == 'List' &&
    type.element.library.isDartCore &&
    type.typeArguments.length == 1 &&
    isUntypedOperand(type.typeArguments.single);

/// `split` 结果经这些 `Iterable` / `List` 变换后，元素个数仍由输入决定（定位访问照样可能越界）。
const Set<String> _shapePreservingCalls = <String>{
  'toList',
  'where',
  'map',
  'skip',
  'take',
  'skipWhile',
  'takeWhile',
  'whereType',
  'cast',
};

/// [node] 是不是**不可信形状上的 SDK 操作**：失败与否取决于外部数据的内容，不合预期时以
/// `Error` 失败（BUG-5657 的隐式半边）。判据是数据的来处，不是操作本身：
/// * `!` 在 `dynamic` 上；在 JSON 形状映射（[_jsonShapedMap]）或进程外映射（[_externalMaps]）
///   的查表结果上；在外部输入的查找 / 解析结果上（[_dataLookups]）；
/// * JSON 形状列表（[_jsonShapedList]，与映射对称）上的定位访问：`[i]`、`.first` / `.last` /
///   `.single`、`elementAt(i)`——元素个数由外部数据决定；
/// * `String.split` 结果上可能越界的定位访问：下标不是字面量 `0` 的 `[i]` / `elementAt(i)`，
///   以及 `.single`（段数由输入决定；`.first` / `.last` / `[0]` 恒有，`split` 至少给一段）。
///   经本函数里**只赋值一次**的局部变量（`final` 或 `var`，[localInit]）转手的、经
///   `toList` / `where` / `map` 一类变换（[_shapePreservingCalls]）的都认。
///
/// **带校验的定位访问不算**（[_dominated] + 段数原子）：同一函数里先判过段数、段数够这次下标的
/// ——`if (parts.length < 20) throw/return …;` 之后的 `parts[19]`、`if (parts.length >= 2)`
/// 分支里的 `parts[1]`、`parts.length > 1 ? parts[1] : null`、`parts.length >= 2 && parts[1] …`；
/// `parts[parts.length - k]` 要求段数 ≥ k。判据只认对**同一个局部变量**的 `length` 与整数
/// 字面量的比较（`isEmpty` / `isNotEmpty` 当 0 / 1），以及条件的 `!` / `&&` / `||` 组合；查不出
/// 段数下界的（变量下标、算出来的界）照算。这样本来就先校验再取的解析函数不用为了迎合规则改写。
///
/// 不认的（有意）：有类型的集合上的一般访问——`l[i]`、`l.first`、`m[k]!`（值有类型的映射）、
/// 没给 `orElse` 的 `firstWhere`。这些集合是本进程按自己的不变式建的（或已经过类型化解析层），
/// 访问失败说明不变式被破坏，是编程错误，收窄的边界就该放它过去（2026-11-30 收窄的本意）；
/// 外部数据要先经类型化解析层收成有类型的值，解析层里的失败抛 `FormatException`。
///
/// [typeOf] 给表达式的静态类型（查不到 = null），[locals] 回答局部变量的指代、写与取值（见
/// [LocalFacts]），[sdkMember] 判一次调用是不是落到 SDK 的成员上（仓库自己的同名方法按体派生，
/// 不在这里认）。
bool isUntrustedShapeOp(
  AstNode node, {
  required DartType? Function(Expression e) typeOf,
  required LocalFacts locals,
  required bool Function(MethodInvocation call) sdkMember,
}) {
  /// [receiver] 的值（任一可能的取值）是不是 `split` 链：局部变量按它的**全部**取值（初始化式
  /// 与之后每一次赋值）追，任意一次是 `split` 链就算——重新赋值不让来源消失。
  bool split(Expression? receiver, [int hops = 0]) {
    final Expression? x = receiver?.unParenthesized;
    if (x == null || hops >= 8) return false;
    if (x is SimpleIdentifier) {
      return locals.values(x).any((Expression v) => split(v, hops + 1));
    }
    if (x is MethodInvocation &&
        _shapePreservingCalls.contains(x.methodName.name) &&
        x.realTarget != null &&
        sdkMember(x)) {
      return split(x.realTarget, hops + 1);
    }
    return x is MethodInvocation &&
        x.methodName.name == 'split' &&
        x.realTarget != null &&
        sdkMember(x);
  }

  bool jsonList(Expression? receiver) =>
      receiver != null && _jsonShapedList(typeOf(receiver));

  bool mayOverrun(Expression index) {
    final Expression i = index.unParenthesized;
    return !(i is IntegerLiteral && i.value == 0);
  }

  /// split 结果上的定位访问 [access]（下标 [index]，`.single` 时为 null）有没有被段数校验护住：
  /// 判段数的必须是**同一个**局部变量（按指代认，不按名字：内层块里同名的新变量不算），且
  /// 它在函数里没有被再写过（判过之后换了值，校验就作废）。
  bool guarded(AstNode access, Expression? receiver, Expression? index) {
    final Expression? r = receiver?.unParenthesized;
    if (r is! SimpleIdentifier || locals.written(r)) return false;
    final int? need = index == null
        ? 1
        : _requiredLength(index.unParenthesized, r, locals);
    return need != null && _dominated(access, _lengthAtLeast(r, need, locals));
  }

  bool externalMap(Expression? target) {
    final Expression? t = target?.unParenthesized;
    final String? name = switch (t) {
      PropertyAccess(:final SimpleIdentifier propertyName) => propertyName.name,
      PrefixedIdentifier(:final SimpleIdentifier identifier) => identifier.name,
      _ => null,
    };
    return name != null && _externalMaps.contains(name);
  }

  const Set<String> positional = <String>{'first', 'last', 'single'};

  switch (node) {
    case PostfixExpression(:final Expression operand)
        when node.operator.lexeme == '!':
      final Expression x = operand.unParenthesized;
      if (x is IndexExpression) {
        final Expression? target = x.realTarget;
        return externalMap(target) ||
            (target != null && _jsonShapedMap(typeOf(target)));
      }
      if (x is MethodInvocation &&
          _dataLookups.contains(x.methodName.name) &&
          sdkMember(x)) {
        return true;
      }
      return typeOf(x) is DynamicType;
    case IndexExpression(:final Expression index):
      final Expression? target = node.realTarget;
      if (jsonList(target)) return !guarded(node, target, index);
      return mayOverrun(index) &&
          split(target) &&
          !guarded(node, target, index);
    case PropertyAccess(:final SimpleIdentifier propertyName)
        when positional.contains(propertyName.name):
      if (jsonList(node.realTarget)) {
        return !guarded(node, node.realTarget, null);
      }
      return propertyName.name == 'single' &&
          split(node.realTarget) &&
          !guarded(node, node.realTarget, null);
    case PrefixedIdentifier(:final SimpleIdentifier identifier)
        when positional.contains(identifier.name):
      if (jsonList(node.prefix)) return !guarded(node, node.prefix, null);
      return identifier.name == 'single' &&
          split(node.prefix) &&
          !guarded(node, node.prefix, null);
    case MethodInvocation(:final SimpleIdentifier methodName)
        when methodName.name == 'elementAt':
      final NodeList<Argument> args = node.argumentList.arguments;
      if (args.length != 1) return false;
      if (jsonList(node.realTarget)) {
        return !guarded(node, node.realTarget, args.single.argumentExpression);
      }
      return mayOverrun(args.single.argumentExpression) &&
          split(node.realTarget) &&
          !guarded(node, node.realTarget, args.single.argumentExpression);
    default:
      return false;
  }
}

/// 下标 [index] 在局部变量 [name] 上要求的最小段数：字面量 `k` → `k + 1`；
/// `name.length - m`（`m` 是正整数字面量）→ `m`；其余查不出 → null。
int? _requiredLength(
  Expression index,
  SimpleIdentifier name,
  LocalFacts locals,
) {
  if (index is IntegerLiteral) {
    final int? v = index.value;
    return v == null ? null : v + 1;
  }
  if (index is BinaryExpression &&
      index.operator.type == TokenType.MINUS &&
      _isLengthOf(index.leftOperand.unParenthesized, name, locals)) {
    final Expression m = index.rightOperand.unParenthesized;
    if (m is IntegerLiteral && (m.value ?? 0) > 0) return m.value;
  }
  return null;
}

/// [e] 是不是 `name.length`（按指代认同一个变量）。
bool _isLengthOf(Expression e, SimpleIdentifier name, LocalFacts locals) =>
    switch (e) {
      PrefixedIdentifier(:final SimpleIdentifier prefix, :final identifier) =>
        identifier.name == 'length' && locals.same(prefix, name),
      PropertyAccess(:final Expression? target, :final propertyName) =>
        target is SimpleIdentifier &&
            propertyName.name == 'length' &&
            locals.same(target, name),
      _ => false,
    };

/// 条件里的一个原子（不是 `!` / `&&` / `||` / 括号）取值为 `holds` 时，能不能推出要的事实。
typedef _Leaf = bool Function(Expression leaf, bool holds);

/// 从 [access] 往外走到函数体，看有没有一处条件支配这次访问、且按 [leaf] 推得出要的事实：
/// `if`（语句与集合字面量里的）的真 / 假分支、条件表达式的两支、`&&` / `||` 的右操作数，以及同一块里前面的
/// `if (不成立) return / throw / continue / break;`。
bool _dominated(AstNode access, _Leaf leaf) {
  AstNode child = access;
  for (AstNode? p = access.parent; p != null; p = p.parent) {
    if (p is FunctionBody && !isInlineClosureBody(p)) return false;
    switch (p) {
      case IfStatement(:final Expression expression):
        if (identical(child, p.thenStatement) &&
            _implies(expression, leaf, holds: true)) {
          return true;
        }
        if (identical(child, p.elseStatement) &&
            _implies(expression, leaf, holds: false)) {
          return true;
        }
      // 集合字面量里的 `if`（`[for (m in xs) if (m['k'] is String) m['k'] as String]`）同理。
      case IfElement(:final Expression expression):
        if (identical(child, p.thenElement) &&
            _implies(expression, leaf, holds: true)) {
          return true;
        }
        if (identical(child, p.elseElement) &&
            _implies(expression, leaf, holds: false)) {
          return true;
        }
      case ConditionalExpression(:final Expression condition):
        if (identical(child, p.thenExpression) &&
            _implies(condition, leaf, holds: true)) {
          return true;
        }
        if (identical(child, p.elseExpression) &&
            _implies(condition, leaf, holds: false)) {
          return true;
        }
      case BinaryExpression(:final Expression leftOperand)
          when identical(child, p.rightOperand):
        final TokenType op = p.operator.type;
        if (op == TokenType.AMPERSAND_AMPERSAND &&
            _implies(leftOperand, leaf, holds: true)) {
          return true;
        }
        if (op == TokenType.BAR_BAR &&
            _implies(leftOperand, leaf, holds: false)) {
          return true;
        }
      case Block(:final NodeList<Statement> statements):
        for (final Statement s in statements) {
          if (identical(s, child)) break;
          // `if (不成立) return / throw / continue / break;`：走到后面就说明成立。
          if (s is IfStatement &&
              s.elseStatement == null &&
              _exits(s.thenStatement) &&
              _implies(s.expression, leaf, holds: false)) {
            return true;
          }
        }
      default:
        break;
    }
    child = p;
  }
  return false;
}

/// [s] 是不是一定不会正常走完（`return` / `throw` / `continue` / `break`，或含这样一条顶层
/// 语句的块）。
bool _exits(Statement s) => switch (s) {
  ReturnStatement() || ContinueStatement() || BreakStatement() => true,
  ExpressionStatement(:final Expression expression) =>
    expression is ThrowExpression || expression is RethrowExpression,
  Block(:final NodeList<Statement> statements) => statements.any(_exits),
  _ => false,
};

/// 条件 [cond] 取值为 [holds] 时，按 [leaf] 能不能推出要的事实（穿过 `!` / `&&` / `||` /
/// 括号）。
bool _implies(Expression cond, _Leaf leaf, {required bool holds}) {
  final Expression c = cond.unParenthesized;
  if (c is PrefixExpression && c.operator.type == TokenType.BANG) {
    return _implies(c.operand, leaf, holds: !holds);
  }
  if (c is BinaryExpression) {
    final TokenType op = c.operator.type;
    if (op == TokenType.AMPERSAND_AMPERSAND) {
      // A && B 为真 ⇒ A、B 都真；为假推不出哪一边。
      return holds &&
          (_implies(c.leftOperand, leaf, holds: true) ||
              _implies(c.rightOperand, leaf, holds: true));
    }
    if (op == TokenType.BAR_BAR) {
      // A || B 为假 ⇒ A、B 都假；为真推不出哪一边。
      return !holds &&
          (_implies(c.leftOperand, leaf, holds: false) ||
              _implies(c.rightOperand, leaf, holds: false));
    }
  }
  return leaf(c, holds);
}

/// 段数原子：`name.length OP N` / `N OP name.length`、`name.isEmpty` / `name.isNotEmpty` 取值
/// 为 [holds] 时推得出 `name.length >= need`。
_Leaf _lengthAtLeast(SimpleIdentifier name, int need, LocalFacts locals) =>
    (Expression c, bool holds) {
      if (c is BinaryExpression) {
        final int? atLeast = _lengthLowerBound(c, name, locals, holds: holds);
        return atLeast != null && atLeast >= need;
      }
      final String? flag = switch (c) {
        PrefixedIdentifier(:final SimpleIdentifier prefix, :final identifier)
            when locals.same(prefix, name) =>
          identifier.name,
        PropertyAccess(:final Expression? target, :final propertyName)
            when target is SimpleIdentifier && locals.same(target, name) =>
          propertyName.name,
        _ => null,
      };
      // isNotEmpty 为真 / isEmpty 为假 ⇒ 至少 1 段。
      return need <= 1 &&
          ((flag == 'isNotEmpty' && holds) || (flag == 'isEmpty' && !holds));
    };

/// 判型原子：`E is T`（取真）/ `E is! T`（取假）推得出 [subject] 是 [type]——`E` 与 [subject]
/// 是同一段只读取值（局部变量 / 形参上的字面量键下标、属性链：形状按源码比，根上的名字按
/// 指代认同一个变量，且这个变量在函数里没被再写过），`T` 与 [type] 同名（忽略 `?`：
/// `is String` 之后 `as String?` 也安全）。
_Leaf _isA(Expression subject, TypeAnnotation type, LocalFacts locals) {
  final String want = _bareType(type);
  final String? what = _stableSource(subject);
  final SimpleIdentifier? root = _rootName(subject);
  if (what == null || (root != null && locals.written(root))) {
    return (Expression c, bool holds) => false;
  }
  return (Expression c, bool holds) {
    if (c is! IsExpression ||
        holds != (c.notOperator == null) ||
        _stableSource(c.expression) != what ||
        _bareType(c.type) != want) {
      return false;
    }
    final SimpleIdentifier? other = _rootName(c.expression);
    return root == null || (other != null && locals.same(root, other));
  };
}

/// 一段只读取值（[_stableSource]）根上的名字（`m['k'].x` 的 `m`；`this.x` 没有）。
SimpleIdentifier? _rootName(Expression e) => switch (e.unParenthesized) {
  final SimpleIdentifier x => x,
  PrefixedIdentifier(:final SimpleIdentifier prefix) => prefix,
  PropertyAccess(:final Expression? target) when target != null => _rootName(
    target,
  ),
  IndexExpression(:final Expression? target) when target != null => _rootName(
    target,
  ),
  PostfixExpression(:final Expression operand) => _rootName(operand),
  _ => null,
};

String _bareType(TypeAnnotation t) {
  final String s = t.toSource();
  return s.endsWith('?') ? s.substring(0, s.length - 1) : s;
}

/// [e] 是不是一段只读取值（局部变量 / 形参、字面量键 / 下标的查表、属性链），是就给它的
/// 源码（比对用）；有调用、赋值这类副作用或每次可能不同的，给 null。
String? _stableSource(Expression e) {
  bool stable(Expression x) => switch (x.unParenthesized) {
    SimpleIdentifier() || ThisExpression() => true,
    PrefixedIdentifier() => true,
    PropertyAccess(:final Expression? target) =>
      target != null && stable(target),
    IndexExpression(:final Expression? target, :final Expression index) =>
      target != null &&
          stable(target) &&
          (index is SimpleStringLiteral || index is IntegerLiteral),
    PostfixExpression(:final Expression operand, :final operator)
        when operator.lexeme == '!' =>
      stable(operand),
    _ => false,
  };
  return stable(e) ? e.unParenthesized.toSource() : null;
}

/// 带校验的强转：[node]（`E as T`）被同一函数里的 `E is T` 判型支配（见 [_isA]）——判过型再转的
/// 解码写法（`m['t'] is String ? m['t'] as String : null`、`if (raw is! Map || raw['n'] is!
/// String) return null;` 之后的 `raw['n'] as String`）不会失败，不算来源。
bool _typeChecked(AsExpression node, LocalFacts locals) =>
    _dominated(node, _isA(node.expression, node.type, locals));

/// 比较 [c]（`name.length OP N` 或 `N OP name.length`）取值为 [holds] 时 `name.length` 的下界。
int? _lengthLowerBound(
  BinaryExpression c,
  SimpleIdentifier name,
  LocalFacts locals, {
  required bool holds,
}) {
  TokenType op = c.operator.type;
  final Expression l = c.leftOperand.unParenthesized;
  final Expression r = c.rightOperand.unParenthesized;
  final int? n;
  if (_isLengthOf(l, name, locals) && r is IntegerLiteral) {
    n = r.value;
  } else if (_isLengthOf(r, name, locals) && l is IntegerLiteral) {
    n = l.value;
    // 翻成 `length OP' N`。
    op = switch (op) {
      TokenType.LT => TokenType.GT,
      TokenType.LT_EQ => TokenType.GT_EQ,
      TokenType.GT => TokenType.LT,
      TokenType.GT_EQ => TokenType.LT_EQ,
      _ => op,
    };
  } else {
    return null;
  }
  if (n == null) return null;
  if (!holds) {
    // 条件为假：取反。
    op = switch (op) {
      TokenType.LT => TokenType.GT_EQ,
      TokenType.LT_EQ => TokenType.GT,
      TokenType.GT => TokenType.LT_EQ,
      TokenType.GT_EQ => TokenType.LT,
      TokenType.EQ_EQ => TokenType.BANG_EQ,
      TokenType.BANG_EQ => TokenType.EQ_EQ,
      _ => op,
    };
  }
  return switch (op) {
    TokenType.GT_EQ || TokenType.EQ_EQ => n,
    TokenType.GT => n + 1,
    _ => null,
  };
}

/// 局部变量的事实：两处名字是不是同一个变量、变量在函数里有没有被再写过、它可能取到的全部值。
/// 已解析的 AST 按元素认（[ResolvedLocalFacts]），只有语法树的世界按词法作用域解析到声明
/// 节点认（[SyntacticLocalFacts]）。判据只认**指代**，不按名字字符串比：内层块里同名的新变量
/// 不是同一个。
abstract interface class LocalFacts {
  /// [a] 与 [b] 指的是不是同一个变量（查不出指代的一律不是）。
  bool same(SimpleIdentifier a, SimpleIdentifier b);

  /// [x] 指的局部变量 / 形参在它所在的函数体里有没有被赋值（声明的初始化式除外）。字段、
  /// getter、顶层变量不归这里管，给 false（它们的读是属性读取，判型守卫照旧按源码形状认）。
  bool written(SimpleIdentifier x);

  /// [x] 指的局部变量可能取到的全部值：初始化式与函数体里每一次 `=` 赋值的右边；不是局部
  /// 变量给空。
  Iterable<Expression> values(SimpleIdentifier x);
}

/// [LocalFacts] 的已解析实现：按 [Element] 认。
final class ResolvedLocalFacts implements LocalFacts {
  const ResolvedLocalFacts();

  @override
  bool same(SimpleIdentifier a, SimpleIdentifier b) {
    final Element? e = a.element;
    return e != null && e == b.element;
  }

  @override
  bool written(SimpleIdentifier x) {
    final Element? e = x.element;
    if (e is! LocalVariableElement && e is! FormalParameterElement) {
      return false;
    }
    bool hit = false;
    _bodyAround(x)?.accept(
      _LocalDeclarationFinder(
        (VariableDeclaration _) {},
        onWrite: (SimpleIdentifier target, Expression? _) {
          if (target.element == e) hit = true;
        },
      ),
    );
    return hit;
  }

  @override
  Iterable<Expression> values(SimpleIdentifier x) {
    final Element? e = x.element;
    if (e is! LocalVariableElement) return const <Expression>[];
    final List<Expression> out = <Expression>[];
    _bodyAround(x)?.accept(
      _LocalDeclarationFinder(
        (VariableDeclaration d) {
          final Expression? init = d.initializer;
          if (init != null && d.declaredFragment?.element == e) out.add(init);
        },
        onWrite: (SimpleIdentifier target, Expression? value) {
          if (value != null && target.element == e) out.add(value);
        },
      ),
    );
    return out;
  }
}

FunctionBody? _bodyAround(AstNode node) {
  for (AstNode? p = node; p != null; p = p.parent) {
    if (p is FunctionBody && !isInlineClosureBody(p)) return p;
  }
  return null;
}

/// 语法树世界的 [LocalFacts]：[declarationOf] 把名字按词法作用域解析到局部声明节点。按声明
/// 节点认同一个变量；写与取值在声明所在函数体里找、再解析回同一个声明。
final class SyntacticLocalFacts implements LocalFacts {
  const SyntacticLocalFacts(this.declarationOf);

  /// 名字 → 它的局部声明节点（不是局部 / 查不到 = null）。
  final AstNode? Function(SimpleIdentifier name) declarationOf;

  @override
  bool same(SimpleIdentifier a, SimpleIdentifier b) {
    final AstNode? d = declarationOf(a);
    return d != null && identical(d, declarationOf(b));
  }

  @override
  bool written(SimpleIdentifier x) {
    final AstNode? d = declarationOf(x);
    if (d == null) return false;
    if (d is VariableDeclaration) {
      final AstNode? list = d.parent;
      if (list is VariableDeclarationList && list.isFinal) return false;
    }
    bool hit = false;
    _bodyAround(d)?.accept(
      _LocalDeclarationFinder(
        (VariableDeclaration _) {},
        onWrite: (SimpleIdentifier target, Expression? _) {
          if (identical(declarationOf(target), d)) hit = true;
        },
      ),
    );
    return hit;
  }

  @override
  Iterable<Expression> values(SimpleIdentifier x) {
    final AstNode? d = declarationOf(x);
    if (d is! VariableDeclaration) return const <Expression>[];
    final List<Expression> out = <Expression>[?d.initializer];
    _bodyAround(d)?.accept(
      _LocalDeclarationFinder(
        (VariableDeclaration _) {},
        onWrite: (SimpleIdentifier target, Expression? value) {
          if (value != null && identical(declarationOf(target), d)) {
            out.add(value);
          }
        },
      ),
    );
    return out;
  }
}

class _LocalDeclarationFinder extends CodeVisitor {
  _LocalDeclarationFinder(this.onDeclaration, {this.onWrite});

  final void Function(VariableDeclaration d) onDeclaration;

  /// 对一个简单名字的写（赋值的左边、`++` / `--` 的操作数）；[value] 是普通赋值 `=` 的
  /// 右边（复合赋值、`??=`、自增自减给 null）。
  final void Function(SimpleIdentifier target, Expression? value)? onWrite;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    onDeclaration(node);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    if (lhs is SimpleIdentifier) {
      onWrite?.call(
        lhs,
        node.operator.type == TokenType.EQ ? node.rightHandSide : null,
      );
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    final Expression x = node.operand;
    if (x is SimpleIdentifier && node.operator.lexeme != '!') {
      onWrite?.call(x, null);
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final Expression x = node.operand;
    final String op = node.operator.lexeme;
    if (x is SimpleIdentifier && (op == '++' || op == '--')) {
      onWrite?.call(x, null);
    }
    super.visitPrefixExpression(node);
  }
}

/// 已解析的调用 [call] 是不是落到 SDK（`dart:*`）的成员上。
bool resolvedSdkMember(MethodInvocation call) =>
    call.methodName.element?.library?.uri.isScheme('dart') ?? false;

/// SDK 里在调用处**同步**执行回调的成员名（声明库须是 `dart:core` / `dart:collection`，见
/// [syncCallbackCallee]）：集合的遍历 / 归约 / 查找 / 排序 / 原地改写、`List.generate`、
/// `Map.fromIterable`、`Map` 的 `putIfAbsent` / `update`、`String` 的按匹配替换。`Iterable.map` / `where` /
/// `expand` 这类惰性的也算——回调在遍历它的地方执行，紧跟着的 `toList()` / `for` 就在同一处。
const Set<String> syncCallbackMembers = <String>{
  'any',
  'every',
  'expand',
  'firstWhere',
  'fold',
  'forEach',
  'fromIterable',
  'generate',
  'indexWhere',
  'lastIndexWhere',
  'lastWhere',
  'map',
  'putIfAbsent',
  'reduce',
  'removeWhere',
  'replaceAllMapped',
  'replaceFirstMapped',
  'retainWhere',
  'singleWhere',
  'skipWhile',
  'sort',
  'splitMapJoin',
  'takeWhile',
  'update',
  'updateAll',
  'where',
};

/// 第三方包里**核实过**在调用处同步执行回调的成员（声明库前缀 → 成员名，按声明库 + 名字认，
/// 见 [syncCallbackCallee]）。按体派生（[_invokesParameterSync]）认不出「把回调转交给别的成员」
/// 的写法（`sortedBy` 转给 `sortBy`），这张表补上；整张表按包的源码逐个核过：
///
/// * `package:collection`（1.19.1，`IterableExtension` / `ListExtensions` /
///   `IterableNullableExtension` 与 `functions.dart` 的顶层函数）：全是同步遍历 / 查找 /
///   分组 / 排序 / 二分，没有一个把回调存起来或交给 Future。
///
/// 加新包前先读它的源码，确认每个成员都在调用处同步调用回调。
const Map<String, Set<String>> thirdPartySyncCallbackMembers =
    <String, Set<String>>{
      'package:collection/': <String>{
        'binarySearch',
        'binarySearchBy',
        'binarySearchByCompare',
        'expandIndexed',
        'firstWhereIndexedOrNull',
        'firstWhereOrNull',
        'foldIndexed',
        'forEachIndexed',
        'forEachIndexedWhile',
        'forEachWhile',
        'groupBy',
        'groupFoldBy',
        'groupListsBy',
        'groupSetsBy',
        'isSorted',
        'isSortedBy',
        'isSortedByCompare',
        'lastBy',
        'lastWhereIndexedOrNull',
        'lastWhereOrNull',
        'lowerBound',
        'lowerBoundBy',
        'lowerBoundByCompare',
        'mapIndexed',
        'mapMap',
        'maxBy',
        'mergeMaps',
        'minBy',
        'none',
        'reduceIndexed',
        'removeWhere',
        'retainWhere',
        'singleWhereIndexedOrNull',
        'singleWhereOrNull',
        'sort',
        'sortBy',
        'sortByCompare',
        'sortRange',
        'sorted',
        'sortedBy',
        'sortedByCompare',
        'splitAfter',
        'splitAfterIndexed',
        'splitBefore',
        'splitBeforeIndexed',
        'splitBetween',
        'splitBetweenIndexed',
        'whereIndexed',
        'whereNot',
        'whereNotIndexed',
      },
    };

/// [callee] 是不是登记过的同步执行回调的成员：SDK 的 [syncCallbackMembers]（声明库
/// `dart:core` / `dart:collection`）或第三方的 [thirdPartySyncCallbackMembers]，都按声明库 +
/// 名字认（别处声明的同名成员不算）。
bool syncCallbackCallee(Element? callee) {
  final Uri? uri = callee?.library?.uri;
  if (uri == null) return false;
  final String library = uri.toString();
  final String? name = callee!.name;
  if (library == 'dart:core' || library == 'dart:collection') {
    return syncCallbackMembers.contains(name);
  }
  for (final MapEntry<String, Set<String>> e
      in thirdPartySyncCallbackMembers.entries) {
    if (library.startsWith(e.key) && e.value.contains(name)) return true;
  }
  return false;
}

/// [arg] 是不是直接（可经具名实参）交给一个在调用处同步执行它的成员的实参；[calleeOf] 给出
/// 调用（`MethodInvocation` / `InstanceCreationExpression`）落到的元素。两种认法：
///
/// * 登记过的同步回调成员（[syncCallbackCallee]）；
/// * 被调方的体在调用处同步调用接这个实参的形参（[_invokesParameterSync]，BUG-5748）：本仓库的
///   `_withLock(() => …)`、`guard(() => …)` 这类高阶函数，以及任何取得到源码的第三方函数。
bool syncCallbackArgument(
  Expression arg,
  Element? Function(AstNode call) calleeOf,
) => _syncCallbackCoverage(arg, calleeOf) != null;

/// [arg] 作为同步回调执行时，被调方在调用点外面接住了哪些失败类型（[_shapeFailureTypes] 里的
/// 名字；空集 = 一个都没接住）；不是同步回调（或被调方把一切 Error 都接住了）为 null。
Set<String>? _syncCallbackCoverage(
  Expression arg,
  Element? Function(AstNode call) calleeOf,
) {
  AstNode? p = arg.parent;
  String? named;
  if (p is NamedArgument) {
    named = p.name.lexeme;
    p = p.parent;
  }
  if (p is! ArgumentList) return null;
  final AstNode? call = p.parent;
  if (call is! MethodInvocation && call is! InstanceCreationExpression) {
    return null;
  }
  final Element? callee = calleeOf(call!);
  if (syncCallbackCallee(callee)) return const <String>{};
  if (callee is! ExecutableElement) return null;
  final ExecutableElement base = callee.baseElement;
  final String? name = _parameterOf(base, p, arg, named)?.name;
  return name == null ? null : _invokesParameterSync(base, name);
}

/// 实参 [arg]（在 [args] 里，具名时名为 [named]）落到 [callee] 的哪个形参。
FormalParameterElement? _parameterOf(
  ExecutableElement callee,
  ArgumentList args,
  Expression arg,
  String? named,
) {
  final List<FormalParameterElement> params = callee.formalParameters;
  if (named != null) {
    for (final FormalParameterElement f in params) {
      if (f.isNamed && f.name == named) return f;
    }
    return null;
  }
  int index = 0;
  for (final Argument a in args.arguments) {
    if (identical(a, arg)) break;
    if (a is! NamedArgument) index++;
  }
  final List<FormalParameterElement> positional = <FormalParameterElement>[
    for (final FormalParameterElement f in params)
      if (f.isPositional) f,
  ];
  return index < positional.length ? positional[index] : null;
}

/// 被调方 → 形参名 → [_invokesParameterSync] 的结果（按元素缓存：同一个被调方只解析一次）。
final Expando<Map<String, ({Set<String>? covered})>> _syncInvokedParameters =
    Expando<Map<String, ({Set<String>? covered})>>('sync invoked parameters');

/// [callee] 的体是不是在调用处同步调用形参 [name]（BUG-5748）：体是同步的（不是 async /
/// 生成器），体里直接调用这个形参（`f(x)` / `f.call(x)`），调用点不在嵌套闭包 / 局部函数里，
/// 形参也没被同名局部遮蔽。`dart:*` 只认登记表（SDK 的体是 external / patch，不按体派生）。
///
/// 调用点在被调方的 `try` 体里时，按 catch 子句判被调方接住了哪些失败（[_caughtByTry]）：
/// * 接得住一切 Error（裸 `catch` / `on Object` / `on Error`，且不原样带出去）：失败不浮到调用处，
///   不算同步回调（返回 null）；
/// * 只接住一部分（`parseUntrusted` / `parseContract` 接 `TypeError` / `NoSuchMethodError` /
///   `RangeError` 再翻成 `FormatException` / `InvariantError`）：照样并入调用处，返回接住的失败
///   类型，形状来源里失败类型全被接住的那些不计（[coveredByCallee]），别的（显式 `throw
///   StateError`、`.first` 的 `StateError`、派生出的失败）照计；
/// * 只接 `Exception` 族、接住后 `rethrow` / `throw e` / `Error.throwWithStackTrace(e, …)`：
///   一个都没接住（空集）。
///
/// 有几处调用点时取各处接住的交集（哪一处没接住，失败就从哪一处浮出来）。
Set<String>? _invokesParameterSync(ExecutableElement callee, String name) {
  final Map<String, ({Set<String>? covered})> known =
      _syncInvokedParameters[callee] ??= <String, ({Set<String>? covered})>{};
  return (known[name] ??= (
    covered: _scanInvokesParameter(callee, name),
  )).covered;
}

/// 被调方所在库的解析结果（每个库只解析一次）。
final Expando<SomeParsedLibraryResult> _parsedLibraries =
    Expando<SomeParsedLibraryResult>('parsed callee libraries');

Set<String>? _scanInvokesParameter(ExecutableElement callee, String name) {
  if (callee.isAbstract || callee.isExternal) return null;
  final LibraryElement? library = callee.library;
  if (library == null || library.uri.isScheme('dart')) return null;
  final SomeParsedLibraryResult result = _parsedLibraries[library] ??= library
      .session
      .getParsedLibraryByElement(library);
  if (result is! ParsedLibraryResult) return null;
  final AstNode? node = result
      .getFragmentDeclaration(callee.firstFragment)
      ?.node;
  final FunctionBody? body = switch (node) {
    MethodDeclaration() => node.body,
    FunctionDeclaration() => node.functionExpression.body,
    ConstructorDeclaration() => node.body,
    _ => null,
  };
  if (body == null || body.isAsynchronous || body.isGenerator) return null;
  final _ParameterInvocations scan = _ParameterInvocations(name);
  body.accept(scan);
  if (scan.shadowed) return null;
  Set<String>? covered;
  for (final Set<String> at in scan.invocations) {
    covered = covered == null ? at : covered.intersection(at);
  }
  if (covered == null || covered.contains(_allErrors)) return null;
  return covered;
}

/// 「接得住一切 Error」的记号（[_caughtByTry]）。
const String _allErrors = '*';

/// 在一个同步体里找对形参 [name] 的直接调用（见 [_invokesParameterSync]），每处记下包住它的
/// `try` 接得住的失败类型（[_caughtByTry] 的并集）。
class _ParameterInvocations extends CodeVisitor {
  _ParameterInvocations(this.name);

  final String name;
  final List<Set<String>> invocations = <Set<String>>[];
  bool shadowed = false;
  Set<String> _caught = const <String>{};

  bool _isParam(Expression? e) => e is SimpleIdentifier && e.name == name;

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {}

  @override
  void visitTryStatement(TryStatement node) {
    final Set<String> outer = _caught;
    _caught = <String>{...outer, ..._caughtByTry(node)};
    node.body.accept(this);
    _caught = outer;
    for (final CatchClause c in node.catchClauses) {
      c.accept(this);
    }
    node.finallyBlock?.accept(this);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null && node.methodName.name == name ||
        node.methodName.name == 'call' && _isParam(node.target)) {
      invocations.add(_caught);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    if (_isParam(node.function.unParenthesized)) invocations.add(_caught);
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (node.name.lexeme == name) shadowed = true;
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    if (node.name.lexeme == name) shadowed = true;
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    if (node.name.lexeme == name) shadowed = true;
    super.visitDeclaredVariablePattern(node);
  }
}

/// 形状来源可能抛的 `Error` 类型 → 它们在 `dart:core` 里的超类型（catch 写成这些名字也接得住）。
const Map<String, Set<String>> _errorSupertypes = <String, Set<String>>{
  'TypeError': <String>{},
  'NoSuchMethodError': <String>{},
  'RangeError': <String>{'ArgumentError'},
  'StateError': <String>{},
};

/// 被调方的 `try` [node] 接住了哪些失败类型：含 [_allErrors] = 接得住一切 Error；否则是
/// [_errorSupertypes] 里被接住的名字。
///
/// 被调方的体只有解析结果（没有解析出的类型），catch 的类型按写出的名字判：裸 `catch`、
/// `on Object` / `on dynamic` / `on Error` 接得住一切；`on TypeError` 这类接得住同名与子类型
/// （`on ArgumentError` 接得住 `RangeError`）。Dart 按源码顺序取第一个类型覆盖失败的子句：
/// 那个子句若把失败原样带出去（[_rethrowsCaught]），这种失败就浮到调用处，不算接住。
Set<String> _caughtByTry(TryStatement node) {
  bool covers(CatchClause c, String? error) {
    final TypeAnnotation? type = c.exceptionType;
    if (type == null) return true;
    if (type is! NamedType || type.importPrefix != null) return false;
    final String n = type.name.lexeme;
    if (n == 'Object' || n == 'dynamic' || n == 'Error') return true;
    return error != null &&
        (n == error || _errorSupertypes[error]!.contains(n));
  }

  bool caught(String error) {
    for (final CatchClause c in node.catchClauses) {
      if (!covers(c, error)) continue;
      return !_rethrowsCaught(c);
    }
    return false;
  }

  // 接得住一切：第一个接一切 Error 的子句不原样带出去，且它前面可能接住某种 Error 的子句（名字
  // 不是 `…Exception` 的）也都不原样带出去。
  bool caughtAll() {
    for (final CatchClause c in node.catchClauses) {
      if (covers(c, null)) return !_rethrowsCaught(c);
      final TypeAnnotation? type = c.exceptionType;
      final bool exceptionOnly =
          type is NamedType &&
          type.importPrefix == null &&
          type.name.lexeme.endsWith('Exception');
      if (!exceptionOnly && _rethrowsCaught(c)) return false;
    }
    return false;
  }

  if (caughtAll()) return const <String>{_allErrors};
  return <String>{
    for (final String error in _errorSupertypes.keys)
      if (caught(error)) error,
  };
}

/// catch 子句会不会把接住的失败原样带出去：体里（不跨闭包 / 局部函数）有 `rethrow`、
/// `throw e`，或 `Error.throwWithStackTrace(e, …)`（`e` 是子句的异常形参）。按「有一处就算」
/// 判（条件分支里的也算，偏向把回调并入调用处）。
bool _rethrowsCaught(CatchClause clause) {
  final _RethrowScan scan = _RethrowScan(
    clause.exceptionParameter?.name.lexeme,
  );
  clause.body.accept(scan);
  return scan.found;
}

class _RethrowScan extends CodeVisitor {
  _RethrowScan(this.exception);

  final String? exception;
  bool found = false;

  bool _isException(Expression e) {
    final Expression x = e.unParenthesized;
    return exception != null && x is SimpleIdentifier && x.name == exception;
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {}

  @override
  void visitRethrowExpression(RethrowExpression node) {
    found = true;
  }

  @override
  void visitThrowExpression(ThrowExpression node) {
    if (_isException(node.expression)) found = true;
    super.visitThrowExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Expression? target = node.target;
    final NodeList<Argument> args = node.argumentList.arguments;
    if (node.methodName.name == 'throwWithStackTrace' &&
        target is SimpleIdentifier &&
        target.name == 'Error' &&
        args.isNotEmpty &&
        _isException(args.first.argumentExpression)) {
      found = true;
    }
    super.visitMethodInvocation(node);
  }
}

/// 在调用处同步执行的闭包体：访问 / 抛出点并入外层体（[NotLoadedThrows.sitesOf] 下探时
/// 登记），往外走找 `try`、支配性校验、局部变量的写都穿过它。异步 / 生成器闭包不算（失败
/// 进 Future / 流，不在调用处抛）。
///
/// 值是被调方在调用点外面接住的失败类型（[_syncCallbackCoverage]），[coveredByCallee] 按它
/// 判形状来源是不是已被接住。
final Expando<Set<String>> _inlineClosureBodies = Expando<Set<String>>(
  'inline closure',
);

/// [node] 是不是一段并入外层体的同步回调闭包体（见 [_inlineClosureBodies]）。
bool isInlineClosureBody(AstNode node) =>
    node is FunctionBody && _inlineClosureBodies[node] != null;

/// 形状来源 [node] 失败时抛的 `Error` 类型（[_errorSupertypes] 里的名字）：`as` 与 `!` 是
/// `TypeError`；`.first` / `.last` / `.single` 是 `StateError`（接收方是 `dynamic` 时还可能
/// `NoSuchMethodError`）；定位访问与别的调用按 `RangeError` / `TypeError` / `NoSuchMethodError`
/// 都可能算（接收方可能是 `dynamic`）。
Set<String> _shapeFailureTypes(AstNode node) => switch (node) {
  AsExpression() => const <String>{'TypeError'},
  PostfixExpression() => const <String>{'TypeError'},
  PropertyAccess() ||
  PrefixedIdentifier() => const <String>{'StateError', 'NoSuchMethodError'},
  _ => const <String>{'RangeError', 'TypeError', 'NoSuchMethodError'},
};

/// 形状来源 [node] 在并入的同步回调闭包里、且它可能抛的失败类型全被被调方接住了（例如
/// `parseUntrusted('…', doc, (j) => j! as Map)` 的强转：`parseUntrusted` 接 `TypeError` 翻成
/// `FormatException`）。往外走经过的每一层并入闭包，各自被调方的 `try` 都包着它，接住的类型取并集。
bool coveredByCallee(AstNode node) =>
    _closureCaught(node).containsAll(_shapeFailureTypes(node));

/// 解析层（`parseUntrusted` / `parseContract`）接住再翻译的失败类型：形状来源里 `as` / `!` /
/// 定位访问 / `dynamic` 上的调用会抛的那几种。
const Set<String> shapeErrorTypes = <String>{
  'TypeError',
  'NoSuchMethodError',
  'RangeError',
};

/// 来源 [node] 失败时抛的类型：显式 `throw` 不细分（当作解析层接不住，[_allErrors]），别的是
/// 形状来源（[_shapeFailureTypes]）。
Set<String> _siteFailureTypes(AstNode node) => node is ThrowExpression
    ? const <String>{_allErrors}
    : _shapeFailureTypes(node);

/// 包着 [node] 的各层并入闭包，被调方在调用点外面接住的失败类型（并集）。
Set<String> _closureCaught(AstNode node) {
  final Set<String> caught = <String>{};
  for (AstNode? p = node.parent; p != null; p = p.parent) {
    if (p is! FunctionBody) continue;
    final Set<String>? covered = _inlineClosureBodies[p];
    if (covered == null) break;
    caught.addAll(covered);
  }
  return caught;
}

/// 运行期失败的派生调用 [site]（指向 [key]）已被被调方接住：它在交给只接一部分 Error 的被调方
/// （接得住 [shapeErrorTypes] 全部，`parseUntrusted` / `parseContract` 那样）的闭包里，且 [key]
/// 可达的来源全是那几种（[DerivedFailure.runtimeBeyondShape] 不成立）。解码回调里调本仓库的
/// 取值 helper（`_ints(r['x'])`、`SrsRegister.fromKernel(…)`）就是这样：helper 自己的强转失败由
/// 外面的解析层翻成 `FormatException` / `InvariantError`。
bool _coveredDerivedCall(
  ThrowSite site,
  DerivedFailure failure,
  _World world,
  Object key,
) =>
    failure == DerivedFailure.runtime &&
    _closureCaught(site.node).containsAll(shapeErrorTypes) &&
    !world.derives(key, DerivedFailure.runtimeBeyondShape);

/// [closure] 若是同步回调（[syncCallbackArgument]、体不是 async / 生成器）就登记并返回 true。
bool _enterInlineClosure(
  FunctionExpression closure,
  Element? Function(AstNode call) calleeOf,
) {
  final FunctionBody body = closure.body;
  if (body.isAsynchronous || body.isGenerator) return false;
  final Set<String>? covered = _syncCallbackCoverage(closure, calleeOf);
  if (covered == null) return false;
  _inlineClosureBodies[body] = covered;
  return true;
}

/// 已解析调用落到的元素（[syncCallbackArgument] 的 `calleeOf`）。
Element? resolvedCallee(AstNode call) => switch (call) {
  MethodInvocation() => call.methodName.element,
  InstanceCreationExpression() => call.constructorName.element,
  _ => null,
};

/// 函数体里的一处访问或抛出（见 [NotLoadedThrows]）。
final class ThrowSite {
  const ThrowSite(this.node, this.target, {this.direct});

  /// 报告与「往外走找 try」的起点。
  final AstNode node;

  /// 被访问的可执行体：[Element]（库成员 / 局部函数元素）或局部函数的声明节点
  /// （只在未解析的 AST 里出现）；直接抛出时为 null。
  final Object? target;

  /// 直接抛出的失败种类（`throw PrefsNotLoadedError(…)`、运行期 `Error`、不可信数据上的强转）；
  /// 访问时为 null。
  final DerivedFailure? direct;
}

/// 「没就绪就抛」的派生，按调用图闭合、跨库（见规则文档 ready-check / unmarked-thrower）。
///
/// 一个可执行体（getter / setter / 方法 / 顶层或局部函数 / 构造函数，以及读它会跑初始化式
/// 的懒初始化变量：`late` 实例字段、有初始化式的顶层 / 静态变量）是「没就绪就抛」的，当且
/// 仅当它执行的代码里（[_Body.roots]：函数体；构造函数另加初始化列表、`super` /
/// 重定向构造、本类非 `late` 字段的初始化式；懒初始化变量是初始化式。闭包体不算——闭包不在
/// 这里执行）有一处**没被自己接住**的：
/// * `throw` 一个静态类型是 `PrefsNotLoadedError`（或子类型）的值；
/// * 访问带 `@throwsUntilLoaded` 的元素（派生看不见的地方：riverpod provider 变量的创建
///   函数；标在抽象成员上也认）、或外部登记的 `ProviderScope.containerOf`；
/// * 访问另一个「没就绪就抛」的可执行体（读 getter、调方法 / 函数 / 构造函数、写
///   setter；`async` / 生成器体只在 `await` 它时才在这里抛，方法 tear-off 不执行）。
///
/// 「接住」按 Dart 的 catch 语义判：源码顺序里第一个类型覆盖失败的子句（`catch` 没有
/// `on`，或失败类型是 `on` 类型的子类型）处理它；那个子句的体只经 `rethrow` / `throw`
/// 离开时（[handlerAlwaysThrows]）失败照样往外走，不算接住。
///
/// 体的来源：正在分析的库用已解析的 AST（元素来自分析器）；别的库用分析会话同步给出的
/// 解析树（`AnalysisSession.getParsedLibraryByElement`），名字按那个库的元素模型解析——
/// 词法作用域里的局部 / 形参，外层类的成员（含继承），库作用域（含导入前缀），成员访问按
/// 接收者的静态类型在元素模型里查（`InterfaceType.lookUpGetter` 等）。分析器插件只拿得到
/// 当前库的已解析 AST（`RuleContext.allUnits`），别的库只有元素模型（摘要里没有函数体），
/// 所以跨库只能这样取体。查不到元素的名字不当访问（漏报方向）。
///
/// 只往「能碰到这两种失败」的库里派生：导入闭包里有标记声明库或 riverpod 的库（SDK、
/// Flutter 框架这类库的导入闭包里没有它们，体里不可能有这些访问，不展开）；riverpod
/// 自己的库也不展开（外部实例按元素认）。
///
/// 环（互相调用）按强连通分量求：分量里任一成员抛，整个分量都抛（边只取没被接住的访问）。
final class NotLoadedThrows {
  NotLoadedThrows._(this.library, this.typeSystem, this._session);

  /// [library] 的已解析编译单元 [units]（库的全部 part）。
  factory NotLoadedThrows.of(
    LibraryElement library,
    TypeSystem typeSystem,
    Iterable<CompilationUnit> units,
  ) {
    final _SessionCache session = _SessionCache.of(library, typeSystem);
    session.findPrefsType(library);
    final NotLoadedThrows flow = NotLoadedThrows._(
      library,
      typeSystem,
      session,
    );
    final _ResolvedBodies bodies = _ResolvedBodies();
    for (final CompilationUnit unit in units) {
      unit.accept(bodies);
    }
    flow._resolved = _World(
      _ResolvedLanguage(flow, bodies.map),
      session,
      parsed: session.parsedWorld,
    );
    return flow;
  }

  final LibraryElement library;
  final TypeSystem typeSystem;
  final _SessionCache _session;
  late final _World _resolved;

  /// 失败种类对应的静态类型（`catch` 接不接得住按它判）。
  DartType failureType(DerivedFailure failure) => _session.failureType(failure);

  /// 已解析 AST 里 [root]（函数体或 `try` 体）下的访问 / 抛出点（闭包与局部函数声明的
  /// 体除外）。
  List<ThrowSite> sitesOf(AstNode root) =>
      _resolved.language.sitesOf(root, null);

  /// [site]（已解析 AST）这次访问会不会在它所在的位置抛 [failure]：被访问的是带标记的
  /// 元素 / 外部实例 / 派生出来的可执行体，且 `async` / 生成器体被 `await` 了。
  bool throwsAt(ThrowSite site, DerivedFailure failure) =>
      _resolved.throwsAt(site, failure, null);

  /// 从 [site] 往外走：碰到接得住 [failure] 的 `try`（[site] 在它的 `try` 体里）就返回
  /// 那个 `try`；先碰到函数体就返回函数体（失败带出了这个函数）。
  AstNode escape(AstNode site, DerivedFailure failure) =>
      _resolved.escape(site, failure, null);

  /// [node] 里按 Dart 的 catch 语义接住 [failure] 的子句（源码顺序第一个类型覆盖它的）；
  /// 没有 = null。
  CatchClause? catchingClause(TryStatement node, DerivedFailure failure) =>
      _resolved.catchingClause(node, failure, null);

  /// [site] 会抛 [failure] 的一条证据链（经过的可执行体，末尾是来源的位置与源码），供诊断
  /// 说明「去哪里改」；直接来源时就是它自己。求不到 = null。
  /// [site] 可达的全部直接来源（盘点用，见 [_Solver.sourcesOf]）。
  Set<String> allSources(ThrowSite site, DerivedFailure failure) {
    if (site.direct != null) return <String>{describeSource(site.node)};
    final Object? target = site.target;
    final Set<String> out = <String>{};
    if (target != null) {
      _resolved.sourcesOfKey(_keyOf(target), failure, out, <Object>{});
    }
    return out;
  }

  String? explain(ThrowSite site, DerivedFailure failure) {
    if (site.direct != null) return describeSource(site.node);
    final Object? target = site.target;
    if (target == null) return null;
    return _resolved.explainKey(_keyOf(target), failure);
  }

  /// [library] 在不在 [failure] 的派生范围里（见类文档）。
  bool inDomain(LibraryElement library, DerivedFailure failure) =>
      _session.inDomainFor(library, failure);

  /// 已解析的 [body]（闭包体也行）自己有没有一处没被接住、会抛 [failure] 的访问 / 抛出。
  bool bodyThrows(FunctionBody body, DerivedFailure failure) {
    for (final ThrowSite site in sitesOf(body)) {
      if (throwsAt(site, failure) &&
          identical(escape(site.node, failure), body)) {
        return true;
      }
    }
    return false;
  }
}

/// 一个分析会话里共享的东西：跨库的解析树、跨库派生的结果、派生范围。会话在任何文件
/// 变化后作废、换新，所以按会话缓存是可靠的。
final class _SessionCache {
  _SessionCache._(
    this.session,
    this.typeSystem,
    this._prefs,
    this._state,
    this._error,
  );

  static final Expando<_SessionCache> _bySession = Expando<_SessionCache>();

  static _SessionCache of(LibraryElement library, TypeSystem typeSystem) {
    final AnalysisSession session = library.session;
    final _SessionCache? hit = _bySession[session];
    if (hit != null) return hit;
    final InterfaceType object = library.typeProvider.objectType;
    // 找不到 StateError（精简的 SDK）时按 Object 算：只有 catch-all / on Object 接得住。
    final DartType state =
        object.element.library.getClass('StateError')?.thisType ?? object;
    final DartType error =
        object.element.library.getClass('Error')?.thisType ?? object;
    final _SessionCache cache = _SessionCache._(
      session,
      typeSystem,
      null,
      state,
      error,
    );
    _bySession[session] = cache;
    return cache;
  }

  final AnalysisSession session;
  final TypeSystem typeSystem;
  DartType? _prefs;
  final DartType _state;
  final DartType _error;

  late final _World parsedWorld = _World(_ParsedLanguage(this), this);

  final Map<LibraryElement, ParsedLibraryResult?> _parsed =
      <LibraryElement, ParsedLibraryResult?>{};
  final Map<LibraryElement, bool> _domain = <LibraryElement, bool>{};

  DartType failureType(DerivedFailure failure) => switch (failure) {
    DerivedFailure.prefs => _prefs ?? _state,
    DerivedFailure.container => _state,
    DerivedFailure.runtime || DerivedFailure.runtimeBeyondShape => _error,
  };

  /// [failure] 的派生范围：运行期失败只在本仓库签出里手写的库里派生（[isRepoSource]，生成库除外：
  /// [_generated]），「没就绪就抛」按导入闭包（[inDomain]）。
  bool inDomainFor(LibraryElement library, DerivedFailure failure) =>
      failure == DerivedFailure.runtime ||
          failure == DerivedFailure.runtimeBeyondShape
      ? isRepoSource(library) && !_generated(library)
      : inDomain(library);

  final Map<LibraryElement, bool> _generatedLibraries =
      <LibraryElement, bool>{};

  /// [library] 是不是机器生成的（`generated_source.dart` 的判据：文件名合生成模式且文件头带生成
  /// 标记）。生成代码里的 `Error` 是生成器的契约，同第三方包，不往里派生。
  bool _generated(LibraryElement library) =>
      _generatedLibraries[library] ??= isGeneratedSource(
        library.uri.path,
        () => library.firstFragment.source.contents.data,
      );

  /// 见到标记声明库里的 `PrefsNotLoadedError` 时记下它的类型。
  void notePrefsType(LibraryElement markerLibrary) {
    _prefs ??= markerLibrary.getClass('PrefsNotLoadedError')?.thisType;
  }

  /// 从 [library] 的导入闭包里找标记声明库，记下 `PrefsNotLoadedError` 的类型（找不到
  /// = 这个库碰不到偏好失败，按 `StateError` 判也无妨）。
  void findPrefsType(LibraryElement library) {
    if (_prefs != null) return;
    final Set<LibraryElement> seen = <LibraryElement>{library};
    final List<LibraryElement> queue = <LibraryElement>[library];
    while (queue.isNotEmpty) {
      final LibraryElement l = queue.removeLast();
      if (l.uri == loadStateLibrary) {
        notePrefsType(l);
        return;
      }
      if (_domain[l] == false) continue;
      for (final LibraryFragment f in l.fragments) {
        for (final LibraryElement i in f.importedLibraries) {
          if (seen.add(i)) queue.add(i);
        }
      }
      for (final LibraryElement e in l.exportedLibraries) {
        if (seen.add(e)) queue.add(e);
      }
    }
  }

  ParsedLibraryResult? parsedLibrary(LibraryElement library) {
    if (_parsed.containsKey(library)) return _parsed[library];
    final SomeParsedLibraryResult result = session.getParsedLibraryByElement(
      library,
    );
    final ParsedLibraryResult? parsed = result is ParsedLibraryResult
        ? result
        : null;
    _parsed[library] = parsed;
    return parsed;
  }

  bool inDomain(LibraryElement library) {
    final bool? hit = _domain[library];
    if (hit != null) return hit;
    if (isRiverpodLibrary(library.uri)) return _domain[library] = false;
    // 导入闭包里有没有标记声明库 / riverpod：广搜；没找到时闭包里的每个库也都没有。
    final Set<LibraryElement> seen = <LibraryElement>{library};
    final List<LibraryElement> queue = <LibraryElement>[library];
    while (queue.isNotEmpty) {
      final LibraryElement l = queue.removeLast();
      if (l.uri == loadStateLibrary || isRiverpodLibrary(l.uri)) {
        return _domain[library] = true;
      }
      if (_domain[l] == true) return _domain[library] = true;
      if (_domain[l] == false) continue;
      for (final LibraryFragment f in l.fragments) {
        for (final LibraryElement i in <LibraryElement>[
          ...f.importedLibraries,
        ]) {
          if (seen.add(i)) queue.add(i);
        }
      }
      for (final LibraryElement e in l.exportedLibraries) {
        if (seen.add(e)) queue.add(e);
      }
    }
    for (final LibraryElement l in seen) {
      if (!isRiverpodLibrary(l.uri)) _domain[l] = false;
    }
    return false;
  }
}

/// 一套「体 + 名字解析」上的派生（已解析的当前库，或解析树的跨库世界）。
final class _World {
  _World(this.language, this.cache, {_World? parsed}) : _parsed = parsed;

  final _Language language;
  final _SessionCache cache;

  /// 当前库的世界里，别的库的元素交给解析树世界（它从不回调当前库的世界，所以两个
  /// 世界之间没有环）。
  final _World? _parsed;

  final Map<DerivedFailure, _Solver> _solvers = <DerivedFailure, _Solver>{};

  _Solver _solver(DerivedFailure failure) =>
      _solvers[failure] ??= _Solver(this, failure);

  /// [key] 派生成立的证据链（见 [_Solver.explain]）。
  String? explainKey(Object key, DerivedFailure failure) {
    final _World? parsed = _parsed;
    if (parsed != null && !language.ownsKey(key)) {
      return parsed.explainKey(key, failure);
    }
    if (!derives(key, failure)) return null;
    return _solver(failure).explain(key);
  }

  /// [key] 可达的全部直接来源（见 [_Solver.sourcesOf]）。
  void sourcesOfKey(
    Object key,
    DerivedFailure failure,
    Set<String> into,
    Set<Object> seen,
  ) {
    final _World? parsed = _parsed;
    if (parsed != null && !language.ownsKey(key)) {
      parsed.sourcesOfKey(key, failure, into, seen);
      return;
    }
    if (!derives(key, failure)) return;
    _solver(failure).sourcesOf(key, into, seen);
  }

  bool derives(Object key, DerivedFailure failure) {
    final _World? parsed = _parsed;
    if (parsed != null && !language.ownsKey(key)) {
      return parsed.derives(key, failure);
    }
    return _solver(failure).solve(key);
  }

  /// [site] 处访问的东西（不看派生）本身就是 [failure] 的来源：带标记 / 外部实例 / 直接抛。
  bool isSource(ThrowSite site, DerivedFailure failure) {
    if (site.direct != null) {
      if (failure == DerivedFailure.runtimeBeyondShape) {
        return site.direct == DerivedFailure.runtime &&
            !shapeErrorTypes.containsAll(_siteFailureTypes(site.node));
      }
      return site.direct == failure;
    }
    final Object? target = site.target;
    if (target is ProviderCreate) {
      return failure == DerivedFailure.prefs && _marked(target.variable);
    }
    if (target is! Element) return false;
    return switch (failure) {
      DerivedFailure.prefs => _marked(target),
      DerivedFailure.container => isContainerOf(target),
      DerivedFailure.runtime || DerivedFailure.runtimeBeyondShape => false,
    };
  }

  bool _marked(Element target) {
    final InterfaceType? marker = markerOn(target, 'ThrowsUntilLoaded');
    if (marker == null) return false;
    cache.notePrefsType(marker.element.library);
    return true;
  }

  /// [site] 的访问在它的位置会不会抛 [failure]（来源，或派生出来的可执行体）。
  bool throwsAt(ThrowSite site, DerivedFailure failure, Object? ctx) {
    if (!language.surfaces(site, ctx)) return false;
    if (isSource(site, failure)) return true;
    final Object? target = site.target;
    if (target == null || !language.hasBody(target, failure)) return false;
    final Object key = _keyOf(target);
    if (_coveredDerivedCall(site, failure, this, key)) return false;
    return derives(key, failure);
  }

  /// 从 [site] 往外走到接得住 [failure] 的 `try`，或到它所在那段代码的起点
  /// （[_Body.roots] 的一种：函数体、构造函数初始化列表的一项、字段 / 顶层变量的
  /// 初始化式）。
  AstNode escape(AstNode site, DerivedFailure failure, Object? ctx) {
    final DartType type = cache.failureType(failure);
    if (site is ConstructorInitializer) return site;
    AstNode child = site;
    for (AstNode? p = site.parent; p != null; p = p.parent) {
      if (p is FunctionBody && !isInlineClosureBody(p) ||
          p is ConstructorInitializer) {
        return p;
      }
      if (p is VariableDeclaration &&
          identical(p.initializer, child) &&
          (p.parent?.parent is FieldDeclaration ||
              p.parent?.parent is TopLevelVariableDeclaration)) {
        return child;
      }
      if (p is TryStatement && identical(p.body, child)) {
        // Dart 的 catch 按源码顺序取第一个类型覆盖失败的子句；那个子句的体只经
        // `rethrow` / `throw` 离开（不会正常走完、没有 return / 跳出）时失败照样往外走，
        // 这个 try 不算接住。
        for (final CatchClause c in p.catchClauses) {
          if (!_catches(c, type, ctx)) continue;
          if (!handlerAlwaysThrows(c.body)) return p;
          break;
        }
      }
      child = p;
    }
    return child;
  }

  /// 见 [NotLoadedThrows.catchingClause]。
  CatchClause? catchingClause(
    TryStatement node,
    DerivedFailure failure,
    Object? ctx,
  ) {
    final DartType type = cache.failureType(failure);
    for (final CatchClause c in node.catchClauses) {
      if (_catches(c, type, ctx)) return c;
    }
    return null;
  }

  bool _catches(CatchClause clause, DartType failure, Object? ctx) {
    if (clause.exceptionType == null) return true;
    final DartType? type = language.catchType(clause, ctx);
    // 接哪种类型查不出来：当接不住（失败照样带出去）。
    if (type == null) return false;
    return cache.typeSystem.isSubtypeOf(failure, type);
  }
}

/// catch 子句体 [handler] 是不是一定以 `rethrow` / `throw` 离开：不会正常走完，也没有
/// 一条路经 `return` 或跳出到 [handler] 外的 `break` / `continue` 离开（闭包 / 局部函数体
/// 里的不算，它们不在这里执行）。按语句的控制流判：块里某条语句一定抛、它前面的语句都没有
/// 离开的出口；`if` 两支都一定抛；嵌套 `try` 的 `finally` 一定抛，或体与全部 catch 体都
/// 一定抛。别的语句（循环、`switch`、带标签语句）当会走完（不当「一定抛」，偏向计数）。
bool handlerAlwaysThrows(Block handler) => _alwaysThrows(handler, handler);

bool _alwaysThrows(Statement s, Block boundary) {
  switch (s) {
    case ExpressionStatement(:final Expression expression):
      final Expression e = expression.unParenthesized;
      return e is ThrowExpression || e is RethrowExpression;
    case Block(:final NodeList<Statement> statements):
      for (final Statement st in statements) {
        if (_alwaysThrows(st, boundary)) return true;
        if (_hasExit(st, boundary)) return false;
      }
      return false;
    case IfStatement(
      :final Statement thenStatement,
      :final Statement? elseStatement,
    ):
      return elseStatement != null &&
          _alwaysThrows(thenStatement, boundary) &&
          _alwaysThrows(elseStatement, boundary);
    case TryStatement(
      :final Block body,
      :final NodeList<CatchClause> catchClauses,
      :final Block? finallyBlock,
    ):
      if (finallyBlock != null && _alwaysThrows(finallyBlock, boundary)) {
        return true;
      }
      if (finallyBlock != null && _hasExit(finallyBlock, boundary)) {
        return false;
      }
      return _alwaysThrows(body, boundary) &&
          catchClauses.every(
            (CatchClause c) => _alwaysThrows(c.body, boundary),
          );
    default:
      return false;
  }
}

/// [s] 里有没有离开 [boundary] 的出口：`return`，或目标在 [boundary] 外的 `break` /
/// `continue`（闭包 / 局部函数体里的不算）。
bool _hasExit(Statement s, Block boundary) {
  final _Exits exits = _Exits(boundary);
  s.accept(exits);
  return exits.found;
}

class _Exits extends CodeVisitor {
  _Exits(this.boundary);

  final Block boundary;
  bool found = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {}

  @override
  void visitReturnStatement(ReturnStatement node) {
    found = true;
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    if (!_targetInside(node, node.label?.name.lexeme, isContinue: false)) {
      found = true;
    }
  }

  @override
  void visitContinueStatement(ContinueStatement node) {
    if (!_targetInside(node, node.label?.name.lexeme, isContinue: true)) {
      found = true;
    }
  }

  /// 跳转 [node] 的目标在不在 [boundary] 里：无标签的 `break` 找最近的循环 / `switch`，
  /// `continue` 找最近的循环；有标签的找同名的带标签语句（`continue` 也认 `switch` 分支
  /// 上的标签）。
  bool _targetInside(AstNode node, String? label, {required bool isContinue}) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (identical(p, boundary)) return false;
      if (label == null) {
        final bool loop =
            p is ForStatement || p is WhileStatement || p is DoStatement;
        if (loop || !isContinue && (p is SwitchStatement)) return true;
      } else {
        if (p is LabeledStatement &&
            p.labels.any((Label l) => l.name.lexeme == label)) {
          return true;
        }
        if (p is SwitchStatement &&
            p.members.any(
              (SwitchMember m) =>
                  m.labels.any((Label l) => l.name.lexeme == label),
            )) {
          return true;
        }
      }
    }
    return false;
  }
}

/// 一个世界里按强连通分量求「没就绪就抛」（Tarjan）：边 = 体里没被接住的访问。
final class _Solver {
  _Solver(this.world, this.failure);

  final _World world;
  final DerivedFailure failure;

  final Map<Object, bool> _done = <Object, bool>{};

  /// 派生成立的证据：[_source] 是体里直接的来源（说明文字），[_via] 是体里一次会抛的访问
  /// 指向的下一个节点（同世界或别的世界）。只为说明诊断用（[explain]），不参与求解。
  final Map<Object, String> _source = <Object, String>{};

  /// 体里全部直接来源与全部会抛的边（[sourcesOf] 用；同 [_source] / [_via]，只为说明）。
  final Map<Object, List<String>> _sources = <Object, List<String>>{};
  final Map<Object, List<Object>> _edges = <Object, List<Object>>{};
  final Map<Object, Object> _via = <Object, Object>{};
  final Map<Object, int> _index = <Object, int>{};
  final Map<Object, int> _low = <Object, int>{};
  final Map<Object, bool> _partial = <Object, bool>{};
  final List<Object> _stack = <Object>[];
  final Set<Object> _onStack = <Object>{};
  int _counter = 0;

  bool solve(Object key) {
    final bool? done = _done[key];
    if (done != null) return done;
    if (_index.containsKey(key)) return _partial[key] ?? false;
    return _visit(key);
  }

  bool _visit(Object v) {
    _index[v] = _low[v] = _counter++;
    _stack.add(v);
    _onStack.add(v);
    bool r = false;
    final _Body? body = world.language.bodyOf(v, failure);
    for (final AstNode root in body?.roots ?? const <AstNode>[]) {
      for (final ThrowSite site in world.language.sitesOf(root, body!.ctx)) {
        if (!world.language.surfaces(site, body.ctx)) continue;
        if (!identical(world.escape(site.node, failure, body.ctx), root)) {
          continue;
        }
        if (world.isSource(site, failure)) {
          r = true;
          final String described = describeSource(site.node, v);
          _source[v] ??= described;
          (_sources[v] ??= <String>[]).add(described);
          continue;
        }
        final Object? target = site.target;
        if (target == null || !world.language.hasBody(target, failure)) {
          continue;
        }
        final Object w = _keyOf(target);
        if (_coveredDerivedCall(site, failure, world, w)) continue;
        if (!world.language.ownsKey(w)) {
          // 别的世界（当前库 → 解析树）：那边自己求完，没有回边。
          if (world.derives(w, failure)) {
            r = true;
            _via[v] ??= w;
            (_edges[v] ??= <Object>[]).add(w);
          }
          continue;
        }
        final bool? done = _done[w];
        if (done != null) {
          if (done) {
            _via[v] ??= w;
            (_edges[v] ??= <Object>[]).add(w);
          }
          r = r || done;
        } else if (!_index.containsKey(w)) {
          if (_visit(w)) {
            r = true;
            _via[v] ??= w;
            (_edges[v] ??= <Object>[]).add(w);
          }
          _low[v] = _min(_low[v]!, _low[w]!);
        } else if (_onStack.contains(w)) {
          _low[v] = _min(_low[v]!, _index[w]!);
          _via[v] ??= w;
          (_edges[v] ??= <Object>[]).add(w);
        }
      }
    }
    _partial[v] = r;
    if (_low[v] == _index[v]) {
      final List<Object> scc = <Object>[];
      Object m;
      do {
        m = _stack.removeLast();
        _onStack.remove(m);
        scc.add(m);
      } while (!identical(m, v));
      final bool result = scc.any((Object x) => _partial[x] ?? false);
      for (final Object x in scc) {
        _done[x] = result;
        _partial.remove(x);
      }
      return result;
    }
    return r;
  }

  /// [key] 派生成立的一条证据链：经过的可执行体，末尾是来源（见 [_source]）。没派生 / 求不到
  /// 时为 null。只为诊断说明。
  String? explain(Object key) {
    final List<String> hops = <String>[];
    final Set<Object> seen = <Object>{};
    Object k = key;
    while (seen.add(k) && hops.length < 12) {
      if (!world.language.ownsKey(k)) {
        final String? rest = world.explainKey(k, failure);
        return rest == null ? null : <String>[...hops, rest].join(' -> ');
      }
      if (_done[k] != true) return null;
      hops.add(_keyName(k));
      final String? src = _source[k];
      if (src != null) return <String>[...hops, src].join(' -> ');
      final Object? next = _via[k];
      if (next == null) return null;
      k = next;
    }
    return null;
  }

  /// [key] 派生图里可达的全部直接来源（说明文字）；跨世界的交给那个世界。只为清理存量时的
  /// 盘点（`FUSHI_LINTS_SOURCES_OUT`），不参与求解。
  void sourcesOf(Object key, Set<String> into, Set<Object> seen) {
    if (!seen.add(key)) return;
    if (!world.language.ownsKey(key)) {
      world.sourcesOfKey(key, failure, into, seen);
      return;
    }
    if (_done[key] != true) return;
    into.addAll(_sources[key] ?? const <String>[]);
    for (final Object w in _edges[key] ?? const <Object>[]) {
      sourcesOf(w, into, seen);
    }
  }

  static int _min(int a, int b) => a < b ? a : b;
}

/// 派生图节点 [key] 的可读名（`Class.member`，局部函数取名字）。
String _keyName(Object key) {
  String element(Element e) {
    final Element? owner = e.enclosingElement;
    final String name = e.displayName;
    return owner is InterfaceElement ? '${owner.displayName}.$name' : name;
  }

  return switch (key) {
    Element() => element(key),
    ProviderCreate(:final PropertyInducingElement variable) =>
      'create(${element(variable)})',
    FunctionDeclaration(:final Token name) => name.lexeme,
    _ => '<closure>',
  };
}

/// 来源 [node] 的说明：所在文件与行，加上（截断的）源码。解析树（别的库）的编译单元不带
/// 来源：用它所在可执行体 [owner] 的声明库标位置（`part` 里的行号按 part 文件算）。
String describeSource(AstNode node, [Object? owner]) {
  final AstNode root = node.root;
  String where = '';
  if (root is CompilationUnit) {
    final String? path =
        root.declaredFragment?.source.uri.toString() ??
        (owner is Element ? owner.library?.uri.toString() : null);
    final int line = root.lineInfo.getLocation(node.offset).lineNumber;
    where = path == null ? 'line $line' : '$path:$line';
  }
  String code = node.toSource().replaceAll(RegExp(r'\s+'), ' ');
  if (code.length > 60) code = '${code.substring(0, 57)}...';
  return where.isEmpty ? '`$code`' : '`$code` ($where)';
}

/// 一个可执行体执行的代码与名字解析上下文（解析树世界里是 [_Scope]）。
///
/// [roots] 是执行时跑的各段：函数体；构造函数还有初始化列表的每一项和本类非 `late`
/// 实例字段的初始化式（构造时跑）；懒初始化的变量（`late` 实例字段、顶层 / 静态变量）
/// 是它的初始化式（第一次读时跑）。每段各是一个「往外走找 try」的终点（[_World.escape]）。
final class _Body {
  const _Body(this.roots, this.ctx);

  final List<AstNode> roots;
  final Object? ctx;
}

/// 读它会执行初始化式的变量：有初始化式、不是 const 的顶层变量、静态字段、`late` 实例
/// 字段（Dart 里它们都懒初始化，第一次读时跑初始化式）。[element] 是变量或它的隐式
/// getter；别的返回 null。
PropertyInducingElement? lazyInitialized(Element element) {
  final Element e = element.baseElement;
  final PropertyInducingElement? v = switch (e) {
    GetterElement() when e.isOriginVariable => e.variable,
    PropertyInducingElement() => e,
    _ => null,
  };
  if (v == null || !v.hasInitializer || v.isConst) return null;
  if (v is TopLevelVariableElement) return v;
  if (v is FieldElement && (v.isStatic || v.isLate)) return v;
  return null;
}

/// 派生图里 [target] 的节点：懒初始化的变量归到变量（读它的 getter 与它本身是同一次
/// 初始化），别的取声明元素；局部函数声明节点原样。
Object _keyOf(Object target) {
  if (target is! Element) return target;
  return lazyInitialized(target) ?? target.baseElement;
}

/// riverpod provider 的创建函数：provider 变量 [variable] 初始化式里的闭包。`ref.watch` /
/// `read` / `listen` / `refresh`（[isProviderRead]）它时由 riverpod 执行。
final class ProviderCreate {
  const ProviderCreate(this.variable);

  final PropertyInducingElement variable;

  @override
  bool operator ==(Object other) =>
      other is ProviderCreate && other.variable == variable;

  @override
  int get hashCode => variable.hashCode;
}

/// [element] 是不是 riverpod 里执行 provider 的读法（`Ref` / `WidgetRef` /
/// `ProviderContainer` 的 `watch` / `read` / `listen` / `refresh`）。
bool isProviderRead(Element? element) {
  final Element? e = element?.baseElement;
  return e is MethodElement &&
      const <String>{'watch', 'read', 'listen', 'refresh'}.contains(e.name) &&
      e.enclosingElement is InterfaceElement &&
      isRiverpodLibrary(e.library.uri);
}

/// 初始化式 [init] 里不嵌在别的闭包里的闭包体（provider 的创建函数）。
List<AstNode> _createRoots(Expression init) {
  final _OuterClosures closures = _OuterClosures();
  init.accept(closures);
  return closures.bodies;
}

class _OuterClosures extends CodeVisitor {
  final List<AstNode> bodies = <AstNode>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    bodies.add(node.body);
  }
}

/// 读 provider 的实参 [e] 执行到的东西：provider 变量（[onVariable]，含 family 调用
/// `fam(x)`、`.notifier` / `.future` / `.stream`），以及 `.select(f)` 的闭包
/// （[onClosure]，选择函数在读的地方执行）。[resolve] 按所在世界解析名字。
void providerParts(
  Expression e,
  Element? Function(Expression name) resolve,
  void Function(PropertyInducingElement variable) onVariable,
  void Function(FunctionExpression closure) onClosure,
) {
  void variable(Expression name) {
    final Element? element = resolve(name);
    final PropertyInducingElement? v = element == null
        ? null
        : lazyInitialized(element);
    if (v != null) onVariable(v);
  }

  const Set<String> wrappers = <String>{'notifier', 'future', 'stream'};
  final Expression x = e.unParenthesized;
  switch (x) {
    case MethodInvocation(:final Expression realTarget)
        when x.methodName.name == 'select':
      for (final Argument a in x.argumentList.arguments) {
        final Expression f = a.argumentExpression.unParenthesized;
        if (f is FunctionExpression) onClosure(f);
      }
      providerParts(realTarget, resolve, onVariable, onClosure);
    case MethodInvocation():
      variable(x);
    case FunctionExpressionInvocation():
      providerParts(x.function, resolve, onVariable, onClosure);
    case PrefixedIdentifier() when wrappers.contains(x.identifier.name):
      providerParts(x.prefix, resolve, onVariable, onClosure);
    case PropertyAccess(:final Expression realTarget)
        when wrappers.contains(x.propertyName.name):
      providerParts(realTarget, resolve, onVariable, onClosure);
    case SimpleIdentifier() || PrefixedIdentifier() || PropertyAccess():
      variable(x);
    default:
      break;
  }
}

/// 构造时跑的、本类非 `late` 实例字段的初始化式（[members] 是类体成员）。
List<AstNode> _fieldInitializers(Iterable<ClassMember> members) => <AstNode>[
  for (final ClassMember m in members)
    if (m is FieldDeclaration && !m.isStatic && m.fields.lateKeyword == null)
      for (final VariableDeclaration v in m.fields.variables)
        if (v.initializer != null) v.initializer!,
];

/// [node] 所在类体的成员（不在类 / 枚举 / mixin 里 = 空）。
Iterable<ClassMember> _classMembers(AstNode node) {
  for (AstNode? p = node.parent; p != null; p = p.parent) {
    if (p is ClassDeclaration) return p.body.members;
    if (p is EnumDeclaration) return p.body.members;
    if (p is CompilationUnit) break;
  }
  return const <ClassMember>[];
}

/// 构造函数声明 [node] 构造时跑的各段（见 [_Body.roots]）。
List<AstNode> _constructorRoots(ConstructorDeclaration node) => <AstNode>[
  node.body,
  ...node.initializers,
  // 工厂 / 重定向构造不自己初始化字段（由被调的那个构造做）。
  if (node.factoryKeyword == null &&
      node.redirectedConstructor == null &&
      !node.initializers.any(
        (ConstructorInitializer i) => i is RedirectingConstructorInvocation,
      ))
    ..._fieldInitializers(_classMembers(node)),
];

/// 世界的「语言」：取体、列访问 / 抛出点、解析 `catch` 的类型。
abstract class _Language {
  /// [element] 归不归这个世界取体（当前库的世界只管当前库）。
  bool owns(Element element);

  /// 派生图节点 [key] 归不归这个世界（元素与 provider 创建函数按声明库，闭包 / 局部
  /// 函数声明节点总归找到它的世界）。
  bool ownsKey(Object key) => switch (key) {
    Element() => owns(key),
    ProviderCreate(:final PropertyInducingElement variable) => owns(variable),
    _ => true,
  };

  /// [target] 有没有在 [failure] 的派生范围里、可取的体。
  bool hasBody(Object target, DerivedFailure failure);

  _Body? bodyOf(Object key, DerivedFailure failure);

  List<ThrowSite> sitesOf(AstNode root, Object? ctx);

  DartType? catchType(CatchClause clause, Object? ctx);

  /// [site] 的失败在它的位置上浮不浮出来：`async` 体要被 `await`，生成器体不在调用处跑。
  bool surfaces(ThrowSite site, Object? ctx) {
    final Object? target = site.target;
    final (bool, bool) mode = switch (target) {
      ExecutableElement(:final ExecutableFragment firstFragment) => (
        firstFragment.isAsynchronous,
        firstFragment.isGenerator,
      ),
      FunctionDeclaration() => (
        target.functionExpression.body.isAsynchronous,
        target.functionExpression.body.isGenerator,
      ),
      FunctionExpression() => (
        target.body.isAsynchronous,
        target.body.isGenerator,
      ),
      _ => (false, false),
    };
    if (mode.$2) return false;
    if (!mode.$1) return true;
    return awaited(site.node);
  }

  /// [node]（被访问的名字）所在的整个访问表达式是不是 `await` 的操作数。
  static bool awaited(AstNode node) {
    AstNode e = node;
    final AstNode? p = node.parent;
    if (p is MethodInvocation && identical(p.methodName, node) ||
        p is PrefixedIdentifier && identical(p.identifier, node) ||
        p is PropertyAccess && identical(p.propertyName, node) ||
        p is FunctionExpressionInvocation && identical(p.function, node)) {
      e = p!;
    }
    AstNode? up = e.parent;
    while (up is ParenthesizedExpression) {
      up = up.parent;
    }
    return up is AwaitExpression;
  }
}

// ── 已解析 AST（正在分析的库） ───────────────────────────────────────────────

/// 当前库全部编译单元里的可执行体 → 执行的各段（[_Body.roots]）：具名函数 / 方法 /
/// 构造函数（含没写出来的默认构造），以及懒初始化的变量。
class _ResolvedBodies extends CodeVisitor {
  final Map<Object, List<AstNode>> map = <Object, List<AstNode>>{};

  void _put(Element? element, List<AstNode> roots) {
    if (element != null) map[_keyOf(element)] = roots;
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _put(node.declaredFragment?.element, <AstNode>[node.body]);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _put(node.declaredFragment?.element, <AstNode>[
      node.functionExpression.body,
    ]);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    _put(node.declaredFragment?.element, _constructorRoots(node));
    super.visitConstructorDeclaration(node);
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    _syntheticConstructor(node.declaredFragment?.element, node.body.members);
    super.visitClassDeclaration(node);
  }

  /// 没写构造函数的类：默认构造跑字段初始化式。
  void _syntheticConstructor(
    InterfaceElement? owner,
    Iterable<ClassMember> members,
  ) {
    final ConstructorElement? c = owner?.unnamedConstructor;
    if (c == null || !c.isOriginImplicitDefault) return;
    _put(c, _fieldInitializers(members));
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    final PropertyInducingElement? lazy = element == null
        ? null
        : lazyInitialized(element);
    if (lazy != null && init != null) {
      _put(element, <AstNode>[init]);
      map[ProviderCreate(lazy)] = _createRoots(init);
    }
    super.visitVariableDeclaration(node);
  }
}

final class _ResolvedLanguage extends _Language {
  _ResolvedLanguage(this.flow, this.bodies);

  final NotLoadedThrows flow;
  final Map<Object, List<AstNode>> bodies;

  @override
  bool owns(Element element) => element.library == flow.library;

  @override
  bool hasBody(Object target, DerivedFailure failure) {
    if (target is FunctionExpression) return true;
    if (target is ProviderCreate) {
      final PropertyInducingElement v = target.variable;
      return owns(v)
          ? bodies.containsKey(target)
          : flow.inDomain(v.library, failure);
    }
    if (target is! Element) return false;
    if (owns(target)) return bodies.containsKey(_keyOf(target));
    return _executableWithBody(target) &&
        flow.inDomain(target.library!, failure);
  }

  @override
  _Body? bodyOf(Object key, DerivedFailure failure) {
    if (key is FunctionExpression) return _Body(<AstNode>[key.body], null);
    final List<AstNode>? roots = bodies[key];
    return roots == null ? null : _Body(roots, null);
  }

  @override
  List<ThrowSite> sitesOf(AstNode root, Object? ctx) {
    final _ResolvedSites sites = _ResolvedSites();
    root.accept(sites);
    return sites.sites;
  }

  @override
  DartType? catchType(CatchClause clause, Object? ctx) =>
      clause.exceptionType?.type;
}

/// 有没有可能执行代码：有体的可执行体（不是抽象 / external），或懒初始化的变量
/// （[lazyInitialized]）。
bool _executableWithBody(Element element) {
  if (lazyInitialized(element) != null) return true;
  final Element e = element.baseElement;
  if (e is! ExecutableElement) return false;
  if (e.isAbstract || e.isExternal) return false;
  // 别的变量的隐式访问器没有体（读字段不执行代码）。
  if (e is PropertyAccessorElement && e.isOriginVariable) return false;
  return e is GetterElement ||
      e is SetterElement ||
      e is MethodElement ||
      e is TopLevelFunctionElement ||
      e is ConstructorElement ||
      e is LocalFunctionElement;
}

/// 已解析的一个体里的访问 / 抛出点（闭包与嵌套局部函数声明的体除外：它们各自是
/// 可执行体，调用它们才是访问；交给 SDK 同步回调成员的闭包在调用处执行，并入这个体，
/// 交给它的函数 / 构造 tear-off 同样算一次访问）。
class _ResolvedSites extends CodeVisitor {
  final List<ThrowSite> sites = <ThrowSite>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (node.parent is FunctionDeclaration) return;
    if (_enterInlineClosure(node, resolvedCallee)) node.body.accept(this);
  }

  @override
  void visitConstructorReference(ConstructorReference node) {
    final ConstructorElement? c = node.constructorName.element;
    if (c != null && syncCallbackArgument(node, resolvedCallee)) {
      sites.add(ThrowSite(node, c));
    }
    super.visitConstructorReference(node);
  }

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {}

  @override
  void visitThrowExpression(ThrowExpression node) {
    final DartType? type = node.expression.staticType;
    if (isPrefsNotLoaded(type)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.prefs));
    } else if (isRuntimeError(type)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.runtime));
    }
    super.visitThrowExpression(node);
  }

  @override
  void visitAsExpression(AsExpression node) {
    if (isUntypedOperand(node.expression.staticType) &&
        _narrows(node.type.type) &&
        !_typeChecked(node, const ResolvedLocalFacts()) &&
        !coveredByCallee(node)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.runtime));
    }
    super.visitAsExpression(node);
  }

  void _shape(AstNode node) {
    if (isUntrustedShapeOp(
          node,
          typeOf: (Expression e) => e.staticType,
          locals: const ResolvedLocalFacts(),
          sdkMember: resolvedSdkMember,
        ) &&
        !coveredByCallee(node)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.runtime));
    }
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    _shape(node);
    super.visitPostfixExpression(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    _shape(node);
    super.visitIndexExpression(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    _shape(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    _shape(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? target = resolvedAccessTarget(node) ?? _syncTearOff(node);
    if (target != null) sites.add(ThrowSite(node, target));
  }

  /// [node] 是交给 SDK 同步回调成员的方法 / 函数 tear-off（`xs.map(parse)`、
  /// `xs.map(Foo.parse)`）：在调用处执行，算一次访问。
  static Element? _syncTearOff(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is! MethodElement &&
        element is! TopLevelFunctionElement &&
        element is! LocalFunctionElement) {
      return null;
    }
    final AstNode? parent = node.parent;
    final AstNode expr =
        parent is PrefixedIdentifier && identical(parent.identifier, node) ||
            parent is PropertyAccess && identical(parent.propertyName, node)
        ? parent!
        : node;
    return expr is Expression && syncCallbackArgument(expr, resolvedCallee)
        ? element
        : null;
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Element? setter = node.writeElement;
    if (setter is SetterElement) {
      sites.add(ThrowSite(_nameOf(node.leftHandSide), setter));
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final ConstructorElement? c = node.constructorName.element;
    if (c != null) sites.add(ThrowSite(node.constructorName, c));
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    final ConstructorElement? c = node.element;
    if (c != null) sites.add(ThrowSite(node, c));
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _shape(node);
    final NodeList<Argument> args = node.argumentList.arguments;
    if (args.isNotEmpty && isProviderRead(node.methodName.element)) {
      providerParts(
        args.first.argumentExpression,
        (Expression name) => switch (name) {
          SimpleIdentifier() => name.element,
          PrefixedIdentifier() => name.identifier.element,
          PropertyAccess() => name.propertyName.element,
          MethodInvocation() => name.methodName.element,
          _ => null,
        },
        (PropertyInducingElement v) =>
            sites.add(ThrowSite(node.methodName, ProviderCreate(v))),
        (FunctionExpression f) => sites.add(ThrowSite(node.methodName, f)),
      );
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    final ConstructorElement? c = node.element;
    if (c != null) sites.add(ThrowSite(node, c));
    super.visitRedirectingConstructorInvocation(node);
  }
}

/// 已解析的 [node] 是不是一次执行代码的访问：读（getter 语境，变量 / getter）或调用
/// （方法 / 函数）；方法 / 函数的 tear-off 不算（没执行就不会抛）。返回被访问的元素。
Element? resolvedAccessTarget(SimpleIdentifier node) {
  if (!node.inGetterContext()) return null;
  final Element? element = node.element;
  if (element == null) return null;
  if (element is MethodElement ||
      element is TopLevelFunctionElement ||
      element is LocalFunctionElement) {
    final AstNode? parent = node.parent;
    final bool invoked =
        parent is MethodInvocation && identical(parent.methodName, node) ||
        parent is FunctionExpressionInvocation &&
            identical(parent.function, node);
    return invoked ? element : null;
  }
  if (element is PropertyAccessorElement || element is VariableElement) {
    return element;
  }
  return null;
}

/// 赋值左边被写的名字节点（`a.b = …` 的 `b`）。
AstNode _nameOf(Expression lhs) => switch (lhs) {
  PrefixedIdentifier() => lhs.identifier,
  PropertyAccess() => lhs.propertyName,
  _ => lhs,
};

// ── 解析树（别的库）：按元素模型解析名字 ───────────────────────────────────────

/// 解析树世界里一个体的名字解析上下文：库、库作用域、外层类型。
final class _Scope {
  const _Scope(this.library, this.scope, this.enclosing);

  final LibraryElement library;
  final Scope scope;
  final InstanceElement? enclosing;
}

/// 局部名字的指代：局部变量 / 形参的声明节点（类型按声明或初始化式取），或局部函数。
final class _Local {
  const _Local(this.declaration);

  final AstNode declaration;
}

final class _ParsedLanguage extends _Language {
  _ParsedLanguage(this.cache);

  final _SessionCache cache;

  /// 局部函数声明节点 → 外层体的上下文。
  final Map<FunctionDeclaration, _Scope> _localScopes =
      <FunctionDeclaration, _Scope>{};

  @override
  bool owns(Element element) => true;

  /// `select` 闭包 → 外层体的上下文。
  final Map<FunctionExpression, _Scope> _closureScopes =
      <FunctionExpression, _Scope>{};

  @override
  bool hasBody(Object target, DerivedFailure failure) {
    if (target is FunctionDeclaration || target is FunctionExpression) {
      return true;
    }
    if (target is ProviderCreate) {
      return cache.inDomainFor(target.variable.library, failure);
    }
    if (target is! Element) return false;
    final LibraryElement? library = target.library;
    return _executableWithBody(target) &&
        library != null &&
        cache.inDomainFor(library, failure);
  }

  @override
  _Body? bodyOf(Object key, DerivedFailure failure) {
    if (key is FunctionDeclaration) {
      final _Scope? scope = _localScopes[key];
      return scope == null
          ? null
          : _Body(<AstNode>[key.functionExpression.body], scope);
    }
    if (key is FunctionExpression) {
      final _Scope? scope = _closureScopes[key];
      return scope == null ? null : _Body(<AstNode>[key.body], scope);
    }
    if (key is ProviderCreate) {
      final _Body? init = bodyOf(key.variable, failure);
      final AstNode? root = init?.roots.firstOrNull;
      return root is Expression ? _Body(_createRoots(root), init!.ctx) : null;
    }
    if (key is! Element) return null;
    final LibraryElement? library = key.library;
    if (library == null || !cache.inDomainFor(library, failure)) return null;
    final ParsedLibraryResult? parsed = cache.parsedLibrary(library);
    if (parsed == null) return null;
    // 没写出来的默认构造：跑类的字段初始化式（声明节点取类的）。
    final Element? owner = key.enclosingElement;
    final bool synthetic =
        key is ConstructorElement && key.isOriginImplicitDefault;
    final Fragment fragment = synthetic && owner is InterfaceElement
        ? owner.firstFragment
        : key.firstFragment;
    final AstNode? node = parsed.getFragmentDeclaration(fragment)?.node;
    final List<AstNode>? roots = switch (node) {
      MethodDeclaration() => <AstNode>[node.body],
      FunctionDeclaration() => <AstNode>[node.functionExpression.body],
      ConstructorDeclaration() => _constructorRoots(node),
      ClassDeclaration() when synthetic => _fieldInitializers(
        node.body.members,
      ),
      VariableDeclaration(:final Expression initializer?) => <AstNode>[
        initializer,
      ],
      _ => null,
    };
    if (roots == null) return null;
    return _Body(
      roots,
      _Scope(
        library,
        key.firstFragment.libraryFragment!.scope,
        owner is InstanceElement ? owner : null,
      ),
    );
  }

  @override
  List<ThrowSite> sitesOf(AstNode root, Object? ctx) {
    final _Scope scope = ctx! as _Scope;
    final _ParsedSites sites = _ParsedSites(this, scope);
    root.accept(sites);
    return sites.sites;
  }

  @override
  DartType? catchType(CatchClause clause, Object? ctx) {
    final TypeAnnotation? type = clause.exceptionType;
    return type is NamedType ? namedType(type, ctx! as _Scope) : null;
  }

  // ── 名字与类型 ──

  /// [type] 按 [scope] 解析到的接口类型（类型实参不展开）。
  DartType? namedType(NamedType type, _Scope scope) {
    final Element? e = _lookupQualified(
      type.importPrefix?.name.lexeme,
      type.name.lexeme,
      scope,
    );
    return e is InterfaceElement ? e.thisType : null;
  }

  Element? _lookupQualified(String? prefix, String name, _Scope scope) {
    if (prefix == null) return scope.scope.lookup(name).getter;
    final Element? p = scope.scope.lookup(prefix).getter;
    return p is PrefixElement ? p.scope.lookup(name).getter : null;
  }

  /// 裸名字 [node] 的指代：局部（[_Local]）、外层类型的成员、库作用域里的声明。
  Object? resolveName(
    SimpleIdentifier node,
    _Scope scope, {
    bool setter = false,
  }) {
    final String name = node.name;
    final _Local? local = _lexical(node, name);
    if (local != null) return local;
    final InstanceElement? owner = scope.enclosing;
    if (owner != null) {
      final Element? member = _member(
        owner,
        name,
        scope.library,
        setter: setter,
      );
      if (member != null) return member;
    }
    final ScopeLookupResult r = scope.scope.lookup(name);
    return setter ? r.setter : r.getter;
  }

  /// 类型 [owner] 里叫 [name] 的成员（含继承与静态）。
  static Element? _member(
    InstanceElement owner,
    String name,
    LibraryElement library, {
    bool setter = false,
  }) {
    if (setter) {
      return owner.getSetter(name) ??
          (owner is InterfaceElement
              ? owner.lookUpSetter(name: name, library: library)
              : null);
    }
    return owner.getGetter(name) ??
        owner.getMethod(name) ??
        (owner is InterfaceElement
            ? owner.lookUpGetter(name: name, library: library) ??
                  owner.lookUpMethod(name: name, library: library)
            : null);
  }

  /// 词法作用域里叫 [name] 的局部（同名局部遮住成员与库声明）。
  _Local? _lexical(AstNode from, String name) {
    for (AstNode? p = from.parent; p != null; p = p.parent) {
      final _Local? hit = _declaredIn(p, name, from);
      if (hit != null) return hit;
      if (p is MethodDeclaration ||
          p is ConstructorDeclaration ||
          p is CompilationUnit) {
        return null;
      }
      if (p is FunctionDeclaration && p.parent is CompilationUnit) return null;
    }
    return null;
  }

  _Local? _declaredIn(AstNode p, String name, AstNode from) {
    FormalParameterList? params;
    if (p is FunctionExpression) params = p.parameters;
    if (p is MethodDeclaration) params = p.parameters;
    if (p is ConstructorDeclaration) params = p.parameters;
    if (params != null) {
      for (final FormalParameter f in params.parameters) {
        if (f.name?.lexeme == name) return _Local(f);
      }
    }
    final List<AstNode> statements = switch (p) {
      Block() => p.statements,
      SwitchMember() => p.statements,
      _ => const <AstNode>[],
    };
    for (final AstNode s in statements) {
      if (s is VariableDeclarationStatement) {
        for (final VariableDeclaration v in s.variables.variables) {
          if (v.name.lexeme == name) return _Local(v);
        }
      } else if (s is FunctionDeclarationStatement) {
        if (s.functionDeclaration.name.lexeme == name) {
          return _Local(s.functionDeclaration);
        }
      } else if (s is PatternVariableDeclarationStatement) {
        if (_patternBinds(s.declaration.pattern, name)) return _Local(s);
      }
    }
    if (p is ForStatement || p is ForElement) {
      final ForLoopParts parts = p is ForStatement
          ? p.forLoopParts
          : (p as ForElement).forLoopParts;
      if (parts is ForEachPartsWithDeclaration &&
          parts.loopVariable.name.lexeme == name) {
        return _Local(parts.loopVariable);
      }
      if (parts is ForPartsWithDeclarations) {
        for (final VariableDeclaration v in parts.variables.variables) {
          if (v.name.lexeme == name) return _Local(v);
        }
      }
      if (parts is ForEachPartsWithPattern &&
          _patternBinds(parts.pattern, name)) {
        return _Local(parts);
      }
    }
    if (p is CatchClause &&
        (p.exceptionParameter?.name.lexeme == name ||
            p.stackTraceParameter?.name.lexeme == name)) {
      return _Local(p);
    }
    final GuardedPattern? guarded = switch (p) {
      SwitchPatternCase() => p.guardedPattern,
      SwitchExpressionCase() => p.guardedPattern,
      CaseClause() => p.guardedPattern,
      _ => null,
    };
    if (guarded != null && _patternBinds(guarded.pattern, name)) {
      return _Local(guarded);
    }
    if (p is IfStatement && p.caseClause != null) {
      if (_patternBinds(p.caseClause!.guardedPattern.pattern, name)) {
        return _Local(p.caseClause!);
      }
    }
    return null;
  }

  static bool _patternBinds(DartPattern pattern, String name) {
    final _PatternNames names = _PatternNames();
    pattern.accept(names);
    return names.names.contains(name);
  }

  /// [e] 的静态类型（查得出来的部分）；局部初始化式的环由 [visiting] 断开。
  DartType? typeOf(Expression e, _Scope scope, [Set<AstNode>? visiting]) {
    final Set<AstNode> seen = visiting ?? <AstNode>{};
    final Expression x = e.unParenthesized;
    switch (x) {
      case ThisExpression():
        return _thisType(scope);
      case SimpleIdentifier():
        return _typeOfRef(resolveName(x, scope), scope, seen);
      case PrefixedIdentifier():
        return _typeOfRef(
          _memberOf(x.prefix, x.identifier.name, scope, seen),
          scope,
          seen,
        );
      case PropertyAccess():
        final Expression? target = x.realTarget;
        return _typeOfRef(
          _memberOf(target, x.propertyName.name, scope, seen),
          scope,
          seen,
        );
      case MethodInvocation():
        final Object? ref = _invoked(x, scope, seen);
        return switch (ref) {
          ConstructorElement() => ref.enclosingElement.thisType,
          ExecutableElement() => ref.returnType,
          _Local(declaration: final FunctionDeclaration f) =>
            f.returnType is NamedType
                ? namedType(f.returnType! as NamedType, scope)
                : null,
          _ => null,
        };
      case InstanceCreationExpression():
        final NamedType t = x.constructorName.type;
        return namedType(t, scope);
      case AwaitExpression():
        final DartType? t = typeOf(x.expression, scope, seen);
        return t is InterfaceType &&
                t.element.name == 'Future' &&
                t.typeArguments.isNotEmpty
            ? t.typeArguments.first
            : t;
      case PostfixExpression() when x.operator.lexeme == '!':
        return typeOf(x.operand, scope, seen);
      case AsExpression():
        final TypeAnnotation t = x.type;
        return t is NamedType ? namedType(t, scope) : null;
      case CascadeExpression():
        return typeOf(x.target, scope, seen);
      default:
        return null;
    }
  }

  DartType? _thisType(_Scope scope) => switch (scope.enclosing) {
    InterfaceElement(:final InterfaceType thisType) => thisType,
    ExtensionElement(:final DartType extendedType) => extendedType,
    _ => null,
  };

  DartType? _typeOfRef(Object? ref, _Scope scope, Set<AstNode> seen) {
    switch (ref) {
      case GetterElement():
        return ref.returnType;
      case VariableElement():
        return ref.type;
      case _Local(:final AstNode declaration):
        if (!seen.add(declaration)) return null;
        final AstNode d = declaration;
        if (d is VariableDeclaration) {
          final AstNode? list = d.parent;
          final TypeAnnotation? declared = list is VariableDeclarationList
              ? list.type
              : null;
          if (declared is NamedType) return namedType(declared, scope);
          final Expression? init = d.initializer;
          return init == null ? null : typeOf(init, scope, seen);
        }
        if (d is FormalParameter && d.type is NamedType) {
          return namedType(d.type! as NamedType, scope);
        }
        if (d is DeclaredIdentifier && d.type is NamedType) {
          return namedType(d.type! as NamedType, scope);
        }
        return null;
      default:
        return null;
    }
  }

  /// `target.name` 里 `name` 的指代：前缀导入里的声明、类型的静态成员、按接收者静态
  /// 类型查到的实例成员（`super` 从外层类型的超类查）。
  Object? _memberOf(
    Expression? target,
    String name,
    _Scope scope,
    Set<AstNode> seen, {
    bool setter = false,
    bool method = false,
  }) {
    if (target == null) {
      final InstanceElement? owner = scope.enclosing;
      return owner == null
          ? null
          : _member(owner, name, scope.library, setter: setter);
    }
    final Expression t = target.unParenthesized;
    if (t is SimpleIdentifier) {
      final Object? ref = resolveName(t, scope);
      if (ref is PrefixElement) {
        final ScopeLookupResult r = ref.scope.lookup(name);
        return setter ? r.setter : r.getter;
      }
      if (ref is InstanceElement) {
        return _member(ref, name, scope.library, setter: setter);
      }
    }
    if (t is PrefixedIdentifier) {
      final Object? ref = resolveName(t.prefix, scope);
      if (ref is PrefixElement) {
        final Element? type = ref.scope.lookup(t.identifier.name).getter;
        if (type is InstanceElement) {
          return _member(type, name, scope.library, setter: setter);
        }
      }
    }
    if (t is SuperExpression) {
      final InstanceElement? owner = scope.enclosing;
      final InterfaceType? sup = owner is InterfaceElement
          ? owner.supertype
          : null;
      return sup == null ? null : _onType(sup, name, scope, setter, method);
    }
    final DartType? type = typeOf(t, scope, seen);
    return type == null ? null : _onType(type, name, scope, setter, method);
  }

  Element? _onType(
    DartType type,
    String name,
    _Scope scope,
    bool setter,
    bool method,
  ) {
    DartType t = type;
    if (t is TypeParameterType) t = t.bound;
    if (t is! InterfaceType) return null;
    if (setter) return t.lookUpSetter(name, scope.library);
    if (method) {
      return t.lookUpMethod(name, scope.library) ??
          t.lookUpGetter(name, scope.library);
    }
    return t.lookUpGetter(name, scope.library) ??
        t.lookUpMethod(name, scope.library);
  }

  /// 调用 [node] 调到的东西：方法 / 函数 / 局部函数，或构造函数（解析树里不带 `new` 的
  /// 构造调用长得像方法调用）。
  Object? _invoked(MethodInvocation node, _Scope scope, Set<AstNode> seen) {
    final Expression? target = node.realTarget;
    final String name = node.methodName.name;
    if (target == null) {
      if (node.isCascaded) return null;
      final Object? ref = resolveName(node.methodName, scope);
      return switch (ref) {
        InterfaceElement() => ref.unnamedConstructor,
        _Local(declaration: final FunctionDeclaration f) => _Local(f),
        _Local() => null,
        _ => ref,
      };
    }
    final Expression t = target.unParenthesized;
    if (t is SimpleIdentifier) {
      final Object? ref = resolveName(t, scope);
      if (ref is InterfaceElement) {
        return ref.getNamedConstructor(name) ??
            _member(ref, name, scope.library);
      }
      if (ref is PrefixElement) {
        final Element? e = ref.scope.lookup(name).getter;
        return e is InterfaceElement ? e.unnamedConstructor : e;
      }
    }
    return _memberOf(target, name, scope, seen, method: true);
  }

  /// 局部函数声明 [f] 在 [scope] 里（调用它时取体要用）。
  _Local localFunction(FunctionDeclaration f, _Scope scope) {
    _localScopes[f] = scope;
    return _Local(f);
  }
}

class _PatternNames extends CodeVisitor {
  final Set<String> names = <String>{};

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    names.add(node.name.lexeme);
    super.visitDeclaredVariablePattern(node);
  }
}

/// 解析树里一个体的访问 / 抛出点（闭包与嵌套局部函数声明的体除外；交给 SDK 同步回调
/// 成员的闭包并入这个体，见 [_ResolvedSites]）。
class _ParsedSites extends CodeVisitor {
  _ParsedSites(this.language, this.scope);

  final _ParsedLanguage language;
  final _Scope scope;
  final List<ThrowSite> sites = <ThrowSite>[];

  /// 局部变量按词法作用域解析到的声明节点认。
  late final LocalFacts _locals = SyntacticLocalFacts((SimpleIdentifier name) {
    final Object? ref = language.resolveName(name, scope);
    return ref is _Local ? ref.declaration : null;
  });

  void _add(AstNode node, Object? ref) {
    final Object? target = switch (ref) {
      _Local(declaration: final FunctionDeclaration f) =>
        language.localFunction(f, scope).declaration,
      _Local() => null,
      Element() => ref,
      _ => null,
    };
    if (target != null) sites.add(ThrowSite(node, target));
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (node.parent is FunctionDeclaration) return;
    if (_enterInlineClosure(node, _callee)) node.body.accept(this);
  }

  /// 解析树里调用落到的元素（查不到 = null，不当同步回调）。
  Element? _callee(AstNode call) => switch (call) {
    MethodInvocation() => _element(language._invoked(call, scope, <AstNode>{})),
    _ => null,
  };

  @override
  void visitFunctionDeclarationStatement(FunctionDeclarationStatement node) {}

  @override
  void visitThrowExpression(ThrowExpression node) {
    final DartType? type = language.typeOf(node.expression, scope);
    if (isPrefsNotLoaded(type)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.prefs));
    } else if (isRuntimeError(type)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.runtime));
    }
    super.visitThrowExpression(node);
  }

  /// 解析树没有静态类型：操作数的类型查得出来时按 [isUntypedOperand] 判；查不出来、操作数
  /// 又是下标（`json['k'] as String`，解码结果的典型形状）时也算。
  @override
  void visitAsExpression(AsExpression node) {
    final Expression operand = node.expression.unParenthesized;
    final DartType? type = language.typeOf(operand, scope);
    if ((isUntypedOperand(type) ||
            (type == null && operand is IndexExpression)) &&
        !_typeChecked(node, _locals) &&
        !coveredByCallee(node)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.runtime));
    }
    super.visitAsExpression(node);
  }

  void _shape(AstNode node) {
    if (isUntrustedShapeOp(
          node,
          typeOf: (Expression e) => language.typeOf(e, scope),
          locals: _locals,
          // 解析树里查得到、落在本仓库的同名方法按体派生，不当 SDK 查找；查不到的按名字认。
          sdkMember: (MethodInvocation call) {
            final Object? invoked = language._invoked(call, scope, <AstNode>{});
            return invoked is! _Local &&
                !(invoked is Element &&
                    invoked.library != null &&
                    isRepoSource(invoked.library!));
          },
        ) &&
        !coveredByCallee(node)) {
      sites.add(ThrowSite(node, null, direct: DerivedFailure.runtime));
    }
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    _shape(node);
    super.visitPostfixExpression(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    _shape(node);
    super.visitIndexExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _shape(node);
    final Object? invoked = language._invoked(node, scope, <AstNode>{});
    final NodeList<Argument> args = node.argumentList.arguments;
    if (args.isNotEmpty && invoked is Element && isProviderRead(invoked)) {
      providerParts(
        args.first.argumentExpression,
        (Expression name) => switch (name) {
          SimpleIdentifier() => _element(language.resolveName(name, scope)),
          PrefixedIdentifier() => _element(
            language._memberOf(
              name.prefix,
              name.identifier.name,
              scope,
              <AstNode>{},
            ),
          ),
          PropertyAccess() => _element(
            language._memberOf(
              name.realTarget,
              name.propertyName.name,
              scope,
              <AstNode>{},
            ),
          ),
          MethodInvocation() => _element(
            language._invoked(name, scope, <AstNode>{}),
          ),
          _ => null,
        },
        (PropertyInducingElement v) =>
            sites.add(ThrowSite(node.methodName, ProviderCreate(v))),
        (FunctionExpression f) {
          language._closureScopes[f] = scope;
          sites.add(ThrowSite(node.methodName, f));
        },
      );
    }
    _add(node.methodName, invoked);
    // 方法名本身不再按裸名字认一次。
    syntacticReceiver(node)?.accept(this);
    node.typeArguments?.accept(this);
    node.argumentList.accept(this);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final DartType? type = language.namedType(node.constructorName.type, scope);
    final String? named = node.constructorName.name?.name;
    if (type is InterfaceType) {
      final ConstructorElement? c = named == null
          ? type.element.unnamedConstructor
          : type.element.getNamedConstructor(named);
      if (c != null) sites.add(ThrowSite(node.constructorName, c));
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    final InstanceElement? owner = scope.enclosing;
    final InterfaceElement? sup = owner is InterfaceElement
        ? owner.supertype?.element
        : null;
    final String? named = node.constructorName?.name;
    final ConstructorElement? c = named == null
        ? sup?.unnamedConstructor
        : sup?.getNamedConstructor(named);
    if (c != null) sites.add(ThrowSite(node, c));
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    final InstanceElement? owner = scope.enclosing;
    final String? named = node.constructorName?.name;
    if (owner is InterfaceElement) {
      final ConstructorElement? c = named == null
          ? owner.unnamedConstructor
          : owner.getNamedConstructor(named);
      if (c != null) sites.add(ThrowSite(node, c));
    }
    super.visitRedirectingConstructorInvocation(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    _shape(node);
    node.prefix.accept(this);
    if (node.identifier.inGetterContext()) {
      _add(
        node.identifier,
        _readable(
          language._memberOf(
            node.prefix,
            node.identifier.name,
            scope,
            <AstNode>{},
          ),
        ),
      );
    }
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    _shape(node);
    syntacticReceiver(node)?.accept(this);
    if (node.propertyName.inGetterContext()) {
      _add(
        node.propertyName,
        _readable(
          language._memberOf(
            node.realTarget,
            node.propertyName.name,
            scope,
            <AstNode>{},
          ),
        ),
      );
    }
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    final Object? setter = switch (lhs) {
      SimpleIdentifier() => language.resolveName(lhs, scope, setter: true),
      PrefixedIdentifier() => language._memberOf(
        lhs.prefix,
        lhs.identifier.name,
        scope,
        <AstNode>{},
        setter: true,
      ),
      PropertyAccess() => language._memberOf(
        lhs.realTarget,
        lhs.propertyName.name,
        scope,
        <AstNode>{},
        setter: true,
      ),
      _ => null,
    };
    if (setter is SetterElement) _add(_nameOf(lhs), setter);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.inDeclarationContext() || !node.inGetterContext()) return;
    final AstNode? parent = node.parent;
    if (parent is Label || parent is ConstructorName) return;
    _add(node, _readable(language.resolveName(node, scope)));
  }

  static Element? _element(Object? ref) => ref is Element ? ref : null;

  /// 读（不是调用）一个名字时，方法 / 函数是 tear-off，不执行。
  static Object? _readable(Object? ref) => switch (ref) {
    MethodElement() || TopLevelFunctionElement() => null,
    _Local(declaration: FunctionDeclaration()) => null,
    _ => ref,
  };
}
