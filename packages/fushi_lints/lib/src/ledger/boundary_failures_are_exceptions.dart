import 'ledger.dart';
import 'scratch_root_reach.dart';

/// `fushi_boundary_failures_are_exceptions` 的账。规则说明见
/// `lib/src/rules/boundary_failures_are_exceptions.dart`（BUG-5657）。
///
/// 存量是 2026-12-01 纳入时按「从 `on Exception` 错误边界按调用图可达」盘点出来的：每处是
/// 边界 `try` 体里的一次访问 / 抛出 / 强转，它（或它调到的本仓库代码）会以运行期 `Error`
/// 失败、穿过边界。只减不增，逐批清零（BUG-5711）：把下游的运行期失败改抛领域 `Exception`、
/// 真正的编程错误改抛 fushi_failures 的 `InvariantError` / `ContractError`、原生调用的失败状态码
/// 经各原生库的单一映射翻成失败类型、把不可信数据的解码收进类型化解析层（形状不符抛
/// `FormatException`），数字就降。纳入时 457 处 / 105 文件；PR #4738 第二批（偏好类型化读取、
/// 失败分类声明类型、显式抛出定性、fushi_compute 状态码映射）后 app 184 处 / 76 文件；第三次返工
/// （同步回调闭包并入、内核契约回包经 `parseContract`、外部 / 持久化数据经 `parseUntrusted`）后 app 43 处 /
/// 26 文件；第四次返工（合 develop、同步高阶函数按体派生 BUG-5748、剩余外部 JSON / CLI 参数 / SQL 结果 /
/// 显式抛出逐类收口）后归零。新代码不再登记额度：边界下游的运行期失败按根因改。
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
