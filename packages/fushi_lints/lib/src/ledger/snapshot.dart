import 'dart:convert';

import 'ledger.dart';

/// 一条规则的放行面摘要：门跨提交比较的就是它（[RuleLedger] 去掉逐文件明细）。
final class RuleSnapshot {
  const RuleSnapshot({
    required this.scope,
    required this.kinds,
    required this.allowed,
    required this.uncounted,
  });

  /// 作用域前缀（已排序）。
  final List<String> scope;

  /// 规则管的全部 kind；null = 不可枚举，凡命中都在管。
  final Set<String>? kinds;

  /// kind → 全仓豁免处数之和（只列非零的）。
  ///
  /// 按 kind 记全仓总额而不是逐文件：文件改名、拆分不该算涨额度，把一处违规从
  /// A 挪到 B 也没有让存量变多。
  final Map<String, int> allowed;

  /// kind → 不计数的路径前缀（已排序，只列非空的）。
  final Map<String, List<String>> uncounted;

  bool manages(String kind) => kinds == null || kinds!.contains(kind);
}

/// 规则名 → [RuleSnapshot]。
typedef LedgerSnapshot = Map<String, RuleSnapshot>;

LedgerSnapshot snapshotOf(List<RuleLedger> ledgers) => <String, RuleSnapshot>{
  for (final RuleLedger ledger in ledgers)
    ledger.name: RuleSnapshot(
      scope: ledger.scope.toList()..sort(),
      kinds: ledger.kinds,
      allowed: _totals(ledger.allowances),
      uncounted: <String, List<String>>{
        for (final MapEntry<String, List<String>> e in ledger.uncounted.entries)
          if (e.value.isNotEmpty) e.key: e.value.toList()..sort(),
      },
    ),
};

Map<String, int> _totals(List<Allowance> allowances) {
  final Map<String, int> totals = <String, int>{};
  for (final Allowance a in allowances) {
    totals[a.kind] = (totals[a.kind] ?? 0) + a.count;
  }
  return totals;
}

/// 规范化文本：键全排序、两格缩进、结尾换行，同一份摘要只有一种写法。
///
/// 这是 `tool/dump_ledger.dart` 的输出格式，也是门读「基线提交的账」的格式：
/// 改字段要保证新版 [decodeSnapshot] 仍读得懂旧提交打出来的文本。
String encodeSnapshot(LedgerSnapshot snapshot) {
  List<String> sorted(Iterable<String> keys) => keys.toList()..sort();
  final Map<String, Object?> json = <String, Object?>{
    for (final String rule in sorted(snapshot.keys))
      rule: <String, Object?>{
        'scope': snapshot[rule]!.scope,
        'kinds': snapshot[rule]!.kinds == null
            ? null
            : sorted(snapshot[rule]!.kinds!),
        'allowed': <String, int>{
          for (final String kind in sorted(snapshot[rule]!.allowed.keys))
            kind: snapshot[rule]!.allowed[kind]!,
        },
        'uncounted': <String, List<String>>{
          for (final String kind in sorted(snapshot[rule]!.uncounted.keys))
            kind: snapshot[rule]!.uncounted[kind]!,
        },
      },
  };
  return '${const JsonEncoder.withIndent('  ').convert(json)}\n';
}

/// 解析 [encodeSnapshot] 的输出；格式不对抛 [FormatException]。
LedgerSnapshot decodeSnapshot(String text) {
  final Object? json = jsonDecode(text);
  if (json is! Map<String, Object?>) {
    throw const FormatException('ledger snapshot: top level must be a map');
  }
  return <String, RuleSnapshot>{
    for (final MapEntry<String, Object?> e in json.entries)
      e.key: _decodeRule(e.key, e.value),
  };
}

RuleSnapshot _decodeRule(String rule, Object? json) {
  if (json is! Map<String, Object?>) {
    throw FormatException('ledger snapshot: $rule must be a map');
  }
  final Object? scope = json['scope'];
  final Object? kinds = json['kinds'];
  final Object? allowed = json['allowed'];
  final Object? uncounted = json['uncounted'];
  if (scope is! List<Object?> ||
      (kinds != null && kinds is! List<Object?>) ||
      allowed is! Map<String, Object?> ||
      uncounted is! Map<String, Object?>) {
    throw FormatException('ledger snapshot: $rule has a malformed entry');
  }
  List<String> strings(Object? list) {
    if (list is! List<Object?> || list.any((Object? e) => e is! String)) {
      throw FormatException('ledger snapshot: $rule has a malformed list');
    }
    return list.cast<String>().toList();
  }

  return RuleSnapshot(
    scope: strings(scope),
    kinds: kinds == null ? null : strings(kinds).toSet(),
    allowed: <String, int>{
      for (final MapEntry<String, Object?> e in allowed.entries)
        e.key: switch (e.value) {
          final int count => count,
          _ => throw FormatException(
            'ledger snapshot: $rule/${e.key} is not an integer',
          ),
        },
    },
    uncounted: <String, List<String>>{
      for (final MapEntry<String, Object?> e in uncounted.entries)
        e.key: strings(e.value),
    },
  );
}
