import 'dart:convert';

import '../ratchet.dart';

/// 一条规则在额度账本里的一行：它管哪些 kind、每个 kind 全仓一共豁免了几处。
final class RuleBudget {
  const RuleBudget({required this.kinds, required this.allowed});

  /// 规则管的全部 kind（[RatchetedRule.managedKinds]）；null = 不可枚举，凡命中都在管。
  final Set<String>? kinds;

  /// kind → 全仓豁免处数之和（只列非零的）。
  final Map<String, int> allowed;

  bool manages(String kind) => kinds == null || kinds!.contains(kind);
}

/// 额度账本：规则名 → [RuleBudget]。入库为 `allowance_budget.json`，由规则源码里的
/// 豁免表派生（[budgetOf]），`tool/gate.dart` 校验两者一致，并拿它和基线提交里的
/// 那一份比（[budgetIncreases]）。
///
/// 为什么要它：豁免的个数写在规则源码里，把数字调大或加一行就能放行新违规，
/// 光靠「多了报违规、少了报过期」拦不住这种改法。规则源码没法在基线提交上执行，
/// 所以把总额落成一份数据文件，跨提交比较的是它。按 kind 记全仓总额而不是逐
/// 文件：文件改名、拆分不该算涨额度，把一处违规从 A 挪到 B 也没有让存量变多。
typedef Budget = Map<String, RuleBudget>;

Budget budgetOf(List<RatchetedRule> rules) => <String, RuleBudget>{
  for (final RatchetedRule rule in rules)
    rule.name: RuleBudget(
      kinds: rule.managedKinds,
      allowed: _totals(rule.allowances),
    ),
};

Map<String, int> _totals(List<Allowance> allowances) {
  final Map<String, int> totals = <String, int>{};
  for (final Allowance a in allowances) {
    totals[a.kind] = (totals[a.kind] ?? 0) + a.count;
  }
  return totals;
}

/// 规范化文本：键全排序、两格缩进、结尾换行，同一份账本只有一种写法。
String encodeBudget(Budget budget) {
  final Map<String, Object?> json = <String, Object?>{
    for (final String rule in budget.keys.toList()..sort())
      rule: <String, Object?>{
        'kinds': budget[rule]!.kinds == null
            ? null
            : (budget[rule]!.kinds!.toList()..sort()),
        'allowed': <String, int>{
          for (final String kind in budget[rule]!.allowed.keys.toList()..sort())
            kind: budget[rule]!.allowed[kind]!,
        },
      },
  };
  return '${const JsonEncoder.withIndent('  ').convert(json)}\n';
}

/// 解析 [encodeBudget] 的输出；格式不对抛 [FormatException]。
Budget decodeBudget(String text) {
  final Object? json = jsonDecode(text);
  if (json is! Map<String, Object?>) {
    throw const FormatException('allowance budget: top level must be a map');
  }
  return <String, RuleBudget>{
    for (final MapEntry<String, Object?> e in json.entries)
      e.key: _decodeRule(e.key, e.value),
  };
}

RuleBudget _decodeRule(String rule, Object? json) {
  if (json is! Map<String, Object?>) {
    throw FormatException('allowance budget: $rule must be a map');
  }
  final Object? kinds = json['kinds'];
  final Object? allowed = json['allowed'];
  if ((kinds != null && kinds is! List<Object?>) ||
      allowed is! Map<String, Object?>) {
    throw FormatException('allowance budget: $rule has a malformed entry');
  }
  return RuleBudget(
    kinds: kinds == null
        ? null
        : <String>{
            for (final Object? k in kinds as List<Object?>) k! as String,
          },
    allowed: <String, int>{
      for (final MapEntry<String, Object?> e in allowed.entries)
        e.key: e.value! as int,
    },
  );
}

/// [head] 相对 [base] 涨了额度的地方，每处一句话；没有返回空表。
///
/// 只减不增的判据：一个 kind 只要在 [base] 里已经归这条规则管，它在 [head] 的
/// 全仓豁免总额就不许比 [base] 大。两种情况不算涨：
/// - 规则在 [base] 里还不存在（新规则带着盘点出来的存量进来）；
/// - kind 在 [base] 里不归这条规则管（规则扩了管辖面，带着新 kind 的存量进来）。
List<String> budgetIncreases({required Budget base, required Budget head}) {
  final List<String> increases = <String>[];
  for (final String rule in head.keys.toList()..sort()) {
    final RuleBudget? before = base[rule];
    if (before == null) continue;
    final RuleBudget after = head[rule]!;
    for (final String kind in after.allowed.keys.toList()..sort()) {
      if (!before.manages(kind)) continue;
      final int was = before.allowed[kind] ?? 0;
      final int now = after.allowed[kind]!;
      if (now > was) {
        increases.add('$rule: `$kind` 的豁免总额 $was -> $now');
      }
    }
  }
  return increases;
}
