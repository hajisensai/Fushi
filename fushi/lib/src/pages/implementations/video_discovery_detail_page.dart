import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/pages/implementations/discovery/video/video_discovery_labels.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_controller.dart';
import 'package:fushi/src/pages/implementations/discovery/video_work_acquisition_section.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_widgets.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/video/airing_calendar_loader.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_identity.dart'
    show videoDiscoveryIdentityMatches;
import 'package:fushi/src/pages/implementations/discovery/discovery_poster_card.dart';
import 'package:fushi/src/pages/implementations/discovery/video/discovery_score.dart';
import 'package:fushi/src/media/video/metadata/video_metadata_provider_label.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';

part 'discovery/video/video_discovery_detail_body.part.dart';

/// 详情页标题下方可复制的拉丁字母标题：罗马音在前、英文名在后，与展示标题 /
/// 原名重复的（忽略大小写）不再列出。
List<String> videoDiscoveryLatinTitles(VideoDiscoveryItem item) {
  final VideoMetadataWork? work = item.metadataWork;
  final Set<String> seen = <String>{
    item.reference.title.trim().toLowerCase(),
    if (item.reference.originalTitle case final String original)
      original.trim().toLowerCase(),
  };
  return <String>[
    for (final String? value in <String?>[
      work?.romajiTitle,
      work?.englishTitle,
    ])
      if (value != null &&
          value.trim().isNotEmpty &&
          seen.add(value.trim().toLowerCase()))
        value.trim(),
  ];
}

/// 发现作品 → 「只看这部作品的下载任务」的筛选。
///
/// 带身份的任务（video job 的 metadataProvider / externalId、旧番剧计划的
/// AniList id）按 [videoDiscoveryIdentityMatches] 精确判定——与详情页「下载中」
/// 状态同一判据，跨站 id（TMDB / AniList / MAL…）都认；没身份的来源按作品的
/// 标题 / 原名 / 别名兜底。
DownloadTaskWorkFocus videoDiscoveryDownloadTaskFocus(
  VideoMediaReference reference,
) => DownloadTaskWorkFocus(
  title: reference.title,
  titles: <String>[
    if (reference.originalTitle != null) reference.originalTitle!,
    ...reference.aliases,
  ],
  matchesIdentity: (DownloadTaskWorkIdentity identity) =>
      videoDiscoveryIdentityMatches(
        reference,
        identity.provider,
        identity.externalId,
      ),
);

typedef VideoDiscoveryAction =
    Future<void> Function(BuildContext context, VideoDiscoveryItem item);

typedef VideoDiscoveryDetailLoader =
    Future<VideoDiscoveryDetailData> Function(VideoDiscoveryItem item);

/// 为一部作品装配「获取途径」四渠道的后端（[VideoWorkAcquisitionController]）。
/// 合规门 / 模块门关掉的渠道不放进返回列表，面板上整组不出现。
typedef VideoWorkAcquisitionBackendsBuilder =
    List<VideoAcquisitionChannelBackend> Function(VideoDiscoveryItem item);

typedef VideoDiscoveryStatusWatch =
    Stream<VideoDiscoveryAcquisitionState> Function(
      VideoMediaReference reference,
    );

/// UI-facing action ports for an online work.
///
/// The discovery surface deliberately does not know about torrent backends,
/// subtitle providers or database rows. The composition root wires those
/// services here, while widget tests can inject deterministic callbacks.
class VideoDiscoveryActions {
  const VideoDiscoveryActions({
    this.loadDetails,
    this.watchStatus,
    this.onSearchResource,
    this.onSearchSubtitle,
    this.onSubscribe,
    this.onPlay,
    this.onOpenDownloads,
    this.downloadTasksActive,
    this.onOpenWorkDownloads,
    this.onOpenSubscriptions,
    this.onCancelDownloads,
    this.onAiAcquire,
    this.detailsUpdates,
    this.loadAiringCalendar,
    this.acquisitionChannels,
  });

  final VideoDiscoveryDetailLoader? loadDetails;

  /// 「获取途径」面板的渠道装配（媒体库 / 在线源 / BT 搜索 / 媒体服务器）。null =
  /// 宿主没接（widget 测试 / 旧宿主）：详情页不出面板，hero 的「搜索资源」照旧
  /// 直接走 [onSearchResource]。接了之后「搜索资源」改为跳到面板，BT 搜索是面板
  /// 里的一组。
  ///
  /// 生产必须传**方法 tear-off**（同一实例的 tear-off 相等）：详情页按 `!=` 判断
  /// 要不要重建面板，闭包字面量每次 build 都不相等，会让面板每次重建都重查。
  final VideoWorkAcquisitionBackendsBuilder? acquisitionChannels;

  /// 详情数据源有了更好的数据时发事件（例如后台刚下好动画 → TMDB 交叉索引，
  /// 资料语言的简介这时才拿得到）：详情页与发现页 Hero 收到后各重取一次
  /// [loadDetails]。null = 数据源不会变。
  final Stream<void>? detailsUpdates;
  final VideoDiscoveryStatusWatch? watchStatus;
  final VideoDiscoveryAction? onSearchResource;
  final VideoDiscoveryAction? onSearchSubtitle;
  final VideoDiscoveryAction? onSubscribe;
  final VideoDiscoveryAction? onPlay;
  final VoidCallback? onOpenDownloads;

  /// 下载中心此刻是否有后台任务（进行中 / 排队）。发现页页头的「下载中心」
  /// 按钮只在为 true 时出现（设计稿 DI10：常驻的下载钮在没有任务时只是噪声）。
  /// null = 宿主给不出这个信号：按钮照旧常驻（判断不了就不藏入口）。
  final ValueListenable<bool>? downloadTasksActive;

  /// 作品详情页的「任务」：打开下载任务并**只看这部作品**的任务（含已完成 /
  /// 失败）。null 时详情页退回 [onOpenDownloads]（只打开下载页）。
  ///
  /// 详情页此前接的是 [onOpenDownloads]：跳到下载页就结束了，用户还得自己在
  /// 全部任务里翻这部番（反馈：「跳转到下载页面然后就没动静了」）。
  final ValueChanged<VideoMediaReference>? onOpenWorkDownloads;
  final VoidCallback? onOpenSubscriptions;

  /// 取消本作品当前在飞的下载任务（[VideoDiscoveryAcquisitionState.activeJobIds]）。
  ///
  /// 作品页此前**根本没有取消入口**：唯一的取消按钮在下载任务面板里，而详情页连
  /// 「查看下载」都只在发现**列表**页渲染。用户「感觉下的源不对劲，想再下一个，
  /// 但是下不了，只能取消或者等下载结束」——连取消都得先自己找到下载页。
  final Future<void> Function(List<String> jobIds)? onCancelDownloads;

  /// 打开「AI 下视频」对话页（发现页搜索行的入口）。null = 不渲染入口：AI 提供商
  /// 未指派、下载中心 / 外部发现在本平台不可用（iOS 合规）、或后端 runtime 没起。
  ///
  /// 参数是搜索框里已经输入的文字（空 = 没输入）：对话页拿它直接开聊，用户不用
  /// 把刚打过的作品名再打一遍。
  final ValueChanged<String?>? onAiAcquire;

  /// 放送日历取数端口（发现页「今日放送」小模块用；生产装配 =
  /// `loadAiringCalendarWeek` 绑定 AppModel，与完整日历页同一条取数路径）。
  /// null = 不渲染小模块（widget 测试 / 未接线的宿主）。
  final AiringCalendarLoader? loadAiringCalendar;
}

class VideoDiscoveryAcquisitionState {
  const VideoDiscoveryAcquisitionState({
    this.statusLabel,
    this.isSubscribed = false,
    this.isInLibrary = false,
    this.isBusy = false,
    this.activeJobIds = const <String>[],
  });

  final String? statusLabel;
  final bool isSubscribed;
  final bool isInLibrary;
  final bool isBusy;

  /// 本作品当前处于 active 生命周期的下载任务 id。
  ///
  /// 聚合成一个 bool 是不够的：取消需要知道取消**哪几条**，而同一部作品现在可以
  /// 并存多条下载（换源重下时旧的还在跑）。
  final List<String> activeJobIds;
}

class VideoDiscoveryFact {
  const VideoDiscoveryFact({required this.label, required this.value});

  final String label;
  final String value;
}

class VideoDiscoveryPerson {
  const VideoDiscoveryPerson({required this.name, this.role, this.imageUrl});

  final String name;
  final String? role;
  final String? imageUrl;
}

class VideoDiscoveryDetailData {
  VideoDiscoveryDetailData({
    required this.item,
    Iterable<VideoDiscoveryFact> facts = const <VideoDiscoveryFact>[],
    Iterable<VideoDiscoveryPerson> people = const <VideoDiscoveryPerson>[],
    Iterable<VideoDiscoveryItem> related = const <VideoDiscoveryItem>[],
  }) : facts = List<VideoDiscoveryFact>.unmodifiable(facts),
       people = List<VideoDiscoveryPerson>.unmodifiable(people),
       related = List<VideoDiscoveryItem>.unmodifiable(related);

  final VideoDiscoveryItem item;
  final List<VideoDiscoveryFact> facts;
  final List<VideoDiscoveryPerson> people;
  final List<VideoDiscoveryItem> related;
}

/// Lightweight online detail route. It consumes provider-neutral data and
/// never creates a local database work just to render an online result.
class VideoDiscoveryDetailPage extends StatefulWidget {
  const VideoDiscoveryDetailPage({
    required this.item,
    this.actions = const VideoDiscoveryActions(),
    super.key,
  });

  final VideoDiscoveryItem item;
  final VideoDiscoveryActions actions;

  @override
  State<VideoDiscoveryDetailPage> createState() =>
      _VideoDiscoveryDetailPageState();
}

class _VideoDiscoveryDetailPageState extends State<VideoDiscoveryDetailPage>
    with StateResourceScope<VideoDiscoveryDetailPage> {
  late Future<VideoDiscoveryDetailData> _detailsFuture;
  Stream<VideoDiscoveryAcquisitionState>? _statusStream;
  StreamSubscription<void>? _detailsUpdates;
  VideoWorkAcquisitionController? _acquisition;
  final GlobalKey _acquisitionKey = GlobalKey(
    debugLabel: 'video-discovery-acquisition',
  );

  @override
  void initState() {
    super.initState();
    _detailsFuture = _loadDetails();
    _statusStream = _watchStatus();
    _listenDetailsUpdates();
    _rebuildAcquisition();
  }

  /// 按当前作品重建「获取途径」控制器并让四个渠道同时开查。
  void _rebuildAcquisition() {
    _acquisition?.dispose();
    final VideoWorkAcquisitionBackendsBuilder? builder =
        widget.actions.acquisitionChannels;
    if (builder == null) {
      _acquisition = null;
      return;
    }
    final VideoWorkAcquisitionController controller =
        VideoWorkAcquisitionController(
          reference: widget.item.reference,
          backends: builder(widget.item),
        );
    _acquisition = controller;
    unawaited(controller.loadAll());
  }

  /// hero「搜索资源」在接了获取面板时的落点：滚到面板。
  void _revealAcquisition() {
    final BuildContext? target = _acquisitionKey.currentContext;
    if (target == null) return;
    unawaited(
      FushiFocusScroll.ensureVisible(
        target,
        alignment: 0,
        duration: fushiMotionDuration(context, FushiMotion.long),
        curve: FushiMotion.standard,
      ),
    );
  }

  /// 数据源变好（如交叉索引后台就绪）时原地重取：FutureBuilder 换 future 时
  /// 保留上一份数据，页面不会闪回空态。
  void _listenDetailsUpdates() {
    unawaited(_detailsUpdates?.cancel());
    final Stream<void>? updates = widget.actions.detailsUpdates;
    _detailsUpdates = updates == null
        ? null
        : ownSubscription(
            updates.listen((_) {
              if (!mounted) return;
              setState(() {
                _detailsFuture = _loadDetails();
              });
            }),
            slot: #detailsUpdates,
          );
  }

  @override
  void dispose() {
    unawaited(_detailsUpdates?.cancel());
    _acquisition?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant VideoDiscoveryDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool itemChanged =
        oldWidget.item.reference.canonicalIdentityKey !=
        widget.item.reference.canonicalIdentityKey;
    if (itemChanged ||
        !identical(oldWidget.actions.loadDetails, widget.actions.loadDetails)) {
      _detailsFuture = _loadDetails();
    }
    if (itemChanged ||
        !identical(oldWidget.actions.watchStatus, widget.actions.watchStatus)) {
      _statusStream = _watchStatus();
    }
    if (!identical(
      oldWidget.actions.detailsUpdates,
      widget.actions.detailsUpdates,
    )) {
      _listenDetailsUpdates();
    }
    if (itemChanged ||
        oldWidget.actions.acquisitionChannels !=
            widget.actions.acquisitionChannels) {
      _rebuildAcquisition();
    }
  }

  Future<VideoDiscoveryDetailData> _loadDetails() async {
    final VideoDiscoveryDetailLoader? loader = widget.actions.loadDetails;
    if (loader == null) return VideoDiscoveryDetailData(item: widget.item);
    return loader(widget.item);
  }

  Stream<VideoDiscoveryAcquisitionState>? _watchStatus() =>
      widget.actions.watchStatus?.call(widget.item.reference);

  void _retryDetails() {
    setState(() {
      _detailsFuture = _loadDetails();
    });
  }

  /// 「任务」入口：能定位到本作品就定位（[VideoDiscoveryActions.onOpenWorkDownloads]），
  /// 否则只打开下载页。两者都没接（下载模块关着）返回 null，入口不渲染。
  VoidCallback? _openDownloadsFor(VideoDiscoveryItem item) {
    if (widget.actions.onOpenWorkDownloads
        case final ValueChanged<VideoMediaReference> onWork) {
      return () => onWork(item.reference);
    }
    return widget.actions.onOpenDownloads;
  }

  void _openRelated(VideoDiscoveryItem item) {
    Navigator.pushReplacement<void, void>(
      context,
      adaptivePageRoute<void>(
        context: context,
        builder: (_) =>
            VideoDiscoveryDetailPage(item: item, actions: widget.actions),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 状态流只订阅一次（单订阅流 + 「watchStatus 只调一次」契约），整页都从这一份
    // 状态取值。
    return Scaffold(
      backgroundColor: fushiPageBackgroundColor(context),
      body: StreamBuilder<VideoDiscoveryAcquisitionState>(
        stream: _statusStream,
        initialData: const VideoDiscoveryAcquisitionState(),
        builder:
            (
              BuildContext context,
              AsyncSnapshot<VideoDiscoveryAcquisitionState> status,
            ) => FutureBuilder<VideoDiscoveryDetailData>(
              future: _detailsFuture,
              initialData: VideoDiscoveryDetailData(item: widget.item),
              builder:
                  (
                    BuildContext context,
                    AsyncSnapshot<VideoDiscoveryDetailData> snapshot,
                  ) => _buildPage(
                    snapshot,
                    status.data ?? const VideoDiscoveryAcquisitionState(),
                  ),
            ),
      ),
    );
  }

  Widget _buildPage(
    AsyncSnapshot<VideoDiscoveryDetailData> snapshot,
    VideoDiscoveryAcquisitionState state,
  ) {
    final VideoDiscoveryDetailData details =
        snapshot.data ?? VideoDiscoveryDetailData(item: widget.item);
    final VideoDiscoveryItem item = details.item;
    final VoidCallback? onDownloads = _openDownloadsFor(item);
    final Widget page = Builder(
      builder: (BuildContext context) => MediaPosterDetailChrome(
        title: item.reference.title,
        actions: <Widget>[
          if (MediaQuery.sizeOf(context).width < _DetailBody._twoColumnMinWidth)
            ?_buildNarrowMenu(context, item, onDownloads),
        ],
        // BUG-1901：整页一个选区，而不是逐个把 Text 换成 SelectableText——「可选」
        // 是默认，还支持跨元素拖选；按钮的点击不受影响。
        //
        // 不变式：**懒加载列表不得裸露在这个选区里**（flutter#119355，本仓 BUG-694
        // / BUG-1582）。正文是非懒加载的 Column，唯一的懒加载横排「相关作品」用
        // SelectionContainer.disabled 整条排除（[_RelatedWorks]）。新增懒加载区块
        // 照做，守卫见 test/pages/video_discovery_detail_selectable_test.dart。
        child: FushiSelectionArea(
          child: ShelfCoverMaterialScope(
            material: ShelfCoverMaterial.glossyPoster,
            child: FushiEntranceScope(
              child: MediaPosterDetailLayout(
                key: const PageStorageKey<String>(
                  'video-discovery-detail-scroll',
                ),
                bottomPadding: 32,
                header: _DetailBody(
                  details: details,
                  state: state,
                  actions: widget.actions,
                  loading: snapshot.connectionState != ConnectionState.done,
                  failed: snapshot.hasError,
                  onRetry: _retryDetails,
                  acquisition: _acquisition,
                  acquisitionKey: _acquisitionKey,
                  onRevealAcquisition: _revealAcquisition,
                  onOpenDownloads: onDownloads,
                ),
                slivers: <Widget>[
                  if (!snapshot.hasError && details.related.isNotEmpty)
                    SliverToBoxAdapter(
                      child: _RelatedWorks(
                        related: details.related,
                        onOpen: _openRelated,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // 墨水屏不取封面色，整页保持黑白。
    if (isEinkTheme(context)) return page;
    return MediaPosterDetailTheme(
      image: _networkImage(item.posterUrl),
      fallbackKey: item.reference.title,
      child: page,
    );
  }

  /// 窄窗页头的「⋯」：宽窗平铺在海报下的次要动作（字幕 / AI / 下载任务）。
  Widget? _buildNarrowMenu(
    BuildContext context,
    VideoDiscoveryItem item,
    VoidCallback? onDownloads,
  ) {
    final VideoDiscoveryAction? onSubtitle = widget.actions.onSearchSubtitle;
    final ValueChanged<String?>? onAi = widget.actions.onAiAcquire;
    final List<PopupMenuEntry<VoidCallback>> items =
        <PopupMenuEntry<VoidCallback>>[
          if (onSubtitle != null)
            FushiPopupMenuItem<VoidCallback>(
              key: const ValueKey<String>('video-discovery-search-subtitle'),
              icon: FushiIcons.subtitles,
              label: t.video_discovery_subtitle_search,
              value: () => unawaited(onSubtitle(this.context, item)),
            ),
          if (onAi != null)
            FushiPopupMenuItem<VoidCallback>(
              key: const ValueKey<String>('video-discovery-detail-ai-acquire'),
              icon: FushiIcons.ai,
              label: t.ai_video_acquire_entry,
              value: () => onAi(item.reference.title),
            ),
          if (onDownloads != null)
            FushiPopupMenuItem<VoidCallback>(
              key: const ValueKey<String>(
                'video-discovery-detail-downloads-menu',
              ),
              icon: FushiIcons.download,
              label: t.download_tasks_tab,
              value: onDownloads,
            ),
        ];
    if (items.isEmpty) return null;
    return FushiOverflowMenu<VoidCallback>(
      key: const ValueKey<String>('video-discovery-detail-more'),
      tooltip: t.common_more_actions,
      onSelected: (VoidCallback action) => action(),
      items: items,
    );
  }
}

ImageProvider? _networkImage(String? url) {
  final String value = url?.trim() ?? '';
  return value.isEmpty ? null : AppCachedHttpImage(value);
}
