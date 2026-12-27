import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';

import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_engine.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_entry_link.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_outline.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 翻阅里的一本词典（词典组成员）。只放界面要的三样，真名是一切调用的键。
@immutable
class DictBrowseDictionary {
  const DictBrowseDictionary({
    required this.name,
    required this.displayName,
    this.language,
  });

  /// 真名（`Dictionary.name`）：引擎调用、偏好、书签都用它。
  final String name;
  final String displayName;

  /// 词头语言（BCP-47），决定索引画五十音还是 A–Z；null = 未知。
  final String? language;

  @override
  bool operator ==(Object other) =>
      other is DictBrowseDictionary &&
      other.name == name &&
      other.displayName == displayName &&
      other.language == language;

  @override
  int get hashCode => Object.hash(name, displayName, language);
}

/// 宽屏左栏 / 窄屏页面的功能分栏。书签 / 历史属第 5 批（要改数据库，待拍板），
/// 落地时在这里加值、侧栏随之多出两项。
enum DictBrowsePanel { catalog, search }

/// 阅读区正在显示的东西。
enum DictBrowseArticleKind {
  /// 主键表里的词条（有 rank，上一条 / 下一条走键表窗口）。
  headword,

  /// 付録（凡例、索引……），上一页 / 下一页在付録列表里走。
  special,

  /// 「关于」（MDX 头部 Description）。
  about,
}

/// 阅读区的一个位置：书签 / 历史 / `entry://` 只认「词典名 + 键」，不存 rank（索引重建
/// 后会变，打开时现取）。
@immutable
class DictBrowseLocation {
  const DictBrowseLocation({
    required this.dictionary,
    required this.key,
    required this.kind,
    this.anchor,
  });

  final String dictionary;
  final String key;

  final DictBrowseArticleKind kind;
  final String? anchor;

  @override
  bool operator ==(Object other) =>
      other is DictBrowseLocation &&
      other.dictionary == dictionary &&
      other.key == key &&
      other.kind == kind &&
      other.anchor == anchor;

  @override
  int get hashCode => Object.hash(dictionary, key, kind, anchor);

  @override
  String toString() => 'DictBrowseLocation($dictionary, $key, $kind)';
}

/// 上一条 / 下一条的目标与按钮上的字。
@immutable
class DictBrowseNeighbor {
  const DictBrowseNeighbor({required this.location, required this.label});

  final DictBrowseLocation location;
  final String label;
}

/// 阅读区内容：一个键的全部记录（同名多记录依次全部展示）。
@immutable
class DictBrowseArticle {
  const DictBrowseArticle({
    required this.location,
    required this.title,
    required this.records,
    this.rank,
    this.previous,
    this.next,
    this.serial = 0,
  });

  final DictBrowseLocation location;

  /// 工具栏中间的标题（词头 / 付録组名 / 「关于」）。
  final String title;

  /// 记录的 HTML；空 = 这个键在词典里没有内容。
  final List<String> records;
  final int? rank;
  final DictBrowseNeighbor? previous;
  final DictBrowseNeighbor? next;

  /// 每次打开递增：同一位置重开（重新加载）也是一份新内容，阅读区据此重推。
  final int serial;

  String get dictionary => location.dictionary;

  /// 同一份内容换了在键表里的位置（隐藏前缀改了之后重新定位）。
  DictBrowseArticle withRank(int? rank) => DictBrowseArticle(
    location: location,
    title: title,
    records: records,
    rank: rank,
    previous: previous,
    next: next,
    serial: serial,
  );

  /// 同一份内容换个锚点（不重新加载）。
  DictBrowseArticle withLocation(DictBrowseLocation location) =>
      DictBrowseArticle(
        location: location,
        title: title,
        records: records,
        rank: rank,
        previous: previous,
        next: next,
        serial: serial,
      );

  /// [title]：别名键（`聞く`）打开时换成它落到的规范行的键（`きく【聞く・聴く】`）。
  DictBrowseArticle withNeighbors(
    DictBrowseNeighbor? previous,
    DictBrowseNeighbor? next, {
    String? title,
  }) => DictBrowseArticle(
    location: location,
    title: title ?? this.title,
    records: records,
    rank: rank,
    previous: previous,
    next: next,
    serial: serial,
  );
}

/// 点正文链接后的去向（spec §6.2 的四步）。
sealed class DictBrowseLinkOutcome {
  const DictBrowseLinkOutcome();
}

/// 已在阅读区打开目标词条（压入了后退栈）。
final class DictBrowseLinkOpened extends DictBrowseLinkOutcome {
  const DictBrowseLinkOpened();
}

/// 目标就在当前词条里：阅读区滚到 [anchor]。
final class DictBrowseLinkScroll extends DictBrowseLinkOutcome {
  const DictBrowseLinkScroll(this.anchor);

  final String anchor;

  @override
  bool operator ==(Object other) =>
      other is DictBrowseLinkScroll && other.anchor == anchor;

  @override
  int get hashCode => anchor.hashCode;

  @override
  String toString() => 'DictBrowseLinkScroll($anchor)';
}

/// 词典组里有多个完全一致的候选：已切到检索分栏列出它们。
final class DictBrowseLinkCandidates extends DictBrowseLinkOutcome {
  const DictBrowseLinkCandidates();
}

/// 都没有：调用方退回现有行为（用可见文字弹查词弹窗）。
final class DictBrowseLinkUnresolved extends DictBrowseLinkOutcome {
  const DictBrowseLinkUnresolved();
}

/// 索引里首字分段的排布：按词典语言决定先画五十音还是字母（spec §4.4）。
@immutable
class DictBrowseSectionLayout {
  const DictBrowseSectionLayout({
    required this.primary,
    required this.letters,
    required this.others,
    required this.kanaPrimary,
  });

  static const DictBrowseSectionLayout empty = DictBrowseSectionLayout(
    primary: <HeadwordSection>[],
    letters: <HeadwordSection>[],
    others: <HeadwordSection>[],
    kanaPrimary: false,
  );

  /// 主网格：日语词典是五十音行首（あ か さ…），其余是字母 a–z。
  final List<HeadwordSection> primary;

  /// 主网格是五十音时，字母桶收进一个「A–Z」入口（展开后是这组）；否则为空。
  final List<HeadwordSection> letters;

  /// 其余文字桶（汉字、谚文……）、数字与记号，按引擎给的顺序。
  final List<HeadwordSection> others;
  final bool kanaPrimary;

  /// 平假名五十音的行首码点（Unicode 平假名区块的固定划分，与原生分桶同一张表）。
  static const List<String> kanaRows = <String>[
    'あ',
    'か',
    'さ',
    'た',
    'な',
    'は',
    'ま',
    'や',
    'ら',
    'わ',
  ];

  static bool isLetterBucket(String bucket) =>
      bucket.length == 1 &&
      bucket.codeUnitAt(0) >= 0x61 &&
      bucket.codeUnitAt(0) <= 0x7a;

  /// [language] 是 `ja*` 或五十音桶的行数占多数时以五十音为主网格。
  static DictBrowseSectionLayout of(
    List<HeadwordSection> sections, {
    String? language,
  }) {
    final List<HeadwordSection> kana = <HeadwordSection>[
      for (final String row in kanaRows)
        ...sections.where((HeadwordSection s) => s.bucket == row),
    ];
    final List<HeadwordSection> letters = <HeadwordSection>[
      for (final HeadwordSection s in sections)
        if (isLetterBucket(s.bucket)) s,
    ];
    final List<HeadwordSection> others = <HeadwordSection>[
      for (final HeadwordSection s in sections)
        if (!kanaRows.contains(s.bucket) && !isLetterBucket(s.bucket)) s,
    ];
    final int kanaCount = kana.fold<int>(
      0,
      (int sum, HeadwordSection s) => sum + s.count,
    );
    final int letterCount = letters.fold<int>(
      0,
      (int sum, HeadwordSection s) => sum + s.count,
    );
    final bool japanese = (language ?? '').toLowerCase().startsWith('ja');
    final bool kanaPrimary =
        kana.isNotEmpty && (japanese || kanaCount >= letterCount);
    if (kanaPrimary) {
      return DictBrowseSectionLayout(
        primary: kana,
        letters: letters,
        others: others,
        kanaPrimary: true,
      );
    }
    return DictBrowseSectionLayout(
      primary: letters,
      letters: const <HeadwordSection>[],
      others: <HeadwordSection>[...kana, ...others],
      kanaPrimary: false,
    );
  }
}

/// 翻阅页的状态（spec §7.1）：当前分栏、检索词与匹配方式、按词典分组的候选、索引里
/// 当前词典的分段 / 付録、阅读区当前位置与后退栈。生命周期跟词典 tab（tab 保活时保留）。
///
/// 不持任何键表镜像：列表一律按窗口向 [DictBrowseEngine] 取，词典组与隐藏前缀每次调用
/// 时现读（[groupOf] / [hiddenPrefixesOf]），设置里改了下一次调用即生效。
class DictBrowseController extends ChangeNotifier {
  DictBrowseController({
    required this.engine,
    required this.groupOf,
    required this.hiddenPrefixesOf,
    this.candidatesOf,
    HeadwordMatch match = HeadwordMatch.prefix,
    this.defaultDictionary,
    this.onMatchChanged,
  }) : _match = match;

  final DictBrowseEngine engine;

  /// 当前词典组（D2：当前查词语言下可见的词典，按查词顺序），含建索引中的——是否
  /// 可翻阅由引擎状态决定。[states] 是这一次刚读到的、[candidatesOf] 全部词典的索引
  /// 状态（组可据此先排除引擎说不能翻阅的词典，组的语言、计数都只看可翻阅的）。
  final List<DictBrowseDictionary> Function(
    Map<String, HeadwordIndexState> states,
  )
  groupOf;

  /// 每次重读要问状态的词典名（组的候选全集，与 [groupOf] 同源）；null = 组成员不随
  /// 状态变（直接问 `groupOf(const {})` 的那些）。整个会话只经 [refreshGroup] 问这一次，
  /// 词典组、可翻阅状态、查词结果里的翻阅桥都读同一份结果（[stateOf]）。
  final List<String> Function()? candidatesOf;

  /// 某本词典的隐藏前缀（D17，每次调用时现读偏好）。
  final List<String> Function(String dictionary) hiddenPrefixesOf;

  /// 偏好「默认词典」（真名）；null / 不在组里 = 组里第一本可翻阅的。
  final String? Function()? defaultDictionary;

  /// 匹配方式变了（记进偏好）。
  final ValueChanged<HeadwordMatch>? onMatchChanged;

  /// 检索每本词典取几行（宽屏一次取够，窄屏先露 3 行、展开再看其余）。
  static const int rowsPerDictionary = 50;

  /// 键表窗口一次取的行数（索引分段列表的分页）。
  static const int windowPage = 100;

  bool _disposed = false;

  // ── 词典组与可翻阅状态 ──────────────────────────────────────────────

  List<DictBrowseDictionary> _group = const <DictBrowseDictionary>[];
  Map<String, HeadwordIndexState> _states =
      const <String, HeadwordIndexState>{};
  Map<String, HeadwordTraits> _traits = const <String, HeadwordTraits>{};

  /// 见过的显示名：换了分类以后，阅读区里还开着的那本可能已不在当前组里。
  final Map<String, String> _displayNames = <String, String>{};
  bool _groupLoaded = false;
  bool _groupFailed = false;
  int _groupSerial = 0;

  /// 组里的全部词典（含不可翻阅的）。
  List<DictBrowseDictionary> get group => _group;

  /// 可翻阅（索引就绪）的词典，按组内顺序。
  List<DictBrowseDictionary> get readyDictionaries => <DictBrowseDictionary>[
    for (final DictBrowseDictionary d in _group)
      if (_states[d.name] == HeadwordIndexState.ready) d,
  ];

  /// 正在建立索引的词典（维护服务在后台补建，建好后 [refreshGroup] 即可用）。
  List<DictBrowseDictionary> get buildingDictionaries => <DictBrowseDictionary>[
    for (final DictBrowseDictionary d in _group)
      if (_states[d.name] == HeadwordIndexState.missing) d,
  ];

  /// 至少成功读到过一次词典组与状态。
  bool get groupLoaded => _groupLoaded;

  /// 最近一次重读失败（读状态出错）。此时组与状态仍是上一次成功读到的那份——读失败
  /// 不是「词典都不可翻阅」，阅读位置、后退栈与检索结果都不动；界面在没有可用词典时
  /// 给错误状态 + 重试（[retryGroup]）。
  bool get groupFailed => _groupFailed;

  /// 词典组读取失败后重试。
  Future<bool> retryGroup() => refreshGroup();

  HeadwordIndexState stateOf(String dictionary) =>
      _states[dictionary] ?? HeadwordIndexState.unsupported;

  /// 词典随包声明的特征（能检索哪几栏、是不是竖排）。
  HeadwordTraits traitsOf(String dictionary) =>
      _traits[dictionary] ?? HeadwordTraits.none;

  DictBrowseDictionary? dictionaryNamed(String name) {
    for (final DictBrowseDictionary d in _group) {
      if (d.name == name) return d;
    }
    return null;
  }

  String displayNameOf(String dictionary) =>
      _displayNames[dictionary] ?? dictionary;

  /// 重读词典组与各本状态（进入翻阅、词典增删 / 开关、索引补建完成后调）。返回 true =
  /// 这一次的结果已应用；false = 读取失败（保留上一次，见 [groupFailed]）或被更新的一次
  /// 重读取代（只应用最新一次发起的，旧结果晚到也不覆盖新结果）。
  Future<bool> refreshGroup() async {
    final int serial = ++_groupSerial;
    final List<String> names =
        candidatesOf?.call() ??
        <String>[
          for (final DictBrowseDictionary d in groupOf(
            const <String, HeadwordIndexState>{},
          ))
            d.name,
        ];
    final Map<String, HeadwordIndexState> states;
    final Map<String, HeadwordTraits> traits;
    try {
      states = names.isEmpty
          ? const <String, HeadwordIndexState>{}
          : await engine.states(names);
      final List<String> ready = <String>[
        for (final String n in names)
          if (states[n] == HeadwordIndexState.ready) n,
      ];
      traits = ready.isEmpty
          ? const <String, HeadwordTraits>{}
          : await engine.traits(ready);
    } on Object catch (e, stack) {
      if (_disposed || serial != _groupSerial) return false;
      _report('states', e, stack);
      _groupFailed = true;
      _notify();
      return false;
    }
    if (_disposed || serial != _groupSerial) return false;
    final List<DictBrowseDictionary> group = groupOf(states);
    final bool changed =
        !listEquals(group, _group) ||
        !mapEquals(states, _states) ||
        !mapEquals(traits, _traits);
    _group = group;
    _states = states;
    _traits = traits;
    for (final DictBrowseDictionary d in group) {
      _displayNames[d.name] = d.displayName;
    }
    _groupLoaded = true;
    _groupFailed = false;
    _dropUnavailable();
    if (_indexDictionary == null ||
        dictionaryNamed(_indexDictionary!) == null ||
        stateOf(_indexDictionary!) != HeadwordIndexState.ready) {
      final String? fallback = _preferredDictionary();
      if (fallback != _indexDictionary) {
        _indexDictionary = fallback;
        _resetIndex();
        if (fallback != null) unawaited(_loadIndex(fallback));
      }
    }
    if (changed && _query.isNotEmpty) _startSearch();
    _notify();
    return true;
  }

  /// 词典被删 / 关掉 / 不再可翻阅：阅读区、后退栈与检索结果里不再留着它（否则下一次
  /// 翻条 / 后退会拿一本已经没有的词典去调引擎）。
  void _dropUnavailable() {
    bool usable(String dictionary) =>
        _states[dictionary] == HeadwordIndexState.ready;
    _backStack.removeWhere((DictBrowseLocation l) => !usable(l.dictionary));
    final DictBrowseArticle? article = _article;
    if (article != null && !usable(article.dictionary)) {
      _articleSerial++;
      _article = null;
      _articleLoading = false;
      _articleFailed = false;
      _pendingAnchor = null;
    }
    final ({DictBrowseLocation location, _History history})? failed =
        _failedOpen;
    if (failed != null && !usable(failed.location.dictionary)) {
      _failedOpen = null;
      _articleFailed = false;
    }
    if (_groups.any((HeadwordGroup g) => !usable(g.dictionaryName))) {
      _groups = <HeadwordGroup>[
        for (final HeadwordGroup g in _groups)
          if (usable(g.dictionaryName)) g,
      ];
    }
  }

  String? _preferredDictionary() {
    final List<DictBrowseDictionary> ready = readyDictionaries;
    if (ready.isEmpty) return null;
    final String? wanted = defaultDictionary?.call();
    if (wanted != null) {
      for (final DictBrowseDictionary d in ready) {
        if (d.name == wanted) return d.name;
      }
    }
    return ready.first.name;
  }

  // ── 分栏 ────────────────────────────────────────────────────────────

  DictBrowsePanel _panel = DictBrowsePanel.search;
  DictBrowsePanel get panel => _panel;

  void setPanel(DictBrowsePanel panel) {
    if (_panel == panel) return;
    _panel = panel;
    _notify();
  }

  // ── 检索 ────────────────────────────────────────────────────────────

  String _query = '';
  HeadwordMatch _match;
  List<HeadwordGroup> _groups = const <HeadwordGroup>[];
  bool _searching = false;
  bool _searchFailed = false;
  int _searchSerial = 0;
  Future<void>? _searchFuture;

  /// 「还有 N 条」再取失败的组（按钮上显示重试）。
  final Set<String> _expandFailed = <String>{};

  /// 用户展开过的组（取了更多行）：词典名 → 这次要取的行数。
  final Map<String, int> _expandedRows = <String, int>{};

  /// 用户选的检索范围（本次运行内记住）。
  HeadwordScope _scope = HeadwordScope.headword;

  String get query => _query;
  HeadwordMatch get match => _match;

  /// 当前词典组能检索的范围：组里至少一本有的栏，按 [HeadwordScope] 的顺序。
  List<HeadwordScope> get availableScopes {
    final List<DictBrowseDictionary> ready = readyDictionaries;
    return <HeadwordScope>[
      for (final HeadwordScope s in HeadwordScope.values)
        if (s == HeadwordScope.headword ||
            ready.any(
              (DictBrowseDictionary d) => traitsOf(d.name).scopes.contains(s),
            ))
          s,
    ];
  }

  /// 生效的检索范围：选的那一栏在当前组里没有时退回词头，换回有它的组又恢复。
  HeadwordScope get scope =>
      availableScopes.contains(_scope) ? _scope : HeadwordScope.headword;

  void setScope(HeadwordScope scope) {
    if (scope == this.scope) return;
    _scope = scope;
    _expandedRows.clear();
    _expandFailed.clear();
    // 换了范围，旧结果是另一种内容，不留在画面上等。
    _groups = const <HeadwordGroup>[];
    _startSearch();
    _notify();
  }

  List<HeadwordGroup> get groups => _groups;
  bool get searching => _searching;

  /// 上一次检索出错（界面给错误状态 + 重试）。
  bool get searchFailed => _searchFailed;

  bool expandFailed(String dictionary) => _expandFailed.contains(dictionary);

  /// 重试检索（出错后）。
  void retrySearch() => _startSearch();

  void _startSearch() {
    final Future<void> future = _runSearch();
    _searchFuture = future;
    unawaited(future);
  }

  /// 检索框回车：等**这个词**的检索落定再给第一条（词典, 行）；没有结果 / 出错 / 期间又
  /// 换了词返回 null。不拿上一次检索的结果顶替。
  Future<(String, HeadwordRow)?> submitQuery(String query) async {
    setQuery(query);
    Future<void>? awaited;
    while (!_disposed && !identical(awaited, _searchFuture)) {
      awaited = _searchFuture;
      if (awaited != null) await awaited;
    }
    if (_disposed || _query != query || _searching || _searchFailed) {
      return null;
    }
    for (final HeadwordGroup g in _groups) {
      if (g.rows.isNotEmpty) return (g.dictionaryName, g.rows.first);
    }
    return null;
  }

  void _setMatchInternal(HeadwordMatch match) {
    if (match == _match) return;
    _match = match;
    onMatchChanged?.call(match);
  }

  /// 换检索词（边输边搜；同一通道新请求取代旧请求）。
  void setQuery(String query) {
    if (query == _query) return;
    _query = query;
    _expandedRows.clear();
    _expandFailed.clear();
    _startSearch();
    _notify();
  }

  void setMatch(HeadwordMatch match) {
    if (match == _match) return;
    _setMatchInternal(match);
    _expandedRows.clear();
    _expandFailed.clear();
    _startSearch();
    _notify();
  }

  /// 某组再多取一批（「还有 N 条」）。
  Future<void> expandGroup(String dictionary) async {
    HeadwordGroup? current;
    for (final HeadwordGroup g in _groups) {
      if (g.dictionaryName == dictionary) current = g;
    }
    if (current == null) return;
    final int rows = current.rows.length + rowsPerDictionary * 4;
    _expandedRows[dictionary] = rows;
    final bool hadFailed = _expandFailed.remove(dictionary);
    if (hadFailed) _notify();
    final int serial = _searchSerial;
    final HeadwordSearchResult result;
    try {
      result = await engine.search(
        _query,
        dictionaries: <String>[dictionary],
        scope: scope,
        match: _match,
        rowsPerDictionary: rows,
        hiddenKeyPrefixes: <String, List<String>>{
          dictionary: hiddenPrefixesOf(dictionary),
        },
      );
    } on Object catch (e, stack) {
      if (_disposed || serial != _searchSerial) return;
      _report('expandGroup', e, stack);
      _expandedRows.remove(dictionary);
      _expandFailed.add(dictionary);
      _notify();
      return;
    }
    if (_disposed || serial != _searchSerial || result.groups.isEmpty) return;
    _groups = <HeadwordGroup>[
      for (final HeadwordGroup g in _groups)
        g.dictionaryName == dictionary ? result.groups.first : g,
    ];
    _notify();
  }

  Future<void> _runSearch() async {
    final int serial = ++_searchSerial;
    final String query = _query;
    final HeadwordScope scope = this.scope;
    final List<String> names = <String>[
      for (final DictBrowseDictionary d in readyDictionaries)
        if (scope == HeadwordScope.headword ||
            traitsOf(d.name).scopes.contains(scope))
          d.name,
    ];
    if (query.trim().isEmpty || names.isEmpty) {
      engine.cancel(HeadwordSearchChannel.browse);
      _groups = const <HeadwordGroup>[];
      _searching = false;
      _searchFailed = false;
      _notify();
      return;
    }
    _searching = true;
    _searchFailed = false;
    _notify();
    final HeadwordSearchResult result;
    try {
      result = await engine.search(
        query,
        dictionaries: names,
        scope: scope,
        match: _match,
        rowsPerDictionary: rowsPerDictionary,
        hiddenKeyPrefixes: <String, List<String>>{
          for (final String n in names) n: hiddenPrefixesOf(n),
        },
        channel: HeadwordSearchChannel.browse,
      );
    } on Object catch (e, stack) {
      if (_disposed || serial != _searchSerial) return;
      _report('search', e, stack);
      _groups = const <HeadwordGroup>[];
      _searching = false;
      _searchFailed = true;
      _notify();
      return;
    }
    // superseded：通道上有更新的请求，它的结果会接着到；本次什么都不动。
    if (_disposed || serial != _searchSerial || result.superseded) return;
    _groups = result.groups;
    _searching = false;
    _notify();
  }

  // ── 索引（当前词典的分段 / 付録 / 关于）────────────────────────────

  String? _indexDictionary;
  List<HeadwordSection> _sections = const <HeadwordSection>[];
  List<SpecialKeyGroup> _specialKeys = const <SpecialKeyGroup>[];
  List<DictBrowseOutlineSection> _outline = const <DictBrowseOutlineSection>[];
  String? _description;
  bool _indexLoading = false;
  HeadwordSection? _openSection;
  List<HeadwordRow> _sectionRows = const <HeadwordRow>[];
  bool _sectionExhausted = false;
  bool _sectionLoading = false;
  bool _indexFailed = false;
  bool _sectionFailed = false;
  int _indexSerial = 0;

  String? get indexDictionary => _indexDictionary;
  List<HeadwordSection> get sections => _sections;
  List<SpecialKeyGroup> get specialKeys => _specialKeys;

  /// 当前词典自带的付録目录（原书的分组与次序）；空 = 没有目录页，界面退回 [specialKeys]。
  List<DictBrowseOutlineSection> get outline => _outline;

  /// 「关于」：null = 存量词典没有（界面提示重新导入后可见）。
  String? get description => _description;
  bool get indexLoading => _indexLoading;

  /// 索引（分段 / 付録 / 关于）读取出错。
  bool get indexFailed => _indexFailed;

  /// 分段列表取下一页出错（列表底部给重试）。
  bool get sectionFailed => _sectionFailed;

  void retryIndex() {
    final String? dictionary = _indexDictionary;
    if (dictionary == null) return;
    _resetIndex();
    unawaited(_loadIndex(dictionary));
    _notify();
  }

  /// 分段列表出错后重试：从已取到的末尾接着取（一行都没有时从分段第一行起）。
  Future<void> retrySectionRows() async {
    final String? dictionary = _indexDictionary;
    final HeadwordSection? section = _openSection;
    if (dictionary == null || section == null || _sectionLoading) return;
    _sectionFailed = false;
    _notify();
    if (_sectionRows.isEmpty) {
      await _loadSectionRows(dictionary, section.startRank, first: true);
    } else {
      await _loadSectionRows(dictionary, _sectionRows.last.rank + 1);
    }
  }

  /// 索引里展开着的分段（null = 显示分段网格）。
  HeadwordSection? get openSection => _openSection;
  List<HeadwordRow> get sectionRows => _sectionRows;
  bool get sectionExhausted => _sectionExhausted;

  DictBrowseSectionLayout get sectionLayout => DictBrowseSectionLayout.of(
    _sections,
    language: _indexDictionary == null
        ? null
        : dictionaryNamed(_indexDictionary!)?.language,
  );

  void setIndexDictionary(String dictionary) {
    if (dictionary == _indexDictionary) return;
    _indexDictionary = dictionary;
    _resetIndex();
    unawaited(_loadIndex(dictionary));
    _notify();
  }

  void _resetIndex() {
    _indexSerial++;
    _sections = const <HeadwordSection>[];
    _specialKeys = const <SpecialKeyGroup>[];
    _outline = const <DictBrowseOutlineSection>[];
    _description = null;
    _openSection = null;
    _sectionRows = const <HeadwordRow>[];
    _sectionExhausted = false;
    _sectionLoading = false;
    _indexFailed = false;
    _sectionFailed = false;
  }

  /// 隐藏前缀改了（设置里）：重取索引分段、检索，以及阅读区当前词条的位置与邻条。
  Future<void> reloadAfterHiddenPrefixesChanged() async {
    final String? dict = _indexDictionary;
    if (dict != null) {
      _resetIndex();
      await _loadIndex(dict);
    }
    _startSearch();
    await _searchFuture;
    await _refreshCurrentNeighbors();
  }

  /// 当前词条不重载内容，只按现在的隐藏前缀重新定位并重取上一条 / 下一条。
  Future<void> _refreshCurrentNeighbors() async {
    final DictBrowseArticle? article = _article;
    if (article == null) return;
    final int serial = _articleSerial;
    final List<String> hidden = hiddenPrefixesOf(article.dictionary);
    try {
      DictBrowseArticle located = article;
      if (article.location.kind == DictBrowseArticleKind.headword) {
        located = article.withRank(
          await engine.locate(
            article.dictionary,
            article.location.key,
            hiddenKeyPrefixes: hidden,
          ),
        );
      }
      final (DictBrowseNeighbor?, DictBrowseNeighbor?, String?) neighbors =
          await _neighborsOf(located, hidden);
      if (_disposed || serial != _articleSerial) return;
      _article = located.withNeighbors(
        neighbors.$1,
        neighbors.$2,
        title: neighbors.$3,
      );
      _notify();
    } on Object catch (e, stack) {
      if (_disposed || serial != _articleSerial) return;
      _report('neighbors', e, stack);
    }
  }

  Future<void> _loadIndex(String dictionary) async {
    final int serial = _indexSerial;
    _indexLoading = true;
    _indexFailed = false;
    _notify();
    final List<String> hidden = hiddenPrefixesOf(dictionary);
    final List<HeadwordSection> sections;
    final List<SpecialKeyGroup> special;
    final List<DictBrowseOutlineSection> outline;
    final String? description;
    try {
      sections = await engine.sections(dictionary, hiddenKeyPrefixes: hidden);
      special = await engine.specialKeys(dictionary, hiddenKeyPrefixes: hidden);
      outline = await _loadOutline(dictionary, special);
      description = await engine.description(dictionary);
    } on Object catch (e, stack) {
      if (_disposed || serial != _indexSerial) return;
      _report('index', e, stack);
      _indexLoading = false;
      _indexFailed = true;
      _notify();
      return;
    }
    if (_disposed || serial != _indexSerial) return;
    _sections = sections;
    _specialKeys = special;
    _outline = outline;
    _description = description;
    _indexLoading = false;
    _notify();
  }

  /// MDict 的「关于本词典」键：转换工具常把原书的付録目录写在这一页里。
  static const String _kAboutKey = ':about';

  /// 不带「付録」字样的目录页：只有它真的指向本词典的某个付録页才算（「目次」也是个普通词）。
  static const List<String> _kBareContentsKeys = <String>['目次', '目录', '目錄'];

  /// 读词典自带的目录页。候选依次是 `:about`、引擎认出的目录页、光秃秃的「目次」；
  /// 取第一张解析得出条目的。
  Future<List<DictBrowseOutlineSection>> _loadOutline(
    String dictionary,
    List<SpecialKeyGroup> special,
  ) async {
    if (special.isEmpty) return const <DictBrowseOutlineSection>[];
    final Set<String> pages = <String>{
      for (final SpecialKeyGroup g in special)
        for (final SpecialKeyPage p in g.pages) p.key,
    };
    Future<List<DictBrowseOutlineSection>> read(String key) async =>
        parseDictBrowseOutline((await engine.records(dictionary, key)).join());
    for (final String key in <String>[
      if (pages.contains(_kAboutKey)) _kAboutKey,
      for (final SpecialKeyGroup g in special)
        if (g.isContents && g.pages.length == 1) g.pages.single.key,
    ]) {
      final List<DictBrowseOutlineSection> outline = await read(key);
      // 「付録」这个名字也可能是正文本身（一整页索引），那种页的条目全是词头。
      if (outline.isNotEmpty && _outlineLength(outline) <= _kMaxOutlineItems) {
        return _existingOnly(
          dictionary,
          await _expandOutline(dictionary, outline),
        );
      }
    }
    for (final String key in _kBareContentsKeys) {
      final List<DictBrowseOutlineSection> outline = await read(key);
      if (outline.any(
        (DictBrowseOutlineSection s) =>
            s.items.any((DictBrowseOutlineItem i) => pages.contains(i.key)),
      )) {
        return _existingOnly(dictionary, outline);
      }
    }
    return const <DictBrowseOutlineSection>[];
  }

  /// 去掉词典里没有的条目：转换工具常漏掉个别页面、链接却留着，列出来点开是空的。
  Future<List<DictBrowseOutlineSection>> _existingOnly(
    String dictionary,
    List<DictBrowseOutlineSection> outline,
  ) async {
    final Set<String> keys = <String>{
      for (final DictBrowseOutlineSection s in outline)
        for (final DictBrowseOutlineItem i in s.items) i.key,
    };
    final Set<String> missing = <String>{};
    await Future.wait(<Future<void>>[
      for (final String key in keys)
        engine.records(dictionary, key).then((List<String> records) {
          if (records.isEmpty) missing.add(key);
        }),
    ]);
    if (missing.isEmpty) return outline;
    return <DictBrowseOutlineSection>[
      for (final DictBrowseOutlineSection s in outline)
        if (s.items.any((DictBrowseOutlineItem i) => !missing.contains(i.key)))
          DictBrowseOutlineSection(
            title: s.title,
            items: <DictBrowseOutlineItem>[
              for (final DictBrowseOutlineItem i in s.items)
                if (!missing.contains(i.key)) i,
            ],
          ),
    ];
  }

  /// 有的词典目录只写一条「インデックス」，真正的目录在它的下一层、下两层：换成那一层，
  /// 其中还是清单页的各成一组。
  Future<List<DictBrowseOutlineSection>> _expandOutline(
    String dictionary,
    List<DictBrowseOutlineSection> outline,
  ) async {
    if (_outlineLength(outline) != 1) return outline;
    Future<List<DictBrowseOutlineItem>?> list(DictBrowseOutlineItem i) async =>
        dictBrowseListPageItems(await engine.records(dictionary, i.key));
    final List<DictBrowseOutlineItem>? items = await list(
      outline.single.items.single,
    );
    if (items == null || items.length > _kMaxOutlineGroups) return outline;
    final List<DictBrowseOutlineSection> groups = <DictBrowseOutlineSection>[];
    final List<DictBrowseOutlineItem> loose = <DictBrowseOutlineItem>[];
    for (final DictBrowseOutlineItem i in items) {
      final List<DictBrowseOutlineItem>? below = await list(i);
      if (below == null) {
        loose.add(i);
      } else {
        groups.add(DictBrowseOutlineSection(title: i.label, items: below));
      }
    }
    return <DictBrowseOutlineSection>[
      if (loose.isNotEmpty) DictBrowseOutlineSection(title: '', items: loose),
      ...groups,
    ];
  }

  /// 展开时一层最多这么多组：每组要多读一页。
  static const int _kMaxOutlineGroups = 16;

  /// 目录条目的上限：再多就不是目录，是一张词条索引。
  static const int _kMaxOutlineItems = 200;

  static int _outlineLength(List<DictBrowseOutlineSection> outline) => outline
      .fold(0, (int n, DictBrowseOutlineSection s) => n + s.items.length);

  /// [dictionary] 的目录条目（按原书次序）；不是索引栏正看着的那本就没有。
  List<DictBrowseOutlineItem> _outlineItemsOf(String dictionary) =>
      _indexDictionary != dictionary
      ? const <DictBrowseOutlineItem>[]
      : <DictBrowseOutlineItem>[
          for (final DictBrowseOutlineSection s in _outline) ...s.items,
        ];

  /// 展开索引里的一个分段：从它的第一行起按窗口取。
  Future<void> openIndexSection(HeadwordSection section) async {
    final String? dictionary = _indexDictionary;
    if (dictionary == null) return;
    _openSection = section;
    _sectionRows = const <HeadwordRow>[];
    _sectionExhausted = false;
    _sectionLoading = false;
    _sectionFailed = false;
    _notify();
    await _loadSectionRows(dictionary, section.startRank, first: true);
  }

  void closeIndexSection() {
    if (_openSection == null) return;
    _openSection = null;
    _sectionRows = const <HeadwordRow>[];
    _sectionLoading = false;
    _sectionFailed = false;
    _notify();
  }

  /// 分段列表滚到底：再取一页（到分段末尾为止）。
  Future<void> loadMoreSectionRows() async {
    final String? dictionary = _indexDictionary;
    if (dictionary == null || _sectionExhausted || _sectionLoading) return;
    if (_sectionRows.isEmpty) return;
    await _loadSectionRows(dictionary, _sectionRows.last.rank + 1);
  }

  Future<void> _loadSectionRows(
    String dictionary,
    int fromRank, {
    bool first = false,
  }) async {
    final HeadwordSection? section = _openSection;
    if (section == null) return;
    final int serial = _indexSerial;
    _sectionLoading = true;
    _sectionFailed = false;
    final int remaining = section.count - _sectionRows.length;
    List<HeadwordRow> rows;
    try {
      rows = remaining <= 0
          ? const <HeadwordRow>[]
          : await engine.window(
              dictionary,
              fromRank,
              before: 0,
              after: (remaining < windowPage ? remaining : windowPage) - 1,
              hiddenKeyPrefixes: hiddenPrefixesOf(dictionary),
            );
    } on Object catch (e, stack) {
      if (_disposed ||
          serial != _indexSerial ||
          !identical(section, _openSection)) {
        return;
      }
      _report('sectionRows', e, stack);
      _sectionLoading = false;
      _sectionFailed = true;
      _notify();
      return;
    }
    if (_disposed ||
        serial != _indexSerial ||
        !identical(section, _openSection)) {
      return;
    }
    _sectionLoading = false;
    final List<HeadwordRow> fresh = <HeadwordRow>[
      for (final HeadwordRow r in rows)
        if (r.rank >= fromRank) r,
    ];
    _sectionRows = first ? fresh : <HeadwordRow>[..._sectionRows, ...fresh];
    _sectionExhausted = fresh.isEmpty || _sectionRows.length >= section.count;
    _notify();
  }

  // ── 阅读区 ──────────────────────────────────────────────────────────

  DictBrowseArticle? _article;
  bool _articleLoading = false;
  bool _articleFailed = false;
  ({DictBrowseLocation location, _History history})? _failedOpen;
  int _articleSerial = 0;
  final List<DictBrowseLocation> _backStack = <DictBrowseLocation>[];

  DictBrowseArticle? get article => _article;
  bool get articleLoading => _articleLoading;
  bool get canGoBack => _backStack.isNotEmpty;

  /// 上一次打开词条出错（阅读区给错误状态 + 重试）。
  bool get articleFailed => _articleFailed;

  /// 重开出错的那一条（沿用失败那次的后退栈动作，避免丢栈或漏栈）。
  Future<void> retryArticle() async {
    final ({DictBrowseLocation location, _History history})? failed =
        _failedOpen;
    if (failed == null) return;
    await _open(failed.location, history: failed.history);
  }

  /// 当前词条里待滚到的锚点（`entry://X#id`）：阅读区渲染完取走（[takePendingAnchor]）。
  String? _pendingAnchor;

  String? takePendingAnchor() {
    final String? anchor = _pendingAnchor;
    _pendingAnchor = null;
    return anchor;
  }

  /// 打开 [dictionary] 里的键 [key]。它其实是付録的
  /// 一页时（正文里的链接、存下来的位置）落定后按付録处理。[pushHistory]：当前位置压入后退栈（上一条 /
  /// 下一条、后退本身不压）。
  Future<void> openHeadword(
    String dictionary,
    String key, {
    String? anchor,
    bool pushHistory = true,
  }) => _open(
    DictBrowseLocation(
      dictionary: dictionary,
      key: key,
      kind: DictBrowseArticleKind.headword,
      anchor: anchor,
    ),
    history: pushHistory ? _History.push : _History.none,
  );

  /// 打开列表 / 检索结果里的一行。
  Future<void> openRow(String dictionary, HeadwordRow row) =>
      openHeadword(dictionary, row.key, anchor: row.anchor);

  /// 打开付録的一页。
  Future<void> openSpecial(String dictionary, SpecialKeyPage page) => _open(
    DictBrowseLocation(
      dictionary: dictionary,
      key: page.key,
      kind: DictBrowseArticleKind.special,
    ),
    history: _History.push,
  );

  /// 打开付録目录里的一条。
  Future<void> openOutlineItem(String dictionary, DictBrowseOutlineItem item) =>
      _open(
        DictBrowseLocation(
          dictionary: dictionary,
          key: item.key,
          kind: DictBrowseArticleKind.special,
          anchor: item.anchor,
        ),
        history: _History.push,
      );

  /// 打开「关于」。
  Future<void> openAbout(String dictionary) => _open(
    DictBrowseLocation(
      dictionary: dictionary,
      key: '',
      kind: DictBrowseArticleKind.about,
    ),
    history: _History.push,
  );

  Future<void> goPrevious() async {
    final DictBrowseNeighbor? target = _article?.previous;
    if (target != null) await _open(target.location, history: _History.none);
  }

  Future<void> goNext() async {
    final DictBrowseNeighbor? target = _article?.next;
    if (target != null) await _open(target.location, history: _History.none);
  }

  /// 后退：栈顶等打开**落定**时才弹出——被更新的打开请求取代时它还留在栈里。
  Future<void> back() async {
    if (_backStack.isEmpty) return;
    await _open(_backStack.last, history: _History.back);
  }

  /// 从查词结果的桥进来（「在 X 中翻阅」/「本词典还有」的候选）：检索框带上这个键并
  /// 打开它（spec §7.2）。
  Future<void> openFromLookup(String dictionary, String key) async {
    _panel = DictBrowsePanel.search;
    if (_query != key ||
        _match != HeadwordMatch.prefix ||
        scope != HeadwordScope.headword) {
      _query = key;
      _scope = HeadwordScope.headword;
      _setMatchInternal(HeadwordMatch.prefix);
      _expandedRows.clear();
      _expandFailed.clear();
      _startSearch();
    }
    await openHeadword(dictionary, key);
  }

  Future<void> _open(
    DictBrowseLocation requested, {
    required _History history,
  }) async {
    // 正开着的词条里换个位置（同一词条的下一条例句）：只滚过去，不重新加载。
    final DictBrowseArticle? open = _article;
    if (open != null &&
        !_articleLoading &&
        !_articleFailed &&
        requested.anchor != null &&
        open.location.copyWithoutAnchor == requested.copyWithoutAnchor) {
      _pendingAnchor = requested.anchor;
      _article = open.withLocation(requested);
      _notify();
      return;
    }
    final int serial = ++_articleSerial;
    _articleLoading = true;
    _articleFailed = false;
    _notify();
    DictBrowseLocation location = requested;
    final String dictionary = location.dictionary;
    final List<String> hidden = hiddenPrefixesOf(dictionary);
    final List<String> records;
    final int? rank;
    try {
      records = switch (location.kind) {
        DictBrowseArticleKind.about => <String>[
          if (await engine.description(dictionary) case final String html
              when html.isNotEmpty)
            html,
        ],
        _ => await engine.records(dictionary, location.key),
      };
      rank = location.kind == DictBrowseArticleKind.headword
          ? await engine.locate(
              dictionary,
              location.key,
              hiddenKeyPrefixes: hidden,
            )
          : null;
      // 有内容却不在键表里：付録的一页。哪些键算付録由引擎判，这里不看键名。
      if (location.kind == DictBrowseArticleKind.headword &&
          rank == null &&
          records.isNotEmpty) {
        final List<SpecialKeyGroup> groups = await _specialKeysOf(
          dictionary,
          hidden,
        );
        if (_outlineItemsOf(
              dictionary,
            ).any((DictBrowseOutlineItem i) => i.key == requested.key) ||
            groups.any(
              (SpecialKeyGroup g) =>
                  g.pages.any((SpecialKeyPage p) => p.key == requested.key),
            )) {
          location = DictBrowseLocation(
            dictionary: dictionary,
            key: requested.key,
            kind: DictBrowseArticleKind.special,
            anchor: requested.anchor,
          );
        }
      }
    } on Object catch (e, stack) {
      if (_disposed || serial != _articleSerial) return;
      _report('open', e, stack);
      _articleLoading = false;
      _articleFailed = true;
      _failedOpen = (location: requested, history: history);
      _notify();
      return;
    }
    if (_disposed || serial != _articleSerial) return;
    // 后退栈在打开落定时才动：被取代的请求既不压栈也不弹栈（BUG：连点两次压两份、被
    // 取代的后退把栈顶丢掉）。
    final DictBrowseArticle? previous = _article;
    switch (history) {
      case _History.push:
        final DictBrowseLocation? from = previous?.location.copyWithoutAnchor;
        if (from != null &&
            from != location.copyWithoutAnchor &&
            (_backStack.isEmpty || _backStack.last != from)) {
          _backStack.add(from);
        }
      case _History.back:
        if (_backStack.isNotEmpty && _backStack.last == requested) {
          _backStack.removeLast();
        }
      case _History.none:
        break;
    }
    _failedOpen = null;
    final DictBrowseArticle article = DictBrowseArticle(
      location: location,
      title: _titleOf(location, rank: rank, records: records),
      records: records,
      rank: rank,
      serial: serial,
    );
    _pendingAnchor = location.anchor;
    _article = article;
    _articleLoading = false;
    _notify();
    final (DictBrowseNeighbor?, DictBrowseNeighbor?, String?) neighbors;
    try {
      neighbors = await _neighborsOf(article, hidden);
    } on Object catch (e, stack) {
      // 邻条取不到只是没有上一条 / 下一条按钮，正文照常。
      if (!_disposed && serial == _articleSerial) {
        _report('neighbors', e, stack);
      }
      return;
    }
    if (_disposed || serial != _articleSerial) return;
    // 取邻条期间可能换过锚点（见开头），位置以现在的为准。
    _article = (_article ?? article).withNeighbors(
      neighbors.$1,
      neighbors.$2,
      title: neighbors.$3,
    );
    _notify();
  }

  String _titleOf(
    DictBrowseLocation location, {
    required int? rank,
    required List<String> records,
  }) {
    if (location.kind == DictBrowseArticleKind.about) return '';
    if (location.kind == DictBrowseArticleKind.headword && rank != null) {
      return location.key;
    }
    for (final DictBrowseOutlineItem i in _outlineItemsOf(
      location.dictionary,
    )) {
      if (i.key == location.key) return i.label;
    }
    if (location.kind == DictBrowseArticleKind.special) {
      return _specialTitle(location.key);
    }
    // 有内容却不在键表里：转换工具的内部页面（目录的下一层、索引的第 n 页）。键是内部
    // 编号，不给人看，用页面自己的标题。
    return dictBrowseHeadingOf(records) ?? location.key;
  }

  /// [dictionary] 的付録：索引栏正看着这本就用它那份，否则现取。
  Future<List<SpecialKeyGroup>> _specialKeysOf(
    String dictionary,
    List<String> hidden,
  ) async => _indexDictionary == dictionary && _specialKeys.isNotEmpty
      ? _specialKeys
      : await engine.specialKeys(dictionary, hiddenKeyPrefixes: hidden);

  /// 付録页的标题：组名（D3：原样用键名），多页时带「（n）」。
  String _specialTitle(String key) {
    for (final SpecialKeyGroup g in _specialKeys) {
      for (final SpecialKeyPage p in g.pages) {
        if (p.key == key) return specialPageLabel(g, p);
      }
    }
    return specialGroupLabel(key.startsWith(':') ? key.substring(1) : key);
  }

  /// 付録页按钮上的字：组名，多页时第 n 页带「（n）」。
  static String specialPageLabel(SpecialKeyGroup group, SpecialKeyPage page) =>
      group.pages.length > 1 && page.page > 0
      ? t.dict_browse_appendix_page_label(
          name: specialGroupLabel(group.name),
          page: '${page.page}',
        )
      : specialGroupLabel(group.name);

  static final RegExp _kAppendixPrefix = RegExp(
    r'^(?:appendix[-_])+',
    caseSensitive: false,
  );

  /// 附录组名显示时去掉键名里的 `appendix-`（`appendix-Appendix_地名` → `地名`）、
  /// 下划线换成空格；去完是空的就原样。
  static String specialGroupLabel(String name) {
    final String label = name
        .replaceFirst(_kAppendixPrefix, '')
        .replaceAll('_', ' ')
        .trim();
    return label.isEmpty ? name : label;
  }

  /// 上一条 / 下一条，以及（主键表词条的）规范行的键。
  Future<(DictBrowseNeighbor?, DictBrowseNeighbor?, String?)> _neighborsOf(
    DictBrowseArticle article,
    List<String> hidden,
  ) async {
    final String dictionary = article.dictionary;
    switch (article.location.kind) {
      case DictBrowseArticleKind.about:
        return (null, null, null);
      case DictBrowseArticleKind.special:
        final List<DictBrowseOutlineItem> items = _outlineItemsOf(dictionary);
        final int inOutline = items.indexWhere(
          (DictBrowseOutlineItem i) => i.key == article.location.key,
        );
        if (inOutline >= 0) {
          DictBrowseNeighbor? item(int i) => i < 0 || i >= items.length
              ? null
              : DictBrowseNeighbor(
                  location: DictBrowseLocation(
                    dictionary: dictionary,
                    key: items[i].key,
                    kind: DictBrowseArticleKind.special,
                    anchor: items[i].anchor,
                  ),
                  label: items[i].label,
                );
          return (item(inOutline - 1), item(inOutline + 1), null);
        }
        final List<SpecialKeyGroup> groups = await _specialKeysOf(
          dictionary,
          hidden,
        );
        final List<(SpecialKeyGroup, SpecialKeyPage)> pages =
            <(SpecialKeyGroup, SpecialKeyPage)>[
              for (final SpecialKeyGroup g in groups)
                for (final SpecialKeyPage p in g.pages) (g, p),
            ];
        final int at = pages.indexWhere(
          ((SpecialKeyGroup, SpecialKeyPage) e) =>
              e.$2.key == article.location.key,
        );
        if (at < 0) return (null, null, null);
        DictBrowseNeighbor? neighbor(int i) => i < 0 || i >= pages.length
            ? null
            : DictBrowseNeighbor(
                location: DictBrowseLocation(
                  dictionary: dictionary,
                  key: pages[i].$2.key,
                  kind: DictBrowseArticleKind.special,
                ),
                label: specialPageLabel(pages[i].$1, pages[i].$2),
              );
        return (neighbor(at - 1), neighbor(at + 1), null);
      case DictBrowseArticleKind.headword:
        final int? rank = article.rank;
        if (rank == null) return (null, null, null);
        final List<HeadwordRow> rows = await engine.window(
          dictionary,
          rank,
          before: 1,
          after: 1,
          hiddenKeyPrefixes: hidden,
        );
        HeadwordRow? before;
        HeadwordRow? center;
        HeadwordRow? after;
        for (final HeadwordRow r in rows) {
          if (r.rank < rank) before = r;
          if (r.rank == rank) center = r;
          if (r.rank > rank && after == null) after = r;
        }
        DictBrowseNeighbor? neighbor(HeadwordRow? row) => row == null
            ? null
            : DictBrowseNeighbor(
                location: DictBrowseLocation(
                  dictionary: dictionary,
                  key: row.key,
                  kind: DictBrowseArticleKind.headword,
                ),
                label: row.label,
              );
        return (neighbor(before), neighbor(after), center?.label);
    }
  }

  // ── 链接 ────────────────────────────────────────────────────────────

  /// 阅读区正文里点了链接（JS 回传原始 [href]）。按 spec §6.2：页内锚点 → 当前词典
  /// 精确定位 → 词典组完全一致（唯一命中直接开、多个进候选）→ 交回调用方用可见文字
  /// 查词。
  Future<DictBrowseLinkOutcome> followLink(String href) async {
    final DictBrowseLink? link = DictBrowseLink.parse(href);
    final DictBrowseArticle? current = _article;
    switch (link) {
      case null:
        return const DictBrowseLinkUnresolved();
      case DictBrowseAnchorLink(:final String anchor):
        return DictBrowseLinkScroll(anchor);
      // 物書堂 MDX 每页开头的 ⌕：原本打开词典自带的检索网页，这里就是检索栏。（新导入的
      // 已经去掉这个按钮，存量词典还有。）
      case DictBrowseEntryLink(:final String key)
          when key == ':monokakido-search':
        _panel = DictBrowsePanel.search;
        _notify();
        return const DictBrowseLinkCandidates();
      case DictBrowseEntryLink(:final String key, :final String? anchor):
        if (current != null &&
            current.location.kind != DictBrowseArticleKind.about &&
            current.location.key == key) {
          return anchor == null
              ? const DictBrowseLinkOpened()
              : DictBrowseLinkScroll(anchor);
        }
        final String? dictionary = current?.dictionary;
        final List<DictBrowseDictionary> ready = readyDictionaries;
        final List<String> names = <String>[
          for (final DictBrowseDictionary d in ready) d.name,
        ];
        final bool inCurrent;
        final HeadwordSearchResult? result;
        try {
          inCurrent =
              dictionary != null &&
              (await engine.records(dictionary, key)).isNotEmpty;
          result = inCurrent || names.isEmpty
              ? null
              : await engine.search(
                  key,
                  dictionaries: names,
                  match: HeadwordMatch.exact,
                  rowsPerDictionary: 10,
                  hiddenKeyPrefixes: <String, List<String>>{
                    for (final String n in names) n: hiddenPrefixesOf(n),
                  },
                );
        } on Object catch (e, stack) {
          // 解析不了就退回现有行为（可见文字查词），不让链接点了没反应。
          if (!_disposed) _report('followLink', e, stack);
          return const DictBrowseLinkUnresolved();
        }
        if (_disposed) return const DictBrowseLinkUnresolved();
        if (inCurrent) {
          await openHeadword(dictionary, key, anchor: anchor);
          return const DictBrowseLinkOpened();
        }
        if (result == null) return const DictBrowseLinkUnresolved();
        final List<(String, HeadwordRow)> hits = <(String, HeadwordRow)>[
          for (final HeadwordGroup g in result.groups)
            for (final HeadwordRow r in g.rows) (g.dictionaryName, r),
        ];
        if (hits.isEmpty) return const DictBrowseLinkUnresolved();
        // 本词典里折叠后恰好一条（链接写的是读音、大小写或异体），就是它。
        final List<(String, HeadwordRow)> here = <(String, HeadwordRow)>[
          for (final (String, HeadwordRow) hit in hits)
            if (hit.$1 == dictionary) hit,
        ];
        final (String, HeadwordRow)? only = here.length == 1
            ? here.first
            : hits.length == 1
            ? hits.first
            : null;
        if (only != null) {
          await openHeadword(only.$1, only.$2.key, anchor: anchor);
          return const DictBrowseLinkOpened();
        }
        _panel = DictBrowsePanel.search;
        _query = key;
        _scope = HeadwordScope.headword;
        _setMatchInternal(HeadwordMatch.exact);
        _expandedRows.clear();
        _expandFailed.clear();
        _searchSerial++;
        _searchFailed = false;
        _groups = result.groups;
        _searching = false;
        _notify();
        return const DictBrowseLinkCandidates();
    }
  }

  // ── 生命周期 ────────────────────────────────────────────────────────

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _report(String where, Object error, StackTrace stack) =>
      ErrorLogService.instance.log('DictBrowseController.$where', error, stack);

  @override
  void dispose() {
    _disposed = true;
    engine.cancel(HeadwordSearchChannel.browse);
    super.dispose();
  }
}

/// 打开词条时后退栈怎么动（落定时才动，见 [DictBrowseController._open]）。
enum _History { push, back, none }

extension on DictBrowseLocation {
  DictBrowseLocation get copyWithoutAnchor => anchor == null
      ? this
      : DictBrowseLocation(dictionary: dictionary, key: key, kind: kind);
}
