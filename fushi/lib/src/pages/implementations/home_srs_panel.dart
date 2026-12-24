/// 首页「复习」小组件（[HomeWidgetKind.srsReview]）。
///
/// 今天还剩的张数大字（2×1 再挂新卡 / 学习中 / 到期三色计数与「开始复习」）；点块本身
/// 进牌组列表（复习 tab）。今天没有待复习的卡时换成一行「今日已完成」。宽网格的 2×1
/// 再挂今天已做的复习（张数 · 用时 · 正确率，[srsTodayReviewSummaryProvider]，与复习
/// 统计页「今天」同口径；4mY-bG0T96）。计数直接读牌组列表同一个 provider
/// （[srsDeckListProvider]）的顶层行之和，口径与牌组列表逐字相同，不另算一套；写操作 /
/// 制卡 / 同步都经库的变更流（`SrsStoreChangeFeed`）让它重读。
///
/// 计数异步加载：数据回来前挂骨架；格子尺寸由网格决定，首页首帧不等数据库、也不跳布局。
library;

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/pages/implementations/home_widget_rows.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';

import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart'
    show formatStatTime;
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/srs/srs_due_eta.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart'
    show FushiSkeleton, FushiSkeletonShimmer;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart'
    show FushiButtonMetrics, FushiButtonSize;
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 首页此刻是否真被看着（首页 dashboard 按 TickerMode 写入：所在 tab 隐藏、或被别的页面盖住时为 false）。
final StateProvider<bool> homeSrsLiveProvider = StateProvider<bool>(
  (Ref ref) => true,
);

/// 首页用的牌组列表：首页看得见时订阅 [srsDeckListProvider]（写操作 / 制卡 / 同步后重读）；看不见时只取当前
/// 已有的值、不订阅——没人订阅时 [srsDeckListProvider] 不重算，用户在阅读器里制卡、后台同步收数据都不会让
/// 看不见的首页在 UI isolate 上重扫一遍全部卡片。回到首页重新订阅，脏了就重算一次。
///
/// autoDispose：首页卸载后必须整个撤掉——留着的派生 provider 在 Riverpod 里仍算上游的听众，每次写库都会让
/// 上游继续重算。本文件的派生 provider 同此。
final AutoDisposeProvider<AsyncValue<SrsDeckListData?>>
homeSrsDeckListProvider = Provider.autoDispose<AsyncValue<SrsDeckListData?>>(
  (Ref ref) => ref.watch(homeSrsLiveProvider)
      ? ref.watch(srsDeckListProvider)
      : ref.read(srsDeckListProvider),
);

/// 今天已做的复习（[SrsDbStore.todayReviewSummary]，与复习统计页「今天」同口径）；写操作 / 作答 / 同步
/// 都经 [srsStatsRevisionProvider] 让它重读。没有复习库时为 null。
final FutureProvider<SrsTodayReviewSummary?> srsTodayReviewSummaryProvider =
    FutureProvider<SrsTodayReviewSummary?>((Ref ref) async {
      ref.watch(srsStatsRevisionProvider);
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      return store?.todayReviewSummary();
    });

/// 首页用的每卡期望用时（[srsDueCostProvider]，「做完还要多久」）：与 [homeSrsDeckListProvider] 同一条订阅规则。
final AutoDisposeProvider<AsyncValue<SrsDueCosts?>> homeSrsDueCostProvider =
    Provider.autoDispose<AsyncValue<SrsDueCosts?>>(
      (Ref ref) => ref.watch(homeSrsLiveProvider)
          ? ref.watch(srsDueCostProvider)
          : ref.read(srsDueCostProvider),
    );

/// 首页用的「今日」复习汇总：与 [homeSrsDeckListProvider] 同一条订阅规则（首页看不见时不订阅、不重算）。
final AutoDisposeProvider<AsyncValue<SrsTodayReviewSummary?>>
homeSrsTodayReviewsProvider =
    Provider.autoDispose<AsyncValue<SrsTodayReviewSummary?>>(
      (Ref ref) => ref.watch(homeSrsLiveProvider)
          ? ref.watch(srsTodayReviewSummaryProvider)
          : ref.read(srsTodayReviewSummaryProvider),
    );

/// 首页目标用的复习统计（[srsHomeStatsProvider]）：与 [homeSrsDeckListProvider] 同一条订阅规则。
final AutoDisposeProvider<AsyncValue<SrsHomeStats?>> homeSrsStatsProvider =
    Provider.autoDispose<AsyncValue<SrsHomeStats?>>(
      (Ref ref) => ref.watch(homeSrsLiveProvider)
          ? ref.watch(srsHomeStatsProvider)
          : ref.read(srsHomeStatsProvider),
    );

/// 首页复习条「今日」一行的文字：已复习张数 · 用时，有复习时再加正确率（与统计页今天一节同口径）。
/// 「N 张」类已译计数文案（如 `srs_home_deck_cards`）拆出排在大数字后面的小单位：
/// 文案以 [number] 开头时取其余部分（「84 张」→「张」、「84 cards」→「cards」）；
/// 数字不在开头（俄语「Карт: 84」这类单位前置的语言）时返回 null，大字只画数字，
/// 完整文案由调用点放进读屏标签。复用已有译文，不另立一份未翻译的单位 key。
String? homePosterUnitOf(String counted, String number) {
  if (!counted.startsWith(number)) return null;
  final String rest = counted.substring(number.length).trim();
  return rest.isEmpty ? null : rest;
}

///
/// 两行（设计稿 11-20 #12：一行装不下时末尾的「正确率」被省略号吃掉）：第一行
/// 「今日已复习 N 张 · N 分钟」，有复习时第二行「正确率 N%」。
String homeSrsTodayLine(SrsTodayReviewSummary s) {
  final String time = s.durationMs < 60000
      ? t.srs_stats_seconds(n: (s.durationMs / 1000).round())
      : formatStatTime(s.durationMs);
  final double? rate = s.correctRate;
  return <String>[
    t.home_srs_panel_today(count: s.count, time: time),
    if (rate != null) '${t.srs_stats_today_correct} ${(rate * 100).round()}%',
  ].join('\n');
}

/// 旧首页可选面板「自动」档的判据（纯函数）：挖词目标 = Fushi 复习，或库里已有复习卡。
/// 卡数还在加载（null）时按否。
///
/// 只用于迁移：用户从没编辑过首页布局时，按它决定默认模板里放不放「复习」
/// （[migrateHomeWidgetLayout]）；组件放上首页后常驻，不再按它整块消失。
bool homeSrsAutoDefault({
  required bool miningToReview,
  required int? totalCards,
}) => miningToReview || (totalCards != null && totalCards > 0);

/// [homeSrsAutoDefault] 的 Riverpod 装配。复习模块关着时为 false（不建任何 SRS 状态）；
/// 挖词目标是复习时不读卡数。只在首页布局要现算迁移时订阅。
final AutoDisposeProvider<bool> homeSrsAutoDefaultProvider =
    Provider.autoDispose<bool>((AutoDisposeRef<bool> ref) {
      if (!ref.watch(srsModuleEnabledProvider)) return false;
      final bool miningToReview = ref
          .watch(miningDestinationProvider)
          .reviewsInFushi;
      if (miningToReview) return true;
      return homeSrsAutoDefault(
        miningToReview: false,
        totalCards: ref.watch(
          homeSrsDeckListProvider.select(
            (AsyncValue<SrsDeckListData?> d) => d.valueOrNull?.totalCards,
          ),
        ),
      );
    });

/// 首页「复习」小组件（[HomeWidgetKind.srsReview]，1×1 · 2×1）。可不可用由首页按
/// 复习模块开关决定；本 widget 只管画。
///
/// 按格子的实际宽高排版（[homeWidgetIsWide] / [homeWidgetIsDense]）：
/// - 窄格：今天还剩的张数大字；高度够时再挂「开始复习」。
/// - 宽而高的格子（两行以上）：头部大字 + 「开始复习」，下面三格计数、各牌组一行
///   （点了直接复习那个牌组），底下今日已复习。
/// - 宽格：大字 + 新卡 / 学习中 / 到期三色计数 + 「开始复习」，不矮时再挂今日
///   已复习一行（张数 · 用时 · 正确率）。
///
/// 今天没有待复习的卡时收成一行「今日已完成」；计数加载中挂骨架。点块本身进牌组
/// 列表（复习 tab）。
class HomeSrsPanel extends ConsumerWidget {
  const HomeSrsPanel({
    super.key,
    required this.onOpenDecks,
    required this.onStartReview,
  });

  /// 点块本身：进牌组列表。
  final VoidCallback onOpenDecks;

  /// 点「开始复习」：直接复习这个牌组（[SrsDeckListData.firstRootWithWork]）。
  final void Function(SrsDeckSummary deck) onStartReview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SrsDeckListData? data = ref
        .watch(homeSrsDeckListProvider)
        .valueOrNull;
    final SrsDeckSummary? target = data?.firstRootWithWork;
    final SrsTodayReviewSummary? today = ref
        .watch(homeSrsTodayReviewsProvider)
        .valueOrNull;
    final SrsDueCosts? cost = ref.watch(homeSrsDueCostProvider).valueOrNull;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final bool dense = homeWidgetIsDense(c.maxHeight);
        return HomeWidgetFrame(
          key: const ValueKey<String>('home-srs-panel'),
          tapKey: const ValueKey<String>('home-srs-panel-open'),
          title: t.nav_srs,
          icon: FushiIcons.repeat,
          dense: dense,
          // 拍板 2026-12-24（pr5496-look 选 a）：复习卡保留主题色铺底。
          tinted: true,
          onTap: onOpenDecks,
          child: _HomeSrsBody(
            data: data,
            target: target,
            today: today,
            cost: cost,
            wide: homeWidgetIsWide(c.maxWidth),
            dense: dense,
            onStartReview: onStartReview,
          ),
        );
      },
    );
  }
}

/// 高格里列哪些牌组：顶层牌组（只有一个顶层时连它的下一层子牌组），今天有卡要做的
/// 排前面，其余保持牌组列表的顺序；空的默认牌组照牌组列表不显示。
List<SrsDeckSummary> homeSrsDeckRows(
  List<SrsDeckSummary> decks, {
  required String defaultDeckId,
}) {
  final List<SrsDeckSummary> visible = srsVisibleDecks(
    decks,
    defaultDeckId: defaultDeckId,
  );
  final int depth = visible.where((SrsDeckSummary d) => d.depth == 0).length > 1
      ? 0
      : 1;
  bool work(SrsDeckSummary d) =>
      d.newCount + d.learnCount + d.reviewCount > 0 || d.rwkvPending;
  final List<SrsDeckSummary> rows = <SrsDeckSummary>[
    for (final SrsDeckSummary d in visible)
      if (d.depth <= depth) d,
  ];
  return <SrsDeckSummary>[
    ...rows.where(work),
    ...rows.where((SrsDeckSummary d) => !work(d)),
  ];
}

/// 高格（两行以上的宽格）各段的高度（默认字号）。
const double _kSrsHeadHeight = 52;
const double _kSrsFootHeight = 18;
const double _kSrsGap = 10;

/// 窄高格里「新卡 12」一行的高度（默认字号）。
const double _kSrsNarrowRow = 26;

class _HomeSrsBody extends StatelessWidget {
  const _HomeSrsBody({
    required this.data,
    required this.target,
    required this.today,
    required this.cost,
    required this.wide,
    required this.dense,
    required this.onStartReview,
  });

  final SrsDeckListData? data;
  final SrsDeckSummary? target;
  final SrsTodayReviewSummary? today;

  /// 每卡期望用时（整体 + 每个顶层牌组）；null = 还没读到 / 没有复习库，不画「做完还要多久」。
  final SrsDueCosts? cost;

  /// 宽格（有横向余量放计数与按钮）。
  final bool wide;
  final bool dense;
  final void Function(SrsDeckSummary deck) onStartReview;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final SrsDeckListData? d = data;
      final double scale = MediaQuery.textScalerOf(context).scale(1);
      final double fixed = (_kSrsHeadHeight + _kSrsFootHeight) * scale;
      final double row = kHomeWidgetRowMin * scale;
      if (!wide || d == null || box.maxHeight < fixed + _kSrsGap * 2 + row) {
        return _compact(context, tall: false);
      }
      final double stats = HomeWidgetStat.extent * scale;
      final List<SrsDeckSummary> decks = homeSrsDeckRows(
        d.decks,
        defaultDeckId: d.store.defaultDeckId,
      );
      // 三格大计数不挤掉牌组：至少还放得下两行才画，否则计数并进头部那一行。
      final bool showStats =
          box.maxHeight >=
          fixed + _kSrsGap * 3 + row * math.min(2, decks.length) + stats;
      final ({Color fresh, Color learn, Color review}) colors = srsCountColors(
        context,
      );
      final HomeWidgetStyle style = HomeWidgetStyle.of(context);
      final SrsTodayReviewSummary? s = today;
      final SrsReviewCell review = SrsReviewCell.ofRoots(d.decks);
      Widget stat(int n, String label, Color color, {String? value}) =>
          Expanded(
            child: HomeWidgetStat(
              value: value ?? '$n',
              label: label,
              color: n == 0 ? style.muted : color,
            ),
          );
      return Column(
        key: const ValueKey<String>('home-srs-panel-tall'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: _kSrsHeadHeight * scale,
            child: _compact(context, tall: true, counts: !showStats),
          ),
          const SizedBox(height: _kSrsGap),
          if (showStats) ...<Widget>[
            SizedBox(
              height: stats,
              child: Row(
                key: const ValueKey<String>('home-srs-panel-stats'),
                children: <Widget>[
                  stat(d.todayNew, t.srs_count_new, colors.fresh),
                  stat(d.todayLearn, t.srs_count_learn, colors.learn),
                  if (d.rwkvPending)
                    Expanded(
                      child: HomeWidgetStat(
                        value: '…',
                        label: t.srs_count_review,
                      ),
                    )
                  else
                    stat(
                      d.todayReview,
                      t.srs_count_review,
                      colors.review,
                      value: review.mark(d.todayReview),
                    ),
                ],
              ),
            ),
            const SizedBox(height: _kSrsGap),
          ],
          Expanded(
            child: HomeWidgetRowList(
              key: const ValueKey<String>('home-srs-panel-decks'),
              count: decks.length,
              rowBuilder: (BuildContext context, int i, double height) {
                final SrsDeckSummary deck = decks[i];
                final bool work =
                    deck.newCount + deck.learnCount + deck.reviewCount > 0 ||
                    deck.rwkvPending;
                return HomeWidgetRow(
                  key: ValueKey<String>('home-srs-panel-deck/${deck.deck.id}'),
                  title: deck.fullName.split('::').last,
                  onTap: work ? () => onStartReview(deck) : null,
                  trailing: SrsCountTriple(
                    newCount: deck.newCount,
                    learnCount: deck.learnCount,
                    reviewCount: deck.reviewCount,
                    reviewPending: deck.rwkvPending,
                    reviewMinutesLeft: deck.reviewMinutesLeft,
                    reviewEstimated: SrsReviewCell.ofDeck(deck).estimated,
                    reviewEligible: deck.reviewEligible,
                    dense: true,
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: _kSrsGap),
          SizedBox(
            height: _kSrsFootHeight * scale,
            child: s == null
                ? null
                : Text(
                    homeSrsTodayLine(s).replaceAll('\n', ' · '),
                    key: const ValueKey<String>('home-srs-panel-today'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.fushiType.bodySmall.copyWith(
                      color: style.muted,
                    ),
                  ),
          ),
        ],
      );
    },
  );

  /// 大字 + 按钮（矮格 / 窄格的全部内容）；[tall] = 只当高格的头部，「今日」
  /// 一行由高格自己画；[counts] = 大字旁带新卡 / 学习中 / 到期。
  Widget _compact(
    BuildContext context, {
    required bool tall,
    bool counts = true,
  }) {
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    final TextStyle base =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final TextStyle caption = context.fushiType.bodySmall.copyWith(
      color: style.muted,
    );
    final SrsDeckListData? d = data;
    final Duration swap = fushiMotionDuration(context, FushiMotion.short);

    final Widget content;
    if (d == null) {
      content = const FushiSkeletonShimmer(
        key: ValueKey<String>('home-srs-panel-skeleton'),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: FushiSkeleton(width: 84, height: 24),
        ),
      );
    } else if (!d.hasWorkToday && !d.rwkvPending) {
      final SrsReviewCell review = SrsReviewCell.ofRoots(d.decks);
      final Widget done = Row(
        key: const ValueKey<String>('done'),
        spacing: 6,
        children: <Widget>[
          FushiIcon(FushiIcons.check, size: 18, color: style.accent),
          Expanded(
            child: Text(
              review.emptyTitle(t.home_srs_panel_done),
              key: const ValueKey<String>('home-srs-panel-done'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: base.copyWith(
                fontWeight: FontWeight.w600,
                color: style.foreground,
              ),
            ),
          ),
        ],
      );
      // 归零的原因（上限用完 / 都高于目标）格子里放不下整句，挂在提示与读屏上。
      final String? note = review.note;
      content = note == null
          ? done
          : FushiTooltip(
              key: const ValueKey<String>('done-note'),
              message: note,
              child: done,
            );
    } else {
      final SrsReviewCell review = SrsReviewCell.ofRoots(d.decks);
      final int remaining = d.todayNew + d.todayLearn + d.todayReview;
      final String plain = t.srs_home_deck_cards(n: remaining);
      // 含 RWKV 牌组的卡时总数也是估计：大字前加「≈」，读屏写「（估计）」。
      final String counted = review.describe(plain);
      final String value = review.mark(remaining);
      final SrsDueCosts? c = cost;
      // RWKV 还没给出到期数（rwkvPending）时复习数不全，估出来的用时会偏少：不估算。
      final ({String short, String long})? etaText =
          c == null || remaining == 0 || d.rwkvPending
          ? null
          // 每个顶层牌组的计数乘它自己的每卡用时（慢牌组与快牌组分开），和就是 [remaining] 张的用时。
          : formatSrsDueEta(c.etaFor(d.decks));
      final Widget? eta = etaText == null
          ? null
          : _HomeSrsEta(
              text: t.srs_due_eta_to_finish(eta: etaText.long),
              style: caption,
              color: style.muted,
            );
      final String? unit = homePosterUnitOf(plain, '$remaining');
      final Widget figure = Semantics(
        key: const ValueKey<String>('home-srs-panel-remaining'),
        label: counted,
        excludeSemantics: true,
        child: HomeWidgetFigure(value: value, unit: unit),
      );
      // 窄格放不下「做完还要多久」那一行时，把短写法并进大字后的单位（「张 · 12分」），不整个丢掉。
      final Widget? figureWithEta = etaText == null
          ? null
          : Semantics(
              key: const ValueKey<String>('home-srs-panel-remaining'),
              label: '$counted, ${t.srs_due_eta_to_finish(eta: etaText.long)}',
              excludeSemantics: true,
              child: HomeWidgetFigure(
                value: value,
                unit: <String>[?unit, etaText.short].join(' · '),
              ),
            );
      final SrsDeckSummary? go = target;
      final Widget? start = go == null || dense
          ? null
          : FushiPressScale(
              child: HomeCapsuleButton(
                key: const ValueKey<String>('home-srs-panel-start'),
                label: t.home_srs_panel_start,
                onPressed: () => onStartReview(go),
              ),
            );
      if (!wide) {
        // 「格子不矮时再挂开始复习」按真实可用高度判：宽网格最矮档（行高夹到 104）
        // 的 1×1 放不下大字 + 按钮，只放大字（大字至少留一个按钮高）。
        final double buttonHeight = FushiButtonMetrics.of(
          FushiButtonSize.xs,
        ).height;
        content = LayoutBuilder(
          key: const ValueKey<String>('counts'),
          builder: (BuildContext context, BoxConstraints c) {
            final bool fits = c.maxHeight >= buttonHeight * 2;
            // 「做完还要多久」排在按钮之后：按钮之外还剩一行说明文字的高度才挂。
            final double etaHeight =
                MediaQuery.textScalerOf(context).scale(caption.fontSize ?? 12) *
                (caption.height ?? 1.34);
            final bool etaFits =
                c.maxHeight >=
                buttonHeight * (start == null ? 1 : 2) + etaHeight;
            // 再高就把新卡 / 学习中 / 到期摆在大字与按钮之间：够三行时一行一个，
            // 否则三个数排成一行。
            final double scale = MediaQuery.textScalerOf(context).scale(1);
            final double left =
                c.maxHeight -
                44 * scale -
                (eta == null ? 0 : etaHeight) -
                (start == null ? 0 : buttonHeight);
            final Widget? counts = left >= 3 * _kSrsNarrowRow * scale + 12
                ? _HomeSrsNarrowCounts(data: d, review: review)
                : left >= 24 * scale
                ? SrsCountTriple(
                    key: const ValueKey<String>('home-srs-panel-counts'),
                    newCount: d.todayNew,
                    learnCount: d.todayLearn,
                    reviewCount: d.todayReview,
                    reviewPending: d.rwkvPending,
                    reviewEstimated: review.estimated,
                    reviewEligible: review.eligible,
                    dense: true,
                    tight: true,
                  )
                : null;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Flexible(
                  child: etaFits || figureWithEta == null
                      ? figure
                      : figureWithEta,
                ),
                if (etaFits) ?eta,
                ?counts,
                if (fits) ?start,
              ],
            );
          },
        );
      } else {
        // 新 / 学习中 / 到期三个计数与大字同一行（设计稿 11-20 #12），省出的一行给
        // 下面两行的「今日已复习 · 正确率」。放不下时整组等比缩小，不出省略号。
        content = Row(
          key: const ValueKey<String>('counts'),
          spacing: 10,
          children: <Widget>[
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: <Widget>[
                    if (eta == null)
                      figure
                    else
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[figure, eta],
                      ),
                    if (counts)
                      SrsCountTriple(
                        key: const ValueKey<String>('home-srs-panel-counts'),
                        newCount: d.todayNew,
                        learnCount: d.todayLearn,
                        reviewCount: d.todayReview,
                        reviewPending: d.rwkvPending,
                        reviewEstimated: review.estimated,
                        reviewEligible: review.eligible,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ),
            ?start,
          ],
        );
      }
    }
    final SrsTodayReviewSummary? s = today;
    // 先按单行字号走 textScaler.scale，再乘行高与行数（避免非线性 TextScaler 对
    // 乘积整体缩放偏小）；同时按可用高度阶梯门控底部汇总（2 行 → 1 行 → 隐藏），
    // 保证 1.0x 2×1 格照常显示两行，矮格大字号下主数字与「开始复习」按钮不被挤没。
    final double oneLineHeight =
        (MediaQuery.textScalerOf(context).scale(caption.fontSize ?? 12) *
                (caption.height ?? 1.34))
            .ceilToDouble();
    final double twoLineHeight = oneLineHeight * 2;
    const double minPrimaryHeight = 20;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final int summaryLines;
        if (!wide || dense || tall) {
          summaryLines = 0;
        } else if (!box.maxHeight.isFinite ||
            box.maxHeight >= minPrimaryHeight + twoLineHeight) {
          summaryLines = 2;
        } else if (box.maxHeight >= minPrimaryHeight + oneLineHeight) {
          summaryLines = 1;
        } else {
          summaryLines = 0;
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: AnimatedSwitcher(
                duration: swap,
                switchInCurve: FushiMotion.enter,
                switchOutCurve: FushiMotion.exit,
                layoutBuilder: (Widget? current, List<Widget> previous) =>
                    Stack(
                      alignment: AlignmentDirectional.centerStart,
                      children: <Widget>[...previous, ?current],
                    ),
                child: content,
              ),
            ),
            if (summaryLines > 0)
              SizedBox(
                // 固定行高：骨架与加载完、有没有正确率都同一高度，不跳布局。
                height: summaryLines == 2 ? twoLineHeight : oneLineHeight,
                child: s == null
                    ? const FushiSkeletonShimmer(
                        key: ValueKey<String>('home-srs-today-skeleton'),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: FushiSkeleton(width: 140, height: 10),
                        ),
                      )
                    : Align(
                        alignment: AlignmentDirectional.bottomStart,
                        child: Text(
                          homeSrsTodayLine(s),
                          key: const ValueKey<String>('home-srs-panel-today'),
                          maxLines: summaryLines,
                          overflow: TextOverflow.ellipsis,
                          style: caption,
                        ),
                      ),
              ),
          ],
        );
      },
    );
  }
}

/// 窄高格（1 列 × 2 行）的三行计数：说明在起始侧、数字在结束侧。
class _HomeSrsNarrowCounts extends StatelessWidget {
  const _HomeSrsNarrowCounts({required this.data, required this.review});

  final SrsDeckListData data;
  final SrsReviewCell review;

  @override
  Widget build(BuildContext context) {
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    final FushiTypography type = context.fushiType;
    final ({Color fresh, Color learn, Color review}) colors = srsCountColors(
      context,
    );
    Widget row(String label, String value, Color color) => SizedBox(
      height: MediaQuery.textScalerOf(context).scale(_kSrsNarrowRow),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall.copyWith(color: style.muted),
            ),
          ),
          Text(
            value,
            style: type.bodyMedium.copyWith(
              fontWeight: FontWeight.w700,
              color: value == '0' ? style.muted : color,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
    return MergeSemantics(
      child: Column(
        key: const ValueKey<String>('home-srs-panel-stats'),
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          row(t.srs_count_new, '${data.todayNew}', colors.fresh),
          row(t.srs_count_learn, '${data.todayLearn}', colors.learn),
          row(
            t.srs_count_review,
            data.rwkvPending ? '…' : review.mark(data.todayReview),
            colors.review,
          ),
        ],
      ),
    );
  }
}

/// 「约 12 分钟可做完」一行：小钟 + 说明文字（内容层，与设计系统无关）。一段 [Text.rich]、不用弹性子项：宽格里它在
/// [FittedBox] 的不限宽行里，窄格里在定宽列里，两处都按一行省略。
class _HomeSrsEta extends StatelessWidget {
  const _HomeSrsEta({
    required this.text,
    required this.style,
    required this.color,
  });

  final String text;
  final TextStyle style;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      key: const ValueKey<String>('home-srs-panel-eta'),
      TextSpan(
        children: <InlineSpan>[
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 4),
              child: FushiIcon(FushiIcons.schedule, size: 14, color: color),
            ),
          ),
          TextSpan(text: text),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}
