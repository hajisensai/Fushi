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
///     「区域」。沿数据流追两种值，都只许当场消费、不许流出区域：
///     - **原始 JSON**：产出者是解析回调的文档形参，与区域里 `dart:convert` 新解出
///       来的值（JSON 解码的调用结果、拆下来的解码器——`jsonDecode(jsonEncode(j))`
///       深拷贝、远端字段里套的一层 JSON 文本）；从它们出发、静态类型在结构上仍含
///       顶层类型（`Object` / `dynamic`）的值——本身、`as Map` / 下标 / `entries`
///       取出来没收窄的部分。区域里与文档无关的 `<Object?>[...]` 字面量不是产出者。
///       每一步按当前表达式的静态类型重算：`as int`、判型提升、隐式向下转型到不含
///       顶层类型的形参 / 字段就是消费（取值已在边界里做完）。
///     - **惰性值**：收窄的 `dart:core` 活视图（`cast` / `castFrom`：静态类型是急切的
///       `List<int>`，取值时的 `as` 却在之后）、静态类型含惰性类型的表达式、返回
///       惰性值的本库函数的调用。
///     被存进字段（构造的字段形参、初始化列表、赋值）、交给看不到体的函数 / 构造、
///     被嵌套闭包返回 / 捕获后随闭包流出、经本库 helper 返回再塞进结果，都红。惰性值要
///     急切拷贝（`List.of` / `Map.of` / 展开）或当场迭代；原始 JSON 要逐字段定型。
///   取值入口自身转发时的类型形参不算。
///
/// 取值入口除了上面登记的几个，还包括**转发解析回调的本库函数**（派生入口）：它的
/// 函数形参被直接交给取值入口当回调，或在取值入口的回调里被调用（
/// `_readManifestJson(…, parse)` 这类镜像 / 缓存包装）。它的调用处按取值入口判（回调
/// 在那里查），它里面调用 / 转发这个形参不算流出。派生入口不享有原语豁免。
///
/// **别的库的解析回调**（`store.readJsonAsset('a', Settings.fromJson)`、回调里
/// `Settings.fromJson(json as Map<String, Object?>)`，`Settings` 在别的库）：调用处
/// 看不到它的体，于是要在**声明处**查——声明标 `@remoteJsonParser`
/// （`packages/fushi_engine/lib/sync/remote_json.dart`），规则在它自己的库里把它当
/// 解析回调的根（形参与扩展成员的 `this` 是文档，区域 / 原始 JSON / 惰性值判法同上），
/// 违反就在标记处报——只有交回原始 JSON（校验形状后原样返回的 helper）例外，调用处
/// 把它的结果当原始 JSON 接着追；调用处原始 JSON 交给标了的声明算消费，交给没标的 SDK 以外的
/// 体不可见声明（别的库、本库抽象 / `external` 成员、形参 / 实例字段里的函数值）一律
/// 算流出。标记只能标在静态分派、看得到体的声明上（顶层函数、`static` 方法、构造、
/// 扩展成员），且声明所在的库要在规则作用域里（否则声明处不会查，调用处不认）。
///
/// 函数值的体按全部来源展开：闭包、本库声明拆下来（连同覆写）、局部变量与本库顶层 /
/// `static` 变量里的函数值（初始化表达式加本库里的全部赋值）。
///
/// 边界：
/// - SDK 里体不可见的声明：惰性值交给它们按流出算；原始 JSON 按**声明签名**判——接收
///   它的形参不含顶层类型就是在调用处定型（消费）；否则看它可能被留在哪：实例成员的
///   接收者（SDK 类型以外一律按能留住算）；调用结果（构造即所属类）与其余非函数实参按
///   静态类型能装下原始 JSON 就算流出；函数实参按「原始 JSON 交给这个函数值」接着判。
///   `dart:core` 成员另按 [_LazyFlow._coreKeeps] 的签名判法。SDK 的扩展成员（`dart:core`
///   之外声明的也算，例如 `dart:collection` 的 `nonNulls`）与 SDK 实例成员同一判法：
///   接收者不按「体不可见的别的库」算，惰性结果按自己的类型另判。
/// - 文档注释不是代码：规则的遍历一律从 `_CodeVisitor` 派生，注释里的 `[json]` 不算读。
/// - 可被覆写的实例成员按本库里静态目标与全部覆写的并集追；本库外的覆写（公开成员被
///   别的库的子类覆写）看不到。
/// - 经字节下载再自行解码的读法（`getAsset` 落盘后 `jsonDecode`）不在原语判据内，
///   `jsonDecode` 本身不知道数据从哪来（这类读法须自己用 `is` 逐字段校验）。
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

/// 只走代码的递归遍历：文档注释（含 `[json]` 这类注释引用）不是代码，规则里所有按
/// 标识符 / 元素扫的遍历都从这里派生，注释里的名字永远不算读、写、调用或引用。
abstract class _CodeVisitor extends RecursiveAstVisitor<void> {
  @override
  void visitComment(Comment node) {}
}

class _Collector extends _CodeVisitor {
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
    final ExecutableElement? enclosing = _enclosingExecutable(node);
    final _LazyFlow calls = _flow(typeSystem);
    for (final Argument a in node.argumentList.arguments) {
      final Expression callback = a.argumentExpression;
      if (callback.staticType is! FunctionType) continue;
      // 派生入口只有转发的回调形参对应的实参是解析回调；别的函数实参是普通代码。
      if (!calls.isParseArgument(node, a)) continue;
      final List<AstNode> scopes = <AstNode>[];
      final List<Expression> opaque = <Expression>[];
      _flow(typeSystem).functionScopes(callback, <Object>{}, scopes, opaque);
      String? why;
      for (final AstNode root in scopes) {
        why ??= _flow(typeSystem).escapeFrom(root);
      }
      for (final Expression o in opaque) {
        // 派生入口把自己的回调形参原样转发：回调在派生入口的调用处查。
        if (_isForwardedCallback(_LazyFlow._tornOff(o), enclosing)) continue;
        why ??= _flow(typeSystem).intoOpaqueCallback(o);
      }
      if (why != null) {
        sites.add(
          RuleSite(
            node,
            RemoteJsonParse.rawResult,
            '${funnel.name}: $why; consume it inside the callback (type '
            'each field there; copy lazy views eagerly with List.of / '
            'Map.of, or iterate them there).',
          ),
        );
        return;
      }
    }
  }

  _LazyFlow _flow(TypeSystem typeSystem) => _LazyFlow(
    _declarations,
    _units,
    typeSystem,
    _isFunnel,
    _isBaseFunnel,
    (Element? e) =>
        e != null &&
        _forwarded.values.any((Set<Element> s) => s.contains(e.baseElement)),
  );

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    super.visitFunctionDeclaration(node);
    _checkParserDeclaration(node.metadata, node.declaredFragment?.element);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    super.visitMethodDeclaration(node);
    _checkParserDeclaration(node.metadata, node.declaredFragment?.element);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    super.visitConstructorDeclaration(node);
    _checkParserDeclaration(node.metadata, node.declaredFragment?.element);
  }

  /// 标了 `@remoteJsonParser` 的声明（别的库的解析回调会把原始 JSON 交给它）：在
  /// 声明处按解析回调查——它的形参是文档，区域、原始 JSON、惰性值的判法与取值入口
  /// 的回调完全相同；扩展成员的 `this` 也是文档。
  void _checkParserDeclaration(
    NodeList<Annotation> metadata,
    ExecutableElement? element,
  ) {
    if (element == null) return;
    Annotation? marker;
    for (final Annotation a in metadata) {
      if (_isParserMarker(a.elementAnnotation)) marker = a;
    }
    if (marker == null) return;
    final TypeSystem? typeSystem = library?.typeSystem;
    final AstNode? root = _declarations[element.baseElement];
    final String? misuse =
        _parserMisuse(element) ??
        (root == null ? 'has no body to check' : null);
    final String? why = misuse != null || root == null || typeSystem == null
        ? null
        : _flow(typeSystem).escapeFrom(root, self: element.baseElement);
    if (misuse == null && why == null) return;
    sites.add(
      RuleSite(
        marker,
        RemoteJsonParse.rawResult,
        misuse != null
            ? '@${RemoteJsonParse.parserAnnotation} on ${element.name}, which '
                  '$misuse; mark a top-level function, static method, '
                  'constructor or extension member instead.'
            : '@${RemoteJsonParse.parserAnnotation} ${element.name}: $why; '
                  'consume it inside (type each field there; copy lazy views '
                  'eagerly with List.of / Map.of, or iterate them there).',
      ),
    );
  }

  /// [element] 是不是 [enclosing]（派生取值入口）转发的回调形参。
  bool _isForwardedCallback(Element? element, ExecutableElement? enclosing) {
    if (element == null || enclosing == null) return false;
    return _forwarded[enclosing.baseElement]?.contains(element.baseElement) ??
        false;
  }

  /// 派生取值入口 → 它转发的回调形参（见类注释）。按不动点算：派生入口的调用也是
  /// 取值入口调用。
  late final Map<ExecutableElement, Set<Element>> _forwarded = () {
    final Map<ExecutableElement, Set<Element>> out =
        <ExecutableElement, Set<Element>>{};
    while (true) {
      final _Forwarding v = _Forwarding(_declarations, (
        ExecutableElement callee,
        Argument a,
      ) {
        if (_isBaseFunnel(callee)) return true;
        final Set<Element>? forwarded = out[callee.baseElement];
        final Element? p = _LazyFlow._declaredParameter(callee, a)?.baseElement;
        return forwarded != null && forwarded.contains(p);
      });
      for (final CompilationUnit u in _units) {
        u.accept(v);
      }
      bool changed = false;
      v.found.forEach((ExecutableElement owner, Set<Element> params) {
        final Set<Element> known = out.putIfAbsent(owner, () => <Element>{});
        final int before = known.length;
        known.addAll(params);
        if (known.length != before) changed = true;
      });
      if (!changed) return out;
    }
  }();

  /// 拆下来的原语（`final read = store.getJsonAsset;`）同样把文档带出边界。
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    super.visitSimpleIdentifier(node);
    final AstNode? parent = node.parent;
    if (parent is MethodInvocation && identical(parent.methodName, node)) {
      return;
    }
    final Element? element = node.element;
    if (element is ExecutableElement && _isRaw(element)) {
      _checkRawUse(node, element);
    }
  }

  void _checkRawUse(Expression node, ExecutableElement element) {
    if (node is MethodInvocation && _handedToParse(node)) return;
    final ExecutableElement? enclosing = _enclosingExecutable(node);
    // 派生取值入口（转发回调的包装）不享有原语豁免。
    if (enclosing != null && (_isRaw(enclosing) || _isBaseFunnel(enclosing))) {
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

  /// 取值入口：登记的入口（[_isBaseFunnel]）与转发解析回调的本库函数（派生入口，
  /// 见类注释）。
  bool _isFunnel(ExecutableElement e) =>
      _isBaseFunnel(e) || _forwarded.containsKey(e.baseElement);

  /// 登记的取值入口：形状边界本身与包着它的几个读 JSON 入口。
  bool _isBaseFunnel(ExecutableElement e) {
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
  /// 名义类（模型类）的字段不在这个类型里：原始 JSON 与惰性值进模型字段都由判据二
  /// （[_LazyFlow]）按数据流追——原始 JSON 从解析回调的文档形参出发。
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
///
/// 只登记**看得到体**的声明：抽象方法 / getter / setter、`external` 声明没有体，实际
/// 执行的是别处（子类、别的库、平台）的实现，不登记，于是和别的库的声明走同一个
/// 「体不可见」出口。生成构造没有体（`X(this.a);`）与重定向 factory（`= Y.b`）的
/// 作用域是整个声明，照常登记；`external` 构造不登记。
abstract final class _Declarations {
  static Map<Element, AstNode> of(List<CompilationUnit> units) {
    final _DeclarationVisitor v = _DeclarationVisitor();
    for (final CompilationUnit u in units) {
      u.accept(v);
    }
    return v.scopes;
  }
}

class _DeclarationVisitor extends _CodeVisitor {
  final Map<Element, AstNode> scopes = <Element, AstNode>{};

  /// 有体（不抽象、不 `external`、体不是空体）才登记。
  static bool _hasBody(ExecutableElement e, FunctionBody body) =>
      !e.isAbstract && !e.isExternal && body is! EmptyFunctionBody;

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final ExecutableElement? e = node.declaredFragment?.element;
    final FunctionBody body = node.functionExpression.body;
    if (e != null && _hasBody(e, body)) scopes[e] = body;
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final ExecutableElement? e = node.declaredFragment?.element;
    if (e != null && _hasBody(e, node.body)) scopes[e] = node.body;
    super.visitMethodDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final ConstructorElement? e = node.declaredFragment?.element;
    if (e != null && !e.isExternal) scopes[e] = node;
    super.visitConstructorDeclaration(node);
  }
}

/// [a] 是不是 `@remoteJsonParser`（[RemoteJsonParse.remoteJsonLibrary] 里的常量）。
bool _isParserMarker(ElementAnnotation? a) {
  final Element? e = a?.element;
  return e is GetterElement &&
      e.name == RemoteJsonParse.parserAnnotation &&
      e.library.uri.toString() == RemoteJsonParse.remoteJsonLibrary;
}

/// `@remoteJsonParser` 只能标在静态分派、看得到体的声明上；不能时返回原因。
/// 可覆写的实例成员在声明处查不到别的库里的覆写，局部函数别的库引用不到。
String? _parserMisuse(ExecutableElement e) {
  if (e.isAbstract || e.isExternal) return 'has no body to check';
  if (e is LocalFunctionElement) return 'is a local function';
  if (!e.isStatic &&
      e is! ConstructorElement &&
      e.enclosingElement is InterfaceElement) {
    return 'is an overridable instance member (overrides are not checked)';
  }
  return null;
}

/// [e] 是不是在声明处按解析回调查过的声明：标了 `@remoteJsonParser`、标得合法，且
/// 声明它的库在规则作用域里（声明处的检查会跑）。原始 JSON 交给它算当场消费。
bool _isRemoteJsonParser(Element? e) {
  final Element? base = e?.baseElement;
  if (base is! ExecutableElement || _parserMisuse(base) != null) return false;
  if (!base.metadata.annotations.any(_isParserMarker)) return false;
  final String path = base.library.firstFragment.source.fullName.replaceAll(
    r'\',
    '/',
  );
  return RemoteJsonParse.ledger.scope.any((String s) => path.contains('/$s'));
}

/// 本库可执行声明表 → 按名字索引的实例成员（[_dispatchTargets] 找覆写用）。
final Expando<Map<String, List<ExecutableElement>>> _instanceMembers =
    Expando<Map<String, List<ExecutableElement>>>();

/// [callee] 实际可能执行的本库声明：静态目标，加上可被覆写的实例成员在本库里的
/// 全部覆写（类是 `final` / `sealed` 还是普通类都一样按本库覆写的并集追；本库外的
/// 覆写看不到，见 [RemoteJsonParseRule] 的边界）。静态目标体不可见（别的库、抽象、
/// `external`）时返回 null——实际执行的是看不到的实现，按「体不可见」处理。
List<ExecutableElement>? _dispatchTargets(
  Map<Element, AstNode> declarations,
  ExecutableElement callee,
) {
  final ExecutableElement e = callee.baseElement;
  if (!declarations.containsKey(e)) return null;
  final Element? container = e.enclosingElement;
  if (e.isStatic || e is ConstructorElement || container is! InterfaceElement) {
    return <ExecutableElement>[e];
  }
  final Map<String, List<ExecutableElement>> byName =
      _instanceMembers[declarations] ??= () {
        final Map<String, List<ExecutableElement>> index =
            <String, List<ExecutableElement>>{};
        for (final Element d in declarations.keys) {
          final String? name = d.name;
          if (d is ExecutableElement && !d.isStatic && name != null) {
            index.putIfAbsent(name, () => <ExecutableElement>[]).add(d);
          }
        }
        return index;
      }();
  final List<ExecutableElement> out = <ExecutableElement>[e];
  for (final ExecutableElement d
      in byName[e.name] ?? const <ExecutableElement>[]) {
    if (identical(d, e) || d.kind != e.kind) continue;
    final Element? owner = d.enclosingElement;
    if (owner is InterfaceElement &&
        owner.allSupertypes.any(
          (InterfaceType s) => s.element.baseElement == container.baseElement,
        )) {
      out.add(d);
    }
  }
  return out;
}

/// 沿数据流追的东西：惰性值的类型 [lazy]；当前表达式是它本身（`carried` 为 false）
/// 还是装着它的值（集合 / 记录字面量、被留住的 `dart:core` 结果）；[raw] 为 true 时
/// 追的是原始 JSON（每一步按静态类型重算，`carried` 恒为 true）。
typedef _Flow = ({DartType? lazy, bool carried, bool raw});

/// 声明签名里的类型怎样引用类型形参（见 [_LazyFlow._coreArgument]）。
enum _Link { none, contents, itself }

/// 解析回调里的逃逸分析（`raw_result` 判据二）。
///
/// **原始 JSON**：解析回调（或标了 `@remoteJsonParser` 的声明）的文档形参、区域里
/// `dart:convert` 新解出的值（见 [producedBy]），以及沿数据流从它们得到、静态类型在
/// 结构上仍含顶层类型（`Object` / `dynamic`；类型形参按上界）的值。
///
/// **惰性值**：之后再用时才去读它背后的数据的值——
/// - `dart:core` 的活视图：`cast` / `castFrom` 的结果，只要有一个目标类型实参比 JSON
///   在那个位置能给出的类型窄（Map 键位 `String`、其余位置 `Object?`；`cast<String,
///   Object?>()` 取值时不会失败，不算惰性——它仍是原始 JSON，按原始 JSON 追）；活视图
///   上的 `cast` / `asMap` 仍是它的视图；
/// - 静态类型在结构上含惰性类型的表达式（函数、`Future` / `Stream`、`Iterator`、不是
///   `List` / `Set` 的 `Iterable`）；
/// - 返回惰性值的本库函数的调用。
///
/// **不变式**：区域（解析回调，以及从它经调用 / 构造 / 拆下来可达的本库可执行声明——
/// 函数、方法（连同本库里的覆写）、构造函数的初始化列表与体）里的每个原始 JSON 值与
/// 惰性值，沿数据流只被当场消费，不流出区域。
///
/// 当场消费 = 作为接收者取成员 / 下标（原始 JSON 取出来仍不收窄的接着追）、被调用、
/// 被 `await`、`for-in` 迭代、展开、字符串插值、比较 / 判型 / 条件；原始 JSON 收窄成
/// 不含顶层类型（`as`、判型提升、隐式向下转型到形参 / 字段 / 返回类型、带类型的模式
/// 变量）；交给 `dart:core` 的调用、且按该成员的**声明签名**不被结果或接收者留住
/// （见 [_coreArgument]）；交给取值入口（它自己的回调另判）。经局部变量、模式变量
/// （原始 JSON）、本库函数 / 构造的形参（含重定向 factory、`super.x` 形参、覆写）、
/// 本库扩展成员的 `this`、交给 `dart:core` 调用的闭包的形参（原始 JSON）、条件 / 括号 /
/// `as` / `!` / `??`、记录 / 集合字面量、被留住的 `dart:core` 结果继续沿数据流追；本库
/// 函数返回它，调用处接着追。其余去向（解析回调 / 嵌套闭包 / 构造的返回值、`yield`、
/// 字段（字段形参、初始化列表、赋值）/ 顶层变量、体不可见的函数 / 构造（原始 JSON 交给
/// 标了 `@remoteJsonParser` 的是消费，SDK 的按签名判，见 [_invisible]）、`dart:core` 以外的调用……）都算流出。
final class _LazyFlow {
  _LazyFlow(
    this._declarations,
    this._units,
    this._typeSystem,
    this._isFunnel,
    this._isBaseFunnel,
    this._isForwarded,
  );

  /// 见 [_Declarations]。
  final Map<Element, AstNode> _declarations;

  /// 本库全部编译单元（找顶层 / `static` 变量的来源）。
  final List<CompilationUnit> _units;
  final TypeSystem _typeSystem;
  final bool Function(ExecutableElement) _isFunnel;
  final bool Function(ExecutableElement) _isBaseFunnel;

  /// 派生取值入口转发的回调形参（调用它 = 交给回调，在派生入口的调用处另判）。
  final bool Function(Element?) _isForwarded;

  static const _Flow _rawJson = (lazy: null, carried: true, raw: true);

  /// 返回惰性值 / 原始 JSON 的本库函数（键的第二项是 [_Flow.raw]）→ 返回的是什么
  /// （不动点迭代里只增不减）。
  final Map<(Element, bool), _Flow> _returnsLazy = <(Element, bool), _Flow>{};

  /// 解析回调的可执行作用域（闭包体，或拆下来的本库声明的作用域）。
  late AstNode _root;

  /// [_root] 是标了 `@remoteJsonParser` 的声明（见 [escapeFrom]）。
  bool _rootIsParser = false;
  final Set<(Expression, bool)> _visited = <(Expression, bool)>{};

  bool isFunnelCall(MethodInvocation node) {
    final Element? callee = node.methodName.element;
    return callee is ExecutableElement && _isFunnel(callee);
  }

  /// 取值入口调用 [node] 的实参 [a] 是不是交给它的解析回调（在那次调用处另判）：
  /// 登记的入口整张实参表都算（文档实参与回调）；派生入口只有它转发的回调形参对应
  /// 的实参算，其余实参（`_putLive(read: () => …)` 这类）是普通代码。
  bool isParseArgument(MethodInvocation node, Argument a) {
    final Element? callee = node.methodName.element;
    if (callee is! ExecutableElement || !_isFunnel(callee)) return false;
    if (_isBaseFunnel(callee)) return true;
    return _isForwarded(_declaredParameter(callee, a));
  }

  /// 取值入口调用 [node] 里不是解析回调的部分（接收者、派生入口的普通实参）。
  void visitNonParseParts(MethodInvocation node, AstVisitor<void> visitor) {
    node.target?.accept(visitor);
    for (final Argument a in node.argumentList.arguments) {
      if (!isParseArgument(node, a)) a.accept(visitor);
    }
  }

  /// 以 [root] 为解析回调的可执行作用域：有原始 JSON / 惰性值流出时返回描述，否则
  /// null。[self] 是标了 `@remoteJsonParser` 的声明本身（扩展成员的 `this` 也是文档）。
  String? escapeFrom(AstNode root, {ExecutableElement? self}) {
    _root = root;
    _rootIsParser = self != null;
    final List<AstNode> region = _region(root);
    final Element? extension = self?.enclosingElement;
    while (true) {
      final int before = _returnsLazy.length;
      _visited.clear();
      final String? fromParameters = _rawIntoParameters(root, _rawJson);
      if (fromParameters != null) return 'raw JSON $fromParameters';
      if (self != null &&
          !self.isStatic &&
          extension is ExtensionElement &&
          _carriesRaw(extension.extendedType)) {
        final String? why = _intoThis(self, null, _rawJson, <Element>{});
        if (why != null) return 'raw JSON this $why';
      }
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

  /// 原始 JSON 交给可执行作用域 [root] 的形参（类型含顶层类型的）：追每个形参，流出
  /// 时返回「形参名 + 去向」。
  String? _rawIntoParameters(AstNode root, _Flow f) {
    for (final FormalParameterElement p in _parametersOf(root)) {
      if (!_carriesRaw(p.type)) continue;
      final String? why = _intoRootParameter(root, p, f);
      if (why != null) return '${p.name} $why';
    }
    return null;
  }

  /// 落进可执行作用域 [root] 的形参 [p]：字段形参 / `super.x` 形参按 [_intoParameter]，
  /// 其余追它在 [root] 里的读取（闭包的形参没有声明表条目，只能这样找）。
  String? _intoRootParameter(AstNode root, FormalParameterElement p, _Flow f) =>
      p is FieldFormalParameterElement || p is SuperFormalParameterElement
      ? _intoParameter(p, f)
      : _readsOf(p, root, f);

  /// 作实参 [argument] 交给被调用的函数值 [function]：它实际可能执行的体
  /// （[functionScopes]）里对应的形参接着追；体不可见的——惰性值流出，原始 JSON 按
  /// [_intoOpaqueFunction] 判。原始 JSON 交给标了 `@remoteJsonParser` 的声明是消费。
  String? _intoInvokedFunction(
    Expression function,
    Argument argument,
    _Flow f,
  ) {
    final List<AstNode> scopes = <AstNode>[];
    final List<Expression> opaque = <Expression>[];
    functionScopes(function, <Object>{}, scopes, opaque, parsersChecked: f.raw);
    for (final AstNode root in scopes) {
      final FormalParameterElement? p = _parameterIn(
        _parametersOf(root),
        argument,
      );
      if (p == null) return 'is passed to $function';
      final String? why = _intoRootParameter(root, p, f);
      if (why != null) return why;
    }
    for (final Expression o in opaque) {
      if (_isForwarded(_tornOff(o))) continue;
      final String? why = f.raw
          ? _intoOpaqueFunction(o, f)
          : 'is passed to $o, whose body is not visible';
      if (why != null) return why;
    }
    return null;
  }

  /// 解析回调的函数值 [callback] 体不可见（别的库的声明拆下来、抽象成员、形参 /
  /// 字段里的函数值）：文档交给它（见 [_intoOpaqueFunction]）。
  String? intoOpaqueCallback(Expression callback) {
    final String? why = _intoOpaqueFunction(callback, _rawJson);
    return why == null ? null : 'raw JSON $why';
  }

  /// 函数值 [value] 实际可能执行的体：看得到体的可执行作用域进 [scopes]——闭包；
  /// 本库声明的函数 / 方法 / 构造函数拆下来（可覆写的实例成员连同本库里的全部覆写，
  /// 见 [_Declarations]）；局部变量、本库顶层 / `static` 变量里的函数值按它的全部来源
  /// （初始化表达式与本库里的全部赋值）展开。[parsersChecked] 时（交给它的只有原始
  /// JSON），标了 `@remoteJsonParser` 的声明在它自己的库里按解析回调查过，两边都不
  /// 进。其余体不可见的函数值（别的库的声明拆下来、抽象 / `external` 成员、形参 /
  /// 实例字段 / getter 里的函数值……）进 [opaque]。
  void functionScopes(
    Expression value,
    Set<Object> seen,
    List<AstNode> scopes,
    List<Expression> opaque, {
    bool parsersChecked = true,
  }) {
    final Expression e = _unwrapFunction(value);
    if (e is FunctionExpression) {
      scopes.add(e.body);
      return;
    }
    final Element? element = _tornOff(e);
    if (element != null && !seen.add(element)) return;
    final Element? base = element?.baseElement;
    if (parsersChecked && _isRemoteJsonParser(base)) return;
    if (base is ExecutableElement) {
      final List<ExecutableElement>? targets = _dispatchTargets(
        _declarations,
        base,
      );
      if (targets != null) {
        for (final ExecutableElement t in targets) {
          scopes.add(_declarations[t]!);
        }
        return;
      }
    }
    final List<Expression>? sources = _variableSources(e, base);
    if (sources != null) {
      for (final Expression source in sources) {
        functionScopes(
          source,
          seen,
          scopes,
          opaque,
          parsersChecked: parsersChecked,
        );
      }
      return;
    }
    opaque.add(e);
  }

  /// [at] 处读到的变量 [variable] 的全部来源；不是看得到来源的变量时 null。局部变量在
  /// 它所在的可执行作用域里找；本库的顶层 / `static` 变量（经合成 getter 读）在本库
  /// 全部编译单元里找，一个来源都没有（别的库、只在别处赋值）按看不到算。
  List<Expression>? _variableSources(Expression at, Element? variable) {
    if (variable is LocalVariableElement) {
      final AstNode? scope = _scopeOf(at);
      if (scope == null) return null;
      final _Sources sources = _Sources(variable);
      scope.accept(sources);
      return sources.found;
    }
    if (variable is GetterElement && variable.isOriginVariable) {
      final Element v = variable.variable.baseElement;
      if (v is FieldElement && !v.isStatic) return null;
      final _Sources sources = _Sources(v);
      for (final CompilationUnit u in _units) {
        u.accept(sources);
      }
      return sources.found.isEmpty ? null : sources.found;
    }
    return null;
  }

  /// 可执行作用域 [root] 的形参（闭包 / 函数 / 方法 / 构造）。
  static List<FormalParameterElement> _parametersOf(AstNode root) {
    final AstNode? parent = root.parent;
    final FormalParameterList? list = switch (root) {
      ConstructorDeclaration() => root.parameters,
      FunctionBody() => switch (parent) {
        FunctionExpression() => parent.parameters,
        MethodDeclaration() => parent.parameters,
        _ => null,
      },
      _ => null,
    };
    return <FormalParameterElement>[
      for (final FormalParameter p
          in list?.parameters ?? const <FormalParameter>[])
        ?p.declaredFragment?.element,
    ];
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

  /// [node] 若是惰性值 / 原始 JSON 的产出者，返回它是什么与从它出发的流。原始 JSON
  /// 的产出者（文档形参之外）：本库函数返回的原始 JSON；`dart:convert` 成员与标了
  /// `@remoteJsonParser` 的声明的调用结果或拆下来的函数值、静态类型含顶层类型的——
  /// JSON 解码（`jsonDecode` / `JsonCodec.decode` / `JsonDecoder.convert`，经 `Codec` /
  /// `Converter` 的同类调用）新造出的原始 JSON（`jsonDecode(jsonEncode(j))` 深拷贝、
  /// 远端字段里再套一层 JSON 文本），标了的 helper 校验形状后交回的原始 JSON；拆下来
  /// 的按「调用它得到原始 JSON」的函数值追。
  List<(String, _Flow)> producedBy(Expression node) {
    final _Flow self = (lazy: node.staticType, carried: false, raw: false);
    if (node is MethodInvocation && _isNarrowingView(node)) {
      return <(String, _Flow)>[
        ('a narrowing cast view (${node.staticType})', self),
      ];
    }
    final List<(String, _Flow)> out = <(String, _Flow)>[];
    final Element? callee = switch (node) {
      MethodInvocation(:final SimpleIdentifier methodName) =>
        methodName.element,
      FunctionExpressionInvocation() => node.element,
      PrefixedIdentifier(:final SimpleIdentifier identifier) =>
        identifier.element,
      PropertyAccess(:final SimpleIdentifier propertyName) =>
        propertyName.element,
      SimpleIdentifier() => node.element,
      InstanceCreationExpression(:final ConstructorName constructorName) =>
        constructorName.element,
      _ => null,
    };
    final bool isCall =
        node is MethodInvocation ||
        node is FunctionExpressionInvocation ||
        node is InstanceCreationExpression;
    final DartType? produced = node.staticType;
    if (callee is ExecutableElement &&
        produced != null &&
        _carriesRaw(produced) &&
        (callee.library.uri.toString() == 'dart:convert' ||
            _isRemoteJsonParser(callee))) {
      final String source = _isRemoteJsonParser(callee)
          ? '@${RemoteJsonParse.parserAnnotation} ${callee.name}'
          : 'dart:convert ${callee.name}';
      out.add((
        isCall
            ? 'raw JSON returned by $source'
            : 'a function returning raw JSON torn off ($source)',
        _rawJson,
      ));
    }
    if (callee is ExecutableElement && (isCall || callee is GetterElement)) {
      for (final ExecutableElement t
          in _dispatchTargets(_declarations, callee) ??
              const <ExecutableElement>[]) {
        for (final bool raw in const <bool>[false, true]) {
          final _Flow? returned = _returnsLazy[(t, raw)];
          if (returned != null) {
            out.add((
              raw
                  ? 'raw JSON returned by ${callee.name}'
                  : 'a lazy value returned by ${callee.name}',
              returned,
            ));
          }
        }
      }
    }
    final DartType? type = node.staticType;
    if (type != null && _lazyType(type) != null) {
      out.add(('a lazy value ($type)', self));
    }
    return out;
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

  /// [e]（原始 JSON、惰性值或装着它的值，见 [_Flow]）的去向：流出区域时返回描述，
  /// 当场消费返回 null。
  String? _follow(Expression e, _Flow f) {
    // 原始 JSON：每一步按当前表达式的静态类型重算——收窄成不含顶层类型就是取值已在
    // 这里做完。
    if (f.raw && !_carriesRaw(e.staticType)) return null;
    if (!_visited.add((e, f.raw))) return null;
    final AstNode? parent = e.parent;
    if (parent == null) return 'flows out';
    final List<DartPattern>? patterns = _scrutinized(parent, e);
    if (patterns != null) {
      return f.raw ? _bound(patterns, f) : 'is bound by a pattern';
    }
    switch (parent) {
      case ParenthesizedExpression() || AsExpression():
        return _follow(parent as Expression, f);
      case PostfixExpression(:final Token operator)
          when operator.type == TokenType.BANG:
        return _follow(parent, f);
      case ConditionalExpression(:final Expression condition):
        return identical(condition, e) ? null : _follow(parent, f);
      case BinaryExpression(:final Token operator):
        // `??` 的值可能就是它；原始 JSON 上的其余运算是动态调用，结果按类型重算。
        return operator.type == TokenType.QUESTION_QUESTION || f.raw
            ? _follow(parent, f)
            : null;
      case PrefixExpression() || PostfixExpression() when f.raw:
        return _follow(parent as Expression, f);
      case FunctionExpressionInvocation(:final Expression function)
          when f.raw && identical(function, e):
        return _follow(parent, f);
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
        return !f.raw &&
                type != null &&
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
        // 作接收者：下标取值当场读；从装着惰性值的集合 / 映射里取出来的元素可能就是它。
        // 作键：按下标运算符的声明签名判（`[]=` 的键随接收者留住）。
        return identical(parent.index, e)
            ? _indexKey(parent, f)
            : _receiver(parent, null, f);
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
          AssertInitializer() ||
          WhenClause():
        return null;
      case ExpressionStatement():
        final DartType? type = e.staticType;
        return !f.raw && type != null && type.isDartAsyncFuture
            ? 'is discarded while still running'
            : null;
      case NamedArgument():
        return _argument(parent, e, f);
      case ArgumentList():
        return _argument(e, e, f);
      case VariableDeclaration():
        final VariableElement? variable = parent.declaredFragment?.element;
        if (variable is LocalVariableElement) {
          return _flowIntoVariable(variable, parent, f);
        }
        if (f.raw && variable != null && !_carriesRaw(variable.type)) {
          return null;
        }
        return 'is stored in ${variable?.name ?? 'a variable'}';
      case AssignmentExpression(:final Expression leftHandSide):
        if (!identical(parent.rightHandSide, e)) return null;
        return _assignedTo(leftHandSide, f, declared: parent.writeType) ??
            _follow(parent, f);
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
        return _followElement(parent, f);
      case ConstructorFieldInitializer(:final SimpleIdentifier fieldName):
        if (!identical(parent.expression, e)) return null;
        final Element? field = fieldName.element;
        if (f.raw && field is FieldElement && !_carriesRaw(field.type)) {
          return null;
        }
        return 'is stored in the field ${fieldName.name}';
      case YieldStatement():
        return 'is yielded';
      case ThrowExpression():
        return 'is thrown';
      default:
        return 'flows into ${parent.runtimeType}';
    }
  }

  static _Flow _carried(_Flow f) => (lazy: f.lazy, carried: true, raw: f.raw);

  /// [e] 是 [parent] 的模式匹配对象时，匹配它的全部模式；否则 null。
  static List<DartPattern>? _scrutinized(AstNode parent, Expression e) =>
      switch (parent) {
        SwitchExpression(:final Expression expression)
            when identical(expression, e) =>
          <DartPattern>[
            for (final SwitchExpressionCase c in parent.cases)
              c.guardedPattern.pattern,
          ],
        SwitchStatement(:final Expression expression)
            when identical(expression, e) =>
          <DartPattern>[
            for (final SwitchMember m in parent.members)
              if (m is SwitchPatternCase) m.guardedPattern.pattern,
          ],
        PatternVariableDeclaration(:final Expression expression)
            when identical(expression, e) =>
          <DartPattern>[parent.pattern],
        PatternAssignment(:final Expression expression)
            when identical(expression, e) =>
          <DartPattern>[parent.pattern],
        IfStatement(:final Expression expression, :final CaseClause? caseClause)
            when caseClause != null && identical(expression, e) =>
          <DartPattern>[caseClause.guardedPattern.pattern],
        IfElement(:final Expression expression, :final CaseClause? caseClause)
            when caseClause != null && identical(expression, e) =>
          <DartPattern>[caseClause.guardedPattern.pattern],
        _ => null,
      };

  /// 原始 JSON 被 [patterns] 匹配：追每个模式变量（带类型的模式变量收窄即消费）。
  String? _bound(List<DartPattern> patterns, _Flow f) {
    final _PatternVariables variables = _PatternVariables();
    for (final DartPattern p in patterns) {
      p.accept(variables);
    }
    for (final (AstNode at, Element? variable) in variables.found) {
      final Element? v = variable?.baseElement;
      final String? why = switch (v) {
        final LocalVariableElement l => _flowIntoVariable(l, at, f),
        final FormalParameterElement p => switch (_scopeOf(at)) {
          final AstNode scope => _readsOf(p, scope, f),
          null => 'is bound by a pattern into ${p.name}',
        },
        _ => 'is bound by a pattern into ${v?.name}',
      };
      if (why != null) return why;
    }
    return null;
  }

  /// 集合元素 / 记录具名字段 [element] 里的值：随它所在的字面量继续追（装着它）。
  String? _followElement(AstNode element, _Flow f) {
    for (AstNode? n = element.parent; n != null; n = n.parent) {
      if (n is ListLiteral || n is SetOrMapLiteral || n is RecordLiteral) {
        return _follow(n as Expression, _carried(f));
      }
    }
    return 'flows into ${element.runtimeType}';
  }

  /// `for-in` 迭代装着它的集合：循环变量可能就是它。
  String? _iterated(ForEachParts parts, _Flow f) {
    final _Flow element = (lazy: f.lazy, carried: f.raw, raw: f.raw);
    return switch (parts) {
      ForEachPartsWithDeclaration(:final DeclaredIdentifier loopVariable) =>
        switch (loopVariable.declaredFragment?.element) {
          final LocalVariableElement v => _flowIntoVariable(v, parts, element),
          _ => 'is iterated into ${loopVariable.name.lexeme}',
        },
      ForEachPartsWithIdentifier(:final SimpleIdentifier identifier) =>
        _assignedTo(identifier, element, declared: identifier.staticType),
      ForEachPartsWithPattern() => 'is bound by a pattern',
    };
  }

  /// 作接收者取成员 / 下标（[member] 为 null 即下标）。
  ///
  /// 扩展成员：接收者就是它的 `this`——非 SDK 的扩展追 `this` 的去向（本库的进体，
  /// 别的库的按体不可见判）；SDK 的扩展（`dart:collection` 的 `nonNulls` 等）与 SDK
  /// 实例成员同一判法，接着走下面几条。原始 JSON：取出来的东西按类型重算接着追；交给成员的闭包，形参接着追
  /// （`entries` / `forEach` / `map` 的回调拿到的就是原始 JSON 的一部分）。装着惰性值
  /// 的值（字面量、被留住的 `dart:core` 结果、记录）：取出来的东西类型上装得下它（或
  /// 就是它）就接着追。惰性值本身：活视图上的 `cast` / `asMap` 仍是它的视图，接着追；
  /// 其余当场消费（成员结果若仍惰性，按自己的类型另判）。
  String? _receiver(Expression access, Element? member, _Flow f) {
    if (member is ExecutableElement &&
        member.enclosingElement is ExtensionElement &&
        !member.library.isInSdk) {
      return _intoThis(member.baseElement, access, f, <Element>{});
    }
    if (f.raw) {
      return _follow(access, f) ??
          (access is MethodInvocation
              ? _intoFunctionArguments(access.argumentList, f)
              : null);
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
        return _follow(access, (lazy: lazy, carried: false, raw: false));
      }
      return null;
    }
    if (_isCoreView(member, viewsOnly: true)) return _follow(access, f);
    return null;
  }

  /// 扩展成员 [member] 的 `this`（[access] 处的接收者）：本库声明的追它在体里的每次
  /// 使用（显式 `this`、隐式 `this` 调同一扩展的成员）；体不可见按 [_invisible] 判。
  String? _intoThis(
    ExecutableElement member,
    Expression? access,
    _Flow f,
    Set<Element> seen,
  ) {
    if (!seen.add(member)) return null;
    final AstNode? scope = _declarations[member];
    if (scope == null) return _invisible(member, null, access, null, f);
    final _ThisUses uses = _ThisUses(member.enclosingElement);
    scope.accept(uses);
    for (final ThisExpression t in uses.explicit) {
      final String? why = _follow(t, f);
      if (why != null) return why;
    }
    for (final ExecutableElement other in uses.implicit) {
      final String? why = _intoThis(other, null, f, seen);
      if (why != null) return why;
    }
    return null;
  }

  /// [e] 作调用实参 [argument]。
  String? _argument(Argument argument, Expression e, _Flow f) {
    final AstNode? list = argument.parent;
    final AstNode? invocation = list?.parent;
    final Element? callee = switch (invocation) {
      MethodInvocation(:final SimpleIdentifier methodName) =>
        methodName.element,
      InstanceCreationExpression(:final ConstructorName constructorName) =>
        constructorName.element,
      FunctionExpressionInvocation() =>
        invocation.element ?? _tornOff(invocation.function),
      DotShorthandConstructorInvocation() => invocation.element,
      DotShorthandInvocation(:final SimpleIdentifier memberName) =>
        memberName.element,
      // 初始化列表里的 `super(...)` / `this(...)`。
      SuperConstructorInvocation() => invocation.element,
      RedirectingConstructorInvocation() => invocation.element,
      _ => null,
    };
    // 调用派生取值入口转发的回调形参 = 交给回调（在派生入口的调用处另判）。
    if (_isForwarded(callee)) return null;
    // 调用函数值（局部 / 顶层 / static 变量、形参、字段里的函数）：交给它实际可能
    // 执行的体。
    if (invocation is FunctionExpressionInvocation &&
        invocation.element == null) {
      return _intoInvokedFunction(invocation.function, argument, f);
    }
    if (callee is! ExecutableElement || invocation == null) {
      return 'is passed to code the rule cannot see';
    }
    if (_isFunnel(callee)) return null;
    final ExecutableElement base = callee.baseElement;
    if (base.library.isDartCore && invocation is Expression) {
      if (!f.carried && _isCoreView(base, viewsOnly: true)) {
        return _follow(invocation, f);
      }
      return _coreArgument(invocation, base, argument, f) ??
          (f.raw ? _intoFunctionArguments(_argumentsOf(invocation), f) : null);
    }
    return _intoCallee(base, argument, invocation, f);
  }

  /// 交给本库可执行声明 [callee] 的实参：追到它声明处的形参。重定向 factory
  /// （`factory X.a(v) = Y.b;`）把实参原样转给目标构造，接着追目标；可覆写的实例成员
  /// 追本库里全部覆写的形参（见 [_dispatchTargets]）；体不可见按 [_invisible] 判。
  /// 原始 JSON 交给标了 `@remoteJsonParser` 的声明是消费（它在声明处按解析回调查）。
  /// [argument] 为 null 时是下标运算符（`[]` / `[]=`）的键，对应第一个形参。
  String? _intoCallee(
    ExecutableElement callee,
    Argument? argument,
    AstNode invocation,
    _Flow f,
  ) {
    if (f.raw && _isRemoteJsonParser(callee)) return null;
    FormalParameterElement? parameterOf(ExecutableElement t) => argument == null
        ? t.formalParameters.firstOrNull
        : _declaredParameter(t, argument);
    ExecutableElement target = callee;
    final Set<Element> seen = <Element>{target};
    while (true) {
      final AstNode? scope = _declarations[target];
      final ConstructorElement? redirect = scope is ConstructorDeclaration
          ? scope.redirectedConstructor?.element?.baseElement
          : null;
      if (redirect == null) break;
      if (!seen.add(redirect)) return 'is passed around a redirect cycle';
      target = redirect;
    }
    final List<ExecutableElement>? targets = _dispatchTargets(
      _declarations,
      target,
    );
    if (targets == null) {
      return _invisible(target, parameterOf(target), invocation, argument, f);
    }
    for (final ExecutableElement t in targets) {
      final FormalParameterElement? parameter = parameterOf(t);
      if (parameter == null) return 'is passed to ${t.name}';
      final String? why = _intoParameter(parameter, f);
      if (why != null) return why;
    }
    return null;
  }

  /// 交给体不可见的 [callee]（别的库、抽象 / `external`）：惰性值一律流出。原始 JSON：
  /// 接收它的形参 [parameter] 不含顶层类型就是在调用处定型（消费）；否则——
  /// - SDK 以外的声明：标了 `@remoteJsonParser`（在它自己的库里按解析回调查过，见
  ///   [_isRemoteJsonParser]）是消费，没标的算流出——它体内拿原始 JSON 造出的惰性值
  ///   （收窄的 `cast` 视图进 `List<int>` 字段）在这里看不到；
  /// - SDK 声明按**声明签名**判：看它能被留在哪——调用结果（构造即所属类）、实例
  ///   成员的接收者、其余非函数实参——这些类型连同名义类的实例字段能装下原始 JSON
  ///   （[_canHoldRaw]）就算流出；函数实参会拿到它，按 [_intoFunctionArguments] 接着判。
  String? _invisible(
    ExecutableElement callee,
    FormalParameterElement? parameter,
    AstNode? invocation,
    Argument? argument,
    _Flow f,
  ) {
    final String what = _qualifiedName(callee);
    if (!f.raw) return 'is passed to $what, whose body is not visible';
    if (parameter != null && !_carriesRaw(parameter.type)) return null;
    if (!callee.library.isInSdk) {
      return _isRemoteJsonParser(callee)
          ? null
          : 'is passed to $what, whose body is not visible here (mark it '
                '@${RemoteJsonParse.parserAnnotation} so its own library '
                'checks it)';
    }
    final Element? container = callee.enclosingElement;
    final DartType? self = switch (container) {
      InterfaceElement() => container.thisType,
      _ => null,
    };
    final DartType? result = switch (invocation) {
      SuperConstructorInvocation() ||
      RedirectingConstructorInvocation() => self,
      Expression() => invocation.staticType,
      _ => callee is ConstructorElement ? self : callee.returnType,
    };
    final Expression? receiver = switch (invocation) {
      MethodInvocation() => invocation.realTarget,
      PropertyAccess() => invocation.realTarget,
      PrefixedIdentifier() => invocation.prefix,
      IndexExpression() => invocation.realTarget,
      _ => null,
    };
    final ArgumentList? arguments = _argumentsOf(invocation);
    // SDK 实例成员可能把它存进接收者（扩展成员的接收者就是它自己，不算）。接收者的
    // 运行时类型可能是看不到的子类 / 实现、字段多于静态类型，除 SDK 类型外一律按能
    // 留住算。
    final DartType? holder =
        container is InterfaceElement &&
            !callee.isStatic &&
            callee is! ConstructorElement
        ? receiver?.staticType ?? self
        : null;
    if (holder is InterfaceType && !holder.element.library.isInSdk) {
      return 'is passed to $what, whose body is not visible, and its '
          'receiver ($holder) may keep it';
    }
    final List<DartType> holders = <DartType>[
      ?result,
      ?holder,
      for (final Argument a in arguments?.arguments ?? const <Argument>[])
        if (!identical(a, argument) &&
            a.argumentExpression.staticType is! FunctionType)
          ?a.argumentExpression.staticType,
    ];
    for (final DartType t in holders) {
      if (_canHoldRaw(t, <Element>{})) {
        return 'is passed to $what, whose body is not visible, and $t can '
            'hold it';
      }
    }
    return _intoFunctionArguments(arguments, f);
  }

  /// [e] 带所属类型的名字（`X.fromJson`、未具名构造是 `X`）。
  static String _qualifiedName(ExecutableElement e) {
    final Element? owner = e.enclosingElement;
    final String? name = e.name;
    final String member = name == null || name.isEmpty || name == 'new'
        ? ''
        : name;
    if (owner is InstanceElement && owner.name != null) {
      return member.isEmpty ? '${owner.name}' : '${owner.name}.$member';
    }
    return member;
  }

  /// [invocation] 的实参表。
  static ArgumentList? _argumentsOf(AstNode? invocation) =>
      switch (invocation) {
        MethodInvocation() => invocation.argumentList,
        InstanceCreationExpression() => invocation.argumentList,
        FunctionExpressionInvocation() => invocation.argumentList,
        DotShorthandConstructorInvocation() => invocation.argumentList,
        DotShorthandInvocation() => invocation.argumentList,
        SuperConstructorInvocation() => invocation.argumentList,
        RedirectingConstructorInvocation() => invocation.argumentList,
        _ => null,
      };

  /// 原始 JSON 会被交给 [arguments] 里的函数值（`dart:core` 的 `map` / `forEach`
  /// 回调、体不可见的 helper 的回调）：每个函数值按 [_intoFunctionValue] 接着判。
  String? _intoFunctionArguments(ArgumentList? arguments, _Flow f) {
    for (final Argument a in arguments?.arguments ?? const <Argument>[]) {
      final String? why = _intoFunctionValue(a.argumentExpression, f);
      if (why != null) return why;
    }
    return null;
  }

  /// 原始 JSON 交给函数值 [value]：它实际可能执行的体（[functionScopes]——闭包、本库
  /// 声明连同覆写、局部 / 顶层 / `static` 变量里的函数值的全部来源）追形参（类型含
  /// 顶层类型的）的去向；体不可见的按 [_intoOpaqueFunction] 判。交给取值入口、派生
  /// 入口转发的回调形参是消费（另判）。
  String? _intoFunctionValue(Expression value, _Flow f) {
    if (value.staticType is! FunctionType) return null;
    final Element? element = _tornOff(_unwrapFunction(value))?.baseElement;
    if (element is ExecutableElement && _isFunnel(element)) return null;
    final List<AstNode> scopes = <AstNode>[];
    final List<Expression> opaque = <Expression>[];
    functionScopes(value, <Object>{}, scopes, opaque);
    for (final AstNode root in scopes) {
      final String? why = _rawIntoParameters(root, f);
      if (why != null) return why;
    }
    for (final Expression o in opaque) {
      if (_isForwarded(_tornOff(o))) continue;
      final String? why = _intoOpaqueFunction(o, f);
      if (why != null) return why;
    }
    return null;
  }

  /// 原始 JSON 交给体不可见的函数值 [fn]：接收它的形参都不含顶层类型就是在调用处
  /// 定型（按静态函数类型）；否则——
  /// - 不是 SDK 声明拆下来的（别的库的声明、抽象成员、形参 / 实例字段 / getter 里的
  ///   函数值）：标了 `@remoteJsonParser` 的声明是消费，其余算流出（体内造出的惰性值
  ///   看不到，同 [_invisible]）；
  /// - SDK 声明拆下来的：返回类型、实例方法拆下来时的接收者能装下原始 JSON
  ///   （[_canHoldRaw]）就算流出。
  String? _intoOpaqueFunction(Expression fn, _Flow f) {
    final DartType? type = fn.staticType;
    if (type is! FunctionType) return null;
    if (!type.formalParameters.any(
      (FormalParameterElement p) => _carriesRaw(p.type),
    )) {
      return null;
    }
    final Element? element = _tornOff(fn);
    final Element? declared = element?.baseElement;
    if (declared is! ExecutableElement || !declared.library.isInSdk) {
      return _isRemoteJsonParser(declared)
          ? null
          : 'is handed to $fn, whose body is not visible here (mark the '
                'declaration @${RemoteJsonParse.parserAnnotation} so its own '
                'library checks it)';
    }
    final Expression? target = switch (fn) {
      PropertyAccess() => fn.realTarget,
      PrefixedIdentifier() => fn.prefix,
      _ => null,
    };
    final Element? container = element?.enclosingElement;
    final DartType? receiver =
        element is MethodElement &&
            !element.isStatic &&
            container is InterfaceElement
        ? target?.staticType ?? container.thisType
        : null;
    // 实例方法拆下来带着接收者：SDK 以外的接收者按能留住算（同 [_invisible]）。
    if (receiver is InterfaceType && !receiver.element.library.isInSdk) {
      return 'is handed to $fn, whose body is not visible, and its receiver '
          '($receiver) may keep it';
    }
    for (final DartType t in <DartType>[type.returnType, ?receiver]) {
      if (_canHoldRaw(t, <Element>{})) {
        return 'is handed to $fn, whose body is not visible, and $t can hold '
            'it';
      }
    }
    return null;
  }

  /// 函数值表达式去掉括号 / `as` / 显式类型实参（`f<int>`）。
  static Expression _unwrapFunction(Expression value) {
    Expression e = value;
    while (true) {
      switch (e) {
        case ParenthesizedExpression(:final Expression expression) ||
            AsExpression(:final Expression expression) ||
            FunctionReference(function: final Expression expression):
          e = expression;
        default:
          return e;
      }
    }
  }

  /// 拆下来的函数值 [e] 解析到的元素（标识符、成员、构造）。
  static Element? _tornOff(Expression? e) => switch (e) {
    Identifier() => e.element,
    PropertyAccess(:final SimpleIdentifier propertyName) =>
      propertyName.element,
    ConstructorReference(:final ConstructorName constructorName) =>
      constructorName.element,
    FunctionReference(:final Expression function) => _tornOff(function),
    _ => null,
  };

  /// 落进形参 [parameter] 的值：字段形参（`this.x`）存进字段（原始 JSON 落进不含顶层
  /// 类型的字段是隐式定型，消费）；`super.x` 形参转给父类构造对应的形参；其余追它在
  /// 所属可执行作用域里的全部读取。
  String? _intoParameter(FormalParameterElement parameter, _Flow f) {
    FormalParameterElement p = parameter.baseElement;
    final Set<Element> seen = <Element>{};
    while (seen.add(p)) {
      if (p is FieldFormalParameterElement) {
        if (f.raw && !_carriesRaw(p.type)) return null;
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
        return owner is ExecutableElement
            ? _invisible(owner, p, null, null, f)
            : 'is passed to ${owner?.name}, whose body is not visible';
      }
      return _readsOf(p, scope, f);
    }
    return 'is passed around a super-parameter cycle';
  }

  /// 交给 `dart:core` 调用 [invocation]（成员声明 [base]）的实参 [argument]：按成员的
  /// **声明签名**判它被不被留住，不看这次调用的类型实参。
  ///
  /// 声明处形参的类型（在泛型声明上）若就是被调成员的某个类型形参（`add(E)`、
  /// `MapEntry(K, V)`），或是顶层的 `dynamic`，实参本身被留住；若只在里层引用类型
  /// 形参（`addAll(Iterable<E>)`、`List.of(Iterable<E>)`、`Map.addAll(Map<K, V>)`；
  /// `List.from(Iterable<dynamic>)` 的 `dynamic` 也在里层），被留住的是实参里装的
  /// 东西——实参装着惰性值（或是原始 JSON）时才算留住，实参就是惰性值时它被当场
  /// 遍历拷贝（消费）。不引用类型形参（`contains(Object?)`、`remove(Object?)`）不留住。
  /// 留在哪：返回类型引用该类型形参（构造函数即所属类）就随结果继续追；是接收者类的
  /// 类型形参、且是实例成员，就随接收者继续追。保守处：`indexOf(E)` 这类按签名也算
  /// 留住。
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
    return _coreKeeps(
      invocation,
      switch (invocation) {
        MethodInvocation() => invocation.realTarget,
        _ => null,
      },
      base,
      parameter,
      f,
    );
  }

  /// 作下标运算符 [access] 的键：读（`[]`）还是写（`[]=`——赋值、复合赋值、`++` /
  /// `--` 的左侧）按解析到的运算符声明判。`dart:core` 的按声明签名（[_coreKeeps]：
  /// `Map.[]=(K key, V value)` 的键随接收者留住，`Map.[](Object? key)` 不留住）；
  /// 别的运算符按 [_intoCallee]（本库的追形参，体不可见按 [_invisible]）。动态接收者
  /// 解析不到运算符：写进去按流出算，读当场消费。
  String? _indexKey(IndexExpression access, _Flow f) {
    final AstNode? p = access.parent;
    final bool write = switch (p) {
      AssignmentExpression(:final Expression leftHandSide) => identical(
        leftHandSide,
        access,
      ),
      PrefixExpression(:final Expression operand) ||
      PostfixExpression(:final Expression operand) =>
        identical(operand, access) &&
            (p as CompoundAssignmentExpression).writeElement != null,
      _ => false,
    };
    final Element? op = write
        ? (p! as CompoundAssignmentExpression).writeElement
        : access.element;
    if (op is! MethodElement) {
      return write ? 'is used as a key the rule cannot resolve' : null;
    }
    final MethodElement base = op.baseElement;
    if (base.library.isDartCore) {
      final FormalParameterElement? key = base.formalParameters.firstOrNull;
      if (key == null) return null;
      return _coreKeeps(write ? null : access, access.realTarget, base, key, f);
    }
    return _intoCallee(base, null, access, f);
  }

  /// [_coreArgument] 的判法：交给 `dart:core` 成员 [base] 的形参 [parameter] 的值被不
  /// 被调用结果 [result] / 接收者 [receiver] 留住（见 [_coreArgument]）。
  String? _coreKeeps(
    Expression? result,
    Expression? receiver,
    ExecutableElement base,
    FormalParameterElement parameter,
    _Flow f,
  ) {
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
    if (result != null &&
        keeps(_linkOf(parameter.type, all)) &&
        (base is ConstructorElement ||
            _linkOf(base.returnType, all) != _Link.none)) {
      final String? why = _follow(result, _carried(f));
      if (why != null) return why;
    }
    if (receiver != null &&
        !base.isStatic &&
        base is! ConstructorElement &&
        keeps(_linkOf(parameter.type, own))) {
      // cascade（`<Object?>[]..add(v)`）的接收者就是整个 cascade 的值，随它继续追。
      final AstNode? cascade = receiver.parent;
      if (cascade is CascadeExpression && identical(cascade.target, receiver)) {
        return _follow(receiver, _carried(f));
      }
      return _assignedTo(receiver, _carried(f), declared: receiver.staticType);
    }
    return null;
  }

  /// [t] 怎样引用 [params] 里的类型形参：就是它（或 `dynamic`）、只在里层、不引用。
  ///
  /// 函数类型只看返回类型：类型形参出现在函数的形参里（`map(T f(E e))` 的 `E`）是
  /// 成员把自己的元素**交给**这个函数，不是把函数存进去；返回类型里的（`T`）是函数的
  /// 产出落进结果 / 接收者，按「里层」算。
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
      FunctionType() => <DartType>[t.returnType],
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

  /// 落进 [target]：局部变量 / 形参（或它的下标）就追它的全部读取；否则流出——原始
  /// JSON 落进声明类型 [declared] 不含顶层类型的位置是隐式定型（消费）。返回 null 表示
  /// 当场消费（含 [target] 是局部的且读取都当场消费）。
  String? _assignedTo(Expression target, _Flow f, {DartType? declared}) {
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
    if (f.raw && declared != null && !_carriesRaw(declared)) return null;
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

  /// [body] 所属函数的返回类型。
  static DartType? _returnTypeOf(FunctionBody body) {
    final AstNode? owner = body.parent;
    return switch (owner) {
      FunctionExpression() => owner.declaredFragment?.element.returnType,
      MethodDeclaration() => owner.declaredFragment?.element.returnType,
      ConstructorDeclaration() => owner.declaredFragment?.element.returnType,
      _ => null,
    };
  }

  /// 被 `return` / 表达式体返回。原始 JSON 返回到不含顶层类型的返回类型是隐式定型
  /// （消费）；嵌套闭包交给 `dart:core` 调用时，它返回的原始 JSON 随那次调用的结果接着
  /// 追（按类型重算）。
  String? _returned(AstNode at, _Flow f) {
    final FunctionBody? body = at is FunctionBody
        ? at
        : at.thisOrAncestorOfType<FunctionBody>();
    if (body == null) return 'is returned';
    if (f.raw && !_carriesRaw(_returnTypeOf(body))) return null;
    final AstNode? owner = body.parent;
    if (identical(body, _root) || identical(owner, _root)) {
      // 标了 `@remoteJsonParser` 的声明可以交回原始 JSON（校验形状后原样返回的
      // helper）：调用处把结果当原始 JSON 接着追（见 [producedBy]）。
      return f.raw && _rootIsParser
          ? null
          : 'is returned from the parse callback';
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
      _returnsLazy.putIfAbsent((declared, f.raw), () => f);
      return null;
    }
    if (f.raw && owner is FunctionExpression) {
      final AstNode? argument = owner.parent is NamedArgument
          ? owner.parent
          : owner;
      final AstNode? list = argument?.parent;
      final AstNode? invocation = list?.parent;
      final Element? callee = switch (invocation) {
        MethodInvocation(:final SimpleIdentifier methodName) =>
          methodName.element,
        InstanceCreationExpression(:final ConstructorName constructorName) =>
          constructorName.element,
        _ => null,
      };
      if (list is ArgumentList &&
          invocation is Expression &&
          callee != null &&
          callee.library?.isDartCore == true) {
        return _follow(invocation, f);
      }
    }
    return 'is returned from a nested closure';
  }

  /// [argument] 对应的**声明处**形参（具名按名字、位置按序号）。
  static FormalParameterElement? _declaredParameter(
    ExecutableElement callee,
    Argument argument,
  ) => _parameterIn(callee.formalParameters, argument);

  /// [params] 里与 [argument] 对应的形参（具名按名字、位置按序号）。
  static FormalParameterElement? _parameterIn(
    List<FormalParameterElement> params,
    Argument argument,
  ) {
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

  /// [t] 在结构上（穿过记录字段、全部类型实参、函数返回类型）含顶层类型
  /// （`Object` / `dynamic`；类型形参按上界）——这样的值可能就是 / 装着原始 JSON。
  /// 类型未知（null）按含算。`Null` / `void` / `Never` 不算。
  static bool _carriesRaw(DartType? t, [Set<Element>? bounds]) {
    if (t == null || t is DynamicType || t is InvalidType) return true;
    if (t.isDartCoreObject) return true;
    // F 界（`T extends Node<T>`）按上界展开时防环。
    final Set<Element> seen = bounds ?? <Element>{};
    bool carries(DartType u) => _carriesRaw(u, seen);
    return switch (t) {
      TypeParameterType(:final DartType bound) =>
        seen.add(t.element.baseElement) && carries(bound),
      RecordType() =>
        t.positionalFields.any(
              (RecordTypePositionalField f) => carries(f.type),
            ) ||
            t.namedFields.any((RecordTypeNamedField f) => carries(f.type)),
      FunctionType() => carries(t.returnType),
      InterfaceType() => t.typeArguments.any(carries),
      _ => false,
    };
  }

  /// [t] 的值能不能装下原始 JSON：结构上含顶层类型（[_carriesRaw]），或是函数（可能
  /// 捕获），或是 SDK 以外的名义类、它（连同超类型）的实例字段——包括抽象 getter——
  /// 按类型实参代换后能装下（传递地查，[seen] 防环）。原始 JSON 只能存进声明类型装得下
  /// 它的位置，而装得下 `Map<String, dynamic>` / `List<dynamic>` 的类型都含顶层类型。
  static bool _canHoldRaw(DartType t, Set<Element> seen) {
    if (_carriesRaw(t)) return true;
    switch (t) {
      case FunctionType():
        return true;
      case RecordType():
        return t.positionalFields.any(
              (RecordTypePositionalField f) => _canHoldRaw(f.type, seen),
            ) ||
            t.namedFields.any(
              (RecordTypeNamedField f) => _canHoldRaw(f.type, seen),
            );
      case InterfaceType():
        if (t.typeArguments.any((DartType a) => _canHoldRaw(a, seen))) {
          return true;
        }
        if (t.element.library.isInSdk || !seen.add(t.element.baseElement)) {
          return false;
        }
        for (final InterfaceType s in <InterfaceType>[t, ...t.allSupertypes]) {
          if (s.element.library.isInSdk) continue;
          for (final GetterElement g in s.getters) {
            if (g.isStatic || !(g.isOriginVariable || g.isAbstract)) continue;
            if (_canHoldRaw(g.returnType, seen)) return true;
          }
        }
        return false;
      default:
        return false;
    }
  }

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

/// 区域里的惰性值与文档形参以外的原始 JSON 产出者（见 [_LazyFlow.producedBy]；只取
/// 「值」位置的表达式：不取被调用的方法名、成员名、声明本身）。
class _Producers extends GeneralizingAstVisitor<void> {
  _Producers(this.flow);

  final _LazyFlow flow;
  final List<(Expression, String, _Flow)> found =
      <(Expression, String, _Flow)>[];

  @override
  void visitAnnotation(Annotation node) {}

  @override
  void visitComment(Comment node) {}

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // 局部函数声明本身不是值；体照常扫（体若可达，也会作为区域里的函数体再扫）。
    node.functionExpression.body.accept(this);
  }

  @override
  void visitNode(AstNode node) {
    if (node is Expression && _isValue(node)) {
      for (final (String what, _Flow f) in flow.producedBy(node)) {
        found.add((node, what, f));
      }
    }
    // 交给取值入口的解析回调在那次调用处另判，这里不进去。
    if (node is MethodInvocation && flow.isFunnelCall(node)) {
      flow.visitNonParseParts(node, this);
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
/// `this(...)`、重定向 factory 的目标、隐式调用的父类构造；可覆写的实例成员连同本库
/// 里的覆写）的作用域。交给取值入口的实参（它自己的解析回调）不算这个回调可达——那次
/// 调用处另判；标了 `@remoteJsonParser` 的声明也不算——它在声明处按解析回调查。
class _References extends _CodeVisitor {
  _References(this.declarations, this.flow);

  final Map<Element, AstNode> declarations;
  final _LazyFlow flow;
  final List<AstNode> scopes = <AstNode>[];

  void _add(Element? element) {
    final Element? base = element?.baseElement;
    // 标了 `@remoteJsonParser` 的声明是自己的区域根，在声明处查。
    if (base is! ExecutableElement || _isRemoteJsonParser(base)) return;
    for (final ExecutableElement t
        in _dispatchTargets(declarations, base) ??
            const <ExecutableElement>[]) {
      scopes.add(declarations[t]!);
    }
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (flow.isFunnelCall(node)) {
      flow.visitNonParseParts(node, this);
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

/// 派生取值入口（见 [RemoteJsonParseRule]）：本库可执行声明的函数形参，被直接交给
/// 取值入口当回调，或在交给取值入口的闭包里被调用。
class _Forwarding extends _CodeVisitor {
  _Forwarding(this.declarations, this.isParseArgument);

  final Map<Element, AstNode> declarations;

  /// 交给 [callee] 的实参是不是它的解析回调（登记的入口全部实参；派生入口只有它
  /// 转发的回调形参对应的实参）。
  final bool Function(ExecutableElement callee, Argument a) isParseArgument;
  final Map<ExecutableElement, Set<Element>> found =
      <ExecutableElement, Set<Element>>{};

  void _note(Element? element) {
    final Element? p = element?.baseElement;
    if (p is! FormalParameterElement || p.type is! FunctionType) return;
    final Element? owner = p.enclosingElement?.baseElement;
    if (owner is ExecutableElement && declarations.containsKey(owner)) {
      found.putIfAbsent(owner, () => <Element>{}).add(p);
    }
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Element? callee = node.methodName.element;
    if (callee is ExecutableElement) {
      for (final Argument a in node.argumentList.arguments) {
        if (!isParseArgument(callee, a)) continue;
        final Expression e = _LazyFlow._unwrapFunction(a.argumentExpression);
        if (e is FunctionExpression) {
          final _Invoked invoked = _Invoked();
          e.body.accept(invoked);
          invoked.found.forEach(_note);
        } else if (e.staticType is FunctionType) {
          _note(_LazyFlow._tornOff(e));
        }
      }
    }
    super.visitMethodInvocation(node);
  }
}

/// 被直接调用的函数值（`f(x)`）解析到的元素。
class _Invoked extends _CodeVisitor {
  final List<Element?> found = <Element?>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null) found.add(node.methodName.element);
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    found.add(_LazyFlow._tornOff(node.function));
    super.visitFunctionExpressionInvocation(node);
  }
}

/// 模式里绑定的变量（声明的、赋值给已有变量的）。
class _PatternVariables extends _CodeVisitor {
  final List<(AstNode, Element?)> found = <(AstNode, Element?)>[];

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    found.add((node, node.declaredFragment?.element));
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    found.add((node, node.element));
    super.visitAssignedVariablePattern(node);
  }
}

/// 扩展成员体里 `this` 的使用：显式 `this`，与隐式 `this` 调用同一扩展的实例成员。
class _ThisUses extends _CodeVisitor {
  _ThisUses(this.extension);

  final Element? extension;
  final List<ThisExpression> explicit = <ThisExpression>[];
  final Set<ExecutableElement> implicit = <ExecutableElement>{};

  @override
  void visitThisExpression(ThisExpression node) {
    explicit.add(node);
    super.visitThisExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? e = node.element?.baseElement;
    if (e is ExecutableElement &&
        !e.isStatic &&
        e.enclosingElement == extension &&
        _implicitThis(node)) {
      implicit.add(e);
    }
    super.visitSimpleIdentifier(node);
  }

  static bool _implicitThis(SimpleIdentifier node) {
    final AstNode? p = node.parent;
    return switch (p) {
      MethodInvocation() => !identical(p.methodName, node) || p.target == null,
      PropertyAccess() => !identical(p.propertyName, node),
      PrefixedIdentifier() => !identical(p.identifier, node),
      _ => true,
    };
  }
}

/// [variable] 的读取（不含赋值左侧）。
class _Reads extends _CodeVisitor {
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

/// 变量（局部变量、顶层 / `static` 变量）的全部来源：初始化表达式与赋值右值
/// （顶层 / `static` 变量的赋值写的是它的合成 setter）。
class _Sources extends _CodeVisitor {
  _Sources(this.variable);

  final Element variable;
  final List<Expression> found = <Expression>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (init != null &&
        node.declaredFragment?.element.baseElement == variable) {
      found.add(init);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Element? written = node.writeElement?.baseElement;
    if (written == variable ||
        (written is SetterElement &&
            written.variable.baseElement == variable)) {
      found.add(node.rightHandSide);
    }
    super.visitAssignmentExpression(node);
  }
}
