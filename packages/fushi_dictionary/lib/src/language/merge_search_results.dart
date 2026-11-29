/// 本机查词结果与服务器（已配对 host）查词结果的合并（零 Flutter）。
///
/// 用户拍板（2026-11-09）：本机与服务器两份结果**合并成一份**，不再「远端给了就只用
/// 远端」——否则服务器一应答，用户本机装的词典（Jitendex、JPDB 频率…）就从弹窗里
/// 消失。合并本身只做一次，在文档层：[mergeLookupDocuments]；这里只管两边谁空谁不空、
/// 样式表、以及大结果搬去后台 isolate。
library;

import 'dart:convert';
import 'dart:isolate';

import '../engine/fushidicts_models.dart' show FushiKanjiResult;
import '../lookup/lookup_document.dart';
import '../models/dictionary_entry.dart';
import '../models/dictionary_search_result.dart';
import 'transform_description_i18n.dart';

/// 把本机结果 [local] 与服务器结果 [remote] 合并成一份。
///
/// * 一边为 null、或没有词条也没有汉字结果：返回另一边——本机那份原样（同一个对象），
///   服务器那份是每条释义打过 `remote` 标记的副本；两边都是 null 时返回 null。
/// * 两边都有结果：文档按 [mergeLookupDocuments] 合并（去重、分组、排序、频率 / 音高
///   并集、截断的规则都写在那里），词条与弹窗 JSON 都从合并后的那一份文档投影。
/// * `remoteDictionaryStyles` 取服务器那份；给了 [localDictionaryStyles] 时与本机样式
///   合并（本机同名优先）——弹窗拿到非 null 的远端样式会**整表替换**本机样式，不合并
///   的话本机词典的样式会丢。合并表按两份输入的实例身份缓存，同输入返回同一实例
///   （弹窗靠 identical 判断要不要重发样式）。
/// * `scrollPosition` 恒 0。
DictionarySearchResult? mergeDictionarySearchResults({
  required DictionarySearchResult? local,
  required DictionarySearchResult? remote,
  required List<String> dictionaryOrder,
  required Set<String> localDictionaryNames,
  required int maximumTerms,
  Map<String, String>? localDictionaryStyles,
}) {
  if (_isEmptyResult(local)) {
    return remote == null || _isEmptyResult(remote)
        ? remote ?? local
        : markRemoteDictionarySearchResult(remote);
  }
  if (_isEmptyResult(remote)) return local;
  return DictionarySearchResult.ofDocument(
    searchTerm: local!.searchTerm,
    document: mergeLookupDocuments(
      local: local.document,
      remote: remote!.document,
      dictionaryOrder: dictionaryOrder,
      localDictionaryNames: localDictionaryNames,
      maximumTerms: maximumTerms,
    ),
    remoteDictionaryStyles: _mergedStyles(
      remote.remoteDictionaryStyles,
      localDictionaryStyles,
    ),
  );
}

/// 两份文档的释义文本合计超过这个长度（UTF-16 码元）时，
/// [mergeDictionarySearchResultsAsync] 把合并连同弹窗 JSON 的编码搬到后台 isolate：
/// 大结果在 UI isolate 上就是十几到几十毫秒——本机查词本身正是为这个量级才搬出
/// UI isolate 的。低于阈值时 isolate 往返（拷贝两份文档 + 起 isolate）比合并本身还贵，
/// 就地合并。
const int kMergeSearchResultsIsolateThreshold = 64 * 1024;

/// [mergeDictionarySearchResults] 的异步版：结果与同步版**逐字段相同**，只是两边都有
/// 结果、且合计体积 ≥ [isolateThreshold] 时在 `Isolate.run` 里合并并编好弹窗 JSON。
///
/// 后台 isolate 只做纯数据的合并（文档是纯 Dart 对象，按值拷贝过边界）；样式表**不**过
/// 边界：合并样式按输入实例身份缓存（弹窗靠 identical 判断要不要重发样式），拷贝
/// 过去的副本没有身份，所以样式在调用方 isolate 上合并，回来后挂到结果上。
/// 只有服务器一边有结果时（打 `remote` 标记后要编整份弹窗 JSON）同样按阈值分流。
Future<DictionarySearchResult?> mergeDictionarySearchResultsAsync({
  required DictionarySearchResult? local,
  required DictionarySearchResult? remote,
  required List<String> dictionaryOrder,
  required Set<String> localDictionaryNames,
  required int maximumTerms,
  Map<String, String>? localDictionaryStyles,
  int isolateThreshold = kMergeSearchResultsIsolateThreshold,
}) async {
  final bool localEmpty = _isEmptyResult(local);
  final bool remoteEmpty = _isEmptyResult(remote);
  if (localEmpty && !remoteEmpty) {
    return markRemoteDictionarySearchResultAsync(
      remote!,
      isolateThreshold: isolateThreshold,
    );
  }
  if (localEmpty ||
      remoteEmpty ||
      _contentChars(local!.document) + _contentChars(remote!.document) <
          isolateThreshold) {
    return mergeDictionarySearchResults(
      local: local,
      remote: remote,
      dictionaryOrder: dictionaryOrder,
      localDictionaryNames: localDictionaryNames,
      maximumTerms: maximumTerms,
      localDictionaryStyles: localDictionaryStyles,
    );
  }
  final LookupDocument merged = await _mergeInIsolate((
    local: local.document,
    remote: remote.document,
    dictionaryOrder: dictionaryOrder,
    localDictionaryNames: localDictionaryNames,
    maximumTerms: maximumTerms,
    catalog: _catalogSnapshot(),
  ));
  return DictionarySearchResult.ofDocument(
    searchTerm: local.searchTerm,
    document: merged,
    remoteDictionaryStyles: _mergedStyles(
      remote.remoteDictionaryStyles,
      localDictionaryStyles,
    ),
  );
}

/// [markRemoteDictionarySearchResult] 的异步版：体积 ≥ [isolateThreshold] 时在后台
/// isolate 里打标记并编好弹窗 JSON；样式表原实例挂回结果。
Future<DictionarySearchResult> markRemoteDictionarySearchResultAsync(
  DictionarySearchResult remote, {
  int isolateThreshold = kMergeSearchResultsIsolateThreshold,
}) async {
  if (_contentChars(remote.document) < isolateThreshold) {
    return markRemoteDictionarySearchResult(remote);
  }
  return remote.withDocument(
    await _markInIsolate(remote.document, _catalogSnapshot()),
  );
}

/// 只有服务器结果时的那份：每条释义打上 `remote` 标记（只进弹窗投影），其余原样。
DictionarySearchResult markRemoteDictionarySearchResult(
  DictionarySearchResult remote,
) => remote.withDocument(remote.document.markedRemote());

typedef _CatalogSnapshot = ({
  String? localeTag,
  Map<String, String> translations,
});

/// 弹窗 JSON 的变形标签按界面语言翻译；`Isolate.run` 起的是全新 isolate，静态译文表
/// 是空的，要随参数带过去。
_CatalogSnapshot _catalogSnapshot() => (
  localeTag: TransformDescriptionCatalog.localeTag,
  translations: TransformDescriptionCatalog.translations,
);

void _applyCatalog(_CatalogSnapshot catalog) {
  final String? localeTag = catalog.localeTag;
  if (localeTag == null) {
    TransformDescriptionCatalog.clear();
  } else {
    TransformDescriptionCatalog.apply(
      localeTag: localeTag,
      translations: catalog.translations,
    );
  }
}

typedef _MergeArgs = ({
  LookupDocument local,
  LookupDocument remote,
  List<String> dictionaryOrder,
  Set<String> localDictionaryNames,
  int maximumTerms,
  _CatalogSnapshot catalog,
});

// 闭包只捕获 [args]：Isolate.run 拷贝的是闭包的整个上下文，放在独立函数里才不会
// 把调用方的局部变量（样式表等）一起拷过去。
Future<LookupDocument> _mergeInIsolate(_MergeArgs args) =>
    Isolate.run<LookupDocument>(() {
      _applyCatalog(args.catalog);
      return mergeLookupDocuments(
        local: args.local,
        remote: args.remote,
        dictionaryOrder: args.dictionaryOrder,
        localDictionaryNames: args.localDictionaryNames,
        maximumTerms: args.maximumTerms,
      )..toPopupJson();
    }, debugName: 'mergeLookupDocuments');

Future<LookupDocument> _markInIsolate(
  LookupDocument remote,
  _CatalogSnapshot catalog,
) => Isolate.run<LookupDocument>(() {
  _applyCatalog(catalog);
  return remote.markedRemote()..toPopupJson();
}, debugName: 'markRemoteLookupDocument');

bool _isEmptyResult(DictionarySearchResult? result) =>
    result == null || result.document.isEmpty;

/// 文档释义文本的总长（UTF-16 码元）：合并与弹窗 JSON 编码的工作量与它成正比。
int _contentChars(LookupDocument document) {
  int chars = 0;
  for (final LookupHeadword h in document.headwords) {
    for (final LookupGlossary g in h.glossaries) {
      chars += g.content.length;
    }
  }
  return chars;
}

/// 服务器样式 ∪ 本机样式（本机同名优先），按两份输入的实例身份缓存。
final Expando<({Map<String, String> local, Map<String, String> merged})>
_stylesUnionCache =
    Expando<({Map<String, String> local, Map<String, String> merged})>(
      'mergedDictionaryStyles',
    );

Map<String, String>? _mergedStyles(
  Map<String, String>? remote,
  Map<String, String>? local,
) {
  if (remote == null || local == null || local.isEmpty) return remote;
  final ({Map<String, String> local, Map<String, String> merged})? cached =
      _stylesUnionCache[remote];
  if (cached != null && identical(cached.local, local)) return cached.merged;
  final Map<String, String> merged = Map<String, String>.unmodifiable(
    <String, String>{...remote, ...local},
  );
  _stylesUnionCache[remote] = (local: local, merged: merged);
  return merged;
}

/// 对端发回的完整结果（`DictionarySearchResult.toJson()` 解码后的 map）→ 结果对象：
/// 逐条词条反序列化，再由词条反建结果文档（`LookupDocument.fromEntries`）。
///
/// 纯数据、不碰任何 isolate 级状态，所以可以整个放进后台 isolate
/// （[dictionarySearchResultFromWireAsync]）。
DictionarySearchResult dictionarySearchResultFromWire(
  Map<String, dynamic> json,
) {
  final List<DictionaryEntry> entries = <DictionaryEntry>[];
  final dynamic entriesJson = json['entries'];
  if (entriesJson is List) {
    for (final dynamic entry in entriesJson) {
      if (entry is String) {
        entries.add(DictionaryEntry.fromJson(entry));
      } else if (entry is Map) {
        entries.add(DictionaryEntry.fromJson(jsonEncode(entry)));
      }
    }
  }
  // BUG-1570：host 发的 `result` 是 DictionarySearchResult.toJson() 全量字段，
  // 这里此前只取 searchTerm/bestLength/scrollPosition/entries 四个，把
  // truncated / headwordCount / kanjiResults 静默丢掉。后果（remote-first 语义下
  // 远端结果直接返回、不再走本地富化）：截断标志恒 false → 「加载更多」永不出现
  // （BUG-1472 在远端路径整个失效）；headwordCount 恒 0 → 即便分页也拿错基数
  // （BUG-1478 同理失效）；单字查询的汉字卡（kanjiResults）在远端结果里恒空。
  // 老 host 不发这些字段时保持原默认值，行为不变。
  final List<FushiKanjiResult> kanjiResults = <FushiKanjiResult>[];
  final dynamic kanjiJson = json['kanjiResults'];
  if (kanjiJson is List) {
    for (final dynamic kanji in kanjiJson) {
      if (kanji is Map) {
        kanjiResults.add(
          FushiKanjiResult.fromMap(Map<String, dynamic>.from(kanji)),
        );
      }
    }
  }
  return DictionarySearchResult(
    searchTerm: json['searchTerm']?.toString() ?? '',
    bestLength: (json['bestLength'] as num?)?.toInt() ?? 0,
    scrollPosition: (json['scrollPosition'] as num?)?.toInt() ?? 0,
    truncated: json['truncated'] as bool? ?? false,
    headwordCount: (json['headwordCount'] as num?)?.toInt() ?? 0,
    kanjiResults: kanjiResults,
    entries: entries,
  );
}

/// [dictionarySearchResultFromWire] 的异步版：词条文本合计 ≥ [isolateThreshold] 时在
/// `Isolate.run` 里反序列化并反建文档——大结果在 UI isolate 上是十几到几十毫秒，和
/// 合并（[mergeDictionarySearchResultsAsync]）同一个量级、同一个阈值。低于阈值就地做
/// （isolate 往返比解析本身贵）。
Future<DictionarySearchResult> dictionarySearchResultFromWireAsync(
  Map<String, dynamic> json, {
  int isolateThreshold = kMergeSearchResultsIsolateThreshold,
}) async {
  int chars = 0;
  final dynamic entries = json['entries'];
  if (entries is List) {
    for (final dynamic entry in entries) {
      // 词条在线上是各自一段 JSON 文本；老格式的 map 形态按条数粗估。
      chars += entry is String ? entry.length : 512;
    }
  }
  if (chars < isolateThreshold) return dictionarySearchResultFromWire(json);
  return Isolate.run<DictionarySearchResult>(_fromWireEntry(json));
}

/// 入口闭包单独造：只捕获这一个可发送的 map。
DictionarySearchResult Function() _fromWireEntry(Map<String, dynamic> json) =>
    () => dictionarySearchResultFromWire(json);
