/// 词典域的操作声明（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §8）。
///
/// 现在只有「翻阅」给出的两个只读能力：按键表检索、按键取整条词条。词典管理 / 查词等
/// 旧的手写路由还没迁过来（只减不增）；「在 app 里打开某词条」这类 UI 控制操作待决 D16。
///
/// 两个能力挂在两个宿主上（[DictionaryBrowseOpMount]）：app 的控制通道（`fushi_cli dict
/// browse …`、app 的 AI 助手）与无头服务端的 admin API（服务端 AI 助手、WebUI）。实现只在
/// engine 写一份（`packages/fushi_engine/lib/dictionary/dictionary_browse_ops.dart` 的
/// `buildDictionaryBrowseOps`），宿主只注入「有哪些词典」与隐藏前缀。两个面的路由同形
/// （`/api/admin/dictionaries/…`）；差别只在操作 id——服务端操作目录一律带 `server.` 前缀。
/// 参数对象两个面共用（[OpArgs] 按对象身份取值）。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class DictionaryOps {
  /// 路由根。
  static const String root = '/api/admin/dictionaries';

  /// [headwordsSearch] 每本词典默认 / 最多给几条。
  static const int defaultLimit = 20;
  static const int maxLimit = 200;

  /// [articleGet] 默认 / 最多给多少字（全部记录合计）。
  static const int defaultMaxChars = 4000;
  static const int maxMaxChars = 50000;

  static const OpParam searchQuery = OpParam.string(
    'query',
    description:
        'Headword text to look up in the dictionaries\' headword lists '
        '(matched case-, width- and kana-insensitively, punctuation ignored). '
        'Not a deinflecting lookup: "食べた" will not find "食べる".',
    required: true,
  );

  static const OpParam searchMatch = OpParam.string(
    'match',
    description:
        'prefix (default): headwords starting with the query; exact: '
        'headwords equal to it; suffix: ending with it; contains: containing '
        'it; pattern: the whole headword matches, where * is any run of '
        'characters and ? is one character. A query containing * is always '
        'matched as a pattern.',
    enumValues: <String>['prefix', 'exact', 'suffix', 'contains', 'pattern'],
  );

  static const OpParam searchScope = OpParam.string(
    'scope',
    description:
        'What to search: headword (default), or one of the indexes a '
        'dictionary ships: idiom, example (sentences), kanji, collocation, '
        'meaning, category, fulltext, compound. Dictionaries without that '
        'index return nothing. Rows then carry the matched "text" and the '
        'headword it belongs to; words separated by spaces must all match.',
    enumValues: <String>[
      'headword',
      'idiom',
      'example',
      'kanji',
      'collocation',
      'meaning',
      'category',
      'fulltext',
      'compound',
    ],
  );

  static const OpParam searchDictionaries = OpParam.stringList(
    'dictionaries',
    description:
        'Dictionary names to search, in this order. Omit for every enabled '
        'term dictionary in the user\'s order. In an HTTP query string, '
        'give one value with the names separated by newlines.',
  );

  /// [searchDictionaries] 经 GET query 只能是一个字符串：多个名字用换行连起来（词典名
  /// 是目录名，不含换行）。实现对每一项都按它再切一次。
  static const String dictionariesSeparator = '\n';

  static const OpParam searchLimit = OpParam.integer(
    'limit',
    description: 'Headwords per dictionary (default 20, max 200).',
    min: 1,
  );

  static const OpSpec headwordsSearch = OpSpec(
    id: 'dictionary.headwords.search',
    method: 'GET',
    pattern: headwordsPattern,
    summary:
        'Search the headword lists of imported dictionaries (like the '
        'dictionary browse view): per dictionary, the matching headwords '
        'in dictionary order with a total count. Only dictionaries whose '
        'headword index is ready are searched; "notReady" lists the rest. '
        'Read the full entry with dictionary.article.get.',
    params: searchParams,
  );

  static const OpParam articleDictionary = OpParam.string(
    'dictionary',
    description: 'Dictionary name (from dictionary.headwords.search).',
    required: true,
  );

  static const OpParam articleHeadword = OpParam.string(
    'headword',
    description:
        'Exact headword key as returned by dictionary.headwords.search.',
    required: true,
  );

  static const OpParam articleReading = OpParam.string(
    'reading',
    description:
        'Reading returned with the headword, to pick one of several entries '
        'spelled the same. Omit for all of them.',
  );

  static const OpParam articleMaxChars = OpParam.integer(
    'maxChars',
    description:
        'Cap on returned text, all records together (default 4000, max '
        '50000).',
    min: 1,
  );

  static const OpParam articleHtml = OpParam.boolean(
    'html',
    description:
        'Also return each record\'s raw content, HTML or structured-content '
        'JSON (not truncated).',
  );

  static const OpSpec articleGet = OpSpec(
    id: 'dictionary.article.get',
    method: 'GET',
    pattern: articlePattern,
    summary:
        'Full entry for one headword of one dictionary: every record under '
        'that key, as plain text with markup stripped (optionally the HTML '
        'too). The key must match exactly; find it with '
        'dictionary.headwords.search.',
    params: articleParams,
  );

  // ── 两个挂载面共用的形状 ─────────────────────────────────────────────

  static const String headwordsPattern = '$root/headwords';
  static const String articlePattern = '$root/article';

  static const List<OpParam> searchParams = <OpParam>[
    searchQuery,
    searchScope,
    searchMatch,
    searchDictionaries,
    searchLimit,
  ];

  static const List<OpParam> articleParams = <OpParam>[
    articleDictionary,
    articleHeadword,
    articleReading,
    articleMaxChars,
    articleHtml,
  ];
}

/// 无头服务端 admin 上的翻阅操作（服务端操作目录的 id 带 `server.` 前缀）。参数、路由与
/// 语义同 [DictionaryOps]；默认检索的是服务端的词典清单（没被设成「默认关」的释义词典，
/// 按服务端的顺序）。两个宿主都读取活动配置的隐藏前缀。
abstract final class ServerDictionaryOps {
  static const OpSpec headwordsSearch = OpSpec(
    id: 'server.dictionary.headwords.search',
    method: 'GET',
    pattern: DictionaryOps.headwordsPattern,
    summary:
        'Search the headword lists of the dictionaries on this server: per '
        'dictionary, the matching headwords in dictionary order with a total '
        'count. Only dictionaries whose headword index is ready are '
        'searched; "notReady" lists the rest. Read the full entry with '
        'server.dictionary.article.get.',
    params: DictionaryOps.searchParams,
  );

  static const OpSpec articleGet = OpSpec(
    id: 'server.dictionary.article.get',
    method: 'GET',
    pattern: DictionaryOps.articlePattern,
    summary:
        'Full entry for one headword of one dictionary on this server: every '
        'record under that key, as plain text with markup stripped '
        '(optionally the HTML too). The key must match exactly; find it with '
        'server.dictionary.headwords.search.',
    params: DictionaryOps.articleParams,
  );
}

/// 一个挂载面上的翻阅操作声明。
final class DictionaryBrowseOpMount {
  const DictionaryBrowseOpMount._({
    required this.surface,
    required this.headwordsSearch,
    required this.articleGet,
  });

  /// app 控制通道。
  static const DictionaryBrowseOpMount app = DictionaryBrowseOpMount._(
    surface: 'app',
    headwordsSearch: DictionaryOps.headwordsSearch,
    articleGet: DictionaryOps.articleGet,
  );

  /// 无头服务端 admin。
  static const DictionaryBrowseOpMount server = DictionaryBrowseOpMount._(
    surface: 'server',
    headwordsSearch: ServerDictionaryOps.headwordsSearch,
    articleGet: ServerDictionaryOps.articleGet,
  );

  /// 诊断用的挂载面名。
  final String surface;

  final OpSpec headwordsSearch;
  final OpSpec articleGet;
}
