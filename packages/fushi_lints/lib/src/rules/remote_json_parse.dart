import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/type_system.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/remote_json_parse.dart';
import '../ratchet.dart';

/// 远端 JSON 只在形状边界里取值。
///
/// 远端回来的 JSON（互联 host 应答、云盘 / WebDAV 上别的设备写的资产）是不可信输入；
/// 在形状边界外对它下标 + `as`，字段类型一不符就以 `TypeError`（`Error`）冲出整轮同步
/// ——错误边界把 `Error` 当程序 bug 原样抛，不会按「这一条 / 这个维度失败」处理。形状
/// 边界只有 `parseRemoteJson`（`packages/fushi_engine/lib/sync/remote_json.dart`），
/// 它把解析回调里的 `TypeError` / `NoSuchMethodError` 定型成 `FormatException`。
///
/// **不变式**：远端 JSON 文档只在形状边界的解析回调里被读；回调交出的值在边界外再
/// 怎么用都不会对文档取值——它不含原始 JSON，也不把取值推迟到边界之外执行。
///
/// 按已解析元素、静态类型与回调内的局部数据流判两件事：
///
/// - `raw_escape`：远端 JSON **原语**的结果只能直接交给 `parseRemoteJson` 的文档实参
///   （中间只许 `await` / 括号），或出现在原语自己的实现（覆写同名原语的方法、原语函数
///   本身）与取值入口的实现里；拆下来的原语同样算。原语 = `SyncAssetStore.getJsonAsset`
///   （及各后端覆写）、`SyncBackendFileTrioMixin.readJsonById`（及覆写），以及互联 host
///   后端库里 `dart:convert` 的 JSON 解码（`jsonDecode` / `JsonCodec.decode` /
///   `JsonDecoder.convert`）与 `_decodeRemoteJson`。消费方读 JSON 资产走
///   `SyncAssetJson.readJsonAsset`。
/// - `raw_result`：取值入口（`parseRemoteJson`、`readJsonAsset`、互联后端的
///   `_readRemoteJson` / `_tryReadRemoteJson` / `_HostReply.decode*`）交出的值违反上面
///   的不变式。两条判据：
///   - 推断出的结果类型在**结构上**（穿过记录字段、集合元素 / 值、`FutureOr`）含原始
///     JSON（`Object` / `dynamic`）或惰性值（函数类型、`Future` / `Stream`、不是
///     `List` / `Set` 的 `Iterable`——`map` / `where` / `whereType` 这类惰性视图）。
///     恒等回调 `(json) => json`、`(j) => list.map(...)`、`(j) => () => ...` 都红。
///   - 按数据流（[_LazyFlow]）：解析回调、以及从它经调用 / 构造 / 拆下来可达的本库
///     可执行声明（函数、方法、构造函数——含 factory、初始化列表、重定向）合起来是
///     「区域」；区域里产生的每个惰性值——收窄的 `dart:core` 活视图（`cast` /
///     `castFrom`：静态类型是急切的 `List<int>`，取值时的 `as` 却在之后）、静态类型含
///     惰性类型的表达式、返回惰性值的本库函数的调用——只许当场消费，不许流出区域：被
///     存进字段（构造的字段形参、初始化列表、赋值）、交给看不到体的函数 / 构造、被
///     嵌套闭包返回 / 捕获后随闭包流出、经本库 helper 返回再塞进结果，都红。要急切拷贝
///     （`List.of` / `Map.of` / 展开）或当场迭代。
///   取值入口自身转发时的类型形参不算。
///
/// 边界：别的库里声明的函数 / 构造看不到体——惰性值交给它们一律按流出算（保守）。
/// 经字节下载再自行解码的读法（`getAsset` 落盘后 `jsonDecode`）不在原语判据内，
/// `jsonDecode` 本身不知道数据从哪来（这类读法须自己用 `is` 逐字段校验）。
class RemoteJsonParseRule extends RatchetedRule {
  RemoteJsonParseRule()
    : super(RemoteJsonParse.ledger, description: '远端 JSON 只在形状边界里取值');

  static const String ruleName = RemoteJsonParse.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Remote JSON leaves the shape boundary ({0}): {1}',
    correctionMessage:
        'Hand the raw document straight to parseRemoteJson (asset stores: '
        'readJsonAsset) and parse it into a typed value inside the callback.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/remote_json_parse.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String? repoPath = repoRelativePath(context);
    final LibraryElement? library = context.libraryElement;
    final _Collector collector = _Collector(
      library,
      <CompilationUnit>[
        for (final RuleContextUnit u in context.allUnits) u.unit,
      ],
      appPackage:
          repoPath != null &&
              repoPath.startsWith(RemoteJsonParse.appPackageDir) &&
              library != null &&
              library.uri.isScheme('package')
          ? library.uri.pathSegments.first
          : null,
    );
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.library, this._units, {required this.appPackage});

  final LibraryElement? library;

  /// 本库全部编译单元（解析回调是本库声明的函数时，到这里找它的函数体）。
  final List<CompilationUnit> _units;

  late final Map<Element, AstNode> _declarations = _Declarations.of(_units);

  /// 当前文件在应用包里时是应用包的包名，否则 null（应用包专属的原语 / 取值入口
  /// 只在应用包里比对）。
  final String? appPackage;

  final List<RuleSite> sites = <RuleSite>[];

  /// [lib] 是不是应用包里包内路径为 [inPackage] 的库。
  bool _isAppLibrary(LibraryElement? lib, String inPackage) {
    final String? package = appPackage;
    if (package == null || lib == null || !lib.uri.isScheme('package')) {
      return false;
    }
    final List<String> segments = lib.uri.pathSegments;
    return segments.first == package && segments.skip(1).join('/') == inPackage;
  }

  bool get _inInterconnect =>
      _isAppLibrary(library, RemoteJsonParse.interconnectLibrary);

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    final Element? element = node.methodName.element;
    if (element is! ExecutableElement) return;
    if (_isFunnel(element)) {
      _checkFunnelResult(node, element);
      return;
    }
    if (_isRaw(element)) _checkRawUse(node, element);
  }

  void _checkFunnelResult(MethodInvocation node, ExecutableElement funnel) {
    for (final DartType t in node.typeArgumentTypes ?? const <DartType>[]) {
      final String? why = _rawOrLazy(t);
      if (why != null) {
        sites.add(
          RuleSite(
            node,
            RemoteJsonParse.rawResult,
            '${funnel.name} returns $why ($t); parse into an eager, typed '
            'value inside the callback.',
          ),
        );
        return;
      }
    }
    final TypeSystem? typeSystem = library?.typeSystem;
    if (typeSystem == null) return;
    for (final Argument a in node.argumentList.arguments) {
      final Expression callback = a.argumentExpression;
      if (callback.staticType is! FunctionType) continue;
      for (final AstNode root in _callbackScopes(callback, <Object>{})) {
        final String? why = _LazyFlow(
          _declarations,
          typeSystem,
          _isFunnel,
        ).escapeFrom(root);
        if (why != null) {
          sites.add(
            RuleSite(
              node,
              RemoteJsonParse.rawResult,
              '${funnel.name}: $why; consume it inside the callback (copy '
              'eagerly with List.of / Map.of, or iterate it there).',
            ),
          );
          return;
        }
      }
    }
  }

  /// [callback] 的可执行作用域（见 [_Declarations]）：闭包、局部变量里的闭包（全部
  /// 来源）、本库声明的函数 / 方法 / 构造函数拆下来。
  List<AstNode> _callbackScopes(Expression callback, Set<Object> seen) {
    Expression e = callback;
    while (true) {
      if (e is ParenthesizedExpression) {
        e = e.expression;
      } else if (e is AsExpression) {
        e = e.expression;
      } else {
        break;
      }
    }
    if (e is FunctionExpression) return <AstNode>[e.body];
    final Element? element = switch (e) {
      Identifier() => e.element,
      PropertyAccess(:final SimpleIdentifier propertyName) =>
        propertyName.element,
      ConstructorReference(:final ConstructorName constructorName) =>
        constructorName.element,
      _ => null,
    };
    if (element == null || !seen.add(element)) return const <AstNode>[];
    final Element base = element.baseElement;
    final AstNode? declared = _declarations[base];
    if (declared != null) return <AstNode>[declared];
    if (base is! LocalVariableElement) return const <AstNode>[];
    final AstNode? scope = _LazyFlow._scopeOf(e);
    if (scope == null) return const <AstNode>[];
    final _Sources sources = _Sources(base);
    scope.accept(sources);
    return <AstNode>[
      for (final Expression source in sources.found)
        ..._callbackScopes(source, seen),
    ];
  }

  /// 拆下来的原语（`final read = store.getJsonAsset;`）同样把文档带出边界。
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    super.visitSimpleIdentifier(node);
    final AstNode? parent = node.parent;
    if (parent is MethodInvocation && identical(parent.methodName, node)) {
      return;
    }
    // 文档注释里的 `[getJsonAsset]` 引用不是使用。
    if (node.thisOrAncestorOfType<CommentReference>() != null) return;
    final Element? element = node.element;
    if (element is ExecutableElement && _isRaw(element)) {
      _checkRawUse(node, element);
    }
  }

  void _checkRawUse(Expression node, ExecutableElement element) {
    if (node is MethodInvocation && _handedToParse(node)) return;
    final ExecutableElement? enclosing = _enclosingExecutable(node);
    if (enclosing != null && (_isRaw(enclosing) || _isFunnel(enclosing))) {
      return;
    }
    sites.add(
      RuleSite(
        node,
        RemoteJsonParse.rawEscape,
        'the raw document from ${element.name} is used outside '
        '${RemoteJsonParse.parseFunction}.',
      ),
    );
  }

  /// [node] 的值（只隔着 `await` / 括号）是不是 `parseRemoteJson` 的文档实参。
  static bool _handedToParse(Expression node) {
    AstNode child = node;
    AstNode? parent = node.parent;
    while (parent is AwaitExpression || parent is ParenthesizedExpression) {
      child = parent!;
      parent = parent.parent;
    }
    if (parent is! ArgumentList) return false;
    final AstNode? invocation = parent.parent;
    if (invocation is! MethodInvocation) return false;
    final Element? callee = invocation.methodName.element;
    if (callee is! TopLevelFunctionElement || !_isParseFunction(callee)) {
      return false;
    }
    final List<Expression> positional = <Expression>[
      for (final Argument a in parent.arguments)
        if (a is Expression) a,
    ];
    return positional.length > 1 && identical(positional[1], child);
  }

  static ExecutableElement? _enclosingExecutable(AstNode node) {
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      switch (n) {
        case MethodDeclaration():
          return n.declaredFragment?.element;
        case FunctionDeclaration(:final AstNode? parent)
            when parent is CompilationUnit:
          return n.declaredFragment?.element;
        default:
          break;
      }
    }
    return null;
  }

  static bool _isParseFunction(ExecutableElement e) =>
      e is TopLevelFunctionElement &&
      e.name == RemoteJsonParse.parseFunction &&
      e.library.uri.toString() == RemoteJsonParse.remoteJsonLibrary;

  /// 取值入口：形状边界本身与包着它的几个读 JSON 入口。
  bool _isFunnel(ExecutableElement e) {
    if (_isParseFunction(e)) return true;
    final String uri = e.library.uri.toString();
    final Element? container = e.enclosingElement;
    if (uri == RemoteJsonParse.assetStoreLibrary) {
      return container is ExtensionElement &&
          container.name == RemoteJsonParse.assetJsonExtension &&
          e.name == RemoteJsonParse.assetJsonFunnel;
    }
    if (_isAppLibrary(e.library, RemoteJsonParse.interconnectLibrary)) {
      if (e is TopLevelFunctionElement) {
        return RemoteJsonParse.interconnectFunnelFunctions.contains(e.name);
      }
      return container is ClassElement &&
          container.name == RemoteJsonParse.interconnectReplyClass &&
          RemoteJsonParse.interconnectReplyFunnels.contains(e.name);
    }
    return false;
  }

  /// 远端 JSON 原语（含各后端覆写）。
  bool _isRaw(ExecutableElement e) {
    final Element? container = e.enclosingElement;
    if (e is MethodElement && container is InterfaceElement) {
      if (e.name == RemoteJsonParse.assetStoreRaw &&
          _isOrExtends(
            container,
            RemoteJsonParse.assetStoreLibrary,
            RemoteJsonParse.assetStoreClass,
          )) {
        return true;
      }
      if (e.name == RemoteJsonParse.fileTrioRaw &&
          _isOrExtendsWhere(
            container,
            (InterfaceElement t) =>
                t.name == RemoteJsonParse.fileTrioMixin &&
                _isAppLibrary(t.library, RemoteJsonParse.fileTrioLibrary),
          )) {
        return true;
      }
    }
    final String uri = e.library.uri.toString();
    if (_isAppLibrary(e.library, RemoteJsonParse.interconnectLibrary) &&
        e is TopLevelFunctionElement &&
        e.name == RemoteJsonParse.interconnectRawFunction) {
      return true;
    }
    // 互联 host 后端库里，dart:convert 的 JSON 解码就是读 host 应答的原语。
    if (_inInterconnect && uri == 'dart:convert') {
      if (e is TopLevelFunctionElement && e.name == 'jsonDecode') return true;
      if (e is MethodElement &&
          container is InterfaceElement &&
          ((container.name == 'JsonCodec' && e.name == 'decode') ||
              (container.name == 'JsonDecoder' && e.name == 'convert'))) {
        return true;
      }
    }
    return false;
  }

  static bool _isOrExtends(InterfaceElement type, String uri, String name) =>
      _isOrExtendsWhere(
        type,
        (InterfaceElement t) =>
            t.name == name && t.library.uri.toString() == uri,
      );

  static bool _isOrExtendsWhere(
    InterfaceElement type,
    bool Function(InterfaceElement) hit,
  ) => hit(type) || type.allSupertypes.any((InterfaceType s) => hit(s.element));

  /// [t] 在结构上（穿过记录字段、集合元素 / 值、`FutureOr`）含原始 JSON（[raw] 为
  /// false 时不看）或惰性值时，返回是哪一种；否则 null。类型形参（取值入口转发）不算。
  /// 名义类（模型类）的字段不在类型里，由判据二按数据流追。
  static String? _rawOrLazy(DartType t, {bool raw = true}) {
    if (t is DynamicType) return raw ? 'raw JSON' : null;
    if (t is TypeParameterType) return null;
    if (t.isDartCoreObject || t.isDartCoreNull) return raw ? 'raw JSON' : null;
    if (t is FunctionType) return 'a deferred function';
    if (t is RecordType) {
      return _firstRawOrLazy(<DartType>[
        for (final RecordTypePositionalField f in t.positionalFields) f.type,
        for (final RecordTypeNamedField f in t.namedFields) f.type,
      ], raw);
    }
    if (t is! InterfaceType) return null;
    if (t.isDartCoreFunction) return 'a deferred function';
    if (t.isDartAsyncFutureOr) return _firstRawOrLazy(t.typeArguments, raw);
    if (_supertypeWhere(
          t,
          (InterfaceType s) => s.isDartAsyncFuture || s.isDartAsyncStream,
        ) !=
        null) {
      return 'a deferred async value';
    }
    final InterfaceType? collection = _supertypeWhere(
      t,
      (InterfaceType s) =>
          s.isDartCoreList || s.isDartCoreSet || s.isDartCoreMap,
    );
    if (collection != null) {
      return _firstRawOrLazy(collection.typeArguments, raw);
    }
    if (_supertypeWhere(
          t,
          (InterfaceType s) =>
              s.isDartCoreIterable ||
              (s.element.name == 'Iterator' && s.element.library.isDartCore),
        ) !=
        null) {
      return 'a lazy iterable';
    }
    return null;
  }

  static String? _firstRawOrLazy(List<DartType> types, bool raw) {
    for (final DartType t in types) {
      final String? why = _rawOrLazy(t, raw: raw);
      if (why != null) return why;
    }
    return null;
  }

  static InterfaceType? _supertypeWhere(
    InterfaceType t,
    bool Function(InterfaceType) test,
  ) {
    if (test(t)) return t;
    for (final InterfaceType s in t.allSupertypes) {
      if (test(s)) return s;
    }
    return null;
  }
}

/// 本库里声明的可执行声明元素 → 它的**可执行作用域**：函数 / 方法（含局部函数）是
/// 函数体；构造函数是整个 [ConstructorDeclaration]（形参在初始化列表、
/// `super` / `this` 实参与体里都能读，重定向 factory 的目标也挂在它上面）。
abstract final class _Declarations {
  static Map<Element, AstNode> of(List<CompilationUnit> units) {
    final _DeclarationVisitor v = _DeclarationVisitor();
    for (final CompilationUnit u in units) {
      u.accept(v);
    }
    return v.scopes;
  }
}

class _DeclarationVisitor extends RecursiveAstVisitor<void> {
  final Map<Element, AstNode> scopes = <Element, AstNode>{};

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? e = node.declaredFragment?.element;
    if (e != null) scopes[e] = node.functionExpression.body;
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? e = node.declaredFragment?.element;
    if (e != null) scopes[e] = node.body;
    super.visitMethodDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final Element? e = node.declaredFragment?.element;
    if (e != null) scopes[e] = node;
    super.visitConstructorDeclaration(node);
  }
}

/// 沿数据流追的东西：惰性值的类型 [lazy]，以及当前表达式是它本身（`carried` 为
/// false）还是装着它的值（集合 / 记录字面量、被留住的 `dart:core` 结果）。
typedef _Flow = ({DartType? lazy, bool carried});

/// 声明签名里的类型怎样引用类型形参（见 [_LazyFlow._coreArgument]）。
enum _Link { none, contents, itself }

/// 解析回调里的惰性值逃逸分析（`raw_result` 判据二）。
///
/// **惰性值**：之后再用时才去读它背后的数据的值——
/// - `dart:core` 的活视图：`cast` / `castFrom` 的结果，只要有一个目标类型实参比 JSON
///   在那个位置能给出的类型窄（Map 键位 `String`、其余位置 `Object?`；`cast<String,
///   Object?>()` 取值时不会失败，不算）；活视图上的 `cast` / `asMap` 仍是它的视图；
/// - 静态类型在结构上含惰性类型的表达式（函数、`Future` / `Stream`、`Iterator`、不是
///   `List` / `Set` 的 `Iterable`）；
/// - 返回惰性值的本库函数的调用。
///
/// **不变式**：区域（解析回调，以及从它经调用 / 构造 / 拆下来可达的本库可执行声明——
/// 函数、方法、构造函数的初始化列表与体）里产生的每个惰性值，沿数据流只被当场消费，
/// 不流出区域。当场消费 = 作为接收者取成员 / 下标、被调用、被 `await`、`for-in` 迭代、
/// 展开、字符串插值、比较 / 判型 / 条件；或交给 `dart:core` 的调用、且按该成员的
/// **声明签名**不被结果或接收者留住（见 [_coreArgument]：`List.of(view)` 消费、
/// `MapEntry(k, view)` / `list.add(view)` 留住，与类型实参是不是 `Object?` 无关）；或交给
/// 取值入口（它自己的回调另判）。经局部变量、本库函数 / 构造的形参（含重定向 factory、
/// `super.x` 形参）、条件 / 括号 / `as` / `!` / `??`、记录 / 集合字面量、被留住的
/// `dart:core` 结果继续沿数据流追；本库函数返回它，调用处就是惰性值。其余去向（解析
/// 回调 / 嵌套闭包 / 构造的返回值、`yield`、字段（字段形参、初始化列表、赋值）/ 顶层
/// 变量、看不到体的函数 / 构造、`dart:core` 以外的调用……）都算流出。
final class _LazyFlow {
  _LazyFlow(this._declarations, this._typeSystem, this._isFunnel);

  /// 见 [_Declarations]。
  final Map<Element, AstNode> _declarations;
  final TypeSystem _typeSystem;
  final bool Function(ExecutableElement) _isFunnel;

  /// 返回惰性值的本库函数 → 返回的是什么（不动点迭代里只增不减）。
  final Map<Element, _Flow> _returnsLazy = <Element, _Flow>{};

  /// 解析回调的可执行作用域（闭包体，或拆下来的本库声明的作用域）。
  late AstNode _root;
  final Set<AstNode> _visited = <AstNode>{};

  bool isFunnelCall(MethodInvocation node) {
    final Element? callee = node.methodName.element;
    return callee is ExecutableElement && _isFunnel(callee);
  }

  /// 以 [root] 为解析回调的可执行作用域：有惰性值流出时返回描述，否则 null。
  String? escapeFrom(AstNode root) {
    _root = root;
    final List<AstNode> region = _region(root);
    while (true) {
      final int before = _returnsLazy.length;
      _visited.clear();
      for (final AstNode scope in region) {
        final _Producers producers = _Producers(this);
        scope.accept(producers);
        for (final (Expression node, String what, _Flow f) in producers.found) {
          final String? why = _follow(node, f);
          if (why != null) return '$what $why';
        }
      }
      if (_returnsLazy.length == before) return null;
    }
  }

  /// 区域：[root] 与从它经调用 / 构造 / 拆下来可达的本库可执行作用域（传递闭包）。
  List<AstNode> _region(AstNode root) {
    final List<AstNode> region = <AstNode>[root];
    final Set<AstNode> seen = <AstNode>{root};
    for (int i = 0; i < region.length; i++) {
      final _References refs = _References(_declarations, this);
      region[i].accept(refs);
      for (final AstNode scope in refs.scopes) {
        if (seen.add(scope)) region.add(scope);
      }
    }
    return region;
  }

  /// [node] 若是惰性值，返回它是什么与从它出发的流；否则 null。
  (String, _Flow)? producedBy(Expression node) {
    final _Flow self = (lazy: node.staticType, carried: false);
    if (node is MethodInvocation && _isNarrowingView(node)) {
      return ('a narrowing cast view (${node.staticType})', self);
    }
    final Element? callee = switch (node) {
      MethodInvocation(:final SimpleIdentifier methodName) =>
        methodName.element,
      FunctionExpressionInvocation() => node.element,
      PrefixedIdentifier(:final SimpleIdentifier identifier) =>
        identifier.element,
      PropertyAccess(:final SimpleIdentifier propertyName) =>
        propertyName.element,
      SimpleIdentifier() => node.element,
      _ => null,
    };
    final _Flow? returned = callee == null
        ? null
        : _returnsLazy[callee.baseElement];
    if (callee != null && returned != null) {
      final bool isCall =
          node is MethodInvocation || node is FunctionExpressionInvocation;
      if (isCall || callee is GetterElement) {
        return ('a lazy value returned by ${callee.name}', returned);
      }
    }
    final DartType? type = node.staticType;
    if (type != null && _lazyType(type) != null) {
      return ('a lazy value ($type)', self);
    }
    return null;
  }

  /// `dart:core` 的 `cast` / `castFrom`，且目标类型实参比 JSON 在该位置能给出的类型窄。
  bool _isNarrowingView(MethodInvocation node) {
    if (!_isCoreView(node.methodName.element, viewsOnly: false)) return false;
    final DartType? result = node.staticType;
    if (result is! InterfaceType) return true;
    final InterfaceType? map = _supertype(
      result,
      (InterfaceType s) => s.isDartCoreMap,
    );
    if (map != null) {
      final DartType key = map.typeArguments[0];
      return !(_isTop(key) || key.isDartCoreString) ||
          !_isTop(map.typeArguments[1]);
    }
    final InterfaceType? iterable = _supertype(
      result,
      (InterfaceType s) => s.isDartCoreIterable,
    );
    return iterable == null || !_isTop(iterable.typeArguments.single);
  }

  /// `dart:core` 集合上产生活视图的成员：`cast` / `castFrom` / `asMap`。
  static bool _isCoreView(Element? element, {required bool viewsOnly}) {
    if (element is! MethodElement || !element.library.isDartCore) return false;
    return switch (element.name) {
      'cast' || 'castFrom' => true,
      'asMap' => viewsOnly,
      _ => false,
    };
  }

  /// 惰性值（或装着它的值，见 [_Flow]）[e] 的去向：流出区域时返回描述，当场消费返回
  /// null。
  String? _follow(Expression e, _Flow f) {
    if (!_visited.add(e)) return null;
    final AstNode? parent = e.parent;
    switch (parent) {
      case ParenthesizedExpression() || AsExpression():
        return _follow(parent as Expression, f);
      case PostfixExpression(:final Token operator)
          when operator.type == TokenType.BANG:
        return _follow(parent, f);
      case ConditionalExpression(:final Expression condition):
        return identical(condition, e) ? null : _follow(parent, f);
      case BinaryExpression(:final Token operator):
        return operator.type == TokenType.QUESTION_QUESTION
            ? _follow(parent, f)
            : null;
      case SwitchExpressionCase(:final Expression expression):
        final AstNode? owner = parent.parent;
        return identical(expression, e) && owner is SwitchExpression
            ? _follow(owner, f)
            : null;
      case SwitchExpression() ||
          SwitchStatement() ||
          PatternVariableDeclaration() ||
          PatternAssignment() ||
          CaseClause():
        return 'is bound by a pattern';
      case CascadeExpression(:final Expression target):
        return identical(target, e) ? _follow(parent, f) : null;
      case AwaitExpression():
        final DartType? type = e.staticType;
        return type != null &&
                (type.isDartAsyncFuture || type.isDartAsyncFutureOr)
            ? null
            : _follow(parent, f);
      case MethodInvocation(:final SimpleIdentifier methodName):
        if (!identical(parent.target, e)) return null;
        return _receiver(parent, methodName.element, f);
      case PropertyAccess(:final SimpleIdentifier propertyName):
        if (!identical(parent.target, e)) return null;
        return _receiver(parent, propertyName.element, f);
      case PrefixedIdentifier(:final SimpleIdentifier identifier):
        if (!identical(parent.prefix, e)) return null;
        return _receiver(parent, identifier.element, f);
      case IndexExpression():
        // 下标取值当场读；从装着惰性值的集合 / 映射里取出来的元素可能就是它。
        return identical(parent.target, e) ? _receiver(parent, null, f) : null;
      case IfStatement(:final CaseClause? caseClause)
          when caseClause != null && identical(parent.expression, e):
        return 'is bound by a pattern';
      case IfElement(:final CaseClause? caseClause)
          when caseClause != null && identical(parent.expression, e):
        return 'is bound by a pattern';
      case ForEachParts():
        return f.carried ? _iterated(parent, f) : null;
      case SpreadElement():
        return f.carried ? _followElement(parent, f) : null;
      case FunctionExpressionInvocation() ||
          InterpolationExpression() ||
          IsExpression() ||
          PrefixExpression() ||
          IfStatement() ||
          WhileStatement() ||
          DoStatement() ||
          ForParts() ||
          AssertStatement() ||
          AssertInitializer():
        return null;
      case ExpressionStatement():
        final DartType? type = e.staticType;
        return type != null && type.isDartAsyncFuture
            ? 'is discarded while still running'
            : null;
      case NamedArgument():
        return _argument(parent, e, f);
      case ArgumentList():
        return _argument(e, e, f);
      case VariableDeclaration():
        final Element? variable = parent.declaredFragment?.element;
        if (variable is LocalVariableElement) {
          return _flowIntoVariable(variable, parent, f);
        }
        return 'is stored in ${variable?.name ?? 'a variable'}';
      case AssignmentExpression(:final Expression leftHandSide):
        if (!identical(parent.rightHandSide, e)) return null;
        return _assignedTo(leftHandSide, f) ?? _follow(parent, f);
      case ReturnStatement():
        return _returned(parent, f);
      case ExpressionFunctionBody():
        return _returned(parent, f);
      case ListLiteral() || SetOrMapLiteral() || RecordLiteral():
        return _follow(parent as Expression, _carried(f));
      case MapLiteralEntry() ||
          RecordLiteralNamedField() ||
          IfElement() ||
          ForElement() ||
          NullAwareElement():
        if (parent is IfElement && identical(parent.expression, e)) return null;
        return _followElement(parent!, f);
      case ConstructorFieldInitializer(:final SimpleIdentifier fieldName):
        return identical(parent.expression, e)
            ? 'is stored in the field ${fieldName.name}'
            : null;
      case YieldStatement():
        return 'is yielded';
      case ThrowExpression():
        return 'is thrown';
      default:
        return 'flows into ${parent.runtimeType}';
    }
  }

  static _Flow _carried(_Flow f) => (lazy: f.lazy, carried: true);

  /// 集合元素 / 记录具名字段 [element] 里的惰性值：随它所在的字面量继续追（装着它）。
  String? _followElement(AstNode element, _Flow f) {
    for (AstNode? n = element.parent; n != null; n = n.parent) {
      if (n is ListLiteral || n is SetOrMapLiteral || n is RecordLiteral) {
        return _follow(n as Expression, _carried(f));
      }
    }
    return 'flows into ${element.runtimeType}';
  }

  /// `for-in` 迭代装着惰性值的集合：循环变量可能就是它。
  String? _iterated(ForEachParts parts, _Flow f) {
    final _Flow element = (lazy: f.lazy, carried: false);
    return switch (parts) {
      ForEachPartsWithDeclaration(:final DeclaredIdentifier loopVariable) =>
        switch (loopVariable.declaredFragment?.element) {
          final LocalVariableElement v => _flowIntoVariable(v, parts, element),
          _ => 'is iterated into ${loopVariable.name.lexeme}',
        },
      ForEachPartsWithIdentifier(:final SimpleIdentifier identifier) =>
        _assignedTo(identifier, element),
      ForEachPartsWithPattern() => 'is bound by a pattern',
    };
  }

  /// 惰性值作接收者取成员 / 下标（[member] 为 null 即下标）。
  ///
  /// 装着它的值（字面量、被留住的 `dart:core` 结果、记录）：取出来的东西类型上装得下
  /// 它（或就是它）就接着追。惰性值本身：活视图上的 `cast` / `asMap` 仍是它的视图，接着
  /// 追；别的库扩展把接收者当 `this` 交出去，看不到体就算流出；其余当场消费（成员结果
  /// 若仍惰性，按自己的类型另判）。
  String? _receiver(Expression access, Element? member, _Flow f) {
    // 别的库的扩展把接收者（惰性值本身或装着它的值）当 `this` 交出去，看不到体。
    if (member is ExecutableElement &&
        member.enclosingElement is ExtensionElement &&
        !member.library.isDartCore &&
        !member.library.isDartAsync) {
      return 'is handed to the extension member ${member.name}';
    }
    if (f.carried) {
      final DartType? lazy = f.lazy;
      final DartType? result = access.staticType;
      if (lazy == null || result == null) return null;
      // 取出来的东西类型上可能装着它（类型实参能装下，含 `Object?` 这类顶层类型——
      // 异构容器 `List<Object?>` 里取出的元素可能是它，也可能是装着它的容器），按
      // 「装着」继续追（比「就是它」更保守）；类型上只可能就是它时按它本身追。
      if (_isTop(result) || _mayHold(result, lazy)) return _follow(access, f);
      if (_typeSystem.isSubtypeOf(lazy, result)) {
        return _follow(access, (lazy: lazy, carried: false));
      }
      return null;
    }
    if (_isCoreView(member, viewsOnly: true)) return _follow(access, f);
    return null;
  }

  /// 惰性值 [e] 作调用实参 [argument]。
  String? _argument(Argument argument, Expression e, _Flow f) {
    final AstNode? list = argument.parent;
    final AstNode? invocation = list?.parent;
    final Element? callee = switch (invocation) {
      MethodInvocation(:final SimpleIdentifier methodName) =>
        methodName.element,
      InstanceCreationExpression(:final ConstructorName constructorName) =>
        constructorName.element,
      FunctionExpressionInvocation() => invocation.element,
      DotShorthandConstructorInvocation() => invocation.element,
      // 初始化列表里的 `super(...)` / `this(...)`。
      SuperConstructorInvocation() => invocation.element,
      RedirectingConstructorInvocation() => invocation.element,
      _ => null,
    };
    if (callee is! ExecutableElement || invocation == null) {
      return 'is passed to code the rule cannot see';
    }
    if (_isFunnel(callee)) return null;
    final ExecutableElement base = callee.baseElement;
    if (base.library.isDartCore && invocation is Expression) {
      if (!f.carried && _isCoreView(base, viewsOnly: true)) {
        return _follow(invocation, f);
      }
      return _coreArgument(invocation, base, argument, f);
    }
    return _intoCallee(base, argument, f);
  }

  /// 交给本库可执行声明 [callee] 的实参：追到它声明处的形参。重定向 factory
  /// （`factory X.a(v) = Y.b;`）把实参原样转给目标构造，接着追目标。
  String? _intoCallee(ExecutableElement callee, Argument argument, _Flow f) {
    ExecutableElement target = callee;
    final Set<Element> seen = <Element>{};
    while (seen.add(target)) {
      final AstNode? scope = _declarations[target];
      if (scope == null) {
        return target is ConstructorElement
            ? 'is held by ${target.enclosingElement.name}, whose constructor '
                  'is not visible'
            : 'is passed to ${target.name}, whose body is not visible';
      }
      final ConstructorElement? redirect = scope is ConstructorDeclaration
          ? scope.redirectedConstructor?.element?.baseElement
          : null;
      if (redirect != null) {
        target = redirect;
        continue;
      }
      final FormalParameterElement? parameter = _declaredParameter(
        target,
        argument,
      );
      if (parameter == null) return 'is passed to ${target.name}';
      return _intoParameter(parameter, f);
    }
    return 'is passed around a redirect cycle';
  }

  /// 落进形参 [parameter] 的惰性值：字段形参（`this.x`）存进字段；`super.x` 形参转给
  /// 父类构造对应的形参；其余追它在所属可执行作用域里的全部读取。
  String? _intoParameter(FormalParameterElement parameter, _Flow f) {
    FormalParameterElement p = parameter.baseElement;
    final Set<Element> seen = <Element>{};
    while (seen.add(p)) {
      if (p is FieldFormalParameterElement) {
        return 'is stored in the field ${p.field?.name ?? p.name}';
      }
      if (p is SuperFormalParameterElement) {
        final FormalParameterElement? up = p.superConstructorParameter;
        if (up == null) return 'is passed to a super constructor';
        p = up.baseElement;
        continue;
      }
      final Element? owner = p.enclosingElement?.baseElement;
      final AstNode? scope = owner == null ? null : _declarations[owner];
      if (scope == null) {
        return 'is passed to ${owner?.name}, whose body is not visible';
      }
      return _readsOf(p, scope, f);
    }
    return 'is passed around a super-parameter cycle';
  }

  /// 交给 `dart:core` 调用 [invocation]（成员声明 [base]）的实参 [argument]：按成员的
  /// **声明签名**判它被不被留住，不看这次调用的类型实参。
  ///
  /// 声明处形参的类型（在泛型声明上）若就是被调成员的某个类型形参（`add(E)`、
  /// `MapEntry(K, V)`；`dynamic` 同等看待——`List.from(Iterable)` 这类按 `E` 收），
  /// 实参本身被留住；若只在里层引用类型形参（`addAll(Iterable<E>)`、
  /// `List.of(Iterable<E>)`、`Map.addAll(Map<K, V>)`），被留住的是实参里装的东西——
  /// 实参装着惰性值时才算留住，实参就是惰性值时它被当场遍历拷贝（消费）。不引用类型
  /// 形参（`contains(Object?)`、`remove(Object?)`）不留住。留在哪：返回类型引用该类型
  /// 形参（构造函数即所属类）就随结果继续追；是接收者类的类型形参、且是实例成员，就随
  /// 接收者（局部变量）继续追。保守处：`indexOf(E)` 这类按签名也算留住。
  String? _coreArgument(
    Expression invocation,
    ExecutableElement base,
    Argument argument,
    _Flow f,
  ) {
    final FormalParameterElement? parameter = _declaredParameter(
      base,
      argument,
    );
    if (parameter == null) return null;
    final Element? container = base.enclosingElement;
    final Set<Element> own = <Element>{
      if (container is InstanceElement)
        for (final TypeParameterElement t in container.typeParameters) t,
    };
    final Set<Element> all = <Element>{
      ...own,
      for (final TypeParameterElement t in base.typeParameters) t,
    };
    bool keeps(_Link link) =>
        link == _Link.itself || (link == _Link.contents && f.carried);
    if (keeps(_linkOf(parameter.type, all)) &&
        (base is ConstructorElement ||
            _linkOf(base.returnType, all) != _Link.none)) {
      final String? why = _follow(invocation, _carried(f));
      if (why != null) return why;
    }
    final Expression? receiver = switch (invocation) {
      MethodInvocation() => invocation.realTarget,
      _ => null,
    };
    if (receiver != null &&
        !base.isStatic &&
        base is! ConstructorElement &&
        keeps(_linkOf(parameter.type, own))) {
      // cascade（`<Object?>[]..add(v)`）的接收者就是整个 cascade 的值，随它继续追。
      final AstNode? cascade = receiver.parent;
      if (cascade is CascadeExpression && identical(cascade.target, receiver)) {
        return _follow(receiver, _carried(f));
      }
      return _assignedTo(receiver, _carried(f));
    }
    return null;
  }

  /// [t] 怎样引用 [params] 里的类型形参：就是它（或 `dynamic`）、只在里层、不引用。
  static _Link _linkOf(DartType t, Set<Element> params) {
    if (t is DynamicType) return _Link.itself;
    if (t is TypeParameterType) {
      return params.contains(t.element.baseElement) ? _Link.itself : _Link.none;
    }
    final List<DartType> inner = switch (t) {
      InterfaceType(:final List<DartType> typeArguments) => typeArguments,
      RecordType() => <DartType>[
        for (final RecordTypePositionalField f in t.positionalFields) f.type,
        for (final RecordTypeNamedField f in t.namedFields) f.type,
      ],
      FunctionType() => <DartType>[
        t.returnType,
        for (final FormalParameterElement p in t.formalParameters) p.type,
      ],
      _ => const <DartType>[],
    };
    for (final DartType i in inner) {
      if (_linkOf(i, params) != _Link.none) return _Link.contents;
    }
    return _Link.none;
  }

  /// [container] 的类型实参（结构上，穿过记录与集合）里有没有一个能装下 [value]
  /// （含 `Object?` 这类顶层类型——异构容器同样装得下）。
  bool _mayHold(DartType container, DartType value) {
    final List<DartType> args = switch (container) {
      InterfaceType(:final List<DartType> typeArguments) => typeArguments,
      RecordType() => <DartType>[
        for (final RecordTypePositionalField f in container.positionalFields)
          f.type,
        for (final RecordTypeNamedField f in container.namedFields) f.type,
      ],
      _ => const <DartType>[],
    };
    for (final DartType t in args) {
      if (_isTop(t) || _typeSystem.isSubtypeOf(value, t)) return true;
      if (_mayHold(t, value)) return true;
    }
    return false;
  }

  /// 惰性值落进 [target]：局部变量 / 形参（或它的下标）就追它的全部读取；否则流出。
  /// 返回 null 表示 [target] 是局部的且读取都当场消费。
  String? _assignedTo(Expression target, _Flow f) {
    Expression t = target;
    _Flow flow = f;
    while (true) {
      if (t is ParenthesizedExpression) {
        t = t.expression;
      } else if (t is IndexExpression) {
        t = t.realTarget;
        flow = _carried(flow);
      } else {
        break;
      }
    }
    if (t is SimpleIdentifier) {
      final Element? variable = t.element?.baseElement;
      if (variable is LocalVariableElement) {
        return _flowIntoVariable(variable, t, flow);
      }
      if (variable is FormalParameterElement) {
        final AstNode? scope = _scopeOf(t);
        if (scope != null) return _readsOf(variable, scope, flow);
      }
    }
    return 'is stored in $target';
  }

  /// 局部变量 [variable] 的全部读取（在它所在的最外层可执行作用域里找）。
  String? _flowIntoVariable(
    LocalVariableElement variable,
    AstNode at,
    _Flow f,
  ) {
    final AstNode? scope = _scopeOf(at);
    if (scope == null) return 'is stored in ${variable.name}';
    return _readsOf(variable, scope, f);
  }

  /// [at] 所在的最外层可执行作用域：外面有构造函数就是整个构造声明（形参在初始化
  /// 列表与体里都能读），否则是最外层函数体（局部变量 / 形参被内层闭包捕获也在里面）。
  static AstNode? _scopeOf(AstNode at) {
    AstNode? out;
    for (AstNode? n = at; n != null; n = n.parent) {
      if (n is ConstructorDeclaration) return n;
      if (n is FunctionBody) out = n;
    }
    return out;
  }

  /// [variable]（局部变量 / 形参）在 [scope] 里每一次读取的去向。
  String? _readsOf(Element variable, AstNode scope, _Flow f) {
    final _Reads reads = _Reads(variable.baseElement);
    scope.accept(reads);
    for (final SimpleIdentifier read in reads.found) {
      final String? why = _follow(read, f);
      if (why != null) return why;
    }
    return null;
  }

  /// 惰性值被 `return` / 表达式体返回。
  String? _returned(AstNode at, _Flow f) {
    final FunctionBody? body = at is FunctionBody
        ? at
        : at.thisOrAncestorOfType<FunctionBody>();
    if (body == null) return 'is returned';
    final AstNode? owner = body.parent;
    if (identical(body, _root) || identical(owner, _root)) {
      return 'is returned from the parse callback';
    }
    if (owner is ConstructorDeclaration) {
      return 'is returned from the constructor of '
          '${owner.declaredFragment?.element.enclosingElement.name}';
    }
    final Element? declared = switch (owner) {
      final MethodDeclaration m => m.declaredFragment?.element,
      FunctionExpression(:final FunctionDeclaration parent) =>
        parent.declaredFragment?.element,
      _ => null,
    };
    if (declared != null && identical(_declarations[declared], body)) {
      _returnsLazy.putIfAbsent(declared, () => f);
      return null;
    }
    return 'is returned from a nested closure';
  }

  /// [argument] 对应的**声明处**形参（具名按名字、位置按序号）。
  static FormalParameterElement? _declaredParameter(
    ExecutableElement callee,
    Argument argument,
  ) {
    final List<FormalParameterElement> params = callee.formalParameters;
    if (argument is NamedArgument) {
      for (final FormalParameterElement p in params) {
        if (p.isNamed && p.name == argument.name.lexeme) return p;
      }
      return null;
    }
    final AstNode? list = argument.parent;
    if (list is! ArgumentList) return null;
    int position = 0;
    for (final Argument a in list.arguments) {
      if (identical(a, argument)) break;
      if (a is! NamedArgument) position++;
    }
    final List<FormalParameterElement> positional = <FormalParameterElement>[
      for (final FormalParameterElement p in params)
        if (p.isPositional) p,
    ];
    return position < positional.length ? positional[position] : null;
  }

  static bool _isTop(DartType t) =>
      t is DynamicType ||
      t is InvalidType ||
      t is VoidType ||
      t.isDartCoreObject;

  static InterfaceType? _supertype(
    InterfaceType t,
    bool Function(InterfaceType) test,
  ) {
    if (test(t)) return t;
    for (final InterfaceType s in t.allSupertypes) {
      if (test(s)) return s;
    }
    return null;
  }

  /// [t] 在结构上（穿过记录字段、集合元素 / 值、`FutureOr`）含惰性类型时返回是哪一种。
  static String? _lazyType(DartType t) => _Collector._rawOrLazy(t, raw: false);
}

/// 区域里的惰性值（只取「值」位置的表达式：不取被调用的方法名、成员名、声明本身）。
class _Producers extends GeneralizingAstVisitor<void> {
  _Producers(this.flow);

  final _LazyFlow flow;
  final List<(Expression, String, _Flow)> found =
      <(Expression, String, _Flow)>[];

  @override
  void visitAnnotation(Annotation node) {}

  @override
  void visitCommentReference(CommentReference node) {}

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // 局部函数声明本身不是值；体照常扫（体若可达，也会作为区域里的函数体再扫）。
    node.functionExpression.body.accept(this);
  }

  @override
  void visitNode(AstNode node) {
    if (node is Expression && _isValue(node)) {
      final (String, _Flow)? produced = flow.producedBy(node);
      if (produced != null) found.add((node, produced.$1, produced.$2));
    }
    // 交给取值入口的实参（它自己的解析回调）在那次调用处另判，这里不进去。
    if (node is MethodInvocation && flow.isFunnelCall(node)) {
      node.target?.accept(this);
      return;
    }
    super.visitNode(node);
  }

  static bool _isValue(Expression node) {
    if (node is! SimpleIdentifier) return true;
    final AstNode? parent = node.parent;
    return switch (parent) {
      MethodInvocation(:final SimpleIdentifier methodName) => !identical(
        methodName,
        node,
      ),
      PropertyAccess(:final SimpleIdentifier propertyName) => !identical(
        propertyName,
        node,
      ),
      PrefixedIdentifier(:final SimpleIdentifier identifier) => !identical(
        identifier,
        node,
      ),
      AssignmentExpression(:final Expression leftHandSide) => !identical(
        leftHandSide,
        node,
      ),
      // 初始化列表里被赋值的字段名、`super.名` / `this.名` 里的构造名不是值。
      ConstructorFieldInitializer(:final SimpleIdentifier fieldName) =>
        !identical(fieldName, node),
      Label() ||
      ConstructorName() ||
      NamedType() ||
      SuperConstructorInvocation() ||
      RedirectingConstructorInvocation() => false,
      _ => true,
    };
  }
}

/// 可执行作用域里引用到的本库可执行声明（调用、拆下来、构造、`super(...)` /
/// `this(...)`、重定向 factory 的目标、隐式调用的父类构造）的作用域。交给取值入口的
/// 实参（它自己的解析回调）不算这个回调可达——那次调用处另判。
class _References extends RecursiveAstVisitor<void> {
  _References(this.declarations, this.flow);

  final Map<Element, AstNode> declarations;
  final _LazyFlow flow;
  final List<AstNode> scopes = <AstNode>[];

  void _add(Element? element) {
    final AstNode? scope = element == null
        ? null
        : declarations[element.baseElement];
    if (scope != null) scopes.add(scope);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (flow.isFunnelCall(node)) {
      node.target?.accept(this);
      return;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    _add(node.element);
    super.visitSimpleIdentifier(node);
  }

  /// `X(...)` / `X.name(...)` / `X.name` 拆下来 / 重定向 factory 的 `= Y.name`：
  /// 未具名构造没有能解析到构造元素的标识符，按构造名认。
  @override
  void visitConstructorName(ConstructorName node) {
    _add(node.element);
    super.visitConstructorName(node);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    _add(node.element);
    super.visitDotShorthandConstructorInvocation(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    _add(node.element);
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    _add(node.element);
    super.visitRedirectingConstructorInvocation(node);
  }

  /// 构造函数没写 `super(...)` 时隐式调用父类构造（`super.x` 形参也经它转过去）。
  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    _add(node.declaredFragment?.element.superConstructor);
    super.visitConstructorDeclaration(node);
  }
}

/// [variable] 的读取（不含赋值左侧）。
class _Reads extends RecursiveAstVisitor<void> {
  _Reads(this.variable);

  final Element variable;
  final List<SimpleIdentifier> found = <SimpleIdentifier>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    final bool written =
        parent is AssignmentExpression &&
        identical(parent.leftHandSide, node) &&
        parent.operator.type == TokenType.EQ;
    if (!written && node.element?.baseElement == variable) found.add(node);
    super.visitSimpleIdentifier(node);
  }
}

/// 局部变量的全部来源：初始化表达式与赋值右值。
class _Sources extends RecursiveAstVisitor<void> {
  _Sources(this.variable);

  final LocalVariableElement variable;
  final List<Expression> found = <Expression>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (init != null && node.declaredFragment?.element == variable) {
      found.add(init);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    if (lhs is SimpleIdentifier && lhs.element?.baseElement == variable) {
      found.add(node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }
}
