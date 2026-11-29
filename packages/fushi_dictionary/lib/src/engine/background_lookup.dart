part of 'fushidicts.dart';

// ── 一次查词在引擎 isolate 里跑的那一整段 ─────────────────────────────
//
// 「原生 lookup → 逐条把 FFI 结构转成 Dart 对象 → buildLookupDocument → 弹窗 JSON /
// 词条投影」整段在引擎 isolate（`engine_isolate.dart`）里跑：宿主只发一条命令、收一份
// 成品（带着已算好投影的 LookupDocument）。跨 isolate 的消息由**发送方**拷贝，所以
// 成品拷贝成本落在引擎 isolate，宿主收到就是现成对象。

/// 后台查词 isolate 里原始引擎结果缓存的默认字节上限。
const int kDefaultLookupFfiCacheMaxBytes = 32 << 20;

/// 原始引擎结果（[FushiLookupResult] 列表）缓存键的单一真相。格式：
/// `<window.length>:<window>/<maxResults>`，window = [FushiDicts.scanWindowOf]。
///
/// 🔴 **键必须带 [maxResults]**：引擎按该上限 `partial_sort` + `resize` 截断，不同上限
/// 拿到的是不同长度的结果集；load-more 以更大上限重查同一个词，键里不含上限就会命中
/// 上一轮的短结果集，`allLoaded` 随即为 true —— load-more 永久失灵（BUG-1307）。
///
/// 用扫描窗口而不是整串作键：引擎结果只依赖前 [scanLength] + 1 个码点
/// （`lookup.cpp` 的 scan_window + `word_scan.cpp` 的 scan_candidates 只看窗口与
/// 窗口后第一个码点，与 [FushiDicts.matchedLength] 同一份契约）。阅读器传进来的是
/// 「光标到句尾」的整段余文，整串作键时同一位置的不同余文互相命中不了。
///
/// 🔴 **键必须带 [scanLength]**（反馈 ezCjUoU2QM，扫描窗口可设置）：只看窗口长度分不开
/// 不同设置——长 scanLength + 1 个码点的串在 scanLength 与 scanLength + 1 下窗口相同，
/// 候选集却不同。非出厂值时键尾追加 `/s<n>`，出厂值时键与此前逐字相同。
///
/// [chineseSimpToTrad] 为 true（查词语言为中文，引擎会额外试繁體变体）时键尾追加
/// `/zh`：同一个词在中文 / 非中文语境下结果集不同，不能共用缓存。默认 false 时键与
/// 此前逐字相同。
String buildFfiLookupCacheKey({
  required String term,
  required int maxResults,
  int scanLength = FushiDicts.defaultScanLength,
  bool chineseSimpToTrad = false,
}) {
  final String window = FushiDicts.scanWindowOf(term, scanLength: scanLength);
  return '${window.length}:$window/$maxResults'
      '${scanLengthCacheSuffix(scanLength)}'
      '${chineseSimpToTrad ? '/zh' : ''}';
}

/// 扫描窗口长度的缓存键后缀：出厂值为空串（旧键逐字不变），其余 `/s<n>`。
/// 原始引擎结果缓存与 app 的查词结果缓存共用这一份。
String scanLengthCacheSuffix(int scanLength) =>
    scanLength == FushiDicts.defaultScanLength ? '' : '/s$scanLength';

/// [excludedDictionaries]（交给引擎排除的词典）的缓存键后缀。引擎在截断前排除这些
/// 词典，结果集随集合变化，必须单独成键；空集返回空串，旧键逐字不变。名字按码元排序
/// 去掉集合迭代顺序的影响，每个名字带长度前缀，避免名字里的分隔符造成键碰撞。
String excludedDictionariesCacheSuffix(Set<String> excludedDictionaries) {
  if (excludedDictionaries.isEmpty) return '';
  final List<String> names = excludedDictionaries.toList()..sort();
  final StringBuffer out = StringBuffer('/ex');
  for (final String name in names) {
    out
      ..write(':')
      ..write(name.length)
      ..write('.')
      ..write(name);
  }
  return out.toString();
}

/// 粗估一次 FFI lookup 结果列表的常驻字节数（UTF-16 每字符 2 字节 + 每对象固定
/// 开销，宁可高估），只服务缓存的字节封顶。
int estimateFushiLookupResultsBytes(List<FushiLookupResult> results) {
  const int objectOverhead = 64;
  int chars = 0;
  int overhead = objectOverhead;
  for (final FushiLookupResult result in results) {
    overhead += objectOverhead;
    chars += result.matched.length + result.deinflected.length;
    for (final FushiTransformGroup group in result.trace) {
      overhead += objectOverhead;
      chars += group.name.length + group.description.length;
    }
    final FushiTermResult term = result.term;
    chars += term.expression.length + term.reading.length + term.rules.length;
    for (final FushiGlossaryEntry glossary in term.glossaries) {
      overhead += objectOverhead;
      chars +=
          glossary.dictName.length +
          glossary.glossary.length +
          glossary.definitionTags.length +
          glossary.termTags.length;
    }
    for (final FushiFrequencyEntry freq in term.frequencies) {
      overhead += objectOverhead;
      chars += freq.dictName.length;
      for (final FushiFrequency f in freq.frequencies) {
        overhead += objectOverhead;
        chars += f.displayValue.length;
      }
    }
    for (final FushiPitchEntry pitch in term.pitches) {
      overhead += objectOverhead + pitch.pitchPositions.length * 8;
      chars += pitch.dictName.length;
      for (final String transcription in pitch.transcriptions) {
        chars += transcription.length;
      }
    }
  }
  return chars * 2 + overhead;
}

/// 去掉 [excluded] 点名的词典给出的汉字条目（[FushiKanjiResult.dictName] 按真名比）。
///
/// [excluded] 只能放**纯汉字型**词典：混合词典的汉字部分有自己的开关，按术语名单
/// 剔除会误删。App 当 host（[FushiLookupRequest.hiddenKanjiDictionaries]）与无头
/// 服务端（`ServerDictionaryHost`）共用这一份。[excluded] 为空时原样返回。
List<FushiKanjiResult> withoutExcludedKanjiDictionaries(
  List<FushiKanjiResult> results,
  Set<String> excluded,
) {
  if (excluded.isEmpty) return results;
  return <FushiKanjiResult>[
    for (final FushiKanjiResult k in results)
      if (!excluded.contains(k.dictName)) k,
  ];
}

/// 把 [excluded] 词典的频率 / 音调条目从引擎结果里剔掉（释义由引擎的排除集剔除）。
///
/// 引擎的排除集只管术语索引：装进引擎的频率 / 音调词典被排除后不剔，就会照样挂在
/// 词条上。只装载启用词典的宿主（app 自己查词）结果里本来就没有它们，原样返回同一个
/// 列表；装载全部词典的宿主（服务端）与替对端按请求方选择查词时才真的剔。
List<FushiLookupResult> withoutExcludedDictionaryMeta(
  List<FushiLookupResult> results,
  Set<String> excluded,
) {
  if (excluded.isEmpty) return results;
  bool touched = false;
  final List<FushiLookupResult> out = <FushiLookupResult>[];
  for (final FushiLookupResult r in results) {
    final FushiTermResult t = r.term;
    final bool dropFreq = t.frequencies.any(
      (FushiFrequencyEntry f) => excluded.contains(f.dictName),
    );
    final bool dropPitch = t.pitches.any(
      (FushiPitchEntry e) => excluded.contains(e.dictName),
    );
    if (!dropFreq && !dropPitch) {
      out.add(r);
      continue;
    }
    touched = true;
    out.add(
      FushiLookupResult(
        matched: r.matched,
        deinflected: r.deinflected,
        trace: r.trace,
        preprocessorSteps: r.preprocessorSteps,
        term: FushiTermResult(
          expression: t.expression,
          reading: t.reading,
          rules: t.rules,
          glossaries: t.glossaries,
          frequencies: dropFreq
              ? <FushiFrequencyEntry>[
                  for (final FushiFrequencyEntry f in t.frequencies)
                    if (!excluded.contains(f.dictName)) f,
                ]
              : t.frequencies,
          pitches: dropPitch
              ? <FushiPitchEntry>[
                  for (final FushiPitchEntry e in t.pitches)
                    if (!excluded.contains(e.dictName)) e,
                ]
              : t.pitches,
        ),
      ),
    );
  }
  return touched ? out : results;
}

/// 一次后台查词的输入。全部字段都能跨 isolate 发送。
class FushiLookupRequest {
  const FushiLookupRequest({
    required this.text,
    required this.maxResults,
    required this.scanLength,
    this.includeKanji = false,
    this.popupOnly = false,
    this.hiddenDictionaries = const <String>{},
    this.hiddenKanjiDictionaries = const <String>{},
    this.dictionaryOrder = const <String>[],
    this.ffiCacheMaxBytes = kDefaultLookupFfiCacheMaxBytes,
    this.supersedeLane,
    this.chineseSimpToTrad = false,
    this.rubySpans = const <FushiRubySpan>[],
  });

  /// 已清洗的查询串（交给引擎的就是它，结果的 searchTerm 也是它）。
  final String text;

  /// 引擎结果上限 == 本次消费的词头预算（BUG-1307）。
  final int maxResults;

  /// 扫描窗口长度（码点）：调用方在宿主 isolate 上取 [FushiDicts.scanLength]，与它自己
  /// 的结果缓存键用同一个值。后台 isolate 读不到偏好，必须随请求带过去。
  final int scanLength;

  /// 顺带查汉字桶（调用方已判定 [text] 是单个汉字）。
  final bool includeKanji;

  /// 只要 popupJson + bestLength（浏览器扩展 / 远端 popupOnly 快路径），不物化
  /// DictionaryEntry（BUG-1525）。
  final bool popupOnly;

  /// 被用户关掉的词典名，交给引擎当排除集（截断前生效：不占 [maxResults] 名额、
  /// 不影响排序）——本机新查询的可见性只在引擎这一处执行，结果构建期不再过滤；
  /// 原始结果缓存键带它的后缀。
  final Set<String> hiddenDictionaries;

  /// 汉字结果按名剔除的**纯汉字型**词典（[withoutExcludedKanjiDictionaries]）。
  ///
  /// 与 [hiddenDictionaries] 分开：本机关掉的纯汉字词典根本没装进汉字桶，混合词典的
  /// 汉字部分按自己的 `kanjiHidden` 装载、与术语开关无关（BUG-3573）——按
  /// [hiddenDictionaries] 过滤汉字结果会把「术语关、汉字开」的混合词典的汉字条目误删。
  /// 替对端查词时请求方的排除名单只按名字，其中的纯汉字词典由调用方挑出来放这里
  /// （与服务端 host 的 `ServerDictionaryHost` 同一判据）。
  final Set<String> hiddenKanjiDictionaries;

  /// 词典管理页的 term 词典顺序。
  final List<String> dictionaryOrder;

  /// 后台原始结果缓存的字节上限（低内存模式由调用方收紧）。
  final int ffiCacheMaxBytes;

  /// 非 null 时：同 lane 里还没开始执行的旧请求被本请求取代（见 [LookupJobScheduler]）。
  /// 只给自带代次检查、拿到被取代的空结果也无害的调用方用。
  final String? supersedeLane;

  /// 查询语言为中文：引擎额外试简体 → 繁體拼写（原形结果照常在），原始结果缓存键带 `/zh`。
  final bool chineseSimpToTrad;

  /// 查询串里带来源振假名的基字（以 [text] 为坐标系）。非空时引擎在同匹配长度的结果里
  /// 让读音吻合 ruby 的排前（截断前生效）；原始结果缓存键带 ruby 后缀。
  final List<FushiRubySpan> rubySpans;
}

/// 后台查词的产出。
class FushiLookupOutcome {
  const FushiLookupOutcome({
    this.result,
    this.popupDocument,
    this.superseded = false,
    this.ffiCacheHit = false,
    this.ffiCacheMicros = 0,
    this.ffiLookupMicros = 0,
    this.buildMicros = 0,
  });

  /// 被同 lane 的更新请求取代、或后台关停时还没开始执行：没有任何结果，调用方不得
  /// 把它当成「查不到」写进缓存。
  const FushiLookupOutcome.dropped()
    : result = null,
      popupDocument = null,
      superseded = true,
      ffiCacheHit = false,
      ffiCacheMicros = 0,
      ffiLookupMicros = 0,
      buildMicros = 0;

  /// 完整模式：词条结果（词条与弹窗 JSON 两个投影都已在后台算好，带汉字结果），或
  /// 没有词条命中但汉字桶命中时的纯汉字结果；都没有为 null。
  final DictionarySearchResult? result;

  /// popupOnly 模式：引擎有结果时的文档（只算了弹窗 JSON 投影，不物化词条，
  /// BUG-1525）；引擎无结果为 null。
  final LookupDocument? popupDocument;

  /// popupOnly 模式：引擎有结果时的弹窗 JSON；引擎无结果为 null。
  String? get popupJson => popupDocument?.toPopupJson();

  /// popupOnly 模式：全部引擎结果里最长的 matched（UTF-16）。隐藏词典已在引擎里
  /// 排除，只命中隐藏词典的词不贡献长度（与完整模式的 bestLength 同口径）。
  int get bestLength => popupDocument?.bestLength ?? 0;

  final bool superseded;

  /// 诊断：原始引擎结果是否命中后台缓存，以及各段耗时（后台 isolate 内测得）。
  final bool ffiCacheHit;
  final int ffiCacheMicros;
  final int ffiLookupMicros;
  final int buildMicros;
}

/// 引擎 isolate 里跑的那一整段。
FushiLookupOutcome _computeLookupOutcome({
  required FushidictsFfiBindings bindings,
  required Pointer<Void> handle,
  required FushiLookupRequest request,
  required FushiLookupFfiCache? cache,
}) {
  final Stopwatch watch = Stopwatch()..start();
  // ruby 与排除词典都改变引擎的排序与截断结果：各自单独成键（都为空时键逐字不变）。
  final String cacheKey =
      buildFfiLookupCacheKey(
        term: request.text,
        maxResults: request.maxResults,
        scanLength: request.scanLength,
        chineseSimpToTrad: request.chineseSimpToTrad,
      ) +
      rubySpansCacheSuffix(request.rubySpans) +
      excludedDictionariesCacheSuffix(request.hiddenDictionaries);
  List<FushiLookupResult>? ffiResults = cache?.get(cacheKey);
  final int ffiCacheMicros = watch.elapsedMicroseconds;
  final bool ffiCacheHit = ffiResults != null;
  int ffiLookupMicros = 0;
  if (ffiResults == null) {
    // 🔴 引擎上限 == 本次真正要消费的词头预算（BUG-1307）。`lookup.cpp` 在
    // `partial_sort` + `resize(max_results)` **之后**才对存活的每条结果做
    // `materialize()`（逐 glossary zstd 解压，每条落在 blobs.bin 的随机偏移上）。
    // 输出逐字不变，三条理由（改这里前必须逐条复核）：
    // 1. `partial_sort` 的比较器没动，top-N 的集合与顺序不变；
    // 2. `query.cpp` 的 `query_raw` 里 `glossaries.push_back` 无条件执行，每个返回的
    //    term 至少带一条 glossary —— N 个结果必然凑够 N 个词头，构建期的
    //    maximumTerms 预算先于结果数耗尽；
    // 3. `bestLength` 取 `matched` 的最大 UTF-16 长度，而所有 `matched` 都是同一个
    //    查询串的前缀（`scan_candidates` 只产出前缀），最长者必在 `partial_sort` 后
    //    排首位、永远落在 top-N 内。
    final int lookupStart = watch.elapsedMicroseconds;
    ffiResults = FushiDictsEngine._lookupWith(
      bindings,
      handle,
      request.text,
      maxResults: request.maxResults,
      scanLength: request.scanLength,
      chineseSimpToTrad: request.chineseSimpToTrad,
      rubySpans: request.rubySpans,
      excludedDictionaries: request.hiddenDictionaries,
    );
    ffiLookupMicros = watch.elapsedMicroseconds - lookupStart;
    if (ffiResults.isNotEmpty) {
      cache?.put(cacheKey, ffiResults, maxBytes: request.ffiCacheMaxBytes);
    }
  }

  // 排除词典的频率 / 音调条目在文档成形前剔掉（缓存里留的是引擎原样结果：键带排除
  // 集后缀，剔除本身是纯函数）。
  ffiResults = withoutExcludedDictionaryMeta(
    ffiResults,
    request.hiddenDictionaries,
  );

  // 结果文档只建这一次；弹窗 JSON 与词条都是它的投影，在后台算好后随文档一起过
  // isolate 边界（发送方拷贝），UI isolate 收到就是成品。
  final int buildStart = watch.elapsedMicroseconds;
  if (request.popupOnly) {
    if (ffiResults.isEmpty) {
      return FushiLookupOutcome(
        ffiCacheHit: ffiCacheHit,
        ffiCacheMicros: ffiCacheMicros,
        ffiLookupMicros: ffiLookupMicros,
      );
    }
    final LookupDocument document = buildLookupDocument(
      results: ffiResults,
      maximumTerms: request.maxResults,
      dictionaryOrder: request.dictionaryOrder,
    )..toPopupJson();
    return FushiLookupOutcome(
      popupDocument: document,
      ffiCacheHit: ffiCacheHit,
      ffiCacheMicros: ffiCacheMicros,
      ffiLookupMicros: ffiLookupMicros,
      buildMicros: watch.elapsedMicroseconds - buildStart,
    );
  }

  // 汉字桶与 term 索引正交：单个汉字既可能是词头也可能是汉字条目，两边各查各的，
  // 汉字结果进同一份文档；没有词条命中时是一份纯汉字文档（TODO-094 S4）。
  final List<FushiKanjiResult> kanjiResults = request.includeKanji
      ? withoutExcludedKanjiDictionaries(
          FushiDictsEngine._queryKanjiWith(bindings, handle, request.text),
          request.hiddenKanjiDictionaries,
        )
      : const <FushiKanjiResult>[];

  DictionarySearchResult? result;
  if (ffiResults.isNotEmpty || kanjiResults.isNotEmpty) {
    final LookupDocument document = buildLookupDocument(
      results: ffiResults,
      maximumTerms: request.maxResults,
      dictionaryOrder: request.dictionaryOrder,
      kanji: kanjiResults,
    );
    if (!document.isEmpty) {
      document
        ..toPopupJson()
        ..entries;
      result = DictionarySearchResult.ofDocument(
        searchTerm: request.text,
        document: document,
      );
    }
  }
  return FushiLookupOutcome(
    result: result,
    ffiCacheHit: ffiCacheHit,
    ffiCacheMicros: ffiCacheMicros,
    ffiLookupMicros: ffiLookupMicros,
    buildMicros: watch.elapsedMicroseconds - buildStart,
  );
}

/// 后台 isolate 里的原始引擎结果 LRU（按字节封顶）。
///
/// 按引擎实例代次（[FushiDictsEngine.serial]）整体失效：词典集合的任何变化（增删、
/// 重排、开关、覆盖导入、释放映射）都会换一个新实例，旧实例的结果一条都不能再用。
/// 顺序 / 译文只作用在结果构建期，不进这份缓存；隐藏词典进引擎（排除集），由缓存键后缀区分。
///
/// 只在引擎 isolate 里实例化；公开只为了单测它的淘汰与失效规则。
@visibleForTesting
class FushiLookupFfiCache {
  static const int _maxEntries = 2000;

  int _engineSerial = -1;
  int _bytes = 0;

  /// 当前缓存的条数。
  int get length => _entries.length;

  /// 当前记账的估算字节数。
  int get bytes => _bytes;
  final LinkedHashMap<String, ({List<FushiLookupResult> results, int bytes})>
  _entries =
      LinkedHashMap<String, ({List<FushiLookupResult> results, int bytes})>();

  void bindEngine(int serial) {
    if (serial == _engineSerial) return;
    _engineSerial = serial;
    clear();
  }

  void clear() {
    _entries.clear();
    _bytes = 0;
  }

  List<FushiLookupResult>? get(String key) {
    final ({List<FushiLookupResult> results, int bytes})? hit = _entries.remove(
      key,
    );
    if (hit == null) return null;
    _entries[key] = hit; // 移到最新
    return hit.results;
  }

  void put(
    String key,
    List<FushiLookupResult> results, {
    required int maxBytes,
  }) {
    final int size = estimateFushiLookupResultsBytes(results);
    final ({List<FushiLookupResult> results, int bytes})? old = _entries.remove(
      key,
    );
    if (old != null) _bytes -= old.bytes;
    if (size > maxBytes) return; // 单条就超预算：不缓存，也不挤掉别人
    _entries[key] = (results: results, bytes: size);
    _bytes += size;
    while (_bytes > maxBytes || _entries.length > _maxEntries) {
      final String oldest = _entries.keys.first;
      _bytes -= _entries.remove(oldest)!.bytes;
    }
  }
}
