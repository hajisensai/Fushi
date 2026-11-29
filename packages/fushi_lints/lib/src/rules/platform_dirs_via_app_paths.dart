import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/platform_dirs_via_app_paths.dart';
import '../ratchet.dart';

/// 平台目录只经登记过的入口解析：`path_provider` 的 `get*Directory*` 只在 `AppPaths`
/// 里调，`Directory.systemTemp` 只在 fushi_core 的 `scratch_root.dart` 里用。
///
/// TODO-935 E0：应用数据根目录的唯一入口是 `fushi/lib/src/storage/app_paths.dart`
/// 的 `AppPaths`（桌面自定义数据根、`FUSHI_TEST_ROOT` 注入都只在那里生效）。别处
/// 直连 `path_provider` 拿到的是平台默认目录，跟不上自定义数据根。
///
/// D5：系统临时目录在桌面是全系统共享的，直接往里写的文件既统计不到也清不掉。临时
/// 文件一律落在专属临时根：在途文件进本进程的会话目录（`createScratchTemp(prefix)` /
/// `scratchSessionDirectory()`，app 里 `AppPaths.sessionTempDirectory()`），名字固定、
/// 要跨进程复用的用 `appScratchDirectory(<登记过的区域>)`；落点由原生侧约定的那几处用
/// `systemTempRootDirectory()`（调用点另由 `scratch_root_guard_test.dart` 逐个登记）。
///
/// `path_provider` 按引用解析出的**函数**判定：调用、tear-off
/// （`resolver ??= getXxxDirectory`）、加前缀导入都算；`show` 组合子与文档注释里的
/// `[getXxx]` 不算。`Directory.systemTemp` 按「`dart:io` 的 `Directory` 上名叫
/// `systemTemp` 的成员」判定（kind = [PlatformDirs.systemTempKind]）。
///
/// 豁免表是 2026-11-28 迁移时 `fushi/lib` 的现存 `path_provider` 直连点，按
/// 「文件 × 具体函数」计数（棘轮：只减不增，迁完一处就把数字调小，归零删行）。按函数
/// 分开计，是为了保住旧守卫「收敛过的模块不再直连 documents / support 根」的那层
/// 约束：只登记了 getTemporaryDirectory 的文件新写一处
/// getApplicationDocumentsDirectory 照样红。`Directory.systemTemp` 没有豁免：入口文件
/// 记在账的 `uncounted` 里，别处一处都不许有。
class PlatformDirsViaAppPaths extends RatchetedRule {
  PlatformDirsViaAppPaths()
    : super(PlatformDirs.ledger, description: '平台目录只经 AppPaths 解析');

  static const String ruleName = PlatformDirs.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't use {0} directly: {1}",
    correctionMessage:
        'Resolve platform directories through AppPaths '
        '(fushi/lib/src/storage/app_paths.dart); put temporary files under '
        'the scratch root (createScratchTemp / appScratchDirectory).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} direct {0} reference(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/platform_dirs_via_app_paths.dart.',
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

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path);

  /// 正在看的文件（仓库相对路径）。
  final String path;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is TopLevelFunctionElement &&
        element.library.uri.isScheme('package') &&
        element.library.uri.path.startsWith('path_provider/')) {
      sites.add(
        RuleSite(
          node,
          element.name!,
          'it returns the platform default and ignores the custom data root.',
        ),
      );
      return;
    }
    if (node.name == _systemTemp &&
        _isSystemTemp(node, element) &&
        // 入口文件放行只问账本（[RuleLedger.uncounted]）：门跨提交比较的也是那一份。
        !PlatformDirs.ledger.isUncounted(path, PlatformDirs.systemTempKind)) {
      sites.add(
        RuleSite(
          node,
          PlatformDirs.systemTempKind,
          'the system temp directory is shared with other programs on '
          'desktop; use the scratch root instead.',
        ),
      );
    }
  }

  static const String _systemTemp = 'systemTemp';

  /// [node]（名字是 `systemTemp`）是不是 `dart:io` 的 `Directory.systemTemp`。
  ///
  /// 先看它自己解析到的成员；解析不到时（成员所在的 SDK 没有这个 getter）退到
  /// 「限定它的那个名字是 `dart:io` 的 `Directory`」。
  static bool _isSystemTemp(SimpleIdentifier node, Element? element) {
    if (element != null) {
      return _isDartIoDirectory(element.enclosingElement);
    }
    final AstNode? parent = node.parent;
    final Expression? target = switch (parent) {
      PrefixedIdentifier(:final SimpleIdentifier prefix, :final identifier)
          when identical(identifier, node) =>
        prefix,
      PropertyAccess(:final Expression? target, :final propertyName)
          when identical(propertyName, node) =>
        target,
      _ => null,
    };
    final Element? targetElement = switch (target) {
      SimpleIdentifier(:final Element? element) => element,
      PrefixedIdentifier(:final SimpleIdentifier identifier) =>
        identifier.element,
      _ => null,
    };
    return _isDartIoDirectory(targetElement);
  }

  static bool _isDartIoDirectory(Element? element) =>
      element is InterfaceElement &&
      element.name == 'Directory' &&
      (element.library.uri.toString() == 'dart:io');
}
