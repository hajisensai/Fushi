/// Media tracking on the home page ([HomeWidgetKind.tracking]).
///
/// Two parts, both read from one [MediaTrackingHomeSnapshot] (the "Last
/// synced" view, shown while nothing blocks tracking, is
/// `home_tracking_feed.dart`):
/// - [HomeTrackingPanel]: the 2×1 home widget. It stays on the home page once
///   placed; with nothing to do it says so in one line. Users who never edited
///   their home page get it in the first layout only while something needs
///   them ([HomeTrackingSummary.needsAttention], the old automatic rule).
/// - [homeTrackingMark]: the state of one Continue entry (sent / not linked /
///   last send failed), drawn by the Continue component on the entry itself.
///
/// The detail (which titles, which errors, sync now, linking) lives on the
/// Tracking page (`media/tracking/page/tracking_page.dart`); the strip only
/// leads there.
library;

import 'dart:math' as math;

import 'package:fushi_core/fushi_core.dart' show MediaTrackingMappingRow;
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/pages/implementations/home_widget_rows.dart';
import 'package:fushi/src/pages/implementations/home_tracking_feed.dart'
    show homeTrackingKindIcon;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart'
    show FushiBorderRadius;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/pages/implementations/activity_feed.dart'
    show formatActivityRelativeTime;
import 'package:fushi/src/utils/components/fushi_continue_hero.dart'
    show FushiContinueMark;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// The numbers the strip shows, counted over the sites the user is signed in
/// to (enabled and with credentials). A site that is off or was never set up
/// contributes nothing.
class HomeTrackingSummary {
  const HomeTrackingSummary({
    required this.connected,
    required this.signInNeeded,
    required this.unlinked,
    required this.failed,
    required this.pending,
    required this.lastSyncAt,
    this.linked = 0,
  });

  factory HomeTrackingSummary.of(MediaTrackingHomeSnapshot snapshot) {
    int connected = 0;
    int signInNeeded = 0;
    int failed = 0;
    int pending = 0;
    int lastSyncAt = 0;
    final Set<String> connectedIds = <String>{};
    for (final MediaTrackingProviderStatus site in snapshot.sites) {
      if (!site.enabled || !site.configured) continue;
      connected++;
      connectedIds.add(site.providerId);
      if (site.unauthorized) signInNeeded++;
      failed += site.failures.length;
      pending += site.pending;
      if (site.lastSyncAt > lastSyncAt) lastSyncAt = site.lastSyncAt;
    }
    return HomeTrackingSummary(
      connected: connected,
      signInNeeded: signInNeeded,
      // Without a site to link to, "not linked" is not something to act on.
      unlinked: connected == 0 ? 0 : snapshot.unlinked.length,
      failed: failed,
      pending: pending,
      lastSyncAt: lastSyncAt,
      linked: <String>{
        for (final MediaTrackingMappingRow m in snapshot.mappings)
          if (connectedIds.contains(m.provider)) '${m.mediaType}|${m.mediaKey}',
      }.length,
    );
  }

  static const HomeTrackingSummary none = HomeTrackingSummary(
    connected: 0,
    signInNeeded: 0,
    unlinked: 0,
    failed: 0,
    pending: 0,
    lastSyncAt: 0,
  );

  /// Sites that are on and signed in.
  final int connected;

  /// Of those, sites that rejected the stored sign-in on the last sync.
  final int signInNeeded;

  /// Local items with progress that no site is linked to.
  final int unlinked;

  /// Updates whose last send failed (still queued, will be retried).
  final int failed;

  /// Updates waiting to be sent, failed ones included.
  final int pending;

  /// Latest sync attempt on any connected site (epoch ms; 0 = never).
  final int lastSyncAt;

  /// Local titles linked on at least one connected site (the "N linked" the
  /// collage block shows when nothing needs the user and nothing was sent
  /// yet; once something was sent, `HomeTrackingFeed` takes over).
  final int linked;

  /// Something the user has to do: sign in again, link a title, or look at a
  /// send that keeps failing.
  bool get needsAttention => signInNeeded > 0 || unlinked > 0 || failed > 0;
}

/// The strip's state text; the problems first, most blocking first.
String homeTrackingPanelText(HomeTrackingSummary summary, DateTime now) {
  if (summary.connected == 0) return t.home_tracking_panel_not_connected;
  final List<String> problems = <String>[
    if (summary.signInNeeded > 0) t.home_tracking_panel_sign_in,
    if (summary.unlinked > 0)
      t.home_tracking_panel_to_link(n: summary.unlinked),
    if (summary.failed > 0) t.home_tracking_panel_failed(n: summary.failed),
  ];
  if (problems.isNotEmpty) return problems.join(' · ');
  if (summary.pending > 0) {
    return t.media_tracking_pending_count(n: summary.pending);
  }
  if (summary.lastSyncAt <= 0) return t.media_tracking_all_synced;
  final String when = formatActivityRelativeTime(summary.lastSyncAt, now);
  return '${t.media_tracking_all_synced} · $when';
}

/// The short state for a half-width (one column) widget: a count instead of
/// the whole sentence ("3 to handle", "2 pending", "All sent").
String homeTrackingPanelShortText(HomeTrackingSummary summary) {
  if (summary.connected == 0) return t.home_tracking_panel_not_connected;
  final int problems = summary.signInNeeded + summary.unlinked + summary.failed;
  if (problems > 0) return t.home_tracking_panel_attention(n: problems);
  if (summary.pending > 0) {
    return t.media_tracking_pending_count(n: summary.pending);
  }
  return t.media_tracking_all_synced;
}

/// A tracking key a Continue entry can be linked under (a video is linked
/// either as itself or through its collection).
typedef HomeTrackingKey = ({TrackingMediaType type, String key});

/// The tracking state of one Continue entry, or null when there is nothing to
/// say: no site is connected, or the entry was never a candidate for tracking
/// (no link and not in the "not linked" list).
FushiContinueMark? homeTrackingMark({
  required MediaTrackingHomeSnapshot snapshot,
  required Iterable<HomeTrackingKey> keys,
}) {
  final Set<String> connected = <String>{
    for (final MediaTrackingProviderStatus site in snapshot.sites)
      if (site.enabled && site.configured) site.providerId,
  };
  if (connected.isEmpty) return null;
  final Set<String> wanted = <String>{
    for (final HomeTrackingKey k in keys)
      if (k.key.isNotEmpty) ...<String>{
        '${k.type.value}|${k.key}',
        // A row added from a media server is tracked by its server identity.
        for (final ({TrackingMediaType type, String key}) server
            in snapshot.mediaServerCoverage.keysOf(k.type.value, k.key))
          '${server.type.value}|${server.key}',
      },
  };
  if (wanted.isEmpty) return null;

  final Set<int> failedMappings = <int>{
    for (final MediaTrackingProviderStatus site in snapshot.sites)
      if (connected.contains(site.providerId))
        for (final MediaTrackingFailure failure in site.failures)
          failure.mappingId,
  };
  String nameOf(String siteId) => snapshot.siteNames[siteId] ?? siteId;

  final List<String> linkedSites = <String>[];
  String? failedSite;
  for (final MediaTrackingMappingRow mapping in snapshot.mappings) {
    if (!connected.contains(mapping.provider) ||
        !wanted.contains('${mapping.mediaType}|${mapping.mediaKey}')) {
      continue;
    }
    final String name = nameOf(mapping.provider);
    if (failedMappings.contains(mapping.id)) failedSite ??= name;
    if (!linkedSites.contains(name)) linkedSites.add(name);
  }
  if (failedSite != null) {
    return FushiContinueMark(
      icon: FushiIcons.syncProblem,
      label: t.home_tracking_mark_failed(site: failedSite),
      problem: true,
    );
  }
  if (linkedSites.isNotEmpty) {
    return FushiContinueMark(
      icon: FushiIcons.check,
      label: t.home_tracking_mark_linked(site: linkedSites.join(', ')),
    );
  }
  for (final MediaTrackingUnlinkedItem item in snapshot.unlinked) {
    if (wanted.contains('${item.mediaType.value}|${item.mediaKey}')) {
      return FushiContinueMark(
        icon: FushiIcons.linkOff,
        label: t.media_tracking_manual_required,
        problem: true,
      );
    }
  }
  return null;
}

/// One thing the Tracking widget lists when its cell is tall enough: a site to
/// sign in to again, an update that keeps failing, or a title to link.
/// [mediaKey] is '' for a site.
typedef HomeTrackingTodo = ({
  String title,
  String detail,
  IconData icon,
  bool problem,
  String mediaType,
  String mediaKey,
});

/// The cover of a tracked title, or null when the library has none.
typedef HomeTrackingTodoCover = Widget? Function(HomeTrackingTodo todo);

/// What needs the user, most blocking first (same order as the status text).
/// With no site connected: the sites that can be connected.
List<HomeTrackingTodo> homeTrackingTodos(MediaTrackingHomeSnapshot snapshot) {
  final List<MediaTrackingProviderStatus> connected =
      <MediaTrackingProviderStatus>[
        for (final MediaTrackingProviderStatus s in snapshot.sites)
          if (s.enabled && s.configured) s,
      ];
  String nameOf(String id) => snapshot.siteNames[id] ?? id;
  HomeTrackingTodo site(String id, String detail, {required bool problem}) => (
    title: nameOf(id),
    detail: detail,
    icon: problem ? FushiIcons.syncProblem : FushiIcons.sync,
    problem: problem,
    mediaType: '',
    mediaKey: '',
  );
  if (connected.isEmpty) {
    return <HomeTrackingTodo>[
      for (final MediaTrackingProviderStatus s in snapshot.sites)
        site(s.providerId, '', problem: false),
    ];
  }
  final Map<int, MediaTrackingMappingRow> links =
      <int, MediaTrackingMappingRow>{
        for (final MediaTrackingMappingRow m in snapshot.mappings) m.id: m,
      };
  // One title can be linked by several entries (volume, chapter): list it once
  // per site.
  final Set<String> listed = <String>{};
  return <HomeTrackingTodo>[
    for (final MediaTrackingProviderStatus s in connected)
      if (s.unauthorized)
        site(s.providerId, t.home_tracking_panel_sign_in, problem: true),
    for (final MediaTrackingProviderStatus s in connected)
      for (final MediaTrackingFailure f in s.failures)
        if (listed.add('${s.providerId}|${f.mediaTitle}|${f.subjectName}'))
          (
            title: f.mediaTitle.isEmpty ? f.subjectName : f.mediaTitle,
            detail: t.home_tracking_mark_failed(site: nameOf(s.providerId)),
            icon: homeTrackingKindIcon(links[f.mappingId]?.kind ?? ''),
            problem: true,
            mediaType: links[f.mappingId]?.mediaType ?? '',
            mediaKey: links[f.mappingId]?.mediaKey ?? '',
          ),
    for (final MediaTrackingUnlinkedItem i in snapshot.unlinked)
      (
        title: i.mediaTitle,
        detail: i.hasSuggestions
            ? t.media_tracking_reason_suggestions
            : t.media_tracking_manual_required,
        icon: homeTrackingKindIcon(i.kind.value),
        problem: false,
        mediaType: i.mediaType.value,
        mediaKey: i.mediaKey,
      ),
  ];
}

/// The home Tracking widget ([HomeWidgetKind.tracking], 2×1). Whether it is
/// mounted is the dashboard's call (the Media tracking module); once on the
/// home page it stays, and with nothing to do it shrinks to one line ("All
/// sent").
class HomeTrackingPanel extends StatelessWidget {
  const HomeTrackingPanel({
    super.key,
    required this.summary,
    required this.onOpen,
    this.todos = const <HomeTrackingTodo>[],
    this.coverOf,
  });

  final HomeTrackingSummary summary;

  /// Listed under the status line when the cell is tall enough
  /// ([homeTrackingTodos]).
  final List<HomeTrackingTodo> todos;
  final HomeTrackingTodoCover? coverOf;

  /// Opens the Tracking page (widget and button alike).
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final bool attention = summary.needsAttention;
    final bool action = attention || summary.connected == 0;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        // Laid out from the real cell size: a short cell is one dense line, a
        // taller one gives the status text more lines; a half-width (one
        // column) cell shows a count and an icon button, not the sentence.
        final bool dense = homeWidgetIsDense(c.maxHeight);
        final bool narrow = !homeWidgetIsWide(c.maxWidth);
        final String text = narrow
            ? homeTrackingPanelShortText(summary)
            : homeTrackingPanelText(summary, DateTime.now());
        final String actionLabel = summary.connected == 0
            ? t.home_tracking_panel_connect
            : t.home_tracking_panel_review;
        return HomeWidgetFrame(
          key: const ValueKey<String>('home-tracking-panel'),
          tapKey: const ValueKey<String>('home-tracking-panel-open'),
          title: t.home_tracking_panel_title,
          icon: attention ? FushiIcons.syncProblem : FushiIcons.sync,
          dense: dense,
          attention: attention,
          onTap: onOpen,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) {
              final HomeWidgetStyle style = HomeWidgetStyle.of(context);
              // Apple：要处理的状态只把小标题染成 destructive（Health 摘要卡口径），
              // 正文仍是 label；行尾是 tertiaryLabel 的 chevron，不是强调色箭头。
              final _TrackingSkin skin = _TrackingSkin.of(context);
              final TextStyle textStyle = context.fushiType.bodyMedium.copyWith(
                fontWeight: FontWeight.w600,
                color:
                    skin.textColor(context, attention: attention) ??
                    style.foreground,
              );
              // A tall cell keeps the status as a head line and lists what is
              // behind it, instead of one sentence in the middle of nothing.
              // Wide enough for the whole sentence: one line is all it needs.
              final double rowMin = MediaQuery.textScalerOf(
                context,
              ).scale(kHomeWidgetRowMin);
              // One line as well when two would push the second title out.
              final bool roomy =
                  narrow ||
                  box.maxWidth >= _kOneLineHeadWidth ||
                  box.maxHeight <
                      math.max(
                            36,
                            homeWidgetLineHeight(context, textStyle) * 2,
                          ) +
                          _kHeadGap +
                          rowMin * 2;
              final double headHeight = roomy
                  ? math.max(28, homeWidgetLineHeight(context, textStyle))
                  : math.max(36, homeWidgetLineHeight(context, textStyle) * 2);
              final bool list =
                  todos.isNotEmpty &&
                  box.maxHeight >= headHeight + _kHeadGap + rowMin;
              final int lines = dense
                  ? 1
                  : homeWidgetLinesFor(
                      list ? headHeight : box.maxHeight,
                      homeWidgetLineHeight(context, textStyle),
                      max: 6,
                    );
              final Widget head = AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                switchInCurve: FushiMotion.enter,
                switchOutCurve: FushiMotion.exit,
                layoutBuilder: (Widget? current, List<Widget> previous) =>
                    Stack(
                      alignment: AlignmentDirectional.centerStart,
                      children: <Widget>[...previous, ?current],
                    ),
                child: Row(
                  // Keyed by the text: a change of state cross-fades instead of
                  // jumping.
                  key: ValueKey<String>(text),
                  spacing: 8,
                  children: <Widget>[
                    if (!action && summary.pending == 0)
                      FushiIcon(
                        FushiIcons.check,
                        size: 18,
                        color: style.accent,
                      ),
                    Expanded(
                      child: Text(
                        text,
                        key: const ValueKey<String>('home-tracking-panel-text'),
                        maxLines: lines,
                        overflow: TextOverflow.ellipsis,
                        style: textStyle,
                      ),
                    ),
                    if (action && narrow)
                      FushiIconButton(
                        key: const ValueKey<String>(
                          'home-tracking-panel-action',
                        ),
                        icon: skin.actionIcon,
                        tooltip: actionLabel,
                        size: skin.actionIconSize(context),
                        // 28 高：窄网格一行高的格子里内容区只有 ~30。
                        padding: const EdgeInsets.all(4),
                        enabledColor: skin.actionColor(context) ?? style.accent,
                        onTap: onOpen,
                      )
                    else if (action)
                      HomeCapsuleButton(
                        key: const ValueKey<String>(
                          'home-tracking-panel-action',
                        ),
                        prominent: false,
                        onPressed: onOpen,
                        label: actionLabel,
                      ),
                  ],
                ),
              );
              final Widget rows = HomeWidgetRowList(
                key: const ValueKey<String>('home-tracking-panel-list'),
                count: todos.length,
                rowBuilder: (BuildContext context, int i, double height) =>
                    _todoRow(context, todos[i], height),
              );
              if (!list &&
                  todos.isNotEmpty &&
                  box.maxWidth >= _kSideListMinWidth &&
                  box.maxHeight >= rowMin) {
                return Row(
                  spacing: 28,
                  children: <Widget>[
                    SizedBox(width: _kSideHeadWidth, child: head),
                    Expanded(child: Align(child: rows)),
                  ],
                );
              }
              if (!list) {
                // A tall cell with nothing to list: icon, status and button
                // stacked in the middle, not one line lost in an empty card.
                final bool stacked =
                    box.maxHeight >=
                    MediaQuery.textScalerOf(context).scale(_kStackedMinHeight);
                if (!stacked) return head;
                return Center(
                  key: const ValueKey<String>('home-tracking-panel-stacked'),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 10,
                    children: <Widget>[
                      FushiIcon(
                        attention
                            ? FushiIcons.syncProblem
                            : action
                            ? FushiIcons.sync
                            : FushiIcons.check,
                        size: 32,
                        color: action ? style.muted : style.accent,
                      ),
                      Flexible(
                        child: Text(
                          text,
                          key: const ValueKey<String>(
                            'home-tracking-panel-text',
                          ),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: textStyle,
                        ),
                      ),
                      if (action)
                        HomeCapsuleButton(
                          key: const ValueKey<String>(
                            'home-tracking-panel-action',
                          ),
                          prominent: false,
                          onPressed: onOpen,
                          label: actionLabel,
                        ),
                    ],
                  ),
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(height: headHeight, child: head),
                  const SizedBox(height: _kHeadGap),
                  Expanded(child: rows),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _todoRow(BuildContext context, HomeTrackingTodo todo, double height) {
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    final Color error = Theme.of(context).colorScheme.error;
    final Widget? cover = todo.mediaKey.isEmpty ? null : coverOf?.call(todo);
    return HomeWidgetRow(
      title: todo.title,
      subtitle: todo.detail.isEmpty ? null : todo.detail,
      subtitleColor: todo.problem ? error : null,
      leading: cover == null
          ? HomeWidgetRowIcon(
              todo.icon,
              color: todo.problem ? error : style.muted,
            )
          : ExcludeSemantics(
              child: ClipRRect(
                borderRadius: FushiBorderRadius.chip,
                child: SizedBox(
                  width: 24,
                  height: math.min(36, height - 4),
                  child: cover,
                ),
              ),
            ),
    );
  }
}

/// Between the status line and the list.
const double _kHeadGap = 6;

/// From this height on a cell without a list stacks its content in the middle.
const double _kStackedMinHeight = 110;

/// A one-row cell this wide lists the first titles beside the status, which
/// then keeps [_kSideHeadWidth].
const double _kSideListMinWidth = 520;
const double _kSideHeadWidth = 320;

/// From this width on the status sentence fits on one line.
const double _kOneLineHeadWidth = 480;

/// The big figure of the collage block: the titles waiting to be linked while
/// there are any, otherwise the linked titles.
int homeTrackingPosterFigure(HomeTrackingSummary summary) =>
    summary.unlinked > 0 ? summary.unlinked : summary.linked;

/// The chips under the figure of the collage block: the problems other than
/// "to link" (that one is the figure), or, when nothing needs the user, what
/// is still queued and when the last sync ran.
List<String> homeTrackingPosterChips(
  HomeTrackingSummary summary,
  DateTime now,
) {
  if (summary.connected == 0) return const <String>[];
  if (summary.needsAttention) {
    return <String>[
      if (summary.signInNeeded > 0) t.home_tracking_panel_sign_in,
      if (summary.failed > 0) t.home_tracking_panel_failed(n: summary.failed),
    ];
  }
  return <String>[
    if (summary.pending > 0) t.media_tracking_pending_count(n: summary.pending),
    if (summary.lastSyncAt > 0)
      formatActivityRelativeTime(summary.lastSyncAt, now),
  ];
}

/// 追踪面板（非海报色块）在两套设计系统下的取值（页面级皮肤契约）。
sealed class _TrackingSkin implements FushiSkinStyle {
  const _TrackingSkin();

  static _TrackingSkin of(BuildContext context) =>
      fushiStyleByContentSkin<_TrackingSkin>(
        context,
        material: () => const _TrackingMaterialSkin(),
        apple: () => const _TrackingAppleSkin(),
      );

  /// 正文色；null = 跟面板前景色。
  Color? textColor(BuildContext context, {required bool attention});

  /// 窄格里的「去处理」箭头。
  IconData get actionIcon;

  double actionIconSize(BuildContext context);

  /// 箭头颜色；null = 面板强调色。
  Color? actionColor(BuildContext context);
}

/// M3E：要处理的状态整句染 error。
final class _TrackingMaterialSkin extends _TrackingSkin {
  const _TrackingMaterialSkin();

  @override
  Color? textColor(BuildContext context, {required bool attention}) =>
      attention ? Theme.of(context).colorScheme.error : null;

  @override
  IconData get actionIcon => FushiIcons.forward;

  @override
  double actionIconSize(BuildContext context) => 20;

  @override
  Color? actionColor(BuildContext context) => null;
}

/// Apple：要处理的状态只把小标题染成 destructive（Health 摘要卡口径），正文仍是
/// label；行尾是 tertiaryLabel 的 chevron，不是强调色箭头。
final class _TrackingAppleSkin extends _TrackingSkin {
  const _TrackingAppleSkin();

  @override
  Color? textColor(BuildContext context, {required bool attention}) =>
      appleColorsOf(context).label;

  @override
  IconData get actionIcon => CupertinoIcons.chevron_forward;

  @override
  double actionIconSize(BuildContext context) =>
      FushiAppleMetrics.of(context).chevronSize;

  @override
  Color? actionColor(BuildContext context) =>
      appleColorsOf(context).tertiaryLabel;
}
