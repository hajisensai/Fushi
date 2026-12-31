part of 'srs_deck_list_page.dart';

// 复习首页的卡（用户 2026-12-25 定稿方案 A，仅 Fushi 外观；Apple 见 srs/apple/，墨水屏走 srs_deck_home.dart 的分段卡）：
//
// - 整页一种卡底（与首页组件同色），颜色只用来区分待复习 / 学习中 / 新词；
// - 左：今天剩余（[_SrsTodayCard]，「开始复习」挨着数字）→ 牌组表（srs_deck_table.dart）→ 选中牌组
//   （[_SrsDeckCard]，写明牌组名，不夹在树里）；右：前后一周（[_SrsWeekCard]）→ 学习记录（[_SrsRecordCard]）。

/// 正文宽于此值分左右两栏，否则一列排下来。
const double _kSrsHomeTwoColumnMin = 1080;

/// 内容限宽：超宽屏不把牌组行无限拉长。
const double _kSrsHomeCardsMaxWidth = 2160;

/// 卡与卡之间的距离。
const double _kSrsHomeCardGap = 16;

/// 卡的内边距。
const double _kSrsHomeCardPadding = 22;

TextStyle _srsHomeCaption(BuildContext context) =>
    context.fushiType.bodyMedium.copyWith(
      color: FushiRoleColors.of(context).secondaryLabel,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );

TextStyle _srsHomeTitle(BuildContext context) => context
    .fushiType
    .titleSmallEmphasized
    .copyWith(color: Theme.of(context).colorScheme.onSurface);

String _srsGrouped(int n) => NumberFormat.decimalPattern(
  LocaleSettings.currentLocale.languageTag,
).format(n);

/// 复习首页的一张卡：统一卡面 + 内边距。纯内容层。
class _SrsHomeCard extends StatelessWidget {
  const _SrsHomeCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => HomeAppleWidgetCard(
    padding: const EdgeInsets.all(_kSrsHomeCardPadding),
    child: child,
  );
}

/// 卡顶一行：左标题、右说明（放不下时说明折到第二行）。
class _SrsHomeCardHeader extends StatelessWidget {
  const _SrsHomeCardHeader({required this.title, this.trailing});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final String? more = trailing;
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: <Widget>[
          Text(title, style: _srsHomeTitle(context)),
          if (more != null) Text(more, style: _srsHomeCaption(context)),
        ],
      ),
    );
  }
}

/// 今天剩余：张数大字（估计值前加小字「约」）+「开始复习」+ 构成进度条与图例；没有剩余张数时换成状态大字（准备中
/// 仍可「开始复习」：复习页显示准备进度、就绪后自动出卡；全部完成则没有按钮）。
class _SrsTodayCard extends StatelessWidget {
  const _SrsTodayCard({
    required this.data,
    required this.stats,
    required this.review,
    required this.remaining,
    required this.pending,
    required this.title,
    required this.minutes,
    required this.target,
    required this.onReview,
  });

  final SrsDeckListData data;
  final SrsHomeStats? stats;

  /// 全部顶层牌组合计的到期一格。
  final SrsReviewCell review;
  final int remaining;
  final bool pending;

  /// 没有剩余时的大字（「准备中」/「今天全部完成」/ 归零的原因）；有剩余时为 null。
  final String? title;
  final int? minutes;

  /// 「开始复习」从哪个顶层牌组开始；null = 今天没有活。
  final SrsDeckSummary? target;
  final void Function(SrsDeckSummary deck) onReview;

  static const double _wideMin = 520;

  /// 宽屏张数一行的高度（系统字号 1 倍时）：字阶里最大的一档不够大，整行按这个高度放大。
  static const double _wideCountHeight = 84;

  @override
  Widget build(BuildContext context) => _SrsHomeCard(
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) =>
          _content(context, wide: box.maxWidth >= _wideMin),
    ),
  );

  /// 两种状态同一套排法：左边（窄屏在上）是状态大字或张数，「开始复习」有就排在右边（窄屏在最下面）。
  Widget _content(BuildContext context, {required bool wide}) {
    final TextStyle caption = _srsHomeCaption(context);
    final String? headline = title;
    final String? note = review.note;
    final Widget? noteLine = note == null
        ? null
        : Text(
            note,
            key: const ValueKey<String>('srs-home-today-review-note'),
            style: caption,
          );
    final Widget figure = headline == null
        ? _countFigure(context, wide: wide)
        : _statusFigure(context, headline: headline, noteLine: noteLine);

    final SrsDeckSummary? go = target;
    final int? about = minutes;
    // 只有一个牌组时「从哪个开始」没有信息量。
    final List<String> hints = <String>[
      if (go != null && data.decks.length > 1)
        t.srs_home_start_from(name: go.deck.name),
      if (about != null) t.srs_home_minutes(n: about),
    ];
    final Widget? start = go == null
        ? null
        : FushiPressScale(
            child: FushiFilledButton.icon(
              key: const ValueKey<String>('srs-home-start'),
              size: FushiButtonSize.m,
              onPressed: () => onReview(go),
              icon: const FushiIcon(FushiIcons.play),
              label: Text(t.srs_home_start),
            ),
          );
    final Widget? hint = hints.isEmpty
        ? null
        : Text(
            hints.join(' · '),
            textAlign: wide ? TextAlign.end : TextAlign.center,
            style: caption,
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 14,
      children: <Widget>[
        if (wide)
          Row(
            spacing: 24,
            children: <Widget>[
              Expanded(child: figure),
              if (start != null)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    spacing: 8,
                    children: <Widget>[start, ?hint],
                  ),
                ),
            ],
          )
        else
          figure,
        if (headline == null) ...<Widget>[..._breakdown(context), ?noteLine],
        if (!wide) ...<Widget>[?start, ?hint],
      ],
    );
  }

  /// 没有剩余张数时：状态大字（全部完成时前面打勾）+ 今天做了多少、明天多少。
  Widget _statusFigure(
    BuildContext context, {
    required String headline,
    required Widget? noteLine,
  }) {
    final int done = stats?.doneToday ?? 0;
    final bool allDone = remaining == 0 && !pending;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<String> facts = <String>[
      if (done > 0) t.srs_home_done_count(n: done),
      if (allDone)
        if (stats?.dueTomorrow case final int n)
          t.srs_home_forecast_tomorrow(n: n),
    ];
    return Row(
      spacing: 18,
      children: <Widget>[
        if (allDone)
          SizedBox.square(
            dimension: 56,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.primary,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: FushiIcon(
                  FushiIcons.check,
                  size: 30,
                  color: scheme.onPrimary,
                ),
              ),
            ),
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: <Widget>[
              Text(
                headline,
                key: const ValueKey<String>('srs-home-today-title'),
                style: context.fushiType.headlineSmallEmphasized.copyWith(
                  color: scheme.onSurface,
                ),
              ),
              if (facts.isNotEmpty)
                Text(facts.join(' · '), style: _srsHomeCaption(context)),
              ?noteLine,
            ],
          ),
        ),
      ],
    );
  }

  /// 剩余张数大字。宽屏把「约 N 张」整行（基线已对齐）按 [_wideCountHeight] 一起放大，两旁小字因此取小一档的
  /// 字阶，放大后与窄屏同大；放不下时整行缩小。
  Widget _countFigure(BuildContext context, {required bool wide}) {
    final FushiTypography type = context.fushiType;
    final TextStyle unit = (wide ? type.labelMedium : type.titleMedium)
        .copyWith(
          color: FushiRoleColors.of(context).secondaryLabel,
          fontWeight: FontWeight.w600,
        );
    final Widget line = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: wide ? 4 : 6,
      children: <Widget>[
        if (review.showsEstimate) Text(t.srs_home_count_approx, style: unit),
        Text(
          _srsGrouped(remaining),
          key: const ValueKey<String>('srs-home-today-count'),
          style: type.displayLarge.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
            height: 1.05,
            letterSpacing: wide ? -1.4 : -2,
            fontWeight: FontWeight.w800,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        Text(t.widget_settings_unit_cards, style: unit),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: <Widget>[
        Text(t.srs_home_left_today, style: _srsHomeCaption(context)),
        Semantics(
          label: review.describe(t.srs_home_deck_cards(n: remaining)),
          excludeSemantics: true,
          child: wide
              ? SizedBox(
                  height: MediaQuery.textScalerOf(
                    context,
                  ).scale(_wideCountHeight),
                  child: FittedBox(
                    alignment: AlignmentDirectional.centerStart,
                    child: line,
                  ),
                )
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: line,
                ),
        ),
      ],
    );
  }

  /// 剩余张数的构成：进度条 + 图例。
  List<Widget> _breakdown(BuildContext context) {
    final int done = stats?.doneToday ?? 0;
    final Color muted = FushiRoleColors.of(context).secondaryLabel;
    final ({Color fresh, Color learn, Color review}) colors = srsCountColors(
      context,
    );
    return <Widget>[
      _SrsTodayBar(
        done: done,
        review: data.todayReview,
        learn: data.todayLearn,
        fresh: data.todayNew,
        doneColor: muted,
        track: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.12),
        colors: colors,
        height: 14,
        remainingAlpha: 1,
      ),
      Wrap(
        spacing: 22,
        runSpacing: 6,
        children: <Widget>[
          if (data.todayReview > 0 || pending)
            _SrsDotLabel(
              color: colors.review,
              label: pending && data.todayReview == 0
                  ? t.srs_home_meta_pending
                  : t.srs_home_meta_due(n: _srsGrouped(data.todayReview)),
            ),
          if (data.todayLearn > 0)
            _SrsDotLabel(
              color: colors.learn,
              label: t.srs_home_meta_learning(n: data.todayLearn),
            ),
          if (data.todayNew > 0)
            _SrsDotLabel(
              color: colors.fresh,
              label: t.srs_home_meta_new(n: data.todayNew),
            ),
          _SrsDotLabel(
            color: muted,
            label: t.srs_home_done_count(n: done),
          ),
        ],
      ),
    ];
  }
}

/// 色点 + 文字（图例、窄屏行尾计数）。文字用正文色，身份只由色点带。
class _SrsDotLabel extends StatelessWidget {
  const _SrsDotLabel({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 7,
    children: <Widget>[
      SizedBox.square(
        dimension: 8,
        child: DecoratedBox(
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      ),
      Flexible(
        child: Text(
          label,
          style: context.fushiType.bodyMedium.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
            fontWeight: FontWeight.w600,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ),
    ],
  );
}

/// 前后一周：过去几天已复习（实心）+ 今天 + 接下来几天将到期（空心）。今天的积压不进图——它会把后面几天压成一条线。
/// 没有到期日预测的库（纯 RWKV，[SrsHomeStats.showsForecast]）只画近 7 天。
class _SrsWeekCard extends StatelessWidget {
  const _SrsWeekCard({super.key, required this.stats});

  final SrsHomeStats stats;

  static const double _barHeight = 72;

  @override
  Widget build(BuildContext context) {
    final List<int> past = stats.recentCounts();
    final int? tomorrow = stats.dueTomorrow;
    final List<int> ahead = tomorrow == null
        ? const <int>[]
        : stats.forecast.sublist(1);
    final int todayAt = past.length - 1;
    final List<int> values = <int>[...past, ...ahead];
    final int top = values.fold<int>(1, math.max);
    final int peak = values.indexOf(top);
    final bool anyAhead = ahead.any((int n) => n > 0);
    final Color accent = Theme.of(context).colorScheme.primary;
    final Color track = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: 0.12);
    final TextStyle caption = _srsHomeCaption(context);
    final TextStyle small = context.fushiType.labelSmall.copyWith(
      color: FushiRoleColors.of(context).secondaryLabel,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    final Color ink = Theme.of(context).colorScheme.onSurface;
    final Duration grow = fushiMotionDuration(context, FushiMotion.long);

    Widget column(int i) {
      final int n = values[i];
      final int offset = i - todayAt;
      final bool future = offset > 0;
      final bool labelled =
          n > 0 && (i == peak || i == todayAt || i == todayAt + 1);
      return FushiTooltip(
        message:
            '${_srsHomeDate(stats.today + offset, DateFormat.MMMEd)} · '
            '${future ? '${t.srs_home_week_due} ${t.srs_home_deck_cards(n: n)}' : t.srs_stats_reviews_count(n: n)}',
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            Text(
              labelled ? _srsGrouped(n) : '',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: small.copyWith(color: ink, fontWeight: FontWeight.w600),
            ),
            TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0, end: n / top),
              duration: grow,
              curve: FushiMotion.enter,
              builder: (BuildContext context, double f, Widget? _) => Container(
                height: math.max(3, _barHeight * f),
                constraints: const BoxConstraints(maxWidth: 22),
                decoration: BoxDecoration(
                  color: n == 0
                      ? track
                      : future
                      ? accent.withValues(alpha: 0.10)
                      : accent.withValues(alpha: offset == 0 ? 1 : 0.65),
                  border: n > 0 && future
                      ? Border.all(color: accent.withValues(alpha: 0.65))
                      : null,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(FushiM3eShape.extraSmall),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              offset == 0
                  ? t.stat_today
                  : _srsHomeDate(stats.today + offset, DateFormat.EEEEE),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: offset == 0
                  ? small.copyWith(color: ink, fontWeight: FontWeight.w700)
                  : small,
            ),
          ],
        ),
      );
    }

    final String? due = tomorrow == null
        ? null
        : anyAhead
        ? t.srs_home_forecast_tomorrow(n: tomorrow)
        : t.srs_home_week_no_due;
    final int reviewed = past.fold<int>(0, (int a, int n) => a + n);
    final String title = ahead.isEmpty
        ? t.srs_stats_period_week
        : t.srs_home_week_title;
    return _SrsHomeCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: <Widget>[
          _SrsHomeCardHeader(title: title, trailing: due),
          Semantics(
            container: true,
            label: <String>[
              title,
              t.srs_stats_reviews_count(n: reviewed),
              ?due,
            ].join(' · '),
            excludeSemantics: true,
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 4,
                children: <Widget>[
                  for (int i = 0; i < values.length; i++)
                    Expanded(child: column(i)),
                ],
              ),
            ),
          ),
          if (ahead.isNotEmpty)
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: <Widget>[
                _SrsBarKey(
                  color: accent.withValues(alpha: 0.65),
                  filled: true,
                  label: t.srs_home_week_done,
                ),
                _SrsBarKey(
                  color: accent.withValues(alpha: 0.65),
                  filled: false,
                  label: t.srs_home_week_due,
                ),
                Text(t.srs_home_week_backlog_note, style: caption),
              ],
            ),
        ],
      ),
    );
  }
}

/// 前后一周的图例：实心 / 空心小方块 + 文字。
class _SrsBarKey extends StatelessWidget {
  const _SrsBarKey({
    required this.color,
    required this.filled,
    required this.label,
  });

  final Color color;
  final bool filled;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 6,
    children: <Widget>[
      SizedBox.square(
        dimension: 10,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: filled ? color : null,
            border: Border.all(color: color),
            // 与柱子同形：只圆上两角。
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(FushiM3eShape.extraSmall),
            ),
          ),
        ),
      ),
      Text(label, style: _srsHomeCaption(context)),
    ],
  );
}

/// 学习记录：连续天数（断了就只写「学习记录」，不摆一个大大的 0）+ 最长连续、日历热力图、三项累计。
class _SrsRecordCard extends StatelessWidget {
  const _SrsRecordCard({required this.stats, required this.heatmap});

  final SrsHomeStats stats;
  final Widget heatmap;

  @override
  Widget build(BuildContext context) {
    final int studied = stats.studiedDays;
    final int total = stats.totalReviews;
    final List<(String, String)> items = <(String, String)>[
      (t.srs_stats_calendar_days_studied, t.srs_stats_days(n: studied)),
      (t.srs_stats_reviews_title, _srsGrouped(total)),
      (
        t.srs_stats_avg_studied_day,
        studied == 0 ? '—' : _srsGrouped((total / studied).round()),
      ),
    ];
    return _SrsHomeCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: <Widget>[
          _SrsHomeCardHeader(
            title: stats.streak > 0
                ? t.srs_home_streak(n: stats.streak)
                : t.srs_home_record_title,
            trailing:
                '${t.srs_stats_streak_longest} '
                '${t.srs_stats_days(n: stats.longestStreak)}',
          ),
          heatmap,
          Row(
            key: const ValueKey<String>('srs-home-heatmap-totals'),
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: <Widget>[
              for (final (String label, String text) in items)
                Expanded(
                  child: MergeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          text,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.fushiType.titleMediumEmphasized
                              .copyWith(
                                color: Theme.of(context).colorScheme.onSurface,
                                fontFeatures: const <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                        ),
                        Text(label, style: _srsHomeCaption(context)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 选中牌组（宽屏排在牌组表下面 / 手机的牌组详情页）：牌组名与张数、保持率（刻度线 = 目标）、「浏览卡片」「选项」。
/// 手机详情页没有带播放钮的那一行，另加「复习这个牌组」。
class _SrsDeckCard extends StatelessWidget {
  const _SrsDeckCard({
    required this.deck,
    required this.detail,
    required this.isDefault,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onReview,
    required this.onAction,
  });

  final SrsDeckSummary deck;
  final SrsHomeDeckDetail? detail;
  final bool isDefault;
  final bool canMoveUp;
  final bool canMoveDown;
  final void Function(SrsDeckSummary deck) onReview;
  final void Function(SrsDeckSummary deck, _DeckAction action) onAction;

  static const double _rowMin = 720;

  @override
  Widget build(BuildContext context) => _SrsHomeCard(
    key: const ValueKey<String>('srs-home-deck-card'),
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) =>
          _content(context, inRow: box.maxWidth >= _rowMin),
    ),
  );

  Widget _content(BuildContext context, {required bool inRow}) {
    final TextStyle caption = _srsHomeCaption(context);
    final SrsHomeDeckDetail? d = detail;
    final SrsRwkvNow? rwkvNow = d?.rwkvNow;
    final Widget name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: <Widget>[
        FushiTooltip(
          message: deck.fullName,
          child: Text(
            deck.deck.name,
            key: ValueKey<String>('srs-home-detail-name-${deck.deck.id}'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.fushiType.titleLargeEmphasized.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        Text(
          d == null
              ? t.srs_home_deck_cards(n: deck.totalCards)
              : t.srs_home_deck_card_counts(
                  n: deck.totalCards,
                  fresh: d.newCards,
                  mature: d.matureCards,
                ),
          style: caption,
        ),
        if (!inRow) Text(_srsDeckMeta(deck), style: caption),
        if (SrsReviewCell.ofDeck(deck).note case final String note)
          Text(
            note,
            key: const ValueKey<String>('srs-home-detail-review-note'),
            style: caption,
          ),
      ],
    );
    final Widget retention = KeyedSubtree(
      key: const ValueKey<String>('srs-home-detail-retention'),
      child: _SrsRetentionMeter(detail: d),
    );
    final Widget actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        if (!inRow)
          FushiPressScale(
            child: FushiFilledButton.icon(
              key: const ValueKey<String>('srs-home-detail-review'),
              onPressed: _srsDeckHasWork(deck) ? () => onReview(deck) : null,
              icon: const FushiIcon(FushiIcons.play),
              label: Text(t.srs_home_review_deck),
            ),
          ),
        FushiPressScale(
          child: FushiFilledButton.tonalIcon(
            key: const ValueKey<String>('srs-home-detail-browse'),
            onPressed: () => onAction(deck, _DeckAction.browse),
            icon: const FushiIcon(FushiIcons.search),
            label: Text(t.srs_home_browse_cards),
          ),
        ),
        Builder(
          builder: (BuildContext anchor) {
            void open() => unawaited(
              _showDeckMenu(
                anchor,
                deck: deck,
                isDefault: isDefault,
                canMoveUp: canMoveUp,
                canMoveDown: canMoveDown,
                onAction: onAction,
              ),
            );
            return FushiMenuPressHold(
              onOpen: open,
              child: FushiPressScale(
                child: FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>('srs-home-detail-options'),
                  onPressed: open,
                  icon: const FushiIcon(FushiIcons.settings),
                  label: Text(t.srs_home_deck_options),
                ),
              ),
            );
          },
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 16,
      children: <Widget>[
        if (inRow)
          Row(
            spacing: 32,
            children: <Widget>[
              Expanded(flex: 4, child: name),
              Expanded(flex: 4, child: retention),
              actions,
            ],
          )
        else ...<Widget>[name, retention],
        if (rwkvNow != null)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: <Widget>[
              Text(t.srs_stats_rwkv_now_title, style: caption),
              _SrsRwkvNowView(
                key: const ValueKey<String>('srs-home-detail-rwkv'),
                now: rwkvNow,
                target: d?.desiredRetention,
                queued: srsHomeRwkvQueued(
                  reviewCount: deck.reviewCount,
                  hasDueDateCards: d?.hasDueDateCards ?? true,
                  rwkvPending: deck.rwkvPending,
                ),
              ),
            ],
          ),
        if (!inRow) actions,
      ],
    );
  }
}

/// 近 30 天保持率：数字 + 一条量表，刻度线是目标保持率。
class _SrsRetentionMeter extends StatelessWidget {
  const _SrsRetentionMeter({required this.detail});

  /// null = 还没读完（留位）。
  final SrsHomeDeckDetail? detail;

  static const double _height = 8;
  static const double _tickHeight = 16;

  @override
  Widget build(BuildContext context) {
    final SrsHomeDeckDetail? d = detail;
    if (d == null) return const SizedBox(height: 76);
    final TextStyle caption = _srsHomeCaption(context);
    final double? value = d.retention;
    if (value == null) {
      return Text(
        '${t.srs_home_retention_title} · ${t.srs_home_retention_none}',
        style: caption,
      );
    }
    final double? target = d.desiredRetention;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          spacing: 8,
          children: <Widget>[
            Text(
              _srsPercent(value),
              style: context.fushiType.headlineSmallEmphasized.copyWith(
                color: scheme.onSurface,
                height: 1.1,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
            Flexible(child: Text(t.srs_home_retention_title, style: caption)),
          ],
        ),
        ExcludeSemantics(
          child: SizedBox(
            height: _tickHeight,
            child: Stack(
              alignment: AlignmentDirectional.centerStart,
              children: <Widget>[
                Container(
                  height: _height,
                  decoration: ShapeDecoration(
                    color: scheme.onSurface.withValues(alpha: 0.12),
                    shape: const StadiumBorder(),
                  ),
                ),
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0, end: value.clamp(0, 1)),
                  duration: fushiMotionDuration(context, FushiMotion.long),
                  curve: FushiMotion.enter,
                  builder: (BuildContext context, double f, Widget? _) =>
                      FractionallySizedBox(
                        widthFactor: f,
                        child: Container(
                          height: _height,
                          decoration: ShapeDecoration(
                            color: scheme.primary,
                            shape: const StadiumBorder(),
                          ),
                        ),
                      ),
                ),
                if (target != null)
                  Align(
                    alignment: AlignmentDirectional(
                      target.clamp(0, 1) * 2 - 1,
                      0,
                    ),
                    child: SizedBox(
                      width: 2,
                      height: _tickHeight,
                      child: ColoredBox(color: scheme.onSurface),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Text(
          t.srs_home_retention_detail(
            target: target == null ? '—' : _srsPercent(target),
            n: d.reviewsRecent,
          ),
          style: caption,
        ),
      ],
    );
  }
}
