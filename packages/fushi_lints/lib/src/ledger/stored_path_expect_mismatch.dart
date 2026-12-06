import 'ledger.dart';
import 'scratch_root_reach.dart';

/// `fushi_stored_path_expect_mismatch` 的账。规则说明见
/// `lib/src/rules/stored_path_expect_mismatch.dart`。
///
/// 2026-12-02 纳入时把存量全部改成了显式换算，没有豁免。
abstract final class StoredPathExpectMismatches {
  static const String ruleName = 'fushi_stored_path_expect_mismatch';

  /// `expect` 一边是 StoredPath、另一边是字符串（或字符串匹配器）。
  static const String mismatchKind = 'storedPathExpectMismatch';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  /// 测试目录：app 的 `test/` / `integration_test/` 与 [ScratchRootReach.packages] 各包的
  /// `test/`（路径列只有依赖闭包里有 fushi_core 的代码碰得到）。
  static final List<String> testScope = <String>[
    'fushi/test/',
    'fushi/integration_test/',
    for (final String package in ScratchRootReach.packages)
      'packages/$package/test/',
  ];

  /// 规则作用域：[testScope] 加上 [ScratchRootReach.scope]。生产代码不调 `expect`、不会
  /// 报；放进来是为了让门（`gate/repo_checks.dart` 只按 `lib/` / `bin/` 取挂载点探针）
  /// 在每个挂载点上都探得到本规则真的在跑。
  static final List<String> scope = <String>[
    ...ScratchRootReach.scope,
    ...testScope,
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: scope,
    kinds: <String>{mismatchKind},
    allowances: exemptions,
  );
}
