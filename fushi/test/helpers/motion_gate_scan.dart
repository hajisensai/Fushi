/// 动画时长门控扫描（`motion_type_token_guard_test.dart` 的结构约束）。
///
/// 纯 Dart，不 import flutter_test，守卫与临时脚本共用同一份判据。源码用
/// `package:analyzer` 的 [parseString] 解析成**未解析 AST**，标识符按词法作用域
/// 找声明（块内局部变量 → 外层函数 / 方法 / 构造形参 → 类成员（含库内父类、
/// mixin、extension 的 on 类型）→ 库顶层，part 之间共享顶层与类型），不按文本
/// 里「最近一条同名声明」或「同库任意同名赋值」猜。
///
/// 判定方向是**白名单**：动画时长的值只有能证明「随墨水屏 / 减弱动态效果归零」
/// 才算门控——
///
/// - `fushiMotionDuration(…)`、链上带 `.fushiMotion`、`FushiMotionScheme.of(…)`
///   （都经 `fushiMotionEnabled` 一处判据），声明类型是 `FushiMotionScheme` 的变量
///   （按类型信任成立的前提：`FushiMotionScheme` 的构造与未降级预设都是库私有，
///   lib 里只能经 `FushiMotionScheme.of` / `context.fushiMotion` 拿到实例）；
/// - `Duration.zero`；
/// - `fushiMotionEnabled(ctx) ? … : Duration.zero`（同一判据的手写形式，反向亦可）；
/// - 解析到的声明的**全部来源**都已门控：局部变量 = 初值 + 作用域内全部改写；
///   字段 = 初值 + 构造初始化列表 + 本类（含 extension / part）里全部
///   `name =` / `this.name =` 改写 + 库内任何 `<别的对象>.name =` / `..name =` 改写
///   （未解析 AST 认不出目标对象的类型，同名字段一律都算来源，宁可误红），构造形参
///   `this.name` 一律算未门控（调用方传什么都行）；getter / 返回 Duration 的函数 =
///   全部 return 值。
///
/// 一律算未门控：形参（门控放在消费处）、`widget.x`、原始 token（`FushiMotion.*` /
/// `Durations.*` / `FushiSprings.*` / `fushiMd3StateDuration`）、`Duration(` 字面量、
/// 别的文件里的常量、循环变量、解析不出来源的值。三元 / `??` / `+` / `-` / switch
/// 表达式的每个分支、赋值右侧、return 值都是时长来源，**每一个**都要能证明已门控
/// （任一来源解析不出就整体未门控，不被已门控的兄弟分支吞掉）；`*` `/` `~/` 的右
/// 操作数是倍数，不算时长来源。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

/// 一处没能证明已门控的动画时长。
class UngatedMotionArg {
  UngatedMotionArg(this.path, this.line, this.call, this.arg, this.why);

  /// 所在文件（调用方给的路径）。
  final String path;

  /// 1 起算的行号。
  final int line;

  /// 外层调用名（如 `AnimatedOpacity`、`position.animateTo`、`.duration =`、
  /// `get transitionDuration`）。
  final String call;

  /// 实参 / 属性名（`duration` / `insetAnimationDuration` / `transitionDuration` …）。
  final String arg;

  /// 为什么算未门控。
  final String why;

  @override
  String toString() => '$path:$line $call $arg（$why）';
}

/// 吃时长实参的动画原语：隐式动画、补间、控制器（含 `AnimationController.unbounded`
/// 等具名构造与 `repeat(period:)`）、滚动动画、对话框嵌入动画、liquid_glass 弹簧。`AnimationStyle(…)`
/// 是样式对象的**定义**（token 层），门控在它被路由 / 弹层消费处（BUG-5709），不在
/// 这里扫。
final RegExp motionPrimitiveCall = RegExp(
  r'^(?:\w*Animated\w*|AnimationController(?:\.\w+)?|TweenAnimationBuilder|'
  r'repeat|animateTo|ensureVisible|animateToPage|nextPage|'
  r'previousPage|Dialog|Dialog\.fullscreen|GlassSpring\.\w+)$',
);

/// 实参名本身就表明是动画时长（任何调用都算）：`transitionDuration`、
/// `insetAnimationDuration`、`animationDuration`、`controlsTransitionDuration` …
final RegExp _animationNamedArg = RegExp(r'[Aa]nimation|[Tt]ransition');

/// 时长实参名：`…duration` / `…Duration`，以及 `AnimationController.repeat` 的
/// `period`（一轮的时长；null = 沿用控制器已门控的 duration）。
final RegExp _durationArg = RegExp(r'^(?:\w*[Dd]uration|period)$');

/// 路由 / 转场类重写的时长 getter（`ModalRoute.transitionDuration` 等）。
final RegExp _transitionGetter = RegExp(r'^(?:reverse)?[Tt]ransitionDuration$');

/// 未经门控的原始时长来源的类名前缀（`fushi_motion_tokens.dart` 的 token 与 M3
/// [Durations] 档位）。
const Set<String> _rawTokenOwners = <String>{
  'FushiMotion',
  'Durations',
  'FushiSprings',
};
const Set<String> _rawTokenNames = <String>{'fushiMd3StateDuration'};

/// 解析回到正在求值的声明（`d = d * 2`、互相引用的 getter）：这条来源不带来新
/// 信息，由同一声明的其余来源决定；全部来源都是回环则未门控。
const String _cycle = '\u0000cycle';

/// 门控入口：`fushiMotionDuration(context, d)` 与路由时长 getter 用的
/// `fushiRouteMotionDuration(route, d)`（取 route 所在 Navigator 的 context，同一判据）。
const Set<String> _gateFunctions = <String>{
  'fushiMotionDuration',
  'fushiRouteMotionDuration',
};
const String _unproven = '无法证明已门控';

/// [source] 单文件里没能证明已门控的动画时长（自测用）。
List<UngatedMotionArg> ungatedMotionArgs(
  String source, {
  String path = 'snippet.dart',
}) => ungatedMotionArgsInLibrary(<String, String>{path: source});

/// 一个库（主文件 + 全部 part：路径 → 原始源码）里没能证明已门控的动画时长，
/// 按路径、行号排序。
List<UngatedMotionArg> ungatedMotionArgsInLibrary(Map<String, String> files) {
  final _Library lib = _Library(files);
  final List<UngatedMotionArg> out = <UngatedMotionArg>[];
  for (final _Unit u in lib.units) {
    final _SiteCollector sites = _SiteCollector();
    u.unit.accept(sites);
    for (final _Site s in sites.sites) {
      final String? why = _Resolver(lib, allowNull: s.allowNull).top(s.value);
      if (why == null) continue;
      out.add(
        UngatedMotionArg(
          u.path,
          u.lines.getLocation(s.at).lineNumber,
          s.call,
          s.arg,
          why,
        ),
      );
    }
  }
  out.sort((UngatedMotionArg a, UngatedMotionArg b) {
    final int byPath = a.path.compareTo(b.path);
    return byPath != 0 ? byPath : a.line - b.line;
  });
  return out;
}

/// 动画时长里的一处 `Duration(` 字面量。
class MotionDurationLiteral {
  MotionDurationLiteral(this.path, this.line);

  final String path;
  final int line;

  @override
  String toString() => '$path:$line';
}

/// 直接写成 `Duration(` 字面量就算动画时长的实参名（任何调用都算，SnackBar 的展示
/// 时长除外）。
const Set<String> _durationLiteralArgs = <String>{
  'duration',
  'reverseDuration',
  'animationDuration',
  'transitionDuration',
  'reverseTransitionDuration',
};

/// 一个库里动画时长写成 `Duration(` 字面量的位置：门控扫描的全部站点（动画原语的
/// 时长实参、名字带 Animation / Transition 的时长实参、控制器 `.duration =` 改写、
/// 路由转场 getter 的返回值）与门控入口的时长实参
/// （`fushiMotionDuration(context, Duration(…))`），字面量嵌在三元 / `??` 等分支里
/// 同样算；另收任何调用里直接写成 `duration: Duration(…)` 的实参。闭包体不算（那是
/// 另一处消费）。
List<MotionDurationLiteral> motionDurationLiteralsInLibrary(
  Map<String, String> files,
) {
  final _Library lib = _Library(files);
  final List<MotionDurationLiteral> out = <MotionDurationLiteral>[];
  for (final _Unit u in lib.units) {
    final _SiteCollector sites = _SiteCollector(literalArgs: true);
    u.unit.accept(sites);
    final Set<int> seen = <int>{};
    for (final Expression value in <Expression>[
      for (final _Site s in sites.sites) s.value,
      ...sites.gateArgs,
    ]) {
      final _LiteralCollector c = _LiteralCollector();
      value.accept(c);
      for (final int at in c.offsets) {
        if (seen.add(at)) {
          out.add(
            MotionDurationLiteral(u.path, u.lines.getLocation(at).lineNumber),
          );
        }
      }
    }
  }
  out.sort((MotionDurationLiteral a, MotionDurationLiteral b) {
    final int byPath = a.path.compareTo(b.path);
    return byPath != 0 ? byPath : a.line - b.line;
  });
  return out;
}

class _LiteralCollector extends RecursiveAstVisitor<void> {
  final List<int> offsets = <int>[];

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (_isDurationLiteral(node)) offsets.add(node.offset);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_isDurationLiteral(node)) offsets.add(node.offset);
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

class _Unit {
  _Unit(this.path, String source)
    : unit = parseString(
        content: source,
        path: path,
        throwIfDiagnostics: false,
      ).unit;

  final String path;
  final CompilationUnit unit;

  LineInfo get lines => unit.lineInfo;
}

class _Library {
  _Library(Map<String, String> files)
    : units = <_Unit>[
        for (final MapEntry<String, String> f in files.entries)
          _Unit(f.key, f.value),
      ] {
    for (final _Unit u in units) {
      for (final CompilationUnitMember m in u.unit.declarations) {
        switch (m) {
          case TopLevelVariableDeclaration():
            for (final VariableDeclaration v in m.variables.variables) {
              (topLevel[v.name.lexeme] ??= <AstNode>[]).add(v);
            }
          case FunctionDeclaration():
            if (!m.isSetter) (topLevel[m.name.lexeme] ??= <AstNode>[]).add(m);
          case ClassDeclaration():
            types[m.namePart.typeName.lexeme] = m;
          case MixinDeclaration():
            types[m.name.lexeme] = m;
          case EnumDeclaration():
            types[m.namePart.typeName.lexeme] = m;
          case ExtensionTypeDeclaration():
            types[m.namePart.typeName.lexeme] = m;
          case ExtensionDeclaration():
            final Token? name = m.name;
            if (name != null) types[name.lexeme] = m;
          default:
            break;
        }
      }
      u.unit.accept(_AssignmentCollector(assignments));
    }
  }

  final List<_Unit> units;

  /// 顶层变量 / 函数 / getter（库内全部 unit 共享）。
  final Map<String, List<AstNode>> topLevel = <String, List<AstNode>>{};

  /// 库内类型声明，查父类 / mixin / extension on 类型的成员用。
  final Map<String, AstNode> types = <String, AstNode>{};

  /// 赋值目标的成员名（`name =` / `this.name =` / `x.name =` / `..name =`）→
  /// 赋值表达式。
  final Map<String, List<AssignmentExpression>> assignments =
      <String, List<AssignmentExpression>>{};
}

class _AssignmentCollector extends RecursiveAstVisitor<void> {
  _AssignmentCollector(this.out);

  final Map<String, List<AssignmentExpression>> out;

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final String? name = _assignedName(node.leftHandSide);
    if (name != null) (out[name] ??= <AssignmentExpression>[]).add(node);
    super.visitAssignmentExpression(node);
  }
}

/// 赋值目标的成员名：`name =`、`this.name =`、`<别的对象>.name =`、`..name =`；
/// 下标赋值等返回 null。
String? _assignedName(Expression lhs) => switch (lhs) {
  SimpleIdentifier() => lhs.name,
  PropertyAccess() => lhs.propertyName.name,
  PrefixedIdentifier() => lhs.identifier.name,
  _ => null,
};

class _Site {
  _Site(this.at, this.call, this.arg, this.value, {required this.allowNull});

  final int at;
  final String call;
  final String arg;
  final Expression value;

  /// 反向时长（`reverseDuration` 等）为 null 即沿用已门控的正向时长。
  final bool allowNull;
}

class _SiteCollector extends RecursiveAstVisitor<void> {
  _SiteCollector({this.literalArgs = false});

  /// 字面量扫描：名字在 [_durationLiteralArgs] 里的实参不论调用名都收。
  final bool literalArgs;

  final List<_Site> sites = <_Site>[];

  /// 门控入口调用的时长实参（只给字面量扫描用）。
  final List<Expression> gateArgs = <Expression>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final List<Argument> args = node.argumentList.arguments;
    if (node.target == null &&
        _gateFunctions.contains(node.methodName.name) &&
        args.length >= 2) {
      gateArgs.add(args[1].argumentExpression);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitNamedArgument(NamedArgument node) {
    final String arg = node.name.lexeme;
    final AstNode? list = node.parent;
    if (_durationArg.hasMatch(arg) && list is ArgumentList) {
      final String call = _callName(list.parent);
      final Expression value = node.argumentExpression;
      final bool motion =
          _animationNamedArg.hasMatch(arg) ||
          motionPrimitiveCall.hasMatch(call) ||
          motionPrimitiveCall.hasMatch(call.split('.').last);
      // 字面量扫描另收任何调用里直接写成 `duration: Duration(…)` 的实参（自定义动画
      // 组件的时长参数）；嵌在分支里的不收——`duration:` 也可能是媒体时长。
      final bool literal =
          literalArgs &&
          _durationLiteralArgs.contains(arg) &&
          _isDurationLiteral(_unwrap(value));
      // SnackBar 的展示时长不是动画；场景参数里同名的秒数（double）不是 Duration。
      if ((motion || literal) &&
          !call.endsWith('SnackBar') &&
          !_forwardsToSuper(list.parent) &&
          value is! IntegerLiteral &&
          value is! DoubleLiteral) {
        sites.add(
          _Site(
            node.offset,
            call,
            arg,
            value,
            allowNull: arg.startsWith('reverse') || arg == 'period',
          ),
        );
      }
    }
    super.visitNamedArgument(node);
  }

  // 控制器构造后改时长（`_c.duration = …` / `..reverseDuration = …`）与构造实参
  // 同一类：改写成未门控的值，减弱动态效果下照样播放。`this.duration = …` 是改自己的
  // 字段，不是改写控制器（字段的来源在被消费处解析）。
  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    final String? prop = switch (lhs) {
      PropertyAccess(
        :final Expression? target,
        :final SimpleIdentifier propertyName,
      )
          when target is! ThisExpression =>
        propertyName.name,
      PrefixedIdentifier(:final SimpleIdentifier identifier) => identifier.name,
      _ => null,
    };
    if (prop == 'duration' || prop == 'reverseDuration') {
      sites.add(
        _Site(
          lhs.offset,
          '.$prop =',
          prop!,
          node.rightHandSide,
          allowNull: prop.startsWith('reverse'),
        ),
      );
    }
    super.visitAssignmentExpression(node);
  }

  // 路由 / 转场重写的 `Duration get transitionDuration` 不是实参，是 getter 的返回值。
  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final String name = node.name.lexeme;
    if (node.isGetter && _transitionGetter.hasMatch(name)) {
      for (final Expression r in _returnValues(node.body)) {
        sites.add(
          _Site(
            r.offset,
            'get $name',
            name,
            r,
            allowNull: name.startsWith('reverse'),
          ),
        );
      }
    }
    super.visitMethodDeclaration(node);
  }
}

/// `super.animateTo(…, duration: duration)` 写在 `animateTo` 的重写里：只是把调用方
/// 的实参原样交给父类，时长的消费处是调用这个重写的地方（那里另被扫描）。
bool _forwardsToSuper(AstNode? call) {
  if (call is! MethodInvocation || call.target is! SuperExpression) {
    return false;
  }
  for (AstNode? n = call.parent; n != null; n = n.parent) {
    if (n is FunctionExpression) return false;
    if (n is MethodDeclaration) {
      return n.name.lexeme == call.methodName.name;
    }
  }
  return false;
}

/// 实参表所属调用的名字：`AnimatedOpacity`、`AnimationController.unbounded`、
/// `_scroll.position.animateTo`、`Dialog.fullscreen`。
String _callName(AstNode? call) {
  switch (call) {
    case InstanceCreationExpression():
      final ConstructorName c = call.constructorName;
      final String type = c.type.name.lexeme;
      final SimpleIdentifier? ctor = c.name;
      return ctor == null ? type : '$type.${ctor.name}';
    case MethodInvocation():
      final Expression? target = call.target;
      final String head = target == null ? '' : _dottedName(target);
      return head.isEmpty
          ? call.methodName.name
          : '$head.${call.methodName.name}';
    default:
      return '';
  }
}

/// 纯标识符链（`a.b.c`）的文本；别的表达式返回空串。
String _dottedName(Expression e) => switch (e) {
  SimpleIdentifier() => e.name,
  PrefixedIdentifier() => '${e.prefix.name}.${e.identifier.name}',
  PropertyAccess(
    :final Expression? target,
    :final SimpleIdentifier propertyName,
  )
      when target != null =>
    _dottedName(target).isEmpty
        ? ''
        : '${_dottedName(target)}.${propertyName.name}',
  _ => '',
};

/// 函数体的全部返回值（不进嵌套闭包 / 局部函数）。
List<Expression> _returnValues(FunctionBody body) {
  if (body is ExpressionFunctionBody) return <Expression>[body.expression];
  final _ReturnCollector c = _ReturnCollector();
  body.visitChildren(c);
  return c.values;
}

class _ReturnCollector extends RecursiveAstVisitor<void> {
  final List<Expression> values = <Expression>[];

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) values.add(e);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

class _Resolver {
  _Resolver(this.lib, {required this.allowNull});

  final _Library lib;
  final bool allowNull;
  final Set<AstNode> visiting = <AstNode>{};

  /// 站点值的判定：null = 已门控；其余 = 未门控原因。
  String? top(Expression e) {
    final String? why = expr(e);
    return why == _cycle ? _unproven : why;
  }

  /// [e] 作为时长来源的判定：null = 已门控；[_cycle] = 回到正在求值的声明；
  /// 其余 = 未门控原因。
  String? expr(Expression e) {
    final Expression v = _unwrap(e);
    switch (v) {
      case ConditionalExpression():
        if (_isHandGate(v)) return null;
        return _all(<Expression>[v.thenExpression, v.elseExpression]);
      case SwitchExpression():
        return _all(<Expression>[
          for (final SwitchExpressionCase c in v.cases) c.expression,
        ]);
      case BinaryExpression():
        final TokenType op = v.operator.type;
        if (op == TokenType.QUESTION_QUESTION ||
            op == TokenType.PLUS ||
            op == TokenType.MINUS) {
          return _all(<Expression>[v.leftOperand, v.rightOperand]);
        }
        if (op == TokenType.STAR ||
            op == TokenType.SLASH ||
            op == TokenType.TILDE_SLASH) {
          return expr(v.leftOperand);
        }
        return _unproven;
      case NullLiteral():
        return allowNull ? null : 'null';
      case ListLiteral():
        return _all(<Expression>[
          for (final CollectionElement x in v.elements)
            if (x is Expression) x,
        ]);
      case DotShorthandPropertyAccess():
        return v.propertyName.name == 'zero' ? null : _unproven;
      default:
        break;
    }
    if (_isGate(v)) return null;
    if (v is PrefixedIdentifier &&
        v.prefix.name == 'Duration' &&
        v.identifier.name == 'zero') {
      return null;
    }
    if (_isDurationLiteral(v)) return 'Duration 字面量';
    final Expression root = _chainRoot(v);
    if (root is PrefixedIdentifier &&
        _rawTokenOwners.contains(root.prefix.name)) {
      return root.toSource();
    }
    if (root is SimpleIdentifier && _rawTokenNames.contains(root.name)) {
      return root.name;
    }
    if (root is SimpleIdentifier &&
        root.name == 'widget' &&
        !identical(root, v)) {
      return 'widget.x 转手（门控要放在消费处）';
    }
    if (root is PrefixedIdentifier && root.prefix.name == 'widget') {
      return 'widget.x 转手（门控要放在消费处）';
    }
    if (root is MethodInvocation && root.target == null) {
      return _function(root.methodName);
    }
    if (root is PrefixedIdentifier) return _identifier(root.prefix);
    if (root is SimpleIdentifier) return _identifier(root);
    return _unproven;
  }

  /// 每个来源都是时长，都要能证明已门控：任一来源未门控（含解析不出来源）即
  /// 未门控；回环来源不带新信息，跳过；没有来源 → 未门控，全是回环 → [_cycle]。
  String? _all(Iterable<Expression> sources) {
    bool any = false;
    bool gated = false;
    for (final Expression s in sources) {
      any = true;
      final String? why = expr(s);
      if (why == null) {
        gated = true;
      } else if (why != _cycle) {
        return why;
      }
    }
    if (gated) return null;
    return any ? _cycle : _unproven;
  }

  /// [name] 的声明（词法作用域）及其来源。
  String? _identifier(SimpleIdentifier id) {
    final String name = id.name;
    final AstNode? decl = _declarationOf(name, id);
    if (decl == null) return '$name 不在本库（别的文件的值）';
    if (_isMotionScheme(_declaredType(decl))) return null;
    if (!visiting.add(decl)) return _cycle;
    try {
      final String? why = _sourcesOf(name, decl);
      return why == null || why == _cycle ? why : '$name ← $why';
    } finally {
      visiting.remove(decl);
    }
  }

  /// 被调用的同库函数 / 方法：返回 Duration 的看全部 return 值，别的不是时长来源。
  String? _function(SimpleIdentifier id) {
    final String name = id.name;
    if (_gateFunctions.contains(name)) return null;
    final AstNode? decl = _declarationOf(name, id);
    final FunctionBody? body = switch (decl) {
      FunctionDeclaration() => decl.functionExpression.body,
      MethodDeclaration() => decl.body,
      _ => null,
    };
    if (body == null) return '$name() 不在本库（别的文件的值）';
    final TypeAnnotation? type = _declaredType(decl!);
    if (_isMotionScheme(type)) return null;
    if (!_isDuration(type)) return '$name() 不返回 Duration';
    if (!visiting.add(decl)) return _cycle;
    try {
      final String? why = _all(_returnValues(body));
      return why == null || why == _cycle ? why : '$name() ← $why';
    } finally {
      visiting.remove(decl);
    }
  }

  String? _sourcesOf(String name, AstNode decl) {
    switch (decl) {
      case FormalParameter():
        return '形参 $name（门控要放在消费处）';
      case DeclaredIdentifier():
        return '循环变量 $name';
      case CatchClauseParameter():
        return 'catch 变量 $name';
      case FunctionDeclaration():
        if (!decl.isGetter) return '函数 $name 不是时长';
        return _all(_returnValues(decl.functionExpression.body));
      case MethodDeclaration():
        if (!decl.isGetter) return '方法 $name 不是时长';
        return _all(_returnValues(decl.body));
      case VariableDeclaration():
        final List<Expression> sources = <Expression>[
          if (decl.initializer case final Expression init) init,
          for (final AssignmentExpression a
              in lib.assignments[name] ?? const <AssignmentExpression>[])
            if (_assigns(name, a, decl)) a.rightHandSide,
        ];
        final AstNode? type = _fieldOwner(decl);
        if (type != null) {
          for (final ConstructorDeclaration c in _members(
            type,
          ).whereType<ConstructorDeclaration>()) {
            for (final FormalParameter p in c.parameters.parameters) {
              if (p is FieldFormalParameter && p.name.lexeme == name) {
                return '字段 $name 由构造参数转手（门控要放在消费处）';
              }
            }
            for (final ConstructorInitializer i in c.initializers) {
              if (i is ConstructorFieldInitializer &&
                  i.fieldName.name == name) {
                sources.add(i.expression);
              }
            }
          }
        }
        if (sources.isEmpty) return '$name 没有可证明的赋值';
        return _all(sources);
      default:
        return _unproven;
    }
  }

  /// 赋值 [a] 是否可能改写声明 [decl]：`name =` 按词法作用域解析，`this.name =`
  /// 取所在类型的成员；改写别的对象（`s.name =` / `..name =` / `Foo.name =`）认不出
  /// 目标类型，凡 [decl] 是字段（所在类型有这个成员）就算——同名字段有歧义时宁可
  /// 多收来源误红，不漏。
  bool _assigns(String name, AssignmentExpression a, AstNode decl) {
    final Expression lhs = a.leftHandSide;
    if (lhs is SimpleIdentifier) {
      return identical(_declarationOf(name, lhs), decl);
    }
    if (lhs is PropertyAccess && lhs.target is ThisExpression) {
      for (AstNode? n = a.parent; n != null; n = n.parent) {
        if (_isTypeDecl(n)) {
          return identical(_memberOf(n, name, <AstNode>{}), decl);
        }
      }
      return false;
    }
    return decl is VariableDeclaration && _fieldOwner(decl) != null;
  }

  /// 从 [use] 往外逐层找 [name] 的声明。
  AstNode? _declarationOf(String name, AstNode use) {
    AstNode? child = use;
    for (AstNode? n = use.parent; n != null; child = n, n = n.parent) {
      switch (n) {
        case Block():
          final AstNode? d = _inStatements(n.statements, name);
          if (d != null) return d;
        case SwitchMember():
          final AstNode? d = _inStatements(n.statements, name);
          if (d != null) return d;
        case ForStatement():
          final AstNode? d = _inLoopParts(n.forLoopParts, name);
          if (d != null) return d;
        case ForElement():
          final AstNode? d = _inLoopParts(n.forLoopParts, name);
          if (d != null) return d;
        case CatchClause():
          for (final CatchClauseParameter? p in <CatchClauseParameter?>[
            n.exceptionParameter,
            n.stackTraceParameter,
          ]) {
            if (p != null && p.name.lexeme == name) return p;
          }
        case FunctionExpression():
          final AstNode? d = _inParameters(n.parameters, name);
          if (d != null) return d;
        case MethodDeclaration():
          final AstNode? d = _inParameters(n.parameters, name);
          if (d != null) return d;
        case ConstructorDeclaration():
          // 构造体里 `this.x` 形参名指向字段（初始化列表里才指向形参）。
          final bool inInitializer = child is ConstructorInitializer;
          for (final FormalParameter p in n.parameters.parameters) {
            if (p.name?.lexeme != name) continue;
            if (p is FieldFormalParameter && !inInitializer) continue;
            return p;
          }
        case CompilationUnit():
          final List<AstNode>? top = lib.topLevel[name];
          return top == null || top.isEmpty ? null : top.first;
        default:
          if (_isTypeDecl(n)) {
            final AstNode? m = _memberOf(n, name, <AstNode>{});
            if (m != null) return m;
          }
      }
    }
    return null;
  }

  AstNode? _inStatements(NodeList<Statement> statements, String name) {
    for (final Statement s in statements) {
      if (s is VariableDeclarationStatement) {
        for (final VariableDeclaration v in s.variables.variables) {
          if (v.name.lexeme == name) return v;
        }
      } else if (s is FunctionDeclarationStatement &&
          s.functionDeclaration.name.lexeme == name) {
        return s.functionDeclaration;
      }
    }
    return null;
  }

  AstNode? _inLoopParts(ForLoopParts parts, String name) {
    if (parts is ForPartsWithDeclarations) {
      for (final VariableDeclaration v in parts.variables.variables) {
        if (v.name.lexeme == name) return v;
      }
    } else if (parts is ForEachPartsWithDeclaration &&
        parts.loopVariable.name.lexeme == name) {
      return parts.loopVariable;
    }
    return null;
  }

  AstNode? _inParameters(FormalParameterList? params, String name) {
    if (params == null) return null;
    for (final FormalParameter p in params.parameters) {
      if (p.name?.lexeme == name) return p;
    }
    return null;
  }

  /// 类型 [type] 的成员 [name]：本类型，再库内父类 / mixin / on 类型。
  AstNode? _memberOf(AstNode type, String name, Set<AstNode> seen) {
    if (!seen.add(type)) return null;
    for (final ClassMember m in _members(type)) {
      if (m is FieldDeclaration) {
        for (final VariableDeclaration v in m.fields.variables) {
          if (v.name.lexeme == name) return v;
        }
      } else if (m is MethodDeclaration &&
          !m.isSetter &&
          m.name.lexeme == name) {
        return m;
      }
    }
    for (final String superName in _superTypes(type)) {
      final AstNode? s = lib.types[superName];
      if (s == null) continue;
      final AstNode? found = _memberOf(s, name, seen);
      if (found != null) return found;
    }
    return null;
  }
}

bool _isTypeDecl(AstNode n) =>
    n is ClassDeclaration ||
    n is MixinDeclaration ||
    n is EnumDeclaration ||
    n is ExtensionDeclaration ||
    n is ExtensionTypeDeclaration;

List<ClassMember> _members(AstNode type) => switch (type) {
  ClassDeclaration() => type.body.members,
  MixinDeclaration() => type.body.members,
  EnumDeclaration() => type.body.members,
  ExtensionDeclaration() => type.body.members,
  ExtensionTypeDeclaration() => type.body.members,
  _ => const <ClassMember>[],
};

List<String> _superTypes(AstNode type) => <String>[
  if (type case ClassDeclaration(:final ExtendsClause? extendsClause))
    if (extendsClause != null) extendsClause.superclass.name.lexeme,
  if (type case ClassDeclaration(:final WithClause? withClause))
    if (withClause != null)
      for (final NamedType t in withClause.mixinTypes) t.name.lexeme,
  if (type case MixinDeclaration(:final MixinOnClause? onClause))
    if (onClause != null)
      for (final NamedType t in onClause.superclassConstraints) t.name.lexeme,
  if (type case ExtensionDeclaration(:final ExtensionOnClause? onClause))
    if (onClause case ExtensionOnClause(:final NamedType extendedType))
      extendedType.name.lexeme,
];

/// 字段（非局部 / 顶层变量）所在的类型声明。
AstNode? _fieldOwner(VariableDeclaration v) {
  final AstNode? field = v.parent?.parent;
  if (field is! FieldDeclaration) return null;
  final AstNode? body = field.parent;
  return body?.parent;
}

TypeAnnotation? _declaredType(AstNode decl) => switch (decl) {
  VariableDeclaration(:final AstNode? parent) =>
    parent is VariableDeclarationList ? parent.type : null,
  FormalParameter() => decl.type,
  MethodDeclaration() => decl.returnType,
  FunctionDeclaration() => decl.returnType,
  _ => null,
};

bool _isMotionScheme(TypeAnnotation? t) =>
    t is NamedType && t.name.lexeme == 'FushiMotionScheme';

/// 返回类型是 Duration（或没写类型，按返回值判）。
bool _isDuration(TypeAnnotation? t) =>
    t == null || (t is NamedType && t.name.lexeme == 'Duration');

Expression _unwrap(Expression e) {
  Expression v = e;
  while (true) {
    if (v is ParenthesizedExpression) {
      v = v.expression;
    } else if (v is PostfixExpression && v.operator.type == TokenType.BANG) {
      v = v.operand;
    } else if (v is AsExpression) {
      v = v.expression;
    } else {
      return v;
    }
  }
}

/// 链的根：`a.b.c` → `a`（`Foo.bar` 这种两段停在 [PrefixedIdentifier]），
/// `f().x` → `f()`，`x[i]` → `x`。
Expression _chainRoot(Expression e) {
  Expression v = _unwrap(e);
  while (true) {
    final Expression? next = switch (v) {
      PropertyAccess() => v.realTarget,
      MethodInvocation() => v.realTarget,
      IndexExpression() => v.realTarget,
      CascadeExpression() => v.target,
      _ => null,
    };
    if (next == null) return v;
    v = _unwrap(next);
  }
}

/// 门控形式：`fushiMotionDuration(…)`、链上带 `.fushiMotion`、`FushiMotionScheme.of(…)`。
bool _isGate(Expression e) {
  Expression v = _unwrap(e);
  while (true) {
    switch (v) {
      case MethodInvocation():
        final String m = v.methodName.name;
        final Expression? t = v.realTarget;
        if (t == null && _gateFunctions.contains(m)) return true;
        if (m == 'of' &&
            t is SimpleIdentifier &&
            t.name == 'FushiMotionScheme') {
          return true;
        }
        if (t == null) return false;
        v = _unwrap(t);
      case PropertyAccess():
        if (v.propertyName.name == 'fushiMotion') return true;
        v = _unwrap(v.realTarget);
      case PrefixedIdentifier():
        return v.identifier.name == 'fushiMotion';
      case IndexExpression():
        v = _unwrap(v.realTarget);
      default:
        return false;
    }
  }
}

/// `fushiMotionEnabled(ctx) ? … : Duration.zero` / `!fushiMotionEnabled(ctx) ?
/// Duration.zero : …`。
bool _isHandGate(ConditionalExpression c) {
  bool isEnabledCall(Expression e) {
    final Expression v = _unwrap(e);
    return v is MethodInvocation &&
        v.target == null &&
        v.methodName.name == 'fushiMotionEnabled';
  }

  bool isZero(Expression e) {
    final Expression v = _unwrap(e);
    return v is PrefixedIdentifier &&
        v.prefix.name == 'Duration' &&
        v.identifier.name == 'zero';
  }

  final Expression cond = _unwrap(c.condition);
  if (isEnabledCall(cond)) return isZero(c.elseExpression);
  if (cond is PrefixExpression &&
      cond.operator.type == TokenType.BANG &&
      isEnabledCall(cond.operand)) {
    return isZero(c.thenExpression);
  }
  return false;
}

bool _isDurationLiteral(Expression v) {
  if (v is InstanceCreationExpression) {
    return v.constructorName.type.name.lexeme == 'Duration' &&
        v.constructorName.name == null;
  }
  return v is MethodInvocation &&
      v.target == null &&
      v.methodName.name == 'Duration';
}

final RegExp _partOfDirective = RegExp(r"^part of '([^']+)';", multiLine: true);

/// [path]（`/` 分隔）所属库的主文件：part 文件取 `part of` 指向的文件，其余是自己。
String libraryOf(String path, String raw) {
  final RegExpMatch? partOf = _partOfDirective.firstMatch(raw);
  if (partOf == null) return path;
  return Uri.parse(
    '${path.substring(0, path.lastIndexOf('/'))}/',
  ).resolve(partOf.group(1)!).toString();
}
