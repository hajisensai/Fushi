/// 查词结果的**唯一规范模型** [LookupDocument]（零 Flutter）。
///
/// 一次查词的结果只在这里建一次：[buildLookupDocument]（引擎结果行 → 文档，后台查词
/// isolate 里跑）、[LookupDocument.fromEntries]（历史 / 对端完整结果 / game stream 的
/// 反序列化）、[mergeLookupDocuments]（本机 + 已配对电脑）。弹窗 JSON
/// （[LookupDocument.toPopupJson]）和词条列表（[LookupDocument.entries]）都是它的纯投影，
/// 不存在第二份各自构建的表示：分组、词头预算、词典顺序、读音补全、频率 / 音高去重
/// 这些规则只写在本文件。
///
/// [LookupDocument] 的构造器是私有的——库外拿不到别的造法，新增一个结果字段或规则
/// 只改这里。
library;

import 'dart:convert';
import 'dart:math';

import '../engine/fushidicts_models.dart';
import '../language/language.dart';
import 'dictionary_selection.dart';
import '../models/dictionary_entry.dart';

/// 一条引擎结果行里与释义无关、整行共用的那部分：命中的原文片段、还原出的词典形、
/// 变形标签、频率与音高。
///
/// 词条投影（[DictionaryEntry.extra]）逐条带的就是它——同一行的 N 条释义共用同一个
/// 实例，[extraTail] 只编码一次。
final class LookupSource {
  LookupSource({
    required this.reading,
    required this.matched,
    required this.deinflected,
    required this.tags,
    required this.frequencies,
    required this.pitches,
  });

  /// [reading] 是这一行补全后的读音（[resolvedLookupReading]）。
  factory LookupSource.ofResult(
    FushiLookupResult r, {
    required String reading,
  }) => LookupSource(
    reading: reading,
    matched: r.matched,
    deinflected: r.deinflected,
    tags: buildDeinflectionTags(
      matched: r.matched,
      deinflected: r.deinflected,
      trace: r.trace,
    ),
    frequencies: r.term.frequencies,
    pitches: r.term.pitches,
  );

  /// 这一行自己的读音（补全后）。词条投影逐条写它：同一个词头里「读音留空」与
  /// 「读音同表记」的行可以并存（BUG-791 只归一分组 key，不改各行存的读音）。
  final String reading;
  final String matched;
  final String deinflected;

  /// 变形标签，**英文原文**（[buildDeinflectionTags] 的成品，含文本变体回落）。只在
  /// 显示投影（[LookupDocument.toPopupJson]）里翻译；持久化的 extra 存原文（BUG-2038）。
  final List<DeinflectionTag> tags;
  final List<FushiFrequencyEntry> frequencies;
  final List<FushiPitchEntry> pitches;

  /// [DictionaryEntry.extra] 里从 `"matched"` 到结尾的那一段（不含开头的 `{`）。
  /// 输出与历史格式逐字节相同：`jsonEncode(Map)` 按插入顺序、以 `,` 无空白分隔。
  late final String extraTail = jsonEncode(<String, Object?>{
    'matched': matched,
    'deinflected': deinflected,
    'deinflectionTrace': deinflectionTagsToJson(tags),
    'frequencies': <Map<String, Object?>>[
      for (final FushiFrequencyEntry f in frequencies)
        <String, Object?>{
          'dictName': f.dictName,
          'values': <Map<String, Object?>>[
            for (final FushiFrequency v in f.frequencies)
              <String, Object?>{'value': v.value, 'display': v.displayValue},
          ],
        },
    ],
    'pitches': <Map<String, Object?>>[
      for (final FushiPitchEntry p in pitches)
        <String, Object?>{
          'dictName': p.dictName,
          'positions': p.pitchPositions,
          'patterns': p.patterns,
          'transcriptions': p.transcriptions,
        },
    ],
  }).substring(1);
}

/// 一条释义：哪本词典、内容、标签，以及它出自哪一条引擎结果行。
final class LookupGlossary {
  const LookupGlossary({
    required this.dictionary,
    required this.content,
    required this.definitionTags,
    required this.termTags,
    required this.source,
    this.remote = false,
  });

  final String dictionary;

  /// 引擎给的释义原文：structured-content 的 JSON 文本，或纯文本。
  final String content;
  final String definitionTags;
  final String termTags;
  final LookupSource source;

  /// 这条释义由已配对电脑查出（弹窗在词典标题旁画服务器小图标）。
  final bool remote;

  LookupGlossary _copy({LookupSource? source, bool? remote}) => LookupGlossary(
    dictionary: dictionary,
    content: content,
    definitionTags: definitionTags,
    termTags: termTags,
    source: source ?? this.source,
    remote: remote ?? this.remote,
  );
}

/// 一个词头（表记 + 有效读音）：一张弹窗卡片。
final class LookupHeadword {
  const LookupHeadword({
    required this.expression,
    required this.reading,
    required this.head,
    required this.frequencies,
    required this.pitches,
    required this.glossaries,
  });

  final String expression;

  /// 补全后的读音（空 = 没有显式读音，见 [soleExplicitReadings]）。
  final String reading;

  /// 卡片表头用的那一行：命中片段与变形链取自同一条引擎结果行，两者不会错位。
  final LookupSource head;

  /// 整个词头的频率 / 音高（各行去重后的并集）。
  final List<FushiFrequencyEntry> frequencies;
  final List<FushiPitchEntry> pitches;

  /// 已按词典顺序排好的释义。
  final List<LookupGlossary> glossaries;

  String get matched => head.matched;

  /// 分组 key：表记 + 有效读音（空读音 = 表记，BUG-791）。
  String get key => _headwordKey(expression, reading);

  int get _matchedLength {
    int length = head.matched.length;
    for (final LookupGlossary g in glossaries) {
      length = max(length, g.source.matched.length);
    }
    return length;
  }
}

String _headwordKey(String expression, String reading) =>
    '$expression\n${reading.isEmpty ? expression : reading}';

/// 查词结果文档。不可变；[entries] 与 [toPopupJson] 是惰性投影，各自只算一次。
final class LookupDocument {
  LookupDocument._({
    required this.headwords,
    required this.kanji,
    required this.bestLength,
    required this.truncated,
    required this.headwordCount,
    List<DictionaryEntry>? entries,
  }) : _entries = entries;

  /// 没有任何结果的文档。
  factory LookupDocument.empty() => LookupDocument._(
    headwords: const <LookupHeadword>[],
    kanji: const <FushiKanjiResult>[],
    bestLength: 0,
    truncated: false,
    headwordCount: 0,
    entries: const <DictionaryEntry>[],
  );

  /// 只有汉字卡、没有词条命中的文档。
  factory LookupDocument.kanjiOnly(List<FushiKanjiResult> kanji) =>
      LookupDocument._(
        headwords: const <LookupHeadword>[],
        kanji: kanji,
        bestLength: 0,
        truncated: false,
        headwordCount: 0,
        entries: const <DictionaryEntry>[],
      );

  /// 从词条列表反建文档——持久化 / 线上格式（`DictionarySearchResult.toJson` 的
  /// `entries`）的**唯一**反序列化入口：查词历史、对端的完整结果、game stream。
  ///
  /// 词头按 (表记, 有效读音) 归组，组序与组内顺序都取 [entries] 的现有顺序（写出时
  /// 已按词典顺序排过）。extra 相同的词条出自同一条引擎结果行，归到同一个
  /// [LookupSource]。老 extra（没有 `deinflectionTrace`）靠 matched / deinflected 现算
  /// 标签；解析不了的 extra 按「没有元数据」处理。
  ///
  /// [bestLength] / [truncated] / [headwordCount] 是写出方记下的事实，原样带回；
  /// [headwordCount] 缺省时取实际词头数。
  factory LookupDocument.fromEntries(
    List<DictionaryEntry> entries, {
    List<FushiKanjiResult> kanji = const <FushiKanjiResult>[],
    int bestLength = 0,
    bool truncated = false,
    int? headwordCount,
  }) {
    final List<_HeadwordDraft> drafts = <_HeadwordDraft>[];
    final Map<String, _HeadwordDraft> byKey = <String, _HeadwordDraft>{};
    for (final DictionaryEntry entry in entries) {
      final String key = _headwordKey(entry.word, entry.reading);
      final _HeadwordDraft draft = byKey.putIfAbsent(key, () {
        final _HeadwordDraft created = _HeadwordDraft(
          expression: entry.word,
          reading: entry.reading,
        );
        drafts.add(created);
        return created;
      });
      final Map<String, dynamic>? extra = _decodeExtra(entry.extra);
      final LookupSource source = draft.sourceBySignature.putIfAbsent(
        '${entry.reading}\n${_extraSignature(entry.extra)}',
        () => _sourceFromExtra(extra, entry.word, entry.reading),
      );
      draft.add(
        LookupGlossary(
          dictionary: entry.dictionaryName,
          content: entry.meaning,
          definitionTags: extra?['definitionTags']?.toString() ?? '',
          termTags: extra?['termTags']?.toString() ?? '',
          source: source,
        ),
      );
    }
    final List<LookupHeadword> headwords = <LookupHeadword>[
      for (final _HeadwordDraft draft in drafts) draft.build(),
    ];
    return LookupDocument._(
      headwords: headwords,
      kanji: kanji,
      bestLength: bestLength,
      truncated: truncated,
      headwordCount: headwordCount ?? headwords.length,
      entries: entries,
    );
  }

  final List<LookupHeadword> headwords;

  /// 单字查询的汉字词典结果（与词条正交：一个字可以既是词头又是汉字条目）。
  final List<FushiKanjiResult> kanji;

  /// 最长的命中片段（UTF-16 码元数），决定原文高亮多长。
  final int bestLength;

  /// 是否因词头预算被截断（还有词头没返回）。
  final bool truncated;

  /// distinct 词头数（「加载更多」的基数，BUG-1478）。
  final int headwordCount;

  List<DictionaryEntry>? _entries;
  String? _popupJson;

  /// 最近一次 [withoutDictionaries] 的入参与产物（同一份结果反复渲染时不重建）。
  Set<String>? _visibleHidden;
  Set<String>? _visibleHiddenKanji;
  LookupDocument? _visibleDocument;

  /// 这份文档在 [selection] 下该显示的那一份（[withoutDictionaries] 的
  /// [DictionarySelection] 入口）。
  LookupDocument visibleUnder(DictionarySelection selection) =>
      withoutDictionaries(
        hidden: selection.hiddenDictionaryNames,
        hiddenKanji: selection.hiddenKanjiDictionaryNames,
      );

  /// 这份文档在「[hidden] 点名的词典被关掉、[hiddenKanji] 点名的词典的汉字部分被
  /// 关掉」时该显示的那一份——**词典可见性的唯一实现**：
  ///
  /// * [hidden] 词典的释义不在里面（只剩它们的词头整个不出现），它们的频率 / 音高
  ///   也不在里面（词头上的并集与每条释义所在结果行上的都摘）；
  /// * [hiddenKanji] 词典的汉字条目不在里面（汉字部分有自己的开关，不能拿 [hidden]
  ///   剔：混合词典可以「术语关、汉字开」，BUG-3573）。
  ///
  /// 本机新查询在引擎里先按 [hidden] 排除了释义（截断前生效），文档成形之后同样过这
  /// 一步（摘频率 / 音高 / 汉字）；**不经引擎的结果**（查词历史是关掉词典之前录下的、
  /// 对端 / game stream 的结果没按本机的选择查）只靠这一步。宿主把词条交给渲染方
  /// （弹窗 JS、原生卡片）之前一律过这一步，渲染方自己不再过滤。没有任何一条点名在
  /// 两个集合里时原样返回 `this`（不分配、不重建）。
  ///
  /// [bestLength] / [truncated] 是写出方记下的事实，原样保留；词头数按剩下的重算。
  LookupDocument withoutDictionaries({
    required Set<String> hidden,
    Set<String> hiddenKanji = const <String>{},
  }) {
    if (hidden.isEmpty && hiddenKanji.isEmpty) return this;
    if (!_mentionsAny(hidden, hiddenKanji)) return this;
    final Set<String>? last = _visibleHidden;
    final Set<String>? lastKanji = _visibleHiddenKanji;
    if (last != null &&
        lastKanji != null &&
        _sameSet(last, hidden) &&
        _sameSet(lastKanji, hiddenKanji)) {
      return _visibleDocument!;
    }
    bool keepFrequency(FushiFrequencyEntry f) => !hidden.contains(f.dictName);
    bool keepPitch(FushiPitchEntry p) => !hidden.contains(p.dictName);
    // 结果行按身份换成摘过频率 / 音高的那一份：同一行的 N 条释义仍共用同一个实例。
    final Map<LookupSource, LookupSource> sources =
        Map<LookupSource, LookupSource>.identity();
    LookupSource visibleSource(LookupSource s) => sources.putIfAbsent(s, () {
      if (s.frequencies.every(keepFrequency) && s.pitches.every(keepPitch)) {
        return s;
      }
      return LookupSource(
        reading: s.reading,
        matched: s.matched,
        deinflected: s.deinflected,
        tags: s.tags,
        frequencies: <FushiFrequencyEntry>[
          for (final FushiFrequencyEntry f in s.frequencies)
            if (keepFrequency(f)) f,
        ],
        pitches: <FushiPitchEntry>[
          for (final FushiPitchEntry p in s.pitches)
            if (keepPitch(p)) p,
        ],
      );
    });
    final List<LookupHeadword> kept = <LookupHeadword>[];
    for (final LookupHeadword h in headwords) {
      final List<LookupGlossary> glossaries = <LookupGlossary>[
        for (final LookupGlossary g in h.glossaries)
          if (!hidden.contains(g.dictionary))
            identical(visibleSource(g.source), g.source)
                ? g
                : g._copy(source: visibleSource(g.source)),
      ];
      if (glossaries.isEmpty) continue;
      final bool sameGlossaries =
          glossaries.length == h.glossaries.length &&
          Iterable<int>.generate(
            glossaries.length,
          ).every((int i) => identical(glossaries[i], h.glossaries[i]));
      final bool sameMeta =
          h.frequencies.every(keepFrequency) && h.pitches.every(keepPitch);
      if (sameGlossaries &&
          sameMeta &&
          identical(visibleSource(h.head), h.head)) {
        kept.add(h);
        continue;
      }
      // 表头那一行的释义全被摘掉时，改用剩下第一条释义的来源行。
      final LookupSource head =
          h.glossaries.any(
            (LookupGlossary g) =>
                identical(g.source, h.head) && !hidden.contains(g.dictionary),
          )
          ? visibleSource(h.head)
          : glossaries.first.source;
      kept.add(
        LookupHeadword(
          expression: h.expression,
          reading: h.reading,
          head: head,
          frequencies: <FushiFrequencyEntry>[
            for (final FushiFrequencyEntry f in h.frequencies)
              if (keepFrequency(f)) f,
          ],
          pitches: <FushiPitchEntry>[
            for (final FushiPitchEntry p in h.pitches)
              if (keepPitch(p)) p,
          ],
          glossaries: glossaries,
        ),
      );
    }
    final List<FushiKanjiResult> visibleKanji = hiddenKanji.isEmpty
        ? kanji
        : <FushiKanjiResult>[
            for (final FushiKanjiResult k in kanji)
              if (!hiddenKanji.contains(k.dictName)) k,
          ];
    _visibleHidden = Set<String>.of(hidden);
    _visibleHiddenKanji = Set<String>.of(hiddenKanji);
    return _visibleDocument = LookupDocument._(
      headwords: kept,
      kanji: visibleKanji.length == kanji.length ? kanji : visibleKanji,
      bestLength: bestLength,
      truncated: truncated,
      headwordCount: kept.length,
    );
  }

  /// 有没有任何释义 / 频率 / 音高点名在 [hidden] 里、任何汉字条目点名在 [hiddenKanji] 里。
  bool _mentionsAny(Set<String> hidden, Set<String> hiddenKanji) {
    for (final FushiKanjiResult k in kanji) {
      if (hiddenKanji.contains(k.dictName)) return true;
    }
    if (hidden.isEmpty) return false;
    for (final LookupHeadword h in headwords) {
      for (final FushiFrequencyEntry f in h.frequencies) {
        if (hidden.contains(f.dictName)) return true;
      }
      for (final FushiPitchEntry p in h.pitches) {
        if (hidden.contains(p.dictName)) return true;
      }
      for (final LookupGlossary g in h.glossaries) {
        if (hidden.contains(g.dictionary)) return true;
        for (final FushiFrequencyEntry f in g.source.frequencies) {
          if (hidden.contains(f.dictName)) return true;
        }
        for (final FushiPitchEntry p in g.source.pitches) {
          if (hidden.contains(p.dictName)) return true;
        }
      }
    }
    return false;
  }

  static bool _sameSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  bool get isEmpty => headwords.isEmpty && kanji.isEmpty;

  /// 词条投影：一条释义一个 [DictionaryEntry]，[DictionaryEntry.extra] 逐条带整行的
  /// matched / deinflected / 变形链 / 频率 / 音高——这是查词历史与互联 `/api` 完整模式
  /// 的持久化 / 线上格式，字节不变。同一行的 extra 尾段只编码一次、逐条拼接。
  List<DictionaryEntry> get entries => _entries ??= <DictionaryEntry>[
    for (final LookupHeadword h in headwords)
      for (final LookupGlossary g in h.glossaries)
        DictionaryEntry(
          dictionaryName: g.dictionary,
          word: h.expression,
          reading: g.source.reading,
          meaning: g.content,
          extra:
              '{"definitionTags":${jsonEncode(g.definitionTags)},'
              '"termTags":${jsonEncode(g.termTags)},${g.source.extraTail}',
        ),
  ];

  /// 弹窗投影：`popup.js` 的 `window.lookupEntries`，也是浏览器扩展 / `/api` 的
  /// `popupJson` 线上格式。变形标签在这里按当前界面语言翻译（显示路径）。
  ///
  /// 只算一次并记在文档上：词典引擎 isolate 建完文档就调一次，成品随文档一起过
  /// isolate 边界，UI isolate 拿到的是现成的串。
  String toPopupJson() => _popupJson ??= _encodePopupJson();

  /// 已经算好的弹窗 JSON（没算过为 null）。只给按字节估算缓存体积的地方用，
  /// 不触发编码。
  String? get popupJsonIfBuilt => _popupJson;

  String _encodePopupJson() {
    final StringBuffer sb = StringBuffer('[');
    for (int i = 0; i < headwords.length; i++) {
      if (i > 0) sb.write(',');
      final LookupHeadword h = headwords[i];
      sb
        ..write('{"expression":')
        ..write(jsonEncode(h.expression))
        ..write(',"reading":')
        ..write(jsonEncode(h.reading))
        ..write(',"matched":')
        ..write(jsonEncode(h.head.matched))
        ..write(',"rules":[],"deinflectionTrace":')
        ..write(
          jsonEncode(
            deinflectionTagsToJson(localizeDeinflectionTags(h.head.tags)),
          ),
        )
        ..write(',"glossaries":[');
      for (int j = 0; j < h.glossaries.length; j++) {
        if (j > 0) sb.write(',');
        final LookupGlossary g = h.glossaries[j];
        final String m = g.content;
        sb
          ..write('{"dictionary":')
          ..write(jsonEncode(g.dictionary))
          ..write(',"content":')
          // 引擎给的 structured-content 已是合法 JSON：原样嵌入，省一次解码 + 重编码。
          ..write(
            m.isNotEmpty && (m[0] == '[' || m[0] == '{') ? m : jsonEncode(m),
          )
          ..write(',"definitionTags":')
          ..write(jsonEncode(g.definitionTags))
          ..write(',"termTags":')
          ..write(jsonEncode(g.termTags));
        if (g.remote) sb.write(',"$kRemoteGlossaryKey":true');
        sb.write('}');
      }
      sb.write('],"frequencies":[');
      for (int fi = 0; fi < h.frequencies.length; fi++) {
        if (fi > 0) sb.write(',');
        final FushiFrequencyEntry f = h.frequencies[fi];
        sb
          ..write('{"dictionary":')
          ..write(jsonEncode(f.dictName))
          ..write(',"frequencies":[');
        for (int k = 0; k < f.frequencies.length; k++) {
          if (k > 0) sb.write(',');
          sb
            ..write('{"value":')
            ..write(f.frequencies[k].value)
            ..write(',"displayValue":')
            ..write(jsonEncode(f.frequencies[k].displayValue))
            ..write('}');
        }
        sb.write(']}');
      }
      sb.write('],"pitches":[');
      for (int pi = 0; pi < h.pitches.length; pi++) {
        if (pi > 0) sb.write(',');
        final FushiPitchEntry p = h.pitches[pi];
        sb
          ..write('{"dictionary":')
          ..write(jsonEncode(p.dictName))
          ..write(',"pitchPositions":')
          ..write(jsonEncode(p.pitchPositions))
          ..write(',"patterns":')
          ..write(jsonEncode(p.patterns))
          ..write(',"transcriptions":')
          ..write(jsonEncode(p.transcriptions))
          ..write('}');
      }
      sb.write(']}');
    }
    sb.write(']');
    return sb.toString();
  }

  /// 换一组汉字结果，词条部分（连同已算好的投影）原样共用。
  LookupDocument withKanji(List<FushiKanjiResult> kanji) => LookupDocument._(
    headwords: headwords,
    kanji: kanji,
    bestLength: bestLength,
    truncated: truncated,
    headwordCount: headwordCount,
    entries: _entries,
  ).._popupJson = _popupJson;

  /// 每条释义都标成「来自已配对电脑」的副本（没有释义时返回自身）。
  LookupDocument markedRemote() {
    if (headwords.isEmpty) return this;
    return LookupDocument._(
      headwords: <LookupHeadword>[
        for (final LookupHeadword h in headwords)
          LookupHeadword(
            expression: h.expression,
            reading: h.reading,
            head: h.head,
            frequencies: h.frequencies,
            pitches: h.pitches,
            glossaries: <LookupGlossary>[
              for (final LookupGlossary g in h.glossaries)
                g.remote ? g : g._copy(remote: true),
            ],
          ),
      ],
      kanji: kanji,
      bestLength: bestLength,
      truncated: truncated,
      headwordCount: headwordCount,
      // 标记只进弹窗投影，词条投影不变。
      entries: _entries,
    );
  }
}

/// 弹窗释义对象上「来自服务器」的标记键（值恒为 `true`；本机释义不带，浏览器扩展与
/// 旧弹窗见不到它，渲染不变）。
const String kRemoteGlossaryKey = 'remote';

/// 引擎结果行 → [LookupDocument]。**全仓唯一的结果构建器**。
///
/// * 词头预算 [maximumTerms] 的单位是**词头**（表记 + 有效读音），不是释义行
///   （BUG-1472）；超出预算时停下并置 [LookupDocument.truncated]。
/// * 空读音行（MDX / StarDict / DSL 这类 simple dict）并入同表记唯一的显式读音组
///   （BUG-2753，[soleExplicitReadings]）；空读音等价于「读音同表记」（BUG-791）。
/// * 释义按**词头组**内的 [dictionaryOrder] 稳定排序（BUG-2579）；不在名单里的词典
///   排最后，同一词典的多条释义保持引擎给的相对顺序。
/// * 表头行：组里第一条有变形的行（matched ≠ 表记），都没有变形就是第一行。matched
///   与变形链取自同一行。
/// * 频率 / 音高按 (词典, 值) 去重后取并集。音高的去重键带 patterns 与
///   transcriptions：IPA 条目没有音高数字、纯 pattern 条目没有 positions，只按
///   positions 去重会把同一本词典的不同记录压成一条。
///
/// 可见性**不在这里过滤**：被关掉的词典由引擎的排除集在截断前排除，结果行里本来
/// 就没有它们（见 `DictionarySelection`）。
LookupDocument buildLookupDocument({
  required List<FushiLookupResult> results,
  required int maximumTerms,
  List<String> dictionaryOrder = const <String>[],
  List<FushiKanjiResult> kanji = const <FushiKanjiResult>[],
}) {
  final Map<String, String> soleReadings = soleExplicitReadings(results);
  final Map<String, _HeadwordDraft> byKey = <String, _HeadwordDraft>{};
  final List<_HeadwordDraft> drafts = <_HeadwordDraft>[];
  int bestLength = 0;
  bool truncated = false;
  for (final FushiLookupResult r in results) {
    if (r.term.glossaries.isEmpty) continue;
    // 触发截断的那一行也计入（引擎按命中长度降序给行，最长者恒在首位，这里只是
    // 与历史口径保持一致）。
    if (r.matched.length > bestLength) bestLength = r.matched.length;
    final String key = lookupHeadwordKey(r, soleReadings: soleReadings);
    _HeadwordDraft? draft = byKey[key];
    if (draft == null) {
      if (drafts.length >= maximumTerms) {
        truncated = true;
        break;
      }
      draft = byKey[key] = _HeadwordDraft(
        expression: r.term.expression,
        // 空读音行可能先于显式读音行建组（词典顺序在 MDX 前）：取补全后的读音。
        reading: resolvedLookupReading(r, soleReadings),
      );
      drafts.add(draft);
    }
    final LookupSource source = LookupSource.ofResult(
      r,
      reading: resolvedLookupReading(r, soleReadings),
    );
    for (final FushiGlossaryEntry g in r.term.glossaries) {
      draft.add(
        LookupGlossary(
          dictionary: g.dictName,
          content: g.glossary,
          definitionTags: g.definitionTags,
          termTags: g.termTags,
          source: source,
        ),
      );
    }
  }
  final Map<String, int> rank = _rankOf(dictionaryOrder);
  return LookupDocument._(
    headwords: <LookupHeadword>[
      for (final _HeadwordDraft draft in drafts) draft.build(rank: rank),
    ],
    kanji: kanji,
    bestLength: bestLength,
    truncated: truncated,
    headwordCount: drafts.length,
  );
}

/// 本机文档 [local] 与已配对电脑的文档 [remote] 合并成一份。
///
/// * 去重按词典名：[remote] 里属于 [localDictionaryNames]（本机引擎这次真正参与查词
///   的词典）的释义丢掉，留本机那份；因此变空的词头整组丢掉。留下的释义标 `remote`。
/// * 分组 key = 表记 + 有效读音；空读音组若该表记在两边合起来只有一个显式读音，就
///   并进那个读音组（与 [soleExplicitReadings] 同一口径）。
/// * 组内释义按 [dictionaryOrder] 稳定排序，排序前的初始顺序是服务器在前、本机在后。
/// * 表头行取命中最长的那一边，同长服务器优先。
/// * 两边都有的组，频率 / 音高按词典名取并集：本机有的词典用本机的记录，服务器只补
///   本机没有的词典；组里每条释义的来源行也换成这份并集（制卡字段读它）。
/// * 组序：命中长度降序（与引擎主键一致），同长度稳定、服务器组在只有本机的组之前；
///   截到 [maximumTerms] 组。`headwordCount` = 结果里实际的组数；`truncated` = 任一边
///   被截断或合并后超限；`bestLength` 取较大者。
/// * 汉字结果取并集，按 (词典, 字) 去重，本机在前。
LookupDocument mergeLookupDocuments({
  required LookupDocument local,
  required LookupDocument remote,
  required List<String> dictionaryOrder,
  required Set<String> localDictionaryNames,
  required int maximumTerms,
}) {
  final List<LookupHeadword> remoteHeadwords = <LookupHeadword>[
    for (final LookupHeadword h in remote.headwords)
      if (_remoteSide(h, localDictionaryNames) case final LookupHeadword kept)
        kept,
  ];

  final Map<String, Set<String>> readings = <String, Set<String>>{};
  for (final LookupHeadword h in <LookupHeadword>[
    ...remoteHeadwords,
    ...local.headwords,
  ]) {
    if (h.reading.isEmpty) continue;
    readings.putIfAbsent(h.expression, () => <String>{}).add(h.reading);
  }
  String resolveReading(LookupHeadword h) {
    if (h.reading.isNotEmpty) return h.reading;
    final Set<String>? known = readings[h.expression];
    return known != null && known.length == 1 ? known.single : '';
  }

  final Map<String, _MergedGroup> byKey = <String, _MergedGroup>{};
  final List<_MergedGroup> groups = <_MergedGroup>[];
  void addSide(List<LookupHeadword> side, {required bool isRemote}) {
    for (final LookupHeadword h in side) {
      final String reading = resolveReading(h);
      final _MergedGroup group = byKey.putIfAbsent(
        _headwordKey(h.expression, reading),
        () {
          final _MergedGroup created = _MergedGroup(
            expression: h.expression,
            reading: reading,
            index: groups.length,
          );
          groups.add(created);
          return created;
        },
      );
      (isRemote ? group.remote : group.local).add(h);
      group.matchedLength = max(group.matchedLength, h._matchedLength);
    }
  }

  addSide(remoteHeadwords, isRemote: true);
  addSide(local.headwords, isRemote: false);

  // List.sort 不稳定：同长度按建组次序（服务器组在前）。
  groups.sort((_MergedGroup a, _MergedGroup b) {
    final int byLength = b.matchedLength.compareTo(a.matchedLength);
    return byLength != 0 ? byLength : a.index.compareTo(b.index);
  });
  final int limit = max(0, maximumTerms);
  final bool overLimit = groups.length > limit;
  final List<_MergedGroup> kept = overLimit ? groups.sublist(0, limit) : groups;
  final Map<String, int> rank = _rankOf(dictionaryOrder);

  final Set<String> seenKanji = <String>{};
  return LookupDocument._(
    headwords: <LookupHeadword>[
      for (final _MergedGroup group in kept) group.build(rank),
    ],
    kanji: <FushiKanjiResult>[
      for (final FushiKanjiResult k in <FushiKanjiResult>[
        ...local.kanji,
        ...remote.kanji,
      ])
        if (seenKanji.add('${k.dictName}\u0000${k.character}')) k,
    ],
    bestLength: max(local.bestLength, remote.bestLength),
    truncated: local.truncated || remote.truncated || overLimit,
    headwordCount: kept.length,
  );
}

/// 服务器词头去掉 [names] 里词典的释义并打 `remote` 标记；一条不剩时返回 null。
LookupHeadword? _remoteSide(LookupHeadword h, Set<String> names) {
  final List<LookupGlossary> kept = <LookupGlossary>[
    for (final LookupGlossary g in h.glossaries)
      if (!names.contains(g.dictionary)) g.remote ? g : g._copy(remote: true),
  ];
  if (kept.isEmpty) return null;
  return LookupHeadword(
    expression: h.expression,
    reading: h.reading,
    head: h.head,
    frequencies: h.frequencies,
    pitches: h.pitches,
    glossaries: kept,
  );
}

class _MergedGroup {
  _MergedGroup({
    required this.expression,
    required this.reading,
    required this.index,
  });

  final String expression;

  /// 组读音（补全后；空 = 无显式读音）。
  final String reading;

  /// 建组次序（服务器组在前），排序的稳定键。
  final int index;
  int matchedLength = 0;
  final List<LookupHeadword> remote = <LookupHeadword>[];
  final List<LookupHeadword> local = <LookupHeadword>[];

  LookupHeadword build(Map<String, int> rank) {
    final List<LookupHeadword> sides = <LookupHeadword>[...remote, ...local];
    // 表头取命中最长的那份，同长服务器优先（sides 里服务器在前）。
    LookupHeadword head = sides.first;
    for (final LookupHeadword h in sides) {
      if (h.head.matched.length > head.head.matched.length) head = h;
    }
    List<LookupGlossary> glossaries = <LookupGlossary>[
      for (final LookupHeadword h in sides) ...h.glossaries,
    ];
    List<FushiFrequencyEntry> frequencies = head.frequencies;
    List<FushiPitchEntry> pitches = head.pitches;
    if (sides.length > 1) {
      frequencies = _unionByDictionary<FushiFrequencyEntry>(
        local: <FushiFrequencyEntry>[
          for (final LookupHeadword h in local) ...h.frequencies,
        ],
        remote: <FushiFrequencyEntry>[
          for (final LookupHeadword h in remote) ...h.frequencies,
        ],
        dictionaryOf: (FushiFrequencyEntry f) => f.dictName,
        fingerprintOf: _frequencyFingerprint,
      );
      pitches = _unionByDictionary<FushiPitchEntry>(
        local: <FushiPitchEntry>[
          for (final LookupHeadword h in local) ...h.pitches,
        ],
        remote: <FushiPitchEntry>[
          for (final LookupHeadword h in remote) ...h.pitches,
        ],
        dictionaryOf: (FushiPitchEntry p) => p.dictName,
        fingerprintOf: _pitchFingerprint,
      );
    }
    // 来源行按组改写：空读音补成组读音；两边都有的组，频率 / 音高换成并集（词条
    // extra 随之一致，制卡字段读它）。什么都不变的行保持原实例。
    final bool both = remote.isNotEmpty && local.isNotEmpty;
    final Map<LookupSource, LookupSource> rewritten =
        Map<LookupSource, LookupSource>.identity();
    LookupSource rewrite(LookupSource source) {
      if (!both && (source.reading.isNotEmpty || reading.isEmpty)) {
        return source;
      }
      return rewritten.putIfAbsent(
        source,
        () => LookupSource(
          reading: source.reading.isEmpty ? reading : source.reading,
          matched: source.matched,
          deinflected: source.deinflected,
          tags: source.tags,
          frequencies: both ? frequencies : source.frequencies,
          pitches: both ? pitches : source.pitches,
        ),
      );
    }

    glossaries = <LookupGlossary>[
      for (final LookupGlossary g in glossaries)
        identical(rewrite(g.source), g.source)
            ? g
            : g._copy(source: rewrite(g.source)),
    ];
    return LookupHeadword(
      expression: expression,
      reading: reading,
      head: rewrite(head.head),
      frequencies: frequencies,
      pitches: pitches,
      glossaries: _sortedByRank(glossaries, rank),
    );
  }
}

/// 频率 / 音高记录按词典名并集：本机记录全留（逐值去重），服务器只补本机没有的词典。
List<T> _unionByDictionary<T>({
  required List<T> local,
  required List<T> remote,
  required String Function(T item) dictionaryOf,
  required String Function(T item) fingerprintOf,
}) {
  final Set<String> localDictionaries = <String>{
    for (final T item in local) dictionaryOf(item),
  };
  final Set<String> seen = <String>{};
  return <T>[
    for (final T item in local)
      if (seen.add(fingerprintOf(item))) item,
    for (final T item in remote)
      if (!localDictionaries.contains(dictionaryOf(item)) &&
          seen.add(fingerprintOf(item)))
        item,
  ];
}

String _frequencyFingerprint(FushiFrequencyEntry f) =>
    '${f.dictName}:'
    '${f.frequencies.map((FushiFrequency v) => '${v.value}:${v.displayValue}').join(',')}';

String _pitchFingerprint(FushiPitchEntry p) =>
    '${p.dictName}:${p.pitchPositions.join(',')},${p.patterns.join(',')}'
    '|${p.transcriptions.join(',')}';

/// 建词头的过程态：按到达顺序收释义与来源行，[build] 时定表头、去重、排序。
class _HeadwordDraft {
  _HeadwordDraft({required this.expression, required this.reading});

  final String expression;
  final String reading;
  final List<LookupGlossary> glossaries = <LookupGlossary>[];
  final List<LookupSource> sources = <LookupSource>[];

  /// 只给 [LookupDocument.fromEntries] 用：extra 签名 → 来源行。
  final Map<String, LookupSource> sourceBySignature = <String, LookupSource>{};

  void add(LookupGlossary glossary) {
    if (!sources.any((LookupSource s) => identical(s, glossary.source))) {
      sources.add(glossary.source);
    }
    glossaries.add(glossary);
  }

  LookupHeadword build({Map<String, int> rank = const <String, int>{}}) {
    LookupSource head = sources.first;
    if (head.matched == expression) {
      for (final LookupSource s in sources) {
        if (s.matched != expression) {
          head = s;
          break;
        }
      }
    }
    final Set<String> seenFrequencies = <String>{};
    final Set<String> seenPitches = <String>{};
    return LookupHeadword(
      expression: expression,
      reading: reading,
      head: head,
      frequencies: <FushiFrequencyEntry>[
        for (final LookupSource s in sources)
          for (final FushiFrequencyEntry f in s.frequencies)
            if (seenFrequencies.add(_frequencyFingerprint(f))) f,
      ],
      pitches: <FushiPitchEntry>[
        for (final LookupSource s in sources)
          for (final FushiPitchEntry p in s.pitches)
            if (seenPitches.add(_pitchFingerprint(p))) p,
      ],
      glossaries: _sortedByRank(glossaries, rank),
    );
  }
}

Map<String, int> _rankOf(List<String> dictionaryOrder) => <String, int>{
  for (int i = 0; i < dictionaryOrder.length; i++) dictionaryOrder[i]: i,
};

/// 按词典顺序稳定排序；不在名单里的排最后、保持原相对顺序。
List<LookupGlossary> _sortedByRank(
  List<LookupGlossary> items,
  Map<String, int> rank,
) {
  if (items.length < 2 || rank.isEmpty) return items;
  final int unknown = rank.length;
  final List<({LookupGlossary item, int rank, int index})> indexed =
      <({LookupGlossary item, int rank, int index})>[
        for (int i = 0; i < items.length; i++)
          (
            item: items[i],
            rank: rank[items[i].dictionary] ?? unknown,
            index: i,
          ),
      ];
  indexed.sort((a, b) {
    final int byRank = a.rank.compareTo(b.rank);
    return byRank != 0 ? byRank : a.index.compareTo(b.index);
  });
  return <LookupGlossary>[for (final e in indexed) e.item];
}

Map<String, dynamic>? _decodeExtra(String extra) {
  if (extra.isEmpty) return null;
  try {
    final Object? decoded = jsonDecode(extra);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

/// extra 里整行共用的那一段的身份：规范 extra 从 `"matched"` 起逐字节相同即同一行。
/// 非规范 extra（老格式、键序不同）整串作签名——最坏只是同一行被当成几行，
/// 去重并集后的词头级结果不变。
String _extraSignature(String extra) {
  final int at = extra.indexOf(',"matched":');
  return at < 0 ? extra : extra.substring(at);
}

LookupSource _sourceFromExtra(
  Map<String, dynamic>? extra,
  String word,
  String reading,
) {
  if (extra == null) {
    return LookupSource(
      reading: reading,
      matched: word,
      deinflected: '',
      tags: const <DeinflectionTag>[],
      frequencies: const <FushiFrequencyEntry>[],
      pitches: const <FushiPitchEntry>[],
    );
  }
  final Object? rawMatched = extra['matched'];
  final String deinflected = (extra['deinflected'] ?? '').toString();
  final Object? rawTrace = extra['deinflectionTrace'];
  return LookupSource(
    reading: reading,
    matched: rawMatched is String && rawMatched.isNotEmpty ? rawMatched : word,
    deinflected: deinflected,
    tags: rawTrace is List
        ? <DeinflectionTag>[
            for (final Object? item in rawTrace)
              if (item is Map)
                (
                  name: (item['name'] ?? '').toString(),
                  description: (item['description'] ?? '').toString(),
                ),
          ]
        : buildDeinflectionTags(
            matched: (rawMatched ?? '').toString(),
            deinflected: deinflected,
            trace: const <FushiTransformGroup>[],
          ),
    frequencies: <FushiFrequencyEntry>[
      for (final Object? f in _list(extra['frequencies']))
        if (f is Map)
          FushiFrequencyEntry(
            dictName: (f['dictName'] ?? '').toString(),
            frequencies: <FushiFrequency>[
              for (final Object? v in _list(f['values']))
                if (v is Map)
                  FushiFrequency(
                    value: v['value'] is num ? (v['value'] as num).toInt() : 0,
                    displayValue: v['display']?.toString() ?? '',
                  ),
            ],
          ),
    ],
    pitches: <FushiPitchEntry>[
      for (final Object? p in _list(extra['pitches']))
        if (p is Map)
          FushiPitchEntry(
            dictName: (p['dictName'] ?? '').toString(),
            pitchPositions: <int>[
              for (final Object? n in _list(p['positions']))
                if (n is num) n.toInt(),
            ],
            patterns: <String>[
              for (final Object? s in _list(p['patterns'])) '$s',
            ],
            transcriptions: <String>[
              for (final Object? s in _list(p['transcriptions'])) '$s',
            ],
          ),
    ],
  );
}

List<Object?> _list(Object? value) => value is List ? value : const <Object?>[];
