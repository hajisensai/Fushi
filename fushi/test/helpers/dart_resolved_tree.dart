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
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

import 'analysis_collections.dart';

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
    for (final MapEntry<String, String> e in overlays.entries) {
      analysisResourceProvider.setOverlay(
        _abs(absRoot, e.key),
        content: e.value,
        modificationStamp: 0,
      );
    }
    return ResolvedDartTree._(
      absRoot,
      analysisCollectionFor(packageRootOf(absRoot)),
      <String>{...paths, ...overlays.keys},
      <String, String>{...overlays},
    );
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

  /// 查询时缺的（还没解析的）文件。
  final Set<String> pending = <String>{};

  /// 树里的全部路径。
  Iterable<String> get paths => _corpus;

  /// 已经解析了的文件数（量成本用）。
  int get resolvedCount => _units.length;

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
    _types[rel] = <InterfaceElement>[
      for (final CompilationUnitMember d in cu.declarations)
        if (switch (d) {
              ClassDeclaration() => d.declaredFragment?.element,
              MixinDeclaration() => d.declaredFragment?.element,
              EnumDeclaration() => d.declaredFragment?.element,
              ClassTypeAlias() => d.declaredFragment?.element,
              _ => null,
            }
            case final InterfaceElement x)
          x,
    ];
  }

  final Map<String, List<InterfaceElement>> _types =
      <String, List<InterfaceElement>>{};

  /// 树里以 [c] 为超类型的类 / mixin / enum（含 [c] 自己；子类型只能声明在能看到 [c] 的文件
  /// 里，候选同 [referencesTo]，没解析完时记进 [pending]）。
  List<InterfaceElement> subtypesOf(InterfaceElement c) {
    final Element self = canonicalElement(c);
    final List<String> files = _candidatesFor(self);
    for (final String path in files) {
      if (!_units.containsKey(path)) pending.add(path);
    }
    return <InterfaceElement>[
      for (final String path in files)
        for (final InterfaceElement x
            in _types[path] ?? const <InterfaceElement>[])
          if (canonicalElement(x) == self ||
              x.allSupertypes.any(
                (InterfaceType t) => canonicalElement(t.element) == self,
              ))
            x,
    ];
  }

  /// 声明 [e] 的库（或经 import / export 传递导入它的文件）是某条条件 import / export
  /// （`import 'a.dart' if (dart.library.io) 'b.dart'`）的分支之一：分析器选的分支与 VM 实际
  /// 加载的可能不同，解析到别的分支上的引用其实可能调到 [e]，[referencesTo] 收不全。
  bool conditionallyReached(Element e) {
    final String? rel = _relOf(e);
    if (rel == null) return false;
    final Set<String> library = <String>{
      rel,
      for (final LibraryFragment f
          in e.library?.fragments ?? const <LibraryFragment>[])
        ?_inTree(f.source.fullName),
    };
    return <String>{
      ...library,
      for (final String l in library) ..._importersOf(l),
    }.any(_conditionalTargets.contains);
  }

  /// 条件 import / export 的各个分支（含默认 URI）指向的树里文件。
  late final Set<String> _conditionalTargets = <String>{
    for (final String path in _corpus) ..._directives(path).conditional,
  };

  /// 文件原文（粗筛候选用）；读不到为空串。
  String text(String rel) => _texts[rel] ??= () {
    final File f = File(_abs(root, rel));
    return f.existsSync() ? f.readAsStringSync() : '';
  }();

  /// [rel] 的未解析语法树（`parseString`）；原文为空（读不到）为 null。整棵树共用一份：
  /// 数据流逐个被扫文件建程序时载入的 helper 大多相同，不每个文件、每遍 [settle] 重解析，
  /// 节点上记住的遍历结果也跨文件复用。语法树建好后不再变。
  CompilationUnit? parsed(String rel) {
    if (_parsed.containsKey(rel)) return _parsed[rel];
    final String source = text(rel);
    return _parsed[rel] = source.isEmpty
        ? null
        : parseString(content: source, throwIfDiagnostics: false).unit;
  }

  final Map<String, CompilationUnit?> _parsed = <String, CompilationUnit?>{};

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

  /// 接收者是 `dynamic`（或解析失败）的成员访问（`x.m(…)` / `x.m`）里名字和实例成员 [e]
  /// 相同的：它们可能调到 [e]，却不在 [referencesTo] 里。候选文件同 [referencesTo]（没解析完
  /// 时记进 [pending]）。
  List<SimpleIdentifier> unresolvedMembersNamed(Element e) {
    final Element c = canonicalElement(e);
    for (final String path in _candidatesFor(c, dynamic: true)) {
      if (!_units.containsKey(path)) pending.add(path);
    }
    return _unresolved[c.name] ?? const <SimpleIdentifier>[];
  }

  /// 可能引用 [c] 的文件。局部元素（形参、局部变量 / 函数）只在声明它的文件；别的，解析到
  /// [c] 的引用要在能看到它的静态类型的地方，即它所在的库（含 `part`）与经 import / export
  /// 传递导入了这个库的文件（[_importersOf]）；`dynamic` 接收者（[dynamic]）不靠静态类型，
  /// 值还可能被传进这些文件 import 的文件，再加上它们传递 import 的文件（[_importsOf]）。
  /// 都再按原文里出现了它的名字（构造器取类名）粗筛；名字不出现在引用处的（隐式 `call`）
  /// 不筛。
  ///
  /// `dynamic` 候选的前提：实例只经树里的 import 链从能看到它的类型的文件传到 `dynamic`
  /// 访问处。经树外代码中转（存进 SDK 集合 / `package:` 的注册表，再由与它没有 import 关系
  /// 的文件取出来按 `dynamic` 调）的不在候选里，是已知边界（审查探针 N13d），不是覆盖面。
  List<String> _candidatesFor(Element c, {bool dynamic = false}) =>
      _candidateCache[(c, dynamic)] ??= _computeCandidates(c, dynamic);

  final Map<(Element, bool), List<String>> _candidateCache =
      <(Element, bool), List<String>>{};

  List<String> _computeCandidates(Element c, bool dynamic) {
    final String? rel = _relOf(c);
    if (rel == null) return const <String>[];
    if (c is LocalElement) return <String>[rel];
    final String? name = switch (c) {
      ConstructorElement(:final InterfaceElement enclosingElement) =>
        enclosingElement.name,
      _ => c.name,
    };
    final Set<String> library = <String>{
      rel,
      for (final LibraryFragment f
          in c.library?.fragments ?? const <LibraryFragment>[])
        ?_inTree(f.source.fullName),
    };
    final Set<String> reach = <String>{
      ...library,
      for (final String l in library) ..._importersOf(l),
    };
    if (dynamic) {
      reach.addAll(<String>{
        for (final String r in reach.toList()) ..._importsOf(r),
      });
    }
    if (name == null || name == 'call') return reach.toList();
    if (name.isEmpty || !name.codeUnits.every(_wordChar)) {
      return const <String>[];
    }
    return <String>[
      for (final String path in reach)
        if (_mentions(text(path), name)) path,
    ];
  }

  // 原判据按 [A-Za-z0-9_$]+ 切原文。只在可达文件上查找，保留
  // 注释和字符串里的候选；引用是否成立仍由 analyzer 确认。
  static bool _wordChar(int c) =>
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c == 95 ||
      c == 36;

  static bool _mentions(String source, String name) {
    int start = 0;
    while (true) {
      final int at = source.indexOf(name, start);
      if (at < 0) return false;
      final int end = at + name.length;
      if ((at == 0 || !_wordChar(source.codeUnitAt(at - 1))) &&
          (end == source.length || !_wordChar(source.codeUnitAt(end)))) {
        return true;
      }
      start = end;
    }
  }

  /// Only read a prefix if the analyzer proves it ends with a complete
  /// directive and no later directive keyword can exist. The substring
  /// search is only a bound, never the source of import edges. Comments,
  /// embedded semicolons and incomplete input may force the full parse.
  Iterable<Directive> _readDirectives(String rel) {
    final CompilationUnit? known = _parsed[rel];
    if (known != null) return known.directives;
    final String source = text(rel);
    int last = -1;
    for (final String word in const <String>[
      'import',
      'export',
      'part',
      'library',
    ]) {
      final int at = source.lastIndexOf(word);
      if (at > last) last = at;
    }
    if (last < 0) return const <Directive>[];
    final int end = source.indexOf(';', last) + 1;
    if (end > 0 && end < source.length) {
      final ParseStringResult header = parseString(
        content: source.substring(0, end),
        throwIfDiagnostics: false,
      );
      if (header.errors.isEmpty &&
          header.unit.declarations.isEmpty &&
          header.unit.directives.isNotEmpty &&
          header.unit.directives.last.end == end) {
        return header.unit.directives;
      }
    }
    return parseString(
      content: source,
      throwIfDiagnostics: false,
    ).unit.directives;
  }

  /// [rel] 的 import / export / part / part of 指向的树里的文件（只认相对 URI：树外是
  /// `package:` / `dart:`，树里的文件只经相对路径互相引用）。条件 import / export 的每个
  /// 分支都算一条边（VM 加载哪个分支由运行环境决定）。
  Set<String> _directTargets(String rel) => _directives(rel).all;

  ({Set<String> all, Set<String> conditional}) _directives(String rel) =>
      _parsedDirectives[rel] ??= () {
        final Set<String> all = <String>{};
        final Set<String> conditional = <String>{};
        for (final Directive d in _readDirectives(rel)) {
          final List<Configuration> configs = d is NamespaceDirective
              ? d.configurations
              : const <Configuration>[];
          for (final String? uri in <String?>[
            switch (d) {
              UriBasedDirective(:final StringLiteral uri) => uri.stringValue,
              PartOfDirective(:final StringLiteral? uri) => uri?.stringValue,
              _ => null,
            },
            for (final Configuration c in configs) c.uri.stringValue,
          ]) {
            if (uri == null || uri.contains(':')) continue;
            final String target = _join(rel, uri);
            if (!_corpus.contains(target)) continue;
            all.add(target);
            if (configs.isNotEmpty) conditional.add(target);
          }
        }
        return (all: all, conditional: conditional);
      }();

  final Map<String, ({Set<String> all, Set<String> conditional})>
  _parsedDirectives = <String, ({Set<String> all, Set<String> conditional})>{};

  final Map<String, Set<String>> _importers = <String, Set<String>>{};
  final Map<String, Set<String>> _imports = <String, Set<String>>{};

  static String _join(String from, String uri) =>
      p.url.normalize(p.url.join(p.url.dirname(from), uri));

  /// 经 import / export / part 传递指向 [rel] 的文件（原文里含 [rel] 的文件名的才解析
  /// 指令确认）。
  Set<String> _importersOf(String rel) => _importers[rel] ??= () {
    final Set<String> out = <String>{};
    final List<String> todo = <String>[rel];
    while (todo.isNotEmpty) {
      for (final String path
          in _directImporters[todo.removeLast()] ?? const <String>{}) {
        if (path != rel && out.add(path)) todo.add(path);
      }
    }
    return out;
  }();

  /// 文件 → 直接 import / export / part 它的树里文件（[_directTargets] 的反向边，全树只建
  /// 一遍）。
  late final Map<String, Set<String>> _directImporters = () {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final String path in _corpus) {
      for (final String target in _directTargets(path)) {
        (out[target] ??= <String>{}).add(path);
      }
    }
    return out;
  }();

  /// [rel] 经 import / export / part 传递指向的树里的文件。
  Set<String> _importsOf(String rel) => _imports[rel] ??= () {
    final Set<String> out = <String>{};
    final List<String> todo = <String>[rel];
    while (todo.isNotEmpty) {
      for (final String t in _directTargets(todo.removeLast())) {
        if (out.add(t)) todo.add(t);
      }
    }
    return out;
  }();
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
    // 接收者静态类型是 `dynamic`（或解析失败）的成员访问：按名字动态分派，解析不到元素。
    // 记录字段（`r.key`）等解析不出元素、但接收者类型确定的不算。
    final Expression? receiver = switch (parent) {
      MethodInvocation(:final SimpleIdentifier methodName)
          when identical(methodName, node) =>
        parent.realTarget,
      PropertyAccess(:final SimpleIdentifier propertyName)
          when identical(propertyName, node) =>
        parent.realTarget,
      PrefixedIdentifier(:final SimpleIdentifier identifier)
          when identical(identifier, node) =>
        parent.prefix,
      _ => null,
    };
    final DartType? type = receiver?.staticType;
    if (node.element == null && (type is DynamicType || type is InvalidType)) {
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
