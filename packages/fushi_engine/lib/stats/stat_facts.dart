import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:fushi_engine/srs/srs_reads.dart';
import 'package:fushi_engine/stats/stat_derive.dart';
import 'package:fushi_engine/stats/study_goal_language.dart'
    show StudyGoalLanguageScope;
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsColumns, SrsCore, SrsIntColumn;
import 'package:fushi_core/fushi_core.dart';
// 引擎只准 import 纯 Dart 子 barrel（全 barrel 会导出 just_audio 等插件，
// 把 Flutter 拖进无头服务端的 AOT 编译）。
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:meta/meta.dart';

/// 一条学习统计事实的统一形状（v92 统计域重构）。
///
/// 读取侧只认这一种行：`study_segments`（v92 起唯一写入面）与四张 legacy 投影表
/// （`reading_statistics` / `video_watch_statistics` / `reading_hourly_logs` /
/// `video_hourly_logs`，v92 前的历史数据、冻结不再写）都映射到它。页面 / 首页 /
/// 活动流不再各自读表、各自累加。
///
/// 身份：[mediaKey] = 书 bookKey / 视频 bookUid / 游戏 galgames.id；legacy 行里
/// 没有身份的（视频 v39 前 NULL-uid 行、阅读行按 title 反查库表失败）为 ''，
/// 读取端按 [title] 回退分组（沿用 v76 的 [groupStatRowsByIdentity] 契约）。
class StatFact {
  const StatFact({
    required this.mediaKind,
    required this.mediaKey,
    required this.title,
    required this.format,
    required this.dateKey,
    required this.hour,
    required this.ms,
    required this.chars,
    required this.pages,
    required this.lastActiveMs,
  });

  /// 'book' | 'video' | 'game'（[ActivityMediaKind.dbValue]），或 [kStatMediaReview]
  /// （SRS 复习时长，只在 `loadStatFacts(reviewsFrom: …)` 时出现，读时合并）。
  final String mediaKind;

  /// 稳定媒体身份；'' = legacy 无身份行。
  final String mediaKey;

  /// 展示快照 / 无身份行的回退分组键。
  final String title;

  /// 'epub' | 'pdf' | 'manga' | ''（非书面或 legacy 未区分）。
  final String format;

  final String dateKey;

  /// 本地小时；日面事实（legacy 日行）为 -1。
  final int hour;

  final int ms;
  final int chars;
  final int pages;

  /// 该事实最后活跃时刻（epoch 毫秒；legacy 日行取 lastModified，段取 endAt），
  /// 「最近阅读 / 观看」排序用。
  final int lastActiveMs;

  bool get isBook => mediaKind == kActivityMediaBook;
  bool get isVideo => mediaKind == kActivityMediaVideo;
  bool get isGame => mediaKind == kActivityMediaGame;
  bool get isReview => mediaKind == kStatMediaReview;
  bool get isManga => format == BookFormat.manga.dbValue;

  /// 分组键：有身份用身份，否则 title（legacy 回退）。
  String get identityKey => mediaKey.isNotEmpty ? mediaKey : title;
}

/// 复习（SRS）时长事实的 [StatFact.mediaKind]。**不是** [ActivityMediaKind]：复习不写
/// `study_segments`、不进活动流 / 会话流 / 同步 wire，只在统计中心总览读时合并进来
/// （[loadStatFacts] 的 `reviewsFrom`）。
const String kStatMediaReview = 'review';

/// 复习事实的 [StatFact.mediaKey]：一个 Profile 的复习是一个整体（不按牌组拆）。
const String kStatReviewMediaKey = 'srs';

/// [loadStatFacts] 的复习来源：哪份 srs.db（[srs]）+ 按哪份配置的统计日界分桶
/// （[dayResetHour]，取自所读那份配置的 [StatCalendar]）。两者成对传入，复习不会
/// 按别的配置的日界落到「今天」（拍板 design-widget-profile-stat-window）。
final class StatReviewSource {
  StatReviewSource({required this.srs, required StatCalendar calendar})
    : dayResetHour = calendar.dayResetHour;

  final SrsCore srs;
  final int dayResetHour;
}

/// 「查词 / 制卡 / 收藏词 / 收藏句」四类计数事实（学习事实面之外的**计数面**）。
///
/// 与 [StatFact] 严格分列：这四类行没有时长 / 字数 / 页数，粒度是
/// (dateKey, sourceType)（+ per-book 计数自带的 title / bookKey），混进日面就会
/// 被所有按 ms / chars 求和的消费方当成零行，还会污染排行与热力图。它们只按
/// dateKey 分桶（`bucketActivityByDateKey`）。
///
/// 三个消费方——统计中心总览 tab、阅读 tab、视频 tab——**共用同一次加载**：总览
/// 是跨域视图，数字必须恰好等于两个域 tab 之和，各页各查一遍就会在口径漂移时
/// 静默对不上（此前总览干脆没有这四个数字，域 tab 各查各的）。
class StatCounterFacts {
  const StatCounterFacts({
    this.mining = const <MiningStatisticRow>[],
    this.lookupCounters = const <LookupMiningCounterRow>[],
    this.favoriteWords = const <FavoriteWordRow>[],
    this.favoriteSentences = const <FavoriteSentenceStatRow>[],
  });

  static const StatCounterFacts empty = StatCounterFacts();

  /// 制卡的按日全局计数（`mining_statistics`，已按 (sourceType, dateKey) 聚合）。
  final List<MiningStatisticRow> mining;

  /// 查词 / 制卡的 per-book 计数：`lookup_mining_counters` 的按天行，加上 v178 起
  /// 段内查词（`study_segments.lookups`）聚合出的同形行（`id` = 0、`mineCount` = 0；
  /// 见 [FushiDatabase.getStudySegmentLookupCounters]）。两处互斥写入，直接相加。
  final List<LookupMiningCounterRow> lookupCounters;

  /// 收藏词（`favorite_words`，每行一条 = 计 1）。
  final List<FavoriteWordRow> favoriteWords;

  /// 收藏句（`favorite_sentences` 表，每条一行 = 计 1；只取来源 / 收藏日 / 收藏时刻
  /// 三列，不读正文）。
  final List<FavoriteSentenceStatRow> favoriteSentences;

  /// 按统计来源过滤 per-book 计数行（[source] 为 null = 跨域全取）。
  List<LookupMiningCounterRow> lookupCountersFor(StatSourceKind? source) =>
      source == null
      ? lookupCounters
      : lookupCounters
            .where((LookupMiningCounterRow c) => c.sourceType == source.dbValue)
            .toList();

  /// 按统计来源过滤收藏词行（[source] 为 null = 跨域全取）。
  List<FavoriteWordRow> favoriteWordsFor(StatSourceKind? source) =>
      source == null
      ? favoriteWords
      : favoriteWords
            .where((FavoriteWordRow f) => f.sourceType == source.dbValue)
            .toList();

  /// 查词数事件流（喂 `bucketActivityByDateKey`）。[source] 为 null = 跨域求和。
  Iterable<(String, int)> lookupEvents({StatSourceKind? source}) =>
      lookupCountersFor(
        source,
      ).map((LookupMiningCounterRow c) => (c.dateKey, c.lookupCount));

  /// 制卡数事件流。真相源是 `mining_statistics`（域页历史口径），**不是**
  /// `lookup_mining_counters.mineCount`——后者是 per-book 分摊面，无书制卡进
  /// title='' 行，两张表在「哪些制卡能归到书上」这一点上不等价。
  Iterable<(String, int)> minedEvents({StatSourceKind? source}) => mining
      .where(
        (MiningStatisticRow m) =>
            source == null || m.sourceType == source.dbValue,
      )
      .map((MiningStatisticRow m) => (m.dateKey, m.count));

  /// 收藏词事件流（每行计 1）。
  Iterable<(String, int)> favoriteWordEvents({StatSourceKind? source}) =>
      favoriteWordsFor(source).map((FavoriteWordRow f) => (f.dateKey, 1));

  /// 收藏句事件流。收藏句的 `source` 是**另一个值域**（书 / 视频 / 有声书 / 歌词 /
  /// 游戏），与 [StatSourceKind] 不同构：视频域取 `source == video`、游戏域取
  /// `source == game`，阅读域取**其余全部**（有声书 / 歌词都算阅读，与阅读统计页
  /// 历史判据一致）。
  ///
  /// 阅读域必须**同时**排除 video 与 game（而不是只排 video）：三个域各取一份、
  /// `source: null` 取全部，「总览 = 三域之和」这条恒等式才成立；漏排一个值域，
  /// 游戏收藏句会在阅读域与游戏域各计一次，总览就比三域之和小。新增值域时这里
  /// 与它的域分支必须同时改，否则恒等式静默破掉（`stat_counter_facts_test` 钉死）。
  ///
  /// BUG-893：dateKey 缺失（写入端补 dateKey 之前的老条目）回退按 createdAt 归日，
  /// 否则老收藏全被滤掉、统计恒 0。回退按所读配置的 [calendar] 归统计日。
  Iterable<(String, int)> favoriteSentenceEvents(
    StatCalendar calendar, {
    StatSourceKind? source,
  }) => favoriteSentences
      .where(
        (FavoriteSentenceStatRow s) => switch (source) {
          null => true,
          // 浏览器扩展网页视频的收藏句（KGC1ifR1a3）计入视频域。
          StatSourceKind.video =>
            s.source == kFavoriteSentenceSourceVideo ||
                s.source == kFavoriteSentenceSourceWeb,
          StatSourceKind.game => s.source == kFavoriteSentenceSourceGame,
          // 音乐（v130）还没有收藏句来源值（歌词收藏句随 P1 歌词页一起加）；
          // 加的时候阅读域分支要同时把它排除，否则恒等式破掉。
          StatSourceKind.music => false,
          StatSourceKind.book =>
            s.source != kFavoriteSentenceSourceVideo &&
                s.source != kFavoriteSentenceSourceWeb &&
                s.source != kFavoriteSentenceSourceGame,
        },
      )
      .map(
        (FavoriteSentenceStatRow s) =>
            (s.dateKey ?? calendar.dateKeyOf(s.createdAt), 1),
      );
}

/// 库表按 title 分桶（BUG-2216：legacy 阅读行只有 title，反查库表补身份时同名
/// ≥2 本不能贴给任意一本——宁可留成无身份组也不错贴）。
Map<String, List<EpubBookMeta>> _booksByTitle(Iterable<EpubBookMeta> rows) {
  final Map<String, List<EpubBookMeta>> out = <String, List<EpubBookMeta>>{};
  for (final EpubBookMeta r in rows) {
    out.putIfAbsent(r.title, () => <EpubBookMeta>[]).add(r);
  }
  return out;
}

/// title → bookKey 的**唯一**反查表：库里恰好一本叫这个名字才进表。页面给 legacy
/// 无身份行 / 无身份 tile 反查 bookKey（合集归属、override 书名、删除）都只许用它。
Map<String, String> uniqueBookKeyByTitle(Iterable<EpubBookMeta> rows) =>
    <String, String>{
      for (final MapEntry<String, List<EpubBookMeta>> e in _booksByTitle(
        rows,
      ).entries)
        if (e.value.length == 1) e.key: e.value.single.bookKey,
    };

/// 库里同名 ≥2 本的 title 集合：喂 `groupStatFactsByIdentity` 的吸收否决（与视频域
/// `computeVideoStats(ambiguousTitles:)` 同判据——库表判同名时，legacy 无身份行不许
/// 吸进任何身份组）。
Set<String> ambiguousBookTitles(Iterable<EpubBookMeta> rows) => <String>{
  for (final MapEntry<String, List<EpubBookMeta>> e in _booksByTitle(
    rows,
  ).entries)
    if (e.value.length >= 2) e.key,
};

/// 「最近阅读 / 观看」时刻的**唯一**投影（每个媒体最后活跃的那一刻）：书架 / 视频页 /
/// 继续观看 / 首页速览 / 伴屏排序都吃它，不再各自读 legacy 表、各自取 `MAX(end_at)`。
///
/// 游戏域不用它：事实面的游戏日面来自 `galgame_sessions` 的按日秒数合计，没有每局的
/// 结束时刻（[StatFact.lastActiveMs] 为 0），「最后游玩」与会话次数由游戏库仓储的
/// [FushiDatabase.getGalgamePlayTotals] 给（在 `fushi_stat_fact_reads_via_service` 账上
/// 记账）。
///
/// 口径随事实面：只看该 Profile 的段（v105）、legacy 行只对归属 Profile 露出
/// （[FushiDatabase.legacyStatsVisibleTo]）、写零的段不算看过（不进事实面）。
/// [byKey] 按身份（书 bookKey / 视频 bookUid / 游戏 id）；legacy 无身份行（视频 v39 前
/// NULL-uid 行等）进 [legacyByTitle]，按标题回退匹配。值是 epoch 毫秒，同键取最大，
/// 非正时刻不进。
typedef StatRecency = ({
  Map<String, int> byKey,
  Map<String, int> legacyByTitle,
});

/// 从事实（一般是 [StatFacts.daily] 的某个域切片）投影出 [StatRecency]。
StatRecency statRecencyOf(Iterable<StatFact> facts) {
  final Map<String, int> byKey = <String, int>{};
  final Map<String, int> legacyByTitle = <String, int>{};
  for (final StatFact f in facts) {
    final int at = f.lastActiveMs;
    if (at <= 0) continue;
    final bool identified = f.mediaKey.isNotEmpty;
    final String key = identified ? f.mediaKey : f.title;
    if (key.isEmpty) continue;
    final Map<String, int> into = identified ? byKey : legacyByTitle;
    if (at > (into[key] ?? 0)) into[key] = at;
  }
  return (byKey: byKey, legacyByTitle: legacyByTitle);
}

/// [mediaKind] 这个域的 [StatRecency]（当前激活 Profile）。经共享事实面读
/// （[loadStatFacts] 的域范围，与首页 / 速览同一份缓存条目）。
Future<StatRecency> loadStatRecency(FushiDatabase db, String mediaKind) async {
  final StatFacts facts = await loadStatFacts(
    db,
    scope: StatFactsScope.domain(mediaKind),
  );
  return statRecencyOf(
    facts.daily.where((StatFact f) => f.mediaKind == mediaKind),
  );
}

/// 一次加载得到的全部统计事实，分**两面**：
///  * [daily]：日总量 / per-media / 热力图 / 趋势用——legacy 日汇总行 + 全部段；
///  * [hourly]：今日按小时图用——legacy 小时行 + 全部段。
///
/// 同一个段在两面各出现一次；legacy 的日行与小时行是同一段时间的两个**不相交**投影
/// （一个有 title 没 hour，一个有 hour 没 title），所以绝不能并进同一列表求和——
/// 两面分列，读方按用途只挑一面，结构上杜绝双计。
/// 某条阅读域事实是否属于这本书：有身份看 mediaKey，legacy 无身份行按 title 回退
/// （与阅读统计页按书分组同一规则）。唯一判据，别在页面里再拼一遍。
bool statFactBelongsToBook(
  StatFact f, {
  required String bookKey,
  String? title,
}) {
  if (f.mediaKey.isNotEmpty) return f.mediaKey == bookKey;
  return title != null && title.isNotEmpty && f.title == title;
}

class StatFacts {
  const StatFacts({
    required this.daily,
    required this.hourly,
    required this.segments,
    required this.legacyActivity,
    required this.epubRows,
    this.sessions = const <StudySession>[],
    this.activityRows = const <ActivityEventRow>[],
    this.dayTotals = const <StatDayTotal>[],
    this.bookDayTotals = const <StatDayTotal>[],
    this.recentGameSessions = const <GalgameSessionRow>[],
    this.gameNamesById = const <String, String>{},
    this.counters = StatCounterFacts.empty,
    this.activityLimit = 200,
    this.derivedOnIsolate,
  });

  static const StatFacts empty = StatFacts(
    daily: <StatFact>[],
    hourly: <StatFact>[],
    segments: <StudySegmentRow>[],
    legacyActivity: <ActivityEventRow>[],
    epubRows: <EpubBookMeta>[],
  );

  /// 最近的游玩会话（v92 起游玩只写 galgame_sessions，活动流从这里合成）。
  final List<GalgameSessionRow> recentGameSessions;

  /// galgames.id → 显示名（合成游玩事件的 title 快照）。
  final Map<String, String> gameNamesById;

  /// 查词 / 制卡 / 收藏计数面（只在 `loadStatFacts(includeCounters: true)` 时装载，
  /// 否则是 [StatCounterFacts.empty]——首页时间轴不需要，不白付四个全表读）。
  final StatCounterFacts counters;

  /// [activityRows] 的条数上限（与 legacy 行的取数上限同值）。
  final int activityLimit;

  /// **活动流的唯一数据源**：legacy 活动行 ∪ 段合成行（写零的段不进）∪ 游玩会话
  /// 合成行，按精确时刻倒序、截到 [activityLimit]。游戏首页时间线与互联 host 的远端
  /// 活动端点都只吃它。加载时由 Rust 在后台 isolate 里一并排好、截好（`stats.rs`
  /// `derive_activity`，BUG-5203），读方不再现算。
  final List<ActivityEventRow> activityRows;

  /// **会话流的唯一数据源**（统计中心总览 + 三个域 tab + 按媒体的会话列表都吃它）：
  /// 段按 [kStudySessionGap] 归并 + 最近游玩会话骨架，按结束时刻倒序；写零的段不进。
  /// 加载时由 Rust 一次派生（`stats.rs`），不在读方现算。
  final List<StudySession> sessions;

  /// [daily] 按 dateKey 的合计（dateKey 首次出现的顺序）：统计中心总览的范围图 / 所选
  /// 范围卡 / 学习日历都吃它，页面不再逐条遍历日面求和。
  final List<StatDayTotal> dayTotals;

  /// 只算阅读域（[dailyBooks]）的按日合计：总览所选范围卡的阅读速度（`statBookCphOf`）。
  final List<StatDayTotal> bookDayTotals;

  /// 派生在哪个 isolate 里跑的（[Isolate.debugName]）：生产恒为
  /// [kStatFactsIsolateDebugName]，测试据此钉住「不在调用方 isolate 派生」。
  final String? derivedOnIsolate;

  final List<StatFact> daily;
  final List<StatFact> hourly;

  /// 原始段（活动流的 session 归并需要 startAt / endAt）。
  final List<StudySegmentRow> segments;

  /// legacy `activity_events` 行（v92 前的 read / watch / game 行 + 至今仍在写的
  /// `added` 导入事件）。活动流（[activityRows]）把它与段 / 游玩会话合成行并集。
  final List<ActivityEventRow> legacyActivity;

  /// 加载 legacy 阅读行身份时顺带取的书表瘦投影（页面复用：title→bookKey /
  /// uid / importedAt / format），不带章节 JSON 大列。
  final List<EpubBookMeta> epubRows;

  Iterable<StatFact> get dailyBooks => daily.where((StatFact f) => f.isBook);

  /// 阅读域日面里属于某本书的行（阅读器内统计浮层 / 按书切片共用）：身份优先
  /// `mediaKey == bookKey`，legacy 无身份行按 title 回退——判据见 [statFactBelongsToBook]。
  Iterable<StatFact> dailyBooksFor({required String bookKey, String? title}) =>
      dailyBooks.where(
        (StatFact f) =>
            statFactBelongsToBook(f, bookKey: bookKey, title: title),
      );
  Iterable<StatFact> get dailyVideos => daily.where((StatFact f) => f.isVideo);
  Iterable<StatFact> get dailyGames => daily.where((StatFact f) => f.isGame);
}

/// 从 DB 加载统一事实面（**唯一**读取入口；阅读 / 视频 / 游戏统计页与首页都走它）。
///
/// [activityLimit] 是 legacy 活动行的条数上限（首页时间轴只看最近 200 条）；统计页
/// 不需要活动行可传 0。
/// 统计页不要活动行时最近游玩会话仍按这个上限取（会话流骨架）。
const int kRecentGameSessionsLimit = 200;

/// legacy 活动行里属于「学习统计」的事件类型（v92 前的 read / watch / game 行）：
/// v105 起只对 legacy 归属 Profile 露出；其余类型（`added` 导入事件）是库事件，
/// 库不按 Profile 分，对谁都露出。
const Set<String> kLegacyStudyActivityTypes = <String>{
  kActivityRead,
  kActivityWatch,
  kActivityGame,
};

/// [loadStatFacts] 的读取范围：全域（默认）/ 一个域 / 一个媒体。
///
/// 读口仍只有 [loadStatFacts] 一个，范围只把**读哪些行**下推进 SQL，事实的构造与
/// 判据不变；读方照旧按 [StatFacts.dailyBooks] / [StatFacts.dailyVideos] 与
/// [statFactBelongsToBook] 切片，结果与全量读再切逐条相同（m5 实测：合成一年大库上
/// 统计侧栏从全量读的约 235 ms / 主 isolate 55 ms 降到个位数毫秒）。
class StatFactsScope {
  const StatFactsScope._(
    this.mediaKind,
    this.mediaKey,
    this.title, {
    this.fromDateKey,
  });

  /// 全域全量（首页、统计中心总览、导出 / 诊断等）。
  static const StatFactsScope all = StatFactsScope._(null, null, null);

  /// 全域、只读统计日 ≥ [fromDateKey] 的事实（阅读页签的学习目标环：本周的跨域
  /// 日面）。日面 / 小时面 / 段 / legacy 行都按 dateKey 下推进 SQL；最近游玩会话
  /// 骨架不受影响。计数面照常（调用方一般不要计数面）。
  const StatFactsScope.since(String fromDateKey)
    : this._(null, null, null, fromDateKey: fromDateKey);

  /// 只读一个域（[kActivityMediaBook] / [kActivityMediaVideo] / [kActivityMediaGame]）：
  /// 段按 `media_kind` 过滤，其余域的 legacy 表与游玩会话不读。计数面不收窄——域
  /// 页签按来源切计数，且要保证「总览 = 各域之和」。
  const StatFactsScope.domain(String mediaKind) : this._(mediaKind, null, null);

  /// 只读一本书 / 一个视频（阅读器 / 漫画 / 视频的统计侧栏）：身份行按 [mediaKey]
  /// 命中，legacy 无身份行按 [title] 回退（与 [statFactBelongsToBook] 同口径）。
  ///
  /// 此范围下：[StatFacts.hourly] 只含本媒体的段（legacy 小时行没有身份，不属于
  /// 任何一本）；[StatFacts.epubRows] 只含同名判定要用的那几本；计数面只有本媒体的
  /// [StatCounterFacts.lookupCounters]（制卡日计数 / 收藏不分书，不装载）。
  const StatFactsScope.media({
    required String this.mediaKind,
    required String this.mediaKey,
    this.title,
  }) : fromDateKey = null,
       assert(
         mediaKind == kActivityMediaBook || mediaKind == kActivityMediaVideo,
         'StatFactsScope.media 只支持书 / 视频',
       );

  /// null = 全域。
  final String? mediaKind;

  /// 非 null = 单媒体范围。
  final String? mediaKey;

  /// 单媒体范围下 legacy 无身份行的标题回退。
  final String? title;

  /// 非 null = 只读统计日 ≥ 它的事实（[StatFactsScope.since]）。
  final String? fromDateKey;

  bool get isMedia => mediaKey != null;

  /// 这个范围要不要读 [kind] 域。
  bool covers(String kind) => mediaKind == null || mediaKind == kind;

  String? get _fallbackTitle {
    final String? t = title;
    return t == null || t.isEmpty ? null : t;
  }
}

/// 仅供测试：为 true 时 [loadStatFacts] 不起后台 isolate，读库与派生都在调用方 isolate
/// 里用调用方的库连接执行。
///
/// 只给 `testWidgets` 这类跑在 FakeAsync 里的界面测试用：那里真实的跨 isolate 消息推不动，
/// 被测的是界面行为而不是执行位置（`fushi/test/flutter_test_config.dart` 对整个 app 测试
/// 套件打开）。执行位置由 `packages/fushi_engine/test/stats/stat_facts_parity_test.dart`
/// 用真后台 isolate 钉住。生产代码从不设置。
@visibleForTesting
bool debugStatFactsInline = false;

/// [loadStatFacts] 后台 isolate 的调试名（[StatFacts.derivedOnIsolate] 据此可验证派生
/// 不在调用方执行）。
const String kStatFactsIsolateDebugName = 'stat-facts';

/// v105（统计按 Profile 隔离）：只装载 [profileId]（null = 当前激活 Profile）的
/// 事实。v92 段与游玩会话按 `profile_id` 列过滤；legacy 四表 + legacy 活动行没有
/// Profile 维度，只在 [profileId] 是 legacy 归属 Profile
/// （[FushiDatabase.getStatLegacyProfileId]，无归属 = 所有人）时装载，否则整批为空。
///
/// [reviewsFrom]（srs.db + 日界，[StatReviewSource]）：把该 Profile 的 SRS 复习时长按 (统计日, 小时) 并进 [StatFacts.daily] /
/// [StatFacts.hourly]（[kStatMediaReview]，见 [_loadStatReviewGrid]）。只给统计中心总览用，
/// 且调用方只在复习模块开着时传；三个域 tab / 首页 / 活动流都不要它。
///
/// [scope]：只读一个域 / 一个媒体（见 [StatFactsScope]）。默认全域。
///
/// [includeManual]：false = 不含手动补记的记录（[StudyEntryOrigin.manual]）。只有排行榜
/// 上报传 false：手动补记没有计时器佐证，不进任何对外的数字；本机统计一律照算。
///
/// **共享与失效**：等价于 `StatFactsService.of(db).load(...)`——同一个库上的同一份请求
/// 在库没有变化时只读一次、派生一次，所有调用方（首页、侧栏速览、统计页、小组件、
/// 伴屏、互联 host、排行榜……）共用结果；在途的同一请求合并成一次。结果是只读的。
///
/// **执行位置（BUG-4960）**：全部库读取、行映射与派生都在一个一次性后台 isolate 里
/// （经 [FushiDatabase.backgroundConnection] 接同一个库），派生本身在 Rust
/// （`ffc_stats_derive`，见 `stat_derive.dart`）；调用方 isolate 只发请求、收结果
/// （[Isolate.run] 以 `Isolate.exit` 交回，不逐对象拷贝）。复习格子要用调用方持有的
/// srs.db 句柄，在调用方读（只有几百行四列整数）。
Future<StatFacts> loadStatFacts(
  FushiDatabase db, {
  int activityLimit = 200,
  bool includeCounters = false,
  int? profileId,
  StatReviewSource? reviewsFrom,
  StatFactsScope scope = StatFactsScope.all,
  bool includeManual = true,
}) => StatFactsService.of(db).load(
  activityLimit: activityLimit,
  includeCounters: includeCounters,
  profileId: profileId,
  reviewsFrom: reviewsFrom,
  scope: scope,
  includeManual: includeManual,
);

/// 统计事实面的唯一持有者：一个库实例一个（[StatFactsService.of]），缓存最近的
/// 事实面、合并在途的同一请求（Q2 `stat-facts-no-resident-state` 第一步）。
///
/// **失效由 SQLite 自己驱动，不靠写出口打点**：每次取用先读一次库的变更戳
/// （[StatFactsChangeStamp]：本连接的 `total_changes()` + `PRAGMA data_version`），
/// 戳变了就整体作废。这样任何写法都失效得到——drift 的类型化写、不带 `updates:` 的
/// `customStatement`、同步合并、导入、清进度、Profile / 可见性改动、ATTACH 合并，
/// 以及**别的进程**（Android 查词弹窗进程、复习写入宿主）写同一个库文件——不存在
/// 「漏打一处点就和库静默偏离」的写出口清单。代价是不相干表的写入也会作废缓存；
/// 学习进行中事实表本来就在写，那段时间缓存省不下全量重读，省下的是同一次变化
/// 触发的多个消费者（首页、速览、小组件、伴屏）各读一遍。
///
/// 复习格子（srs.db，另一个库）每次在调用方现读（几百行），按值进缓存键：复习、
/// undo、换「今日」重置整点都会让格子变，从而重派生。
///
/// 戳在发出读取**之前**取：读取期间有新写入时，缓存条目挂在旧戳上，下一次取用就会
/// 因戳不同而重读，不会把半新半旧的结果当成新戳的结果。
final class StatFactsService {
  StatFactsService._(this._db) {
    _live.add(WeakReference<StatFactsService>(this));
  }

  static final Expando<StatFactsService> _ofDb = Expando<StatFactsService>(
    'StatFactsService',
  );

  /// [db] 实例上的事实面服务（随库实例回收；换库 = 换实例 = 换服务）。
  static StatFactsService of(FushiDatabase db) =>
      _ofDb[db] ??= StatFactsService._(db);

  /// 视频登记跨 Profile 共享。撤销登记时，任一 Profile 留下的学习段或旧版观看
  /// 事实都应保护它。只返回有无，不暴露其他 Profile 的统计内容。直接读当前
  /// 事务内的事实，不能等待持有另一连接的后台统计或使用事务前的缓存。
  Future<bool> hasRecordedVideoWatch(String uid) async {
    final List<StudySegmentRow> segments = await _db.getStudySegments(
      allProfiles: true,
      mediaKind: kActivityMediaVideo,
      mediaKey: uid,
    );
    return segments.isNotEmpty ||
        (await _db.getVideoWatchStatisticsForMedia(bookUid: uid)).isNotEmpty;
  }

  /// 还活着的全部服务（弱引用：不延长库实例 / 服务的寿命），供 [releaseAllCached] 遍历。
  static final List<WeakReference<StatFactsService>> _live =
      <WeakReference<StatFactsService>>[];

  /// 同一个库戳下最多留多少份不同请求的结果（统计页三个 tab + 单书 / 单视频浮层 +
  /// 首页 / 小组件 / 伴屏的几种组合，远小于此）。
  ///
  /// **常驻上限**：库空闲（没有写入）时缓存不会自己作废，最多这么多份事实面一直
  /// 留着，其中可能有全域全历史的组合（`activityLimit: 0` 的段 / 会话 / 日面）和
  /// 大 `activityLimit` 的整份活动行——量级等于「同时打开这么多统计视图」各自持有
  /// 的那一份，没有共享时它们也会各自常驻。系统要内存时由宿主调 [releaseAllCached]
  /// 整份放掉（app：根 widget 的 `didHaveMemoryPressure`），下一次取用重读。
  static const int maxEntries = 16;

  final FushiDatabase _db;
  StatFactsChangeStamp? _stamp;
  final Map<_StatFactsKey, _StatFactsEntry> _entries =
      <_StatFactsKey, _StatFactsEntry>{};

  /// 放掉每个还活着的服务缓存的全部事实面（内存压力时调；在途的请求照常交给已在等的
  /// 调用方）。之后每个请求重读一次。
  ///
  /// 不经库实例找服务：内存压力随时会来（初始化前、换库窗口、关库之后），放缓存这件事
  /// 与库开没开无关——没有服务就没有缓存，什么也不做，调用方不用先问装载状态。
  static void releaseAllCached() {
    _live.removeWhere((WeakReference<StatFactsService> ref) {
      final StatFactsService? service = ref.target;
      if (service == null) return true;
      service._entries.clear();
      service._stamp = null;
      return false;
    });
  }

  /// 见 [loadStatFacts]。
  Future<StatFacts> load({
    int activityLimit = 200,
    bool includeCounters = false,
    int? profileId,
    StatReviewSource? reviewsFrom,
    StatFactsScope scope = StatFactsScope.all,
    bool includeManual = true,
  }) async {
    final StatFactsChangeStamp stamp = await StatFactsChangeStamp.read(_db);
    final int profile = profileId ?? await _db.resolveActiveProfileId();
    final StatReviewSource? source = reviewsFrom;
    final StatReviewGrid? reviews = source == null
        ? null
        : await _loadStatReviewGrid(_db, source, profileId: profile);
    if (stamp != _stamp) {
      _entries.clear();
      _stamp = stamp;
    }
    final _StatFactsKey key = (
      profile: profile,
      activityLimit: activityLimit,
      includeCounters: includeCounters,
      mediaKind: scope.mediaKind,
      mediaKey: scope.mediaKey,
      title: scope.title,
      fromDateKey: scope.fromDateKey,
      includeManual: includeManual,
      inline: debugStatFactsInline,
    );
    final _StatFactsEntry? hit = _entries.remove(key);
    if (hit != null && _sameReviewGrid(hit.reviews, reviews)) {
      _entries[key] = hit; // 最近使用的排到末尾。
      return hit.facts;
    }
    final _StatLoad request = _StatLoad(
      profile: profile,
      activityLimit: activityLimit,
      includeCounters: includeCounters,
      scope: scope,
      includeManual: includeManual,
      reviews: reviews,
    );
    final Future<StatFacts> facts = _computeStatFacts(
      _db,
      request,
    ).then(_freezeStatFacts);
    final _StatFactsEntry entry = _StatFactsEntry(reviews, facts);
    _entries[key] = entry;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    // 失败不进缓存（下一次取用重试）；错误照常交给本次调用方。
    unawaited(
      facts.then<void>(
        (StatFacts _) {},
        onError: (Object _) {
          if (identical(_entries[key], entry)) _entries.remove(key);
        },
      ),
    );
    return facts;
  }
}

/// 一个库「有没有变过」的戳：本连接累计改动行数（`total_changes()`，同进程所有
/// isolate 的读写都经 drift 后台 isolate 的同一条连接）+ `PRAGMA data_version`
/// （别的连接 / 进程提交过就变）。两者都不变 = 库内容没变。
@immutable
final class StatFactsChangeStamp {
  const StatFactsChangeStamp(this.totalChanges, this.dataVersion);

  final int totalChanges;
  final int dataVersion;

  static Future<StatFactsChangeStamp> read(FushiDatabase db) async {
    final QueryRow row = await db
        .customSelect(
          'SELECT total_changes() AS c, data_version AS v '
          'FROM pragma_data_version()',
        )
        .getSingle();
    return StatFactsChangeStamp(row.read<int>('c'), row.read<int>('v'));
  }

  @override
  bool operator ==(Object other) =>
      other is StatFactsChangeStamp &&
      other.totalChanges == totalChanges &&
      other.dataVersion == dataVersion;

  @override
  int get hashCode => Object.hash(totalChanges, dataVersion);

  @override
  String toString() => 'StatFactsChangeStamp($totalChanges, $dataVersion)';
}

typedef _StatFactsKey = ({
  int profile,
  int activityLimit,
  bool includeCounters,
  String? mediaKind,
  String? mediaKey,
  String? title,
  String? fromDateKey,
  bool includeManual,
  // 执行位置（[StatFacts.derivedOnIsolate] 是结果的一部分；只有测试会切换）。
  bool inline,
});

final class _StatFactsEntry {
  const _StatFactsEntry(this.reviews, this.facts);

  final StatReviewGrid? reviews;
  final Future<StatFacts> facts;
}

bool _sameReviewGrid(StatReviewGrid? a, StatReviewGrid? b) {
  if (a == null || b == null) return a == null && b == null;
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a.day[i] != b.day[i] ||
        a.hour[i] != b.hour[i] ||
        a.ms[i] != b.ms[i] ||
        a.last[i] != b.last[i]) {
      return false;
    }
  }
  return true;
}

/// 缓存里的结果被多个调用方共用：列表 / 映射一律只读视图（不拷贝），谁想原地改
/// 都会当场抛错，而不是悄悄改掉别人手里的那份。
StatFacts _freezeStatFacts(StatFacts f) {
  final StatCounterFacts c = f.counters;
  return StatFacts(
    daily: UnmodifiableListView<StatFact>(f.daily),
    hourly: UnmodifiableListView<StatFact>(f.hourly),
    segments: UnmodifiableListView<StudySegmentRow>(f.segments),
    legacyActivity: UnmodifiableListView<ActivityEventRow>(f.legacyActivity),
    epubRows: UnmodifiableListView<EpubBookMeta>(f.epubRows),
    sessions: UnmodifiableListView<StudySession>(f.sessions),
    activityRows: UnmodifiableListView<ActivityEventRow>(f.activityRows),
    dayTotals: UnmodifiableListView<StatDayTotal>(f.dayTotals),
    bookDayTotals: UnmodifiableListView<StatDayTotal>(f.bookDayTotals),
    recentGameSessions: UnmodifiableListView<GalgameSessionRow>(
      f.recentGameSessions,
    ),
    gameNamesById: UnmodifiableMapView<String, String>(f.gameNamesById),
    counters: StatCounterFacts(
      mining: UnmodifiableListView<MiningStatisticRow>(c.mining),
      lookupCounters: UnmodifiableListView<LookupMiningCounterRow>(
        c.lookupCounters,
      ),
      favoriteWords: UnmodifiableListView<FavoriteWordRow>(c.favoriteWords),
      favoriteSentences: UnmodifiableListView<FavoriteSentenceStatRow>(
        c.favoriteSentences,
      ),
    ),
    activityLimit: f.activityLimit,
    derivedOnIsolate: f.derivedOnIsolate,
  );
}

/// 真正读库 + 派生一次（只由 [StatFactsService] 调用；生产在后台 isolate）。
Future<StatFacts> _computeStatFacts(FushiDatabase db, _StatLoad request) async {
  if (debugStatFactsInline) return _loadStatFactsHere(db, request);
  return _loadStatFactsInBackground(await db.backgroundConnection(), request);
}

/// [loadStatFacts] 的一次请求（全是可跨 isolate 发送的值）。
final class _StatLoad {
  const _StatLoad({
    required this.profile,
    required this.activityLimit,
    required this.includeCounters,
    required this.scope,
    required this.includeManual,
    required this.reviews,
  });

  final int profile;
  final int activityLimit;
  final bool includeCounters;
  final StatFactsScope scope;
  final bool includeManual;
  final StatReviewGrid? reviews;
}

/// 起一次性后台 isolate 跑 [_loadStatFactsHere]。闭包只捕获本函数的两个参数（都可发送），
/// 不碰调用方的库对象。
Future<StatFacts> _loadStatFactsInBackground(
  FushiSharedConnection connection,
  _StatLoad request,
) => runIsolateWithRoots<StatFacts>(
  () => _loadStatFactsOnConnection(connection, request),
  debugName: kStatFactsIsolateDebugName,
);

Future<StatFacts> _loadStatFactsOnConnection(
  FushiSharedConnection connection,
  _StatLoad request,
) async {
  final FushiDatabase db = await connection.open();
  try {
    return await _loadStatFactsHere(db, request);
  } finally {
    await db.close();
  }
}

/// 读库 + 派生（在 [loadStatFacts] 的后台 isolate 里；测试 inline 模式下在调用方）。
Future<StatFacts> _loadStatFactsHere(
  FushiDatabase db,
  _StatLoad request,
) async {
  final int profile = request.profile;
  final int activityLimit = request.activityLimit;
  final StatFactsScope scope = request.scope;
  final bool legacyVisible = await db.legacyStatsVisibleTo(profile);
  final bool books = scope.covers(kActivityMediaBook);
  final bool videos = scope.covers(kActivityMediaVideo);
  final bool games = scope.covers(kActivityMediaGame);
  final String? mediaKey = scope.mediaKey;
  final String? fallbackTitle = scope._fallbackTitle;
  final String? fromDateKey = scope.fromDateKey;
  // 十个全表读互不依赖（includeCounters 时再挂计数面的四个）：一次全部发出去让
  // Drift 后台执行器流水线化，而不是每个都等上一个往返回来。先 Future.wait 挂上
  // 监听，某个失败时其余错误不会成为无人接的未处理异常。[scope] 不覆盖的域直接不读。
  final Future<List<EpubBookMeta>> epubRowsF = !books
      ? Future<List<EpubBookMeta>>.value(<EpubBookMeta>[])
      : db.getEpubBookMetas(matchingBookKey: mediaKey, orTitle: fallbackTitle);
  final Future<List<ReadingStatisticRow>> readingF = !(legacyVisible && books)
      ? Future<List<ReadingStatisticRow>>.value(<ReadingStatisticRow>[])
      : mediaKey == null
      ? db.getAllReadingStatistics(fromDateKey: fromDateKey)
      : _readingStatisticsForBook(db, epubRowsF, mediaKey, fallbackTitle);
  final Future<List<VideoWatchStatisticRow>> watchF = !(legacyVisible && videos)
      ? Future<List<VideoWatchStatisticRow>>.value(<VideoWatchStatisticRow>[])
      : mediaKey == null
      ? db.getAllVideoWatchStatistics(fromDateKey: fromDateKey)
      : db.getVideoWatchStatisticsForMedia(
          bookUid: mediaKey,
          orTitle: fallbackTitle,
        );
  // legacy 小时行没有身份，单媒体范围下不读（它们不属于任何一本）。
  final Future<List<ReadingHourlyLogRow>> readingHourlyF =
      legacyVisible && books && mediaKey == null
      ? db.getAllReadingHourlyLogs(fromDateKey: fromDateKey)
      : Future<List<ReadingHourlyLogRow>>.value(<ReadingHourlyLogRow>[]);
  final Future<List<VideoHourlyLogRow>> videoHourlyF =
      legacyVisible && videos && mediaKey == null
      ? db.getAllVideoHourlyLogs(fromDateKey: fromDateKey)
      : Future<List<VideoHourlyLogRow>>.value(<VideoHourlyLogRow>[]);
  final Future<List<(String, String, int)>> gameDailyF = games
      ? db.getGalgameDailySecondsByGame(
          profileId: profile,
          fromDateKey: fromDateKey,
          includeManual: request.includeManual,
        )
      : Future<List<(String, String, int)>>.value(<(String, String, int)>[]);
  // v113：已从库移除的游戏，其会话留着、名字在会话行的快照上。
  final Future<Map<String, String>> gameSessionTitlesF = games
      ? db.getGalgameSessionTitles()
      : Future<Map<String, String>>.value(<String, String>{});
  final Future<List<ActivityEventRow>> activityF = db.getRecentActivityEvents(
    limit: activityLimit,
  );
  // legacy 活动行：v92 前的游戏 hook 字数只存在这里（chars-only game 行），派生只取
  // 它们的字数进日面（时长真相源是 galgame_sessions，取了就双计）。
  final Future<List<ActivityEventRow>> gameActivityF = legacyVisible && games
      ? db.getRecentActivityEvents(
          limit: 1 << 31,
          eventTypes: const <String>[kActivityGame],
          fromDateKey: fromDateKey,
        )
      : Future<List<ActivityEventRow>>.value(<ActivityEventRow>[]);
  final Future<List<StudySegmentRow>> segmentsF = db.getStudySegments(
    fromDateKey: fromDateKey,
    profileId: profile,
    mediaKind: scope.mediaKind,
    mediaKey: mediaKey,
    orTitle: fallbackTitle,
    includeManual: request.includeManual,
  );
  // 最近游玩会话不随 activityLimit 门控：会话流（[StatFacts.sessions]）在统计页
  // 也要它——统计页传 0 只是不要 legacy 活动行。
  final Future<List<GalgameSessionRow>> recentGameSessionsF = games
      ? db.getRecentGalgameSessions(
          limit: activityLimit <= 0 ? kRecentGameSessionsLimit : activityLimit,
          profileId: profile,
          includeManual: request.includeManual,
        )
      : Future<List<GalgameSessionRow>>.value(<GalgameSessionRow>[]);
  // 计数面：四个来源一起挂进同一批并发读（统计页要，首页时间轴不要）。单媒体
  // 范围只要本媒体的查词 / 制卡计数（制卡日计数 / 收藏不分书）。
  final Future<StatCounterFacts> countersF = !request.includeCounters
      ? Future<StatCounterFacts>.value(StatCounterFacts.empty)
      : mediaKey == null
      ? _loadCounterFacts(db, profile)
      : Future.wait<List<LookupMiningCounterRow>>(
          <Future<List<LookupMiningCounterRow>>>[
            db.getLookupMiningCountersForBook(
              bookKey: mediaKey,
              orTitle: fallbackTitle,
            ),
            db.getStudySegmentLookupCounters(
              profileId: profile,
              mediaKey: mediaKey,
            ),
          ],
        ).then(
          (List<List<LookupMiningCounterRow>> parts) => StatCounterFacts(
            lookupCounters: <LookupMiningCounterRow>[...parts[0], ...parts[1]],
          ),
        );
  await Future.wait<Object?>(<Future<Object?>>[
    epubRowsF,
    readingF,
    watchF,
    readingHourlyF,
    videoHourlyF,
    gameDailyF,
    gameSessionTitlesF,
    activityF,
    gameActivityF,
    segmentsF,
    recentGameSessionsF,
    countersF,
  ]);

  final List<EpubBookMeta> epubRows = await epubRowsF;
  final Map<String, String> gameSessionTitles = await gameSessionTitlesF;
  // v105：legacy 学习行只给归属 Profile；`added` 等库事件不分 Profile。
  final List<ActivityEventRow> activity = legacyVisible
      ? await activityF
      : <ActivityEventRow>[
          for (final ActivityEventRow e in await activityF)
            if (!kLegacyStudyActivityTypes.contains(e.eventType)) e,
        ];
  final List<StudySegmentRow> segments = await segmentsF;
  final List<GalgameSessionRow> recentGameSessions = await recentGameSessionsF;
  // 库内显示名优先；已移除游戏的孤儿会话回落会话行上的快照名（v113）。
  final Map<String, String> gameNamesById = recentGameSessions.isEmpty
      ? const <String, String>{}
      : <String, String>{
          ...gameSessionTitles,
          for (final GalgameRow g in await db.getAllGalgames()) g.id: g.name,
        };
  // 日面 / 小时面 / 会话流 / 按日合计：Rust 一次派生（顺序、判据见 stats.rs）。
  final StatDerived derived = deriveStatFacts(
    epubs: epubRows,
    reading: await readingF,
    watch: await watchF,
    readingHourly: await readingHourlyF,
    videoHourly: await videoHourlyF,
    gameTitles: gameSessionTitles,
    gameDaily: await gameDailyF,
    gameActivity: await gameActivityF,
    segments: segments,
    reviews: request.reviews,
    gameSessions: recentGameSessions,
    gameNames: gameNamesById,
    legacyActivity: activity,
    activityLimit: activityLimit,
  );
  return StatFacts(
    daily: derived.daily,
    hourly: derived.hourly,
    sessions: derived.sessions,
    activityRows: derived.activityRows,
    dayTotals: derived.dayTotals,
    bookDayTotals: derived.bookDayTotals,
    segments: segments,
    legacyActivity: activity,
    epubRows: epubRows,
    recentGameSessions: recentGameSessions,
    gameNamesById: gameNamesById,
    counters: await countersF,
    activityLimit: activityLimit,
    derivedOnIsolate: Isolate.current.debugName,
  );
}

/// 单书范围下的 legacy 逐日阅读行。legacy 行只有 title，身份靠「库内唯一同名书」
/// 反查，所以能归到 [bookKey] 名下的行只可能是：title = 这本书的库内标题（唯一时
/// 反查到它），或 title = [fallbackTitle]（同名歧义 / 查不到时按标题回退）。两种
/// 标题各走一次 (title, dateKey) 唯一键前缀；最终归属仍由 [statFactBelongsToBook] 判。
Future<List<ReadingStatisticRow>> _readingStatisticsForBook(
  FushiDatabase db,
  Future<List<EpubBookMeta>> epubRowsF,
  String bookKey,
  String? fallbackTitle,
) async {
  final Set<String> titles = <String>{
    if (fallbackTitle != null) fallbackTitle,
    for (final EpubBookMeta m in await epubRowsF)
      if (m.bookKey == bookKey && m.title.isNotEmpty) m.title,
  };
  final List<List<ReadingStatisticRow>> perTitle =
      await Future.wait<List<ReadingStatisticRow>>(
        <Future<List<ReadingStatisticRow>>>[
          for (final String t in titles) db.getReadingStatisticsForTitle(t),
        ],
      );
  return <ReadingStatisticRow>[
    for (final List<ReadingStatisticRow> rows in perTitle) ...rows,
  ];
}

/// [profileId] 这个 Profile 的 SRS 复习时长格子：(自 1970-01-01 的天数, 本地小时) → 时长 /
/// 最后时刻。派生（转统计日 key、零时长格子不出、两面各一份）在 Rust（`stats.rs`），
/// 事实形状是 mediaKind [kStatMediaReview]、mediaKey [kStatReviewMediaKey]、字数 / 页数 0。
///
/// 口径：
/// - **只算有效复习**：读 srs.db 的有效复习投影（`srs_stat_reviews`：被 undo 撤销的、与原生复习等价
///   的导入日志都不在），评分复习（rating 非空）的 `durationMs` 求和；导入的 Anki revlog
///   保留了 Anki 的 `time`，照样计入。时长为 0 的格子不出（与写零的段同律）。
/// - **身份**：统计域按主库 `profiles.id` 分区，SRS 按全局 `profiles.uid`；先在主库 [db] 把 id
///   换成 uid，再到 [srs] 里按 uid 聚合（两个库，两次读）。该 Profile 还没有 uid（从没用过复习）
///   = 没有复习。
/// - **日界**：用所读配置统计历法的 [StatReviewSource.dayResetHour]（「今日」重置整点），不用 SRS
///   自己的翻日时刻（dayContext / Profile 同步设置），这样总览里复习与阅读 / 观看落在同一个
///   「今天」。本地时刻按**日志自己记下的 UTC 偏移**算（与段的 dateKey / hour 在写入时按
///   写入端本地时间定同一语义；旅行不改历史复习落在几点）。差别：段的 dateKey 写入时
///   定死，复习是读时算，改「今日」重置整点会重分桶历史复习、不重分桶历史段。
///   日界按值随 [StatReviewSource] 传入；格子按值进缓存比较，换日界即重派生。
/// - **刷新 / 删除**：读时现算，不落 `study_segments`、不进同步 wire；复习日志被 undo /
///   同步覆盖 / 删除牌组物理清理后投影随卡片缓存重算，下次加载即反映。总览的「清空统计」
///   不碰复习（复习数据归 SRS 管）。
Future<StatReviewGrid> _loadStatReviewGrid(
  FushiDatabase db,
  StatReviewSource source, {
  required int profileId,
}) async {
  final SrsCore srs = source.srs;
  final QueryRow? profile = await db
      .customSelect(
        'SELECT uid FROM profiles WHERE id = ?',
        variables: <Variable<Object>>[Variable<int>(profileId)],
      )
      .getSingleOrNull();
  final String? uid = profile?.read<String?>('uid');
  if (uid == null || uid.isEmpty) return StatReviewGrid.empty;
  const int hourMs = 3600000;
  // 按（统计日, 小时）聚合在内核里（`review_grid`，native/fushi_fsrs/src/store/reads.rs）。
  final SrsColumns c = (await srsRead(
    srs,
    uid,
    'review_grid',
    <String, Object?>{'resetMs': source.dayResetHour * hourMs},
  )).table;
  Int64List column(String name) {
    final SrsIntColumn col = c.ints(name);
    return Int64List(c.rows)
      ..setAll(0, <int>[for (int i = 0; i < c.rows; i++) col[i]]);
  }

  return StatReviewGrid(
    day: column('day'),
    hour: column('hour'),
    ms: column('ms'),
    last: column('last'),
  );
}

/// 计数面的四个全表读（与主事实面同一批并发）。收藏句只取三列（v166 起是表；
/// 之前是偏好里的整段 JSON，每次在主 isolate 解码，大库 27.6 ms）。
///
/// 查词两处来源相加（v178，拍板台 4KOWK3c2mn）：按天计数表 + [profile] 的段内查词
/// （[FushiDatabase.getStudySegmentLookupCounters]，同形行）。两处互斥写入，不双计。
Future<StatCounterFacts> _loadCounterFacts(
  FushiDatabase db,
  int profile,
) async {
  final Future<List<MiningStatisticRow>> miningF = db.getAllMiningStatistics();
  final Future<List<LookupMiningCounterRow>> countersF =
      Future.wait<List<LookupMiningCounterRow>>(
        <Future<List<LookupMiningCounterRow>>>[
          db.getAllLookupMiningCounters(),
          db.getStudySegmentLookupCounters(profileId: profile),
        ],
      ).then(
        (List<List<LookupMiningCounterRow>> parts) => <LookupMiningCounterRow>[
          ...parts[0],
          ...parts[1],
        ],
      );
  final Future<List<FavoriteWordRow>> favoriteWordsF = db.getAllFavoriteWords();
  final Future<List<FavoriteSentenceStatRow>> favoriteSentencesF = db
      .getFavoriteSentenceStatRows();
  await Future.wait<Object?>(<Future<Object?>>[
    miningF,
    countersF,
    favoriteWordsF,
    favoriteSentencesF,
  ]);
  return StatCounterFacts(
    mining: await miningF,
    lookupCounters: await countersF,
    favoriteWords: await favoriteWordsF,
    favoriteSentences: await favoriteSentencesF,
  );
}

/// 首页「今日目标」与阅读统计页目标卡共用的**同一条**口径：给定日面行的当日字数
/// 合计。目标概念是「每日学习目标」——传整张日面（[StatFacts.daily]）时覆盖阅读 +
/// 视频字幕 + 游戏 hook 三个来源，与热力图「全部」档同覆盖面；只算某一域时传对应
/// 切片（如 [StatFacts.dailyBooks]）。v92 曾把分子硬编码成只算阅读域，纯视频 /
/// 游戏日目标恒 0、与上方热力图对不上（BUG-1993）——现在函数只按 dateKey 求和，
/// 域由调用方传的行集决定，没有特殊情况。目标偏好键沿用 `readingGoalDailyChars`
/// （存量持久化名冻结，语义已是学习目标）。
///
/// [scope] 是目标的语言范围（`study_goal_language.dart`）：开了「只算目标语言」时
/// 跳过内容语言已知且不同的媒体；缺省不过滤。
int studyGoalCharsForDay(
  Iterable<StatFact> daily,
  String dateKey, {
  StudyGoalLanguageScope scope = StudyGoalLanguageScope.all,
}) {
  int total = 0;
  for (final StatFact f in daily) {
    if (f.dateKey == dateKey && scope.includes(f)) total += f.chars;
  }
  return total;
}
