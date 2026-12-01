/// 无头服务端的词典引擎：把 C++ fushidicts（与 app 同一份原生库、同一份 Dart 封装
/// [FushiDicts]）装进服务端，给互联对端提供查词（`/api/lookup/dictionary`）、
/// 词典媒体（`/api/media/dictionary`）与查词历史。
///
/// 词典本身经互联推送进来（`/api/library/dictionaries`，[LocalLibraryHostService]
/// 落 DB 元数据 + 资源目录），这里只负责「DB 里有哪些词典 → 引擎装哪些」与查询。
/// 与 app 的 `AppModel._rebuildDictPathsCache` / `searchDictionary` /
/// `_AppModelRemoteLookupService` 一一对应；差别只在数据来源（服务端没有
/// DictionaryRepository 的内存缓存，直接读 DB）与没有 UI 侧的远端回落。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart'
    show
        ankiDictionaryMediaCacheDirPath,
        ankiDictionaryMediaCacheFilename,
        writeAnkiMediaStagingFile;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';
import 'package:fushi_engine/dictionary/dictionary_engine_hooks.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteDictionaryInfo;
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_ffi_view/native_library_unavailable.dart';
import 'package:fushi_server/src/native_libs.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_server/src/server_language.dart';

/// fushidicts 原生库加载不了（文件缺失 / 架构不符 / 缺导出）。
///
/// fushidicts 是**硬依赖**（native/crates.json：`required: always`，服务端 bundle 随包）：走到
/// 这里说明部署坏了，所以服务端启动失败并点名库与修法，而不是带着「查词不可用」照常起服务
/// （拍板 design-arch-b1-native-no-fallback-rest）。
///
/// 是 [Error] 而不是 [Exception]：部署缺陷，调用方不该当业务失败接住重试。
final class ServerDictionaryEngineLoadError
    extends NativeLibraryUnavailableError {
  ServerDictionaryEngineLoadError(this.libraryPath, this.cause);

  /// 点名加载的路径；null = 按加载器的默认顺序找（[kFushiDictsLibEnv]、随包位置、裸名）。
  final String? libraryPath;

  /// 加载器抛出的原始错误（`DynamicLibrary.open` / 符号查找的 [ArgumentError]）。
  final Object cause;

  @override
  String toString() => tr(
    'fushidicts 原生库加载失败（${libraryPath ?? 'libfushidicts_ffi 裸名'}）：$cause\n'
        '把 libfushidicts_ffi 放到 bin/../lib/，或设 $kFushiDictsLibEnv 指向它',
    'Failed to load the fushidicts native library '
        '(${libraryPath ?? 'libfushidicts_ffi bare name'}): $cause\n'
        'Put libfushidicts_ffi in bin/../lib/, or set $kFushiDictsLibEnv to point to it',
  );
}

/// 变形表目录（含 `manifest.json` + `<lang>.json`）的环境变量覆盖。
const String kFushiTransformsDirEnv = 'FUSHI_TRANSFORMS_DIR';

/// app 的 `DictionaryMediaType.uniqueKey`（查词搜索历史的 historyKey，冻结）。
const String kDictionarySearchHistoryKey = 'dictionary_media_type';

/// 查词输入上限（与 app 的 `kMaxLookupInputChars` 同值）：超长串先截断再清洗。
const int kServerMaxLookupInputChars = 2000;

/// 查词前的查询串清洗（app `normalizeSearchTerm` 的服务端版）：截断 → 换行折空格 →
/// emoji 换空格 → 首尾标点 / 符号剥离 → 孤立代理项换空格，顺序固定。
///
/// app 的 emoji 正则来自 `remove_emoji` 包（Flutter app 依赖），这里用 Unicode
/// `Extended_Pictographic` 属性代替；首尾的 emoji 本就落在 `\p{S}` 里被剥掉。
String normalizeServerSearchTerm(String term) {
  String s = term;
  final List<int> runes = s.runes.toList();
  if (runes.length > kServerMaxLookupInputChars) {
    s = String.fromCharCodes(runes.take(kServerMaxLookupInputChars));
  }
  s = s.replaceAll('\n', ' ');
  s = s.replaceAll(_emojiRegex, ' ');
  s = s.replaceAll(_punctuationRegex, '');
  s = s.replaceAll(_loneSurrogateRegex, ' ');
  return s;
}

/// 把请求方原文振假名区间（以清洗前的 [raw] 为坐标系）对齐到 [normalizeServerSearchTerm]
/// 之后的 [normalized]（app `alignRubySpansToSearchTerm` 的服务端版）：减去句首被剥掉的
/// 标点 / 符号长度，丢掉越界 / 被截断 / 清洗后基字对不上的段（宁可不用也不错配）。
List<FushiRubySpan> alignServerRubySpans({
  required String raw,
  required String normalized,
  required List<FushiRubySpan> spans,
}) {
  if (spans.isEmpty) return spans;
  final Match? m = _leadingPunctuationRegex.firstMatch(raw);
  final int lead = m == null ? 0 : m.end;
  return <FushiRubySpan>[
    for (final FushiRubySpan span in shiftRubySpans(
      spans,
      leadingStrip: lead,
      length: normalized.length,
    ))
      if (span.end + lead <= raw.length &&
          raw.substring(span.start + lead, span.end + lead) ==
              normalized.substring(span.start, span.end))
        span,
  ];
}

final RegExp _leadingPunctuationRegex = RegExp(
  r'^[\p{P}\p{S}]+',
  unicode: true,
);
final RegExp _emojiRegex = RegExp(r'\p{Extended_Pictographic}', unicode: true);
final RegExp _punctuationRegex = RegExp(
  r'^[\p{P}\p{S}]+|[\p{P}\p{S}]+$',
  unicode: true,
);
final RegExp _loneSurrogateRegex = RegExp(
  '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:[^\uD800-\uDBFF]|^)[\uDC00-\uDFFF]',
);

/// 单个汉字（按码点数）——只有这种查询才额外查汉字词典桶（与 app `isSingleKanji` 同）。
bool isSingleKanjiTerm(String text) {
  final List<int> runes = text.runes.toList();
  if (runes.length != 1) return false;
  final int cp = runes.single;
  return (cp >= 0x4E00 && cp <= 0x9FFF) ||
      (cp >= 0x3400 && cp <= 0x4DBF) ||
      (cp >= 0x20000 && cp <= 0x2A6DF) ||
      (cp >= 0x2A700 && cp <= 0x2EBEF) ||
      (cp >= 0x30000 && cp <= 0x3134F) ||
      (cp >= 0xF900 && cp <= 0xFAFF) ||
      (cp >= 0x2F800 && cp <= 0x2FA1F);
}

/// 引擎装载用的词典视图（一次 DB 读的快照）。
///
/// 引擎装的是**全部**词典；这里的 [termOrder] + [hidden] 是服务端自己的词典开关与
/// 顺序，只充当「请求没带词典选择」（浏览器扩展 / 旧客户端）时的默认选择，见
/// [resolveServerDictionarySelection]。
class _DictionarySnapshot {
  const _DictionarySnapshot({
    required this.termOrder,
    required this.hidden,
    required this.kanjiDictionaries,
  });

  /// term 词典按服务端排序的名单（结果生成按它排）。
  final List<String> termOrder;

  /// 服务端在日语下关掉的词典名（默认选择的排除名单）。
  final Set<String> hidden;

  /// 纯汉字词典（type == kanji）的名字。汉字卡只对它们按名排除：混合词典
  /// （term + hasKanji）的名字排除的是它的术语部分，汉字部分由自己的 kanjiHidden
  /// 管（BUG-3573），不能被同名连带掉。
  final Set<String> kanjiDictionaries;
}

/// 一次查词实际生效的词典选择（[resolveServerDictionarySelection] 的结果）。
/// `order`：term 词典的结果排序（传给结果生成的 dictionaryOrder）；`excluded`：不参与
/// 本次查词的词典名（引擎内截断前剔除 + 结果生成再滤一道）。
typedef ServerDictionarySelection = ({
  List<String> order,
  Set<String> excluded,
});

/// 「这次查词按什么词典选择」的唯一判据（纯函数，便于单测）：
///
/// - [config] 为 null（请求没带 `dictionaries`）：用服务端自己的顺序 [serverTermOrder]
///   与关掉的名单 [serverHidden]——与按 DB 开关装载引擎时的旧输出一致。
/// - [config] 非 null：它是本次请求的唯一真相，不叠加服务端的隐藏。排序 =
///   `config.order` 里服务端确有的 term 词典（按请求方顺序、去重）+ 服务端其余 term
///   词典（按服务端顺序，即新词典默认启用、排在请求方已知的之后）；排除 =
///   `config.excluded`（服务端没有的名字无害）。
ServerDictionarySelection resolveServerDictionarySelection({
  required List<String> serverTermOrder,
  required Set<String> serverHidden,
  RemoteLookupDictionaryConfig? config,
}) {
  if (config == null) {
    return (order: serverTermOrder, excluded: serverHidden);
  }
  final Set<String> serverTerms = serverTermOrder.toSet();
  final Set<String> seen = <String>{};
  final List<String> order = <String>[
    for (final String name in config.order)
      if (serverTerms.contains(name) && seen.add(name)) name,
    for (final String name in serverTermOrder)
      if (seen.add(name)) name,
  ];
  return (order: order, excluded: config.excluded);
}

/// 把 [excluded] 词典的频率 / 音调条目从引擎结果里剔掉（释义由引擎与结果生成剔除）。
/// 引擎装了全部词典，被排除的频率 / 音调词典不剔就会照样挂在词条上。
/// [excluded] 为空或结果里没有它们时原样返回同一个列表。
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

class ServerDictionaryHost {
  ServerDictionaryHost({
    required this.db,
    required this.dictionaryResourceRoot,
    this.indexCacheDirectory,
    String? libraryPath,
    Directory? transformsDir,
  }) : _libraryPath = libraryPath ?? resolveFushiDictsLibraryPath(),
       _transformsDir = transformsDir ?? resolveTransformsDirectory();

  final FushiDatabase db;
  final Directory dictionaryResourceRoot;

  /// 引擎派生索引（联合过滤器）的缓存目录；null = 不落盘、每次装载后在内存里现建。
  final Directory? indexCacheDirectory;
  final String? _libraryPath;
  final Directory? _transformsDir;

  _DictionarySnapshot _snapshot = const _DictionarySnapshot(
    termOrder: <String>[],
    hidden: <String>{},
    kanjiDictionaries: <String>{},
  );
  int _loadedCount = 0;
  bool _transformsLoaded = false;

  /// 当前装进引擎的词典数（四桶合计，不去重）。
  int get loadedCount => _loadedCount;

  /// 实际使用的原生库路径（null = 按平台默认裸名加载）。
  String? get libraryPath => _libraryPath;

  /// 去屈折变形表目录（null = 没找到，查词只匹配原形）。
  String? get transformsPath => _transformsDir?.path;

  /// 变形表是否已预载进引擎（给 WebUI 状态行：没装时「食べた」查不到「食べる」）。
  bool get transformsLoaded => _transformsLoaded;

  /// 加载原生库、预载变形表、按 DB 装载词典。原生库加载不了抛
  /// [ServerDictionaryEngineLoadError]：服务端启动失败，不带着查不了词的引擎起服务。
  Future<void> start() async {
    FushiDicts.nativeLibraryPath = _libraryPath;
    FushiDicts.unionFilterCacheDirectory = indexCacheDirectory?.path;
    try {
      // 空引擎探一次原生库：dlopen / 符号缺失在这里暴露，而不是在第一次查词时。
      FushiDicts.initializeTyped();
    } on ArgumentError catch (e, st) {
      Error.throwWithStackTrace(
        ServerDictionaryEngineLoadError(_libraryPath, e),
        st,
      );
    }
    await _preloadTransforms();
    await upgradeDictionaryFormats();
    await refresh();
  }

  /// 把 DB 里全部词典目录原地升级到当前磁盘格式（[FushiDicts.upgradeDictionaryFormats]），
  /// 在 [start] 里首次 [refresh] 之前跑：此刻引擎是空的、没有映射，升级完旧文件当场
  /// 就清得掉（Windows 上也是），首次装载直接用上新格式，不必像 app 那样重载 + 补跑。
  ///
  /// 服务端没有 UI：打开始 / 逐本「已升级」/ 汇总诊断日志。失败（-1）/ 不适用（2）
  /// 的词典按旧格式照常可用，下次启动再试；任何异常（原生库缺导出等）只记日志，
  /// 不阻止启动。与删 / 覆盖词典（管理接口经 [withDictionaryMappingsReleased]）的
  /// 串行由 [FushiDicts.upgradeDictionaryFormats] 的借用账本保证。
  Future<void> upgradeDictionaryFormats() async {
    try {
      final List<DictionaryMetaRow> rows = await db.getAllDictionaryMetadata();
      final List<String> dirs = <String>[
        for (final DictionaryMetaRow r in rows)
          p.join(dictionaryResourceRoot.path, r.name),
      ];
      if (dirs.isEmpty) return;
      engineLog.logDiagnostic(
        'ServerDictionaryHost',
        'checking dictionary format of ${dirs.length} dictionaries',
      );
      final FushiDictUpgradeReport report =
          await FushiDicts.upgradeDictionaryFormats(
            dirs,
            onProgress:
                (
                  int done,
                  int total,
                  String dir,
                  FushiDictUpgradeOutcome outcome,
                ) {
                  if (outcome != FushiDictUpgradeOutcome.upgraded) return;
                  engineLog.logDiagnostic(
                    'ServerDictionaryHost',
                    'upgraded dictionary format ($done/$total): '
                        '${p.basename(dir)}',
                  );
                },
          );
      String names(List<String> list) => list.map(p.basename).join(', ');
      engineLog.logDiagnostic(
        'ServerDictionaryHost',
        'dictionary format: ${report.upgraded.length} upgraded, '
            '${report.upToDate.length} up to date, ${report.notApplicable.length} kept legacy'
            '${report.notApplicable.isEmpty ? '' : ' (${names(report.notApplicable)})'}, '
            '${report.failed.length} failed'
            '${report.failed.isEmpty ? '' : ' (${names(report.failed)})'}',
      );
    } catch (e, st) {
      engineLog.log('ServerDictionaryHost.upgradeDictionaryFormats', e, st);
    }
  }

  Future<void> _preloadTransforms() async {
    final Directory? dir = _transformsDir;
    if (dir == null) {
      engineLog.logDiagnostic(
        'ServerDictionaryHost',
        tr(
          '没找到变形表目录（设 $kFushiTransformsDirEnv 或随包放 share/fushi/transforms），'
              '查词不做去屈折',
          'Transforms directory not found (set $kFushiTransformsDirEnv or ship share/fushi/transforms); '
              'lookups will not deinflect',
        ),
      );
      return;
    }
    await FushiDicts.preloadTransformsFrom((String assetKey) {
      // 资源键形如 `assets/transforms/<file>`，只取文件名，落到目录内。
      return File(p.join(dir.path, p.basename(assetKey))).readAsString();
    });
    _transformsLoaded = true;
  }

  /// 按 DB 当前的词典元数据重载引擎（导入 / 删除词典后由库服务回调）。
  ///
  /// **全部**词典都装进引擎（`hidden: false`）：每个请求可以带自己的词典选择
  /// （见 [resolveServerDictionarySelection]），服务端的开关只是没带选择时的默认，
  /// 排除在引擎里截断前做（`excludedDictionaries`），不靠「不装载」。混合词典汉字
  /// 部分的 kanjiHidden 仍按 metadata 在装载时生效（请求方的名单只按名字，表达不了
  /// 「这本的汉字部分」）。
  Future<void> refresh() async {
    final List<DictionaryMetaRow> rows = await db.getAllDictionaryMetadata()
      ..sort(
        (DictionaryMetaRow a, DictionaryMetaRow b) =>
            a.order.compareTo(b.order),
      );
    // 分桶规则与 app 同一份（fushi_dictionary 的 bucketDictPaths / dictPathEntryOf）：
    // 混合词典的术语部分按 hiddenLanguages、汉字部分按 kanjiHidden 各自判定，汉字桶按
    // 「汉字」分区顺序（kanjiOrder）装载（BUG-3573）。
    final List<DictPathEntry> entries = <DictPathEntry>[];
    final List<String> termOrder = <String>[];
    final Set<String> hidden = <String>{};
    final Set<String> kanjiDictionaries = <String>{};
    for (final DictionaryMetaRow r in rows) {
      final String dir = p.join(dictionaryResourceRoot.path, r.name);
      if (isServerDictionaryHiddenByDefault(r)) hidden.add(r.name);
      final DictionaryType type = dictionaryTypeFromName(r.type);
      if (type == DictionaryType.term) termOrder.add(r.name);
      if (type == DictionaryType.kanji) kanjiDictionaries.add(r.name);
      entries.add(
        dictPathEntryOf(
          type: type,
          path: dir,
          exists: Directory(dir).existsSync(),
          hidden: false,
          metadata: _decodeStringMap(r.metadataJson),
          order: r.order,
          languageOverride: r.languageOverride,
        ),
      );
    }
    final b = bucketDictPaths(entries);
    FushiDicts.initializeTyped(
      termPaths: b.term,
      freqPaths: b.freq,
      pitchPaths: b.pitch,
      kanjiPaths: b.kanji,
      termLanguages: termDictLanguagesOf(entries),
    );
    _snapshot = _DictionarySnapshot(
      termOrder: termOrder,
      hidden: hidden,
      kanjiDictionaries: kanjiDictionaries,
    );
    _loadedCount =
        b.term.length + b.freq.length + b.pitch.length + b.kanji.length;
    engineLog.logDiagnostic(
      'ServerDictionaryHost',
      'loaded ${b.term.length} term / ${b.freq.length} freq / '
          '${b.pitch.length} pitch / ${b.kanji.length} kanji dictionaries',
    );
  }

  /// 服务端自己的「默认关掉」判据：与清单下发的 `defaultEnabled` 同一份
  /// （[RemoteDictionaryInfo.isDictionaryHiddenByDefault]）。
  static bool isServerDictionaryHiddenByDefault(DictionaryMetaRow row) =>
      RemoteDictionaryInfo.isDictionaryHiddenByDefault(row);

  /// 服务端默认的 term 词典顺序（没带词典选择的请求按它排）。
  List<String> get defaultTermOrder => _snapshot.termOrder;

  /// 服务端默认关掉的词典名（没带词典选择的请求按它排除）。
  Set<String> get defaultHiddenDictionaries => _snapshot.hidden;

  ServerDictionarySelection _selectionFor(
    RemoteLookupDictionaryConfig? config,
  ) {
    final _DictionarySnapshot snap = _snapshot;
    return resolveServerDictionarySelection(
      serverTermOrder: snap.termOrder,
      serverHidden: snap.hidden,
      config: config,
    );
  }

  /// 单汉字查询的汉字卡：只按名排除纯汉字词典（见
  /// [_DictionarySnapshot.kanjiDictionaries]）。
  List<FushiKanjiResult> _kanjiFor(String term, Set<String> excluded) {
    if (!isSingleKanjiTerm(term)) return const <FushiKanjiResult>[];
    // 只按名剔除纯汉字型词典；混合词典的汉字部分按 kanjiHidden 在装载时生效。
    return withoutExcludedKanjiDictionaries(
      FushiDicts.instance.queryKanji(term),
      excluded.intersection(_snapshot.kanjiDictionaries),
    );
  }

  static Map<String, String> _decodeStringMap(String raw) {
    try {
      final Object? v = jsonDecode(raw);
      return v is Map
          ? <String, String>{
              for (final MapEntry<Object?, Object?> e in v.entries)
                '${e.key}': '${e.value}',
            }
          : const <String, String>{};
    } on FormatException {
      return const <String, String>{};
    }
  }

  /// 查一个词：与 app `searchDictionary(useCache: false, allowRemoteLookup: false)`
  /// 同一条链路——清洗 → FFI lookup（上限 = 词头预算）→ [buildResultFromLookup] +
  /// [buildPopupJsonFromLookup]（隐藏词典在源头剔除）→ 单汉字附汉字词典结果。
  /// 无结果返回 null。
  ///
  /// [chineseSimpToTrad]：这次要简繁互查时置 true（引擎额外试另一种字形），判据见
  /// [serverLookupUsesChineseScriptVariants]。
  ///
  /// [rubySpans]：请求方原文自带的振假名（以 [rawTerm] 为坐标系），对齐后交给引擎按读音
  /// 排同长度候选。
  ///
  /// [config]：请求方配置的词典选择（null = 用服务端自己的开关与顺序），判据见
  /// [resolveServerDictionarySelection]。排除名单进引擎（截断前剔除，被排除词典的长匹配
  /// 不会挤掉可见词典），结果生成再按同一名单滤一道。
  DictionarySearchResult? search(
    String rawTerm, {
    required int maximumTerms,
    bool chineseSimpToTrad = false,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    RemoteLookupDictionaryConfig? config,
  }) {
    final String term = normalizeServerSearchTerm(rawTerm);
    if (term.trim().isEmpty) return null;
    final ServerDictionarySelection selection = _selectionFor(config);
    final List<FushiKanjiResult> kanji = _kanjiFor(term, selection.excluded);
    final List<FushiLookupResult> results = withoutExcludedDictionaryMeta(
      FushiDicts.instance.lookup(
        term,
        maxResults: maximumTerms,
        chineseSimpToTrad: chineseSimpToTrad,
        rubySpans: alignServerRubySpans(
          raw: rawTerm,
          normalized: term,
          spans: rubySpans,
        ),
        excludedDictionaries: selection.excluded,
      ),
      selection.excluded,
    );
    if (results.isEmpty) {
      if (kanji.isEmpty) return null;
      return DictionarySearchResult(searchTerm: term, kanjiResults: kanji);
    }
    final DictionarySearchResult built = buildResultFromLookup(
      searchTerm: term,
      results: results,
      maximumTerms: maximumTerms,
      dictionaryOrder: selection.order,
      hiddenDictionaries: selection.excluded,
    );
    final DictionarySearchResult result = built.withKanjiResults(kanji);
    result.popupJson = buildPopupJsonFromLookup(
      results: results,
      maximumTerms: maximumTerms,
      hiddenDictionaries: selection.excluded,
      dictionaryOrder: selection.order,
    );
    if (result.entries.isEmpty && result.kanjiResults.isEmpty) return null;
    return result;
  }

  /// 只要弹窗 JSON 的快路径（浏览器扩展 `popupOnly`），不物化 DictionaryEntry。
  /// [config] 同 [search]。
  RemoteDictionaryPopupLookup? searchPopup(
    String rawTerm, {
    required int maximumTerms,
    bool chineseSimpToTrad = false,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    RemoteLookupDictionaryConfig? config,
  }) {
    final String term = normalizeServerSearchTerm(rawTerm);
    if (term.trim().isEmpty) return null;
    final ServerDictionarySelection selection = _selectionFor(config);
    final List<FushiLookupResult> results = withoutExcludedDictionaryMeta(
      FushiDicts.instance.lookup(
        term,
        maxResults: maximumTerms,
        chineseSimpToTrad: chineseSimpToTrad,
        rubySpans: alignServerRubySpans(
          raw: rawTerm,
          normalized: term,
          spans: rubySpans,
        ),
        excludedDictionaries: selection.excluded,
      ),
      selection.excluded,
    );
    if (results.isEmpty) return null;
    int bestLength = 0;
    for (final FushiLookupResult r in results) {
      // 与 buildResultFromLookup 同口径：只有被排除词典释义的行不贡献高亮长度
      // （引擎已在截断前剔除，这里是第二道网）。
      if (r.term.glossaries.every(
        (FushiGlossaryEntry g) => selection.excluded.contains(g.dictName),
      )) {
        continue;
      }
      if (r.matched.length > bestLength) bestLength = r.matched.length;
    }
    if (bestLength == 0) return null;
    return RemoteDictionaryPopupLookup(
      popupJson: buildPopupJsonFromLookup(
        results: results,
        maximumTerms: maximumTerms,
        hiddenDictionaries: selection.excluded,
        dictionaryOrder: selection.order,
      ),
      bestLength: bestLength,
    );
  }

  /// 词典名 → 词典自带 CSS，给 `/api/lookup/dictionary/styles`（对端弹窗渲染本机结果）。
  Map<String, String> styles() {
    if (!FushiDicts.isInitialized) return const <String, String>{};
    return FushiDicts.dictionaryStyles;
  }

  /// 词典媒体字节（外字 / 音调图），给 `/api/media/dictionary` 与制卡落缓存。
  Uint8List? mediaFile(String dictionary, String path) {
    if (!FushiDicts.isInitialized) return null;
    return FushiDicts.instance.getMediaFile(dictionary, path);
  }

  /// 制卡前把载荷里登记的词典媒体（`[{dictionary, path}]` JSON 串）落进 Anki 媒体
  /// 缓存，制卡渲染从那里读字节（与 app 的 `writeDictionaryMediaCache` 同一约定）。
  /// 取不到的条目只留痕跳过（该条退回 alt 文本），不阻断制卡。
  Future<void> writeDictionaryMediaCache(String dictionaryMediaJson) async {
    if (dictionaryMediaJson.isEmpty || dictionaryMediaJson == '[]') return;
    final Object? decoded;
    try {
      decoded = jsonDecode(dictionaryMediaJson);
    } on FormatException catch (e) {
      engineLog.logDiagnostic(
        'ServerDictionaryHost.media',
        tr('payload JSON 解析失败: $e', 'Failed to parse payload JSON: $e'),
      );
      return;
    }
    if (decoded is! List || decoded.isEmpty) return;
    final Directory dir = Directory(ankiDictionaryMediaCacheDirPath());
    if (!dir.existsSync()) dir.createSync(recursive: true);
    for (final Object? raw in decoded) {
      if (raw is! Map) continue;
      final String dict = raw['dictionary']?.toString() ?? '';
      final String path = raw['path']?.toString() ?? '';
      if (dict.isEmpty || path.isEmpty) continue;
      final String name = ankiDictionaryMediaCacheFilename(dict, path);
      final File file = File(p.join(dir.path, name));
      if (file.existsSync()) continue;
      final Uint8List? bytes = mediaFile(dict, path);
      if (bytes == null || bytes.isEmpty) {
        engineLog.logDiagnostic(
          'ServerDictionaryHost.media',
          tr(
            '词典「$dict」取不到媒体字节: $path',
            'Cannot read media bytes from dictionary "$dict": $path',
          ),
        );
        continue;
      }
      await writeAnkiMediaStagingFile(name, bytes: bytes, dir: dir);
    }
  }
}

/// 「这次服务端查词要不要简繁互查」的唯一判据（纯函数，便于单测）：开关取请求方发来的
/// [requested]（没发 = 浏览器扩展 / 旧客户端，取服务端开关 [serverToggle]，默认关），
/// 开着且请求方声明的 [language] 是中文才开。服务端没有「当前查词语言」，语言未知一律不开。
bool serverLookupUsesChineseScriptVariants({
  required bool? requested,
  required String? language,
  required bool serverToggle,
}) =>
    (requested ?? serverToggle) &&
    language != null &&
    isChineseLanguageTag(language);

/// 互联查词 service：查词走 [ServerDictionaryHost]，单词音频服务端不提供
/// （服务端不做查词发音，见 README；`/api/lookup/audio` 恒回「未命中」）。
///
/// 简繁互查按 [serverLookupUsesChineseScriptVariants] 判；[scriptVariantsEnabled] 读服务端
/// 配置 `lookup_chinese_script_variants`（`ServerConfig.lookupChineseScriptVariants`，默认关，
/// WebUI「设置」页可改），不给 = 恒关。
class ServerRemoteLookupService
    implements
        FushiRemoteLookupService,
        FushiRemotePopupLookupService,
        FushiRemoteLanguageLookupService,
        FushiRemoteRubyLookupService,
        FushiRemoteFilteredLookupService {
  ServerRemoteLookupService(
    this.dictionaries, {
    bool Function()? scriptVariantsEnabled,
  }) : _scriptVariantsEnabled = scriptVariantsEnabled ?? _alwaysOff;

  static bool _alwaysOff() => false;

  final ServerDictionaryHost dictionaries;
  final bool Function() _scriptVariantsEnabled;

  bool _scriptVariants(String? language, bool? requested) =>
      serverLookupUsesChineseScriptVariants(
        requested: requested,
        language: language,
        serverToggle: _scriptVariantsEnabled(),
      );

  @override
  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async => dictionaries.search(term, maximumTerms: maximumTerms);

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopup({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async => dictionaries.searchPopup(term, maximumTerms: maximumTerms);

  @override
  Future<DictionarySearchResult?> searchDictionaryInLanguage({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required String? language,
    bool? chineseScriptVariants,
  }) async => dictionaries.search(
    term,
    maximumTerms: maximumTerms,
    chineseSimpToTrad: _scriptVariants(language, chineseScriptVariants),
  );

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopupInLanguage({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required String? language,
    bool? chineseScriptVariants,
    RemoteDictionaryPopupTiming? timing,
  }) async => dictionaries.searchPopup(
    term,
    maximumTerms: maximumTerms,
    chineseSimpToTrad: _scriptVariants(language, chineseScriptVariants),
  );

  @override
  Future<DictionarySearchResult?> searchDictionaryWithRuby({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required List<FushiRubySpan> rubySpans,
    String? language,
    bool? chineseScriptVariants,
  }) async => dictionaries.search(
    term,
    maximumTerms: maximumTerms,
    chineseSimpToTrad: _scriptVariants(language, chineseScriptVariants),
    rubySpans: rubySpans,
  );

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopupWithRuby({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required List<FushiRubySpan> rubySpans,
    String? language,
    bool? chineseScriptVariants,
    RemoteDictionaryPopupTiming? timing,
  }) async => dictionaries.searchPopup(
    term,
    maximumTerms: maximumTerms,
    chineseSimpToTrad: _scriptVariants(language, chineseScriptVariants),
    rubySpans: rubySpans,
  );

  @override
  Future<DictionarySearchResult?> searchDictionaryFiltered({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required RemoteLookupDictionaryConfig dictionaryConfig,
    String? language,
    bool? chineseScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
  }) async => dictionaries.search(
    term,
    maximumTerms: maximumTerms,
    chineseSimpToTrad: _scriptVariants(language, chineseScriptVariants),
    rubySpans: rubySpans,
    config: dictionaryConfig,
  );

  @override
  Future<RemoteDictionaryPopupLookup?> searchDictionaryPopupFiltered({
    required String term,
    required bool wildcards,
    required int maximumTerms,
    required RemoteLookupDictionaryConfig dictionaryConfig,
    String? language,
    bool? chineseScriptVariants,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    RemoteDictionaryPopupTiming? timing,
  }) async => dictionaries.searchPopup(
    term,
    maximumTerms: maximumTerms,
    chineseSimpToTrad: _scriptVariants(language, chineseScriptVariants),
    rubySpans: rubySpans,
    config: dictionaryConfig,
  );

  @override
  Future<RemoteAudioLookup?> lookupAudio({
    required String expression,
    required String reading,
  }) async => null;
}

/// 查词历史（浏览器扩展 / 对端 `record: true`）落服务端 DB：与 app 同两张表——
/// `dictionary_history`（完整结果，按词去重、保留最近 [maximumResults] 条）与
/// `search_history_items`（historyKey = [kDictionarySearchHistoryKey]，保留最近
/// [maximumSearchTerms] 条）。写入串行，[idle] 等全部落库。
class ServerRemoteHistoryService implements FushiRemoteHistoryService {
  ServerRemoteHistoryService(
    this.db, {
    this.maximumResults = 10,
    this.maximumSearchTerms = 60,
  });

  final FushiDatabase db;
  final int maximumResults;
  final int maximumSearchTerms;
  Future<void> _tail = Future<void>.value();

  /// 已排队的历史写入全部落库后完成。
  Future<void> get idle => _tail;

  @override
  void recordHistory(DictionarySearchResult result) {
    if (result.searchTerm.trim().isEmpty) return;
    _tail = _tail.then((_) => _write(result)).catchError((
      Object e,
      StackTrace st,
    ) {
      engineLog.log('ServerRemoteHistoryService.recordHistory', e, st);
    });
  }

  Future<void> _write(DictionarySearchResult result) async {
    final String term = result.searchTerm;
    await db.upsertSearchHistoryItem(
      SearchHistoryItemsCompanion.insert(
        historyKey: kDictionarySearchHistoryKey,
        searchTerm: term,
        uniqueKey: '$kDictionarySearchHistoryKey/$term',
      ),
    );
    await db.trimSearchHistory(kDictionarySearchHistoryKey, maximumSearchTerms);
    if (result.entries.isEmpty) return;
    final List<String> kept = <String>[];
    for (final DictionaryHistoryRow row in await db.getAllDictionaryHistory()) {
      final String? rowTerm = _searchTermOf(row.resultJson);
      if (rowTerm == term) continue;
      kept.add(row.resultJson);
    }
    kept.add(result.toJson());
    final List<String> tail = kept.length > maximumResults
        ? kept.sublist(kept.length - maximumResults)
        : kept;
    await db.replaceAllDictionaryHistory(<DictionaryHistoryCompanion>[
      for (int i = 0; i < tail.length; i++)
        DictionaryHistoryCompanion.insert(position: i, resultJson: tail[i]),
    ]);
  }

  static String? _searchTermOf(String resultJson) {
    try {
      final Object? v = jsonDecode(resultJson);
      return v is Map ? v['searchTerm']?.toString() : null;
    } on FormatException {
      return null;
    }
  }
}

/// 原生库路径：`FUSHI_DICTS_LIB` > bundle 布局（`bin/../lib/` 等）> null（裸名）。
String? resolveFushiDictsLibraryPath({
  Map<String, String>? environment,
  String? executablePath,
}) {
  final String? env = (environment ?? Platform.environment)[kFushiDictsLibEnv];
  if (env != null && env.trim().isNotEmpty) return env.trim();
  return locateBundledLibrary(
    fushiDictsLibraryFileName(),
    executablePath: executablePath,
  );
}

/// 变形表目录：`FUSHI_TRANSFORMS_DIR` > bundle 里的 `share/fushi/transforms` >
/// 源码树里的 `fushi/assets/transforms`（`dart run` 开发态）。都没有返回 null。
Directory? resolveTransformsDirectory({
  Map<String, String>? environment,
  String? executablePath,
  Uri? scriptUri,
}) {
  final String? env =
      (environment ?? Platform.environment)[kFushiTransformsDirEnv];
  final String exeDir = p.dirname(
    executablePath ?? Platform.resolvedExecutable,
  );
  final List<String> candidates = <String>[
    if (env != null && env.trim().isNotEmpty) env.trim(),
    p.normalize(p.join(exeDir, '..', 'share', 'fushi', 'transforms')),
    p.join(exeDir, 'transforms'),
  ];
  final Uri script = scriptUri ?? Platform.script;
  if (script.isScheme('file')) {
    // packages/fushi_server/bin/<script>.dart → 仓库根/fushi/assets/transforms
    candidates.add(
      p.normalize(
        p.join(
          p.dirname(script.toFilePath()),
          '..',
          '..',
          '..',
          'fushi',
          'assets',
          'transforms',
        ),
      ),
    );
  }
  for (final String c in candidates) {
    if (File(p.join(c, 'manifest.json')).existsSync()) return Directory(c);
  }
  return null;
}
