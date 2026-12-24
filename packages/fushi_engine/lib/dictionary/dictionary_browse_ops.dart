/// 词典「翻阅」的两个只读操作（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §8）的唯一实现：
/// 按键表检索（`headwords.search`）与按键取整条词条（`article.get`）。
///
/// 声明在 `packages/fushi_cli/lib/src/ops/specs/dictionary_ops.dart`，按挂载面
/// （[DictionaryBrowseOpMount]）`bind`：
///
/// - app：`fushi/lib/src/ops/ctl_dictionary_routes.dart` 的 `buildDictionaryBrowseOps`，词典
///   清单出自 `DictionaryRepository`，隐藏前缀出自用户偏好；
/// - 无头服务端：`packages/fushi_server/lib/src/admin/admin_api.dart` 登记进 admin 路由表，
///   服务端 AI 助手的操作目录（`admin_ops.dart`）带同一批操作；词典清单出自服务端 DB
///   （`ServerDictionaryHost.browseTargets`），隐藏前缀出自服务端活动配置。
///
/// 两个面都走 [FushiDicts] 的 headword 门面（引擎 isolate 的内容命令），读同一份
/// `headwords.index`。检索按宿主给的隐藏前缀过滤；精确读取按 D17 和 entry:// 一样不隐藏。
library;

import 'dart:math' as math;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';
import 'package:fushi_engine/ai/web_knowledge.dart' show webKnowledgeHtmlToText;

/// 翻阅眼里的一本词典：宿主从自己的词典清单投影出来。
class DictionaryBrowseTarget {
  const DictionaryBrowseTarget({
    required this.name,
    required this.displayName,
    required this.searchedByDefault,
  });

  /// 真名（资源目录名），引擎按它认。
  final String name;

  /// 给人看的名字（宿主的覆盖名，没有就是真名）。
  final String displayName;

  /// 调用方没点名词典时检索不检索它：释义词典且没被关掉。
  final bool searchedByDefault;
}

/// 宿主注入的依赖。
class DictionaryBrowseOpHost {
  const DictionaryBrowseOpHost({
    required this.dictionaries,
    required this.hiddenKeyPrefixes,
    this.listHint,
  });

  /// 现取宿主的**全部**词典（任何类型），按宿主展示的顺序（类型 → 顺序）：点名解析在
  /// 全部里找，默认检索取其中 [DictionaryBrowseTarget.searchedByDefault] 的。宿主此刻
  /// 查不了词典（服务端词典引擎没起）时抛 [CtlFailure]。
  final Future<List<DictionaryBrowseTarget>> Function() dictionaries;

  /// 每本词典「隐藏以这些前缀开头的键」（真名 → 前缀，D17）。只影响检索。
  final Map<String, List<String>> Function() hiddenKeyPrefixes;

  /// 点名找不到时附在消息后的「去哪看清单」提示（如 `fushi_cli dict ls`）；null 不附。
  final String? listHint;
}

/// 按 [mount] 这一面的声明 `bind` 两个翻阅操作。
List<FushiOp> buildDictionaryBrowseOps(
  DictionaryBrowseOpMount mount,
  DictionaryBrowseOpHost host,
) => <FushiOp>[
  mount.headwordsSearch.bind(
    handler: (OpArgs args) => _headwordsSearch(host, args),
  ),
  mount.articleGet.bind(
    handler: (OpArgs args) => _articleGet(mount, host, args),
  ),
];

/// 按名字找词典（app 控制通道的词典操作与翻阅共用）：先真名精确，再显示名精确，最后
/// 忽略大小写；多本同时命中同一档时报歧义（不猜）。找不到抛 404，消息后附 [listHint]。
T resolveDictionaryByName<T>(
  List<T> dictionaries,
  String query, {
  required String Function(T) nameOf,
  required String Function(T) displayNameOf,
  String? listHint,
}) {
  final String q = query.trim();
  final String lower = q.toLowerCase();
  final List<bool Function(T)> tiers = <bool Function(T)>[
    (T d) => nameOf(d) == q,
    (T d) => displayNameOf(d) == q,
    (T d) =>
        nameOf(d).toLowerCase() == lower ||
        displayNameOf(d).toLowerCase() == lower,
  ];
  for (final bool Function(T) matches in tiers) {
    final List<T> hits = dictionaries.where(matches).toList();
    if (hits.length == 1) return hits.single;
    if (hits.length > 1) {
      throw CtlFailure.badRequest(
        '「$q」匹配到多本词典：${hits.map(nameOf).join('、')}，请用真名',
      );
    }
  }
  throw CtlFailure.notFound(
    '没有名为「$q」的词典${listHint == null ? '' : '（$listHint 查看）'}',
  );
}

DictionaryBrowseTarget _resolve(
  DictionaryBrowseOpHost host,
  List<DictionaryBrowseTarget> all,
  String query,
) => resolveDictionaryByName<DictionaryBrowseTarget>(
  all,
  query,
  nameOf: (DictionaryBrowseTarget d) => d.name,
  displayNameOf: (DictionaryBrowseTarget d) => d.displayName,
  listHint: host.listHint,
);

Future<Object?> _headwordsSearch(
  DictionaryBrowseOpHost host,
  OpArgs args,
) async {
  final String query = args.requiredText(DictionaryOps.searchQuery);
  final HeadwordMatch match = HeadwordMatch.values.byName(
    args.text(DictionaryOps.searchMatch) ?? HeadwordMatch.prefix.name,
  );
  final HeadwordScope scope = HeadwordScope.values.byName(
    args.text(DictionaryOps.searchScope) ?? HeadwordScope.headword.name,
  );
  final int limit = math.min(
    args.integer(DictionaryOps.searchLimit) ?? DictionaryOps.defaultLimit,
    DictionaryOps.maxLimit,
  );
  final List<String> asked = <String>[
    for (final String item in args.strings(DictionaryOps.searchDictionaries))
      for (final String name in item.split(DictionaryOps.dictionariesSeparator))
        if (name.trim().isNotEmpty) name.trim(),
  ];
  final List<DictionaryBrowseTarget> all = await host.dictionaries();
  final List<DictionaryBrowseTarget> targets = asked.isEmpty
      ? <DictionaryBrowseTarget>[
          for (final DictionaryBrowseTarget d in all)
            if (d.searchedByDefault) d,
        ]
      : <DictionaryBrowseTarget>{
          for (final String name in asked) _resolve(host, all, name),
        }.toList();
  final Map<String, HeadwordIndexState> states = targets.isEmpty
      ? const <String, HeadwordIndexState>{}
      : await FushiDicts.headwordStates(<String>[
          for (final DictionaryBrowseTarget d in targets) d.name,
        ]);
  final List<DictionaryBrowseTarget> ready = <DictionaryBrowseTarget>[
    for (final DictionaryBrowseTarget d in targets)
      if (states[d.name] == HeadwordIndexState.ready) d,
  ];
  final HeadwordSearchResult result = ready.isEmpty
      ? HeadwordSearchResult.empty
      : await FushiDicts.headwordSearch(
          query,
          dictionaries: <String>[
            for (final DictionaryBrowseTarget d in ready) d.name,
          ],
          scope: scope,
          match: match,
          rowsPerDictionary: limit,
          hiddenKeyPrefixes: host.hiddenKeyPrefixes(),
        );
  final Map<String, DictionaryBrowseTarget> byName =
      <String, DictionaryBrowseTarget>{
        for (final DictionaryBrowseTarget d in ready) d.name: d,
      };
  return <String, Object?>{
    'query': query,
    'scope': scope.name,
    'match': match.name,
    'dictionaries': <Map<String, Object?>>[
      for (final HeadwordGroup g in result.groups)
        <String, Object?>{
          'name': g.dictionaryName,
          'displayName':
              byName[g.dictionaryName]?.displayName ?? g.dictionaryName,
          'total': g.total,
          'totalCapped': g.totalCapped,
          'headwords': <Map<String, Object?>>[
            for (final HeadwordRow r in g.rows)
              <String, Object?>{
                'headword': r.key,
                'records': r.recordCount,
                if (r.isAlias) 'alias': true,
                if (r.viaAlias case final String via) 'via': via,
                if (r.title case final String title) 'title': title,
                if (r.text case final String text) 'text': text,
              },
          ],
        },
    ],
    'notReady': <String>[
      for (final DictionaryBrowseTarget d in targets)
        if (states[d.name] == HeadwordIndexState.missing) d.name,
    ],
    // 点名要查、却不支持翻阅的（Yomitan 词典）；没点名时跳过它们是常态，不列。
    'notBrowsable': <String>[
      if (asked.isNotEmpty)
        for (final DictionaryBrowseTarget d in targets)
          if (states[d.name] == HeadwordIndexState.unsupported) d.name,
    ],
  };
}

Future<Object?> _articleGet(
  DictionaryBrowseOpMount mount,
  DictionaryBrowseOpHost host,
  OpArgs args,
) async {
  final DictionaryBrowseTarget dictionary = _resolve(
    host,
    await host.dictionaries(),
    args.requiredText(DictionaryOps.articleDictionary),
  );
  final String headword = args.requiredText(DictionaryOps.articleHeadword);
  final int maxChars = math.min(
    args.integer(DictionaryOps.articleMaxChars) ??
        DictionaryOps.defaultMaxChars,
    DictionaryOps.maxMaxChars,
  );
  final bool withHtml = args.boolean(DictionaryOps.articleHtml) ?? false;
  final Map<String, HeadwordIndexState> states =
      await FushiDicts.headwordStates(<String>[dictionary.name]);
  if (states[dictionary.name] == HeadwordIndexState.unsupported) {
    throw CtlFailure(
      409,
      'dictionary_not_browsable',
      '「${dictionary.displayName}」不支持翻阅（只有 MDX / StarDict / DSL 词典可以）',
    );
  }
  if (states[dictionary.name] != HeadwordIndexState.ready) {
    throw CtlFailure(
      409,
      'headword_index_not_ready',
      '「${dictionary.displayName}」的词头索引尚未就绪',
    );
  }
  final List<String> records = await FushiDicts.headwordRecords(
    dictionary.name,
    headword,
  );
  if (records.isEmpty) {
    throw CtlFailure.notFound(
      '「${dictionary.displayName}」里没有词头「$headword」'
      '（要原样的键：先用 ${mount.headwordsSearch.id} 找）',
    );
  }
  int budget = maxChars;
  bool truncated = false;
  final List<Map<String, Object?>> out = <Map<String, Object?>>[];
  for (final String html in records) {
    String text = webKnowledgeHtmlToText(html);
    if (text.length > budget) {
      text = text.substring(0, budget);
      truncated = true;
    }
    budget -= text.length;
    out.add(<String, Object?>{'text': text, if (withHtml) 'html': html});
  }
  return <String, Object?>{
    'dictionary': dictionary.name,
    'displayName': dictionary.displayName,
    'headword': headword,
    'records': out,
    'truncated': truncated,
  };
}
