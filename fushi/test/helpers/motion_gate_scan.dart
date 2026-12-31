/// 动画时长门控扫描（`motion_type_token_guard_test.dart` 的结构约束）。
///
/// 纯 Dart，不 import flutter_test，守卫与临时脚本共用同一份判据。源码用
/// `package:analyzer` 的 [parseString] 解析成**未解析 AST**，标识符按词法作用域
/// 找声明（模式变量（解构、if-case、switch case、for 模式，见 `_patternScopes`）与
/// 块内局部变量 → 外层函数 / 方法 / 构造形参 → 类成员（含库内父类、mixin、
/// extension 的 on 类型）→ 库顶层，part 之间共享顶层与类型），不按文本里「最近
/// 一条同名声明」或「同库任意同名赋值」猜。
///
/// 判定方向是**白名单**：动画时长的值只有能证明「随墨水屏 / 减弱动态效果归零」
/// 才算门控——
///
/// - `fushiMotionDuration(…)`、链上带 `.fushiMotion`、`FushiMotionScheme.of(…)`
///   （都经 `fushiMotionEnabled` 一处判据），声明类型是 `FushiMotionScheme` 的变量
///   （按类型信任成立的前提：`FushiMotionScheme` 是 `final class`，别的库既不能
///   extends 也不能 implements；构造与两套未降级预设都是库私有、公开静态成员只有
///   `of`，token 库里也没有它的子类型，lib 里只能经 `FushiMotionScheme.of` /
///   `context.fushiMotion` 拿到实例；守卫用 [publicStaticMembers] 与
///   [closedClassLeaks] 钉住这一点）。
///   门控入口按名字认，名字的唯一性由两层保证：本库里声明了同名的任何东西
///   （顶层 / 局部变量、字段、getter、方法、函数、形参、模式变量、catch 参数、
///   类型 / 别名 / 枚举值 / 类型形参、import 前缀、记录类型的命名字段、记录字面量
///   的命名字段，名字见 [motionGateNames]）时，本库里这个名字不再当门控；跨库的
///   同名声明由守卫用 [motionGateNameDeclarations] 在整个 lib 里查，只许 token
///   源文件声明。`.fushiMotion` 另要求接收者是 `BuildContext`：声明类型写成
///   `BuildContext` 的变量 / 形参，或本库没声明、继承自 `State` 的 `context`
///   （`dynamic` / 无类型 / 别的类型的接收者都不是那个扩展 getter）；
/// - `Duration.zero`；
/// - `fushiMotionEnabled(ctx) ? … : Duration.zero`（同一判据的手写形式，反向亦可）；
/// - 解析到的声明的**全部来源**都已门控：局部变量 = 初值 + 作用域内全部改写；
///   字段 = 初值 + 构造初始化列表 + 本类（含 extension / part）里全部
///   `name =` / `this.name =` 改写 + 库内任何 `<别的对象>.name =` / `..name =` 改写
///   （未解析 AST 认不出目标对象的类型，同名字段一律都算来源，宁可误红），构造形参
///   `this.name` 一律算未门控（调用方传什么都行）；getter / 返回 Duration 的函数 =
///   全部 return 值。实例成员按动态派发算：库内子类型（extends / with / mixin on）
///   里同名的重写（getter、字段、方法）全部并进来源；别的库能重写或改写的成员
///   （公开类型上的公开实例成员、公开的可写顶层变量 / 静态字段）来源追不全，
///   一律未门控——动效时长成员写成库私有（Dart 的私有成员只能在本库里重写 /
///   改写，扫描单元正好是库）。
///
/// 门控之后的成员链（`context.fushiMotion.spatialDefault.duration`）每一段都得是
/// [motionBuiltinMembers] 里的内建成员；扩展成员不随门控归零，一律未门控。
///
/// 一律算未门控：形参（门控放在消费处）、`widget.x`、原始 token（`FushiMotion.*` /
/// `Durations.*` / `FushiSprings.*` / `fushiMd3StateDuration`）、`Duration(` 字面量、
/// 别的文件里的常量、循环变量、模式变量（声明类型是 `FushiMotionScheme` 的除外）、
/// 经模式赋值 / `for (x in …)` 改写过的变量、集合字面量与从容器里取的元素、
/// 解析不出来源的值。三元 / `??` / `+` / `-` / switch
/// 表达式的每个分支、赋值右侧、return 值都是时长来源，**每一个**都要能证明已门控
/// （任一来源解析不出就整体未门控，不被已门控的兄弟分支吞掉）；`*` `/` `~/` 的右
/// 操作数是倍数，不算时长来源。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

import 'ast_receiver.dart';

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

/// 按名字认的门控入口（全部定义在 `fushi_motion_tokens.dart`）：门控函数、
/// 手写门控的判据、`context.fushiMotion` 扩展 getter、按类型信任的方案类型。
/// 本库声明了同名的任何东西，这个名字在本库里就不再当门控（[_Library.shadowedGates]）。
const Set<String> motionGateNames = <String>{
  ..._gateFunctions,
  'fushiMotionEnabled',
  'fushiMotion',
  'FushiMotionScheme',
};

/// [source] 单文件里名字在 [motionGateNames] 里的声明（1 起算的行号 + 名字）。
/// 守卫拿它在整个 lib 里查：只许 token 源文件声明，别处的同名声明会让按名字认的
/// 门控认错对象（`cfg.fushiMotion` 是个普通 Duration 字段）。
List<({int line, String name})> motionGateNameDeclarations(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _GateNameCollector c = _GateNameCollector();
  unit.accept(c);
  return <({int line, String name})>[
    for (final Token t in c.names)
      (line: unit.lineInfo.getLocation(t.offset).lineNumber, name: t.lexeme),
  ];
}

/// 收集名字在 [motionGateNames] 里的声明处（所有会引入名字的语法）。
class _GateNameCollector extends GeneralizingAstVisitor<void> {
  final List<Token> names = <Token>[];

  void _add(Token? t) {
    if (t != null && motionGateNames.contains(t.lexeme)) names.add(t);
  }

  @override
  void visitNode(AstNode node) {
    switch (node) {
      case VariableDeclaration():
        _add(node.name);
      case FunctionDeclaration():
        _add(node.name);
      case MethodDeclaration():
        _add(node.name);
      case FormalParameter():
        _add(node.name);
      case DeclaredIdentifier():
        _add(node.name);
      case DeclaredVariablePattern():
        _add(node.name);
      case CatchClauseParameter():
        _add(node.name);
      case ClassDeclaration():
        _add(node.namePart.typeName);
      case MixinDeclaration():
        _add(node.name);
      case EnumDeclaration():
        _add(node.namePart.typeName);
      case ExtensionTypeDeclaration():
        _add(node.namePart.typeName);
      case ExtensionDeclaration():
        _add(node.name);
      case TypeAlias():
        _add(node.name);
      case EnumConstantDeclaration():
        _add(node.name);
      case TypeParameter():
        _add(node.name);
      case ImportDirective():
        _add(node.prefix?.token);
      case RecordTypeAnnotationNamedField():
        _add(node.name);
      case RecordLiteralNamedField():
        _add(node.name);
      default:
        break;
    }
    super.visitNode(node);
  }
}

/// [source] 里类 [className] 的公开静态成员与公开构造（构造记成 `new` /
/// `new.<名字>`，工厂同理）。守卫拿它钉住 `FushiMotionScheme` 只有 `of` 一个公开
/// 入口——按类型信任 `FushiMotionScheme` 的前提。
Set<String> publicStaticMembers(String source, String className) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final Set<String> out = <String>{};
  for (final CompilationUnitMember m in unit.declarations) {
    if (m is! ClassDeclaration || m.namePart.typeName.lexeme != className) {
      continue;
    }
    for (final ClassMember c in m.body.members) {
      if (c is FieldDeclaration && c.isStatic) {
        for (final VariableDeclaration v in c.fields.variables) {
          if (!v.name.lexeme.startsWith('_')) out.add(v.name.lexeme);
        }
      } else if (c is MethodDeclaration &&
          c.isStatic &&
          !c.name.lexeme.startsWith('_')) {
        out.add(c.name.lexeme);
      } else if (c is ConstructorDeclaration) {
        final String? name = c.name?.lexeme;
        if (name == null) {
          out.add('new');
        } else if (!name.startsWith('_')) {
          out.add('new.$name');
        }
      }
    }
  }
  return out;
}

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
      u.unit.accept(_AssignmentCollector(assignments, untrackedWrites));
      u.unit.accept(_PatternScopeCollector(patternScopes));
      final _GateNameCollector gates = _GateNameCollector();
      u.unit.accept(gates);
      shadowedGates.addAll(gates.names.map((Token t) => t.lexeme));
    }
  }

  final List<_Unit> units;

  /// 本库自己声明了的门控名（[motionGateNames]）：这些名字在本库里指向本库的
  /// 声明，不当门控。
  final Set<String> shadowedGates = <String>{};

  /// 作用域节点 → 在它里面可见的模式变量（[_patternScopes]）。
  final Map<AstNode, List<DeclaredVariablePattern>> patternScopes =
      <AstNode, List<DeclaredVariablePattern>>{};

  /// 不经 [AssignmentExpression] 改写已有变量的写入点，变量名 → 写入节点：模式赋值
  /// `(a, _) = …` 的 [AssignedVariablePattern]、`for (a in …)` 的循环标识符。
  /// 右侧拆不到单个变量上，命中即判未门控。
  final Map<String, List<AstNode>> untrackedWrites = <String, List<AstNode>>{};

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
  _AssignmentCollector(this.out, this.untracked);

  final Map<String, List<AssignmentExpression>> out;
  final Map<String, List<AstNode>> untracked;

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final String? name = _assignedName(node.leftHandSide);
    if (name != null) (out[name] ??= <AssignmentExpression>[]).add(node);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    (untracked[node.name.lexeme] ??= <AstNode>[]).add(node);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    (untracked[node.identifier.name] ??= <AstNode>[]).add(node.identifier);
    super.visitForEachPartsWithIdentifier(node);
  }
}

/// 收集每个模式变量的作用域（[_Library.patternScopes]）。
class _PatternScopeCollector extends RecursiveAstVisitor<void> {
  _PatternScopeCollector(this.out);

  final Map<AstNode, List<DeclaredVariablePattern>> out;

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    for (final AstNode scope in _patternScopes(node)) {
      (out[scope] ??= <DeclaredVariablePattern>[]).add(node);
    }
    super.visitDeclaredVariablePattern(node);
  }
}

/// 模式变量 [p] 的作用域节点：标识符从这些节点往里都能看见 [p]。按 Dart 3 语法
/// 模式变量只有这几种绑定处——模式声明语句（所在块 / switch 分支的语句表）、
/// `for (var (…) = …; …)` 与 `for (var (…) in …)`（整个循环）、if-case 语句 /
/// 元素（then 分支与 case 子句的 when 守卫，不含 else）、switch 语句的 case（本分支
/// 与贴着它的空体 case 共用的那段语句）、switch 表达式的 case；对不上任何一种就
/// 抛错，不静默跳过（语法再长出新的绑定处时守卫当场红，而不是把它当外层同名声明）。
List<AstNode> _patternScopes(DeclaredVariablePattern p) {
  for (AstNode? n = p.parent; n != null; n = n.parent) {
    switch (n) {
      case PatternVariableDeclaration():
        final AstNode? owner = n.parent;
        if (owner is PatternVariableDeclarationStatement ||
            owner is ForPartsWithPattern) {
          return <AstNode>[owner!.parent!];
        }
      case ForEachPartsWithPattern():
        return <AstNode>[n.parent];
      case GuardedPattern():
        final AstNode? owner = n.parent;
        switch (owner) {
          case CaseClause(:final AstNode? parent):
            if (parent is IfStatement) {
              return <AstNode>[parent.thenStatement, owner];
            }
            if (parent is IfElement) {
              return <AstNode>[parent.thenElement, owner];
            }
          case SwitchPatternCase(:final AstNode? parent)
              when parent is SwitchStatement:
            // `case A(:var x): case B(:var x): 语句…`：前面空体的 case 与后面
            // 第一个有语句的 case 共用一段语句。
            final List<SwitchMember> members = parent.members;
            final List<AstNode> scopes = <AstNode>[];
            for (int i = members.indexOf(owner); i < members.length; i++) {
              scopes.add(members[i]);
              if (members[i].statements.isNotEmpty) break;
            }
            return scopes;
          case SwitchExpressionCase():
            return <AstNode>[owner];
          default:
            break;
        }
      default:
        continue;
    }
    break;
  }
  throw StateError(
    '模式变量 ${p.name.lexeme} 的绑定形式未覆盖（${p.parent?.runtimeType}）：'
    '补进 _patternScopes',
  );
}

/// 赋值目标的成员名：`name =`、`this.name =`、`<别的对象>.name =`、`..name =`；
/// 下标赋值返回 null（容器的元素不追踪：读容器元素的时长一律未门控）。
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
    if (isBareCall(node) &&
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
      PropertyAccess(:final SimpleIdentifier propertyName)
          when receiverOf(lhs) is! ThisExpression =>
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
  if (call is! MethodInvocation || receiverOf(call) is! SuperExpression) {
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
      final (:String type, :String? constructor) = constructedNameOf(call);
      return constructor == null ? type : '$type.$constructor';
    case MethodInvocation():
      final Expression? target = receiverOf(call);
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
  PropertyAccess(:final SimpleIdentifier propertyName) =>
    _dottedName(e.realTarget).isEmpty
        ? ''
        : '${_dottedName(e.realTarget)}.${propertyName.name}',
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
        if (_isHandGate(v, lib.shadowedGates)) return null;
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
      case TypedLiteral():
        // 集合字面量不是时长；读容器元素（`_ds[0]` / `_ds.first`）时元素可能已被
        // 下标赋值、`add` 等改写，来源追不全，一律未门控（list / set / map 同一口径）。
        return '集合字面量（元素可被改写，来源未追踪）';
      case DotShorthandPropertyAccess():
        return v.propertyName.name == 'zero' ? null : _unproven;
      default:
        break;
    }
    if (_isZero(v)) return null;
    if (_isDurationLiteral(v)) return 'Duration 字面量';
    final _Chain chain = _chainOf(v);
    final Expression base = chain.base;
    final List<String> members = chain.members;
    // `widget.x` 先于门控点判：`widget.fushiMotion` 之类的链不靠门控名放行。
    if (base is SimpleIdentifier &&
        base.name == 'widget' &&
        members.isNotEmpty) {
      return 'widget.x 转手（门控要放在消费处）';
    }
    final ({int at, String type})? gate = _gatePoint(
      chain,
      lib.shadowedGates,
      _isContextReceiver,
    );
    if (gate != null) {
      return _builtinChain(gate.type, chain.members.skip(gate.at + 1));
    }
    if (base is SimpleIdentifier &&
        members.isNotEmpty &&
        _rawTokenOwners.contains(base.name)) {
      return '${base.name}.${members.first}';
    }
    if (base is SimpleIdentifier && _rawTokenNames.contains(base.name)) {
      return base.name;
    }
    if (base is MethodInvocation &&
        _rawTokenNames.contains(base.methodName.name)) {
      return base.methodName.name;
    }
    final String? why = switch (base) {
      MethodInvocation() => _function(base.methodName),
      SimpleIdentifier() => _identifier(base),
      _ when !identical(base, v) => expr(base),
      _ => _unproven,
    };
    if (why != null || members.isEmpty) return why;
    return _builtinChain(_typeOf(base), members);
  }

  /// 已门控的值 [type] 上依次取 [members]：每一段都得是动效类型的内建成员
  /// （[motionBuiltinMembers]）。扩展成员（`extension on Duration { get slow => … }`）
  /// 可以返回任何时长，不随门控归零。
  String? _builtinChain(String? type, Iterable<String> members) {
    String? t = type;
    for (final String m in members) {
      final String? next = t == null ? null : motionBuiltinMembers[t]?[m];
      if (next == null) {
        return t == null
            ? '链上成员 .$m 的接收者类型不明'
            : '链上成员 .$m 不是 $t 的内建成员（扩展成员不随门控归零）';
      }
      t = next;
    }
    return null;
  }

  final Set<AstNode> _typing = <AstNode>{};

  /// [e] 的静态类型名（只认得出动效相关的：声明类型、门控入口、内建成员链）；
  /// 认不出 → null。
  String? _typeOf(Expression e) {
    final Expression v = _unwrap(e);
    if (_isZero(v) || _isDurationLiteral(v)) return 'Duration';
    switch (v) {
      case ConditionalExpression():
        return _typeOf(v.thenExpression);
      case BinaryExpression():
        return _typeOf(v.leftOperand);
      default:
        break;
    }
    final _Chain chain = _chainOf(v);
    final ({int at, String type})? gate = _gatePoint(
      chain,
      lib.shadowedGates,
      _isContextReceiver,
    );
    String? t;
    Iterable<String> rest = chain.members;
    if (gate != null) {
      t = gate.type;
      rest = chain.members.skip(gate.at + 1);
    } else {
      final Expression base = chain.base;
      final SimpleIdentifier? id = switch (base) {
        SimpleIdentifier() => base,
        MethodInvocation() => base.methodName,
        _ => null,
      };
      if (id == null) return null;
      final AstNode? decl = _declarationOf(id.name, id);
      if (decl == null || !_typing.add(decl)) return null;
      try {
        t = _typeOfDecl(decl);
      } finally {
        _typing.remove(decl);
      }
    }
    for (final String m in rest) {
      t = t == null ? null : motionBuiltinMembers[t]?[m];
    }
    return t;
  }

  String? _typeOfDecl(AstNode decl) {
    final TypeAnnotation? t = _declaredType(decl);
    if (t is NamedType) return t.name.lexeme;
    if (t == null && decl is VariableDeclaration) {
      final Expression? init = decl.initializer;
      return init == null ? null : _typeOf(init);
    }
    return null;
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
    if (_trustsScheme(_declaredType(decl))) return null;
    final String? exposed = _exposure(name, decl);
    if (exposed != null) return '$name ← $exposed';
    final String? why = _dispatch(
      decl,
      _overrides(name, decl),
      (AstNode d) => _sourcesOf(name, d),
    );
    return why == null || why == _cycle ? why : '$name ← $why';
  }

  /// 被调用的同库函数 / 方法：返回 Duration 的看全部 return 值，别的不是时长来源。
  String? _function(SimpleIdentifier id) {
    final String name = id.name;
    if (_gateFunctions.contains(name) && !lib.shadowedGates.contains(name)) {
      return null;
    }
    final AstNode? decl = _declarationOf(name, id);
    if (decl == null ||
        (decl is! FunctionDeclaration && decl is! MethodDeclaration)) {
      return '$name() 不在本库（别的文件的值）';
    }
    final String? exposed = _exposure(name, decl);
    if (exposed != null) return '$name() ← $exposed';
    final String? why = _dispatch(decl, _overrides(name, decl), (AstNode d) {
      final FunctionBody? body = switch (d) {
        FunctionDeclaration() => d.functionExpression.body,
        MethodDeclaration() => d.body,
        _ => null,
      };
      if (body == null) return '$name 的重写不是方法';
      final TypeAnnotation? type = _declaredType(d);
      if (_trustsScheme(type)) return null;
      if (!_isDuration(type)) return '$name() 不返回 Duration';
      return _all(_returnValues(body));
    });
    return why == null || why == _cycle ? why : '$name() ← $why';
  }

  /// `.fushiMotion` 的接收者 [receiver] 是 `BuildContext`：声明类型写成
  /// `BuildContext` 的变量 / 形参，或本库没声明的 `context`（继承自 `State`）。
  /// 无类型 / `dynamic` / 别的类型都不算（白名单方向：认不出就未门控）。
  bool _isContextReceiver(Expression receiver) {
    final Expression v = _unwrap(receiver);
    if (v is! SimpleIdentifier) return false;
    final AstNode? decl = _declarationOf(v.name, v);
    if (decl == null) return v.name == 'context';
    final TypeAnnotation? t = _declaredType(decl);
    return t is NamedType &&
        t.name.lexeme == 'BuildContext' &&
        t.question == null &&
        t.importPrefix == null;
  }

  /// 声明类型是 `FushiMotionScheme`，且本库没有自己声明同名类型。
  bool _trustsScheme(TypeAnnotation? t) =>
      _isMotionScheme(t) && !lib.shadowedGates.contains('FushiMotionScheme');

  /// 动态派发：[decl] 与它在库内子类型里的全部重写 [overrides] 都是来源，逐个用
  /// [verdict] 判（抽象成员没有来源，跳过）；合并口径同 [_all]。
  String? _dispatch(
    AstNode decl,
    List<AstNode> overrides,
    String? Function(AstNode) verdict,
  ) {
    bool any = false;
    bool gated = false;
    for (final AstNode d in <AstNode>[decl, ...overrides]) {
      if (_isAbstract(d)) continue;
      any = true;
      if (!visiting.add(d)) continue;
      final String? why;
      try {
        why = verdict(d);
      } finally {
        visiting.remove(d);
      }
      if (why == null) {
        gated = true;
      } else if (why != _cycle) {
        return why;
      }
    }
    if (gated) return null;
    return any ? _cycle : _unproven;
  }

  /// 实例成员 [decl] 在库内子类型（extends / with / mixin on，传递）里的同名重写。
  List<AstNode> _overrides(String name, AstNode decl) {
    final AstNode? owner = _virtualOwner(decl);
    if (owner == null) return const <AstNode>[];
    return <AstNode>[
      for (final AstNode t in lib.types.values)
        // 扩展不是子类型（成员静态分派，实例成员优先），只看类 / mixin / 枚举。
        if (_virtualType(t) &&
            !identical(t, owner) &&
            _isSubtype(t, owner, <AstNode>{}))
          for (final ClassMember m in _members(t))
            ...switch (m) {
              FieldDeclaration(:final bool isStatic) when !isStatic =>
                <AstNode>[
                  for (final VariableDeclaration v in m.fields.variables)
                    if (v.name.lexeme == name) v,
                ],
              MethodDeclaration(:final bool isStatic, :final bool isSetter)
                  when !isStatic && !isSetter && m.name.lexeme == name =>
                <AstNode>[m],
              _ => const <AstNode>[],
            },
    ];
  }

  bool _isSubtype(AstNode t, AstNode owner, Set<AstNode> seen) {
    for (final String s in _superTypes(t)) {
      final AstNode? st = lib.types[s];
      if (st == null || !seen.add(st)) continue;
      if (identical(st, owner) || _isSubtype(st, owner, seen)) return true;
    }
    return false;
  }

  /// 别的库能重写 / 改写 [decl]（名字公开）时的原因；本库私有或不可改 → null。
  /// Dart 的私有成员只能在本库里重写 / 改写，扫描单元正好是库，所以私有成员的
  /// 来源（含 [_overrides]）是全的；公开的来源追不全。
  String? _exposure(String name, AstNode decl) {
    if (name.startsWith('_')) return null;
    const String hint = '动效时长成员写成库私有';
    switch (decl) {
      case VariableDeclaration(:final AstNode? parent):
        if (parent is! VariableDeclarationList) return null;
        final bool writable =
            !parent.isConst &&
            (!parent.isFinal || (parent.isLate && decl.initializer == null));
        final AstNode? holder = parent.parent;
        if (holder is TopLevelVariableDeclaration) {
          return writable ? '公开可写的顶层变量，别的库可改写（$hint）' : null;
        }
        if (holder is! FieldDeclaration) return null;
        if (holder.isStatic) {
          return writable ? '公开可写的静态字段，别的库可改写（$hint）' : null;
        }
        final AstNode? owner = _fieldOwner(decl);
        if (owner == null || !_isPublicType(owner)) return null;
        if (writable) return '公开类型上的公开可写字段，别的库可改写（$hint）';
        return _extendableOutside(owner) ? '公开类型上的公开实例成员，别的库可重写（$hint）' : null;
      case MethodDeclaration():
        if (decl.isStatic) return null;
        final AstNode? owner = decl.parent?.parent;
        return owner != null && _extendableOutside(owner)
            ? '公开类型上的公开实例成员，别的库可重写（$hint）'
            : null;
      default:
        return null;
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
      case DeclaredVariablePattern():
        return '模式变量 $name（来源未追踪）';
      case FunctionDeclaration():
        if (!decl.isGetter) return '函数 $name 不是时长';
        return _all(_returnValues(decl.functionExpression.body));
      case MethodDeclaration():
        if (!decl.isGetter) return '方法 $name 不是时长';
        return _all(_returnValues(decl.body));
      case VariableDeclaration():
        for (final AstNode w
            in lib.untrackedWrites[name] ?? const <AstNode>[]) {
          if (identical(_declarationOf(name, w), decl)) {
            return w is AssignedVariablePattern
                ? '$name 经模式赋值改写（来源未追踪）'
                : '$name 被 for-in 循环改写（来源未追踪）';
          }
        }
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
    if (lhs is PropertyAccess && receiverOf(lhs) is ThisExpression) {
      for (AstNode? n = a.parent; n != null; n = n.parent) {
        if (_isTypeDecl(n)) {
          return identical(_memberOf(n, name, <AstNode>{}), decl);
        }
      }
      return false;
    }
    return decl is VariableDeclaration && _fieldOwner(decl) != null;
  }

  /// 从 [use] 往外逐层找 [name] 的声明：每层先看在这一层可见的模式变量
  /// （[_Library.patternScopes]），再看这一层的普通声明。
  AstNode? _declarationOf(String name, AstNode use) {
    AstNode? child = use;
    for (AstNode? n = use.parent; n != null; child = n, n = n.parent) {
      for (final DeclaredVariablePattern p
          in lib.patternScopes[n] ?? const <DeclaredVariablePattern>[]) {
        if (p.name.lexeme == name) return p;
      }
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

/// 实例成员所在的、会动态派发的类型（类 / mixin / 枚举）；静态成员、扩展成员、
/// 顶层与局部声明 → null。
AstNode? _virtualOwner(AstNode decl) {
  final AstNode? owner = switch (decl) {
    VariableDeclaration() => switch (decl.parent?.parent) {
      FieldDeclaration(:final bool isStatic) when !isStatic => _fieldOwner(
        decl,
      ),
      _ => null,
    },
    MethodDeclaration(:final bool isStatic) when !isStatic =>
      decl.parent?.parent,
    _ => null,
  };
  return owner != null && _virtualType(owner) ? owner : null;
}

/// 成员动态派发的类型声明（类 / mixin / 枚举；扩展与扩展类型静态分派）。
bool _virtualType(AstNode t) =>
    t is ClassDeclaration || t is MixinDeclaration || t is EnumDeclaration;

bool _isPublicType(AstNode owner) => switch (owner) {
  ClassDeclaration() => !owner.namePart.typeName.lexeme.startsWith('_'),
  MixinDeclaration() => !owner.name.lexeme.startsWith('_'),
  EnumDeclaration() => !owner.namePart.typeName.lexeme.startsWith('_'),
  _ => false,
};

/// 别的库能继承 / 混入 [owner] 并重写它的成员（公开的类，非 final / sealed /
/// interface；公开的 mixin）。
bool _extendableOutside(AstNode owner) => switch (owner) {
  ClassDeclaration() =>
    _isPublicType(owner) &&
        owner.finalKeyword == null &&
        owner.sealedKeyword == null &&
        owner.interfaceKeyword == null,
  MixinDeclaration() => _isPublicType(owner),
  _ => false,
};

/// 没有来源的抽象成员（抽象 getter / 方法、`abstract` 字段）。
bool _isAbstract(AstNode decl) => switch (decl) {
  MethodDeclaration() => decl.body is EmptyFunctionBody,
  VariableDeclaration(:final AstNode? parent) => switch (parent?.parent) {
    FieldDeclaration(:final Token? abstractKeyword) => abstractKeyword != null,
    _ => false,
  },
  _ => false,
};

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
  if (type case EnumDeclaration(:final WithClause? withClause))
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
  DeclaredVariablePattern() => decl.type,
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

/// 动效类型的内建成员 → 成员的类型名（`fushi_motion_tokens.dart` 的
/// `FushiMotionScheme` / `FushiSpringSpec` 与 `dart:core` 的 [Duration]）。门控后的
/// 链只许经这些成员往下取：内建成员不能被扩展成员遮蔽，扩展成员（库内外都算）
/// 一律未门控。守卫自测把前两张表与 token 源文件的公开实例成员逐一比对。
const Map<String, Map<String, String>> motionBuiltinMembers =
    <String, Map<String, String>>{
      'FushiMotionScheme': <String, String>{
        'spatialFast': 'FushiSpringSpec',
        'spatialDefault': 'FushiSpringSpec',
        'spatialSlow': 'FushiSpringSpec',
        'effectsFast': 'FushiSpringSpec',
        'effectsDefault': 'FushiSpringSpec',
        'effectsSlow': 'FushiSpringSpec',
        'enabled': 'bool',
        'reduced': 'FushiMotionScheme',
      },
      'FushiSpringSpec': <String, String>{
        'dampingRatio': 'double',
        'stiffness': 'double',
        'enabled': 'bool',
        'description': 'SpringDescription',
        'simulation': 'SpringSimulation',
        'duration': 'Duration',
        'curve': 'Curve',
        'reduced': 'FushiSpringSpec',
      },
      'Duration': <String, String>{
        'abs': 'Duration',
        'compareTo': 'int',
        'inDays': 'int',
        'inHours': 'int',
        'inMinutes': 'int',
        'inSeconds': 'int',
        'inMilliseconds': 'int',
        'inMicroseconds': 'int',
        'isNegative': 'bool',
      },
    };

/// 类 [className] 在 [source]（它所在的库）里没有封死的地方：类声明不带
/// `final` / `sealed`（别的库能 implements / extends 出绕过构造约束的实例），或
/// 本库里有类型把它写进 extends / implements / with / on（库内的子类型同样能绕过）。
/// 返回问题描述，空表示封死。守卫拿它钉住按类型信任 `FushiMotionScheme` 的前提。
List<String> closedClassLeaks(String source, String className) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> out = <String>[];
  bool declared = false;
  bool names(NamedType? t) => t != null && t.name.lexeme == className;
  for (final CompilationUnitMember m in unit.declarations) {
    final List<NamedType> supers = switch (m) {
      ClassDeclaration() => <NamedType>[
        ?m.extendsClause?.superclass,
        ...?m.withClause?.mixinTypes,
        ...?m.implementsClause?.interfaces,
      ],
      MixinDeclaration() => <NamedType>[
        ...?m.onClause?.superclassConstraints,
        ...?m.implementsClause?.interfaces,
      ],
      EnumDeclaration() => <NamedType>[
        ...?m.withClause?.mixinTypes,
        ...?m.implementsClause?.interfaces,
      ],
      ExtensionTypeDeclaration() => <NamedType>[
        ...?m.implementsClause?.interfaces,
      ],
      _ => const <NamedType>[],
    };
    if (supers.any(names)) out.add('本库的子类型 ${_declName(m)}');
    if (m is ClassDeclaration && m.namePart.typeName.lexeme == className) {
      declared = true;
      if (m.finalKeyword == null && m.sealedKeyword == null) {
        out.add('$className 不是 final / sealed class');
      }
    }
  }
  if (!declared) out.add('没找到 $className 的类声明');
  return out;
}

String _declName(CompilationUnitMember m) => switch (m) {
  ClassDeclaration() => m.namePart.typeName.lexeme,
  MixinDeclaration() => m.name.lexeme,
  EnumDeclaration() => m.namePart.typeName.lexeme,
  ExtensionTypeDeclaration() => m.namePart.typeName.lexeme,
  _ => '?',
};

/// [source] 里类 [className] 的公开实例成员名（字段 / getter / 方法，不含构造、
/// 静态成员与 `==` / `hashCode` / `toString` 这类 Object 重写）。守卫拿它核对
/// [motionBuiltinMembers]。
Set<String> publicInstanceMembers(String source, String className) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  const Set<String> objectMembers = <String>{
    '==',
    'hashCode',
    'toString',
    'runtimeType',
    'noSuchMethod',
  };
  final Set<String> out = <String>{};
  for (final CompilationUnitMember m in unit.declarations) {
    if (m is! ClassDeclaration || m.namePart.typeName.lexeme != className) {
      continue;
    }
    for (final ClassMember c in m.body.members) {
      if (c is FieldDeclaration && !c.isStatic) {
        for (final VariableDeclaration v in c.fields.variables) {
          out.add(v.name.lexeme);
        }
      } else if (c is MethodDeclaration && !c.isStatic && !c.isSetter) {
        out.add(c.name.lexeme);
      }
    }
  }
  return out
    ..removeWhere((String n) => n.startsWith('_') || objectMembers.contains(n));
}

bool _isZero(Expression v) =>
    v is PrefixedIdentifier &&
    v.prefix.name == 'Duration' &&
    v.identifier.name == 'zero';

/// 成员链 `base.m1.m2[i]…`：最里层的 [base]（标识符 / 无接收者调用 / 别的表达式）
/// 与其后由里到外的各段（下标记 `[]`）。级联取被级联的对象本身。
class _Chain {
  _Chain(this.base, this.members);

  final Expression base;
  final List<String> members;
}

_Chain _chainOf(Expression e) {
  final List<String> outerFirst = <String>[];
  Expression v = _unwrap(e);
  while (true) {
    switch (v) {
      case PropertyAccess():
        outerFirst.add(v.propertyName.name);
        v = _unwrap(v.realTarget);
      case MethodInvocation(:final Expression realTarget?):
        outerFirst.add(v.methodName.name);
        v = _unwrap(realTarget);
      case IndexExpression():
        outerFirst.add('[]');
        v = _unwrap(v.realTarget);
      case CascadeExpression():
        v = _unwrap(receiverOf(v)!);
      case PrefixedIdentifier():
        outerFirst.add(v.identifier.name);
        v = v.prefix;
      default:
        return _Chain(v, outerFirst.reversed.toList());
    }
  }
}

/// 链上最外层的门控处：`fushiMotionDuration(…)` / `fushiRouteMotionDuration(…)`
/// 作基（[at] = -1，得 Duration），`.fushiMotion` / `FushiMotionScheme.of(…)` 这一段
/// （得 FushiMotionScheme）。门控处之后的段由 [_Resolver._builtinChain] 核对。
/// 门控名按名字认：本库声明了同名东西（[shadowed]）的名字不算——`.fushiMotion`
/// 只有在它必然是 `BuildContext` 上的 `FushiMotionContext` 扩展 getter 时才是门控
/// （跨库的同名声明由守卫在整个 lib 里禁掉；接收者必须是链的基、且 [isContext]
/// 认得出是 `BuildContext`，`dynamic cfg` 上的 `.fushiMotion` 是动态派发的任意成员）。
({int at, String type})? _gatePoint(
  _Chain c,
  Set<String> shadowed,
  bool Function(Expression receiver) isContext,
) {
  for (int i = c.members.length - 1; i >= 0; i--) {
    final String m = c.members[i];
    if (m == 'fushiMotion' &&
        !shadowed.contains(m) &&
        i == 0 &&
        isContext(c.base)) {
      return (at: i, type: 'FushiMotionScheme');
    }
    if (i == 0 &&
        m == 'of' &&
        !shadowed.contains('FushiMotionScheme') &&
        c.base is SimpleIdentifier &&
        (c.base as SimpleIdentifier).name == 'FushiMotionScheme') {
      return (at: 0, type: 'FushiMotionScheme');
    }
  }
  final Expression base = c.base;
  if (base is MethodInvocation &&
      isBareCall(base) &&
      _gateFunctions.contains(base.methodName.name) &&
      !shadowed.contains(base.methodName.name)) {
    return (at: -1, type: 'Duration');
  }
  return null;
}

/// `fushiMotionEnabled(ctx) ? … : Duration.zero` / `!fushiMotionEnabled(ctx) ?
/// Duration.zero : …`。
bool _isHandGate(ConditionalExpression c, Set<String> shadowed) {
  if (shadowed.contains('fushiMotionEnabled')) return false;
  bool isEnabledCall(Expression e) {
    final Expression v = _unwrap(e);
    return v is MethodInvocation &&
        isBareCall(v) &&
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
    return constructedNameOf(v) == (type: 'Duration', constructor: null);
  }
  return v is MethodInvocation &&
      isBareCall(v) &&
      v.methodName.name == 'Duration';
}

/// [path]（`/` 分隔）所属库的主文件：part 文件取 `part of` 指向的文件，其余是自己。
String libraryOf(String path, String raw) {
  if (!raw.contains('part of')) return path;
  final CompilationUnit unit = parseString(
    content: raw.replaceAll('\r\n', '\n'),
    throwIfDiagnostics: false,
  ).unit;
  for (final Directive d in unit.directives) {
    if (d is PartOfDirective) {
      final String? uri = d.uri?.stringValue;
      if (uri != null) {
        final int slash = path.lastIndexOf('/');
        final String base = slash < 0 ? '' : '${path.substring(0, slash)}/';
        return Uri.parse(base).resolve(uri).toString();
      }
    }
  }
  return path;
}
