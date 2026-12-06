import 'ledger.dart';
import 'scratch_root_reach.dart';
import 'stored_path_expect_mismatch.dart';

/// `fushi_stored_path_compare_by_value` 的账。规则说明见
/// `lib/src/rules/stored_path_compare_by_value.dart`。
///
/// 2026-12-02 纳入时把存量全部改成了按值比较，没有豁免。
abstract final class StoredPathComparisons {
  static const String ruleName = 'fushi_stored_path_compare_by_value';

  /// 在 `StoredPath` 路径列上用 drift 的文本比较（`equals` / `isIn` / `isNotIn`）。
  static const String textCompareKind = 'storedPathTextCompare';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 路径列只有依赖闭包里有 fushi_core 的代码碰得到：与专属临时根同一份名单；测试目录
    // 一并管（测试里按文本比较同样永远查不到，`getSingle` 报 No element）。
    scope: <String>[
      ...ScratchRootReach.scope,
      ...StoredPathExpectMismatches.testScope,
    ],
    kinds: <String>{textCompareKind},
    allowances: exemptions,
  );
}
