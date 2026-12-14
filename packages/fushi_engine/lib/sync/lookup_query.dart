// 一次查词请求与它的结果——查词 service（[FushiRemoteLookupService.lookup]）的唯一
// 输入 / 输出类型。
//
// 此前请求每多一个可选维度（popup 快路径、语言、简繁、ruby、请求方词典选择、阶段
// 计时）就多一个「探测式」可选接口，分派函数按 `service is X` 一层层判，新增一个维度
// 要改 6 个接口 × 2 个分派函数 × 全部实现方。现在维度是 [LookupQuery] 的字段：加维度
// 只加字段，实现方不认识的字段自然被忽略；「按没按请求方词典选择查」由实现方在
// [LookupOutcome.dictionaryConfigApplied] 里**报告**，不再由调用方按接口类型猜。
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';

/// 一次查词请求。字段缺省值 = 请求没声明该维度（旧客户端 / 浏览器扩展），实现方按
/// 自己的默认行为处理。
class LookupQuery {
  const LookupQuery({
    required this.rawTerm,
    required this.maxTerms,
    this.wildcards = false,
    this.language,
    this.chineseScriptVariants,
    this.rubySpans = const <FushiRubySpan>[],
    this.dictionaryConfig,
    this.popupOnly = false,
    this.timing,
  });

  /// 清洗前的查询串；清洗与振假名对齐由本机查词管线（`prepareLookupText`）统一做。
  final String rawTerm;

  /// 词头预算（== 引擎结果上限，BUG-1307）。
  final int maxTerms;

  final bool wildcards;

  /// 请求方声明的查词语言；null = 没声明，按 host 自己的当前查词语言。
  final String? language;

  /// 请求方用户的简繁互查开关；null = 用 host 自己的开关。
  final bool? chineseScriptVariants;

  /// 原文自带的振假名（以 [rawTerm] 为坐标系）；空 = 没带。
  final List<FushiRubySpan> rubySpans;

  /// 请求方配置的词典选择；null = 没带，按 host 自己的词典开关与顺序。
  final RemoteLookupDictionaryConfig? dictionaryConfig;

  /// 调用方只消费弹窗 JSON 与命中长度（浏览器扩展 `popupOnly` 且不写历史）：实现方
  /// **可以**只回 [LookupOutcome.popup]、不物化完整词条（BUG-1525）；回完整结果也合法。
  final bool popupOnly;

  /// 非 null 时实现方把各阶段耗时写进去（HTTP 层转成 `Server-Timing`）；不认识它的
  /// 实现方不写，collector 保持未测量。
  final RemoteDictionaryPopupTiming? timing;
}

/// 一次查词的结果。
class LookupOutcome {
  const LookupOutcome({
    this.result,
    this.popup,
    this.dictionaryConfigApplied = false,
  });

  /// 只带完整结果（没有请求方词典选择回执）——不认识可选维度的实现方用它。
  const LookupOutcome.ofResult(this.result)
    : popup = null,
      dictionaryConfigApplied = false;

  /// 完整结果（可写历史、可同步）。[LookupQuery.popupOnly] 为 false 时有命中就必须给。
  final DictionarySearchResult? result;

  /// 只有弹窗投影的结果；仅 [LookupQuery.popupOnly] 的请求允许只给它。
  final RemoteDictionaryPopupLookup? popup;

  /// 实现方确实按 [LookupQuery.dictionaryConfig] 排除 / 排序了（查无结果时同样为
  /// true）。请求没带选择、或实现方不认识它时为 false——响应不带回执，请求方据此知道
  /// 对端忽略了自己的配置。
  final bool dictionaryConfigApplied;

  /// 没有任何命中。
  bool get isEmpty => result == null && popup == null;

  /// 弹窗 JSON（两种形态同一口径）；无命中为 null。引擎刚按这次请求的词典选择查
  /// 出来的结果，可见性已在引擎里执行，这里是文档的原样投影。
  String? get popupJson => popup?.popupJson ?? result?.document.toPopupJson();

  /// 命中长度；无命中为 null。
  int? get bestLength => popup?.bestLength ?? result?.bestLength;
}

/// 只关心完整结果、不带任何可选维度的调用方（ctl 路由、制卡前的补查）的简写：
/// 就是一次 [FushiRemoteLookupService.lookup]，没有第二条路径。
extension FushiRemoteLookupServiceFullResult on FushiRemoteLookupService {
  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async => (await lookup(
    LookupQuery(rawTerm: term, maxTerms: maximumTerms, wildcards: wildcards),
  )).result;
}
