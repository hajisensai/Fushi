/// 导入 / 导出共用：媒体引用扫描与改写、fushi-ext 格式常量、导入牌组的确定性 ID。
library;

import 'package:fushi_srs/fushi_srs.dart';

/// fushi-ext 的 format 字段值与版本号（导入只认 [srsFushiExtVersion] 及以下）。
const String srsFushiExtFormat = 'fushi-ext';
const int srsFushiExtVersion = 1;

/// fushi-ext 里每个牌组随附的设置键（按 Fushi 原值写出 / 恢复）。
Iterable<String> get srsFushiExtDeckKeys => _extDeckValueTypes.keys;

/// 导入时 fushi-ext 里牌组设置 [key] 的 [value] 类型对不对。包是外来数据：类型不对的值写进日志就会随同步
/// 扩散、删了牌组也收不回，所以在这里就丢掉（BUG-6458）。只看类型，不认识的取值（更新的版本写的）照旧保留；
/// null = 没写过。
bool srsFushiExtDeckValueValid(String key, Object? value) =>
    value == null || (_extDeckValueTypes[key]?.call(value) ?? false);

/// 每个键收什么类型。与 [srsFushiExtDeckKeys] 是同一张表：登记一个键就得写明它的类型。
const Map<String, bool Function(Object value)>
_extDeckValueTypes = <String, bool Function(Object value)>{
  SrsFieldKeys.deckParamsMode: _isString,
  SrsFieldKeys.deckAlgorithm: _isAlgorithm,
  SrsFieldKeys.deckFsrs6Params: _isParamSet,
  SrsFieldKeys.deckFsrs7Params: _isParamSet,
  SrsFieldKeys.deckRetention: _isNum,
  SrsFieldKeys.deckAutoOptimize: _isBool,
  SrsFieldKeys.deckSteps: _isMapOfNumLists,
  SrsFieldKeys.deckLimits: _isMapOfInts,
  SrsFieldKeys.deckLimitUnit: _isString,
  SrsFieldKeys.deckAdditionalReviewLimits: _isMapOfInts,
  SrsFieldKeys.deckMinimumReviewUnit: _isString,
  SrsFieldKeys.deckMaxInterval: _isInt,
  SrsFieldKeys.deckAutoplay: _isBool,
  SrsFieldKeys.deckReplayQuestion: _isBool,
  SrsFieldKeys.deckTtsFill: _isStringList,
  // 这两项的读取方逐项回落 / 夹取（`SrsRwkvQueueSettings.fromValue` / `SrsNewCardPlan.fromValue`）。
  SrsFieldKeys.deckRwkvQueue: _isMap,
  SrsFieldKeys.deckNewPlan: _isMap,
  SrsFieldKeys.deckNewOrder: _isString,
  SrsFieldKeys.deckReviewOrder: _isString,
  SrsFieldKeys.deckNewMix: _isString,
};

bool _isString(Object v) => v is String;
bool _isBool(Object v) => v is bool;
bool _isInt(Object v) => v is int;
bool _isNum(Object v) => v is num;
bool _isMap(Object v) => v is Map;
bool _isNumList(Object? v) => v is List && v.every((Object? x) => x is num);
bool _isStringList(Object v) =>
    v is List && v.every((Object? x) => x is String);
bool _isMapOfInts(Object v) =>
    v is Map && v.values.every((Object? x) => x == null || x is int);
bool _isMapOfNumLists(Object v) =>
    v is Map && v.values.every((Object? x) => x == null || _isNumList(x));
bool _isParamSet(Object v) => v is Map && _isNumList(v['params']);
bool _isAlgorithm(Object v) =>
    v is Map && v['alg'] is String? && v['auto'] is bool?;

/// 不进 fushi-ext 的牌组键 → 不带的理由。[SrsFieldKeys] 里每个牌组键必须在 [srsFushiExtDeckKeys] 或这里登记
/// 一处，两处都没有就是漏了（`fushi/test/srs/srs_apkg_deck_keys_guard_test.dart`）。
const Map<String, String> srsFushiExtOmittedDeckKeys = <String, String>{
  SrsFieldKeys.deckParent: '由牌组全名表达，导入按全名建父子关系',
  SrsFieldKeys.deckCollapsed: '写在 Anki 牌组自己的 collapsed 里，导入从那里读',
  SrsFieldKeys.deckPosition: '相对导出方全部同级牌组的手动排序位，换一份库没有意义；导入后按名字排',
  SrsFieldKeys.deckOptimizeBaseline: '上次优化时导出方库里的时刻与日志数，不是设置；换一份库按自己的日志重新起算',
  SrsFieldKeys.deckExtendLimits: '只对写下那一天生效的临时追加，过后无效',
};

// Anki 预设的出卡顺序（ankitects/anki proto/anki/deck_config.proto：`new_mix` = 30 是 ReviewMix
// MIX_WITH_REVIEWS 0 / AFTER_REVIEWS 1 / BEFORE_REVIEWS 2；`review_order` = 33 是 ReviewCardOrder
// DAY 0 / DAY_THEN_DECK 1 / DECK_THEN_DAY 2 / INTERVALS_ASCENDING 3 / INTERVALS_DESCENDING 4 /
// EASE_ASCENDING 5 / EASE_DESCENDING 6 / RETRIEVABILITY_ASCENDING 7 / RANDOM 8 / ADDED 9 /
// REVERSE_ADDED 10 / RETRIEVABILITY_DESCENDING 11 / RELATIVE_OVERDUENESS 12）。开着 FSRS 时 Anki 把
// EASE_ASCENDING 当「难度从高到低」（rslib storage/card/mod.rs），所以 Fushi 的难度顺序对 5。

/// Anki 预设 `rev.perDay` 的上限（Anki 牌组选项输入框的最大值）。
const int srsAnkiMaxReviewsPerDay = 9999;

/// 导出：Fushi 每日复习上限 → Anki 预设 `rev.perDay`。Anki 的复习上限按复习队列的作答逐次计（rslib
/// `scheduler/answering/mod.rs` `update_deck_stats_from_answer`：原队列是 Review / DayLearn 的每次作答 +1，不按卡去重），
/// 与 Fushi 的 [SrsLimitUnit.reviews] 同义、与 [SrsLimitUnit.cards] 实际几乎相同（复习卡一天通常只按复习作答一次），
/// 次数和张数并存时取较紧的一条。分钟不能折算为次数，仅设分钟时才写成不限。
/// 纯 Anki 回导按次数计；主上限、附加上限和最低复习量单位均由 fushi-ext 无损往返。
int srsAnkiReviewsPerDayOf(SrsDeckView? deck) {
  if (deck == null) return 200;
  final Map<SrsLimitUnit, int> limits = deck.reviewLimits;
  final int? reviews = limits[SrsLimitUnit.reviews];
  final int? cards = limits[SrsLimitUnit.cards];
  if (reviews == null) return cards ?? srsAnkiMaxReviewsPerDay;
  return cards != null && cards < reviews ? cards : reviews;
}

/// 导出：Fushi 新卡与复习 → Anki `newMix`。
int srsAnkiNewMixOf(SrsNewCardMix mix) => switch (mix) {
  SrsNewCardMix.mixed => 0,
  SrsNewCardMix.afterReviews => 1,
  SrsNewCardMix.beforeReviews => 2,
};

/// 导入：Anki `newMix` → Fushi；不认识的值 = null（不写，走缺省）。
SrsNewCardMix? srsNewCardMixOfAnki(int? v) => switch (v) {
  0 => SrsNewCardMix.mixed,
  1 => SrsNewCardMix.afterReviews,
  2 => SrsNewCardMix.beforeReviews,
  _ => null,
};

/// 导出：Fushi 复习顺序 → Anki `reviewOrder`。
int srsAnkiReviewOrderOf(SrsReviewCardOrder order) => switch (order) {
  SrsReviewCardOrder.retrievability => 7,
  SrsReviewCardOrder.dueDate => 0,
  SrsReviewCardOrder.difficulty => 5,
  SrsReviewCardOrder.intervalAscending => 3,
  SrsReviewCardOrder.random => 8,
};

/// 导入：Anki `reviewOrder` → Fushi。按牌组 / 添加先后 / 间隔倒序 / 难度从低到高 / R 倒序 / 相对逾期这些 Fushi
/// 没有的顺序（4、6、9、10、11、12）与 7 一样落缺省（可提取度从低到高）= null（不写）。
SrsReviewCardOrder? srsReviewCardOrderOfAnki(int? v) => switch (v) {
  0 || 1 || 2 => SrsReviewCardOrder.dueDate,
  3 => SrsReviewCardOrder.intervalAscending,
  5 => SrsReviewCardOrder.difficulty,
  8 => SrsReviewCardOrder.random,
  _ => null,
};

/// 从 Anki 导入时按全名新建的牌组 ID：与 Fushi 里新建牌组同一条规则（向内核要，[SrsKernelIds.deck]），
/// 多台设备各自导入同一个包、或一端导入一端手建同名牌组，合并后都是同一个牌组。
String srsImportedDeckId(String profileUid, String fullName) =>
    SrsKernelIds(profileUid).deck(fullName);

// Anki rslib text.rs 的 HTML 媒体引用：img/audio/video/object/source/iframe 的 src / data。
final RegExp _htmlMediaRef = RegExp(
  r'''<\b(?:img|audio|video|object|source|iframe)\b[^>]+\b(?:src|data)\b=(?:"([^"]+?)"|'([^']+?)'|([^ >]+?))(?=\s|>)''',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _soundRef = RegExp(r'\[sound:([^\]]+)\]');

/// 模板 / CSS 里引用静态文件的写法（url("_x.woff")、src="_x.js" 等）：下划线开头的名字，与按内容寻址的本机名
/// （`<sha1>.<ext>`：导入把模板 / CSS 里的原名改写成了它，BUG-5958；只认后面紧跟引号 / 右括号 / 空白或结尾的）。
/// 内核 card_cache.rs `media_refs_with_static` 与它逐条一致。
final RegExp _staticRef = RegExp(
  r'''["'(]\s*(_[^"')\s]+|[0-9a-f]{40}(?:\.[a-z0-9]{1,10})?(?=["')\s]|$))''',
);

/// 与 [_staticRef] 同一种位置（引号 / 左括号后面）的任意记号，不限下划线开头：`url(font.woff2)`、
/// `<link href="x.css">`、脚本里的 `"x.png"`。单看形状认不出是不是文件名（类名、普通字符串也长这样），
/// 只配合「已知的文件名」用（[srsStaticMediaTokensIn] 的过滤、[srsRewriteMediaRefs] 的改名表）。
final RegExp _staticToken = RegExp(r'''["'(]\s*([^"')\s]+)''');

/// [_htmlMediaRef] 有没有可能命中：它要求 `src=` 或 `data=`（不分大小写），即某个「=」前面是 c 或 a。释义字段里全是
/// `<span class=…>` 之类的标签，正则在每个「<」上都要试一遍、回溯到标签末尾，成千上万条笔记时占扫描的大头。
bool _mayHaveMediaAttr(String html) {
  for (int i = html.indexOf('='); i >= 0; i = html.indexOf('=', i + 1)) {
    if (i == 0) continue;
    final int before = html.codeUnitAt(i - 1) | 0x20;
    if (before == 0x63 || before == 0x61) return true;
  }
  return false;
}

/// [html] 里标签属性的媒体引用（[_htmlMediaRef]）。
Iterable<RegExpMatch> _htmlMediaRefs(String html) => _mayHaveMediaAttr(html)
    ? _htmlMediaRef.allMatches(html)
    : const <RegExpMatch>[];

/// 把 [html] 里标签属性的媒体引用逐个换掉。
String _replaceHtmlMediaRefs(String html, String Function(Match m) replace) =>
    _mayHaveMediaAttr(html)
    ? html.replaceAllMapped(_htmlMediaRef, replace)
    : html;

bool _isRemote(String name) => name.contains('://') || name.startsWith('data:');

String _unescape(String s) {
  String out = s
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
  try {
    out = Uri.decodeFull(out);
  } on ArgumentError {
    // 不是合法百分号编码：按原样。
  }
  return out;
}

/// 一段 HTML（字段值 / 模板）引用的本地媒体文件名（已反转义）。
Set<String> srsMediaRefsIn(String html, {bool includeStatic = false}) {
  // 快速判断：标签引用必含「<」、音频引用必含「[sound:」（纯文本字段占多数，迁移时要
  // 扫几十万个字段）。
  if (!includeStatic && !html.contains('<') && !html.contains('[sound:')) {
    return <String>{};
  }
  final Set<String> out = <String>{};
  for (final RegExpMatch m in _htmlMediaRefs(html)) {
    final String raw = m.group(1) ?? m.group(2) ?? m.group(3) ?? '';
    if (raw.isEmpty || _isRemote(raw)) continue;
    out.add(_unescape(raw));
  }
  for (final RegExpMatch m in _soundRef.allMatches(html)) {
    final String raw = m.group(1)!;
    if (!_isRemote(raw)) out.add(_unescape(raw));
  }
  if (includeStatic) {
    for (final RegExpMatch m in _staticRef.allMatches(html)) {
      out.add(_unescape(m.group(1)!));
    }
  }
  return out;
}

/// [text]（模板 / CSS）里引号、左括号后面的记号（[_staticToken]，已反转义）中 [isMedia] 认的那些：模板 / CSS
/// 静态引用的文件不一定以下划线开头（`url(font.woff2)`），导入按包里有没有这个文件、导出按本机有没有认。
Set<String> srsStaticMediaTokensIn(
  String text,
  bool Function(String name) isMedia,
) => <String>{
  for (final RegExpMatch m in _staticToken.allMatches(text))
    if (_unescape(m.group(1)!) case final String name when isMedia(name)) name,
};

/// [html] 的媒体引用「骨架」：每处本地媒体引用（字段写法，同 [srsMediaRefsIn] 不含静态文件）的名字原文换成
/// `\u0000`，[refs] 按替换顺序列出这些引用反转义后的名字（与 [srsRewriteMediaRefs] 同一遍历顺序：先标签属性，
/// 再 `[sound:]`）。两段 HTML 骨架相同 = 除了引用的文件名之外一字不差，`refs` 按下标一一对应。
({String skeleton, List<String> refs}) srsMediaRefSkeleton(String html) {
  final List<String> refs = <String>[];
  if (!html.contains('<') && !html.contains('[sound:')) {
    return (skeleton: html, refs: refs);
  }
  String mark(RegExpMatch m, int group) {
    final String whole = m.group(0)!;
    final String? raw = m.group(group);
    if (raw == null || raw.isEmpty || _isRemote(raw)) return whole;
    refs.add(_unescape(raw));
    final int at = whole.lastIndexOf(raw);
    return '${whole.substring(0, at)}\u0000'
        '${whole.substring(at + raw.length)}';
  }

  String out = _replaceHtmlMediaRefs(html, (Match mm) {
    final RegExpMatch m = mm as RegExpMatch;
    final int g = m.group(1) != null ? 1 : (m.group(2) != null ? 2 : 3);
    return mark(m, g);
  });
  out = out.replaceAllMapped(_soundRef, (Match m) => mark(m as RegExpMatch, 1));
  return (skeleton: out, refs: refs);
}

/// 把 [html] 里的媒体引用按 [renames]（原名 → 新名）改写；没改名的原样保留。
///
/// [anyStatic] = true（模板 / CSS）：引号 / 左括号后面的记号不限下划线开头（[_staticToken]），名字在 [renames]
/// 里就改——与 [srsStaticMediaTokensIn] 认的是同一批位置。字段值用缺省的 false（只改下划线开头的静态写法）。
String srsRewriteMediaRefs(
  String html,
  Map<String, String> renames, {
  bool anyStatic = false,
}) {
  if (renames.isEmpty) return html;
  String rewriteGroup(RegExpMatch m, int group) {
    final String whole = m.group(0)!;
    final String? raw = m.group(group);
    if (raw == null) return whole;
    final String? to = renames[_unescape(raw)];
    if (to == null || to == raw) return whole;
    final int at = whole.lastIndexOf(raw);
    return whole.substring(0, at) + to + whole.substring(at + raw.length);
  }

  String out = _replaceHtmlMediaRefs(html, (Match mm) {
    final RegExpMatch m = mm as RegExpMatch;
    final int g = m.group(1) != null ? 1 : (m.group(2) != null ? 2 : 3);
    return rewriteGroup(m, g);
  });
  out = out.replaceAllMapped(
    _soundRef,
    (Match m) => rewriteGroup(m as RegExpMatch, 1),
  );
  out = out.replaceAllMapped(
    anyStatic ? _staticToken : _staticRef,
    (Match m) => rewriteGroup(m as RegExpMatch, 1),
  );
  return out;
}
