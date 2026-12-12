import '../ledger/ledger.dart';
import '../ledger/snapshot.dart';

/// [head] 相对 [base] 放宽了的地方，每处一句话；没有返回空表。
///
/// 「只减不增」的判据。两边都是从规则的账（`lib/src/ledger/`）现算出来的摘要
/// ——[head] 取自当前源码，[base] 取自基线提交里的同一份源码
/// （`base_ledger.dart`），仓库里不存任何派生的额度文件。规则的放行面有四个
/// 旋钮，各比一次：
///
/// 1. **豁免额度**：一个 kind 只要在 [base] 里已经归这条规则管，它在 [head] 的
///    全仓豁免总额就不许变大。把数字调大、给新文件加一行都算。
/// 2. **管辖的 kind**：[base] 里在管的 kind，[head] 里必须还在管。否则把 kind
///    改个名字就成了「新纳入的 kind」，可以带任意存量进来。
/// 3. **作用域**：[base] 的每条作用域前缀都必须仍被 [head] 的某条前缀覆盖
///    （那个目录在 [head] 里已经不存在的除外）。
/// 4. **不计数的位置**：[head] 里某个在管 kind 新增的不计数前缀，如果那个路径
///    在基线提交里就已经存在，就是把已有的文件 / 目录整片划出规则——红。新建的
///    包装文件、改名后的目录在基线里不存在，不受影响。
///
/// 不算放宽的：规则在 [base] 里还不存在（新规则带着盘点出来的存量进来）；kind
/// 在 [base] 里不归这条规则管（规则扩了管辖面）。规则整条消失只在它的作用域
/// 目录也都不在了的时候放行。
///
/// [existedInBase] / [existsInHead] 回答一个仓库相对路径（文件或目录，不带结尾
/// 的 `/`）在基线提交 / 当前工作树里是否存在。
List<String> ledgerLoosenings({
  required LedgerSnapshot base,
  required LedgerSnapshot head,
  required bool Function(String path) existedInBase,
  required bool Function(String path) existsInHead,
}) {
  String bare(String prefix) =>
      prefix.endsWith('/') ? prefix.substring(0, prefix.length - 1) : prefix;
  List<String> sorted(Iterable<String> keys) => keys.toList()..sort();

  final List<String> problems = <String>[];
  for (final String rule in sorted(base.keys)) {
    final RuleSnapshot before = base[rule]!;
    final RuleSnapshot? after = head[rule];
    if (after == null) {
      final List<String> alive = <String>[
        for (final String prefix in before.scope)
          if (existsInHead(bare(prefix))) prefix,
      ];
      if (alive.isNotEmpty) {
        problems.add('$rule: 规则被删掉了，但它管的 ${alive.join('、')} 还在');
      }
      continue;
    }
    for (final String prefix in before.scope) {
      if (after.scope.any((String s) => placeCovers(s, prefix))) continue;
      if (!existsInHead(bare(prefix))) continue;
      problems.add('$rule: 作用域收窄，不再覆盖 $prefix');
    }
    if (before.kinds == null) {
      if (after.kinds != null) {
        problems.add('$rule: 原来凡命中都管，现在只管列出来的 kind');
      }
    } else {
      for (final String kind in sorted(before.kinds!)) {
        if (!after.manages(kind)) problems.add('$rule: 不再管 `$kind`');
      }
    }
    for (final String kind in sorted(after.allowed.keys)) {
      if (!before.manages(kind)) continue;
      final int was = before.allowed[kind] ?? 0;
      final int now = after.allowed[kind]!;
      if (now > was) problems.add('$rule: `$kind` 的豁免总额 $was -> $now');
    }
    for (final String kind in sorted(after.uncounted.keys)) {
      if (!before.manages(kind)) continue;
      final List<String> known = before.uncounted[kind] ?? const <String>[];
      for (final String prefix in after.uncounted[kind]!) {
        if (known.any((String place) => placeCovers(place, prefix))) continue;
        if (!existedInBase(bare(prefix))) continue;
        problems.add('$rule: 把基线里已有的 $prefix 划成 `$kind` 不计数的位置');
      }
    }
  }
  return problems;
}
