/// 「点按会弹菜单 / 锚定面板的控件，触摸按住也要立刻展开」的语法树扫描（守卫是
/// `test/build/menu_press_hold_guard_test.dart`）。
///
/// 从真正打开菜单的调用（[kMenuOpeners]）出发，顺着调用关系找出全部「会打开菜单的函数」，
/// 直到找到把它接到点按上的那个控件，逐个控件判有没有接按住：
/// - 函数 / 方法体里调用了会打开菜单的函数，它自己也算；
/// - 经构造参数传给别的类的回调（`LyricsPlayerMd3(onSpeed: _openSpeed)`），那个类里的
///   同名字段也算，继续往里找；
/// - 局部变量 / 字段写了类型的（`final MusicItemMenu menu`），`menu.open(...)` 按类型认。
///
/// 控件算接了按住，满足其一即可：
/// - 自己写了 `opensMenu: true`；
/// - 外面包着 `FushiMenuPressHold`（隔着同一个类里的 `_buildXxx()` 也认），或同一个声明里
///   有一颗 `FushiMenuPressHold` 打开的是同一个函数；
/// - 它是本仓的控件，自己把收到的点按回调接进了上面两种之一。
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';
import 'source_corpus.dart';
import 'source_corpus_ast.dart';

/// 打开菜单 / 锚定面板的公共入口。`FushiPopupMenuButton` / `FushiMenuAnchor` /
/// `FushiDropdownButton` 这类公共件自带按住即开，不走这里。
const Set<String> kMenuOpeners = <String>{
  'showFushiMenu',
  'FushiAnchoredPopoverRoute',
};

/// 从锚定面板里问一句「删不删」的确认框不是菜单：按住即开会让手指滑过去松手就删掉，
/// 所以不从这个文件往外找。
const String kConfirmPopoverPath =
    'lib/src/utils/components/fushi_confirm_popover.dart';

/// 点按回调的参数名：接到这些参数上就是「点按打开菜单」。
const Set<String> kTapLabels = <String>{
  'onTap',
  'onPressed',
  'onTapUp',
  'onTapDown',
  'onActivate',
  'onSelected',
};

/// 一个点按会打开菜单的控件。
class MenuTapSite {
  const MenuTapSite({
    required this.path,
    required this.line,
    required this.widget,
    required this.opener,
    required this.held,
  });

  /// 相对 `fushi/` 的路径。
  final String path;
  final int line;

  /// 控件名（`FushiIconButton`）。
  final String widget;

  /// 点按调用的、会打开菜单的函数。
  final String opener;

  /// 接了按住即开。
  final bool held;

  @override
  String toString() => '$path:$line $widget → $opener';
}

/// 扫 [files]，返回全部点按打开菜单的控件。
List<MenuTapSite> scanMenuTapSites(List<SourceFile> files) =>
    _Scan(files).run();

/// 一个会打开菜单的名字：[owner] 是类名（字段 / 方法），顶层函数与库内私有函数是库路径。
typedef _Opener = ({String owner, String name});

class _Scan {
  _Scan(this.files) {
    for (final SourceFile file in files) {
      final String? host = _partOfUri(file);
      _library[file.path] = host == null
          ? file.path
          : _resolve(file.path, host);
    }
  }

  /// `part of '<uri>';` 的 uri；不是 part 文件返回 null。先按文本粗筛，全树都解析太慢。
  static String? _partOfUri(SourceFile file) => file.text.contains('part of')
      ? file.unit.directives
            .whereType<PartOfDirective>()
            .firstOrNull
            ?.uri
            ?.stringValue
      : null;

  final List<SourceFile> files;

  /// 文件里出现过的标识符：逐个名字去全文里找要几分钟，建一次索引只要几秒。
  late final Map<SourceFile, Set<String>> _names = <SourceFile, Set<String>>{
    for (final SourceFile file in files)
      file: <String>{
        for (final RegExpMatch m in _identifier.allMatches(file.text)) m[0]!,
      },
  };

  static final RegExp _identifier = RegExp(r'[A-Za-z_$][\w$]*');

  final Map<String, bool> _declared = <String, bool>{};

  /// [name] 是本仓声明的类：回调传给框架的类（`GestureDetector`、`PageView`）就到头了。
  /// 先按标识符索引与文本粗筛，再由语法树确认。
  bool declaresClass(String name) => _declared[name] ??= files.any(
    (SourceFile file) =>
        _names[file]!.contains(name) &&
        file.text.contains('class $name') &&
        file.unit.declarations.whereType<ClassDeclaration>().any(
          (ClassDeclaration d) => d.namePart.typeName.lexeme == name,
        ),
  );

  /// 类 / 顶层函数名 → 声明（控件自己有没有接按住要看它的实现）。
  late final Map<String, List<AstNode>> _declarations = _declare();

  Map<String, List<AstNode>> _declare() {
    final Map<String, List<AstNode>> out = <String, List<AstNode>>{};
    for (final SourceFile file in files) {
      final Set<String> names = _names[file]!;
      if (!names.contains('FushiMenuPressHold') &&
          !names.contains('opensMenu')) {
        continue;
      }
      for (final CompilationUnitMember d in file.unit.declarations) {
        final String? name = switch (d) {
          ClassDeclaration() => _widgetOf(d) ?? d.namePart.typeName.lexeme,
          FunctionDeclaration() => d.name.lexeme,
          _ => null,
        };
        if (name != null) (out[name] ??= <AstNode>[]).add(d);
      }
    }
    return out;
  }

  /// 文件 → 它所在的库（主文件路径）。
  final Map<String, String> _library = <String, String>{};

  /// 全局可见的（公开顶层函数）。
  final Set<String> _global = <String>{...kMenuOpeners};
  final Set<_Opener> _openers = <_Opener>{};

  static String _resolve(String from, String uri) {
    if (uri.startsWith('package:fushi/')) {
      return 'lib/${uri.substring('package:fushi/'.length)}';
    }
    final List<String> out = from.split('/')..removeLast();
    for (final String seg in uri.split('/')) {
      if (seg == '..') {
        out.removeLast();
      } else if (seg != '.') {
        out.add(seg);
      }
    }
    return out.join('/');
  }

  List<MenuTapSite> run() {
    final Map<String, List<MenuTapSite>> sites = <String, List<MenuTapSite>>{};
    Set<String> newGlobal = <String>{..._global};
    Set<_Opener> newOpeners = <_Opener>{};
    // 只重扫提到了新名字的文件：全树每轮都走一遍要几分钟。
    while (newGlobal.isNotEmpty || newOpeners.isNotEmpty) {
      final Set<String> global = <String>{..._global};
      final Set<_Opener> openers = <_Opener>{..._openers};
      for (final SourceFile file in files) {
        if (file.path == kConfirmPopoverPath) continue;
        if (!_mentions(file, newGlobal, newOpeners)) continue;
        final _FileVisitor visitor = _FileVisitor(this, file);
        file.unit.accept(visitor);
        sites[file.path] = visitor.sites;
      }
      newGlobal = _global.difference(global);
      newOpeners = _openers.difference(openers);
    }
    return <MenuTapSite>[
      for (final SourceFile file in files) ...?sites[file.path],
    ];
  }

  bool _mentions(SourceFile file, Set<String> global, Set<_Opener> openers) {
    final Set<String> names = _names[file]!;
    return global.any(names.contains) ||
        openers.any(
          (_Opener o) =>
              names.contains(o.name) &&
              (o.owner == _library[file.path] || names.contains(o.owner)),
        );
  }

  /// 本仓的控件 / 函数 [widget] 自己把收到的 [label] 回调接上了按住即开。
  bool wiresPressHold(String widget, String label) =>
      _declarations[widget]?.any((AstNode declaration) {
        final _CallCollector calls = _CallCollector();
        declaration.accept(calls);
        return calls.calls.any((Expression call) {
          final Expression? handler = _calleeOf(call) == 'FushiMenuPressHold'
              ? _argument(call, 'onOpen')
              : _opensMenu(call) && !_forwardsOpensMenu(call)
              ? _argument(call, 'onTap') ?? _argument(call, 'onPressed')
              : null;
          return handler != null && _forwards(handler, label, declaration);
        });
      }) ??
      false;

  /// [handler] 触发时调用名为 [label] 的形参 / 字段。由 `opensMenu` 决定接不接的
  /// （`opensMenu ? onTap : null`、把自己的 `opensMenu` 原样转给里层的
  /// [_forwardsOpensMenu]）不算：那要看使用处传没传。
  /// 先存进局部变量的（`final VoidCallback? open = …onTap…`）顺着变量看。
  static bool _forwards(
    Expression handler,
    String label,
    AstNode declaration, [
    Set<String> seen = const <String>{},
  ]) {
    bool named(String name) {
      if (name == label) return true;
      if (seen.contains(name)) return false;
      final _InitializerFinder finder = _InitializerFinder(name);
      declaration.accept(finder);
      final Set<String> next = <String>{...seen, name};
      return finder.values.any(
        (Expression e) => _forwards(e, label, declaration, next),
      );
    }

    return switch (handler) {
      SimpleIdentifier() => named(handler.name),
      PrefixedIdentifier() => handler.identifier.name == label,
      PropertyAccess() => handler.propertyName.name == label,
      ConditionalExpression(:final Expression condition) =>
        !condition.toSource().contains('opensMenu') &&
            (_forwards(handler.thenExpression, label, declaration, seen) ||
                _forwards(handler.elseExpression, label, declaration, seen)),
      FunctionExpression() =>
        _identifier
            .allMatches(handler.body.toSource())
            .any((RegExpMatch m) => named(m[0]!)),
      _ => false,
    };
  }
}

class _FileVisitor extends RecursiveAstVisitor<void> {
  _FileVisitor(this.scan, this.file) : library = scan._library[file.path]!;

  final _Scan scan;
  final SourceFile file;
  final String library;
  final List<MenuTapSite> sites = <MenuTapSite>[];

  // ---- 声明：体里会打开菜单的函数 -------------------------------------------

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (_firesIn(node.functionExpression.body) != null) {
      final String name = node.name.lexeme;
      if (node.parent is CompilationUnit && !name.startsWith('_')) {
        scan._global.add(name);
      } else {
        scan._openers.add((owner: library, name: name));
      }
    }
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (_firesIn(node.body) != null) {
      final String name = node.name.lexeme;
      scan._openers.add((owner: _ownerOf(node) ?? library, name: name));
      if (name.startsWith('_')) {
        scan._openers.add((owner: library, name: name));
      }
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (init != null && _fires(init) != null) {
      scan._openers.add((owner: library, name: node.name.lexeme));
    }
    super.visitVariableDeclaration(node);
  }

  // ---- 接线：谁把它接到了点按上 ---------------------------------------------

  @override
  void visitNamedArgument(NamedArgument node) {
    final String? opener = _fires(node.argumentExpression);
    final AstNode? call = node.parent?.parent;
    if (opener != null && call is Expression) {
      final String? widget = _calleeOf(call);
      final String label = node.name.lexeme;
      if (widget != null && widget != 'FushiMenuPressHold') {
        if (kTapLabels.contains(label)) {
          sites.add(
            MenuTapSite(
              path: file.path,
              line: file.unit.lineInfo.getLocation(node.offset).lineNumber,
              widget: widget,
              opener: opener,
              held: _held(call, label, opener),
            ),
          );
        } else if (scan.declaresClass(widget)) {
          scan._openers.add((owner: widget, name: label));
        }
      }
    }
    super.visitNamedArgument(node);
  }

  bool _held(Expression call, String label, String opener) {
    if (_opensMenu(call)) return true;
    final String? widget = _calleeOf(call);
    if (widget != null && scan.wiresPressHold(widget, label)) return true;
    if (_wrapped(call, <String>{})) return true;
    final AstNode? scope = _enclosingMember(call);
    if (scope == null) return false;
    final _CallCollector calls = _CallCollector();
    scope.accept(calls);
    return calls.calls.any((Expression e) {
      if (_calleeOf(e) != 'FushiMenuPressHold') return false;
      final Expression? open = _argument(e, 'onOpen');
      return open != null && _fires(open) == opener;
    });
  }

  /// [node] 画在 `FushiMenuPressHold` 里面。它所在的 `_buildXxx()` 由别的方法摆进去时，
  /// 看那些摆放处。
  bool _wrapped(AstNode node, Set<String> seen) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is Expression && _calleeOf(n) == 'FushiMenuPressHold') return true;
      if (n is! MethodDeclaration) continue;
      final String name = n.name.lexeme;
      final ClassDeclaration? owner = n
          .thisOrAncestorOfType<ClassDeclaration>();
      if (name == 'build' || owner == null || !seen.add(name)) return false;
      final _CallCollector calls = _CallCollector();
      owner.accept(calls);
      final List<Expression> uses = <Expression>[
        for (final Expression e in calls.calls)
          if (e is MethodInvocation &&
              isBareCall(e) &&
              e.methodName.name == name)
            e,
      ];
      return uses.isNotEmpty && uses.every((Expression e) => _wrapped(e, seen));
    }
    return false;
  }

  static AstNode? _enclosingMember(AstNode node) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is MethodDeclaration ||
          (n is FunctionDeclaration && n.parent is CompilationUnit)) {
        return n;
      }
    }
    return null;
  }

  // ---- 判定 -----------------------------------------------------------------

  /// 作为回调传出去的表达式 [e] 触发时会打开菜单：返回那个函数名。
  String? _fires(Expression e) => switch (e) {
    FunctionExpression() => _firesIn(e.body),
    ParenthesizedExpression() => _fires(e.expression),
    ConditionalExpression() =>
      _fires(e.thenExpression) ?? _fires(e.elseExpression),
    SimpleIdentifier() => _known(null, e.name, e) ? e.name : null,
    PrefixedIdentifier() =>
      _known(e.prefix, e.identifier.name, e) ? e.identifier.name : null,
    PropertyAccess() =>
      _known(receiverOf(e), e.propertyName.name, e)
          ? e.propertyName.name
          : null,
    _ => null,
  };

  /// [body] 执行时会打开菜单：返回那个函数名。具名参数里的闭包是接到别处的回调，不算
  /// 在这里执行；位置参数里的（`then` / 帧后回调）算。
  String? _firesIn(AstNode body) {
    final _CallFinder calls = _CallFinder(this);
    body.accept(calls);
    return calls.found;
  }

  bool _known(Expression? target, String name, AstNode at) {
    if (target == null || target is ThisExpression) {
      return scan._global.contains(name) ||
          scan._openers.contains((owner: library, name: name)) ||
          _inClass(at, name);
    }
    if (target is SimpleIdentifier) {
      // 状态类里的 `widget.onMore`：字段在同名的控件类上。
      if (target.name == 'widget') return _inWidget(at, name);
      final String? type = _typeOf(target.name, at);
      return type != null && scan._openers.contains((owner: type, name: name));
    }
    return false;
  }

  bool _inClass(AstNode at, String name) {
    final String? owner = _ownerOf(at);
    return owner != null && scan._openers.contains((owner: owner, name: name));
  }

  bool _inWidget(AstNode at, String name) {
    final ClassDeclaration? state = at.thisOrAncestorOfType<ClassDeclaration>();
    final String? widget = state == null ? null : _widgetOf(state);
    return widget != null &&
        scan._openers.contains((owner: widget, name: name));
  }

  /// 名为 [name] 的局部量 / 形参 / 字段写明的类型。
  String? _typeOf(String name, AstNode at) {
    for (AstNode? n = at.parent; n != null; n = n.parent) {
      if (n is! FunctionBody && n is! FunctionExpression && n is! ClassBody) {
        continue;
      }
      final _TypeFinder finder = _TypeFinder(name);
      n.accept(finder);
      if (finder.type != null) return finder.type;
    }
    return null;
  }
}

String? _ownerOf(AstNode node) =>
    node.thisOrAncestorOfType<ClassDeclaration>()?.namePart.typeName.lexeme ??
    node.thisOrAncestorOfType<MixinDeclaration>()?.name.lexeme;

/// `class _FooState extends State<Foo>` 的 `Foo`；不是状态类返回 null。
String? _widgetOf(ClassDeclaration node) {
  final List<TypeAnnotation>? args =
      node.extendsClause?.superclass.typeArguments?.arguments;
  if (args == null || args.isEmpty) return null;
  final TypeAnnotation first = args.first;
  return node.extendsClause!.superclass.name.lexeme.endsWith('State') &&
          first is NamedType
      ? first.name.lexeme
      : null;
}

/// 控件写了 `opensMenu:` 且不是字面量 false。
bool _opensMenu(Expression call) {
  final Expression? value = _argument(call, 'opensMenu');
  return value != null && value.toSource() != 'false';
}

/// `opensMenu: opensMenu` / `opensMenu: widget.opensMenu`：接不接由外面的调用处定。
bool _forwardsOpensMenu(Expression call) =>
    _argument(call, 'opensMenu')?.toSource().contains('opensMenu') ?? false;

/// 被调用的类 / 函数名：`Name(...)`、`Name.ctor(...)`、`const Name(...)`。
String? _calleeOf(Expression call) => switch (call) {
  InstanceCreationExpression() => call.constructorName.type.name.lexeme,
  MethodInvocation(realTarget: SimpleIdentifier(:final String name))
      when RegExp('^_*[A-Z]').hasMatch(name) =>
    name,
  MethodInvocation() => call.methodName.name,
  _ => null,
};

Expression? _argument(Expression call, String label) {
  final ArgumentList? args = switch (call) {
    InstanceCreationExpression() => call.argumentList,
    MethodInvocation() => call.argumentList,
    _ => null,
  };
  for (final Argument a in args?.arguments ?? const <Argument>[]) {
    if (a is NamedArgument && a.name.lexeme == label) {
      return a.argumentExpression;
    }
  }
  return null;
}

class _CallFinder extends RecursiveAstVisitor<void> {
  _CallFinder(this.file);

  static const Set<String> _skinBranches = <String>{'apple', 'material'};

  final _FileVisitor file;
  String? found;

  @override
  void visitNamedArgument(NamedArgument node) {
    // `fushiPresentBySkin(apple: () {…}, material: () {…})` 当场就执行其中一个。
    if (node.argumentExpression is FunctionExpression &&
        !_skinBranches.contains(node.name.lexeme)) {
      return;
    }
    super.visitNamedArgument(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String name = node.methodName.name;
    final Expression? receiver = receiverOf(node);
    if (name == 'call' && receiver != null) {
      found ??= file._fires(receiver);
    } else if (file._known(receiver, name, node)) {
      found ??= name;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    found ??= file._fires(node.function);
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final String name = node.constructorName.type.name.lexeme;
    if (kMenuOpeners.contains(name)) found ??= name;
    super.visitInstanceCreationExpression(node);
  }
}

/// 子树里的全部调用。
class _CallCollector extends RecursiveAstVisitor<void> {
  final List<Expression> calls = <Expression>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    calls.add(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    calls.add(node);
    super.visitInstanceCreationExpression(node);
  }
}

class _TypeFinder extends RecursiveAstVisitor<void> {
  _TypeFinder(this.name);

  final String name;
  String? type;

  void _take(TypeAnnotation? annotation) {
    if (annotation is NamedType) type ??= annotation.name.lexeme;
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final AstNode? list = node.parent;
    if (node.name.lexeme == name && list is VariableDeclarationList) {
      _take(list.type);
    }
    super.visitVariableDeclaration(node);
  }
}

/// 名为 [name] 的局部量的初值。
class _InitializerFinder extends RecursiveAstVisitor<void> {
  _InitializerFinder(this.name);

  final String name;
  final List<Expression> values = <Expression>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (node.name.lexeme == name && init != null) values.add(init);
    super.visitVariableDeclaration(node);
  }
}
