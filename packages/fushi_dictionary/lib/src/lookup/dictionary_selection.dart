// 「这次查词按哪些词典、什么顺序」——全仓只有这一个类型与一条推导规则。
//
// 此前 app（`DictionaryLookupFilters` + `forRequesterConfig`）与无头服务端
// （`_DictionarySnapshot` + `resolveServerDictionarySelection` + 汉字桶另算）各有一份，
// 「请求方词典选择怎么套到 host 的词典上」的规则写了两遍。现在宿主只负责把自己的词典
// 目录读成一份 [DictionarySelection]，请求方的选择一律经 [forRequester] 套上去。
library;

/// 一次查词实际生效的词典选择。全部字段都能跨 isolate 发送。
///
/// 可见性的实现只有一个：`LookupDocument.visibleUnder`（[hiddenDictionaryNames] 摘释义
/// 与频率 / 音高，[hiddenKanjiDictionaryNames] 摘汉字条目）。本机新查询另把
/// [hiddenDictionaryNames] 交给引擎当排除集（截断前生效，见 `local_lookup.dart`），
/// 文档成形后同样过那一步；不经引擎的结果（历史回放、对端 / 串流结果）交给渲染方之前
/// 只过那一步。
class DictionarySelection {
  const DictionarySelection({
    required this.hiddenDictionaryNames,
    required this.termDictionaryOrder,
    this.hasChineseTermDictionary = false,
    this.kanjiDictionaryNames = const <String>{},
    this.hiddenKanjiDictionaryNames = const <String>{},
  });

  /// 什么都不摘的选择：宿主还不知道有哪些词典（词典仓库未就绪）时交给可见性过滤用，
  /// `LookupDocument.withoutDictionaries` 对它原样返回。
  static const DictionarySelection nothingHidden = DictionarySelection(
    hiddenDictionaryNames: <String>{},
    termDictionaryOrder: <String>[],
  );

  /// 不参与本次查词的词典名（术语 / 频率 / 音调，真名）。
  final Set<String> hiddenDictionaryNames;

  /// host 上的**纯汉字型**词典（`type == kanji`）真名。[forRequester] 据此从请求方的
  /// 排除名单里挑出要剔汉字结果的那些。
  final Set<String> kanjiDictionaryNames;

  /// 汉字条目要按名剔除的词典：「汉字」分区里被关掉的那些。
  ///
  /// 不能拿 [hiddenDictionaryNames] 过滤汉字结果：它是**术语**开关，混合词典可以
  /// 「术语关、汉字开」（BUG-3573），按它剔会误删那本的汉字条目。所以汉字部分的排除
  /// 单独成一个集合。app 自己的选择 = 关掉的纯汉字词典 + 汉字部分关掉的混合词典
  /// （`DictionaryRepository.lookupFiltersOf`；这些本来就没装进汉字桶，名单是给查词
  /// 历史回放这类不经引擎的结果用的）；服务端与替对端查词时 = 排除名单 ∩
  /// [kanjiDictionaryNames]。
  final Set<String> hiddenKanjiDictionaryNames;

  /// term 词典的结果顺序（真名）。
  final List<String> termDictionaryOrder;

  /// 启用中的 term 词典里是否有声明为中文的。查词来源语言未知时用它决定是否展开简繁
  /// 变体（反馈 3FY6vTqwV-）；不用来过滤词典。
  final bool hasChineseTermDictionary;

  /// 这份选择的指纹（查词结果缓存键的命名空间用）：隐藏名单（排序后）+ term 顺序 +
  /// 汉字剔除名单。同一个词按两套选择查出的结果不能共用缓存键。
  String get fingerprint {
    final List<String> hidden = hiddenDictionaryNames.toList()..sort();
    final List<String> hiddenKanji = hiddenKanjiDictionaryNames.toList()
      ..sort();
    final String raw =
        '${hidden.join('\u0000')}\u0001${termDictionaryOrder.join('\u0000')}'
        '\u0001${hiddenKanji.join('\u0000')}';
    // FNV-1a 32 位 + 原串长度 + 条目数：哈希冲突会让两套选择共用一个缓存键，
    // 拼上长度与条目数后要同时撞上才会串结果。
    int hash = 0x811c9dc5;
    for (final int unit in raw.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return '${hash.toRadixString(16)}.${raw.length}.'
        '${hidden.length}.${termDictionaryOrder.length}.${hiddenKanji.length}';
  }

  /// 替对端查词时按**请求方**的词典选择改写 host 这份选择（唯一规则）：
  /// * 排除 = [excluded]（请求方说了算，不叠 host 自己的开关；host 没有的名字无害）；
  /// * term 顺序 = [order] 里 host 有的名字在前（按请求方顺序、去重），其余 host 的
  ///   term 词典按 host 顺序接在后面（host 有而请求方没提到的词典照常参与，新词典默认
  ///   启用）；
  /// * 汉字结果剔除 = 排除名单里 host 的纯汉字型词典。
  DictionarySelection forRequester({
    required Set<String> excluded,
    required List<String> order,
  }) {
    final Set<String> hostTerms = termDictionaryOrder.toSet();
    final Set<String> seen = <String>{};
    return DictionarySelection(
      hiddenDictionaryNames: Set<String>.unmodifiable(excluded),
      termDictionaryOrder: List<String>.unmodifiable(<String>[
        for (final String name in order)
          if (hostTerms.contains(name) && seen.add(name)) name,
        for (final String name in termDictionaryOrder)
          if (seen.add(name)) name,
      ]),
      hasChineseTermDictionary: hasChineseTermDictionary,
      kanjiDictionaryNames: kanjiDictionaryNames,
      hiddenKanjiDictionaryNames: Set<String>.unmodifiable(
        excluded.intersection(kanjiDictionaryNames),
      ),
    );
  }
}
