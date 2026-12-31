/// 复习首页（方案 D「今日计划」+ 热力图 / 未来 7 天）用的统计。
///
/// - 今日计划条：今天已复习多少次、最近平均每次用时（估剩余时长）、连续学习天数；
/// - 牌组行的细进度条：每个牌组今天已复习的次数（[SrsHomeStats.doneTodayIn]）；
/// - 热力图卡：逐日复习数 + 当前 / 最长连续天数；
/// - 未来 7 天卡：全库逐日到期预测（只算按到期日排队的卡；全是 RWKV 牌组复习卡时不显示，见 [srsHomeShowsForecast]）；
/// - RWKV 此刻卡：RWKV 牌组复习卡此刻低于 / 接近目标线的张数、停在这里的话之后会新增多少、此刻回忆率分布
///   （[SrsHomeStats.rwkvNow]，统计页「RWKV 此刻」同一份数）；
/// - 选中牌组的详情：该牌组（含子牌组）的到期预测、保持率、新卡 / 已掌握张数
///   （[SrsHomeStats.detailFor]，按需向内核要一次并记住）。
///
/// 数据来自统计页同一条内核命令（[loadSrsStats] → `stats_report`，聚合在 Rust 里做完，后台 isolate）。
/// 首页先按牌组计数画出来，这份统计到了再补上进度、时长与图表。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_stats.dart';
import 'package:fushi_engine/srs/srs_stats_loader.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';

/// 首页预测图看几天（含今天）。
const int kSrsHomeForecastDays = 7;

/// 详情面板保持率看最近几天。
const int kSrsHomeRetentionDays = 30;

/// 一个牌组（含子牌组）的详情数据。
class SrsHomeDeckDetail {
  const SrsHomeDeckDetail({
    required this.newCards,
    required this.matureCards,
    required this.forecast,
    required this.retention,
    required this.reviewsRecent,
    required this.desiredRetention,
    this.rwkvNow,
    this.hasDueDateCards = true,
  });

  /// 新卡张数（未暂停 / 未搁置，与统计页「卡片状态」同口径）。
  final int newCards;

  /// 已掌握（成熟）张数。
  final int matureCards;

  /// 未来 [kSrsHomeForecastDays] 天逐日到期张数（第 0 天含已逾期，见 [srsHomeForecastOf]）。
  final List<int> forecast;

  /// 最近 [kSrsHomeRetentionDays] 天复习卡的真实保持率；没有复习时为 null。
  final double? retention;

  /// 最近 [kSrsHomeRetentionDays] 天的复习次数。
  final int reviewsRecent;

  /// 目标保持率（牌组设置的平均）；没有卡时为 null。
  final double? desiredRetention;

  /// 这个牌组（含子牌组）里 RWKV 排队的复习卡此刻的情况；没有这类卡时为 null。
  final SrsRwkvNow? rwkvNow;

  /// 有没有按到期日排队、会进 [forecast] 的卡。
  final bool hasDueDateCards;

  /// 详情面板画出来的全部数（按值比较用：没变就不重画）。
  List<Object?> get figures => <Object?>[
    newCards,
    matureCards,
    forecast,
    retention,
    reviewsRecent,
    desiredRetention,
    _rwkvFigures(rwkvNow),
    hasDueDateCards,
  ];

  /// 要不要画 [forecast]（[srsHomeShowsForecast]）。
  bool get showsForecast =>
      srsHomeShowsForecast(hasDueDateCards: hasDueDateCards, rwkv: rwkvNow);

  /// 明天到期张数（[srsHomeDueTomorrow]）。
  int? get dueTomorrow =>
      srsHomeDueTomorrow(shows: showsForecast, forecast: forecast);
}

/// 到期日预测要不要画：只有 RWKV 排队的复习卡时不画——它们没有到期日、不进预测，画出来只是一张空图（统计页
/// 同一判据：`srs_statistics_page.dart` 遇到纯 RWKV 范围时把未来到期换成「RWKV 此刻」）。
bool srsHomeShowsForecast({
  required bool hasDueDateCards,
  required SrsRwkvNow? rwkv,
}) => hasDueDateCards || rwkv == null;

/// 「明天 N 张」的 N：不画到期日预测的范围（[srsHomeShowsForecast]，那时 [forecast] 是一串 0，不代表明天没有卡）与没有
/// 预测数据时为 null。界面写明天张数一律取它，不自己读 [forecast]。
int? srsHomeDueTomorrow({required bool shows, required List<int> forecast}) =>
    shows && forecast.length > 1 ? forecast[1] : null;

List<Object?>? _rwkvFigures(SrsRwkvNow? r) => r == null
    ? null
    : <Object?>[r.total, r.due, r.near, r.dailyAverage, r.ahead, r.recallBins];

/// 首页统计快照。
class SrsHomeStats {
  SrsHomeStats({
    required this.doneToday,
    required this.averageMsPerCard,
    required this.streak,
    this.longestStreak = 0,
    this.today = 0,
    this.countsByDay = const <int, int>{},
    this.forecast = const <int>[],
    this.doneTodayByDeck = const <String, int>{},
    this.rwkvNow,
    this.hasDueDateCards = true,
    this.desiredRetention,
    SrsStatsLoad? load,
  }) : _load = load;

  /// 今天已经评过分的次数（同一张卡重复学习按次数计，与统计页「今天」同口径）。
  final int doneToday;

  /// 最近 [recentDays] 天平均每次评分的用时（毫秒）；没有复习记录时为 0。
  final double averageMsPerCard;

  /// 截至今天的连续学习天数。
  final int streak;

  /// 历史最长连续学习天数。
  final int longestStreak;

  /// 统计日序号（热力图的最右一天）。
  final int today;

  /// 日序号 → 复习次数（热力图）。
  final Map<int, int> countsByDay;

  /// 全库未来 [kSrsHomeForecastDays] 天逐日到期（第 0 天含已逾期）。
  final List<int> forecast;

  /// 截至今天最近 [days] 天（含今天，旧 → 新）逐日复习次数；没有记录的日子为 0。
  List<int> recentCounts([int days = kSrsHomeForecastDays]) => <int>[
    for (int d = today - days + 1; d <= today; d++) countsByDay[d] ?? 0,
  ];

  /// 有复习记录的天数（[countsByDay] 是全部历史，不限范围）。
  int get studiedDays => countsByDay.values.where((int n) => n > 0).length;

  /// 全部历史的复习次数。
  int get totalReviews =>
      countsByDay.values.fold<int>(0, (int sum, int n) => sum + n);

  /// 牌组 id（卡片直接所在的牌组，不含子牌组）→ 今天的复习次数。
  final Map<String, int> doneTodayByDeck;

  /// 全库 RWKV 排队的复习卡此刻的情况（含「停在这里的话」与回忆率分布）；没有这类卡时为 null。
  final SrsRwkvNow? rwkvNow;

  /// 全库有没有按到期日排队、会进 [forecast] 的卡。
  final bool hasDueDateCards;

  /// 全库目标保留率（牌组设置的平均）；没有卡时为 null。
  final double? desiredRetention;

  /// 要不要画全库的 [forecast]（[srsHomeShowsForecast]）。
  bool get showsForecast =>
      srsHomeShowsForecast(hasDueDateCards: hasDueDateCards, rwkv: rwkvNow);

  /// 全库明天到期张数（[srsHomeDueTomorrow]）。
  int? get dueTomorrow =>
      srsHomeDueTomorrow(shows: showsForecast, forecast: forecast);

  /// 今日计划 / 连续天数与热力图画出来的数：只随复习变（按值比较用：每次写入都换一份快照，数没变的卡不重画）。
  List<Object?> get reviewFigures => <Object?>[
    doneToday,
    averageMsPerCard,
    streak,
    longestStreak,
    today,
    countsByDay,
  ];

  /// 全库到期预测 / 「RWKV 此刻」画出来的数（同 [reviewFigures] 的用法）。
  List<Object?> get dueFigures => <Object?>[
    today,
    forecast,
    _rwkvFigures(rwkvNow),
    hasDueDateCards,
    desiredRetention,
  ];

  /// 这次装载的统计口径：详情面板按牌组向内核要子集用；测试直接构造时可为 null。
  final SrsStatsLoad? _load;

  final Map<String, Future<SrsHomeDeckDetail>> _details =
      <String, Future<SrsHomeDeckDetail>>{};

  /// 估算平均用时所看的天数。
  static const int recentDays = 14;

  /// 剩余 [remaining] 张大约要几分钟；没有用时数据时返回 null（界面不显示）。
  int? minutesFor(int remaining) {
    if (remaining <= 0 || averageMsPerCard <= 0) return null;
    final int minutes = (remaining * averageMsPerCard / 60000).ceil();
    return minutes < 1 ? 1 : minutes;
  }

  /// 今天的完成度（0..1）：已复习 ÷（已复习 + 剩余）。两者都是 0 时视为完成。
  double progressWith(int remaining) =>
      srsTodayProgress(done: doneToday, remaining: remaining) ?? 1;

  /// [deckIds]（一个牌组连同全部子牌组）今天一共复习了几次。
  int doneTodayIn(Set<String> deckIds) {
    int sum = 0;
    for (final String id in deckIds) {
      sum += doneTodayByDeck[id] ?? 0;
    }
    return sum;
  }

  /// [deckIds]（一个牌组连同全部子牌组）的详情。按 [cacheKey]（通常是牌组 id）记住：
  /// 同一份快照里切回已看过的牌组不再重算。没有装载时返回 null。
  Future<SrsHomeDeckDetail>? detailFor(String cacheKey, Set<String> deckIds) {
    final SrsStatsLoad? load = _load;
    if (load == null) return null;
    return _details[cacheKey] ??= srsHomeDeckDetailOf(load, deckIds);
  }
}

/// 今天的完成度：已复习 ÷（已复习 + 剩余）；两者都是 0（今天这里没事做）时为 null。
///
/// 复习次数与剩余张数口径不同（同一张卡学两次算两次），与统计页「今天」一致；首页的
/// 今日计划条与每个牌组行的细进度条都用这个口径。
double? srsTodayProgress({required int done, required int remaining}) {
  final int total = done + remaining;
  if (total <= 0) return null;
  return done / total;
}

/// 到期预测折成首页的逐日柱：已逾期的卡今天就该复习，并进第 0 天（统计页把逾期单列一根，
/// 首页小图不单列）。
List<int> srsHomeForecastOf(SrsFutureDue due) => <int>[
  for (int i = 0; i < due.perDay.length; i++)
    i == 0 ? due.perDay[0] + due.overdue : due.perDay[i],
];

/// 一个牌组（[deckIds] = 它与全部子牌组）的详情：内核按这些牌组里的卡出一份统计。
Future<SrsHomeDeckDetail> srsHomeDeckDetailOf(
  SrsStatsLoad load,
  Set<String> deckIds,
) async {
  final SrsStatsReport r = await load.report(
    decks: deckIds,
    futureDays: kSrsHomeForecastDays,
    windows: const <String, SrsStatsWindow>{
      _kRecent: SrsStatsWindow.last(kSrsHomeRetentionDays),
    },
  );
  final SrsStatsWindowResult recent = r.windows[_kRecent]!;
  return SrsHomeDeckDetail(
    newCards: r.cardCounts.newCards,
    matureCards: r.cardCounts.mature,
    forecast: srsHomeForecastOf(r.future),
    retention: recent.retention.rate,
    reviewsRecent: recent.totals.count,
    desiredRetention: r.desiredRetention,
    rwkvNow: r.rwkvNow,
    hasDueDateCards: r.hasDueDateCards,
  );
}

const String _kRecent = 'recent';

/// 首页要的那份统计（全库）：今天、最近 [SrsHomeStats.recentDays] 天、未来 [kSrsHomeForecastDays] 天。
Future<SrsStatsReport> srsHomeReportOf(SrsStatsLoad load) => load.report(
  futureDays: kSrsHomeForecastDays,
  windows: const <String, SrsStatsWindow>{
    _kRecent: SrsStatsWindow.last(SrsHomeStats.recentDays),
  },
);

/// 从统计结果里取首页要的数（纯函数，[r] 是 [srsHomeReportOf] 的结果）。
SrsHomeStats srsHomeStatsOf(SrsStatsReport r, {SrsStatsLoad? load}) =>
    SrsHomeStats(
      doneToday: r.todayStats.count,
      averageMsPerCard: r.windows[_kRecent]!.totals.averageMsPerCard,
      streak: r.streak.current,
      longestStreak: r.streak.longest,
      today: r.today,
      countsByDay: r.countsByDay,
      forecast: srsHomeForecastOf(r.future),
      doneTodayByDeck: r.todayByDeck,
      rwkvNow: r.rwkvNow,
      hasDueDateCards: r.hasDueDateCards,
      desiredRetention: r.desiredRetention,
      load: load,
    );

/// 首页统计：随 [srsStatsRevisionProvider] 重读（复习数据变了就跳，见 `SrsStoreChangeFeed`）。
///
/// 顺带备好日期本地化数据：首页图表的星期 / 日期标签按当前语言格式化。
final FutureProvider<SrsHomeStats?> srsHomeStatsProvider =
    FutureProvider<SrsHomeStats?>((Ref ref) async {
      ref.watch(srsStatsRevisionProvider);
      SrsOpLedger.mark('home_stats');
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      if (store == null) return null;
      // 首页显示「停在这里的话」：RWKV 卡多按几个将来时刻打分。
      final SrsStatsLoad load = await loadSrsStats(store, rwkvAhead: true);
      final SrsStatsReport report = await srsHomeReportOf(load);
      await initializeDateFormatting();
      return srsHomeStatsOf(report, load: load);
    });
