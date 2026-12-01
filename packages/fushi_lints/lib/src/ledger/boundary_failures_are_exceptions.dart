import 'ledger.dart';
import 'scratch_root_reach.dart';

/// `fushi_boundary_failures_are_exceptions` 的账。规则说明见
/// `lib/src/rules/boundary_failures_are_exceptions.dart`（BUG-5657）。
///
/// 存量是 2026-12-01 纳入时按「从 `on Exception` 错误边界按调用图可达」盘点出来的：每处是
/// 边界 `try` 体里的一次访问 / 抛出 / 强转，它（或它调到的本仓库代码）会以运行期 `Error`
/// 失败、穿过边界。只减不增：把下游的运行期失败改抛领域 `Exception`、把不可信数据的解码收进
/// 类型化解析层（形状不符抛 `FormatException`），数字就降。
abstract final class BoundaryFailures {
  static const String ruleName = 'fushi_boundary_failures_are_exceptions';

  /// 边界放过去的运行期 `Error`。
  static const String runtimeError = 'runtime-error';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // app 与挂了本插件、依赖闭包里有 fushi_core 的全部包（名单见 scratch_root_reach.dart）。
    scope: ScratchRootReach.scope,
    kinds: <String>{runtimeError},
    allowances: exemptions,
    uncounted: const <String, List<String>>{},
  );
}
