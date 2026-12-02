import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../code_visitor.dart';

/// 一个库（含各 part）里「值在表达式之间怎么传」的单一实现，各规则共用。
///
/// 规则要回答的问题都是「这个表达式的值从哪来」：seek 规则问它是不是读了时钟 /
/// 记下的目标，出声规则问开关实参是不是播放意图、播放意图被写进了什么。各规则不再
/// 各自按语法形式补一遍「final 局部变量」「pattern 绑定」，都向这里要值来源。
///
/// 覆盖的传递：
/// - 局部变量（含闭包里写的、闭包捕获读的——按元素收，不分在哪个函数体里写）：
///   声明初始化、每次 `=` 赋值、pattern 绑定（`final Foo(:x) = e`、
///   `case Foo(:final x)`（switch 语句 / switch 表达式 / if-case）、record pattern
///   对上 record 字面量时逐字段对位、`(a, b) = …` pattern 赋值）；
/// - 字段 / 顶层变量：声明初始化、本库里每次赋值、构造函数的初始化列表与
///   `this.x` 形参（值来自构造调用的实参，见 [ParameterOrigin]）；
/// - 私有函数 / 方法 / 局部函数的形参：本库里每个调用点对位的实参与默认值；被
///   tear-off 成 `stream.listen(f)` 回调的、或闭包直接交给 `stream.listen` 的，形参是
///   那条流的元素（[StreamElementOrigin]）；被 tear-off 到别处的形参来源未知；
/// - 表达式内：括号、`as`、`!`、条件表达式两支、`??` 两边、switch 表达式各支；
/// - 本库里函数 / 方法 / getter 的返回表达式（[returns]）。
///
/// **边界**：集合元素（`list[i]`、`map[k]`）、经别的库的函数返回 / 形参、公开函数的
/// 形参（调用点在别的库）、`for-in` 变量与 `catch` 变量的值来源不展开，作为
/// [OpaqueOrigin] 交给规则自己判（规则对未知来源一律按「不安全」处理）。
final class LibraryValueFlow {
  LibraryValueFlow._();

  /// 收集 [units]（同一个库的全部编译单元）里的值流。
  factory LibraryValueFlow.of(Iterable<CompilationUnit> units) {
    final LibraryValueFlow flow = LibraryValueFlow._();
    final _Collect collect = _Collect(flow);
    for (final CompilationUnit unit in units) {
      unit.accept(collect);
    }
    collect.finishParameters();
    return flow;
  }

  final Map<Element, List<FlowOrigin>> _locals = <Element, List<FlowOrigin>>{};
  final Map<Element, List<FlowOrigin>> _parameters =
      <Element, List<FlowOrigin>>{};

  /// 字段 / 顶层变量 → 本库里每次写它（声明初始化、赋值、构造初始化）。
  final Map<PropertyInducingElement, List<FlowWrite>> writes =
      <PropertyInducingElement, List<FlowWrite>>{};

  /// 本库里声明的函数 / 方法 / getter（含局部函数）→ 返回表达式（箭头体或本层
  /// `return`，不进嵌套函数）。
  final Map<Element, List<Expression>> returns = <Element, List<Expression>>{};

  /// 局部变量 [variable] 得到过的每个值（含 pattern 绑定）。
  List<FlowOrigin> localValues(Element variable) =>
      _locals[variable.baseElement] ?? const <FlowOrigin>[];

  /// [e] 的值来源。
  ///
  /// 局部变量与（私有可调用体的）形参换成它们得到过的值，递归展开；[stored] 为
  /// [StoredExpansion.selfWrites] 时，本对象（隐式 / `this`）或静态 / 全局的字段读
  /// 保留读本身、再展开它在本库里被写过的值；[transparent] 给出规则自己认为「值就是
  /// 这几个子表达式之一」的调用（`max(a, b)`），返回 null 表示不透明。每个变量只展开
  /// 一次（[seen] 可由调用方跨层共用，自引用的赋值不会转圈）。
  ///
  /// [keep] 为真的变量（局部变量 / 形参）不展开，读它本身作为叶子
  /// （[ExpressionOrigin]）——规则自己认得它是什么（出声开关形参）。
  List<FlowSource> sources(
    Expression e, {
    StoredExpansion stored = StoredExpansion.none,
    Iterable<Expression>? Function(Expression x)? transparent,
    bool Function(Element variable)? keep,
    Set<Element>? seen,
  }) {
    final List<FlowSource> out = <FlowSource>[];
    _Expansion(
      this,
      stored,
      transparent,
      keep,
    ).expand(e, out, seen ?? <Element>{});
    return out;
  }
}

/// 一次 [LibraryValueFlow.sources] 的展开参数。
final class _Expansion {
  _Expansion(this.flow, this.stored, this.transparent, this.keep);

  final LibraryValueFlow flow;
  final StoredExpansion stored;
  final Iterable<Expression>? Function(Expression x)? transparent;
  final bool Function(Element variable)? keep;

  void _origin(
    FlowOrigin origin,
    Expression at,
    List<FlowSource> out,
    Set<Element> seen,
  ) {
    if (origin case ExpressionOrigin(:final Expression expression)) {
      expand(expression, out, seen);
    } else {
      out.add(FlowSource(at, origin));
    }
  }

  void expand(Expression e, List<FlowSource> out, Set<Element> seen) {
    final Expression x = unwrapValue(e);
    if (x is SimpleIdentifier) {
      final Element? element = x.element?.baseElement;
      if (element != null && (keep?.call(element) ?? false)) {
        out.add(FlowSource(x, ExpressionOrigin(x)));
        return;
      }
      final List<FlowOrigin>? values = element == null
          ? null
          : (flow._locals[element] ?? flow._parameters[element]);
      if (values != null) {
        if (!seen.add(element!)) return;
        for (final FlowOrigin v in values) {
          _origin(v, x, out, seen);
        }
        return;
      }
      if (element is LocalVariableElement ||
          element is FormalParameterElement) {
        out.add(FlowSource(x, OpaqueOrigin(element!)));
        return;
      }
    }
    if (stored == StoredExpansion.selfWrites) {
      final PropertyInducingElement? variable = selfStoredRead(x);
      final List<FlowWrite>? written = variable == null
          ? null
          : flow.writes[variable];
      if (written != null) {
        // 读本身也是来源（它是记下的状态）。
        out.add(FlowSource(x, ExpressionOrigin(x)));
        if (!seen.add(variable!)) return;
        for (final FlowWrite w in written) {
          if (w.operator != TokenType.EQ) continue;
          _origin(w.value, x, out, seen);
        }
        return;
      }
    }
    switch (x) {
      case ConditionalExpression():
        expand(x.thenExpression, out, seen);
        expand(x.elseExpression, out, seen);
        return;
      case BinaryExpression(operator: Token(type: TokenType.QUESTION_QUESTION)):
        expand(x.leftOperand, out, seen);
        expand(x.rightOperand, out, seen);
        return;
      case SwitchExpression():
        for (final SwitchExpressionCase c in x.cases) {
          expand(c.expression, out, seen);
        }
        return;
      case PropertyAccess(:final Expression realTarget)
          when unwrapValue(realTarget) is RecordLiteral:
        final Expression? field = _recordField(
          unwrapValue(realTarget) as RecordLiteral,
          x.propertyName.name,
        );
        if (field != null) {
          expand(field, out, seen);
          return;
        }
      default:
        break;
    }
    final Iterable<Expression>? parts = transparent?.call(x);
    if (parts != null) {
      for (final Expression p in parts) {
        expand(p, out, seen);
      }
      return;
    }
    out.add(FlowSource(x, ExpressionOrigin(x)));
  }
}

/// 字段读要不要按本库里的写展开。
enum StoredExpansion {
  /// 字段读是叶子。
  none,

  /// 本对象 / 静态 / 全局的字段读保留读本身，并展开它在本库里 `=` 写过的值。
  selfWrites,
}

/// 一个值来源：[at] 是展开停下的那个表达式（叶子表达式本身，或引用了 pattern 绑定 /
/// 流元素 / 未知形参的那个标识符），[origin] 说明它从哪来。
final class FlowSource {
  const FlowSource(this.at, this.origin);

  final Expression at;
  final FlowOrigin origin;
}

/// 值的出处。
sealed class FlowOrigin {
  const FlowOrigin();
}

/// 一个表达式算出来的值。
final class ExpressionOrigin extends FlowOrigin {
  const ExpressionOrigin(this.expression);

  final Expression expression;
}

/// pattern 从一个对象上取出的部分：对象 pattern 的字段（[member] 是解析出的 getter /
/// 字段），record / list / map pattern 的元素（[member] 为 null）。对象本身来自
/// [object]（表达式）或 [objectOrigin]（嵌套 pattern 的上一层）。
final class PatternFieldOrigin extends FlowOrigin {
  const PatternFieldOrigin(this.member, {this.object, this.objectOrigin});

  final Element? member;
  final Expression? object;
  final FlowOrigin? objectOrigin;
}

/// 交给 `stream.listen` 的回调的形参：值是 [stream] 发出的元素。
final class StreamElementOrigin extends FlowOrigin {
  const StreamElementOrigin(this.stream);

  final Expression stream;
}

/// 构造函数形参（`this.x`、初始化列表读的形参）：值来自构造调用的实参。
final class ParameterOrigin extends FlowOrigin {
  const ParameterOrigin(this.parameter);

  final FormalParameterElement parameter;
}

/// 值来源在本库里看不到（公开函数的形参、`for-in` / `catch` 变量、集合元素、被
/// tear-off 到别处的私有函数的形参）。
final class OpaqueOrigin extends FlowOrigin {
  const OpaqueOrigin(this.variable);

  final Element variable;
}

/// 一次写：[site] 是写的位置（赋值表达式 / 变量声明 / 构造初始化 / 形参），
/// [operator] 是 `=` 或复合赋值的运算符，[value] 是右边。
final class FlowWrite {
  const FlowWrite(this.site, this.operator, this.value);

  final AstNode site;
  final TokenType operator;
  final FlowOrigin value;
}

/// 去掉不改变值的包装：括号、`as`、`!`。
Expression unwrapValue(Expression e) {
  Expression x = e;
  while (true) {
    if (x is ParenthesizedExpression) {
      x = x.expression;
    } else if (x is AsExpression) {
      x = x.expression;
    } else if (x is PostfixExpression && x.operator.type == TokenType.BANG) {
      x = x.operand;
    } else {
      return x;
    }
  }
}

/// 读 / 写的那个跨帧存活的变量（字段 / 顶层变量 / 可赋值的属性，非 const）；局部
/// 变量、形参、const、方法返回值、只读属性返回 null。
PropertyInducingElement? storedVariable(Element? element) {
  final PropertyInducingElement? variable = switch (element) {
    final PropertyAccessorElement a => a.variable,
    final PropertyInducingElement v => v,
    _ => null,
  };
  if (variable == null ||
      variable.isConst ||
      (variable.isOriginGetterSetter && variable.setter == null)) {
    return null;
  }
  if (variable is! FieldElement && variable is! TopLevelVariableElement) {
    return null;
  }
  return variable.baseElement as PropertyInducingElement;
}

/// 表达式本身读的那个跨帧存活的变量（`_x`、`this._x`、`obj.x`、`prefix.x`）。
PropertyInducingElement? readStored(Expression e) {
  final Expression x = unwrapValue(e);
  return switch (x) {
    SimpleIdentifier() => storedVariable(x.element),
    PrefixedIdentifier() => storedVariable(x.identifier.element),
    PropertyAccess() => storedVariable(x.propertyName.element),
    _ => null,
  };
}

/// [x] 经隐式 / `this` / 静态 / 导入前缀读的跨帧存活变量（本对象或全局的状态）；
/// 从别的对象上取的字段返回 null。
PropertyInducingElement? selfStoredRead(Expression x) {
  final Expression? receiver = selfReceiverOrNull(x);
  if (receiver != null) return null;
  return readStored(x);
}

/// [x] 是成员读时，接收者不是本对象（隐式 / `this` / `super`）也不是类型名 / 导入
/// 前缀，就返回接收者；否则返回 null。
Expression? selfReceiverOrNull(Expression x) {
  final Expression? receiver = switch (x) {
    PrefixedIdentifier() => x.prefix,
    PropertyAccess() => x.realTarget,
    _ => null,
  };
  if (receiver == null ||
      receiver is ThisExpression ||
      receiver is SuperExpression) {
    return null;
  }
  final Element? receiverElement = receiver is Identifier
      ? receiver.element
      : null;
  if (receiverElement is InterfaceElement || receiverElement is PrefixElement) {
    return null;
  }
  return receiver;
}

Expression? _recordField(RecordLiteral record, String name) {
  int position = 0;
  for (final RecordLiteralField f in record.fields) {
    if (f is RecordLiteralNamedField) {
      if (f.name.lexeme == name) return f.fieldExpression;
    } else {
      position++;
      if (name == '\$$position') return f.fieldExpression;
    }
  }
  return null;
}

/// [target] 是 `Stream`（或它的子类型）：`listen` 回调的形参是它的元素。
bool _isStream(DartType? type) =>
    type is InterfaceType &&
    (type.isDartAsyncStream ||
        type.allSupertypes.any((InterfaceType t) => t.isDartAsyncStream));

/// [node] 是 `x.listen(…)` 的第一个位置实参时返回流 `x`。
Expression? _listenedStream(AstNode node) {
  final AstNode? list = node.parent;
  final AstNode? call = list?.parent;
  if (list is! ArgumentList ||
      call is! MethodInvocation ||
      call.methodName.name != 'listen' ||
      list.arguments.isEmpty ||
      !identical(list.arguments.first, node)) {
    return null;
  }
  final Expression? target = call.realTarget;
  return target != null && _isStream(target.staticType) ? target : null;
}

class _Collect extends CodeVisitor {
  _Collect(this.flow);

  final LibraryValueFlow flow;

  /// 私有可调用体（私有函数 / 方法 / 局部函数）的形参。
  final Map<Element, List<FormalParameterElement>> _callables =
      <Element, List<FormalParameterElement>>{};
  final Map<Element, List<FlowOrigin>> _arguments =
      <Element, List<FlowOrigin>>{};
  final Set<Element> _tornOffElsewhere = <Element>{};
  final Map<Element, List<Expression>> _listenedBy =
      <Element, List<Expression>>{};

  void _local(Element? element, FlowOrigin value) {
    if (element == null) return;
    (flow._locals[element.baseElement] ??= <FlowOrigin>[]).add(value);
  }

  void _write(Element? element, AstNode site, TokenType op, FlowOrigin value) {
    final PropertyInducingElement? variable = storedVariable(element);
    if (variable == null) return;
    (flow.writes[variable] ??= <FlowWrite>[]).add(FlowWrite(site, op, value));
  }

  void _body(Element? element, FunctionBody body) {
    if (element == null) return;
    (flow.returns[element.baseElement] ??= <Expression>[]).addAll(
      returnExpressions(body),
    );
  }

  void _callable(Element? element, FormalParameterList? params) {
    if (element == null || params == null) return;
    // 覆写了同库父类型里同名私有方法的：经父类型分派进来的实参落在父类型的形参上，
    // 这里看不全，形参按来源未知处理（不登记）。
    if (element is MethodElement) {
      final Element? owner = element.enclosingElement;
      final String? name = element.name;
      if (owner is InterfaceElement &&
          name != null &&
          owner.allSupertypes.any(
            (InterfaceType t) => t.element.getMethod(name) != null,
          )) {
        return;
      }
    }
    final List<FormalParameterElement> formals = <FormalParameterElement>[];
    for (final FormalParameter p in params.parameters) {
      final FormalParameterElement? f = p.declaredFragment?.element;
      if (f == null) continue;
      formals.add(f.baseElement);
      final Expression? defaultValue = p.defaultClause?.value;
      if (defaultValue != null) {
        (_arguments[f.baseElement] ??= <FlowOrigin>[]).add(
          ExpressionOrigin(defaultValue),
        );
      }
    }
    _callables[element.baseElement] = formals;
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    _body(element, node.body);
    if (node.name.lexeme.startsWith('_') && !node.isGetter && !node.isSetter) {
      _callable(element, node.parameters);
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    _body(element, node.functionExpression.body);
    final bool local = node.parent is FunctionDeclarationStatement;
    if ((local || node.name.lexeme.startsWith('_')) &&
        !node.isGetter &&
        !node.isSetter) {
      _callable(element, node.functionExpression.parameters);
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (node.parent is! FunctionDeclaration) {
      final Expression? stream = _listenedStream(node);
      final FormalParameterList? params = node.parameters;
      if (stream != null && params != null && params.parameters.isNotEmpty) {
        final FormalParameterElement? first =
            params.parameters.first.declaredFragment?.element;
        if (first != null) {
          (flow._parameters[first.baseElement] ??= <FlowOrigin>[]).add(
            StreamElementOrigin(stream),
          );
        }
      }
    }
    super.visitFunctionExpression(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    for (final FormalParameter p in node.parameters.parameters) {
      final FormalParameterElement? f = p.declaredFragment?.element;
      if (p is FieldFormalParameter && f is FieldFormalParameterElement) {
        _write(f.field, p, TokenType.EQ, ParameterOrigin(f.baseElement));
      }
    }
    for (final ConstructorInitializer i in node.initializers) {
      if (i is ConstructorFieldInitializer) {
        _write(
          i.fieldName.element,
          i,
          TokenType.EQ,
          ExpressionOrigin(i.expression),
        );
      }
    }
    super.visitConstructorDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (init != null) {
      if (element is LocalVariableElement) {
        _local(element, ExpressionOrigin(init));
      } else {
        _write(element, node, TokenType.EQ, ExpressionOrigin(init));
      }
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Element? element = node.writeElement;
    final TokenType op = node.operator.type;
    final ExpressionOrigin value = ExpressionOrigin(node.rightHandSide);
    if (element is LocalVariableElement) {
      if (op == TokenType.EQ) _local(element, value);
    } else {
      _write(element, node, op, value);
    }
    super.visitAssignmentExpression(node);
  }

  // ── pattern 绑定 ──────────────────────────────────────────────────────────

  @override
  void visitPatternVariableDeclaration(PatternVariableDeclaration node) {
    _bind(node.pattern, ExpressionOrigin(node.expression));
    super.visitPatternVariableDeclaration(node);
  }

  @override
  void visitPatternAssignment(PatternAssignment node) {
    _bind(node.pattern, ExpressionOrigin(node.expression));
    super.visitPatternAssignment(node);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    for (final SwitchMember m in node.members) {
      if (m is SwitchPatternCase) {
        _bind(m.guardedPattern.pattern, ExpressionOrigin(node.expression));
      }
    }
    super.visitSwitchStatement(node);
  }

  @override
  void visitSwitchExpression(SwitchExpression node) {
    for (final SwitchExpressionCase c in node.cases) {
      _bind(c.guardedPattern.pattern, ExpressionOrigin(node.expression));
    }
    super.visitSwitchExpression(node);
  }

  @override
  void visitIfStatement(IfStatement node) {
    final CaseClause? clause = node.caseClause;
    if (clause != null) {
      _bind(clause.guardedPattern.pattern, ExpressionOrigin(node.expression));
    }
    super.visitIfStatement(node);
  }

  @override
  void visitIfElement(IfElement node) {
    final CaseClause? clause = node.caseClause;
    if (clause != null) {
      _bind(clause.guardedPattern.pattern, ExpressionOrigin(node.expression));
    }
    super.visitIfElement(node);
  }

  void _bind(DartPattern pattern, FlowOrigin matched) {
    switch (pattern) {
      case DeclaredVariablePattern():
        _local(pattern.declaredFragment?.element, matched);
      case AssignedVariablePattern():
        final Element? element = pattern.element;
        if (element is LocalVariableElement) {
          _local(element, matched);
        } else {
          _write(element, pattern, TokenType.EQ, matched);
        }
      case ParenthesizedPattern():
        _bind(pattern.pattern, matched);
      case CastPattern():
        _bind(pattern.pattern, matched);
      case NullCheckPattern():
        _bind(pattern.pattern, matched);
      case NullAssertPattern():
        _bind(pattern.pattern, matched);
      case LogicalOrPattern():
        _bind(pattern.leftOperand, matched);
        _bind(pattern.rightOperand, matched);
      case LogicalAndPattern():
        _bind(pattern.leftOperand, matched);
        _bind(pattern.rightOperand, matched);
      case ObjectPattern():
        for (final PatternField f in pattern.fields) {
          _bind(f.pattern, _part(f.element, matched));
        }
      case RecordPattern():
        final Expression? literal = switch (matched) {
          ExpressionOrigin(:final Expression expression) => unwrapValue(
            expression,
          ),
          _ => null,
        };
        int position = 0;
        for (final PatternField f in pattern.fields) {
          final String? name = f.name == null ? null : f.effectiveName;
          final Expression? field = literal is RecordLiteral
              ? _recordField(literal, name ?? '\$${++position}')
              : null;
          if (name == null && literal is! RecordLiteral) position++;
          _bind(
            f.pattern,
            field != null ? ExpressionOrigin(field) : _part(null, matched),
          );
        }
      case ListPattern():
        for (final ListPatternElement e in pattern.elements) {
          if (e is DartPattern) _bind(e, _part(null, matched));
          if (e is RestPatternElement && e.pattern != null) {
            _bind(e.pattern!, _part(null, matched));
          }
        }
      case MapPattern():
        for (final MapPatternElement e in pattern.elements) {
          if (e is MapPatternEntry) _bind(e.value, _part(null, matched));
        }
      default:
        break;
    }
  }

  static FlowOrigin _part(Element? member, FlowOrigin matched) =>
      switch (matched) {
        ExpressionOrigin(:final Expression expression) => PatternFieldOrigin(
          member,
          object: expression,
        ),
        _ => PatternFieldOrigin(member, objectOrigin: matched),
      };

  // ── 私有可调用体的实参 ────────────────────────────────────────────────────

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!node.inDeclarationContext()) {
      final Element? element = node.element?.baseElement;
      if (element is ExecutableElement &&
          (element is MethodElement ||
              element is TopLevelFunctionElement ||
              element is LocalFunctionElement)) {
        final AstNode? parent = node.parent;
        if (parent is MethodInvocation && identical(parent.methodName, node)) {
          for (final Argument a in parent.argumentList.arguments) {
            final FormalParameterElement? p = a.correspondingParameter;
            if (p == null) continue;
            (_arguments[p.baseElement] ??= <FlowOrigin>[]).add(
              ExpressionOrigin(a.argumentExpression),
            );
          }
        } else if (parent is! PrefixedIdentifier && parent is! PropertyAccess) {
          final Expression? stream = _listenedStream(node);
          if (stream != null) {
            (_listenedBy[element] ??= <Expression>[]).add(stream);
          } else {
            _tornOffElsewhere.add(element);
          }
        } else {
          final AstNode? outer = parent;
          final Expression? stream = _listenedStream(outer!);
          if (stream != null) {
            (_listenedBy[element] ??= <Expression>[]).add(stream);
          } else {
            _tornOffElsewhere.add(element);
          }
        }
      }
    }
    super.visitSimpleIdentifier(node);
  }

  /// 把收到的实参落到私有可调用体的形参上。被 tear-off 到别处的，形参来源未知
  /// （不登记，展开时是 [OpaqueOrigin]）。
  void finishParameters() {
    for (final MapEntry<Element, List<FormalParameterElement>> c
        in _callables.entries) {
      if (_tornOffElsewhere.contains(c.key)) continue;
      final List<Expression> streams =
          _listenedBy[c.key] ?? const <Expression>[];
      for (int i = 0; i < c.value.length; i++) {
        final FormalParameterElement p = c.value[i];
        final List<FlowOrigin> values = <FlowOrigin>[
          ...?_arguments[p],
          if (i == 0) ...streams.map(StreamElementOrigin.new),
        ];
        // 没有任何实参落到它上（只经父类型分派调用、从没被调用）：来源未知。
        if (values.isEmpty) continue;
        flow._parameters[p] = values;
      }
    }
  }
}

/// 可调用体 [body] 的返回表达式：箭头体，或本层 `return`（不进嵌套函数）。
/// [LibraryValueFlow.returns] 与规则检查闭包体共用这一份。
List<Expression> returnExpressions(FunctionBody body) {
  final List<Expression> out = <Expression>[];
  if (body is ExpressionFunctionBody) {
    out.add(body.expression);
  } else if (body is BlockFunctionBody) {
    body.block.accept(_Returns(out));
  }
  return out;
}

/// 一个函数体自己的 `return` 表达式（不进嵌套函数）。
class _Returns extends CodeVisitor {
  _Returns(this.out);

  final List<Expression> out;

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) out.add(e);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}
