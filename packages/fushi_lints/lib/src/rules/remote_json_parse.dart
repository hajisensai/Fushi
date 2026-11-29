import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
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
///   - 解析回调（闭包、局部变量里的闭包、本库声明的函数 / 方法拆下来交进去）返回的
///     表达式沿局部数据流（括号、`as`、`await`、`!`、条件 / `switch` 表达式分支、记录与
///     集合字面量的元素、局部变量的初始化与赋值）落到 `dart:core` 集合的类型视图
///     （`cast` / `castFrom`）：静态类型是急切的 `List<int>`，取值时的 `as` 却发生在
///     边界外。要急切拷贝（`List.of` / `Map.of` / 集合字面量的展开）。
///   取值入口自身转发时的类型形参不算。
///
/// 边界：名义类（模型类）是类型系统的边界，结构判据不穿过它——类在解析回调里构造，
/// 字段的形状由它自己的构造 / `fromJson` 负责；别的库里声明的解析函数看不到函数体，
/// 只按结果类型判；经字节下载再自行解码的读法（`getAsset` 落盘后 `jsonDecode`）不在
/// 原语判据内，`jsonDecode` 本身不知道数据从哪来（这类读法须自己用 `is` 逐字段校验）。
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

  late final Map<Element, FunctionBody> _declarations = _Declarations.of(
    _units,
  );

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
    for (final Argument a in node.argumentList.arguments) {
      final Expression callback = a.argumentExpression;
      if (callback.staticType is! FunctionType) continue;
      final _Returns returns = _Returns(_declarations);
      for (final Expression r in returns.of(callback)) {
        if (returns.isLazyView(r)) {
          sites.add(
            RuleSite(
              node,
              RemoteJsonParse.rawResult,
              '${funnel.name} returns a lazy cast view; copy it eagerly '
              '(List.of / Map.of) inside the callback.',
            ),
          );
          return;
        }
      }
    }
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

  /// [t] 在结构上（穿过记录字段、集合元素 / 值、`FutureOr`，不穿过名义类）含原始
  /// JSON 或惰性值时，返回是哪一种；否则 null。类型形参（取值入口转发）不算。
  static String? _rawOrLazy(DartType t) {
    if (t is DynamicType) return 'raw JSON';
    if (t is TypeParameterType) return null;
    if (t.isDartCoreObject || t.isDartCoreNull) return 'raw JSON';
    if (t is FunctionType) return 'a deferred function';
    if (t is RecordType) {
      return _firstRawOrLazy(<DartType>[
        for (final RecordTypePositionalField f in t.positionalFields) f.type,
        for (final RecordTypeNamedField f in t.namedFields) f.type,
      ]);
    }
    if (t is! InterfaceType) return null;
    if (t.isDartCoreFunction) return 'a deferred function';
    if (t.isDartAsyncFutureOr) return _firstRawOrLazy(t.typeArguments);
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
    if (collection != null) return _firstRawOrLazy(collection.typeArguments);
    if (_supertypeWhere(t, (InterfaceType s) => s.isDartCoreIterable) != null) {
      return 'a lazy iterable';
    }
    return null;
  }

  static String? _firstRawOrLazy(List<DartType> types) {
    for (final DartType t in types) {
      final String? why = _rawOrLazy(t);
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

/// 本库里声明的函数 / 方法（含局部函数）元素 → 函数体。
abstract final class _Declarations {
  static Map<Element, FunctionBody> of(List<CompilationUnit> units) {
    final _DeclarationVisitor v = _DeclarationVisitor();
    for (final CompilationUnit u in units) {
      u.accept(v);
    }
    return v.bodies;
  }
}

class _DeclarationVisitor extends RecursiveAstVisitor<void> {
  final Map<Element, FunctionBody> bodies = <Element, FunctionBody>{};

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? e = node.declaredFragment?.element;
    if (e != null) bodies[e] = node.functionExpression.body;
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? e = node.declaredFragment?.element;
    if (e != null) bodies[e] = node.body;
    super.visitMethodDeclaration(node);
  }
}

/// 解析回调的返回值与它们沿局部数据流的来源。
class _Returns {
  _Returns(this._declarations);

  final Map<Element, FunctionBody> _declarations;
  final Set<Object> _seen = <Object>{};

  /// [callback] 返回的全部表达式：闭包体 / 局部变量里的闭包 / 本库声明的函数。
  List<Expression> of(Expression callback) {
    final Expression e = _strip(callback);
    if (e is FunctionExpression) return _bodyReturns(e.body);
    final Element? element = switch (e) {
      Identifier() => e.element,
      PropertyAccess(:final SimpleIdentifier propertyName) =>
        propertyName.element,
      _ => null,
    };
    if (element == null || !_seen.add(element)) return const <Expression>[];
    final Element base = element.baseElement;
    final FunctionBody? body = _declarations[base];
    if (body != null) return _bodyReturns(body);
    if (base is LocalVariableElement) {
      return <Expression>[
        for (final Expression source in _sources(e, base)) ...of(source),
      ];
    }
    return const <Expression>[];
  }

  static List<Expression> _bodyReturns(FunctionBody body) {
    if (body is ExpressionFunctionBody) return <Expression>[body.expression];
    final _ReturnCollector c = _ReturnCollector();
    body.accept(c);
    return c.returns;
  }

  /// [e] 的值是不是（沿局部数据流）`dart:core` 集合的类型视图。
  bool isLazyView(Expression e) {
    final Expression x = _strip(e);
    switch (x) {
      case MethodInvocation(:final SimpleIdentifier methodName):
        return _isCastView(methodName.element);
      case CascadeExpression(:final Expression target):
        return isLazyView(target);
      case ConditionalExpression(
        :final Expression thenExpression,
        :final Expression elseExpression,
      ):
        return isLazyView(thenExpression) || isLazyView(elseExpression);
      case SwitchExpression(:final NodeList<SwitchExpressionCase> cases):
        return cases.any((SwitchExpressionCase c) => isLazyView(c.expression));
      case RecordLiteral(:final NodeList<RecordLiteralField> fields):
        return fields.any(
          (RecordLiteralField f) => isLazyView(f.fieldExpression),
        );
      case ListLiteral(:final NodeList<CollectionElement> elements):
        return elements.any(_elementIsLazy);
      case SetOrMapLiteral(:final NodeList<CollectionElement> elements):
        return elements.any(_elementIsLazy);
      case SimpleIdentifier(:final Element? element):
        final Element? base = element?.baseElement;
        if (base is! LocalVariableElement || !_seen.add(x)) return false;
        return _sources(x, base).any(isLazyView);
      default:
        return false;
    }
  }

  bool _elementIsLazy(CollectionElement element) => switch (element) {
    Expression() => isLazyView(element),
    MapLiteralEntry(:final Expression key, :final Expression value) =>
      isLazyView(key) || isLazyView(value),
    ForElement(:final CollectionElement body) => _elementIsLazy(body),
    IfElement(
      :final CollectionElement thenElement,
      :final CollectionElement? elseElement,
    ) =>
      _elementIsLazy(thenElement) ||
          (elseElement != null && _elementIsLazy(elseElement)),
    // 展开是急切拷贝。
    _ => false,
  };

  static bool _isCastView(Element? element) {
    if (element is! MethodElement || !element.library.isDartCore) return false;
    return element.name == 'cast' || element.name == 'castFrom';
  }

  static Expression _strip(Expression e) {
    Expression x = e;
    while (true) {
      switch (x) {
        case ParenthesizedExpression(:final Expression expression):
          x = expression;
        case AsExpression(:final Expression expression):
          x = expression;
        case AwaitExpression(:final Expression expression):
          x = expression;
        case PostfixExpression(:final Expression operand, :final Token operator)
            when operator.type == TokenType.BANG:
          x = operand;
        default:
          return x;
      }
    }
  }

  /// 局部变量 [variable] 在它所在函数体里的全部来源：初始化表达式与赋值右值。
  static List<Expression> _sources(AstNode use, LocalVariableElement variable) {
    final FunctionBody? scope = use.thisOrAncestorOfType<FunctionBody>();
    if (scope == null) return const <Expression>[];
    final _SourceCollector c = _SourceCollector(variable);
    scope.accept(c);
    return c.sources;
  }
}

class _ReturnCollector extends RecursiveAstVisitor<void> {
  final List<Expression> returns = <Expression>[];

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // 嵌套闭包的 return 不是这个函数的返回值。
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) returns.add(e);
  }
}

class _SourceCollector extends RecursiveAstVisitor<void> {
  _SourceCollector(this.variable);

  final LocalVariableElement variable;
  final List<Expression> sources = <Expression>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (init != null && node.declaredFragment?.element == variable) {
      sources.add(init);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    if (lhs is SimpleIdentifier && lhs.element?.baseElement == variable) {
      sources.add(node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }
}
