import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/isolate_with_roots.dart';
import '../ratchet.dart';

/// 能走到 fushi_core 的代码起 isolate 一律带根：不直接用 `Isolate.run` / `Isolate.spawn` /
/// `Isolate.spawnUri` / Flutter `compute` / `fushi_isolate_reply` 的 `runIsolateJob`，改用
/// fushi_core 的 `runIsolateWithRoots` / `computeWithRoots` / `runIsolateJobWithRoots` /
/// `spawnOwnedIsolate` / `spawnJobScopedIsolate`（BUG-5814）。
///
/// 根注册表 `rootRegistry` 是每个 isolate 一份的静态单例。裸起的 isolate 里它没登记：
/// 子 isolate 里的代码（含它**传递调用**到的任何函数，例如引擎的路径换算、各仓库的读出换算）
/// 一碰 `resolve` / `tryResolve` / `toStored` 就抛 StateError。按「库里是否直接引用
/// `rootRegistry`」判是漏的（传递调用看不见），所以在作用域里一律禁裸调用：四个入口把起跑
/// 那一刻的根表随启动消息带进去、在调用方代码之前登记。
///
/// 按引用解析出的元素判：调用、tear-off（`.then(Isolate.run)`）、加前缀导入都算；`show` /
/// `hide` 组合子与文档注释里的 `[Isolate.run]` 不算。解析不到元素时（成员不在所用 SDK 里）
/// 退到「限定它的那个名字是 `dart:isolate` 的 `Isolate`」。
class IsolateWithRootsRule extends RatchetedRule {
  IsolateWithRootsRule()
    : super(
        IsolateWithRoots.ledger,
        description: '起 isolate 只经 fushi_core 带根的入口',
      );

  static const String ruleName = IsolateWithRoots.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't start an isolate with {0} directly: {1}",
    correctionMessage:
        'Use runIsolateWithRoots / computeWithRoots / runIsolateJobWithRoots / '
        'spawnOwnedIsolate / spawnJobScopedIsolate from fushi_core: they '
        'register the storage '
        'roots in the new isolate before running your code.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct {0} use(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/isolate_with_roots.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector(repoRelativePath(context)!);
    unit.accept(collector);
    return collector.sites;
  }
}

class _Collector extends CodeVisitor {
  _Collector(this.path);

  /// 正在看的文件（仓库相对路径）。
  final String path;
  final List<RuleSite> sites = <RuleSite>[];

  static const String _detail =
      'the new isolate has no storage roots registered, so any stored-path '
      'conversion it reaches throws StateError (BUG-5814).';

  @override
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final String? kind = _kindOf(node);
    if (kind == null || IsolateWithRoots.ledger.isUncounted(path, kind)) {
      return;
    }
    sites.add(RuleSite(node, kind, _detail));
  }

  static const Map<String, String> _isolateMembers = <String, String>{
    'run': IsolateWithRoots.isolateRun,
    'spawn': IsolateWithRoots.isolateSpawn,
    'spawnUri': IsolateWithRoots.isolateSpawnUri,
  };

  /// [node] 指的是不是要管的入口之一；是就返回 kind。
  static String? _kindOf(SimpleIdentifier node) {
    final Element? element = node.element;
    if (node.name == 'runIsolateJob') {
      return element is TopLevelFunctionElement &&
              element.library.uri.isScheme('package') &&
              element.library.uri.path.startsWith('fushi_isolate_reply/')
          ? IsolateWithRoots.runIsolateJob
          : null;
    }
    if (node.name == 'compute') {
      return element is TopLevelFunctionElement &&
              element.library.uri.isScheme('package') &&
              element.library.uri.path.startsWith('flutter/')
          ? IsolateWithRoots.compute
          : null;
    }
    final String? kind = _isolateMembers[node.name];
    if (kind == null) return null;
    if (element != null) {
      return element is MethodElement &&
              element.isStatic &&
              _isDartIsolateClass(element.enclosingElement)
          ? kind
          : null;
    }
    return _isDartIsolateClass(_qualifierElement(node)) ? kind : null;
  }

  /// 限定 [node] 的那个名字解析出的元素（`Isolate.run` 里的 `Isolate`、
  /// `iso.Isolate.run` 里的 `Isolate`）；没有限定时 null。
  static Element? _qualifierElement(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    final Expression? target = switch (parent) {
      MethodInvocation(:final Expression? realTarget, :final methodName)
          when identical(methodName, node) =>
        realTarget,
      PrefixedIdentifier(:final SimpleIdentifier prefix, :final identifier)
          when identical(identifier, node) =>
        prefix,
      PropertyAccess(:final Expression realTarget, :final propertyName)
          when identical(propertyName, node) =>
        realTarget,
      _ => null,
    };
    return switch (target) {
      SimpleIdentifier(:final Element? element) => element,
      PrefixedIdentifier(:final SimpleIdentifier identifier) =>
        identifier.element,
      _ => null,
    };
  }

  static bool _isDartIsolateClass(Element? element) =>
      element is InterfaceElement &&
      element.name == 'Isolate' &&
      element.library.uri.toString() == 'dart:isolate';
}
