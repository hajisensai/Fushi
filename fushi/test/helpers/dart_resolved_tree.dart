/// 解析（resolve）好的一棵 Dart 源码树，外加按**元素身份**的引用索引。
///
/// 给 `dart_source_regex_scan.dart` 用：入口（函数 / 方法 / 构造器 / 存函数值的变量与字段）
/// 的全部引用按 analyzer 元素收集，子类接收者、遮蔽、前缀导入、`show` / `hide` 都由元素决定，
/// 不靠按名字匹配。纯 Dart，不 import flutter_test。
///
/// 按需解析：同步查询（[ResolvedDartTree.unit]、[ResolvedDartTree.referencesTo]）碰到还没解析
/// 的文件时记进 [ResolvedDartTree.pending] 并返回已有的部分；[ResolvedDartTree.settle] 反复
/// 「跑查询 → 解析缺的文件」直到不再缺文件，结果才算完整。对元素 `e` 的引用只可能出现在原文里
/// 含它名字的文件（构造器取类名：`C(…)`、`C.named(…)`、`extends C` 的隐式 `super()`），按名字
/// 粗筛候选文件，再解析确认；名字不出现在引用处的（隐式 `call`）候选取全树。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;

import 'sdk_dart_executable.dart';

/// 引用索引的键：同一个声明的不同视图归一（泛型实参替换后的成员取 [Element.baseElement]，
/// getter / setter 归到它们的变量 / 字段）。
Element canonicalElement(Element e) {
  final Element base = e.baseElement;
  if (base is PropertyAccessorElement) return base.variable.baseElement;
  return base;
}

/// 一棵按需解析的源码树：路径（相对 [root]、`/` 分隔）→ 解析后的编译单元。
class ResolvedDartTree {
  ResolvedDartTree._(this.root, this._collection, this._corpus, this._texts);

  /// [root] 下 [paths]（相对 [root]）组成的树。[overlays] 是不落盘的文件内容（合成语料），
  /// 路径同样相对 [root]，也算树里的文件。同一个包里的树共用一份分析上下文。
  static ResolvedDartTree open({
    required String root,
    required Iterable<String> paths,
    Map<String, String> overlays = const <String, String>{},
  }) {
    final String absRoot = p.normalize(p.absolute(root));
    final String package = _packageRoot(absRoot);
    final (
      OverlayResourceProvider provider,
      AnalysisContextCollection collection,
    ) = _collections.putIfAbsent(package, () {
      final OverlayResourceProvider provider = OverlayResourceProvider(
        PhysicalResourceProvider.INSTANCE,
      );
      return (
        provider,
        AnalysisContextCollection(
          includedPaths: <String>[package],
          resourceProvider: provider,
          // 在 flutter_tester 里分析器会按正在跑的可执行文件（引擎产物）推 SDK，那不是
          // Dart SDK。
          sdkPath: File(sdkDartExecutable()).parent.parent.path,
        ),
      );
    });
    for (final MapEntry<String, String> e in overlays.entries) {
      provider.setOverlay(
        _abs(absRoot, e.key),
        content: e.value,
        modificationStamp: 0,
      );
    }
    return ResolvedDartTree._(
      absRoot,
      collection,
      <String>{...paths, ...overlays.keys},
      <String, String>{...overlays},
    );
  }

  static final Map<String, (OverlayResourceProvider, AnalysisContextCollection)>
  _collections =
      <String, (OverlayResourceProvider, AnalysisContextCollection)>{};

  static String _packageRoot(String dir) {
    for (String d = dir; ; d = p.dirname(d)) {
      if (File(p.join(d, 'pubspec.yaml')).existsSync()) return d;
      if (p.dirname(d) == d) return dir;
    }
  }

  /// [root] 下 [dirs] 目录里的全部 `.dart` 文件（相对 [root]、`/` 分隔）。
  static List<String> dartFilesUnder(String root, Iterable<String> dirs) =>
      <String>[
        for (final String d in dirs)
          if (Directory(p.join(root, d)).existsSync())
            for (final FileSystemEntity e in Directory(
              p.join(root, d),
            ).listSync(recursive: true))
              if (e is File && e.path.endsWith('.dart'))
                p.relative(e.path, from: root).replaceAll(r'\', '/'),
      ];

  static String _abs(String root, String rel) => p.normalize(p.join(root, rel));

  final String root;
  final AnalysisContextCollection _collection;
  final Set<String> _corpus;
  final Map<String, String> _texts;
  final Map<String, CompilationUnit?> _units = <String, CompilationUnit?>{};
  final Map<CompilationUnit, String> _paths = <CompilationUnit, String>{};
  final Map<Element, List<AstNode>> _refs = <Element, List<AstNode>>{};
  final Map<String, List<SimpleIdentifier>> _unresolved =
      <String, List<SimpleIdentifier>>{};
  final Map<String, List<String>> _candidates = <String, List<String>>{};

  /// 查询时缺的（还没解析的）文件。
  final Set<String> pending = <String>{};

  /// 树里的全部路径。
  Iterable<String> get paths => _corpus;

  /// 反复跑 [query]、解析它缺的文件，直到一次跑下来不再缺文件；返回那一次的结果。
  Future<T> settle<T>(T Function() query) async {
    while (true) {
      pending.clear();
      final T result = query();
      if (pending.isEmpty) return result;
      for (final String path in pending.toList()) {
        await _resolve(path);
      }
    }
  }

  Future<void> _resolve(String rel) async {
    if (_units.containsKey(rel)) return;
    final String abs = _abs(root, rel);
    final SomeResolvedUnitResult r = await _collection
        .contextFor(abs)
        .currentSession
        .getResolvedUnit(abs);
    final CompilationUnit? cu = r is ResolvedUnitResult ? r.unit : null;
    _units[rel] = cu;
    if (cu == null) return;
    _paths[cu] = rel;
    cu.accept(_RefCollector(_refs, _unresolved));
  }

  /// 文件原文（粗筛候选用）；读不到为空串。
  String text(String rel) => _texts[rel] ??= () {
    final File f = File(_abs(root, rel));
    return f.existsSync() ? f.readAsStringSync() : '';
  }();

  /// [path] 的解析后编译单元；还没解析的记进 [pending] 返回 null，不在树里的返回 null。
  CompilationUnit? unit(String path) {
    if (_units.containsKey(path)) return _units[path];
    if (_corpus.contains(path)) pending.add(path);
    return null;
  }

  /// [cu] 在树里的路径。
  String? pathOf(CompilationUnit cu) => _paths[cu];

  /// 声明在树里的元素（它的引用全集由 [referencesTo] 给出）。
  bool declares(Element e) => _relOf(e) != null;

  /// 声明 [e] 的文件在树里的路径；不在树里为 null。
  String? pathOfElement(Element e) => _relOf(e);

  String? _relOf(Element e) {
    final String? source = canonicalElement(
      e,
    ).firstFragment.libraryFragment?.source.fullName;
    return source == null ? null : _inTree(source);
  }

  /// 绝对路径 [source] 在树里的相对路径；不在树里为 null。
  String? _inTree(String source) {
    final String rel = p
        .relative(p.normalize(source), from: root)
        .replaceAll(r'\', '/');
    return _corpus.contains(rel) ? rel : null;
  }

  /// 树里对 [e] 的全部引用：标识符（含 `h.f`、`C.m`、`x.m` 里的成员名）、构造调用 /
  /// `super(…)` / `this(…)` / 构造器 tear-off 的 [ConstructorName] 或调用节点、隐式
  /// `super()` 所在的 [ConstructorDeclaration]、隐式 `call` 的 [FunctionExpressionInvocation]。
  /// 候选文件没解析完时返回已有的部分（[pending] 非空，结果作废，见 [settle]）。
  List<AstNode> referencesTo(Element e) {
    final Element c = canonicalElement(e);
    for (final String path in _candidatesFor(c)) {
      if (!_units.containsKey(path)) pending.add(path);
    }
    return _refs[c] ?? const <AstNode>[];
  }

  /// 解析不到元素的成员访问（接收者是 `dynamic` 的 `x.m(…)` / `x.m`）里名字和实例成员 [e]
  /// 相同的：它们可能调到 [e]，却不在 [referencesTo] 里。候选文件同 [referencesTo]（没解析完
  /// 时记进 [pending]）。
  List<SimpleIdentifier> unresolvedMembersNamed(Element e) {
    final Element c = canonicalElement(e);
    for (final String path in _candidatesFor(c)) {
      if (!_units.containsKey(path)) pending.add(path);
    }
    return _unresolved[c.name] ?? const <SimpleIdentifier>[];
  }

  /// 可能引用 [c] 的文件：局部元素（形参、局部变量 / 函数）只在声明它的文件；私有名字只在
  /// 本库（含 `part`）；别的取原文里出现了它名字（构造器取类名）的文件，名字不出现在引用处
  /// 的（隐式 `call`）取全树。
  List<String> _candidatesFor(Element c) {
    final String? rel = _relOf(c);
    if (rel == null) return const <String>[];
    if (c is LocalElement) return <String>[rel];
    final String? name = switch (c) {
      ConstructorElement(:final InterfaceElement enclosingElement) =>
        enclosingElement.name,
      _ => c.name,
    };
    if ((name ?? '').startsWith('_') || (c.name ?? '').startsWith('_')) {
      return <String>[
        for (final LibraryFragment f
            in c.library?.fragments ?? const <LibraryFragment>[])
          ?_inTree(f.source.fullName),
      ];
    }
    if (name == null || name == 'call') return _corpus.toList();
    return _candidates[name] ??= () {
      final RegExp word = RegExp(
        '(?<![A-Za-z0-9_\$])${RegExp.escape(name)}(?![A-Za-z0-9_\$])',
      );
      return <String>[
        for (final String path in _corpus)
          if (text(path).contains(name) && word.hasMatch(text(path))) path,
      ];
    }();
  }
}

class _RefCollector extends RecursiveAstVisitor<void> {
  _RefCollector(this.refs, this.unresolved);

  final Map<Element, List<AstNode>> refs;
  final Map<String, List<SimpleIdentifier>> unresolved;

  void _add(Element? e, AstNode at) {
    if (e == null) return;
    (refs[canonicalElement(e)] ??= <AstNode>[]).add(at);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    // `show` / `hide` 里的名字、文档注释里的 `[f]`、具名构造器名（由 [ConstructorName]
    // 收）不是使用。
    if (parent is! Combinator &&
        parent is! ConstructorName &&
        node.thisOrAncestorOfType<Comment>() == null) {
      _add(node.element, node);
    }
    final bool member = switch (parent) {
      MethodInvocation(:final SimpleIdentifier methodName) => identical(
        methodName,
        node,
      ),
      PropertyAccess(:final SimpleIdentifier propertyName) => identical(
        propertyName,
        node,
      ),
      PrefixedIdentifier(:final SimpleIdentifier identifier) => identical(
        identifier,
        node,
      ),
      _ => false,
    };
    if (member && node.element == null) {
      (unresolved[node.name] ??= <SimpleIdentifier>[]).add(node);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitConstructorName(ConstructorName node) {
    _add(node.element, node);
    super.visitConstructorName(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    _add(node.element, node);
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    _add(node.element, node);
    super.visitRedirectingConstructorInvocation(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    // 生成式构造器把 `super.x` 形参转给超类构造器；没写 `super(…)` / `this(…)` 的还隐式
    // 调用超类的无名构造器。两种都按「转发」记一处引用（实参不在调用点上）。
    final bool explicit = node.initializers.any(
      (ConstructorInitializer i) =>
          i is SuperConstructorInvocation ||
          i is RedirectingConstructorInvocation,
    );
    if (node.factoryKeyword == null &&
        node.redirectedConstructor == null &&
        (!explicit ||
            node.parameters.parameters.any(
              (FormalParameter p) => p is SuperFormalParameter,
            ))) {
      _add(node.declaredFragment?.element.superConstructor, node);
    }
    super.visitConstructorDeclaration(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    // `obj(x)` 隐式调用 `call` 方法。
    if (node.element case final MethodElement m when m.name == 'call') {
      _add(m, node);
    }
    super.visitFunctionExpressionInvocation(node);
  }
}
