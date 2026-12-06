import 'ledger.dart';
import 'scratch_root_reach.dart';

/// `fushi_stored_path_untyped_leak` 的账。规则说明见
/// `lib/src/rules/stored_path_untyped_leak.dart`。
///
/// 2026-12-02 纳入时把存量全部改成了显式换算，没有豁免。
abstract final class StoredPathUntypedLeaks {
  static const String ruleName = 'fushi_stored_path_untyped_leak';

  /// `StoredPath` 值流进了不看类型的地方（字符串插值、`Object?` / `dynamic` 形参或集合元素、
  /// 显式 `toString()`）。
  static const String untypedUseKind = 'storedPathUntypedUse';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 路径列只有依赖闭包里有 fushi_core 的代码碰得到：与专属临时根同一份名单。
    scope: ScratchRootReach.scope,
    kinds: <String>{untypedUseKind},
    allowances: exemptions,
  );
}
