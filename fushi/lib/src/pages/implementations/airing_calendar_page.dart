import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/video/airing_calendar_loader.dart';
import 'package:fushi/src/media/video/airing_discovery_mapping.dart';
import 'package:fushi/src/media/video/airing_week.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/media/video/anilist_failure_notice.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_poster_card.dart'
    show discoveryPageInset, discoveryRowPadding;
import 'package:fushi/src/pages/implementations/discovery/video/airing_date_labels.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_date_time_picker.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_segment_widths.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 放送日历页（浏览页定稿 u1 / q9）：宽窗一天一列、今天那列垫底色；窄窗顶部一条
/// 七天日条、下面是选中那天的列表，左右划动换天（划过周日进下一周）。「全部 / 我在
/// 追的」是本地筛选：「在追」= 已入库 ∪ 已订阅，两份 id 随快照一起来，不另发请求。
///
/// 时刻一律是本地自然日的时刻（凌晨 0:30 记在后一天），不写 24:30 这种深夜档写法。
///
/// **每个条目都可点**：合成发现条目进作品详情，搜索资源 / 订阅 / 字幕 / 在库播放全在
/// 那里。取数实现在 `airing_calendar_loader.dart`，与发现页「今日放送」共用。
class AiringCalendarPage extends StatefulWidget {
  const AiringCalendarPage({
    required this.loader,
    this.actions = const VideoDiscoveryActions(),
    super.key,
  });

  final AiringCalendarLoader loader;

  /// 作品详情页动作装配（默认空动作 = 详情页只读）。
  final VideoDiscoveryActions actions;

  /// 正文至少这么宽才排七列，再窄按天切换。
  static const double weekMinWidth = 980;

  @override
  State<AiringCalendarPage> createState() => _AiringCalendarPageState();
}

enum _AiringFilter { all, mine }

class _AiringCalendarPageState extends State<AiringCalendarPage> {
  late DateTime _weekStart = localWeekStart(DateTime.now());

  /// 窄窗选中的是本周第几天（0 = 周一）。
  late int _day = daysBetweenLocalDates(_weekStart, DateTime.now());
  _AiringFilter _filter = _AiringFilter.all;
  bool _loading = true;
  String? _errorDetail;

  /// 失败类别：决定错误页说的是「AniList 停服」「被限流」还是「连不上」。
  AniListFailureKind? _errorKind;
  AiringCalendarSnapshot? _snapshot;

  /// 每次取数递增：换周途中晚到的旧结果不覆盖新一周。
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(
      ensureAiringDateSymbols().then((_) {
        if (mounted) setState(() {});
      }),
    );
    unawaited(_load());
  }

  /// [force] = 用户点刷新，绕过两层缓存；[quiet] = 从详情页回来只更新状态，保留
  /// 现有内容。
  Future<void> _load({bool force = false, bool quiet = false}) async {
    final int generation = ++_generation;
    if (!quiet) {
      setState(() {
        _loading = true;
        _errorDetail = null;
        _errorKind = null;
      });
    }
    try {
      final AiringCalendarSnapshot snapshot = await widget.loader(
        AiringCalendarRequest(
          weekStart: _weekStart,
          force: force,
          isCancelled: () => !mounted || generation != _generation,
        ),
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _snapshot = snapshot;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || generation != _generation || quiet) return;
      setState(() {
        _loading = false;
        _errorDetail = error.toString();
        _errorKind = classifyAniListError(error);
      });
    }
  }

  void _showWeekOf(DateTime day) {
    final DateTime week = localWeekStart(day);
    final bool sameWeek = daysBetweenLocalDates(week, _weekStart) == 0;
    setState(() {
      _weekStart = week;
      _day = daysBetweenLocalDates(week, day);
    });
    if (!sameWeek) unawaited(_load());
  }

  DateTime _dayAt(int index) =>
      DateTime(_weekStart.year, _weekStart.month, _weekStart.day + index);

  /// 换周：窄窗保持同一个星期几。
  void _shiftWeek(int weeks) => _showWeekOf(_dayAt(_day + weeks * 7));

  Future<void> _pickWeek() async {
    final DateTime now = DateTime.now();
    final DateTime? picked = await showFushiDatePicker(
      context: context,
      initialDate: _dayAt(_day),
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 1, 12, 31),
      helpText: t.download_airing_calendar_pick_week,
    );
    if (picked != null && mounted) _showWeekOf(picked);
  }

  Future<void> _openEpisode(AniListAiringEpisode episode) async {
    await Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => VideoDiscoveryDetailPage(
          item: discoveryItemFromAiringEpisode(episode),
          actions: widget.actions,
        ),
      ),
    );
    if (mounted) unawaited(_load(quiet: true));
  }

  bool _isMine(AniListAiringEpisode episode) =>
      (_snapshot?.libraryAnilistIds.contains(episode.mediaId) ?? false) ||
      (_snapshot?.subscribedAnilistIds.contains(episode.mediaId) ?? false);

  List<AniListAiringEpisode> get _visibleEpisodes {
    final List<AniListAiringEpisode> all =
        _snapshot?.episodes ?? const <AniListAiringEpisode>[];
    return _filter == _AiringFilter.all
        ? all
        : all.where(_isMine).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final bool wide =
        MediaQuery.sizeOf(context).width >= AiringCalendarPage.weekMinWidth;
    return FushiPageScaffold(
      masthead: true,
      title: t.download_airing_calendar_title,
      actions: <Widget>[
        FushiIconButton(
          key: const ValueKey<String>('airing-calendar-pick-week'),
          tooltip: t.download_airing_calendar_pick_week,
          icon: FushiIcons.calendar,
          onTap: () => unawaited(_pickWeek()),
        ),
        FushiIconButton(
          key: const ValueKey<String>('airing-calendar-refresh'),
          tooltip: t.refresh,
          icon: FushiIcons.refresh,
          enabled: !_loading,
          onTap: _loading ? null : () => unawaited(_load(force: true)),
        ),
      ],
      headerBottom: wide ? _buildWideToolbar() : _buildNarrowToolbar(),
      body: AnimatedSwitcher(
        duration: context.fushiMotion.effectsDefault.duration,
        switchInCurve: context.fushiMotion.effectsDefault.curve,
        switchOutCurve: context.fushiMotion.effectsFast.curve,
        child: KeyedSubtree(
          key: ValueKey<String>(_bodyStateKey(wide)),
          // 页头浮在正文上：顶部让位要从 body 子树里的 context 读。
          child: Builder(
            builder: (BuildContext context) => ShelfCoverMaterialScope(
              material: ShelfCoverMaterial.glossyPoster,
              child: _buildBody(
                wide: wide,
                topInset: MediaQuery.paddingOf(context).top,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 正文状态键：状态 / 周 / 筛选 / 天切换时交叉淡入并重播错峰进场。
  String _bodyStateKey(bool wide) {
    if (_loading) return 'loading';
    if (_errorDetail != null) return 'error';
    final String view = wide ? 'week' : 'day-$_day';
    return 'data-${_weekStart.millisecondsSinceEpoch}-${_filter.name}-$view';
  }

  Widget _buildFilter() => adaptiveSegmentedButton<_AiringFilter>(
    context: context,
    segments: <ButtonSegment<_AiringFilter>>[
      ButtonSegment<_AiringFilter>(
        value: _AiringFilter.all,
        label: Text(t.home_filter_all),
      ),
      ButtonSegment<_AiringFilter>(
        value: _AiringFilter.mine,
        label: Text(t.download_airing_calendar_filter_mine),
      ),
    ],
    selected: <_AiringFilter>{_filter},
    onSelectionChanged: (Set<_AiringFilter> next) =>
        setState(() => _filter = next.first),
  );

  Widget _buildWideToolbar() {
    // 页边距由页头给这一行留好了。
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Row(
        children: <Widget>[
          FushiIconButton(
            key: const ValueKey<String>('airing-calendar-week-prev'),
            tooltip: t.download_airing_calendar_week_prev,
            icon: FushiIcons.chevronLeft,
            padTouchTarget: true,
            onTap: () => _shiftWeek(-1),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              airingWeekRangeLabel(_weekStart),
              style: context.fushiType.titleMediumEmphasized.tabular,
            ),
          ),
          FushiIconButton(
            key: const ValueKey<String>('airing-calendar-week-next'),
            tooltip: t.download_airing_calendar_week_next,
            icon: FushiIcons.chevronRight,
            padTouchTarget: true,
            onTap: () => _shiftWeek(1),
          ),
          const Spacer(),
          SizedBox(width: 260, child: _buildFilter()),
        ],
      ),
    );
  }

  Widget _buildNarrowToolbar() {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildFilter(),
          const SizedBox(height: 8),
          FushiSegmentRow(
            fill: true,
            children: <Widget>[
              for (int i = 0; i < 7; i++)
                _DayTab(
                  day: _dayAt(i),
                  selected: i == _day,
                  onTap: () => setState(() => _day = i),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody({required bool wide, required double topInset}) {
    if (_loading) {
      return wide ? _buildWeekSkeleton(topInset) : _buildDaySkeleton(topInset);
    }
    final String? errorDetail = _errorDetail;
    if (errorDetail != null) return _buildError(errorDetail, _errorKind);
    final List<AniListAiringEpisode> episodes = _visibleEpisodes;
    if (episodes.isEmpty) {
      return _buildNote(
        _filter == _AiringFilter.mine
            ? t.download_airing_calendar_mine_empty
            : t.download_airing_calendar_week_empty,
      );
    }
    final List<List<AniListAiringEpisode>> days = groupEpisodesByLocalWeekday(
      episodes: episodes,
      weekStartLocal: _weekStart,
    );
    return FushiEntranceScope(
      child: wide
          ? _buildWeek(days, topInset)
          : _buildDay(days[_day], topInset),
    );
  }

  /// 网络失败：如实展示错误详情 + 重试（不吞、不静默降级）。页头浮在正文上，
  /// 不滚动的占位整体让开页头。
  Widget _buildError(String detail, AniListFailureKind? kind) => SafeArea(
    bottom: false,
    child: FushiPlaceholderMessage(
      icon: FushiIcons.cloudOff,
      tone: FushiPlaceholderTone.error,
      message: t.download_airing_calendar_error,
      details: <String>[?anilistFailureNotice(kind), detail],
      detailMaxLines: 4,
      action: FushiFilledButton.tonalIcon(
        key: const ValueKey<String>('airing-calendar-retry'),
        icon: const FushiIcon(FushiIcons.refresh),
        label: Text(t.anime_download_retry),
        onPressed: () => unawaited(_load(force: true)),
      ),
    ),
  );

  Widget _buildNote(String message) => SafeArea(
    bottom: false,
    child: FushiPlaceholderMessage(icon: FushiIcons.schedule, message: message),
  );

  // ---------------------------------------------------------------------------
  // 宽窗：七列
  // ---------------------------------------------------------------------------

  Widget _buildWeek(List<List<AniListAiringEpisode>> days, double topInset) {
    int order = 0;
    return _weekColumns(
      topInset: topInset,
      column: (int index) {
        final List<AniListAiringEpisode> day = days[index];
        final int first = order;
        order += day.length.clamp(0, 6);
        // 七列各自滚动，不接页面的 PrimaryScrollController（一个控制器挂七个视口
        // 会让手柄翻页兜底取不到唯一位置）。
        return ListView.separated(
          primary: false,
          padding: EdgeInsets.fromLTRB(
            12,
            8,
            12,
            16 + bottomSafeInsetOf(context),
          ),
          itemCount: day.length,
          separatorBuilder: (_, _) => const SizedBox(height: 18),
          itemBuilder: (BuildContext context, int i) => FushiStaggeredEntrance(
            index: first + i,
            child: _EpisodeTile(
              episode: day[i],
              status: _statusOf(day[i]),
              onTap: () => unawaited(_openEpisode(day[i])),
            ),
          ),
        );
      },
    );
  }

  Widget _buildWeekSkeleton(double topInset) => FushiSkeletonShimmer(
    key: const ValueKey<String>('airing-calendar-skeleton'),
    child: _weekColumns(
      topInset: topInset,
      column: (int index) => ListView.separated(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        itemCount: 5,
        separatorBuilder: (_, _) => const SizedBox(height: 18),
        itemBuilder: (_, _) => const _EpisodeSkeleton(),
      ),
    ),
  );

  Widget _weekColumns({
    required double topInset,
    required Widget Function(int index) column,
  }) {
    // 列自带 12 的内边距：外边距少让这一段，日期与页名左缘对齐。
    final double page = discoveryPageInset(context) - 12;
    final _CalendarStyle style = _CalendarStyle.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(page, topInset + 4, page, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: <Widget>[
          for (int i = 0; i < 7; i++)
            Expanded(
              child: DecoratedBox(
                decoration: _isToday(_dayAt(i))
                    ? BoxDecoration(
                        color: style.todayFill,
                        border: style.todayBorder,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(FushiM3eShape.card),
                        ),
                      )
                    : const BoxDecoration(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _DayHeader(day: _dayAt(i), today: _isToday(_dayAt(i))),
                    Expanded(child: column(i)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 窄窗：一天一屏
  // ---------------------------------------------------------------------------

  Widget _buildDay(List<AniListAiringEpisode> day, double topInset) {
    final double page = discoveryPageInset(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragEnd: (DragEndDetails details) {
        final double velocity = details.primaryVelocity ?? 0;
        if (velocity.abs() < 200) return;
        final bool ltr = Directionality.of(context) == TextDirection.ltr;
        _showWeekOf(_dayAt(_day + ((velocity < 0) == ltr ? 1 : -1)));
      },
      child: day.isEmpty
          ? _buildNote(t.download_airing_calendar_day_empty)
          : ListView.separated(
              padding: EdgeInsets.fromLTRB(
                page,
                topInset + 4,
                page,
                16 + bottomSafeInsetOf(context),
              ),
              itemCount: day.length,
              separatorBuilder: (BuildContext context, _) => Divider(
                height: 1,
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
              itemBuilder: (BuildContext context, int i) =>
                  FushiStaggeredEntrance(
                    index: i,
                    child: _EpisodeRow(
                      episode: day[i],
                      status: _statusOf(day[i]),
                      onTap: () => unawaited(_openEpisode(day[i])),
                    ),
                  ),
            ),
    );
  }

  Widget _buildDaySkeleton(double topInset) {
    final double page = discoveryPageInset(context);
    return FushiSkeletonShimmer(
      key: const ValueKey<String>('airing-calendar-skeleton'),
      child: ListView.builder(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(page, topInset + 4, page, 0),
        itemCount: 7,
        itemBuilder: (_, _) => const Padding(
          padding: EdgeInsets.symmetric(vertical: 11),
          child: _EpisodeSkeleton(leading: 58),
        ),
      ),
    );
  }

  /// 「已入库 / 订阅中」（入库优先）；都不是 = null。
  String? _statusOf(AniListAiringEpisode episode) {
    final AiringCalendarSnapshot? snapshot = _snapshot;
    if (snapshot == null) return null;
    if (snapshot.libraryAnilistIds.contains(episode.mediaId)) {
      return t.download_airing_calendar_in_library;
    }
    if (snapshot.subscribedAnilistIds.contains(episode.mediaId)) {
      return t.download_airing_calendar_subscribed;
    }
    return null;
  }
}

bool _isToday(DateTime day) => daysBetweenLocalDates(day, DateTime.now()) == 0;

String _airingTime(AniListAiringEpisode episode) =>
    FushiTimeFormat.hourMinute(airingAtToLocal(episode.airingAtSeconds));

String _episodeKey(AniListAiringEpisode episode) =>
    '${episode.mediaId}-${episode.episode}';

/// 列头：大号日期 + 星期（今天是主题色并写明「今天」）。
class _DayHeader extends StatelessWidget {
  const _DayHeader({required this.day, required this.today});

  final DateTime day;
  final bool today;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String weekday = airingWeekdayLabel(day);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${day.day}',
            style: context.fushiType.headlineMediumEmphasized.tabular.copyWith(
              fontWeight: FontWeight.w800,
              color: today ? cs.primary : null,
            ),
          ),
          Text(
            today
                ? t.download_airing_calendar_day_today(weekday: weekday)
                : weekday,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.fushiType.bodyMedium.copyWith(
              color: today ? cs.primary : cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 日条上的一天。
class _DayTab extends StatelessWidget {
  const _DayTab({
    required this.day,
    required this.selected,
    required this.onTap,
  });

  final DateTime day;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool today = _isToday(day);
    final Color foreground = selected
        ? cs.onPrimary
        : today
        ? cs.primary
        : cs.onSurface;
    return Semantics(
      selected: selected,
      label: airingWeekdayLabel(day),
      child: FushiCard(
        key: ValueKey<String>('airing-calendar-day-${day.weekday}'),
        focusId: FushiFocusId('airing-calendar-day-${day.weekday}'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        color: selected ? cs.primary : Colors.transparent,
        borderColor: Colors.transparent,
        borderRadius: FushiM3eShape.cardRadius,
        onTap: onTap,
        child: Column(
          children: <Widget>[
            Text(
              airingWeekdayNarrowLabel(day),
              style: context.fushiType.bodySmall.copyWith(
                color: selected || today ? foreground : cs.onSurfaceVariant,
              ),
            ),
            Text(
              '${day.day}',
              style: context.fushiType.titleMediumEmphasized.tabular.copyWith(
                color: foreground,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EpisodeCover extends StatelessWidget {
  const _EpisodeCover({required this.episode, required this.width});

  final AniListAiringEpisode episode;
  final double width;

  @override
  Widget build(BuildContext context) {
    final String cover = episode.media.coverUrl?.trim() ?? '';
    return SizedBox(
      width: width,
      child: AspectRatio(
        aspectRatio: 7 / 10,
        child: ShelfCoverFrame(
          density: ShelfCoverDensity.compact,
          child: DiscoveryImageCover(
            image: cover.isEmpty ? null : AppCachedHttpImage(cover),
            title: episode.media.nativeFirstTitle,
            placeholderIcon: FushiIcons.video,
          ),
        ),
      ),
    );
  }
}

/// 七列里的一集：小封面 + 时刻 / 标题 / 集号 / 状态。
class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.episode,
    required this.status,
    required this.onTap,
  });

  final AniListAiringEpisode episode;
  final String? status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? note = status;
    final TextStyle small = context.fushiType.bodySmall;
    return shelfCoverCard(
      key: ValueKey<String>('airing-episode-${_episodeKey(episode)}'),
      focusId: FushiFocusId('airing-calendar-episode-${_episodeKey(episode)}'),
      padding: discoveryRowPadding(context),
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _EpisodeCover(episode: episode, width: 56),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _airingTime(episode),
                  style: context.fushiType.titleSmallEmphasized.tabular,
                ),
                Text(
                  episode.media.nativeFirstTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.bodyMedium.copyWith(height: 1.3),
                ),
                Text(
                  t.download_airing_calendar_episode_label(
                    episode: episode.episode,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: small.copyWith(color: cs.onSurfaceVariant),
                ),
                if (note != null)
                  Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 窄窗的一集：时刻 · 封面 · 标题与集号 / 状态。
class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    required this.episode,
    required this.status,
    required this.onTap,
  });

  final AniListAiringEpisode episode;
  final String? status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return shelfCoverCard(
      key: ValueKey<String>('airing-episode-${_episodeKey(episode)}'),
      focusId: FushiFocusId('airing-calendar-episode-${_episodeKey(episode)}'),
      padding: discoveryRowPadding(
        context,
        const EdgeInsets.symmetric(vertical: 11),
      ),
      onTap: onTap,
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 58,
            child: Text(
              _airingTime(episode),
              style: context.fushiType.titleMediumEmphasized.tabular,
            ),
          ),
          _EpisodeCover(episode: episode, width: 52),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  episode.media.nativeFirstTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.titleMediumEmphasized,
                ),
                const SizedBox(height: 2),
                Text(
                  <String>[
                    t.download_airing_calendar_episode_label(
                      episode: episode.episode,
                    ),
                    ?status,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.bodyMedium.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 一集的骨架（[leading] = 窄窗行首时刻那一格）。
class _EpisodeSkeleton extends StatelessWidget {
  const _EpisodeSkeleton({this.leading = 0});

  final double leading;

  @override
  Widget build(BuildContext context) => Row(
    children: <Widget>[
      if (leading > 0)
        SizedBox(
          width: leading,
          child: const Align(
            alignment: AlignmentDirectional.centerStart,
            child: FushiSkeleton(width: 42, height: 14),
          ),
        ),
      FushiSkeleton(
        width: 56,
        height: 80,
        borderRadius: shelfCoverRadius(context),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            FushiSkeleton.line(widthFactor: .5, height: 14),
            const SizedBox(height: 8),
            FushiSkeleton.line(widthFactor: .9),
          ],
        ),
      ),
    ],
  );
}

/// 今天那列的底：Fushi 与 Apple 垫一块浅底；墨水屏没有底色差，改描边。
@immutable
final class _CalendarStyle implements FushiSkinStyle {
  const _CalendarStyle({required this.todayFill, this.todayBorder});

  factory _CalendarStyle.of(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return fushiStyleBySkin<_CalendarStyle>(
      context,
      material: () => isEinkTheme(context)
          ? _CalendarStyle(
              todayFill: cs.surface,
              todayBorder: Border.all(color: cs.onSurface),
            )
          : _CalendarStyle(todayFill: cs.surfaceContainerLowest),
      apple: () =>
          _CalendarStyle(todayFill: appleColorsOf(context).tertiaryFill),
    );
  }

  final Color todayFill;
  final Border? todayBorder;
}
