import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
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
/// 按已解析元素判两件事：
///
/// - `raw_escape`：远端 JSON **原语**的结果只能直接交给 `parseRemoteJson` 的文档实参
///   （中间只许 `await` / 括号），或出现在原语自己的实现（覆写同名原语的方法、原语函数
///   本身）与取值入口的实现里。原语 = `SyncAssetStore.getJsonAsset`（及各后端覆写）、
///   `SyncBackendFileTrioMixin.readJsonById`（及覆写），以及互联 host 后端库里
///   `dart:convert` 的 JSON 解码与 `_decodeRemoteJson`。消费方读 JSON 资产走
///   `SyncAssetJson.readJsonAsset`。
/// - `raw_result`：取值入口（`parseRemoteJson`、`readJsonAsset`、互联后端的
///   `_readRemoteJson` / `_tryReadRemoteJson` / `_HostReply.decode*`）推断出的结果
///   类型不得是原始 JSON（`Object` / `dynamic`、元素或值是它们的 `Map` / `List` /
///   `Iterable` / `Set`、含它们的记录）——恒等回调 `(json) => json` 会把文档原样带出
///   边界。取值入口自身转发时的类型形参不算。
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
  _Collector(this.library, {required this.appPackage});

  final LibraryElement? library;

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
      final List<DartType>? args = node.typeArgumentTypes;
      if (args != null && args.any(_isRawJson)) {
        sites.add(
          RuleSite(
            node,
            RemoteJsonParse.rawResult,
            '${element.name} returns raw JSON (${args.join(', ')}); parse '
            'into a typed value inside the callback.',
          ),
        );
      }
      return;
    }
    if (_isRaw(element)) _checkRawUse(node, element);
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

  /// 原始 JSON 类型：`Object` / `dynamic`，元素或值是原始 JSON 的集合，含原始 JSON
  /// 的记录。类型形参（取值入口转发）不算。
  static bool _isRawJson(DartType t) {
    if (t is DynamicType) return true;
    if (t is TypeParameterType) return false;
    if (t.isDartCoreObject || t.isDartCoreNull) return true;
    if (t is RecordType) {
      return t.positionalFields.any(
            (RecordTypePositionalField f) => _isRawJson(f.type),
          ) ||
          t.namedFields.any((RecordTypeNamedField f) => _isRawJson(f.type));
    }
    if (t is InterfaceType) {
      if (t.isDartAsyncFutureOr) return t.typeArguments.any(_isRawJson);
      final bool collection =
          t.isDartCoreMap ||
          t.isDartCoreList ||
          t.isDartCoreIterable ||
          t.isDartCoreSet ||
          t.allSupertypes.any(
            (InterfaceType s) => s.isDartCoreMap || s.isDartCoreIterable,
          );
      return collection && t.typeArguments.any(_isRawJson);
    }
    return false;
  }
}
