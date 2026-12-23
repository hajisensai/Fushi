/// 词典「翻阅」的引擎面模型（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §5.2）。
///
/// 全部是不可变的纯数据，可跨 isolate 发送；键表本身留在原生侧（`headwords.index`），
/// Dart 不持镜像，按窗口 / 检索向引擎取。
library;

/// 键表检索的匹配方式（原生 `HeadwordMatch`）。查询词里带 `*` 时，哪种方式都按 [pattern] 走。
enum HeadwordMatch {
  prefix(0),
  exact(1),
  suffix(2),
  contains(3),

  /// `*` = 任意多个字，`?` = 一个字（全角同义），从头到尾匹配。
  pattern(4);

  const HeadwordMatch(this.code);

  /// 原生枚举值。
  final int code;
}

/// 检索的范围（原生 `scope_kind`）：词头，或词典自带检索索引里的一栏。一本词典有哪几栏
/// 见 [HeadwordTraits.scopes]。
enum HeadwordScope {
  headword(0),
  idiom(1),
  example(2),
  kanji(3),
  collocation(4),
  meaning(5),
  category(6),
  fulltext(7),
  compound(8);

  const HeadwordScope(this.code);

  /// 原生枚举值，也是 traits 位掩码里的位号。
  final int code;
}

/// 一本词典随包声明的翻阅特征（原生 `fushidicts_headword_traits`）。
class HeadwordTraits {
  const HeadwordTraits({
    this.scopes = const <HeadwordScope>{HeadwordScope.headword},
    this.vertical = false,
  });

  /// [mask]：第 n 位 = 有编号 n 的分栏，最高位 = 声明竖排。
  factory HeadwordTraits.fromMask(int mask) => HeadwordTraits(
    scopes: <HeadwordScope>{
      for (final HeadwordScope s in HeadwordScope.values)
        if (s == HeadwordScope.headword || (mask & (1 << s.code)) != 0) s,
    },
    vertical: (mask & 0x80000000) != 0,
  );

  static const HeadwordTraits none = HeadwordTraits();

  /// 能检索的范围，总含 [HeadwordScope.headword]。
  final Set<HeadwordScope> scopes;

  /// 词典声明正文是竖排的。
  final bool vertical;

  @override
  bool operator ==(Object other) =>
      other is HeadwordTraits &&
      other.vertical == vertical &&
      other.scopes.length == scopes.length &&
      other.scopes.containsAll(scopes);

  @override
  int get hashCode => Object.hash(vertical, Object.hashAllUnordered(scopes));
}

/// 一本词典能不能翻阅（原生 `HeadwordIndexState`）。
enum HeadwordIndexState {
  /// 有合法的 `headwords.index`。
  ready(0),

  /// 是已装载的释义词典，但索引还没建好（维护服务在后台补建，建好后下一次调用即可用，
  /// 不必重载引擎）。翻阅里显示「正在建立索引」。
  missing(1),

  /// 不能翻阅：引擎里没有这本释义词典（未装载 / 不是释义词典），或它没有词条记录。
  unsupported(2);

  const HeadwordIndexState(this.code);

  final int code;

  static HeadwordIndexState fromCode(int code) => switch (code) {
    0 => ready,
    1 => missing,
    _ => unsupported,
  };
}

/// 键表里的一行。[rank] 是它在本词典有序键表里的位置（`headwordWindow` 的坐标）；
/// 索引重建后会变，不要持久化（书签 / 历史存词典名 + [key]，打开时 `headwordLocate`）。
class HeadwordRow {
  const HeadwordRow({
    required this.key,
    this.reading,
    required this.rank,
    required this.canonicalRank,
    required this.recordCount,
    required this.isAlias,
    required this.foldFallback,
    required this.viaAlias,
    this.text,
    this.anchor,
    this.title,
  });

  /// 原始键（带读音的词典 = 表记）。取内容用 `headwordRecords(词典, key, reading: reading)`。
  final String key;

  /// 带读音的词典（Yomitan）里与 [key] 不同的读音，否则 null。同一表记的几个读音是几行。
  final String? reading;
  final int rank;

  /// 别名行指向的规范行；null = 本行不是别名。
  final int? canonicalRank;

  /// 这个键的记录数（同名多记录时 > 1，阅读区依次全部展示）。
  final int recordCount;
  final bool isAlias;

  /// 键全是标点、折叠退回了未删标点的形态。
  final bool foldFallback;

  /// 检索结果经别名命中时，命中的那个别名键（「← 聞く」）；否则 null。
  final String? viaAlias;

  /// 词头以外的分栏里，命中的那条短语 / 例句 / 分类名；词头检索为 null。
  final String? text;

  /// [text] 在词条正文里的锚点 id；null = 从词条开头看。
  final String? anchor;

  /// 词典自己给的显示词头；null = 就是 [key]。[key] 带着区分用的编号时才不同（`go (22688)`）。
  final String? title;

  /// 列表里显示的字。键表按读音排，所以读音在前：`なま【生】`，与 MDX 辞书的键同形。
  String get label => title ?? headwordLabel(key, reading);

  @override
  String toString() =>
      'HeadwordRow($key#$rank${viaAlias == null ? '' : ' <- $viaAlias'})';
}

/// 表记 + 读音的显示形（见 [HeadwordRow.label]）。
String headwordLabel(String key, String? reading) =>
    reading == null || reading.isEmpty || reading == key
    ? key
    : '$reading【$key】';

/// 检索结果里一本词典的那一组。
class HeadwordGroup {
  const HeadwordGroup({
    required this.dictionaryName,
    required this.total,
    required this.totalCapped,
    required this.rows,
  });

  /// 词典真名（`Dictionary.name`）。
  final String dictionaryName;

  /// 别名合并后的条目数（最多数到 1000）。
  final int total;

  /// 区间超过 1000 行：显示「1000+」。
  final bool totalCapped;
  final List<HeadwordRow> rows;
}

/// 一次检索的结果。
class HeadwordSearchResult {
  const HeadwordSearchResult({required this.groups, required this.superseded});

  static const HeadwordSearchResult empty = HeadwordSearchResult(
    groups: <HeadwordGroup>[],
    superseded: false,
  );

  /// 按调用方给的词典顺序；没有命中 / 不可翻阅（索引未就绪）的词典不出组——要提示
  /// 「正在建立索引」另调 `headwordStates`。
  final List<HeadwordGroup> groups;

  /// 同一通道上发了更新的检索（或显式 `headwordCancel`），这次提前结束：[groups] 只是
  /// 已得的部分，调用方应丢弃。
  final bool superseded;
}

/// 首字分段的一桶（原生 `HeadwordSection`）。
class HeadwordSection {
  const HeadwordSection({
    required this.bucket,
    required this.startRank,
    required this.count,
  });

  /// 五十音行首字（あ か さ…）、`a`–`z`、`0-9`，或文字桶名（`han` / `katakana` /
  /// `hangul` / `latin` / `greek` / `cyrillic` …、`symbol`）。
  final String bucket;

  /// 桶内第一个可见行的 rank。
  final int startRank;

  /// 桶内可见行数（不含别名、不含隐藏的键）。
  final int count;
}

/// 付録的一页（哪些键算付録由原生判，见 `hash/appendix_keys.hpp`）。
class SpecialKeyPage {
  const SpecialKeyPage({
    required this.key,
    required this.page,
    required this.pageCount,
    required this.recordCount,
  });

  /// 原始键，取内容用 `headwordRecords`。
  final String key;

  /// 键尾 ` (n/m)` 的 n / m；没有该后缀时都是 0。
  final int page;
  final int pageCount;
  final int recordCount;
}

/// 付録的一组（键去掉开头 `:` 与末尾 ` (n/m)` 相同的那些）。
class SpecialKeyGroup {
  const SpecialKeyGroup({
    required this.name,
    required this.pages,
    this.isContents = false,
  });

  /// 组名，原样（`appendix-kigo-01` 这类 slug 不猜标题，spec 待决 D3）。
  final String name;

  /// 按页号升序。翻阅某组时上一页 / 下一页在这里走。
  final List<SpecialKeyPage> pages;

  /// 列着其余付録的目录页（「付録（目次）」）；引擎把它排在最前。
  final bool isContents;
}

/// 已知的检索取消通道（`FushiDicts.headwordSearch` 的 `channel`）。同一通道上新检索作废
/// 旧检索；通道是进程全局的，不同调用方（翻阅检索框、查词卡片的「还有 N 个候选」）各用
/// 各的，互不取代。
abstract final class HeadwordSearchChannel {
  /// 翻阅页的检索框（边输边搜）。
  static const int browse = 0;

  /// 查词结果卡片底部「本词典还有 N 个候选」。
  static const int lookupBridge = 1;
}

/// 单本 `headwords.index` 补建的结果（原生 `ensure_headword_index` 的返回值）。
enum HeadwordIndexOutcome {
  /// -1：读不了 / 写不了；下次再试。
  failed(-1),

  /// 0：已有合法索引。
  upToDate(0),

  /// 1：这次建好了（同一引擎下一次调用即可用）。
  built(1),

  /// 2：没有词条记录（频率 / 音高 / 汉字词典），不建。
  unsupported(2);

  const HeadwordIndexOutcome(this.code);

  final int code;

  static HeadwordIndexOutcome fromCode(int code) {
    for (final HeadwordIndexOutcome o in values) {
      if (o.code == code) return o;
    }
    return failed;
  }
}

/// `FushiDicts.ensureHeadwordIndexes` 的结果。
class HeadwordIndexReport {
  const HeadwordIndexReport({required this.results, required this.deferred});

  /// 目录 → 结果（开始前目录已不存在而跳过的不在里面）。
  final Map<String, HeadwordIndexOutcome> results;

  /// 因进入「映射保持释放」作用域（删 / 覆盖词典）而本轮没做的目录。
  final List<String> deferred;

  List<String> _where(HeadwordIndexOutcome outcome) => <String>[
    for (final MapEntry<String, HeadwordIndexOutcome> e in results.entries)
      if (e.value == outcome) e.key,
  ];

  List<String> get built => _where(HeadwordIndexOutcome.built);
  List<String> get failed => _where(HeadwordIndexOutcome.failed);
}
