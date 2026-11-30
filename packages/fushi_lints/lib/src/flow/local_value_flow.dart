import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

/// 规则共用的「局部值流」：一个编译单元里，值在表达式与量之间怎么传。
///
/// 一条要追数据流的规则只写自己的**领域**——哪些表达式凭空产生一个带种类的值
/// （[LocalValueFlow.sourceOf]），读一个成员时种类怎么变（[LocalValueFlow.memberOf]）
/// ——值怎么传全在这里写一次，各规则共用：
///
/// - **抽象值**（[FlowValue]）：领域种类 [FlowAtom]，「元素是 X 的集合 / 流」[FlowMany]，
///   「某个 record 字段是 X」[FlowField]。`Future<X>` 与 X 同值（`await` 透明）。嵌套
///   深度有上限（[maxFlowDepth]），保证不动点收敛。
/// - **透明表达式**只有一份（[flowOperands]）：括号、`await`、`as`、`!`、`??` 两侧、条件
///   两支、switch 表达式各分支、赋值表达式的右侧。求值（[LocalValueFlow.valuesOf]）与
///   规则往上找「值流到哪」（[flowParent]）都只经它。
/// - **绑定点**：变量 / 字段 / 顶层变量的初始化与赋值（getter / setter 归到字段）；模式
///   绑定——`if-case` / 集合里的 `if-case` / switch 语句 / switch 表达式 / 模式变量声明 /
///   模式赋值 / 带模式的 for-in，模式按结构拆（变量、cast、`?` / `!`、与 / 或、列表、
///   map、record 按位置或名字、对象模式的字段按读成员）；for-in 变量；集合 / 流元素回调
///   的形参；同单元构造函数（含 factory、字段形参、super 形参、初始化列表）与局部函数的
///   实参 → 形参；闭包捕获的量就是外层那个元素，天然共用。
/// - **集合**：字面量（collection-for / if / 展开、map 字面量的值）、`add` / `insert` /
///   `addAll` / `insertAll` / 下标写 / `putIfAbsent` / `update`（含级联）、保持元素的链、
///   闭包返回值的 `map` / `expand`、`Future.wait`、`List.of` / `from`、`.values`；取元素：
///   下标、`first` / `last` / `single`、`elementAt` / `firstWhere` …、for 变量、元素回调
///   形参。
/// - **record**：字面量的字段带值，`$n` / 命名字段取回；集合里的 record 走取元素。
/// - **同单元函数**：顶层函数 / 方法 / 显式 getter 按调用点的实参值（经
///   `correspondingParameter` 对到形参）看一层，返回值按被调函数自己的数据流判；局部
///   函数与构造函数的形参在整个单元上合并（不区分调用点）。
///
/// **边界**：跨库调用、经函数类型变量调用的闭包、`StreamController` / 隔离区消息流转、
/// 同单元函数第二层以下的调用，这里看不见；用到本工具的规则在自己的头注释里写明由什么
/// 兜底。
abstract class LocalValueFlow {
  LocalValueFlow(this.unit, this.root, {this.depth = 0});

  /// 所在编译单元。
  final CompilationUnit unit;

  /// 被看的那段代码：整个编译单元（depth 0），或看一层的被调函数（depth 1）。
  final AstNode root;

  /// 0 = 整个单元；1 = 被调函数（不再往下看）。
  final int depth;

  final Map<Element, Set<FlowValue>> _facts = <Element, Set<FlowValue>>{};
  int _size = 0;
  final Map<(Element, String), LocalValueFlow> _callees =
      <(Element, String), LocalValueFlow>{};

  /// 正在展开返回值的局部函数（防递归）。
  final Set<FunctionExpression> _expandingLocals = <FunctionExpression>{};

  // ── 领域（各规则实现） ─────────────────────────────────────────────────────

  /// 不经别的量、按元素 / 类型直接产生的值（如目录枚举调用是「实体的集合」）。[x] 已经
  /// 不是透明表达式。可以用 [valuesOf] / [refersTo] 看子表达式。
  Set<FlowValue> sourceOf(Expression x);

  /// 接收者装着 [receiver] 时读成员（getter、方法调用、对象模式的字段）得到的领域值。
  /// [member] 是解析出的成员（可能是扩展成员或 null），[receiverType] 是接收者的静态
  /// 类型（解析不到成员时按它认）。
  Set<FlowValue> memberOf(
    Set<FlowValue> receiver,
    Element? member,
    String name,
    DartType? receiverType,
  );

  /// 同一个领域在被调函数 [root] 上的数据流。
  LocalValueFlow nested(AstNode root, int depth);

  // ── 不动点 ────────────────────────────────────────────────────────────────

  /// 在 [root] 上求不动点。
  void run() {
    int before;
    do {
      before = _size;
      root.accept(_Collect(this));
    } while (_size != before);
  }

  /// 把 [values] 流进 [element]（变量 / 字段 / 形参）。
  void bind(Element? element, Iterable<FlowValue> values) {
    final Element? key = flowKey(element);
    if (key == null) return;
    Set<FlowValue>? set;
    for (final FlowValue v in values) {
      if (v.depth > maxFlowDepth) continue;
      set ??= _facts.putIfAbsent(key, () => <FlowValue>{});
      if (set.add(v)) _size++;
    }
  }

  /// [element] 装着的值。
  Set<FlowValue> factsOf(Element? element) =>
      _facts[flowKey(element)] ?? const <FlowValue>{};

  /// [node] 的子树里引用了装着 [value] 的量。
  bool refersTo(AstNode node, FlowValue value) {
    final _Refers refers = _Refers(this, value);
    node.accept(refers);
    return refers.found;
  }

  // ── 表达式装着什么 ────────────────────────────────────────────────────────

  /// [e] 可能装着的值。
  Set<FlowValue> valuesOf(Expression e) {
    final List<Expression>? passed = flowOperands(e);
    if (passed != null) {
      return <FlowValue>{for (final Expression o in passed) ...valuesOf(o)};
    }
    final Set<FlowValue> out = <FlowValue>{...sourceOf(e)};
    switch (e) {
      case SimpleIdentifier():
        out
          ..addAll(factsOf(e.element))
          ..addAll(_getterReturns(e.element));
      case PrefixedIdentifier():
        if (e.prefix.element is PrefixElement) {
          out
            ..addAll(factsOf(e.identifier.element))
            ..addAll(_getterReturns(e.identifier.element));
        } else {
          out.addAll(
            readMember(
              valuesOf(e.prefix),
              e.identifier.element,
              e.identifier.name,
              e.prefix.staticType,
            ),
          );
        }
      case PropertyAccess():
        final Expression target = e.realTarget;
        out.addAll(
          readMember(
            valuesOf(target),
            e.propertyName.element,
            e.propertyName.name,
            target.staticType,
          ),
        );
      case MethodInvocation():
        out.addAll(_invocationValues(e));
      case IndexExpression():
        out.addAll(elementsOf(valuesOf(e.realTarget)));
      case ListLiteral(:final NodeList<CollectionElement> elements):
      case SetOrMapLiteral(:final NodeList<CollectionElement> elements):
        for (final CollectionElement c in elements) {
          out.addAll(manyOf(_elementValues(c)));
        }
      case RecordLiteral():
        int position = 0;
        for (final RecordLiteralField field in e.fields) {
          final String name = field is RecordLiteralNamedField
              ? field.name.lexeme
              : '\$${++position}';
          for (final FlowValue v in valuesOf(field.fieldExpression)) {
            out.add(FlowField(name, v));
          }
        }
      case CascadeExpression():
        out.addAll(valuesOf(e.target));
        for (final Expression section in e.cascadeSections) {
          out.addAll(manyOf(_sectionWrites(section)));
        }
      case InstanceCreationExpression():
        // `List.of(xs)` / `List.from(xs)` / `Set.of(…)`：元素照搬。
        if (_isCoreCollection(e.staticType)) {
          for (final Expression v in argumentValues(e.argumentList)) {
            out.addAll(valuesOf(v).whereType<FlowMany>());
          }
        }
      default:
        break;
    }
    return out;
  }

  /// [e] 装着 [value]。
  bool holds(Expression e, FlowValue value) => valuesOf(e).contains(value);

  /// 读成员：record 字段、集合取元素 / `.values`、本单元字段的值、同单元显式 getter 的
  /// 返回值，再加领域自己的 [memberOf]。
  Set<FlowValue> readMember(
    Set<FlowValue> receiver,
    Element? member,
    String name,
    DartType? receiverType,
  ) {
    final Set<FlowValue> out = <FlowValue>{
      ...factsOf(member),
      ..._getterReturns(member),
    };
    for (final FlowValue v in receiver) {
      if (v is FlowField && v.name == name) out.add(v.value);
      if (v is FlowMany) {
        if (_elementGetters.contains(name)) out.add(v.element);
        if (name == 'values') out.add(v);
      }
    }
    out.addAll(memberOf(receiver, member, name, receiverType));
    return out;
  }

  Set<FlowValue> _invocationValues(MethodInvocation x) {
    final Set<FlowValue> out = <FlowValue>{};
    final String name = x.methodName.name;
    final Element? element = x.methodName.element;
    final Expression? target = x.realTarget;
    if (target != null) {
      final Set<FlowValue> receiver = valuesOf(target);
      if (_elementMethods.contains(name)) out.addAll(elementsOf(receiver));
      if (_keepsElements.contains(name)) {
        out.addAll(receiver.whereType<FlowMany>());
      }
      if (_mapsElements.contains(name)) {
        final bool expands = name == 'expand' || name == 'asyncExpand';
        for (final Expression a in argumentValues(x.argumentList)) {
          for (final FlowValue r in closureReturns(a)) {
            if (!expands) {
              out.addAll(manyOf(<FlowValue>[r]));
            } else if (r is FlowMany) {
              out.add(r);
            }
          }
        }
      }
      out.addAll(memberOf(receiver, element, name, target.staticType));
    }
    if (name == 'wait' && _isStaticOf(x, 'Future', 'dart:async')) {
      for (final Expression v in argumentValues(x.argumentList)) {
        out.addAll(valuesOf(v).whereType<FlowMany>());
      }
    }
    out.addAll(calleeReturns(element, bindingsOf(x.argumentList)));
    final FunctionExpression? local = _localFunctions[flowKey(element)];
    // 递归的局部函数：递归调用那一层不再展开（它的返回值就是外层正在收的这一组）。
    if (local != null && _expandingLocals.add(local)) {
      try {
        out.addAll(_returnsIn(this, local));
      } finally {
        _expandingLocals.remove(local);
      }
    }
    return out;
  }

  /// 集合字面量的一个元素带出的值（还没包成集合）。
  Set<FlowValue> _elementValues(CollectionElement element) => switch (element) {
    Expression() => valuesOf(element),
    ForElement(:final CollectionElement body) => _elementValues(body),
    IfElement(
      :final CollectionElement thenElement,
      :final CollectionElement? elseElement,
    ) =>
      <FlowValue>{
        ..._elementValues(thenElement),
        if (elseElement != null) ..._elementValues(elseElement),
      },
    SpreadElement(:final Expression expression) => elementsOf(
      valuesOf(expression),
    ),
    MapLiteralEntry(:final Expression value) => valuesOf(value),
    _ => const <FlowValue>{},
  };

  /// 级联的一段写进接收者的元素值（还没包成集合）。
  Set<FlowValue> _sectionWrites(Expression section) => switch (section) {
    MethodInvocation() => writtenElements(section),
    AssignmentExpression(:final Expression leftHandSide)
        when leftHandSide is IndexExpression =>
      valuesOf(section.rightHandSide),
    _ => const <FlowValue>{},
  };

  /// [call] 写进它接收者的元素值（`add` / `insert` / `addAll` / `insertAll` /
  /// `putIfAbsent` / `update`）。
  Set<FlowValue> writtenElements(MethodInvocation call) {
    final String name = call.methodName.name;
    final Iterable<Expression> arguments = argumentValues(call.argumentList);
    if (_addsElement.contains(name)) {
      return <FlowValue>{for (final Expression v in arguments) ...valuesOf(v)};
    }
    if (_addsElements.contains(name)) {
      return <FlowValue>{
        for (final Expression v in arguments) ...elementsOf(valuesOf(v)),
      };
    }
    if (name == 'putIfAbsent' || name == 'update') {
      return <FlowValue>{
        for (final Expression v in arguments) ...closureReturns(v),
      };
    }
    return const <FlowValue>{};
  }

  /// [argument] 是闭包时它返回的值（`=>` 与 `return`，不进嵌套闭包）。
  Set<FlowValue> closureReturns(Expression argument) =>
      argument is FunctionExpression
      ? _returnsIn(this, argument)
      : const <FlowValue>{};

  // ── 同单元函数（看一层） ──────────────────────────────────────────────────

  /// 本编译单元里的顶层函数、方法与显式 getter（按元素查声明）。
  late final Map<Element, AstNode> _callables = _index().callables;

  /// 本编译单元里的构造函数（含 factory）。
  late final Set<Element> _constructors = _index().constructors;

  /// 本编译单元里的局部函数。
  late final Map<Element, FunctionExpression> _localFunctions = _index().locals;

  _IndexDeclarations? _indexCache;
  _IndexDeclarations _index() {
    final _IndexDeclarations? cached = _indexCache;
    if (cached != null) return cached;
    final _IndexDeclarations index = _IndexDeclarations();
    unit.accept(index);
    return _indexCache = index;
  }

  /// [element] 是本单元里的顶层函数 / 方法 / 显式 getter，且还能往里看（只看一层）。
  bool declaredCallable(Element? element) =>
      depth == 0 &&
      element != null &&
      _callables.containsKey(flowKeyOfCallable(element));

  /// 调用的实参按 `correspondingParameter` 对到形参：形参 → 实参装着的值。
  Map<Element, Set<FlowValue>> bindingsOf(ArgumentList arguments) {
    final Map<Element, Set<FlowValue>> out = <Element, Set<FlowValue>>{};
    for (final Argument a in arguments.arguments) {
      final Element? parameter = a.correspondingParameter?.baseElement;
      if (parameter == null) continue;
      final Set<FlowValue> values = valuesOf(a.argumentExpression);
      if (values.isNotEmpty) {
        out.putIfAbsent(parameter, () => <FlowValue>{}).addAll(values);
      }
    }
    return out;
  }

  /// 被调声明 [function] 的形参按位置预置成 [positional]（引用传参，如 `fold(0, add)`）。
  Map<Element, Set<FlowValue>> positionalBindings(
    Element? function,
    List<Set<FlowValue>> positional,
  ) {
    final AstNode? declaration = _callables[flowKeyOfCallable(function)];
    final FormalParameterList? parameters = switch (declaration) {
      FunctionDeclaration(:final FunctionExpression functionExpression) =>
        functionExpression.parameters,
      MethodDeclaration(:final FormalParameterList? parameters) => parameters,
      _ => null,
    };
    final List<FormalParameter> list =
        parameters?.parameters ?? const <FormalParameter>[];
    return <Element, Set<FlowValue>>{
      for (int i = 0; i < list.length && i < positional.length; i++)
        if (list[i].declaredFragment?.element case final Element p
            when positional[i].isNotEmpty)
          p: positional[i],
    };
  }

  /// [function] 在 [bindings] 预置下的数据流；不是同单元函数、或已经在被调函数里
  /// （只看一层）时为 null。
  LocalValueFlow? calleeFlow(
    Element? function,
    Map<Element, Set<FlowValue>> bindings,
  ) {
    if (!declaredCallable(function)) return null;
    final Element key = flowKeyOfCallable(function)!;
    final List<String> parts = <String>[
      for (final MapEntry<Element, Set<FlowValue>> b in bindings.entries)
        '${b.key.name}@${b.key.firstFragment.offset}='
            '${(b.value.map((FlowValue v) => '$v').toList()..sort()).join('|')}',
    ]..sort();
    final (Element, String) cacheKey = (key, parts.join(';'));
    final LocalValueFlow? cached = _callees[cacheKey];
    if (cached != null) return cached;
    final LocalValueFlow inner = nested(_callables[key]!, depth + 1);
    for (final MapEntry<Element, Set<FlowValue>> b in bindings.entries) {
      inner.bind(b.key, b.value);
    }
    _callees[cacheKey] = inner;
    inner.run();
    return inner;
  }

  /// 同单元函数在 [bindings] 预置下返回的值（在它自己的数据流里判）。
  Set<FlowValue> calleeReturns(
    Element? function,
    Map<Element, Set<FlowValue>> bindings,
  ) {
    final LocalValueFlow? inner = calleeFlow(function, bindings);
    if (inner == null) return const <FlowValue>{};
    return _returnsIn(inner, inner.root);
  }

  Set<FlowValue> _getterReturns(Element? element) {
    final Element? base = element?.baseElement;
    if (base is! GetterElement || !declaredCallable(base)) {
      return const <FlowValue>{};
    }
    return calleeReturns(base, const <Element, Set<FlowValue>>{});
  }

  /// 实参落到同单元构造函数（含 factory）或局部函数的形参：在整个单元上合并。顶层函数 /
  /// 方法不在这里——它们按调用点看一层（[calleeFlow]）。
  void _bindArguments(ArgumentList arguments) {
    for (final Argument a in arguments.arguments) {
      final FormalParameterElement? parameter =
          a.correspondingParameter?.baseElement;
      final Element? owner = parameter?.enclosingElement?.baseElement;
      if (owner == null) continue;
      if (_constructors.contains(owner) || _localFunctions.containsKey(owner)) {
        _bindParameter(parameter, valuesOf(a.argumentExpression));
      }
    }
  }

  void _bindParameter(FormalParameterElement? parameter, Set<FlowValue> v) {
    if (parameter == null || v.isEmpty) return;
    bind(parameter, v);
    if (parameter is FieldFormalParameterElement) bind(parameter.field, v);
    if (parameter is SuperFormalParameterElement) {
      _bindParameter(parameter.superConstructorParameter?.baseElement, v);
    }
  }

  /// 模式 [pattern] 匹配一个装着 [values] 的值：按结构把值流给模式变量。
  void bindPattern(DartPattern pattern, Set<FlowValue> values) {
    if (values.isEmpty) return;
    switch (pattern) {
      case DeclaredVariablePattern():
        bind(pattern.declaredFragment?.element, values);
      case AssignedVariablePattern():
        bind(pattern.element, values);
      case CastPattern(:final DartPattern pattern):
      case NullCheckPattern(:final DartPattern pattern):
      case NullAssertPattern(:final DartPattern pattern):
      case ParenthesizedPattern(:final DartPattern pattern):
        bindPattern(pattern, values);
      case LogicalAndPattern(
        :final DartPattern leftOperand,
        :final DartPattern rightOperand,
      ):
      case LogicalOrPattern(
        :final DartPattern leftOperand,
        :final DartPattern rightOperand,
      ):
        bindPattern(leftOperand, values);
        bindPattern(rightOperand, values);
      case ListPattern():
        for (final ListPatternElement element in pattern.elements) {
          switch (element) {
            case RestPatternElement(:final DartPattern? pattern):
              if (pattern != null) {
                bindPattern(pattern, values.whereType<FlowMany>().toSet());
              }
            case DartPattern():
              bindPattern(element, elementsOf(values));
            default:
              break;
          }
        }
      case MapPattern():
        for (final MapPatternElement element in pattern.elements) {
          if (element is MapPatternEntry) {
            bindPattern(element.value, elementsOf(values));
          }
        }
      case RecordPattern():
        int position = 0;
        for (final PatternField field in pattern.fields) {
          final String? name = field.name == null
              ? '\$${++position}'
              : field.effectiveName;
          if (name == null) continue;
          bindPattern(field.pattern, <FlowValue>{
            for (final FlowValue v in values)
              if (v is FlowField && v.name == name) v.value,
          });
        }
      case ObjectPattern():
        for (final PatternField field in pattern.fields) {
          final String? name = field.effectiveName;
          if (name == null) continue;
          bindPattern(
            field.pattern,
            readMember(values, field.element, name, pattern.type.type),
          );
        }
      default:
        break;
    }
  }
}

/// 抽象值（见 [LocalValueFlow]）。
sealed class FlowValue {
  const FlowValue();

  /// 嵌套深度：领域种类是 0。
  int get depth;
}

/// 领域自己的一种值（如「目录枚举出的实体」「文件大小」）。
final class FlowAtom extends FlowValue {
  const FlowAtom(this.kind);

  final Object kind;

  @override
  int get depth => 0;

  @override
  bool operator ==(Object other) => other is FlowAtom && other.kind == kind;

  @override
  int get hashCode => kind.hashCode;

  @override
  String toString() => '$kind';
}

/// 元素是 [element] 的集合 / 流（map 按它的值算）。
final class FlowMany extends FlowValue {
  const FlowMany(this.element);

  final FlowValue element;

  @override
  int get depth => element.depth + 1;

  @override
  bool operator ==(Object other) =>
      other is FlowMany && other.element == element;

  @override
  int get hashCode => Object.hash(FlowMany, element);

  @override
  String toString() => '[$element]';
}

/// record 的字段 [name]（位置字段是 `$1` `$2` …）装着 [value]。
final class FlowField extends FlowValue {
  const FlowField(this.name, this.value);

  final String name;
  final FlowValue value;

  @override
  int get depth => value.depth + 1;

  @override
  bool operator ==(Object other) =>
      other is FlowField && other.name == name && other.value == value;

  @override
  int get hashCode => Object.hash(FlowField, name, value);

  @override
  String toString() => '($name: $value)';
}

/// 抽象值嵌套深度的上限（集合套集合、record 套集合……超过就不再追）。
const int maxFlowDepth = 4;

/// 从「X 的集合」取出的元素值。
Set<FlowValue> elementsOf(Set<FlowValue> values) => <FlowValue>{
  for (final FlowValue v in values)
    if (v is FlowMany) v.element,
};

/// 把元素值包成「它们的集合」。
Set<FlowValue> manyOf(Iterable<FlowValue> elements) => <FlowValue>{
  for (final FlowValue v in elements)
    if (v.depth < maxFlowDepth) FlowMany(v),
};

/// [values] 里某一层装着 [atom]（直接、集合元素或 record 字段里）。
bool carriesAtom(Set<FlowValue> values, FlowAtom atom) {
  bool carries(FlowValue v) => switch (v) {
    FlowAtom() => v == atom,
    FlowMany(:final FlowValue element) => carries(element),
    FlowField(:final FlowValue value) => carries(value),
  };
  return values.any(carries);
}

/// 量的键：同一个元素的 getter / setter 归到它们所属的字段 / 顶层变量；泛型替换出来的
/// 成员归到声明本身。
Element? flowKey(Element? element) {
  final Element? base = element?.baseElement;
  return base is PropertyAccessorElement ? base.variable : base;
}

/// 可调用声明的键（getter 不归到字段）。
Element? flowKeyOfCallable(Element? element) => element?.baseElement;

/// 值可能直接来自的子表达式；[e] 不是透明表达式时为 null。透明表达式只在这里列一次。
List<Expression>? flowOperands(Expression e) => switch (e) {
  ParenthesizedExpression(:final Expression expression) => <Expression>[
    expression,
  ],
  AwaitExpression(:final Expression expression) => <Expression>[expression],
  AsExpression(:final Expression expression) => <Expression>[expression],
  PostfixExpression(:final Expression operand)
      when e.operator.type == TokenType.BANG =>
    <Expression>[operand],
  BinaryExpression(
    :final Expression leftOperand,
    :final Expression rightOperand,
  )
      when e.operator.type == TokenType.QUESTION_QUESTION =>
    <Expression>[leftOperand, rightOperand],
  ConditionalExpression(
    :final Expression thenExpression,
    :final Expression elseExpression,
  ) =>
    <Expression>[thenExpression, elseExpression],
  SwitchExpression(:final NodeList<SwitchExpressionCase> cases) => <Expression>[
    for (final SwitchExpressionCase c in cases) c.expression,
  ],
  AssignmentExpression(:final Expression rightHandSide)
      when e.operator.type == TokenType.EQ =>
    <Expression>[rightHandSide],
  AssignmentExpression(
    :final Expression leftHandSide,
    :final Expression rightHandSide,
  )
      when e.operator.type == TokenType.QUESTION_QUESTION_EQ =>
    <Expression>[leftHandSide, rightHandSide],
  _ => null,
};

/// [e] 的值直接流进的外层表达式（[e] 是它的 [flowOperands] 之一）；没有为 null。
Expression? flowParent(Expression e) {
  AstNode? parent = e.parent;
  if (parent is SwitchExpressionCase) parent = parent.parent;
  if (parent is Expression &&
      (flowOperands(parent)?.any((Expression o) => identical(o, e)) ?? false)) {
    return parent;
  }
  return null;
}

/// 剥掉只有一个操作数的透明表达式（`(x)`、`await x`、`x as T`、`x!`）。
Expression stripFlow(Expression e) {
  Expression inner = e;
  while (true) {
    final List<Expression>? operands = flowOperands(inner);
    if (operands == null || operands.length != 1) return inner;
    inner = operands.single;
  }
}

/// 写操作的目标（变量 / 字段）。
Element? flowWriteTarget(Expression? target) {
  if (target == null) return null;
  final Expression x = stripFlow(target);
  return switch (x) {
    SimpleIdentifier() => flowKey(x.element),
    PrefixedIdentifier() => flowKey(x.identifier.element),
    PropertyAccess() => flowKey(x.propertyName.element),
    _ => null,
  };
}

/// 实参的值（位置实参与命名实参一样看）。
Iterable<Expression> argumentValues(ArgumentList arguments) =>
    arguments.arguments.map((Argument a) => a.argumentExpression);

/// 经过这些方法，集合 / 流里的元素还是原来那些（一部分）。
const Set<String> _keepsElements = <String>{
  'where',
  'whereType',
  'toList',
  'toSet',
  'cast',
  'skip',
  'skipWhile',
  'take',
  'takeWhile',
  'followedBy',
  'handleError',
  'distinct',
  'timeout',
  'asBroadcastStream',
};

/// 闭包返回什么，结果的元素就是什么。
const Set<String> _mapsElements = <String>{
  'map',
  'asyncMap',
  'expand',
  'asyncExpand',
};

/// 集合 / 流上这些方法的闭包，第一个形参是集合元素。
const Set<String> _elementCallbacks = <String>{
  'forEach',
  'listen',
  'map',
  'asyncMap',
  'expand',
  'asyncExpand',
  'where',
  'any',
  'every',
  'firstWhere',
  'lastWhere',
  'singleWhere',
  'takeWhile',
  'skipWhile',
};

/// 集合 / 流上这些方法的闭包，所有形参都是集合元素。
const Set<String> _pairCallbacks = <String>{'reduce', 'sort'};

/// 集合上取一个元素的 getter。
const Set<String> _elementGetters = <String>{'first', 'last', 'single'};

/// 集合上取一个元素的方法。
const Set<String> _elementMethods = <String>{
  'elementAt',
  'firstWhere',
  'lastWhere',
  'singleWhere',
  'removeAt',
  'removeLast',
};

/// 写进集合：实参是元素。
const Set<String> _addsElement = <String>{'add', 'insert'};

/// 写进集合：实参是一批元素。
const Set<String> _addsElements = <String>{'addAll', 'insertAll'};

/// 集合 / 流方法 [method] 的闭包 [parameters] 里哪些是集合元素。
Iterable<FormalParameter> elementCallbackParameters(
  String method,
  List<FormalParameter> parameters,
) => switch (method) {
  _ when _pairCallbacks.contains(method) => parameters,
  'fold' => parameters.skip(1).take(1),
  _ when _elementCallbacks.contains(method) => parameters.take(1),
  _ => const <FormalParameter>[],
};

/// [node] 是 [library] 里 [className] 的静态方法调用（`Future.wait(…)`）。
bool _isStaticOf(MethodInvocation node, String className, String library) {
  final Element? owner = node.methodName.element?.enclosingElement;
  return owner is InterfaceElement &&
      owner.name == className &&
      owner.library.uri.toString() == library;
}

/// `dart:core` 的 `Iterable` / `Map`（及子类型）。
bool _isCoreCollection(DartType? type) {
  if (type is! InterfaceType) return false;
  bool matches(InterfaceType t) =>
      (t.element.name == 'Iterable' || t.element.name == 'Map') &&
      t.element.library.uri.toString() == 'dart:core';
  return matches(type) || type.allSupertypes.any(matches);
}

/// [function]（声明或闭包）在 [flow] 里返回的值。
Set<FlowValue> _returnsIn(LocalValueFlow flow, AstNode function) {
  final FlowReturns returns = FlowReturns(function);
  function.accept(returns);
  return <FlowValue>{
    for (final Expression v in returns.values) ...flow.valuesOf(v),
  };
}

/// 一轮收集：所有绑定点（见 [LocalValueFlow]）。
class _Collect extends RecursiveAstVisitor<void> {
  _Collect(this.flow);

  final LocalValueFlow flow;

  @override
  void visitComment(Comment node) {}

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? initializer = node.initializer;
    if (initializer != null) {
      flow.bind(node.declaredFragment?.element, flow.valuesOf(initializer));
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final TokenType op = node.operator.type;
    final Expression left = node.leftHandSide;
    if (left is IndexExpression) {
      // `xs[k] = x`：一个值写进集合。
      flow.bind(
        flowWriteTarget(left.realTarget),
        manyOf(flow.valuesOf(node.rightHandSide)),
      );
    } else if (op == TokenType.EQ || op == TokenType.QUESTION_QUESTION_EQ) {
      flow.bind(node.writeElement, flow.valuesOf(node.rightHandSide));
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Element? target = flowWriteTarget(node.realTarget);
    if (target != null) {
      flow.bind(target, manyOf(flow.writtenElements(node)));
    }
    flow._bindArguments(node.argumentList);
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    flow._bindArguments(node.argumentList);
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    flow._bindArguments(node.argumentList);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    flow._bindArguments(node.argumentList);
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    flow._bindArguments(node.argumentList);
    super.visitRedirectingConstructorInvocation(node);
  }

  @override
  void visitConstructorFieldInitializer(ConstructorFieldInitializer node) {
    flow.bind(node.fieldName.element, flow.valuesOf(node.expression));
    super.visitConstructorFieldInitializer(node);
  }

  @override
  void visitForEachPartsWithDeclaration(ForEachPartsWithDeclaration node) {
    flow.bind(
      node.loopVariable.declaredFragment?.element,
      elementsOf(flow.valuesOf(node.iterable)),
    );
    super.visitForEachPartsWithDeclaration(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    flow.bind(
      node.identifier.element,
      elementsOf(flow.valuesOf(node.iterable)),
    );
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitForEachPartsWithPattern(ForEachPartsWithPattern node) {
    flow.bindPattern(node.pattern, elementsOf(flow.valuesOf(node.iterable)));
    super.visitForEachPartsWithPattern(node);
  }

  @override
  void visitPatternVariableDeclaration(PatternVariableDeclaration node) {
    flow.bindPattern(node.pattern, flow.valuesOf(node.expression));
    super.visitPatternVariableDeclaration(node);
  }

  @override
  void visitPatternAssignment(PatternAssignment node) {
    flow.bindPattern(node.pattern, flow.valuesOf(node.expression));
    super.visitPatternAssignment(node);
  }

  @override
  void visitIfStatement(IfStatement node) {
    final CaseClause? caseClause = node.caseClause;
    if (caseClause != null) {
      flow.bindPattern(
        caseClause.guardedPattern.pattern,
        flow.valuesOf(node.expression),
      );
    }
    super.visitIfStatement(node);
  }

  @override
  void visitIfElement(IfElement node) {
    final CaseClause? caseClause = node.caseClause;
    if (caseClause != null) {
      flow.bindPattern(
        caseClause.guardedPattern.pattern,
        flow.valuesOf(node.expression),
      );
    }
    super.visitIfElement(node);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    final Set<FlowValue> scrutinee = flow.valuesOf(node.expression);
    for (final SwitchMember member in node.members) {
      if (member is SwitchPatternCase) {
        flow.bindPattern(member.guardedPattern.pattern, scrutinee);
      }
    }
    super.visitSwitchStatement(node);
  }

  @override
  void visitSwitchExpression(SwitchExpression node) {
    final Set<FlowValue> scrutinee = flow.valuesOf(node.expression);
    for (final SwitchExpressionCase c in node.cases) {
      flow.bindPattern(c.guardedPattern.pattern, scrutinee);
    }
    super.visitSwitchExpression(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    final AstNode? arguments = node.parent;
    final AstNode? call = arguments?.parent;
    if (arguments is ArgumentList &&
        call is MethodInvocation &&
        call.realTarget != null) {
      // 集合 / 流上的元素回调：元素形参装着集合的元素。
      final Set<FlowValue> elements = elementsOf(
        flow.valuesOf(call.realTarget!),
      );
      if (elements.isNotEmpty) {
        for (final FormalParameter parameter in elementCallbackParameters(
          call.methodName.name,
          node.parameters?.parameters ?? const <FormalParameter>[],
        )) {
          flow.bind(parameter.declaredFragment?.element, elements);
        }
      }
    }
    super.visitFunctionExpression(node);
  }
}

/// 本编译单元里的可调用声明。
class _IndexDeclarations extends RecursiveAstVisitor<void> {
  final Map<Element, AstNode> callables = <Element, AstNode>{};
  final Set<Element> constructors = <Element>{};
  final Map<Element, FunctionExpression> locals =
      <Element, FunctionExpression>{};

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null) {
      if (node.parent is CompilationUnit) {
        callables.putIfAbsent(element, () => node);
      } else {
        locals.putIfAbsent(element, () => node.functionExpression);
      }
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null && !node.isSetter) {
      callables.putIfAbsent(element, () => node);
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null) constructors.add(element);
    super.visitConstructorDeclaration(node);
  }
}

/// 子树里有没有引用装着某个值的量。
class _Refers extends RecursiveAstVisitor<void> {
  _Refers(this.flow, this.value);

  final LocalValueFlow flow;
  final FlowValue value;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (flow.factsOf(node.element).contains(value)) found = true;
  }
}

/// 一个函数（声明或闭包）的返回值表达式：`=>` 的表达式与 `return` 的表达式，不进嵌套
/// 的闭包。
class FlowReturns extends RecursiveAstVisitor<void> {
  FlowReturns(this.root);

  /// 被看的那个函数。
  final AstNode root;
  final List<Expression> values = <Expression>[];
  int _closures = 0;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (identical(node, root) || identical(node.parent, root)) {
      super.visitFunctionExpression(node);
      return;
    }
    _closures++;
    super.visitFunctionExpression(node);
    _closures--;
  }

  @override
  void visitExpressionFunctionBody(ExpressionFunctionBody node) {
    if (_closures == 0) values.add(node.expression);
    super.visitExpressionFunctionBody(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? value = node.expression;
    if (_closures == 0 && value != null) values.add(value);
    super.visitReturnStatement(node);
  }
}
