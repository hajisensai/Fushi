import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/apple/apple_download_task_slice.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart'
    show DownloadTaskCoverThumb;
import 'package:fushi/src/media/downloads/subscription_episodes.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/pages/implementations/activity_feed.dart'
    show formatActivityRelativeTime;
import 'package:fushi/src/pages/implementations/bt_site_settings_route.dart';
import 'package:fushi/src/pages/implementations/remote_subscriptions_section.dart';
import 'package:fushi/src/pages/implementations/video_download_subscription_edit_dialog.dart';
import 'package:fushi/src/pages/shared/fushi_header_search_keys.dart'
    show FushiSearchFocusKeys;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ContextMenuTrigger;
import 'package:fushi/src/sync/app_download_host.dart' show AppSubscriptionHost;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme, isGlassDesign;
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInset;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart'
    show FushiStatusTone, fushiStatusColor;
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        MediaSourceRow,
        VideoDownloadJobRow,
        VideoDownloadSubscriptionItemRow,
        VideoDownloadSubscriptionRow;
import 'package:fushi/src/media/video/download/video_download_error_presentation.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_auto_disable.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart'
    show
        VideoDownloadSubscriptionConfigIssue,
        isVideoSubscriptionBtSiteMissingError,
        kVideoSubscriptionCheckFailedError;
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart'
    show
        HostSubscriptionHost,
        HostSubscriptionRejected,
        VideoDownloadSubscriptionRuleEdit;
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

typedef VideoDownloadSubscriptionAction =
    Future<void> Function(VideoDownloadSubscriptionRow subscription);

typedef VideoDownloadSubscriptionToggle =
    Future<void> Function(
      VideoDownloadSubscriptionRow subscription,
      bool enabled,
    );

typedef VideoDownloadSubscriptionEpisodeRetry =
    Future<void> Function(
      VideoDownloadSubscriptionRow subscription,
      SubscriptionEpisodeCell cell,
    );

/// 订阅列表的排序维度（会话级）。
enum VideoDownloadSubscriptionSort {
  createdDesc,
  titleAsc,
  lastCheckedDesc,
  lastMatchedDesc,
}

/// 搜索过滤：标题与搜索词任一命中即留（库页同一套归一化口径）。纯函数。
List<VideoDownloadSubscriptionRow> filterVideoDownloadSubscriptions(
  List<VideoDownloadSubscriptionRow> subscriptions,
  String query,
) => filterByMediaSearch(
  subscriptions,
  query,
  (VideoDownloadSubscriptionRow row) => <String>[row.title, row.searchQuery],
);

/// 按 [sort] 返回新的有序列表。纯函数，稳定 tiebreak createdAt 倒序 + id。
List<VideoDownloadSubscriptionRow> sortedVideoDownloadSubscriptions(
  List<VideoDownloadSubscriptionRow> subscriptions,
  VideoDownloadSubscriptionSort sort,
) {
  int byCreatedDesc(
    VideoDownloadSubscriptionRow a,
    VideoDownloadSubscriptionRow b,
  ) {
    final int byCreated = b.createdAt.compareTo(a.createdAt);
    return byCreated != 0
        ? byCreated
        : a.subscriptionId.compareTo(b.subscriptionId);
  }

  int byNullableDesc(int? a, int? b) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return b.compareTo(a);
  }

  final List<VideoDownloadSubscriptionRow> out =
      List<VideoDownloadSubscriptionRow>.of(subscriptions);
  switch (sort) {
    case VideoDownloadSubscriptionSort.createdDesc:
      out.sort(byCreatedDesc);
    case VideoDownloadSubscriptionSort.titleAsc:
      out.sort((
        VideoDownloadSubscriptionRow a,
        VideoDownloadSubscriptionRow b,
      ) {
        final int byTitle = a.title.toLowerCase().compareTo(
          b.title.toLowerCase(),
        );
        return byTitle != 0 ? byTitle : byCreatedDesc(a, b);
      });
    case VideoDownloadSubscriptionSort.lastCheckedDesc:
      out.sort((
        VideoDownloadSubscriptionRow a,
        VideoDownloadSubscriptionRow b,
      ) {
        final int byChecked = byNullableDesc(a.lastCheckedAt, b.lastCheckedAt);
        return byChecked != 0 ? byChecked : byCreatedDesc(a, b);
      });
    case VideoDownloadSubscriptionSort.lastMatchedDesc:
      out.sort((
        VideoDownloadSubscriptionRow a,
        VideoDownloadSubscriptionRow b,
      ) {
        final int byMatched = byNullableDesc(a.lastMatchedAt, b.lastMatchedAt);
        return byMatched != 0 ? byMatched : byCreatedDesc(a, b);
      });
  }
  return out;
}

/// 「下载 › 订阅」：左栏按状态筛选，正文一行一部、每集一格。
///
/// 数据都来自本机库表（订阅、跟踪到的集、下载任务、刮削出的季集），这里只负责订阅
/// 这几条流并转交 [VideoDownloadSubscriptionsView]。所有写操作只经
/// [AppSubscriptionHost]（与桌面控制通道同一份），页面不直接写库；编辑走窄合并
/// （[showVideoDownloadSubscriptionEditDialog] + 白名单列），逐集历史绝不清。
class VideoDownloadSubscriptionsPanel extends ConsumerStatefulWidget {
  const VideoDownloadSubscriptionsPanel({
    super.key,
    this.onOpenSettings,
    this.onOpenDiscover,
  });

  /// 打开下载设置。
  final VoidCallback? onOpenSettings;

  /// 去「发现」页签；null = 这台设备没有发现页。
  final VoidCallback? onOpenDiscover;

  @override
  ConsumerState<VideoDownloadSubscriptionsPanel> createState() =>
      _VideoDownloadSubscriptionsPanelState();
}

class _VideoDownloadSubscriptionsPanelState
    extends ConsumerState<VideoDownloadSubscriptionsPanel>
    with StateResourceScope<VideoDownloadSubscriptionsPanel> {
  FushiDatabase get _database => ref.read(appProvider).database;

  List<VideoDownloadSubscriptionRow>? _subscriptions;
  bool _failed = false;
  Map<String, List<VideoDownloadSubscriptionItemRow>> _items =
      const <String, List<VideoDownloadSubscriptionItemRow>>{};
  Map<String, VideoDownloadJobRow> _jobs =
      const <String, VideoDownloadJobRow>{};
  Map<String, SubscriptionSeasonFacts> _facts =
      const <String, SubscriptionSeasonFacts>{};

  /// 季集事实按这个指纹决定要不要重查：订阅变了，或有任务走完（会绑上本地视频）。
  String _factsKey = '';
  int _factsEpoch = 0;

  bool _checkingAll = false;

  /// 本机订阅操作的唯一入口（与桌面控制通道同一份，见 [AppSubscriptionHost]）。
  AppSubscriptionHost get _host =>
      ref.read(appProvider).downloadCenter.full.appDownloadHost.subscriptions;

  /// host 拒绝（没有下载后端 / 订阅已停用等）→ 提示，不当成未捕获错误。
  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } on HostSubscriptionRejected catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        FushiSnackBar(
          content: Text(switch (e.reason) {
            'unsupported' => t.download_backend_not_configured,
            'disabled' => t.download_subscription_disabled_enable_first,
            _ => e.message,
          }),
        ),
      );
    }
  }

  Future<void> _setAutoDisableDays(int days) async {
    await writeVideoDownloadSubscriptionAutoDisableDays(
      ref.read(preferencesRepositoryProvider),
      days,
    );
    if (mounted) setState(() {});
  }

  Future<void> _setEnabled(
    VideoDownloadSubscriptionRow subscription,
    bool enabled,
  ) => _guard(() => _host.setEnabled(subscription.subscriptionId, enabled));

  Future<void> _checkOne(VideoDownloadSubscriptionRow subscription) async {
    if (!subscription.enabled) return;
    await _guard(() => _host.checkNow(subscription.subscriptionId));
  }

  Future<void> _checkAll() async {
    if (_checkingAll) return;
    setState(() => _checkingAll = true);
    try {
      await _guard(() => _host.checkNow(null));
    } finally {
      if (mounted) setState(() => _checkingAll = false);
    }
  }

  Future<void> _delete(VideoDownloadSubscriptionRow subscription) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.download_subscription_delete,
      message: t.download_subscription_delete_confirm(
        title: subscription.title,
      ),
      icon: FushiIcons.delete,
      confirmLabel: t.dialog_delete,
      destructive: true,
    );
    if (!confirmed) return;
    await _guard(() => _host.delete(subscription.subscriptionId));
  }

  /// 编辑订阅（窄合并，见 [HostSubscriptionHost.update]）：只写白名单列（搜索词 /
  /// 起始集 / 字幕策略 / 目标来源 / 版本规则），items 历史与其余调度状态一概不动——
  /// 「改规则不清历史」。
  Future<void> _edit(VideoDownloadSubscriptionRow subscription) async {
    final AppModel appModel = ref.read(appProvider);
    final List<MediaSourceRow> sources = await appModel.downloadCenter
        .getManagedVideoDownloadSources();
    if (!mounted) return;
    if (sources.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        FushiSnackBar(content: Text(t.download_no_managed_video_source)),
      );
      return;
    }
    final VideoDownloadSubscriptionEdit? result =
        await showVideoDownloadSubscriptionEditDialog(
          context: context,
          subscription: subscription,
          sources: sources,
        );
    if (result == null || !mounted) return;
    await _guard(
      () => _host.update(
        subscription.subscriptionId,
        VideoDownloadSubscriptionRuleEdit(
          searchQuery: Value<String>(result.searchQuery),
          startAfterEpisode: Value<int?>(result.startAfterEpisode),
          subtitlePolicy: Value<String>(result.subtitlePolicy.name),
          // 用户没动过目标来源就**不写这一列**（result.targetSourceId 为 null）。
          // 无条件写会在原绑定当前不可用时把它改写成别的库，见
          // [VideoDownloadSubscriptionEdit.targetSourceId] 的说明。
          targetSourceId: result.targetSourceId == null
              ? const Value<int?>.absent()
              : Value<int?>(result.targetSourceId),
          // 字幕组 / 分辨率 / 标题关键词：同样只在用户改过时写（null = 没动）。
          filterJson: result.filterJson == null
              ? const Value<String>.absent()
              : Value<String>(result.filterJson!),
        ),
      ),
    );
  }

  /// 重试一集：有任务就重试那条任务；还没建成任务的（入队就失败了）重新检查订阅。
  Future<void> _retryEpisode(
    VideoDownloadSubscriptionRow subscription,
    SubscriptionEpisodeCell cell,
  ) async {
    final VideoDownloadJobRow? job = cell.job;
    if (job == null) {
      await _checkOne(subscription);
      return;
    }
    await ref
        .read(downloadCenterProvider)
        .full
        .videoDownloadPipelineService
        ?.retryJob(job.jobId);
  }

  @override
  void initState() {
    super.initState();
    ownSubscription(
      _database.watchVideoDownloadSubscriptions().listen(
        (List<VideoDownloadSubscriptionRow> rows) {
          if (!mounted) return;
          setState(() {
            _subscriptions = rows;
            _failed = false;
          });
          _refreshFacts();
        },
        onError: (Object _) {
          if (mounted) setState(() => _failed = true);
        },
      ),
    );
    ownSubscription(
      watchSubscriptionItems(_database).listen((
        Map<String, List<VideoDownloadSubscriptionItemRow>> items,
      ) {
        if (mounted) setState(() => _items = items);
      }),
    );
    ownSubscription(
      _database.watchVideoDownloadJobs().listen((
        List<VideoDownloadJobRow> jobs,
      ) {
        if (!mounted) return;
        setState(
          () => _jobs = <String, VideoDownloadJobRow>{
            for (final VideoDownloadJobRow job in jobs) job.jobId: job,
          },
        );
        _refreshFacts();
      }),
    );
  }

  Future<void> _refreshFacts() async {
    final List<VideoDownloadSubscriptionRow>? rows = _subscriptions;
    if (rows == null) return;
    final String key = <String>[
      for (final VideoDownloadSubscriptionRow row in rows)
        '${row.subscriptionId}:${row.season}:${row.collectionId}:'
            '${row.metadataProvider}:${row.externalId}',
      for (final VideoDownloadJobRow job in _jobs.values)
        '${job.jobId}:${job.lifecycle}:${job.stage}',
    ].join('|');
    if (key == _factsKey) return;
    _factsKey = key;
    final int epoch = ++_factsEpoch;
    final Map<String, SubscriptionSeasonFacts> facts =
        await loadSubscriptionSeasonFacts(_database, rows);
    if (mounted && epoch == _factsEpoch) setState(() => _facts = facts);
  }

  @override
  Widget build(BuildContext context) {
    final List<VideoDownloadSubscriptionRow>? subscriptions = _subscriptions;
    if (subscriptions == null) {
      return _failed
          ? FushiPlaceholderMessage(
              icon: FushiIcons.error,
              message: t.error_load_failed,
              tone: FushiPlaceholderTone.error,
            )
          : const FushiLoadingView();
    }
    final int autoDisableDays = ref.watch(
      preferencesRepositoryProvider.select(
        readVideoDownloadSubscriptionAutoDisableDays,
      ),
    );
    return VideoDownloadSubscriptionsView(
      subscriptions: subscriptions,
      items: _items,
      jobs: _jobs,
      seasonFacts: _facts,
      checkingAll: _checkingAll,
      onCheckAll: _checkAll,
      onToggle: _setEnabled,
      onCheck: _checkOne,
      onDelete: _delete,
      onEdit: _edit,
      onRetryEpisode: _retryEpisode,
      autoDisableDays: autoDisableDays,
      onAutoDisableDaysChanged: _setAutoDisableDays,
      onOpenSettings: widget.onOpenSettings,
      onOpenDiscover: widget.onOpenDiscover,
      remoteSection: const RemoteSubscriptionsSection(),
    );
  }
}

/// 可注入动作的纯 UI，窄屏和交互测试不依赖完整 [AppModel]。
///
/// @design dual
/// Fushi / 墨水屏：平铺行 + 分隔线；Apple：一张 inset 分组卡，行可左右滑（立即检查、
/// 删除）。左栏的三种画法由 [BrowseRailScaffold] 决定。
class VideoDownloadSubscriptionsView extends StatefulWidget {
  const VideoDownloadSubscriptionsView({
    required this.subscriptions,
    required this.checkingAll,
    required this.onCheckAll,
    required this.onToggle,
    required this.onCheck,
    required this.onDelete,
    this.items = const <String, List<VideoDownloadSubscriptionItemRow>>{},
    this.jobs = const <String, VideoDownloadJobRow>{},
    this.seasonFacts = const <String, SubscriptionSeasonFacts>{},
    this.onEdit,
    this.onRetryEpisode,
    this.remoteSection,
    this.autoDisableDays = 0,
    this.onAutoDisableDaysChanged,
    this.onOpenSettings,
    this.onOpenDiscover,
    this.now,
    super.key,
  });

  final List<VideoDownloadSubscriptionRow> subscriptions;

  /// 每条订阅跟踪到的集（键 = subscriptionId）。
  final Map<String, List<VideoDownloadSubscriptionItemRow>> items;

  /// 全部下载任务（键 = jobId）。
  final Map<String, VideoDownloadJobRow> jobs;

  /// 已刮削作品的季集事实；没有这一项就不知道总集数。
  final Map<String, SubscriptionSeasonFacts> seasonFacts;

  /// 已配对 host 上的订阅（host 自己跑的那些），挂在本地列表上方；null = 不显示。
  final Widget? remoteSection;
  final bool checkingAll;
  final Future<void> Function() onCheckAll;
  final VideoDownloadSubscriptionToggle onToggle;
  final VideoDownloadSubscriptionAction onCheck;
  final VideoDownloadSubscriptionAction onDelete;

  /// null = 宿主不支持编辑，不渲染编辑入口。
  final VideoDownloadSubscriptionAction? onEdit;

  /// null = 失败的集不给重试入口。
  final VideoDownloadSubscriptionEpisodeRetry? onRetryEpisode;

  /// 追更订阅多久（天）没更新就自动关闭；0 = 从不。
  final int autoDisableDays;

  /// null = 不显示「自动关闭」档位菜单。
  final ValueChanged<int>? onAutoDisableDaysChanged;

  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenDiscover;

  /// 测试用的当前时刻。
  final DateTime? now;

  @override
  State<VideoDownloadSubscriptionsView> createState() =>
      _VideoDownloadSubscriptionsViewState();
}

/// 一条订阅连同派生出的格子。
typedef _SubscriptionRowData = ({
  VideoDownloadSubscriptionRow subscription,
  List<VideoDownloadSubscriptionItemRow> items,
  List<SubscriptionEpisodeCell> cells,
  SubscriptionSeasonFacts? facts,
  Map<String, VideoDownloadJobRow> jobs,
});

class _VideoDownloadSubscriptionsViewState
    extends State<VideoDownloadSubscriptionsView> {
  final Set<String> _busy = <String>{};
  final Set<String> _expanded = <String>{};
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  SubscriptionFilter _filter = SubscriptionFilter.all;
  VideoDownloadSubscriptionSort _sort =
      VideoDownloadSubscriptionSort.createdDesc;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _run(
    String subscriptionId,
    Future<void> Function() action,
  ) async {
    if (_busy.contains(subscriptionId)) return;
    setState(() => _busy.add(subscriptionId));
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy.remove(subscriptionId));
    }
  }

  static String _sortLabel(VideoDownloadSubscriptionSort sort) =>
      switch (sort) {
        VideoDownloadSubscriptionSort.createdDesc =>
          t.subscription_sort_created,
        VideoDownloadSubscriptionSort.titleAsc => t.sort_title,
        VideoDownloadSubscriptionSort.lastCheckedDesc =>
          t.subscription_sort_last_checked,
        VideoDownloadSubscriptionSort.lastMatchedDesc =>
          t.subscription_sort_last_matched,
      };

  static String autoDisablePeriodLabel(int days) => days >= 365
      ? t.subscription_auto_disable_one_year
      : t.subscription_auto_disable_half_year;

  static String _autoDisableChoiceLabel(int days) => days <= 0
      ? t.subscription_auto_disable_never
      : autoDisablePeriodLabel(days);

  static String _filterLabel(SubscriptionFilter filter) => switch (filter) {
    SubscriptionFilter.all => t.subscription_filter_all,
    SubscriptionFilter.airing => t.subscription_filter_airing,
    SubscriptionFilter.problem => t.subscription_filter_problem,
    SubscriptionFilter.finished => t.subscription_filter_finished,
  };

  static IconData _filterIcon(SubscriptionFilter filter) => switch (filter) {
    SubscriptionFilter.all => FushiIcons.gridView,
    SubscriptionFilter.airing => FushiIcons.notifications,
    SubscriptionFilter.problem => FushiIcons.error,
    SubscriptionFilter.finished => FushiIcons.check,
  };

  List<BrowseRailSection> _railSections(List<_SubscriptionRowData> rows) {
    if (widget.subscriptions.isEmpty) return const <BrowseRailSection>[];
    return <BrowseRailSection>[
      BrowseRailSection(
        id: 'filter',
        items: <BrowseRailItem>[
          for (final SubscriptionFilter filter in SubscriptionFilter.values)
            BrowseRailItem(
              id: filter.name,
              title: _filterLabel(filter),
              icon: _filterIcon(filter),
              selected: _filter == filter,
              count: rows
                  .where((_SubscriptionRowData row) => _matches(row, filter))
                  .length,
              onSelect: () => setState(() => _filter = filter),
            ),
        ],
      ),
    ];
  }

  bool _matches(_SubscriptionRowData row, SubscriptionFilter filter) =>
      subscriptionMatchesFilter(
        filter,
        subscription: row.subscription,
        cells: row.cells,
        facts: row.facts,
      );

  @override
  Widget build(BuildContext context) {
    final DateTime now = widget.now ?? DateTime.now();
    final List<_SubscriptionRowData> searched = <_SubscriptionRowData>[
      for (final VideoDownloadSubscriptionRow subscription
          in sortedVideoDownloadSubscriptions(
            filterVideoDownloadSubscriptions(
              widget.subscriptions,
              _search.text,
            ),
            _sort,
          ))
        (
          subscription: subscription,
          items:
              widget.items[subscription.subscriptionId] ??
              const <VideoDownloadSubscriptionItemRow>[],
          cells: subscriptionEpisodeCells(
            subscription: subscription,
            items:
                widget.items[subscription.subscriptionId] ??
                const <VideoDownloadSubscriptionItemRow>[],
            jobs: widget.jobs,
            facts: widget.seasonFacts[subscription.subscriptionId],
            now: now,
          ),
          facts: widget.seasonFacts[subscription.subscriptionId],
          jobs: widget.jobs,
        ),
    ];
    final List<_SubscriptionRowData> visible = <_SubscriptionRowData>[
      for (final _SubscriptionRowData row in searched)
        if (_matches(row, _filter)) row,
    ];
    return BrowseRailScaffold(
      focusIdPrefix: 'browse-subscriptions-rail',
      sections: _railSections(searched),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) =>
            _buildList(context, visible, now, constraints.maxWidth),
      ),
    );
  }

  Widget _buildList(
    BuildContext context,
    List<_SubscriptionRowData> visible,
    DateTime now,
    double maxWidth,
  ) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    final double chromeInset = FushiFloatingChromeInset.of(context);
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    final bool wide = maxWidth - page * 2 >= 640;
    final Widget body = visible.isEmpty
        ? SliverFillRemaining(hasScrollBody: false, child: _buildEmpty())
        : SliverPadding(
            padding: EdgeInsets.fromLTRB(page, 0, page, bottomInset + 24),
            sliver: SliverList.builder(
              itemCount: visible.length,
              itemBuilder: (BuildContext context, int index) =>
                  FushiStaggeredEntrance(
                    key: ValueKey<String>(
                      'subscription-entry-${visible[index].subscription.subscriptionId}',
                    ),
                    index: index,
                    child: _buildRow(
                      context,
                      visible[index],
                      now,
                      index: index,
                      count: visible.length,
                      wide: wide,
                    ),
                  ),
            ),
          );
    return FushiSearchFocusKeys(
      focusNode: _searchFocus,
      controller: _search,
      child: FushiEntranceScope(
        replayKey: (_sort, _filter),
        child: FushiRefreshIndicator(
          onRefresh: widget.onCheckAll,
          child: CustomScrollView(
            key: const PageStorageKey<String>('video-subscription-list'),
            slivers: <Widget>[
              SliverToBoxAdapter(child: SizedBox(height: chromeInset)),
              if (widget.remoteSection != null)
                SliverToBoxAdapter(child: widget.remoteSection),
              if (widget.subscriptions.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(page, 8, page, 0),
                  sliver: SliverToBoxAdapter(
                    child: _buildToolbar(context, wide: wide),
                  ),
                ),
              body,
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    if (widget.subscriptions.isNotEmpty) {
      return FushiPlaceholderMessage(
        icon: FushiIcons.searchOff,
        message: t.subscription_no_match,
      );
    }
    return FushiPlaceholderMessage(
      icon: FushiIcons.notifications,
      message: t.download_subscription_empty_title,
      detail: t.download_subscription_empty_body,
      action: widget.onOpenDiscover == null
          ? null
          : FushiFilledButton(
              key: const ValueKey<String>('video-subscription-empty-discover'),
              onPressed: widget.onOpenDiscover,
              child: Text(t.subscription_empty_discover),
            ),
    );
  }

  // ───────────── 搜索行与图例 ─────────────

  Widget _buildToolbar(BuildContext context, {required bool wide}) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool anyEnabled = widget.subscriptions.any(
      (VideoDownloadSubscriptionRow row) => row.enabled,
    );
    // Apple 外壳的导航栏已经有设置，页内不重复。
    final bool shellTools =
        isGlassDesign(context) &&
        FushiShellTitleScope.maybeActionsSlotOf(context) != null;
    final Widget checkIcon = widget.checkingAll
        ? const SizedBox.square(
            dimension: 18,
            child: FushiCircularProgressIndicator.adaptive(strokeWidth: 2),
          )
        : const FushiIcon(FushiIcons.refresh, size: 18);
    final VoidCallback? checkAll = anyEnabled && !widget.checkingAll
        ? () => unawaited(widget.onCheckAll())
        : null;
    final Widget row = Row(
      children: <Widget>[
        Expanded(
          child: FushiSearchBar(
            fieldKey: const ValueKey<String>('video-subscription-search'),
            size: FushiSearchFieldSize.page,
            controller: _search,
            focusNode: _searchFocus,
            escapeBehavior: FushiSearchEscapeBehavior.clearThenUnfocus,
            hintText: t.subscription_search_hint,
            onQueryChanged: (_) => setState(() {}),
            onSubmitted: (_) => setState(() {}),
            onClear: () => setState(() {}),
          ),
        ),
        const SizedBox(width: 8),
        _sortMenu(context, labelled: wide),
        if (wide) ...<Widget>[
          const SizedBox(width: 8),
          FushiFilledButton.tonalIcon(
            key: const ValueKey<String>('video-subscription-check-all'),
            onPressed: checkAll,
            icon: checkIcon,
            label: Text(t.download_subscription_check_all, maxLines: 1),
          ),
          if (widget.onOpenSettings != null && !shellTools) ...<Widget>[
            const SizedBox(width: 4),
            FushiIconButton(
              key: const ValueKey<String>('browse-download-settings'),
              tooltip: t.download_settings,
              icon: FushiIcons.settings,
              onTap: widget.onOpenSettings,
            ),
          ],
        ] else
          FushiIconButton(
            key: const ValueKey<String>('video-subscription-check-all'),
            tooltip: t.download_subscription_check_all,
            icon: FushiIcons.refresh,
            enabled: checkAll != null,
            onTap: checkAll,
          ),
      ],
    );
    final TextStyle hintStyle = context.fushiType.labelMedium.copyWith(
      color: roles.secondaryLabel,
    );
    final Widget legend = Wrap(
      key: const ValueKey<String>('video-subscription-legend'),
      spacing: 18,
      runSpacing: 6,
      children: <Widget>[
        for (final SubscriptionEpisodeState state
            in const <SubscriptionEpisodeState>[
              SubscriptionEpisodeState.library,
              SubscriptionEpisodeState.downloading,
              SubscriptionEpisodeState.queued,
              SubscriptionEpisodeState.failed,
              SubscriptionEpisodeState.notAired,
              SubscriptionEpisodeState.notFound,
            ])
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SubscriptionEpisodeMark(state: state, size: const Size(14, 14)),
              const SizedBox(width: 6),
              Text(subscriptionEpisodeStateLabel(state), style: hintStyle),
            ],
          ),
      ],
    );
    final Widget cadence = Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Text(t.download_subscription_running_hint, style: hintStyle),
        if (widget.onAutoDisableDaysChanged != null)
          _autoDisableMenu(hintStyle),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        row,
        const SizedBox(height: 12),
        if (wide) ...<Widget>[legend, const SizedBox(height: 4)],
        cadence,
        const SizedBox(height: 4),
        if (!isGlassDesign(context)) const FushiDividerControl(height: 1),
      ],
    );
  }

  Widget _sortMenu(BuildContext context, {required bool labelled}) =>
      FushiOverflowMenu<VideoDownloadSubscriptionSort>(
        key: const ValueKey<String>('video-subscription-sort'),
        tooltip: t.sort_by,
        icon: FushiIcons.sort,
        onSelected: (VideoDownloadSubscriptionSort value) =>
            setState(() => _sort = value),
        items: <PopupMenuEntry<VideoDownloadSubscriptionSort>>[
          for (final VideoDownloadSubscriptionSort value
              in VideoDownloadSubscriptionSort.values)
            FushiPopupMenuItem<VideoDownloadSubscriptionSort>(
              value: value,
              label: _sortLabel(value),
              selected: _sort == value,
            ),
        ],
        child: labelled
            ? _MenuFace(
                label: _sortLabel(_sort),
                style: context.fushiType.labelLargeEmphasized,
              )
            : null,
      );

  Widget _autoDisableMenu(TextStyle style) => FushiOverflowMenu<int>(
    key: const ValueKey<String>('video-subscription-auto-disable'),
    tooltip: t.subscription_auto_disable_tooltip,
    onSelected: widget.onAutoDisableDaysChanged!,
    items: <PopupMenuEntry<int>>[
      for (final int days in kVideoDownloadSubscriptionAutoDisableChoices)
        FushiPopupMenuItem<int>(
          value: days,
          label: _autoDisableChoiceLabel(days),
          selected: widget.autoDisableDays == days,
        ),
    ],
    child: _MenuFace(
      label: t.subscription_auto_disable_label(
        period: _autoDisableChoiceLabel(widget.autoDisableDays),
      ),
      style: style.copyWith(fontWeight: FontWeight.w600),
    ),
  );

  // ───────────── 行 ─────────────

  Widget _buildRow(
    BuildContext context,
    _SubscriptionRowData data,
    DateTime now, {
    required int index,
    required int count,
    required bool wide,
  }) {
    final VideoDownloadSubscriptionRow subscription = data.subscription;
    final String id = subscription.subscriptionId;
    final bool busy = _busy.contains(id);
    int? latestDiscoveredAt;
    for (final VideoDownloadSubscriptionItemRow item in data.items) {
      if (latestDiscoveredAt == null ||
          item.discoveredAt > latestDiscoveredAt) {
        latestDiscoveredAt = item.discoveredAt;
      }
    }
    final VoidCallback? check = busy || !subscription.enabled
        ? null
        : () => unawaited(_run(id, () => widget.onCheck(subscription)));
    final VoidCallback? delete = busy
        ? null
        : () => unawaited(_run(id, () => widget.onDelete(subscription)));
    final Widget row = _SubscriptionRow(
      key: ValueKey<String>('video-subscription-card-$id'),
      data: data,
      now: now,
      wide: wide,
      busy: busy,
      expanded: _expanded.contains(id),
      autoDisableDays: widget.autoDisableDays,
      latestDiscoveredAt: latestDiscoveredAt,
      onToggle: (bool enabled) =>
          unawaited(_run(id, () => widget.onToggle(subscription, enabled))),
      onCheck: check,
      onDelete: delete,
      onEdit: widget.onEdit == null
          ? null
          : () => unawaited(_run(id, () => widget.onEdit!(subscription))),
      onRetryEpisode: widget.onRetryEpisode == null
          ? null
          : (SubscriptionEpisodeCell cell) => unawaited(
              _run(id, () => widget.onRetryEpisode!(subscription, cell)),
            ),
      onToggleExpanded: () => setState(() {
        if (!_expanded.remove(id)) _expanded.add(id);
      }),
    );
    if (isGlassDesign(context)) {
      final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
      return AppleDownloadTaskSlice(
        index: index,
        count: count,
        separatorIndent: metrics.rowHorizontal,
        leading: check == null
            ? null
            : AppleDownloadSwipeAction(
                icon: FushiIcons.refresh,
                label: t.download_subscription_check_now,
                onTriggered: check,
              ),
        trailing: delete == null
            ? null
            : AppleDownloadSwipeAction(
                icon: FushiIcons.delete,
                label: t.download_subscription_delete,
                onTriggered: delete,
                destructive: true,
              ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: metrics.rowHorizontal),
          child: row,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        row,
        if (index < count - 1) const FushiDividerControl(height: 1),
      ],
    );
  }
}

/// 菜单触发器的外观：文字 + 下拉三角。与设计系统无关（文字与字形跟主题色）。
class _MenuFace extends StatelessWidget {
  const _MenuFace({required this.label, required this.style});

  final String label;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(label, maxLines: 1, style: style),
        const SizedBox(width: 2),
        FushiIcon(FushiIcons.dropDown, size: 18, color: style.color),
      ],
    ),
  );
}

/// 一格的底与边（图例和行里的格子共用）。颜色只来自主题色；墨水屏没有色彩，改用
/// 实底 / 粗边 / 删除线区分。与设计系统无关：取 [FushiRoleColors] 的语义色。
class SubscriptionEpisodeMark extends StatelessWidget {
  const SubscriptionEpisodeMark({
    required this.state,
    required this.size,
    this.label,
    super.key,
  });

  final SubscriptionEpisodeState state;
  final Size size;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final bool apple = isGlassDesign(context);
    Color fill = Colors.transparent;
    Color foreground = roles.secondaryLabel;
    BorderSide side = BorderSide.none;
    double opacity = 1;
    TextDecoration? decoration;
    switch (state) {
      case SubscriptionEpisodeState.library:
        // 墨水屏只有黑白：入库 = 实心反白，在下 = 粗框 + 下划线，排队 = 粗框，
        // 失败 = 粗框 + 删除线，还没资源 = 细框，还没播 = 淡细框。
        fill = eink
            ? cs.onSurface
            : apple
            ? roles.accent.withValues(alpha: 0.18)
            : cs.primaryContainer;
        foreground = eink
            ? cs.surface
            : apple
            ? roles.label
            : cs.onPrimaryContainer;
      case SubscriptionEpisodeState.downloading:
        fill = eink ? Colors.transparent : roles.accent;
        foreground = eink ? cs.onSurface : roles.onAccent;
        side = eink ? BorderSide(color: cs.onSurface, width: 2) : side;
        decoration = eink ? TextDecoration.underline : null;
      case SubscriptionEpisodeState.queued || SubscriptionEpisodeState.paused:
        foreground = roles.accent;
        side = BorderSide(color: roles.accent, width: 2);
      case SubscriptionEpisodeState.failed:
        fill = eink ? Colors.transparent : roles.destructive;
        foreground = eink ? cs.onSurface : cs.onError;
        side = eink ? BorderSide(color: cs.onSurface, width: 2) : side;
        decoration = eink ? TextDecoration.lineThrough : null;
      case SubscriptionEpisodeState.notAired:
        fill = roles.neutralFill;
        side = eink ? BorderSide(color: cs.outline) : side;
        opacity = eink ? 0.5 : 1;
      case SubscriptionEpisodeState.notFound ||
          SubscriptionEpisodeState.skipped ||
          SubscriptionEpisodeState.taskRemoved:
        side = BorderSide(color: eink ? cs.outline : cs.outlineVariant);
      case SubscriptionEpisodeState.outOfRange:
        fill = roles.neutralFill;
        opacity = 0.4;
    }
    final String? text = label;
    return Opacity(
      opacity: opacity,
      child: Container(
        constraints: BoxConstraints(
          minWidth: size.width,
          minHeight: size.height,
          maxHeight: size.height,
        ),
        padding: text != null && text.length > 2
            ? const EdgeInsets.symmetric(horizontal: 5)
            : null,
        decoration: BoxDecoration(
          color: fill,
          border: side == BorderSide.none ? null : Border.fromBorderSide(side),
          borderRadius: BorderRadius.circular(size.height * 0.3),
        ),
        child: text == null
            ? null
            : Center(
                widthFactor: 1,
                child: Text(
                  text,
                  maxLines: 1,
                  textScaler: TextScaler.noScaling,
                  style: context.fushiType.labelMediumEmphasized.tabular
                      .copyWith(
                        height: 1,
                        color: foreground,
                        decoration: decoration,
                      ),
                ),
              ),
      ),
    );
  }
}

/// 一行最多画这么多格；更长的连载只画最近这些，前面的折成一个「+N」。
const int kSubscriptionMaxEpisodeCells = 52;

/// 一条订阅：封面、标题与规则、每集一格、一句摘要；宽屏行尾是检查时刻、立即检查、
/// 「⋯」与开关，窄屏只留开关，其余动作在展开区与长按菜单里。点一行展开逐集历史。
class _SubscriptionRow extends StatelessWidget {
  const _SubscriptionRow({
    required this.data,
    required this.now,
    required this.wide,
    required this.busy,
    required this.expanded,
    required this.autoDisableDays,
    required this.latestDiscoveredAt,
    required this.onToggle,
    required this.onCheck,
    required this.onDelete,
    required this.onEdit,
    required this.onRetryEpisode,
    required this.onToggleExpanded,
    super.key,
  });

  final _SubscriptionRowData data;
  final DateTime now;
  final bool wide;
  final bool busy;
  final bool expanded;
  final int autoDisableDays;
  final int? latestDiscoveredAt;
  final ValueChanged<bool> onToggle;
  final VoidCallback? onCheck;
  final VoidCallback? onDelete;
  final VoidCallback? onEdit;
  final ValueChanged<SubscriptionEpisodeCell>? onRetryEpisode;
  final VoidCallback onToggleExpanded;

  VideoDownloadSubscriptionRow get _sub => data.subscription;
  String get _id => _sub.subscriptionId;

  /// 停用原因：单次订阅下到即关；追更订阅太久没更新（服务据此自动关闭）；否则是
  /// 用户自己关的。
  String get _offLabel {
    if (_sub.fulfilledAt != null) return t.subscription_fulfilled_chip;
    if (isVideoDownloadSubscriptionStale(
      _sub,
      nowAt: now.millisecondsSinceEpoch,
      days: autoDisableDays,
      latestDiscoveredAt: latestDiscoveredAt,
    )) {
      return t.subscription_stale_chip(
        period: _VideoDownloadSubscriptionsViewState.autoDisablePeriodLabel(
          autoDisableDays,
        ),
      );
    }
    return t.subscription_state_off;
  }

  /// 过去的时刻用相对时间：一眼看出「多久没动了」。
  String _pastTime(int? milliseconds) => milliseconds == null
      ? t.download_subscription_never_checked
      : formatActivityRelativeTime(milliseconds, now);

  /// 将来的时刻：今天只给时分，跨天给日期 + 时分。
  String _futureTime(int milliseconds) {
    final DateTime time = DateTime.fromMillisecondsSinceEpoch(
      milliseconds,
    ).toLocal();
    final bool sameDay =
        time.year == now.year && time.month == now.month && time.day == now.day;
    return sameDay
        ? FushiTimeFormat.hourMinute(time)
        : FushiTimeFormat.dateHourMinute(time);
  }

  /// 来源显示名：`nyaa:nyaa.si` 这类「格式:站点」只留站点。
  String get _providerLabel {
    final String provider = _sub.resourceProvider;
    final int colon = provider.indexOf(':');
    return colon < 0 || colon == provider.length - 1
        ? provider
        : provider.substring(colon + 1);
  }

  /// 标题后面的一串：起始集、规则；停用的行在窄屏上把原因放最前。
  String get _rules => <String>[
    if (!wide && !_sub.enabled) _offLabel,
    if (_sub.startAfterEpisode case final int episode)
      t.download_subscription_start_episode(episode: episode),
    ...videoDownloadSubscriptionFilterSummary(_sub.filterJson),
  ].join(' · ');

  static String _episodeList(Iterable<SubscriptionEpisodeCell> cells) {
    final List<String> labels = <String>[
      for (final SubscriptionEpisodeCell cell in cells) cell.label,
    ];
    return labels.length <= 4
        ? labels.join(', ')
        : '${labels.take(4).join(', ')}…';
  }

  Iterable<SubscriptionEpisodeCell> _cellsIn(SubscriptionEpisodeState state) =>
      data.cells.where((SubscriptionEpisodeCell cell) => cell.state == state);

  /// 一句话摘要：入库几集、正在下 / 排队的是哪几集。
  String get _summary {
    final int library = _cellsIn(SubscriptionEpisodeState.library).length;
    if (data.cells.isNotEmpty &&
        library > 0 &&
        subscriptionFinished(_sub, data.cells, data.facts)) {
      return t.subscription_summary_all_in_library(n: library);
    }
    final Iterable<SubscriptionEpisodeCell> downloading = _cellsIn(
      SubscriptionEpisodeState.downloading,
    );
    final Iterable<SubscriptionEpisodeCell> queued = _cellsIn(
      SubscriptionEpisodeState.queued,
    );
    final Iterable<SubscriptionEpisodeCell> paused = _cellsIn(
      SubscriptionEpisodeState.paused,
    );
    final List<String> parts = <String>[
      if (library > 0) t.subscription_summary_in_library(n: library),
      if (downloading.isNotEmpty)
        t.subscription_summary_downloading(episodes: _episodeList(downloading)),
      if (queued.isNotEmpty)
        t.subscription_summary_queued(episodes: _episodeList(queued)),
      if (paused.isNotEmpty)
        t.subscription_summary_paused(episodes: _episodeList(paused)),
      // 没有集号的发布（电影、整包）不进格子，在这里说。
      for (final VideoDownloadSubscriptionItemRow item in data.items)
        if (item.episode == null || _sub.mediaKind == 'movie')
          subscriptionEpisodeStateLabel(
            subscriptionItemState(item, data.jobs[item.jobId]),
          ),
    ];
    return parts.isEmpty ? t.subscription_items_empty : parts.join(' · ');
  }

  Widget _cover(BuildContext context) {
    final double width = wide ? 66 : 54;
    final Widget fallback = Container(
      width: width,
      height: width * 10 / 7,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: FushiRoleColors.of(context).neutralFill,
        borderRadius: FushiM3eShape.smallRadius,
      ),
      child: FushiIcon(
        FushiIcons.video,
        size: 24,
        color: FushiRoleColors.of(context).secondaryLabel,
      ),
    );
    return AnimatedOpacity(
      opacity: _sub.enabled || _sub.fulfilledAt != null ? 1 : 0.45,
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      child: DownloadTaskCoverThumb(
        url: _sub.coverUrl,
        width: width,
        fallback: fallback,
      ),
    );
  }

  Widget _cells(BuildContext context) {
    final int hidden = data.cells.length - kSubscriptionMaxEpisodeCells;
    final Size size = wide ? const Size(30, 26) : const Size(22, 22);
    final double gap = wide ? 4 : 5;
    return Wrap(
      spacing: gap,
      runSpacing: gap,
      children: <Widget>[
        if (hidden > 0)
          SizedBox(
            height: size.height,
            child: Center(
              widthFactor: 1,
              child: Text(
                '+$hidden',
                style: context.fushiType.labelMedium.tabular.copyWith(
                  color: FushiRoleColors.of(context).secondaryLabel,
                ),
              ),
            ),
          ),
        for (final SubscriptionEpisodeCell cell in data.cells.skip(
          hidden > 0 ? hidden : 0,
        ))
          FushiTooltip(
            message: t.subscription_episode_cell(
              episode: cell.label,
              state: subscriptionEpisodeStateLabel(cell.state),
            ),
            child: SubscriptionEpisodeMark(
              key: ValueKey<String>(
                'video-subscription-cell-$_id-${cell.label}-${cell.state.name}',
              ),
              state: cell.state,
              size: size,
              label: cell.label,
            ),
          ),
      ],
    );
  }

  /// 摘要行：订阅本身的错误 > 失败的集（带重试）> 一句进度。
  Widget _status(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final String lastError = _sub.lastError?.trim() ?? '';
    if (lastError.isNotEmpty) {
      if (isVideoSubscriptionBtSiteMissingError(lastError)) {
        // 没有可用 BT 站而暂停：不显示引擎的英文标记，给去添加的入口。用户加完
        // 站点后 setBtSites 会唤醒这些订阅。
        return _SubscriptionStatusLine(
          key: ValueKey<String>('video-subscription-bt-site-missing-$_id'),
          tone: FushiStatusTone.warning,
          icon: FushiIcons.warning,
          message: t.bt_site_missing_status,
          action: FushiTextButton(
            key: ValueKey<String>('video-subscription-bt-site-open-$_id'),
            onPressed: () => unawaited(pushBtSiteSettingsPage(context)),
            child: Text(t.bt_site_open_settings_action),
          ),
        );
      }
      return _SubscriptionStatusLine(
        key: ValueKey<String>('video-subscription-error-$_id'),
        tone: FushiStatusTone.error,
        icon: FushiIcons.error,
        message: videoDownloadSubscriptionErrorLabel(lastError),
        detail: lastError,
      );
    }
    final List<SubscriptionEpisodeCell> failed = _cellsIn(
      SubscriptionEpisodeState.failed,
    ).toList();
    if (failed.isNotEmpty) {
      final SubscriptionEpisodeCell first = failed.first;
      final String raw =
          first.job?.lastError?.trim() ?? first.item?.error?.trim() ?? '';
      return _SubscriptionStatusLine(
        key: ValueKey<String>('video-subscription-failed-$_id'),
        tone: FushiStatusTone.error,
        icon: FushiIcons.error,
        message: <String>[
          t.subscription_summary_failed(episodes: _episodeList(failed)),
          if (raw.isNotEmpty) videoDownloadErrorSummary(raw),
        ].join(' · '),
        detail: raw.isEmpty ? null : raw,
        action: onRetryEpisode == null || busy
            ? null
            : FushiTextButton(
                key: ValueKey<String>('video-subscription-retry-$_id'),
                onPressed: () => onRetryEpisode!(first),
                child: Text(
                  t.subscription_episode_retry(episode: first.label),
                  maxLines: 1,
                ),
              ),
      );
    }
    return Text(
      _summary,
      key: ValueKey<String>('video-subscription-items-$_id'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: context.fushiType.labelLarge.tabular.copyWith(
        color: roles.secondaryLabel,
        fontWeight: FontWeight.w400,
      ),
    );
  }

  List<PopupMenuEntry<VoidCallback>> _menuItems(BuildContext context) =>
      <PopupMenuEntry<VoidCallback>>[
        FushiPopupMenuItem<VoidCallback>(
          key: ValueKey<String>('video-subscription-menu-check-$_id'),
          value: onCheck ?? () {},
          icon: FushiIcons.refresh,
          label: t.download_subscription_check_now,
          enabled: onCheck != null,
        ),
        if (onEdit case final VoidCallback edit)
          FushiPopupMenuItem<VoidCallback>(
            key: ValueKey<String>('video-subscription-edit-$_id'),
            value: edit,
            icon: FushiIcons.edit,
            label: t.subscription_edit_title,
            enabled: !busy,
          ),
        FushiPopupMenuItem<VoidCallback>(
          key: ValueKey<String>('video-subscription-menu-items-$_id'),
          value: onToggleExpanded,
          icon: FushiIcons.history,
          label: t.subscription_show_items,
          selected: expanded,
        ),
        const PopupMenuDivider(),
        FushiPopupMenuItem<VoidCallback>(
          key: ValueKey<String>('video-subscription-delete-$_id'),
          value: onDelete ?? () {},
          icon: FushiIcons.delete,
          label: t.download_subscription_delete,
          color: FushiRoleColors.of(context).destructive,
          enabled: onDelete != null,
        ),
      ];

  Future<void> _openMenu(BuildContext context, Offset at) async {
    final VoidCallback? run = await showFushiMenu<VoidCallback>(
      context: context,
      positionBuilder: fushiMenuPointerPosition(at),
      items: _menuItems(context),
    );
    run?.call();
  }

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = context.fushiType;
    final FushiMotionScheme motion = context.fushiMotion;
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final TextStyle rulesStyle = type.labelLarge.tabular.copyWith(
      color: roles.secondaryLabel,
      fontWeight: FontWeight.w400,
    );
    final String title = _sub.year == null
        ? _sub.title
        : '${_sub.title} (${_sub.year})';
    final String rules = _rules;
    final Widget heading = wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Flexible(
                flex: 3,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.titleMediumEmphasized,
                ),
              ),
              if (rules.isNotEmpty) ...<Widget>[
                const SizedBox(width: 12),
                Flexible(
                  flex: 2,
                  child: Text(
                    rules,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: rulesStyle,
                  ),
                ),
              ],
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.titleSmallEmphasized,
              ),
              if (rules.isNotEmpty)
                Text(
                  rules,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmall.tabular.copyWith(
                    color: roles.secondaryLabel,
                  ),
                ),
            ],
          );
    final Widget toggle = FushiSwitch(
      key: ValueKey<String>('video-subscription-toggle-$_id'),
      value: _sub.enabled,
      onChanged: busy ? null : onToggle,
    );
    final int? next = _sub.nextCheckAt;
    final String schedule = !_sub.enabled
        ? _offLabel
        : next == null
        ? ''
        : t.subscription_check_at(time: _futureTime(next));
    final Widget content = Padding(
      padding: EdgeInsets.symmetric(vertical: wide ? 16 : 12),
      child: Row(
        crossAxisAlignment: wide
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: <Widget>[
          _cover(context),
          SizedBox(width: wide ? 20 : 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                heading,
                if (data.cells.isNotEmpty) ...<Widget>[
                  SizedBox(height: wide ? 8 : 6),
                  _cells(context),
                ],
                SizedBox(height: wide ? 6 : 4),
                _status(context),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (wide) ...<Widget>[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                schedule,
                textAlign: TextAlign.end,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: rulesStyle,
              ),
            ),
            const SizedBox(width: 8),
            FushiIconButton(
              key: ValueKey<String>('video-subscription-check-$_id'),
              tooltip: t.download_subscription_check_now,
              icon: FushiIcons.refresh,
              enabledColor: roles.accent,
              enabled: onCheck != null,
              onTap: onCheck,
            ),
            FushiOverflowMenu<VoidCallback>(
              key: ValueKey<String>('video-subscription-menu-$_id'),
              tooltip: t.common_more_actions,
              onSelected: (VoidCallback run) => run(),
              items: _menuItems(context),
            ),
            const SizedBox(width: 8),
          ],
          toggle,
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ContextMenuTrigger(
          onInvoke: (Offset at) => unawaited(_openMenu(context, at)),
          child: Semantics(
            expanded: expanded,
            child: FushiAppleRow(
              key: ValueKey<String>('video-subscription-expand-$_id'),
              borderRadius: const BorderRadius.all(Radius.circular(12)),
              onTap: onToggleExpanded,
              child: content,
            ),
          ),
        ),
        // 逐集历史：spatial 弹簧撑开 / 收起（墨水屏 / 减弱动态效果下瞬时，由
        // FushiAnimatedSize 处理零时长）。
        FushiAnimatedSize(
          duration: motion.spatialDefault.duration,
          curve: motion.spatialDefault.curve,
          alignment: Alignment.topCenter,
          child: expanded
              ? _SubscriptionHistory(
                  key: ValueKey<String>('video-subscription-history-$_id'),
                  data: data,
                  providerLabel: _providerLabel,
                  schedule: <String>[
                    if (_sub.enabled && next != null)
                      t.subscription_next_check(time: _futureTime(next)),
                    t.download_subscription_last_checked(
                      time: _pastTime(_sub.lastCheckedAt),
                    ),
                    if (_sub.lastMatchedAt != null)
                      t.subscription_last_matched(
                        time: _pastTime(_sub.lastMatchedAt),
                      ),
                  ],
                  actions: wide
                      ? const <Widget>[]
                      : <Widget>[
                          FushiFilledButton.tonalIcon(
                            key: ValueKey<String>(
                              'video-subscription-check-$_id',
                            ),
                            onPressed: onCheck,
                            icon: const FushiIcon(FushiIcons.refresh, size: 18),
                            label: Text(t.download_subscription_check_now),
                          ),
                          if (onEdit != null)
                            FushiTextButton(
                              key: ValueKey<String>(
                                'video-subscription-edit-inline-$_id',
                              ),
                              onPressed: busy ? null : onEdit,
                              child: Text(t.subscription_edit_title),
                            ),
                          FushiTextButton(
                            key: ValueKey<String>(
                              'video-subscription-delete-inline-$_id',
                            ),
                            onPressed: onDelete,
                            child: Text(
                              t.download_subscription_delete,
                              style: TextStyle(color: roles.destructive),
                            ),
                          ),
                        ],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// 展开区：来源 / 模式 / 调度，窄屏的行动作，以及每条跟踪到的发布（发布名、状态、
/// 原因）。历史即 items 表——换发布组重订也不清（窄合并纪律的另一半）。
class _SubscriptionHistory extends StatelessWidget {
  const _SubscriptionHistory({
    required this.data,
    required this.providerLabel,
    required this.schedule,
    required this.actions,
    super.key,
  });

  final _SubscriptionRowData data;
  final String providerLabel;
  final List<String> schedule;
  final List<Widget> actions;

  /// 这条追更订阅已经查过、却一条发布都没跟踪到。
  ///
  /// 空列表本身有两种完全不同的成因——「番还没更新」和「规则结构上对不上」——
  /// 对两者说同一句话，用户无从分辨（BUG-2619）。查过至少一次仍为空时补一句可操作
  /// 的解释：追更只认新的单集，完结作品与整包要走一次性下载。
  bool get _ongoingNeverMatched =>
      data.subscription.mode == 'ongoing' &&
      data.subscription.lastCheckedAt != null &&
      data.subscription.lastMatchedAt == null;

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = context.fushiType;
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final TextStyle note = type.bodySmall.copyWith(color: roles.secondaryLabel);
    final VideoDownloadSubscriptionRow sub = data.subscription;
    final Map<int, SubscriptionEpisodeCell> cellByItem =
        <int, SubscriptionEpisodeCell>{
          for (final SubscriptionEpisodeCell cell in data.cells)
            if (cell.item case final VideoDownloadSubscriptionItemRow item)
              item.id: cell,
        };
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiTooltip(
            message: sub.resourceProvider,
            child: Text(
              <String>[
                sub.mediaKind == 'movie'
                    ? t.collection_relation_movie
                    : t.series,
                providerLabel,
                sub.mode == 'oneShot'
                    ? t.subscription_mode_one_shot
                    : t.subscription_mode_ongoing,
                ...schedule,
              ].join(' · '),
              style: note,
            ),
          ),
          if (actions.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: actions,
            ),
          ],
          if (data.items.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Text(
              t.subscription_history_title,
              style: type.labelLargeEmphasized,
            ),
            const SizedBox(height: 4),
          ],
          // 一集都没跟踪到这件事行上已经写着（见 _SubscriptionRow 的摘要），这里只解释
          // 为什么。
          if (data.items.isEmpty) ...<Widget>[
            if (_ongoingNeverMatched) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                key: const ValueKey<String>(
                  'video-subscription-never-matched-hint',
                ),
                t.subscription_items_empty_ongoing_hint,
                style: note,
              ),
            ],
          ] else
            for (final VideoDownloadSubscriptionItemRow item in data.items)
              Padding(
                key: ValueKey<String>('video-subscription-item-${item.id}'),
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SubscriptionEpisodeMark(
                      state:
                          cellByItem[item.id]?.state ??
                          subscriptionItemState(item, data.jobs[item.jobId]),
                      size: const Size(30, 26),
                      label: item.episode?.toString() ?? '·',
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodyMedium,
                          ),
                          Text(
                            <String>[
                              item.logicalItemKey,
                              subscriptionEpisodeStateLabel(
                                cellByItem[item.id]?.state ??
                                    subscriptionItemState(
                                      item,
                                      data.jobs[item.jobId],
                                    ),
                              ),
                              if (item.error?.trim() case final String error
                                  when error.isNotEmpty)
                                error,
                            ].join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: note,
                          ),
                        ],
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

/// 订阅行 `lastError` 的用户文案：引擎的配置错误按稳定分类
/// （[VideoDownloadSubscriptionConfigIssue]）映射成本地化句子——原文是冻结的
/// 英文诊断串，不直接摆给用户；来源站失败等未分类的原文照旧显示（已脱敏，含
/// 来源名与原因，对排查有用）。
String videoDownloadSubscriptionErrorLabel(String lastError) {
  final String raw = lastError.trim();
  if (raw == kVideoSubscriptionCheckFailedError) {
    return t.download_subscription_error_check_failed;
  }
  return switch (VideoDownloadSubscriptionConfigIssue.fromLastError(raw)) {
    null => raw,
    // 旧版（legacy 整理策略）订阅已由宿主步骤 `n1/legacy_plans_final` 全部并入
    // `library` 形态；还报这一类说明行被写坏了。
    VideoDownloadSubscriptionConfigIssue.invalidMode ||
    VideoDownloadSubscriptionConfigIssue.legacyOrganization ||
    VideoDownloadSubscriptionConfigIssue.invalidMediaKind ||
    VideoDownloadSubscriptionConfigIssue.invalidSubtitlePolicy =>
      t.download_subscription_error_corrupted,
    VideoDownloadSubscriptionConfigIssue.targetSourceUnavailable =>
      t.download_subscription_error_target_source,
    VideoDownloadSubscriptionConfigIssue.backendBindingIncomplete =>
      t.download_subscription_error_backend,
    VideoDownloadSubscriptionConfigIssue.providerNotConfigured =>
      t.download_subscription_error_provider,
    VideoDownloadSubscriptionConfigIssue.invalidVersionFilter ||
    VideoDownloadSubscriptionConfigIssue.nonStrictVersionFilter =>
      t.download_subscription_error_filter,
    VideoDownloadSubscriptionConfigIssue.nyaaRulesIncomplete =>
      t.download_subscription_error_nyaa_rules,
    VideoDownloadSubscriptionConfigIssue.torznabRulesMissing =>
      t.download_subscription_error_torznab_rules,
    VideoDownloadSubscriptionConfigIssue.btSiteMissing =>
      t.bt_site_missing_status,
  };
}

/// 卡内一行状态（错误 / 暂停原因）：状态色图标 + 单行文字 + 可选动作；文字被
/// 截断时悬停 / 长按看全文（[detail] 给了就附上原始诊断串）。
class _SubscriptionStatusLine extends StatelessWidget {
  const _SubscriptionStatusLine({
    required this.tone,
    required this.icon,
    required this.message,
    this.detail,
    this.action,
    super.key,
  });

  final FushiStatusTone tone;
  final IconData icon;
  final String message;
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final Color color = fushiStatusColor(context, tone);
    final String? raw = detail;
    final String tooltip = raw == null || raw == message
        ? message
        : '$message\n$raw';
    // 动作紧跟在文字后面；一行排不下时动作换到下一行，不把原因挤成省略号。
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiIcon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: FushiTooltip(
                message: tooltip,
                child: Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.labelMedium.copyWith(color: color),
                ),
              ),
            ),
          ],
        ),
        ?action,
      ],
    );
  }
}

/// 将严格规则按稳定顺序转成紧凑摘要；未知字段不展示，避免未来凭据字段被误带入 UI。
/// 固定键同时接受 String 与 List（torznab 多值规则此前在 UI 上被漏显）。
List<String> videoDownloadSubscriptionFilterSummary(String rawJson) {
  try {
    final Object? decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, Object?>) return const <String>[];
    final List<String> result = <String>[];
    void addValue(Object? value) {
      if (value is String && value.trim().isNotEmpty) {
        result.add(value.trim());
      } else if (value is List<Object?>) {
        result.addAll(
          value
              .whereType<String>()
              .map((String v) => v.trim())
              .where((String v) => v.isNotEmpty),
        );
      }
    }

    for (final String key in <String>[
      'releaseGroup',
      'resolution',
      'quality',
      'source',
      'codec',
      'language',
      'category',
    ]) {
      addValue(decoded[key]);
    }
    addValue(decoded['languages']);
    // 可信规则说人话：`trusted: true` / `trustedOnly: true` = 只要可信发布，
    // `trusted: false` = 只要非可信发布；`trustedOnly: false` 等于不限，不出签
    // （此前把原始布尔拼成「可信: false」直接显示）。语义与引擎匹配一致
    // （video_download_subscription_service 的候选过滤）。
    final Object? trusted = decoded['trusted'];
    final Object? trustedOnly = decoded['trustedOnly'];
    if (trusted == true || (trusted == null && trustedOnly == true)) {
      result.add(t.anime_download_trusted_only);
    } else if (trusted == false) {
      result.add(t.subscription_rule_untrusted_only);
    }
    return result.toSet().toList(growable: false);
  } on FormatException {
    return const <String>[];
  }
}
