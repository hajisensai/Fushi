import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/video/airing_calendar_loader.dart';
import 'package:fushi/src/media/video/airing_discovery_mapping.dart';
import 'package:fushi/src/media/video/airing_week.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/pages/implementations/airing_calendar_page.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_poster_card.dart';
import 'package:fushi/src/pages/implementations/discovery/video/airing_date_labels.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 发现页「今日放送」时间线：今天的番剧按放送时刻排在一条横轴上，已播的一段是
/// 主题色，当前时刻是轴上的空心圆，还没播的是浅色。
///
/// @design 轴与时刻只用主题色与次级色，三种外观同一份；海报走 [DiscoveryPosterCard]。
///
/// 标题行 / 「整周日历」→ 完整放送日历页（[AiringCalendarPage]）；点海报与日历页里
/// 点条目一致：合成发现条目进作品详情。数据走 [loader]（生产装配 =
/// `loadAiringCalendarWeek`，与日历页同一条取数路径与两层缓存），请求带 `day`：
/// 只拉今天的窗口，整周留给进日历页时按需拉。
class AiringTodayShelf extends StatefulWidget {
  const AiringTodayShelf({
    required this.loader,
    this.actions = const VideoDiscoveryActions(),
    super.key,
  });

  final AiringCalendarLoader loader;

  /// 发现详情页 / 完整日历页沿用的动作装配。
  final VideoDiscoveryActions actions;

  @override
  State<AiringTodayShelf> createState() => _AiringTodayShelfState();
}

enum _AiringTodayPhase { loading, error, empty, data }

class _AiringTodayShelfState extends State<AiringTodayShelf>
    with StateResourceScope<AiringTodayShelf> {
  _AiringTodayPhase _phase = _AiringTodayPhase.loading;
  List<AniListAiringEpisode> _today = const <AniListAiringEpisode>[];

  /// 每次重载递增：晚到的旧结果不覆盖新一轮。
  int _generation = 0;

  /// 轴上「当前时刻」的取值，逐分钟走。
  DateTime _now = DateTime.now();
  ScrollController? _strip;

  @override
  void initState() {
    super.initState();
    unawaited(
      ensureAiringDateSymbols().then((_) {
        if (mounted) setState(() {});
      }),
    );
    _scheduleMinute();
    unawaited(_load());
  }

  @override
  void dispose() {
    _strip?.dispose();
    super.dispose();
  }

  /// 在下一个整分把当前时刻推进一格；跨过零点时换成新一天的放送。
  void _scheduleMinute() {
    ownTimer(
      Timer(Duration(seconds: 60 - DateTime.now().second), () {
        if (!mounted) return;
        final DateTime before = _now;
        setState(() => _now = DateTime.now());
        if (daysBetweenLocalDates(before, _now) != 0) unawaited(_load());
        _scheduleMinute();
      }),
      slot: 'minute',
    );
  }

  Future<void> _load() async {
    final int generation = ++_generation;
    final DateTime now = DateTime.now();
    final DateTime weekStart = localWeekStart(now);
    if (_phase == _AiringTodayPhase.error) {
      setState(() => _phase = _AiringTodayPhase.loading);
    }
    try {
      final AiringCalendarSnapshot snapshot = await widget.loader(
        AiringCalendarRequest(
          weekStart: weekStart,
          // 只取今天：不被整周分页拉取挡住（整周缓存已在时照样直接截取）。
          day: now,
          isCancelled: () => !mounted,
        ),
      );
      if (!mounted || generation != _generation) return;
      final List<AniListAiringEpisode> today = snapshot.episodesOn(
        weekStart,
        now,
      );
      setState(() {
        _today = today;
        _phase = today.isEmpty
            ? _AiringTodayPhase.empty
            : _AiringTodayPhase.data;
      });
    } on Object {
      // 失败不吞：小模块里给一行错误 + 重试；完整错误详情在日历页里看。
      if (!mounted || generation != _generation) return;
      setState(() {
        _today = const <AniListAiringEpisode>[];
        _phase = _AiringTodayPhase.error;
      });
    }
  }

  /// 进完整放送日历（详情）；回来后重载（订阅 / 入库状态、缓存可能变了）。
  Future<void> _openCalendar() async {
    await Navigator.push<void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) =>
            AiringCalendarPage(loader: widget.loader, actions: widget.actions),
      ),
    );
    if (mounted) unawaited(_load());
  }

  /// 与日历页 `_openEpisode` 同一行为：合成发现条目进发现详情页。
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
    if (mounted) unawaited(_load());
  }

  bool _aired(AniListAiringEpisode episode) =>
      !airingAtToLocal(episode.airingAtSeconds).isAfter(_now);

  @override
  Widget build(BuildContext context) {
    final FushiMotionScheme motion = context.fushiMotion;
    return ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyPoster,
      child: Column(
        key: const ValueKey<String>('video-discovery-airing-today'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildHeader(),
          FushiAnimatedSize(
            duration: motion.spatialDefault.duration,
            curve: motion.spatialDefault.curve,
            alignment: AlignmentDirectional.topStart,
            child: AnimatedSwitcher(
              duration: motion.effectsDefault.duration,
              switchInCurve: motion.effectsDefault.curve,
              switchOutCurve: motion.effectsFast.curve,
              child: KeyedSubtree(
                key: ValueKey<_AiringTodayPhase>(_phase),
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) =>
                      _buildContent(constraints.maxWidth),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 标题行：整行可点进日历，行尾「整周日历」是可聚焦的独立按钮（键盘 / 手柄从
  /// 这里进）。
  Widget _buildHeader() => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      key: const ValueKey<String>('video-discovery-airing-today-header'),
      behavior: HitTestBehavior.opaque,
      onTap: () => unawaited(_openCalendar()),
      child: DiscoverySectionHeader(
        title: t.download_airing_calendar_today_title,
        detail: <String>[
          airingWeekdayLabel(_now),
          if (_today.isNotEmpty)
            t.video_discovery_title_count(count: _today.length),
        ].join(' · '),
        trailing: DiscoverySectionAction(
          key: const ValueKey<String>('video-discovery-airing-today-view-all'),
          label: t.download_airing_calendar_full_week,
          onPressed: () => unawaited(_openCalendar()),
        ),
      ),
    ),
  );

  Widget _buildContent(double maxWidth) {
    final _TimelineMetrics metrics = _TimelineMetrics.of(context, maxWidth);
    return switch (_phase) {
      _AiringTodayPhase.loading => _buildSkeleton(metrics),
      _AiringTodayPhase.error => _buildNote(
        icon: FushiIcons.cloudOff,
        message: t.download_airing_calendar_error,
        action: FushiTextButton(
          key: const ValueKey<String>('video-discovery-airing-today-retry'),
          onPressed: () => unawaited(_load()),
          child: Text(t.retry),
        ),
      ),
      _AiringTodayPhase.empty => _buildNote(
        icon: FushiIcons.schedule,
        message: t.download_airing_calendar_today_empty,
      ),
      _AiringTodayPhase.data => FushiEntranceScope(
        replayKey: _generation,
        child: _buildTimeline(metrics, maxWidth),
      ),
    };
  }

  /// 时间线：一格 = 时刻 + 轴上一段 + 海报；「当前时刻」是插在已播与未播之间的
  /// 一格窄条。
  Widget _buildTimeline(_TimelineMetrics metrics, double maxWidth) {
    final int aired = _today.where(_aired).length;
    // 首次铺开时把「当前时刻」带进视野：左边留一格刚播完的。
    final ScrollController controller = _strip ??= ScrollController(
      initialScrollOffset: math.max(
        0,
        math.min(
          (aired - (metrics.compact ? 1 : 3)) * metrics.cellWidth,
          _today.length * metrics.cellWidth +
              metrics.nowWidth +
              metrics.page * 2 -
              maxWidth,
        ),
      ),
    );
    return SizedBox(
      height: metrics.height,
      child: HorizontalDragScrollable(
        child: ListView.builder(
          key: const PageStorageKey<String>(
            'video-discovery-airing-today-strip',
          ),
          controller: controller,
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.symmetric(horizontal: metrics.page),
          itemCount: _today.length + 1,
          itemBuilder: (BuildContext context, int index) {
            if (index == aired) {
              return _NowMark(metrics: metrics, now: _now, hasPast: aired > 0);
            }
            final int order = index < aired ? index : index - 1;
            return FushiStaggeredEntrance(
              index: order,
              child: _TimelineCell(
                metrics: metrics,
                time: FushiTimeFormat.hourMinute(
                  airingAtToLocal(_today[order].airingAtSeconds),
                ),
                aired: index < aired,
                child: _buildEpisodeCard(_today[order]),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 骨架：与时间线同几何，不可滚、不可聚焦。
  Widget _buildSkeleton(_TimelineMetrics metrics) => ExcludeFocus(
    child: FushiSkeletonShimmer(
      child: SizedBox(
        height: metrics.height,
        child: ListView.builder(
          primary: false,
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.symmetric(horizontal: metrics.page),
          itemCount: 10,
          itemBuilder: (BuildContext context, int index) => _TimelineCell(
            metrics: metrics,
            time: null,
            aired: false,
            child: const DiscoveryPosterSkeleton(),
          ),
        ),
      ),
    ),
  );

  Widget _buildEpisodeCard(AniListAiringEpisode episode) {
    final String url = episode.media.coverUrl?.trim() ?? '';
    final String id =
        'video-discovery-airing-today-${episode.mediaId}-${episode.episode}';
    return DiscoveryPosterCard(
      key: ValueKey<String>(id),
      focusId: FushiFocusId(id),
      title: episode.media.nativeFirstTitle,
      subtitle: t.download_airing_calendar_episode_label(
        episode: episode.episode,
      ),
      onTap: () => unawaited(_openEpisode(episode)),
      cover: DiscoveryImageCover(
        image: url.isEmpty ? null : AppCachedHttpImage(url),
        placeholderIcon: FushiIcons.video,
      ),
    );
  }

  /// 空态 / 错误：一行说明（图标 + 文案 + 可选动作），不占整条时间线的高度。
  Widget _buildNote({
    required IconData icon,
    required String message,
    Widget? action,
  }) {
    final Color foreground = FushiRoleColors.of(context).secondaryLabel;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: discoveryPageInset(context)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: <Widget>[
            FushiIcon(icon, size: 20, color: foreground),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                message,
                style: context.fushiType.bodyMedium.copyWith(color: foreground),
              ),
            ),
            if (action != null) ...<Widget>[const SizedBox(width: 8), action],
          ],
        ),
      ),
    );
  }
}

/// 时间线的几何：每格的海报宽、时刻行与轴的高度。
@immutable
class _TimelineMetrics {
  const _TimelineMetrics({
    required this.page,
    required this.posterWidth,
    required this.gap,
    required this.timeHeight,
    required this.cardHeight,
    required this.compact,
  });

  factory _TimelineMetrics.of(BuildContext context, double maxWidth) {
    final bool compact = maxWidth < 600;
    final double posterWidth = compact ? 96 : 108;
    return _TimelineMetrics(
      page: discoveryPageInset(context),
      posterWidth: posterWidth,
      gap: 18,
      timeHeight: MediaQuery.textScalerOf(context).scale(16) * 1.5,
      cardHeight: DiscoveryPosterCard.extentFor(context, width: posterWidth),
      compact: compact,
    );
  }

  final double page;
  final double posterWidth;
  final double gap;
  final double timeHeight;
  final double cardHeight;
  final bool compact;

  static const double axisHeight = 24;
  static const double lineWidth = 2;

  double get cellWidth => posterWidth + gap;

  /// 当前时刻那一格的宽：放得下「20:14」与空心圆。
  double get nowWidth => 64;
  double get height => timeHeight + axisHeight + cardHeight + 8;
}

/// 一集：时刻 + 轴段 + 海报。
class _TimelineCell extends StatelessWidget {
  const _TimelineCell({
    required this.metrics,
    required this.time,
    required this.aired,
    required this.child,
  });

  final _TimelineMetrics metrics;

  /// null = 骨架。
  final String? time;
  final bool aired;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color axis = aired ? cs.primary : cs.outlineVariant;
    final String? label = time;
    return SizedBox(
      width: metrics.cellWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            height: metrics.timeHeight,
            child: label == null
                ? const Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FushiSkeleton(width: 44, height: 14),
                  )
                : Text(
                    label,
                    maxLines: 1,
                    style:
                        (aired
                                ? context.fushiType.titleMedium
                                : context.fushiType.titleMediumEmphasized)
                            .tabular
                            .copyWith(
                              color: aired ? cs.onSurfaceVariant : cs.onSurface,
                            ),
                  ),
          ),
          SizedBox(
            height: _TimelineMetrics.axisHeight,
            child: Stack(
              alignment: AlignmentDirectional.centerStart,
              children: <Widget>[
                Container(height: _TimelineMetrics.lineWidth, color: axis),
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: axis,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: metrics.posterWidth,
            height: metrics.cardHeight,
            child: child,
          ),
        ],
      ),
    );
  }
}

/// 轴上的当前时刻：主题色时间 + 空心圆，圆左侧是已播段、右侧是未播段。
class _NowMark extends StatelessWidget {
  const _NowMark({
    required this.metrics,
    required this.now,
    required this.hasPast,
  });

  final _TimelineMetrics metrics;
  final DateTime now;

  /// 前面有已播的一段（没有时圆左侧不画线）。
  final bool hasPast;

  static const double _ring = 22;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    Widget line(Color color) => Expanded(
      child: Container(height: _TimelineMetrics.lineWidth, color: color),
    );
    return SizedBox(
      key: const ValueKey<String>('video-discovery-airing-today-now'),
      width: metrics.nowWidth,
      child: Column(
        children: <Widget>[
          SizedBox(
            height: metrics.timeHeight,
            child: Center(
              child: Text(
                FushiTimeFormat.hourMinute(now),
                maxLines: 1,
                style: context.fushiType.labelLargeEmphasized.tabular.copyWith(
                  color: cs.primary,
                ),
              ),
            ),
          ),
          SizedBox(
            height: _TimelineMetrics.axisHeight,
            child: Row(
              children: <Widget>[
                line(hasPast ? cs.primary : Colors.transparent),
                Container(
                  width: _ring,
                  height: _ring,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: cs.primary, width: 4),
                  ),
                ),
                line(cs.outlineVariant),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
