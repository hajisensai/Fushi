// 本目录（lib/src/ledger/）只许 import `dart:` 库与本目录里的文件——不 import
// 任何 package:。门要在「基线提交」上求出同一份账本来比较只减不增，做法是把基线
// 提交里的这个目录和 tool/dump_ledger.dart 原样取出来、不带任何依赖地跑一遍
// （见 lib/src/gate/base_ledger.dart）。一旦这里依赖了 analyzer 之类的包，基线
// 就求不出值，门会红。

/// 一条精确豁免：仓库相对路径 [path] 里允许 [count] 处 [kind] 命中。
///
/// 豁免是棘轮：命中数多于 [count] 时这个文件的全部命中都报（新增即红）；
/// 少于 [count] 时在文件头报「豁免过期」，逼着把数字往下调，所以只减不增。
final class Allowance {
  const Allowance(this.path, this.kind, this.count, this.reason);

  final String path;
  final String kind;
  final int count;
  final String reason;
}

/// 一条规则的「账」：它管哪里、管什么、哪些不计数、现存违规豁免了多少。
///
/// 这是规则放行面的**唯一真相**：规则类（`lib/src/rules/`）的作用域、豁免、kind
/// 全部从这里读，自己不另写一份；门拿它和基线提交里的同一份比
/// （`lib/src/gate/ledger_ratchet.dart`）。不入库任何由它派生的数据文件——派生
/// 文件要和源码逐字节一致，两条各自正确的 PR 合并后会对不上。
final class RuleLedger {
  const RuleLedger({
    required this.name,
    required this.scope,
    required this.kinds,
    required this.allowances,
    this.uncounted = const <String, List<String>>{},
    this.coversEveryMount = false,
  });

  /// 规则名（也是违规诊断的 code）。
  final String name;

  /// 作用域：每条要么是以 `/` 结尾的目录（`fushi/lib/`，管它下面的全部文件），要么
  /// 是一个 `.dart` 文件的完整路径（只管它自己），与 [uncounted] 同一套匹配
  /// （[placeCovers]）。写成数据而不是函数，门才能跨提交比较「作用域有没有被收窄」。
  final List<String> scope;

  /// 规则管的全部 kind；null 表示 kind 不可枚举（凡命中都算在管）。
  ///
  /// 门靠它区分「这个 kind 以前不归规则管，现在纳入、带着存量豁免进来」（放行）
  /// 和「一直在管、豁免额度被调大」（红）。
  final Set<String>? kinds;

  /// 现存违规的精确豁免。
  final List<Allowance> allowances;

  /// kind → 不计数的位置（「组件实现层」这类本职就要用原对象的地方）。每条要么
  /// 是以 `/` 结尾的目录（它下面的全部文件），要么是一个 `.dart` 文件的完整路径
  /// （只那一个文件）；怎么算「盖住」见 [placeCovers]。
  final Map<String, List<String>> uncounted;

  /// 规则要管每一个挂了插件的包（整包）。为真时 [scope] 必须恰好是全部挂载点
  /// 各自的 `<包目录>/`：门（`everyMountScopeProblems`）拿它与各包 `analysis_options.yaml`
  /// 的真实挂载对账，新挂上插件的包没进作用域、或作用域里留着已摘掉插件的包都红。
  /// [scope] 仍写成数据（插件运行时不扫文件系统），对账只在门里做。
  final bool coversEveryMount;

  bool appliesTo(String repoPath) =>
      scope.any((String place) => placeCovers(place, repoPath));

  bool manages(String kind) => kinds == null || kinds!.contains(kind);

  /// [repoPath] 里的 [kind] 命中是否不计数。
  bool isUncounted(String repoPath, String kind) =>
      (uncounted[kind] ?? const <String>[]).any(
        (String place) => placeCovers(place, repoPath),
      );
}

/// 不计数的位置 [place] 是否盖住仓库相对路径 [path]（文件，或另一条位置）。
///
/// 目录（以 `/` 结尾）盖住它下面的一切；文件只盖住它自己。**不做裸前缀匹配**：
/// 那样登记一个新建的 `fushi/lib/src/p` 就盖住整个 `fushi/lib/src/pages/`，而
/// 「基线里已有的路径不许新划成不计数」查的是登记的那个路径本身，查不到它实际
/// 盖住了谁。
bool placeCovers(String place, String path) =>
    place.endsWith('/') ? path.startsWith(place) : path == place;
