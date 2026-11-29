// 本机查词管线：app 与无头服务端共用的唯一一条。
//
//   原始查询串 ──[prepareLookupText]──▶ 清洗后的查询串 + 对齐后的振假名
//             ──[runLocalLookup]─────▶ 后台查词 isolate（引擎 lookup → 排除词典的
//                                       频率 / 音调剔除 → 汉字桶 → LookupDocument →
//                                       投影）──▶ 成品
//
// 宿主只提供两样自己才知道的东西：词典选择（[DictionarySelection]，从各自的词典目录
// 读）与结果缓存（app 有带代次的 LRU，服务端靠后台的原始结果缓存）。清洗、对齐、
// 「单汉字才查汉字桶」、引擎请求怎么拼，宿主都不再各写一份——
// `local_lookup_single_entry_guard_test.dart` 守着：`FushiLookupRequest(` 与
// `lookupInBackground(` 在各包 lib 里只出现在本文件。
library;

import '../engine/fushidicts.dart';
import 'dictionary_selection.dart';
import 'lookup_text.dart';

/// [prepareLookupText] 的结果：可以直接交给引擎的查询串与同坐标系的振假名。
class PreparedLookupText {
  const PreparedLookupText._(this.term, this.rubySpans);

  /// 清洗后的查询串（结果的 searchTerm、缓存键、引擎输入都是它）。
  final String term;

  /// 对齐到 [term] 坐标系的原文振假名。
  final List<FushiRubySpan> rubySpans;

  /// 清洗后没有可查的内容。
  bool get isBlank => term.trim().isEmpty;
}

/// 查询串进管线的唯一入口：清洗 + 振假名对齐（[rubySpans] 以 [rawTerm] 为坐标系）。
PreparedLookupText prepareLookupText(
  String rawTerm, {
  List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
}) {
  final String term = normalizeLookupTerm(rawTerm);
  return PreparedLookupText._(
    term,
    alignLookupRubySpans(raw: rawTerm, normalized: term, spans: rubySpans),
  );
}

/// 在后台查词 isolate 里跑一次本机查词（调用方的 isolate 只发请求、收成品）。
///
/// [popupOnly]：只要弹窗 JSON 投影与命中长度（浏览器扩展），不物化词条、不查汉字桶
/// （[FushiLookupOutcome.popupDocument]）；否则是完整结果（[FushiLookupOutcome.result]）。
///
/// [scanLength]：缓存键已经取过一次扫描窗口的调用方把同一个值传进来；不给就现取。
///
/// 查之前先等引擎跟上最新排期（[FushiDicts.loadPendingAsync]，装载在它自己的后台
/// isolate 里）：切过词典开关后的第一次查词照样用新集合，等待不占调用方的 isolate。
///
/// 引擎未就绪或实例已 dispose 时返回 null；被同 lane 的新请求取代 / 后台关停时
/// [FushiLookupOutcome.superseded] 为 true——两者都不是「查不到」，调用方不得写缓存。
Future<FushiLookupOutcome?> runLocalLookup({
  required PreparedLookupText text,
  required int maxTerms,
  required DictionarySelection selection,
  bool chineseSimpToTrad = false,
  bool popupOnly = false,
  int? scanLength,
  int ffiCacheMaxBytes = kDefaultLookupFfiCacheMaxBytes,
  String? supersedeLane,
}) async {
  if (!FushiDicts.isInitialized) return null;
  await FushiDicts.loadPendingAsync();
  // 等装载期间引擎可能被显式销毁（数据根切换 / 弹窗进程收尾）。
  if (!FushiDicts.isInitialized) return null;
  return FushiDicts.instance.lookupInBackground(
    FushiLookupRequest(
      text: text.term,
      maxResults: maxTerms,
      scanLength: scanLength ?? FushiDicts.scanLength,
      includeKanji: !popupOnly && isSingleKanji(text.term),
      popupOnly: popupOnly,
      hiddenDictionaries: selection.hiddenDictionaryNames,
      // 纯汉字词典的排除单独一个集合：hiddenDictionaries 是术语开关，混合词典可以
      // 「术语关、汉字开」（BUG-3573），按它剔汉字结果会误删。
      hiddenKanjiDictionaries: selection.hiddenKanjiDictionaryNames,
      dictionaryOrder: selection.termDictionaryOrder,
      ffiCacheMaxBytes: ffiCacheMaxBytes,
      supersedeLane: supersedeLane,
      chineseSimpToTrad: chineseSimpToTrad,
      rubySpans: text.rubySpans,
    ),
  );
}
