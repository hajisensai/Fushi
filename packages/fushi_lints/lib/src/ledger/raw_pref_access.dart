import 'ledger.dart';

/// `fushi_raw_pref_access` 的账。规则说明见 `lib/src/rules/raw_pref_access.dart`。
///
/// 偏好库的原语读取面只由声明处的 `@rawPrefAccess` 标记定义；按调用方能左右的键（或整表）
/// 读原语、又把结果交还调用方的成员必须带标记，不登记豁免——要么打标记（调用它的地方由
/// `fushi_ops_gate_reads` 认成偏好直读），要么改成读固定键 / 常量前缀的键族。
abstract final class RawPrefAccessLedger {
  static const String ruleName = 'fushi_raw_pref_access';

  /// 没带标记的原语读取面成员体内的一处不受限读取。
  static const String undeclared = 'undeclared';

  /// 带标记的成员，标记声明的键语义（哪些形参是键、确切键还是键族前缀）与它体内把形参
  /// 交给原语键的实际值流不一致：调用它的地方会按错的键语义判。
  static const String misdeclared = 'misdeclared';

  static const List<Allowance> allowances = <Allowance>[
    // ALLOWANCES-BEGIN
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_audio/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
    ],
    kinds: <String>{undeclared, misdeclared},
    allowances: allowances,
  );
}
