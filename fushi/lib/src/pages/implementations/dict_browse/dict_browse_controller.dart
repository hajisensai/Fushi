import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_engine.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_entry_link.dart';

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

  /// 付録（`:` 开头的特殊键），上一页 / 下一页在付録列表里走。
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
    HeadwordMatch match = HeadwordMatch.prefix,
    this.defaultDictionary,
    this.onMatchChanged,
  }) : _match = match;

  final DictBrowseEngine engine;

  /// 当前词典组（D2：当前查词语言下可见的词典，按查词顺序），含不可翻阅的——
  /// 是否可翻阅由引擎状态决定。
  final List<DictBrowseDictionary> Function() groupOf;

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
  bool _groupLoaded = false;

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

  bool get groupLoaded => _groupLoaded;

  HeadwordIndexState stateOf(String dictionary) =>
      _states[dictionary] ?? HeadwordIndexState.unsupported;

  DictBrowseDictionary? dictionaryNamed(String name) {
    for (final DictBrowseDictionary d in _group) {
      if (d.name == name) return d;
    }
    return null;
  }

  String displayNameOf(String dictionary) =>
      dictionaryNamed(dictionary)?.displayName ?? dictionary;

  /// 重读词典组与各本状态（进入翻阅、词典增删 / 开关、索引补建完成后调）。
  Future<void> refreshGroup() async {
    final List<DictBrowseDictionary> group = groupOf();
    final Map<String, HeadwordIndexState> states = group.isEmpty
        ? const <String, HeadwordIndexState>{}
        : await engine.states(<String>[
            for (final DictBrowseDictionary d in group) d.name,
          ]);
    if (_disposed) return;
    final bool changed =
        !listEquals(group, _group) || !mapEquals(states, _states);
    _group = group;
    _states = states;
    _groupLoaded = true;
    if (_indexDictionary == null ||
        stateOf(_indexDictionary!) != HeadwordIndexState.ready) {
      final String? fallback = _preferredDictionary();
      if (fallback != _indexDictionary) {
        _indexDictionary = fallback;
        _resetIndex();
        if (fallback != null) unawaited(_loadIndex(fallback));
      }
    }
    if (changed && _query.isNotEmpty) unawaited(_runSearch());
    _notify();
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
  int _searchSerial = 0;

  /// 用户展开过的组（取了更多行）：词典名 → 这次要取的行数。
  final Map<String, int> _expandedRows = <String, int>{};

  String get query => _query;
  HeadwordMatch get match => _match;
  List<HeadwordGroup> get groups => _groups;
  bool get searching => _searching;

  /// 换检索词（边输边搜；同一通道新请求取代旧请求）。
  void setQuery(String query) {
    if (query == _query) return;
    _query = query;
    _expandedRows.clear();
    unawaited(_runSearch());
    _notify();
  }

  void setMatch(HeadwordMatch match) {
    if (match == _match) return;
    _match = match;
    onMatchChanged?.call(match);
    _expandedRows.clear();
    unawaited(_runSearch());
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
    final int serial = _searchSerial;
    final HeadwordSearchResult result = await engine.search(
      _query,
      dictionaries: <String>[dictionary],
      match: _match,
      rowsPerDictionary: rows,
      hiddenKeyPrefixes: <String, List<String>>{
        dictionary: hiddenPrefixesOf(dictionary),
      },
    );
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
    final List<DictBrowseDictionary> ready = readyDictionaries;
    if (query.trim().isEmpty || ready.isEmpty) {
      engine.cancel(HeadwordSearchChannel.browse);
      _groups = const <HeadwordGroup>[];
      _searching = false;
      _notify();
      return;
    }
    _searching = true;
    _notify();
    final List<String> names = <String>[
      for (final DictBrowseDictionary d in ready) d.name,
    ];
    final HeadwordSearchResult result = await engine.search(
      query,
      dictionaries: names,
      match: _match,
      rowsPerDictionary: rowsPerDictionary,
      hiddenKeyPrefixes: <String, List<String>>{
        for (final String n in names) n: hiddenPrefixesOf(n),
      },
      channel: HeadwordSearchChannel.browse,
    );
    if (_disposed || serial != _searchSerial || result.superseded) return;
    _groups = result.groups;
    _searching = false;
    _notify();
  }

  // ── 索引（当前词典的分段 / 付録 / 关于）────────────────────────────

  String? _indexDictionary;
  List<HeadwordSection> _sections = const <HeadwordSection>[];
  List<SpecialKeyGroup> _specialKeys = const <SpecialKeyGroup>[];
  String? _description;
  bool _indexLoading = false;
  HeadwordSection? _openSection;
  List<HeadwordRow> _sectionRows = const <HeadwordRow>[];
  bool _sectionExhausted = false;
  bool _sectionLoading = false;
  int _indexSerial = 0;

  String? get indexDictionary => _indexDictionary;
  List<HeadwordSection> get sections => _sections;
  List<SpecialKeyGroup> get specialKeys => _specialKeys;

  /// 「关于」：null = 存量词典没有（界面提示重新导入后可见）。
  String? get description => _description;
  bool get indexLoading => _indexLoading;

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
    _description = null;
    _openSection = null;
    _sectionRows = const <HeadwordRow>[];
    _sectionExhausted = false;
  }

  /// 隐藏前缀改了（设置里）：重取索引与检索。
  Future<void> reloadAfterHiddenPrefixesChanged() async {
    final String? dict = _indexDictionary;
    if (dict != null) {
      _resetIndex();
      await _loadIndex(dict);
    }
    await _runSearch();
  }

  Future<void> _loadIndex(String dictionary) async {
    final int serial = _indexSerial;
    _indexLoading = true;
    _notify();
    final List<String> hidden = hiddenPrefixesOf(dictionary);
    final List<HeadwordSection> sections = await engine.sections(
      dictionary,
      hiddenKeyPrefixes: hidden,
    );
    final List<SpecialKeyGroup> special = await engine.specialKeys(
      dictionary,
      hiddenKeyPrefixes: hidden,
    );
    final String? description = await engine.description(dictionary);
    if (_disposed || serial != _indexSerial) return;
    _sections = sections;
    _specialKeys = special;
    _description = description;
    _indexLoading = false;
    _notify();
  }

  /// 展开索引里的一个分段：从它的第一行起按窗口取。
  Future<void> openIndexSection(HeadwordSection section) async {
    final String? dictionary = _indexDictionary;
    if (dictionary == null) return;
    _openSection = section;
    _sectionRows = const <HeadwordRow>[];
    _sectionExhausted = false;
    _notify();
    await _loadSectionRows(dictionary, section.startRank, first: true);
  }

  void closeIndexSection() {
    if (_openSection == null) return;
    _openSection = null;
    _sectionRows = const <HeadwordRow>[];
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
    final int remaining = section.count - _sectionRows.length;
    final List<HeadwordRow> rows = remaining <= 0
        ? const <HeadwordRow>[]
        : await engine.window(
            dictionary,
            fromRank,
            before: 0,
            after: (remaining < windowPage ? remaining : windowPage) - 1,
            hiddenKeyPrefixes: hiddenPrefixesOf(dictionary),
          );
    _sectionLoading = false;
    if (_disposed ||
        serial != _indexSerial ||
        !identical(section, _openSection)) {
      return;
    }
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
  int _articleSerial = 0;
  final List<DictBrowseLocation> _backStack = <DictBrowseLocation>[];

  DictBrowseArticle? get article => _article;
  bool get articleLoading => _articleLoading;
  bool get canGoBack => _backStack.isNotEmpty;

  /// 当前词条里待滚到的锚点（`entry://X#id`）：阅读区渲染完取走（[takePendingAnchor]）。
  String? _pendingAnchor;

  String? takePendingAnchor() {
    final String? anchor = _pendingAnchor;
    _pendingAnchor = null;
    return anchor;
  }

  /// 打开 [dictionary] 里的键 [key]。[pushHistory]：当前位置压入后退栈（上一条 /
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
      kind: key.startsWith(':')
          ? DictBrowseArticleKind.special
          : DictBrowseArticleKind.headword,
      anchor: anchor,
    ),
    pushHistory: pushHistory,
  );

  /// 打开付録的一页。
  Future<void> openSpecial(String dictionary, SpecialKeyPage page) => _open(
    DictBrowseLocation(
      dictionary: dictionary,
      key: page.key,
      kind: DictBrowseArticleKind.special,
    ),
    pushHistory: true,
  );

  /// 打开「关于」。
  Future<void> openAbout(String dictionary) => _open(
    DictBrowseLocation(
      dictionary: dictionary,
      key: '',
      kind: DictBrowseArticleKind.about,
    ),
    pushHistory: true,
  );

  Future<void> goPrevious() async {
    final DictBrowseNeighbor? target = _article?.previous;
    if (target != null) await _open(target.location, pushHistory: false);
  }

  Future<void> goNext() async {
    final DictBrowseNeighbor? target = _article?.next;
    if (target != null) await _open(target.location, pushHistory: false);
  }

  Future<void> back() async {
    if (_backStack.isEmpty) return;
    await _open(_backStack.removeLast(), pushHistory: false);
  }

  /// 从查词结果的桥进来（「在 X 中翻阅」/「本词典还有」的候选）：检索框带上这个键并
  /// 打开它（spec §7.2）。
  Future<void> openFromLookup(String dictionary, String key) async {
    _panel = DictBrowsePanel.search;
    if (_query != key || _match != HeadwordMatch.prefix) {
      _query = key;
      _match = HeadwordMatch.prefix;
      _expandedRows.clear();
      unawaited(_runSearch());
    }
    await openHeadword(dictionary, key);
  }

  Future<void> _open(
    DictBrowseLocation location, {
    required bool pushHistory,
  }) async {
    final DictBrowseArticle? previous = _article;
    if (pushHistory &&
        previous != null &&
        previous.location.copyWithoutAnchor != location.copyWithoutAnchor) {
      _backStack.add(previous.location.copyWithoutAnchor);
    }
    final int serial = ++_articleSerial;
    _articleLoading = true;
    _notify();
    final String dictionary = location.dictionary;
    final List<String> records = switch (location.kind) {
      DictBrowseArticleKind.about => <String>[
        if (await engine.description(dictionary) case final String html) html,
      ],
      _ => await engine.records(dictionary, location.key),
    };
    final List<String> hidden = hiddenPrefixesOf(dictionary);
    final int? rank = location.kind == DictBrowseArticleKind.headword
        ? await engine.locate(
            dictionary,
            location.key,
            hiddenKeyPrefixes: hidden,
          )
        : null;
    if (_disposed || serial != _articleSerial) return;
    final DictBrowseArticle article = DictBrowseArticle(
      location: location,
      title: _titleOf(location),
      records: records,
      rank: rank,
      serial: serial,
    );
    _pendingAnchor = location.anchor;
    _article = article;
    _articleLoading = false;
    _notify();
    final (DictBrowseNeighbor?, DictBrowseNeighbor?, String?) neighbors =
        await _neighborsOf(article, hidden);
    if (_disposed || serial != _articleSerial) return;
    _article = article.withNeighbors(
      neighbors.$1,
      neighbors.$2,
      title: neighbors.$3,
    );
    _notify();
  }

  String _titleOf(DictBrowseLocation location) => switch (location.kind) {
    DictBrowseArticleKind.about => '',
    DictBrowseArticleKind.special => _specialTitle(location.key),
    DictBrowseArticleKind.headword => location.key,
  };

  /// 付録页的标题：组名（D3：原样用键名），多页时带「（n）」。
  String _specialTitle(String key) {
    for (final SpecialKeyGroup g in _specialKeys) {
      for (final SpecialKeyPage p in g.pages) {
        if (p.key == key) return specialPageLabel(g, p);
      }
    }
    return key.startsWith(':') ? key.substring(1) : key;
  }

  /// 付録页按钮上的字：组名，多页时第 n 页带「（n）」。
  static String specialPageLabel(SpecialKeyGroup group, SpecialKeyPage page) =>
      group.pages.length > 1 && page.page > 0
      ? '${group.name}（${page.page}）'
      : group.name;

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
        List<SpecialKeyGroup> groups = _specialKeys;
        if (_indexDictionary != dictionary || groups.isEmpty) {
          groups = await engine.specialKeys(
            dictionary,
            hiddenKeyPrefixes: hidden,
          );
        }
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
                label: row.key,
              );
        return (neighbor(before), neighbor(after), center?.key);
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
      case DictBrowseEntryLink(:final String key, :final String? anchor):
        if (current != null &&
            current.location.kind != DictBrowseArticleKind.about &&
            current.location.key == key) {
          return anchor == null
              ? const DictBrowseLinkOpened()
              : DictBrowseLinkScroll(anchor);
        }
        final String? dictionary = current?.dictionary;
        if (dictionary != null &&
            (await engine.records(dictionary, key)).isNotEmpty) {
          if (_disposed) return const DictBrowseLinkUnresolved();
          await openHeadword(dictionary, key, anchor: anchor);
          return const DictBrowseLinkOpened();
        }
        final List<DictBrowseDictionary> ready = readyDictionaries;
        if (ready.isEmpty) return const DictBrowseLinkUnresolved();
        final List<String> names = <String>[
          for (final DictBrowseDictionary d in ready) d.name,
        ];
        final HeadwordSearchResult result = await engine.search(
          key,
          dictionaries: names,
          match: HeadwordMatch.exact,
          rowsPerDictionary: 10,
          hiddenKeyPrefixes: <String, List<String>>{
            for (final String n in names) n: hiddenPrefixesOf(n),
          },
        );
        if (_disposed) return const DictBrowseLinkUnresolved();
        final List<(String, HeadwordRow)> hits = <(String, HeadwordRow)>[
          for (final HeadwordGroup g in result.groups)
            for (final HeadwordRow r in g.rows) (g.dictionaryName, r),
        ];
        if (hits.isEmpty) return const DictBrowseLinkUnresolved();
        if (hits.length == 1) {
          await openHeadword(hits.first.$1, hits.first.$2.key, anchor: anchor);
          return const DictBrowseLinkOpened();
        }
        _panel = DictBrowsePanel.search;
        _query = key;
        _match = HeadwordMatch.exact;
        _expandedRows.clear();
        _searchSerial++;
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

  @override
  void dispose() {
    _disposed = true;
    engine.cancel(HeadwordSearchChannel.browse);
    super.dispose();
  }
}

extension on DictBrowseLocation {
  DictBrowseLocation get copyWithoutAnchor => anchor == null
      ? this
      : DictBrowseLocation(dictionary: dictionary, key: key, kind: kind);
}
