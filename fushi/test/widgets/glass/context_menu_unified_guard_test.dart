// tests-for-changes: fushi/lib/**
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';
import '../../helpers/design_predicate_scan.dart';

// 桌面右键 / 上下文菜单统一（反馈 FE1HAf43Nb / LfgX1EKRTa / 1gDCLJDr8C）。
//
// 同一类缺陷的三种显形：
//   1. 右键弹屏幕居中的面板 / 对话框，而不是指针处的菜单（插图册卡片）；
//   2. 菜单锚点由调用点自己 `Overlay.of(context)` + `globalToLocal` 算 RelativeRect，
//      算坐标的 Overlay 与菜单真正压进去的不是同一个、或中间隔着一层界面缩放时菜单
//      偏离指针（字幕查词卡片的「复制 / 全选」、查词弹窗的「搜索 / 复制」）；
//   3. 各页面自拼菜单项（裸文字 / 自绘 Row），右键菜单长得各不一样。
//
// 机制收口：
//   - `showFushiMenu` 只收 `positionBuilder`（锚点由菜单路由在它自己的 Overlay 里换算，
//     见 fushi_glass_overlays.dart「菜单锚点」节）——调用点已经**编译不过**算好的
//     RelativeRect，本守卫再钉住「lib/ 里不再手算 RelativeRect」；
//   - 文本选区菜单的锚点换算收进 `FushiTextContextMenu`（`textContextMenuAnchorsInOverlay`），
//     工具条控件只在 fushi_text_selection.dart 与它的 Apple 皮肤实现
//     apple/apple_text_context_menu.dart（只由 FushiTextContextMenu 调进来，收的是
//     已换算好的锚点）里构造；
//   - 右键入口（`ContextMenuTrigger.onInvoke` / `contextMenuInvoker(…)`）同步可达的
//     执行体里不许直接弹居中面板 / 对话框，除非它按 `activeContextMenuAnchor` 分流
//     （右键在指针处弹 `showFushiContextMenu` / `showMediaItemActions`，长按 / 键盘才走面板）；
//   - `showFushiContextMenu` 的菜单项只收 `FushiPopupMenuItem` / `PopupMenuDivider`（运行期
//     断言 + 本守卫对字面量列表的静态检查）。

const String _overlaysFile =
    'lib/src/utils/components/glass/fushi_glass_overlays.dart';

/// 文本选区菜单的实现文件：包装层 + 它的 Apple 皮肤（触屏 / 桌面两种形态按平台
/// 选，这种「同一皮肤内按平台选形态」只许写在 Apple 皮肤文件里，见
/// sdk_platform_dispatch_ratchet_test）。
const Set<String> _textSelectionFiles = <String>{
  'lib/src/utils/components/fushi_text_selection.dart',
  'lib/src/utils/components/apple/apple_text_context_menu.dart',
};

/// 居中 / 底部的模态容器：右键入口直接弹它们 = 右键不在指针处出菜单。
const Set<String> _modalPresenters = <String>{
  'adaptiveModalSheet',
  'showAppDialog',
  'showModalBottomSheet',
  'showDialog',
  'showCupertinoModalPopup',
  'showFushiAppleSurface',
  'showAdaptiveDialogSurface',
};

/// 统一的指针处菜单出口：右键入口经它们弹菜单即合规（它们内部按右键锚点定位）。
const Set<String> _menuPresenters = <String>{
  'showFushiContextMenu',
  'showFushiActionMenu',
  'showFushiMenu',
  'showMediaItemActions',
  'showBatchItemActions',
  'showMusicActionMenu',
};

/// 居中 / 底部模态容器。上表的公共入口按名字认；各页面自起的 `show…Sheet` / `show…Dialog`
/// 包装函数：语料里有它的声明（[declared]）就**沿声明追进去**（看它里面弹的是什么），
/// 语料里没有声明（框架 / 包里的）才按命名约定当模态。
bool _isModalPresenter(String name, bool Function(String) declared) =>
    _modalPresenters.contains(name) ||
    (RegExp(r'^show\w*(Sheet|Dialog)$').hasMatch(name) && !declared(name));

/// 文本选区工具条控件：锚点按「Overlay 本地坐标」排版，只能经 `FushiTextContextMenu`
/// 换算后构造。
const Set<String> _textToolbars = <String>{
  'DesktopTextSelectionToolbar',
  'TextSelectionToolbar',
  'CupertinoAdaptiveTextSelectionToolbar',
  'CupertinoDesktopTextSelectionToolbar',
  'CupertinoTextSelectionToolbar',
  'AdaptiveTextSelectionToolbar',
  'GlassEditMenu',
};

ArgumentList? _argsOf(AstNode node) => switch (node) {
  MethodInvocation() => node.argumentList,
  InstanceCreationExpression() => node.argumentList,
  _ => null,
};

/// `A.named(…)` 在未解析语法树里是接收者为 `A` 的 [MethodInvocation]。
String? _constructedType(AstNode node) {
  if (node is InstanceCreationExpression) {
    return node.constructorName.type.name.lexeme;
  }
  if (node is MethodInvocation) {
    if (isBareCall(node)) return node.methodName.name;
    if (receiverOf(node) case SimpleIdentifier(:final String name)) return name;
  }
  return null;
}

Expression? _namedArg(ArgumentList args, String name) {
  for (final Argument a in args.arguments) {
    if (a is NamedArgument && a.name.lexeme == name) {
      return a.argumentExpression;
    }
  }
  return null;
}

/// 一份解析好的 lib 源文件。
class _File {
  _File(this.path, this.unit);
  final String path;
  final CompilationUnit unit;
}

/// 一处函数 / 方法声明（可达性分析里「名字 → 体」的落点）。
class _Decl {
  _Decl(this.file, this.node, this.owner, this.isGetter);
  final _File file;

  /// 声明的函数体（顶层函数取 `FunctionExpression`，方法取 `body`）。
  final AstNode node;

  /// 所属类型名，顶层函数为 null。
  final String? owner;
  final bool isGetter;
}

/// 调用 / 构造点：入参表所在文件 + 入参表。
class _CallSite {
  _CallSite(this.file, this.args);
  final _File file;
  final ArgumentList args;
}

/// 整个被扫语料的索引：按名字找声明、按名字找调用 / 构造点、按字段名找持有它的类型。
///
/// 这是**未解析**语法树上的名字级分析（与本仓别的守卫同口径，见
/// `test/helpers/dart_decl_ast.dart`），不是完整的类型解析：私有名只在同一个库
/// （主文件 + `part`）里找，公共名在全语料找；回调形参 / 字段按「持有它的类型 /
/// 函数 + 命名实参」一路追到传入点。
class _Corpus {
  _Corpus(Map<String, String> sources) {
    for (final MapEntry<String, String> e in sources.entries) {
      final _File f = _File(
        e.key,
        parseString(content: e.value, throwIfDiagnostics: false).unit,
      );
      files.add(f);
      for (final PartDirective part in nodesOf<PartDirective>(f.unit)) {
        final String? uri = part.uri.stringValue;
        if (uri == null) continue;
        _libraryOf[Uri.parse(e.key).resolve(uri).path] = e.key;
      }
    }
    for (final _File f in files) {
      _index(f);
    }
  }

  final List<_File> files = <_File>[];
  final Map<String, String> _libraryOf = <String, String>{};
  final Map<String, List<_Decl>> declsByName = <String, List<_Decl>>{};
  final Map<String, List<_CallSite>> callsByName = <String, List<_CallSite>>{};
  final Map<String, Set<String>> fieldOwners = <String, Set<String>>{};
  final Map<String, String> stateWidget = <String, String>{};

  String libraryOf(String path) => _libraryOf[path] ?? path;

  void _index(_File f) {
    void addDecl(String name, AstNode body, String? owner, bool getter) =>
        declsByName
            .putIfAbsent(name, () => <_Decl>[])
            .add(_Decl(f, body, owner, getter));
    for (final CompilationUnitMember m in f.unit.declarations) {
      if (m is FunctionDeclaration) {
        addDecl(m.name.lexeme, m.functionExpression, null, m.isGetter);
      } else if (m is ClassDeclaration) {
        final String owner = m.namePart.typeName.lexeme;
        final NamedType? superType = m.extendsClause?.superclass;
        if (superType != null &&
            superType.name.lexeme == 'State' &&
            (superType.typeArguments?.arguments.length ?? 0) == 1) {
          stateWidget[owner] =
              (superType.typeArguments!.arguments.first as NamedType)
                  .name
                  .lexeme;
        }
        for (final MethodDeclaration md in nodesOf<MethodDeclaration>(m)) {
          addDecl(md.name.lexeme, md.body, owner, md.isGetter);
        }
        for (final FieldDeclaration fd in nodesOf<FieldDeclaration>(m)) {
          for (final VariableDeclaration v in fd.fields.variables) {
            fieldOwners.putIfAbsent(v.name.lexeme, () => <String>{}).add(owner);
          }
        }
        for (final FieldFormalParameter p in nodesOf<FieldFormalParameter>(m)) {
          fieldOwners.putIfAbsent(p.name.lexeme, () => <String>{}).add(owner);
        }
      } else if (m is MixinDeclaration) {
        final String owner = m.name.lexeme;
        for (final MethodDeclaration md in nodesOf<MethodDeclaration>(m)) {
          addDecl(md.name.lexeme, md.body, owner, md.isGetter);
        }
      } else if (m is ExtensionDeclaration) {
        for (final MethodDeclaration md in nodesOf<MethodDeclaration>(m)) {
          addDecl(md.name.lexeme, md.body, null, md.isGetter);
        }
      }
    }
    for (final MethodInvocation c in nodesOf<MethodInvocation>(f.unit)) {
      callsByName
          .putIfAbsent(c.methodName.name, () => <_CallSite>[])
          .add(_CallSite(f, c.argumentList));
      // `C.named(…)` 在未解析树里是接收者为 `C` 的调用：同时按类型名登记。
      if (receiverOf(c) case SimpleIdentifier(:final String name)) {
        callsByName
            .putIfAbsent(name, () => <_CallSite>[])
            .add(_CallSite(f, c.argumentList));
      }
    }
    for (final InstanceCreationExpression c
        in nodesOf<InstanceCreationExpression>(f.unit)) {
      callsByName
          .putIfAbsent(c.constructorName.type.name.lexeme, () => <_CallSite>[])
          .add(_CallSite(f, c.argumentList));
    }
  }
}

/// 一个待扫描的「执行体」：右键入口表达式、或沿调用 / 函数引用 / 回调形参追到的声明体。
class _Unit {
  _Unit(this.file, this.node, [this.trail = '']);
  final _File file;
  final AstNode node;

  /// 从右键入口走到这里的引用链（报错里给出，便于定位）。
  final String trail;
}

/// 一处没经统一菜单出口分流的模态调用。
class _ModalHit {
  _ModalHit(this.file, this.call, this.name, this.trail);
  final String trail;
  final _File file;
  final MethodInvocation call;
  final String name;
}

/// 扫描一个执行体：收模态调用、统一菜单出口调用、锚点读取，以及要继续追的名字引用。
///
/// 统一菜单出口（`showFushiActionMenu` 等）的**实参整棵不进**：菜单项选中后再弹的确认框 /
/// 编辑框是后续步骤，不是「右键弹居中面板」；模态容器调用的实参（`builder`）同理。
///
/// 嵌套的闭包字面量是**延后执行**的（菜单项的 `onTap` / `onSelected`、对话框 `builder`、
/// `.then` 回调），其中的模态调用是「选了菜单项之后的后续步骤」，不扫；只扫入口本身会
/// 同步执行的闭包（[executable]：执行体自身，及经括号 / 条件 / `??` 直接取到的闭包字面量）。
class _UnitScan extends RecursiveAstVisitor<void> {
  _UnitScan(AstNode root, this.declared) {
    void collect(AstNode? e) {
      switch (e) {
        case FunctionExpression():
          executable.add(e);
        case ParenthesizedExpression():
          collect(e.expression);
        case ConditionalExpression():
          collect(e.thenExpression);
          collect(e.elseExpression);
        case BinaryExpression():
          collect(e.leftOperand);
          collect(e.rightOperand);
        default:
      }
    }

    collect(root);
  }

  final bool Function(String) declared;
  final Set<AstNode> executable = <AstNode>{};
  final List<MethodInvocation> modals = <MethodInvocation>[];
  final List<MethodInvocation> presenters = <MethodInvocation>[];
  final List<SimpleIdentifier> refs = <SimpleIdentifier>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    if (_menuPresenters.contains(name)) {
      presenters.add(node);
      return;
    }
    if (_isModalPresenter(name, declared)) {
      modals.add(node);
      return;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (executable.contains(node)) super.visitFunctionExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    if (node.inDeclarationContext()) return;
    if (parent is Label) return;
    // 接收者位置（`a.b` 的 `a`、`a.b()` 的 `a`）不是被引用的函数。
    if (parent is PrefixedIdentifier && parent.prefix == node) return;
    if (parent is PropertyAccess && receiverOf(parent) == node) return;
    if (parent is MethodInvocation && receiverOf(parent) == node) return;
    refs.add(node);
  }
}

/// 沿右键入口追到的、没有在指针处分流的模态调用。
class _Reachability {
  _Reachability(this.corpus);
  final _Corpus corpus;
  final Set<AstNode> _seen = <AstNode>{};
  final List<_Unit> _queue = <_Unit>[];
  final List<_ModalHit> hits = <_ModalHit>[];

  static const int _maxUnits = 400;
  static const int _maxCandidates = 4;

  void run(_Unit root) {
    _enqueue(root);
    for (int i = 0; i < _queue.length && i < _maxUnits; i++) {
      _scan(_queue[i]);
    }
  }

  void _enqueue(_Unit u) {
    if (_seen.add(u.node)) _queue.add(u);
  }

  void _scan(_Unit unit) {
    final _UnitScan scan = _UnitScan(
      unit.node,
      (String n) => corpus.declsByName.containsKey(n),
    );
    unit.node.accept(scan);
    for (final MethodInvocation m in scan.modals) {
      if (!_guarded(unit.node, m, scan.presenters)) {
        hits.add(_ModalHit(unit.file, m, m.methodName.name, unit.trail));
      }
    }
    for (final SimpleIdentifier ref in scan.refs) {
      // 已经弹过统一菜单之后的调用是「选了菜单项之后的后续步骤」，不追。
      if (_afterMenu(ref, scan.presenters)) continue;
      _follow(unit, ref);
    }
  }

  /// 模态调用 [m] 在执行体 [unit] 里已按右键锚点分流 / 是菜单之后的后续步骤：
  /// 之前出现过统一菜单出口调用（先弹菜单、再按选择弹确认框），或它落在条件分支里
  /// 且同一执行体还有统一菜单出口（`if (anchor != null) 菜单 else 面板`）。
  /// 无条件直弹、或菜单出口只出现在它之后的顺序里，都不算。
  bool _guarded(
    AstNode unit,
    MethodInvocation m,
    List<MethodInvocation> presenters,
  ) {
    if (presenters.isEmpty) return false;
    if (_afterMenu(m, presenters)) return true;
    for (AstNode? n = m.parent; n != null && n != unit; n = n.parent) {
      if (n is IfStatement ||
          n is IfElement ||
          n is ConditionalExpression ||
          n is SwitchStatement ||
          n is SwitchExpression) {
        return true;
      }
    }
    return false;
  }

  /// [n] 一定在某次统一菜单出口调用之后才会执行：那次调用在 [n] 之前、且它所在的语句块
  /// 把 [n] 包在里面（`if (anchor != null) { 菜单; return; }` 之后的兜底路径不算——
  /// 菜单出口在被跳过的分支里，不支配后面的语句）。
  bool _afterMenu(AstNode n, List<MethodInvocation> presenters) {
    for (final MethodInvocation p in presenters) {
      if (p.offset >= n.offset) continue;
      final Block? block = p.thisOrAncestorOfType<Block>();
      if (block == null) continue;
      for (AstNode? a = n.parent; a != null; a = a.parent) {
        if (a == block) return true;
      }
    }
    return false;
  }

  /// 引用 [ref]（调用名 / 函数引用）→ 追到的执行体。
  void _follow(_Unit unit, SimpleIdentifier ref) {
    final String name = ref.name;
    if (_menuPresenters.contains(name) || _modalPresenters.contains(name)) {
      return;
    }
    final AstNode? parent = ref.parent;
    final Expression? receiver = switch (parent) {
      PrefixedIdentifier() when parent.identifier == ref => parent.prefix,
      PropertyAccess() when parent.propertyName == ref => receiverOf(parent),
      MethodInvocation() when parent.methodName == ref => receiverOf(parent),
      _ => null,
    };
    final bool bare = receiver == null || receiver is ThisExpression;
    final AstNode? member = _outermostMember(ref);
    // 作为实参交给别的调用的函数引用（`Ctx(deleteLocal: _delete)`、条件里的
    // `ok ? _a : null`）是把回调递出去、并不在右键派发期间执行；入口表达式本身的引用
    // （`onSecondaryTap: _open` / `a ? _x : _y`）除外。`x.f != null` 之类的空判断只是读。
    AstNode slot = ref;
    while (slot != unit.node &&
        slot.parent != null &&
        (slot.parent is PrefixedIdentifier ||
            slot.parent is PropertyAccess ||
            slot.parent is ParenthesizedExpression ||
            slot.parent is ConditionalExpression ||
            slot.parent is BinaryExpression)) {
      slot = slot.parent!;
      if (slot is BinaryExpression &&
          (slot.operator.lexeme == '==' || slot.operator.lexeme == '!=')) {
        return;
      }
    }
    if (slot != unit.node &&
        !(parent is MethodInvocation && parent.methodName == ref) &&
        (slot.parent is ArgumentList || slot.parent is NamedArgument)) {
      return;
    }

    if (bare && member != null) {
      // 局部变量 / 局部函数：追它的初始化式 / 函数体。
      for (final VariableDeclaration v in nodesOf<VariableDeclaration>(
        member,
      )) {
        if (v.name.lexeme == name && v.initializer != null) {
          _enqueue(_Unit(unit.file, v.initializer!, '${unit.trail}>$name'));
          return;
        }
      }
      for (final FunctionDeclaration f in nodesOf<FunctionDeclaration>(
        member,
      )) {
        if (f.name.lexeme == name && f.parent is! CompilationUnit) {
          _enqueue(
            _Unit(unit.file, f.functionExpression, '${unit.trail}>$name'),
          );
          return;
        }
      }
      // 外层函数的形参：追到各调用点传进来的实参。
      if (_hasParameter(member, name)) {
        final String? fn = switch (member) {
          MethodDeclaration() => member.name.lexeme,
          FunctionDeclaration() => member.name.lexeme,
          _ => null,
        };
        if (fn != null) _forwardNamedArg(fn, name, unit.trail);
        return;
      }
    }

    // 回调字段：`widget.x`（State 里）/ 本类字段 / 任意 `entry.x` 数据对象的字段。
    final ClassDeclaration? cls = ref.thisOrAncestorOfType<ClassDeclaration>();
    final String? clsName = cls?.namePart.typeName.lexeme;
    final Set<String>? owners = corpus.fieldOwners[name];
    if (owners != null) {
      final Set<String> targets = <String>{};
      if (receiver is SimpleIdentifier && receiver.name == 'widget') {
        final String? w = corpus.stateWidget[clsName];
        if (w != null && owners.contains(w)) targets.add(w);
      } else if (bare) {
        if (clsName != null && owners.contains(clsName)) targets.add(clsName);
      } else if (receiver is SimpleIdentifier) {
        // 数据对象的字段（`entry.onLongPress` / `callbacks.onContextMenu`）：能从形参 /
        // 局部 / 字段的类型标注读到接收者类型就只追那个类型，读不到才按全部持有者。
        final String? type = _receiverType(receiver.name, ref);
        if (type == null) {
          targets.addAll(owners);
        } else if (owners.contains(type)) {
          targets.add(type);
        }
      } else {
        targets.addAll(owners);
      }
      if (targets.isNotEmpty && targets.length <= 8) {
        for (final String t in targets) {
          _forwardNamedArg(t, name, unit.trail);
        }
        // 字段型回调不是声明，不再按名找方法体。
        if (!bare || (clsName != null && owners.contains(clsName))) return;
      }
    }

    // 其余按名字找函数 / 方法体。
    final List<_Decl> all = (corpus.declsByName[name] ?? <_Decl>[])
        .where((_Decl d) => !d.isGetter)
        .toList();
    if (all.isEmpty) return;
    final bool private = name.startsWith('_');
    final String lib = corpus.libraryOf(unit.file.path);
    List<_Decl> picks = all
        .where((_Decl d) => !private || corpus.libraryOf(d.file.path) == lib)
        .toList();
    if (bare) {
      final List<_Decl> own = picks
          .where((_Decl d) => d.owner == clsName && d.file == unit.file)
          .toList();
      final List<_Decl> sameLib = picks
          .where((_Decl d) => corpus.libraryOf(d.file.path) == lib)
          .toList();
      picks = own.isNotEmpty ? own : sameLib;
    }
    if (picks.length > _maxCandidates) return;
    for (final _Decl d in picks) {
      _enqueue(_Unit(d.file, d.node, '${unit.trail}>$name'));
    }
  }

  /// [ref] 处名为 [name] 的形参 / 局部 / 字段的类型标注（读不到返回 null）。
  String? _receiverType(String name, AstNode ref) {
    final AstNode? member = _outermostMember(ref);
    String? typeName(TypeAnnotation? t) =>
        t is NamedType ? t.name.lexeme : null;
    if (member != null) {
      final FormalParameterList? params = switch (member) {
        MethodDeclaration() => member.parameters,
        FunctionDeclaration() => member.functionExpression.parameters,
        _ => null,
      };
      for (final FormalParameter p
          in params?.parameters ?? <FormalParameter>[]) {
        if (p.name?.lexeme == name && p is RegularFormalParameter) {
          final String? t = typeName(p.type);
          if (t != null) return t;
        }
      }
      for (final VariableDeclarationList l in nodesOf<VariableDeclarationList>(
        member,
      )) {
        if (l.variables.any((VariableDeclaration v) => v.name.lexeme == name)) {
          final String? t = typeName(l.type);
          if (t != null) return t;
        }
      }
      for (final DeclaredIdentifier d in nodesOf<DeclaredIdentifier>(member)) {
        if (d.name.lexeme == name) {
          final String? t = typeName(d.type);
          if (t != null) return t;
        }
      }
    }
    final ClassDeclaration? cls = ref.thisOrAncestorOfType<ClassDeclaration>();
    if (cls != null) {
      for (final FieldDeclaration f in nodesOf<FieldDeclaration>(cls)) {
        if (f.fields.variables.any(
          (VariableDeclaration v) => v.name.lexeme == name,
        )) {
          final String? t = typeName(f.fields.type);
          if (t != null) return t;
        }
      }
    }
    return null;
  }

  /// 把 [ref] 所在的最外层成员（顶层函数 / 类成员）。
  AstNode? _outermostMember(AstNode ref) {
    AstNode? found;
    for (AstNode? n = ref; n != null; n = n.parent) {
      if (n is MethodDeclaration ||
          (n is FunctionDeclaration && n.parent is CompilationUnit) ||
          n is ConstructorDeclaration) {
        found = n;
      }
    }
    return found;
  }

  bool _hasParameter(AstNode member, String name) {
    final FormalParameterList? params = switch (member) {
      MethodDeclaration() => member.parameters,
      FunctionDeclaration() => member.functionExpression.parameters,
      _ => null,
    };
    if (params == null) return false;
    return params.parameters.any((FormalParameter p) => p.name?.lexeme == name);
  }

  /// 名为 [callee] 的函数 / 方法 / 类型的全部调用点里，命名实参 [arg] 的表达式入队。
  void _forwardNamedArg(String callee, String arg, String trail) {
    for (final _CallSite site in corpus.callsByName[callee] ?? <_CallSite>[]) {
      final Expression? e = _namedArg(site.args, arg);
      if (e != null) {
        _enqueue(_Unit(site.file, e, '$trail>$callee.$arg'));
      }
    }
  }
}

/// 右键入口（`ContextMenuTrigger.onInvoke:` / `contextMenuInvoker(…)` / 组件的
/// `onSecondaryTap:` 实参）：(文件, 表达式)。
List<_Unit> _contextMenuRoots(_File f) {
  final List<_Unit> roots = <_Unit>[];
  for (final AstNode n in <AstNode>[
    ...nodesOf<MethodInvocation>(f.unit),
    ...nodesOf<InstanceCreationExpression>(f.unit),
  ]) {
    final ArgumentList? args = _argsOf(n);
    if (args == null) continue;
    if (_constructedType(n) == 'ContextMenuTrigger') {
      final Expression? invoke = _namedArg(args, 'onInvoke');
      if (invoke != null) roots.add(_Unit(f, invoke));
    } else if (n is MethodInvocation &&
        isBareCall(n) &&
        n.methodName.name == 'contextMenuInvoker' &&
        args.arguments.isNotEmpty) {
      roots.add(_Unit(f, args.arguments.first.argumentExpression));
    }
    final Expression? secondary = _namedArg(args, 'onSecondaryTap');
    if (secondary != null) roots.add(_Unit(f, secondary));
  }
  return roots;
}

/// 规则 1 补充：Overlay 渲染盒换算（`globalToLocal` / 带 `ancestor:` 的 `localToGlobal`）
/// 的结果流进「窗口坐标」入参（`globalPosition:` / `fushiMenu*Position(…)`）= 二次换算。
List<String> _overlayDoubleConvert(_File f) {
  const Set<String> sinks = <String>{
    'fushiMenuPointerPosition',
    'fushiMenuGlobalRectPosition',
  };
  bool converts(AstNode n) => nodesOf<MethodInvocation>(n).any(
    (MethodInvocation c) =>
        c.methodName.name == 'globalToLocal' ||
        (c.methodName.name == 'localToGlobal' &&
            _namedArg(c.argumentList, 'ancestor') != null),
  );
  final List<String> out = <String>[];
  for (final AstNode member in <AstNode>[
    ...nodesOf<FunctionDeclaration>(f.unit),
    ...nodesOf<MethodDeclaration>(f.unit),
  ]) {
    final Set<String> tainted = <String>{
      for (final VariableDeclaration v in nodesOf<VariableDeclaration>(member))
        if (v.initializer != null && converts(v.initializer!)) v.name.lexeme,
    };
    bool flows(AstNode arg) =>
        converts(arg) ||
        nodesOf<SimpleIdentifier>(
          arg,
        ).any((SimpleIdentifier id) => tainted.contains(id.name));
    for (final MethodInvocation call in nodesOf<MethodInvocation>(member)) {
      final String name = call.methodName.name;
      final Expression? global = name == 'showFushiContextMenu'
          ? _namedArg(call.argumentList, 'globalPosition')
          : null;
      final bool sink = sinks.contains(name) || global != null;
      if (!sink) continue;
      final AstNode arg = global ?? call.argumentList;
      if (flows(arg)) {
        out.add(
          '${f.path}:${f.unit.lineInfo.getLocation(call.offset).lineNumber} '
          '$name 的锚点经 Overlay 渲染盒二次换算（globalToLocal / '
          'localToGlobal(ancestor:)）— 只传窗口坐标，换算由菜单路由在自己的 Overlay 里做',
        );
      }
    }
  }
  return out;
}

/// 单文件规则（1、2、4 与 Overlay 二次换算）。
List<String> _perFileOffenders(_File f) {
  final String path = f.path;
  final CompilationUnit unit = f.unit;
  final List<String> offenders = <String>[];
  int lineOf(AstNode n) => unit.lineInfo.getLocation(n.offset).lineNumber;

  // 1. 手算 RelativeRect（菜单锚点只能交给 positionBuilder 族）。
  if (path != _overlaysFile) {
    for (final AstNode n in <AstNode>[
      ...nodesOf<MethodInvocation>(unit),
      ...nodesOf<InstanceCreationExpression>(unit),
      ...nodesOf<PrefixedIdentifier>(unit),
    ]) {
      final bool relative = switch (n) {
        PrefixedIdentifier() => n.prefix.name == 'RelativeRect',
        _ => _constructedType(n) == 'RelativeRect',
      };
      if (relative) {
        offenders.add(
          '$path:${lineOf(n)} 手算 RelativeRect — 菜单锚点用 '
          'fushiMenuAnchorPosition / fushiMenuBoxPosition / fushiMenuPointerPosition '
          '/ fushiMenuGlobalRectPosition，或右键直接 showFushiContextMenu',
        );
      }
    }
    offenders.addAll(_overlayDoubleConvert(f));
  }

  // 2. 文本选区工具条只在 fushi_text_selection.dart（及其 Apple 皮肤）里构造。
  if (!_textSelectionFiles.contains(path)) {
    for (final AstNode n in <AstNode>[
      ...nodesOf<MethodInvocation>(unit),
      ...nodesOf<InstanceCreationExpression>(unit),
    ]) {
      final String? type = _constructedType(n);
      if (type != null && _textToolbars.contains(type)) {
        offenders.add(
          '$path:${lineOf(n)} 直接构造 $type — 文本选区菜单走 FushiTextContextMenu'
          '（锚点在那里换算到菜单所在 Overlay）',
        );
      }
    }
  }

  // 4. showFushiContextMenu 的字面量菜单项只收 FushiPopupMenuItem / PopupMenuDivider。
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    if (call.methodName.name != 'showFushiContextMenu') continue;
    final Expression? items = _namedArg(call.argumentList, 'items');
    if (items is! ListLiteral) continue;
    for (final AstNode n in <AstNode>[
      ...nodesOf<MethodInvocation>(items),
      ...nodesOf<InstanceCreationExpression>(items),
    ]) {
      final String? type = _constructedType(n);
      if (type == 'PopupMenuItem' || type == 'CheckedPopupMenuItem') {
        offenders.add(
          '$path:${lineOf(n)} showFushiContextMenu 里的 $type — 右键菜单项用 '
          'FushiPopupMenuItem（图标 + 文字的统一菜单行）',
        );
      }
    }
  }
  return offenders;
}

/// 违规清单（`路径:行 说明`）。[sources]：路径（相对 `fushi/`）→ 源码；规则 3 沿
/// 右键入口 / `onSecondaryTap:` 实参跨文件追到模态调用。
List<String> contextMenuOffendersAll(Map<String, String> sources) {
  final _Corpus corpus = _Corpus(sources);
  final List<String> offenders = <String>[];
  for (final _File f in corpus.files) {
    offenders.addAll(_perFileOffenders(f));
  }
  // 3. 右键入口不直接弹居中面板 / 对话框（跨文件）。
  for (final _File f in corpus.files) {
    for (final _Unit root in _contextMenuRoots(f)) {
      final _Reachability reach = _Reachability(corpus)..run(root);
      for (final _ModalHit hit in reach.hits) {
        final int rootLine = f.unit.lineInfo
            .getLocation(root.node.offset)
            .lineNumber;
        final int hitLine = hit.file.unit.lineInfo
            .getLocation(hit.call.offset)
            .lineNumber;
        offenders.add(
          '${f.path}:$rootLine 右键入口直达 ${hit.name}'
          '（${hit.file.path}:$hitLine，经 ${hit.trail}）— '
          '右键在指针处弹统一右键菜单（showFushiActionMenu / showFushiContextMenu），'
          '长按 / 键盘才走面板',
        );
      }
    }
  }
  return offenders.toSet().toList();
}

/// 语料里的右键入口数（守卫自身的非空转校验：追不到入口 = 守卫失明）。
int contextMenuRootCount(Map<String, String> sources) {
  final _Corpus corpus = _Corpus(sources);
  return <int>[
    for (final _File f in corpus.files) _contextMenuRoots(f).length,
  ].fold(0, (int a, int b) => a + b);
}

/// 单文件语料（自检用）。
List<String> contextMenuOffenders(String path, String source) =>
    contextMenuOffendersAll(<String, String>{path: source});

void main() {
  test('桌面右键 / 上下文菜单只走统一入口（锚点、容器、菜单项）', () {
    final Map<String, String> sources = readLibSources();
    // 非空转：`onSecondaryTap:` 实参（lib 里约 50 处）加上 `ContextMenuTrigger` /
    // `contextMenuInvoker` 入口，追不到这么多说明解析 / 取实参的写法失效了。
    expect(contextMenuRootCount(sources), greaterThan(60));
    final List<String> offenders = contextMenuOffendersAll(sources);
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  group('守卫自检', () {
    test('手算 RelativeRect 红，positionBuilder 绿', () {
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'void f() => showFushiMenu(context: c, position: '
              'RelativeRect.fromRect(a, b), items: i);',
        ),
        hasLength(1),
      );
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'void f() => showFushiMenu(context: c, positionBuilder: '
              'fushiMenuPointerPosition(p), items: i);',
        ),
        isEmpty,
      );
    });

    test('页面里直接构造文本工具条红', () {
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'Widget f() => DesktopTextSelectionToolbar(anchor: a, children: c);',
        ),
        hasLength(1),
      );
    });

    test('右键入口经同文件方法直达居中面板红；按锚点分流绿', () {
      const String sheet = '''
Widget b() => ContextMenuTrigger(
  onInvoke: contextMenuInvoker(() => _menu()),
  child: c,
);
Future<void> _menu() async {
  await adaptiveModalSheet<void>(context: context, builder: b);
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', sheet), hasLength(1));
      const String tearOff = '''
Widget b() => ContextMenuTrigger(onInvoke: (Offset _) => _menu(), child: c);
void _menu() { showAppDialog<void>(context: context, builder: b); }
''';
      expect(
        contextMenuOffenders('lib/src/pages/x.dart', tearOff),
        hasLength(1),
      );
      const String aware = '''
Widget b() => ContextMenuTrigger(
  onInvoke: contextMenuInvoker(_menu),
  child: c,
);
Future<void> _menu() async {
  final Offset? p = activeContextMenuAnchor;
  if (p != null) {
    await showFushiContextMenu<int>(context: context, globalPosition: p, items: i);
  } else {
    await adaptiveModalSheet<void>(context: context, builder: b);
  }
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', aware), isEmpty);
    });

    test('无条件直弹面板、另一分支才弹菜单仍红（不再整入口放行）', () {
      const String src = '''
Widget b() => ContextMenuTrigger(onInvoke: contextMenuInvoker(_menu), child: c);
Future<void> _menu() async {
  await showAppDialog<void>(context: context, builder: b);
  await showFushiContextMenu<int>(context: c, globalPosition: p, items: i);
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', src), hasLength(1));
      const String after = '''
Widget b() => ContextMenuTrigger(onInvoke: contextMenuInvoker(_menu), child: c);
Future<void> _menu() async {
  final int? v = await showFushiContextMenu<int>(context: c, globalPosition: p, items: i);
  if (v == 1) await showAppDialog<void>(context: context, builder: b);
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', after), isEmpty);
    });

    test('菜单项选中后才弹的面板（统一出口的实参里）不算右键直弹', () {
      const String src = '''
Widget b() => ContextMenuTrigger(
  onInvoke: contextMenuInvoker(() => showFushiActionMenu(
    context: context,
    actions: [FushiMenuAction(onTap: () => showAppDialog<void>(context: context, builder: b))],
  )),
  child: c,
);
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', src), isEmpty);
    });

    test('onSecondaryTap 实参跨文件（回调形参 / 字段 / 数据对象字段）追到直弹面板红', () {
      final Map<String, String> sources = <String, String>{
        'lib/src/a/card.dart': '''
class Card extends StatelessWidget {
  const Card({required this.onLongPress});
  final VoidCallback onLongPress;
  Widget build(BuildContext context) => Tile(onSecondaryTap: onLongPress);
}
class Entry { const Entry({required this.onLongPress}); final VoidCallback onLongPress; }
Widget entryTile(Entry entry) => Tile(onSecondaryTap: entry.onLongPress);
Widget card2(VoidCallback onMenu) => Tile(onSecondaryTap: onMenu);
''',
        'lib/src/b/page.dart': '''
Widget use() => Card(onLongPress: () => _sheet());
Future<void> _sheet() => adaptiveModalSheet<void>(context: context, builder: b);
Widget use2() => entryTile(Entry(onLongPress: () => showAppDialog<void>(context: context, builder: b)));
Widget use3() => card2(() => showMediaItemActions<void>(context: context, builder: b));
''',
      };
      final List<String> offenders = contextMenuOffendersAll(sources);
      expect(
        offenders.where((String o) => o.contains('adaptiveModalSheet')),
        isNotEmpty,
      );
      expect(
        offenders.where((String o) => o.contains('showAppDialog')),
        isNotEmpty,
      );
      expect(
        offenders.where((String o) => o.contains('showMediaItemActions')),
        isEmpty,
      );
    });

    test('Overlay 渲染盒换算后的锚点再交给菜单出口红', () {
      const String src = '''
void f(BuildContext context, Offset p) {
  final RenderBox o = Overlay.of(context).context.findRenderObject() as RenderBox;
  final Offset local = o.globalToLocal(p);
  showFushiContextMenu<int>(context: context, globalPosition: local, items: i);
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', src), hasLength(1));
      const String viaPointer = '''
void f(BuildContext context, Offset p) {
  final Offset a = (context.findRenderObject() as RenderBox)
      .localToGlobal(Offset.zero, ancestor: overlay);
  showFushiMenu(context: context, positionBuilder: fushiMenuPointerPosition(a), items: i);
}
''';
      expect(
        contextMenuOffenders('lib/src/pages/x.dart', viaPointer),
        hasLength(1),
      );
      const String ok = '''
void f(BuildContext context, Offset p) {
  showFushiContextMenu<int>(context: context, globalPosition: p, items: i);
}
''';
      expect(contextMenuOffenders('lib/src/pages/x.dart', ok), isEmpty);
    });

    test('showFushiContextMenu 里的裸 PopupMenuItem 红', () {
      expect(
        contextMenuOffenders(
          'lib/src/pages/x.dart',
          'void f() => showFushiContextMenu<int>(context: c, globalPosition: p, '
              'items: <PopupMenuEntry<int>>[PopupMenuItem<int>(value: 1, '
              'child: Text("a"))]);',
        ),
        hasLength(1),
      );
    });
  });
}
