import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart'
    show ProviderContainer, ProviderScope;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/media/collections/collection_detail_layout.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart'
    show
        MediaPosterDetailChrome,
        MediaPosterDetailLayout,
        MediaPosterDetailTheme,
        MediaPosterEpisodeTile,
        kMediaPosterEpisodeGridMinWidth,
        kMediaPosterEpisodeRowHeight,
        mediaPosterEpisodeColumns,
        mediaPosterEpisodeTileHeight;
import 'package:fushi/src/media/video/cover_ui/video_poster_detail_hero.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_library.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_user_data_refresh.dart';
import 'package:fushi/src/media/video/video_watched_marks.dart';
import 'package:fushi/src/models/app_model.dart' show AppModel, appProvider;
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteVideoPlayedMark;
import 'package:fushi/src/pages/implementations/media_server/media_server_session.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_version_picker.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_widgets.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInset, FushiFloatingChromeScope;
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;
import 'package:fushi/src/utils/components/fushi_sliver_width_builder.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 剧 / 电影详情（2026-10 M3E 重做）：hero 与本地「系列」详情同一套
/// （`collection_detail_layout.dart`：fanart / 封面模糊 + 色晕 scrim 大背景、2:3
/// 封面卡、logo / Display 标题、元信息 chip、续播行、主操作按钮组「播放 / 继续」+
/// tonal「下载」「加入 / 移出媒体库」、可展开简介），宽屏两栏（左 hero sticky、右
/// 选集，[MediaDetailLayout]），「选集」标题 + 浮动胶囊季分段 + 与本地系列详情同一
/// 张 hayase 式宽集卡（[CollectionEpisodeCard]：16:9 缩略 + 集号胶囊 + 集名 / 简介 /
/// 时长 + 观看进度，续播集整卡高亮；宽屏两列。2026-10-23 由分段列表行改来，两处
/// 选集排版一致）。集卡在进场窗口里错峰淡入，换季时重开窗口。
///
/// 「加入媒体库」（[MediaServerSession.library]，与在线视频源作品页同一形态）：电影
/// 一行、剧把全部季的集各落一行流媒体书并归进剧名合集，之后从本地媒体库直接点开
/// 播放（起播时按设置里同一台服务器的配置现建客户端，见 `media_server_library.dart`）。
///
/// 数据分三档：[MediaServerBrowser.itemDetail] 失败就拿清单里那条 best-effort
/// 回退（与 `RemoteVideoDetailFetch` 同款口径）；[MediaServerBrowser.listSeasons]
/// 失败当单季（整部剧一列）；集清单失败显示错误 + 重试。集清单分页（一页 100），
/// 触底追加。
class MediaServerDetailView extends StatefulWidget {
  const MediaServerDetailView({
    required this.session,
    required this.item,
    this.initialSeasonId,
    super.key,
  });

  final MediaServerSession session;

  /// 清单里的那条（Movie 或 Series）；详情取回前先用它画。
  final MediaServerItem item;

  /// 进来时选中的季（从季卡 / 集卡进来时带）；null = 第一季。
  final String? initialSeasonId;

  @override
  State<MediaServerDetailView> createState() => _MediaServerDetailViewState();
}

class _MediaServerDetailViewState extends State<MediaServerDetailView>
    with TickerProviderStateMixin, MediaServerUserDataRefresh {
  final ScrollController _scrollController = ScrollController();

  /// 季分段控制器：只在 ≥2 季时存在（季清单回来后建一次）。
  TabController? _seasonTabs;

  late MediaServerItem _detail = widget.item;

  /// 「版本」区展示的那条可播叶子（BUG-3329）：电影 = 自身详情；剧 = 当前季续播
  /// 那一集的详情——选中按「本集 + 同剧」记住，其余集取流时按同名 / 同规格版本
  /// 跟上（[resolveMediaServerVersionIndex]），与 Emby 网页端在集上选版本同一效果。
  /// 清单不带 MediaSources（BUG-1891），所以剧要单独取这一集的详情。
  MediaServerItem? _versionItem;

  /// 当前选中的版本在 [_versionItem] 的 [MediaServerItem.versions] 里的下标
  /// （按记住的选择解析；单版本 / 无版本 -1，版本区不显示）。
  int _versionIndex = -1;

  /// 已查过版本表的集（集 id → 版本）：点集前查的、版本区取的都进这里。集卡按它
  /// （没查过就按清单的 [MediaServerItem.versionCount]）显示「N 个版本」，再点同
  /// 一集不再问服务器。换季不清（集 id 全局唯一）。
  final Map<String, List<MediaServerVersion>> _episodeVersions =
      <String, List<MediaServerVersion>>{};

  /// 点集前的版本决定在途（查版本 / 版本对话框开着）：期间再点别的集不叠第二个。
  bool _versionGateBusy = false;
  List<MediaServerItem> _seasons = const <MediaServerItem>[];
  String? _seasonId;

  List<MediaServerItem> _episodes = const <MediaServerItem>[];
  int _nextStartIndex = 0;
  bool _hasMore = false;
  bool _episodesLoading = false;
  bool _episodesLoadingMore = false;
  Object? _episodesError;

  /// 本作品的入库状态（[MediaServerSession.library] 为 null 时恒 null）。
  MediaServerWorkLibraryStatus? _libraryStatus;
  bool _libraryBusy = false;

  /// 入库行增删就重读入库状态：库页菜单 / 合集详情页移出、后台探针补新集后，
  /// 压在栈里的本页回来时按钮与「已在库」chip 不是旧的。
  StreamSubscription<void>? _libraryChanges;

  /// 每次读入库状态 +1：并发的两次读，旧的那次晚回来时丢掉。
  int _libraryGeneration = 0;

  /// 换季 +1；旧季的响应回来时丢掉。
  int _generation = 0;

  /// 每次一季的第一页落地 +1：集列表进场窗口的 replayKey（换季整列重新错峰
  /// 淡入；追加页不动它）。
  int _episodeEpoch = 0;

  MediaServerBrowser get _browser => widget.session.browser;

  /// 这台服务器的「已播放」回写能力（经契约的 [MediaServerBrowser.playbackClient]
  /// 判断，不认具体服务器类型）；null = 不支持，集卡长按保持「重选版本」原行为。
  RemoteVideoPlayedMark? get _playedMark => switch (_browser.playbackClient) {
    final RemoteVideoPlayedMark marker => marker,
    _ => null,
  };

  bool get _isSeries => widget.item.type == MediaServerItemType.series;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_loadDetail());
    if (_isSeries) unawaited(_loadSeasons());
    unawaited(_reloadLibraryState());
    _libraryChanges = widget.session.library?.membershipChanges.listen(
      (_) => unawaited(_reloadLibraryState()),
    );
    // 从滚到半截的网格点进来：库页浮动工具区回到展开态（新页面从顶部开始），
    // 与 [MediaServerPageFrame] 每层路由成为栈顶时同一口径。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      FushiFloatingChromeScope.peek(context)?.resetToTop();
    });
  }

  @override
  void dispose() {
    unawaited(_libraryChanges?.cancel());
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _seasonTabs?.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < 400) {
      unawaited(_loadMoreEpisodes());
    }
  }

  Future<void> _loadDetail() async {
    try {
      final MediaServerItem detail = await _browser.itemDetail(widget.item.id);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        if (!_isSeries) _showVersionsOf(detail);
      });
    } catch (e) {
      debugPrint('[media-server] item detail failed: $e');
    }
  }

  /// 版本区换成 [item] 的版本（只在 setState 里调）。
  void _showVersionsOf(MediaServerItem? item) {
    _versionItem = item;
    _versionIndex = item != null && item.versions.length > 1
        ? resolveMediaServerVersionIndex(
            serverId: _browser.serverId,
            itemId: item.id,
            seriesId: item.seriesId,
            versions: item.versions,
          )
        : -1;
  }

  /// 剧：取当前季续播那一集（都看完取第一集）的详情，拿它的版本表给版本区。
  /// 换季后旧季的响应丢掉；失败就不显示版本区（播放页画质菜单里照样能换）。
  Future<void> _loadEpisodeVersions(int generation) async {
    if (_episodes.isEmpty) return;
    final int index = _continueIndex;
    final MediaServerItem episode = _episodes[index >= 0 ? index : 0];
    try {
      final MediaServerItem detail = await _browser.itemDetail(episode.id);
      if (!mounted || generation != _generation) return;
      setState(() {
        _episodeVersions[detail.id] = detail.versions;
        _showVersionsOf(detail);
      });
    } catch (e) {
      debugPrint('[media-server] episode versions failed: $e');
    }
  }

  Future<void> _loadSeasons() async {
    List<MediaServerItem> seasons;
    try {
      seasons = await _browser.listSeasons(widget.item.id);
    } catch (e) {
      debugPrint('[media-server] seasons failed: $e');
      seasons = const <MediaServerItem>[];
    }
    if (!mounted) return;
    String? initial;
    if (seasons.isNotEmpty) {
      final String? wanted = widget.initialSeasonId;
      initial = seasons.any((MediaServerItem s) => s.id == wanted)
          ? wanted
          : seasons.first.id;
    }
    _seasonTabs?.dispose();
    _seasonTabs = seasons.length > 1
        ? (TabController(
            length: seasons.length,
            initialIndex: seasons
                .indexWhere((MediaServerItem s) => s.id == initial)
                .clamp(0, seasons.length - 1),
            vsync: this,
          )..addListener(_onSeasonTabChanged))
        : null;
    setState(() {
      _seasons = seasons;
      _seasonId = initial;
    });
    unawaited(_reloadEpisodes());
  }

  Future<void> _reloadEpisodes() async {
    final int generation = ++_generation;
    setState(() {
      _episodes = const <MediaServerItem>[];
      _nextStartIndex = 0;
      _hasMore = false;
      _episodesLoading = true;
      _episodesLoadingMore = false;
      _episodesError = null;
      _showVersionsOf(null);
    });
    try {
      final MediaServerPage page = await _browser.listEpisodes(
        seriesId: widget.item.id,
        seasonId: _seasonId,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _episodes = List<MediaServerItem>.unmodifiable(page.items);
        _nextStartIndex = page.nextStartIndex;
        _hasMore = page.hasMore;
        _episodesLoading = false;
        _episodeEpoch += 1;
      });
      unawaited(_loadEpisodeVersions(generation));
      WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _episodesError = e;
        _episodesLoading = false;
      });
    }
  }

  Future<void> _loadMoreEpisodes() async {
    if (_episodesLoading || _episodesLoadingMore || !_hasMore) return;
    final int generation = _generation;
    setState(() => _episodesLoadingMore = true);
    try {
      final MediaServerPage page = await _browser.listEpisodes(
        seriesId: widget.item.id,
        seasonId: _seasonId,
        startIndex: _nextStartIndex,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _episodes = List<MediaServerItem>.unmodifiable(<MediaServerItem>[
          ..._episodes,
          ...page.items,
        ]);
        _nextStartIndex = page.nextStartIndex;
        _hasMore = page.hasMore;
        _episodesLoadingMore = false;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      debugPrint('[media-server] more episodes failed: $e');
      setState(() {
        _episodesLoadingMore = false;
        _hasMore = false;
      });
    }
  }

  /// 入库状态只决定按钮是「加入」还是「移出」：读不到时页面照常可用，记日志。
  Future<void> _reloadLibraryState() async {
    final MediaServerVideoLibrary? library = widget.session.library;
    if (library == null) return;
    final int generation = ++_libraryGeneration;
    final MediaServerWorkLibraryStatus status;
    try {
      status = await library.statusOf(_browser, widget.item);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MediaServerDetailView.libraryState',
        error,
        stack,
      );
      return;
    }
    if (!mounted || generation != _libraryGeneration) return;
    setState(() => _libraryStatus = status);
  }

  bool get _inLibrary => _libraryStatus?.inLibrary ?? false;

  /// 「加入媒体库」：没入过库，或剧在库里但当前季已加载的集里有还没入库的（服务器
  /// 上新出的集）——再点一次只补新集。入库是一次快照，不自动跟服务器上的新集。
  /// 状态没读出来前也显示。
  bool get _canAddToLibrary {
    final MediaServerWorkLibraryStatus? status = _libraryStatus;
    if (status == null || !status.inLibrary) return true;
    return _isSeries &&
        _episodes.any((MediaServerItem e) => !status.online.contains(e.id));
  }

  Future<void> _addToLibrary() async {
    final MediaServerVideoLibrary? library = widget.session.library;
    if (library == null || _libraryBusy) return;
    setState(() => _libraryBusy = true);
    try {
      final int added = await library.addToLibrary(_browser, _detail);
      FushiToast.show(
        msg: t.video_online_library_added(n: added),
        severity: ToastSeverity.success,
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MediaServerDetailView.add', error, stack);
      FushiToast.show(msg: '$error', severity: ToastSeverity.error);
    } finally {
      if (mounted) setState(() => _libraryBusy = false);
    }
    await _reloadLibraryState();
  }

  /// 「移出媒体库」：删本作品的流媒体行；已下载到本机的集是普通本地视频，不动。
  Future<void> _removeFromLibrary() async {
    final MediaServerVideoLibrary? library = widget.session.library;
    if (library == null || _libraryBusy) return;
    setState(() => _libraryBusy = true);
    try {
      if (await library.removeFromLibrary(_browser, _detail) > 0) {
        FushiToast.show(msg: t.video_online_library_removed);
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MediaServerDetailView.remove',
        error,
        stack,
      );
      FushiToast.show(msg: '$error', severity: ToastSeverity.error);
    } finally {
      if (mounted) setState(() => _libraryBusy = false);
    }
    await _reloadLibraryState();
  }

  /// 选版本：记住（本条目 + 同剧），「播放」/ 下载取流时按它带 MediaSourceId。
  void _selectVersion(int index) {
    final MediaServerItem? item = _versionItem;
    if (item == null || index == _versionIndex) return;
    rememberMediaServerVersion(
      serverId: _browser.serverId,
      itemId: item.id,
      seriesId: item.seriesId,
      version: item.versions[index],
    );
    setState(() => _versionIndex = index);
  }

  /// 季分段落定（点按 / Enter / 横滑）→ 换季重拉集清单。动画中间态不算。
  void _onSeasonTabChanged() {
    final TabController? tabs = _seasonTabs;
    if (tabs == null || tabs.indexIsChanging) return;
    if (tabs.index < 0 || tabs.index >= _seasons.length) return;
    _selectSeason(_seasons[tabs.index].id);
  }

  void _selectSeason(String seasonId) {
    if (seasonId == _seasonId) return;
    setState(() => _seasonId = seasonId);
    unawaited(_reloadEpisodes());
  }

  /// 点一集：有多个版本且记住的选择对不上时先选版本（mxYhpVcwOX），选完或不用
  /// 选再播。[alwaysAsk]（集卡长按 / 右键）= 不管记没记住都让用户重选。
  Future<void> _openEpisode(
    MediaServerItem episode, {
    bool alwaysAsk = false,
  }) async {
    if (_versionGateBusy) return;
    _versionGateBusy = true;
    final MediaServerVersionDecision decision;
    try {
      decision = await decideMediaServerVersionBeforePlay(
        context: context,
        browser: _browser,
        item: episode,
        knownVersions: _episodeVersions[episode.id],
        alwaysAsk: alwaysAsk,
      );
    } finally {
      _versionGateBusy = false;
    }
    if (!mounted) return;
    setState(() {
      if (decision.versions.isNotEmpty) {
        _episodeVersions[episode.id] = decision.versions;
      }
      // 版本区正展示这一集：刚选的版本要在胶囊上跟上。
      final MediaServerItem? shown = _versionItem;
      if (shown != null && shown.id == episode.id) _showVersionsOf(shown);
    });
    if (!decision.proceed) return;
    await _playEpisode(episode);
  }

  /// 集卡菜单（右键 / 长按）：标记已看 / 未看、标记「这一集及之前」，以及（多版本时）
  /// 重新选版本再播。仅服务器支持「已播放」协议（Jellyfin / Emby）时出；其它服务器
  /// 保持原行为（长按直接重选版本）。「之前」按当前季已加载的集序算。
  Future<void> _showEpisodeMenu(MediaServerItem episode) async {
    final RemoteVideoPlayedMark? marker = _playedMark;
    if (marker == null) {
      await _openEpisode(episode, alwaysAsk: true);
      return;
    }
    final int index = _episodes.indexWhere(
      (MediaServerItem e) => e.id == episode.id,
    );
    final int versionCount =
        _episodeVersions[episode.id]?.length ?? episode.knownVersionCount ?? 0;
    final _EpisodeMark? choice = await showAppDialog<_EpisodeMark>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(episode.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            FushiListItem(
              key: const ValueKey<String>('media-server-episode-mark-toggle'),
              leading: FushiIcon(
                episode.played ? FushiIcons.visibilityOff : FushiIcons.check,
              ),
              title: Text(
                episode.played ? t.video_mark_unwatched : t.video_mark_watched,
              ),
              onTap: () => Navigator.pop(
                dialogContext,
                episode.played ? _EpisodeMark.unwatched : _EpisodeMark.watched,
              ),
            ),
            if (index > 0)
              FushiListItem(
                key: const ValueKey<String>(
                  'media-server-episode-mark-through',
                ),
                leading: const FushiIcon(FushiIcons.checklist),
                title: Text(t.video_mark_watched_through),
                onTap: () => Navigator.pop(dialogContext, _EpisodeMark.through),
              ),
            if (versionCount > 1)
              FushiListItem(
                key: const ValueKey<String>(
                  'media-server-episode-pick-version',
                ),
                leading: const FushiIcon(FushiIcons.video),
                title: Text(t.media_server_version_pick_title),
                onTap: () =>
                    Navigator.pop(dialogContext, _EpisodeMark.pickVersion),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == _EpisodeMark.pickVersion) {
      await _openEpisode(episode, alwaysAsk: true);
      return;
    }
    final List<MediaServerItem> targets = switch (choice) {
      _EpisodeMark.through => _episodes.sublist(0, index + 1),
      _ => <MediaServerItem>[episode],
    };
    await _markEpisodes(
      marker,
      targets,
      watched: choice != _EpisodeMark.unwatched,
    );
  }

  /// 标记集已看 / 未看：已入库的集（本地行，`bookUid` = 服务器条目 id）走本地
  /// 写库 + 回写服务器，没入库的直接标服务器——同一入口 [setVideosWatched]。
  Future<void> _markEpisodes(
    RemoteVideoPlayedMark marker,
    List<MediaServerItem> targets, {
    required bool watched,
  }) async {
    final Set<String> inLibrary = _libraryStatus?.online ?? const <String>{};
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    final AppModel app = container.read(appProvider);
    final WatchedMarkResult result = await setVideosWatched(
      db: app.database,
      tracking: app.libraryFinishTracking,
      watched: watched,
      localUids: <String>[
        for (final MediaServerItem e in targets)
          if (inLibrary.contains(e.id)) e.id,
      ],
      remoteIds: <String>[
        for (final MediaServerItem e in targets)
          if (!inLibrary.contains(e.id)) e.id,
      ],
      remoteMarker: marker,
    );
    if (!mounted) return;
    FushiToast.show(
      msg: watchedMarkFeedback(result, watched: watched),
      severity: result.hasFailures
          ? ToastSeverity.error
          : ToastSeverity.success,
    );
    // 集卡跟上服务器：标记成功经 [MediaServerUserDataChanges] 触发
    // [refreshUserDataInPlace]，不在这里另拉一次。
  }

  // 播放页退回来时 [MediaServerSession.playItem] 发 [MediaServerUserDataChanges]，
  // 集清单 / 电影详情经 [refreshUserDataInPlace] 原地跟上（BUG-3491）。
  Future<void> _playEpisode(MediaServerItem episode) =>
      widget.session.playItem(context, episode, siblings: _episodes);

  @override
  String get userDataServerId => widget.session.serverId;

  /// 服务器上的已播放 / 断点变了：重取详情（电影的断点 / 已看、剧的「N 集未看」），
  /// 剧再原地重拉已加载的集。
  @override
  Future<void> refreshUserDataInPlace() async {
    await Future.wait(<Future<void>>[
      _loadDetail(),
      if (_isSeries) _refreshEpisodesInPlace(),
    ]);
  }

  /// 原地重拉当前季**已加载的那些集**（不清空、不出加载态、不动滚动位置）：
  /// 看完一集返回后集卡的「看到 / 已看 / 进度条」与续播高亮跟上服务器。失败就
  /// 保持旧列表（下次进页或换季会重拉）。
  Future<void> _refreshEpisodesInPlace() async {
    if (!_isSeries || _episodesLoading || _episodes.isEmpty) return;
    final int generation = _generation;
    try {
      final MediaServerPage page = await _browser.listEpisodes(
        seriesId: widget.item.id,
        seasonId: _seasonId,
        limit: _episodes.length > kMediaServerEpisodePageSize
            ? _episodes.length
            : kMediaServerEpisodePageSize,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _episodes = List<MediaServerItem>.unmodifiable(page.items);
        _nextStartIndex = page.nextStartIndex;
        _hasMore = page.hasMore;
      });
    } catch (e) {
      debugPrint('[media-server] refresh episodes failed: $e');
    }
  }

  /// 续播那一集在当前季**已加载集**里的下标：优先有断点的未看完集，其次第一个
  /// 未看的；都看完 -1。hero 续播行、集卡高亮、「播放」按钮三处同一口径——
  /// 文案说「继续看第 5 集」而按钮播第 1 集就是自相矛盾。
  int get _continueIndex {
    if (_episodes.isEmpty) return -1;
    final int inProgress = _episodes.indexWhere(
      (MediaServerItem e) => !e.played && e.positionMs > 0,
    );
    if (inProgress >= 0) return inProgress;
    return _episodes.indexWhere((MediaServerItem e) => !e.played);
  }

  /// 「播放」：电影直接播；剧播续播那集（都看完就第一集）。
  void _playPrimary() {
    if (!_isSeries) {
      // 电影：退回来经 [refreshUserDataInPlace] 重取详情（BUG-3491）。
      unawaited(widget.session.playItem(context, _detail));
      return;
    }
    if (_episodes.isEmpty) return;
    final int index = _continueIndex;
    unawaited(_openEpisode(index >= 0 ? _episodes[index] : _episodes.first));
  }

  /// 元信息 chip（与本地 `_heroChips` 同口径）：年份 / 全 N 话（剧）/ ★ 评分 /
  /// 时长（电影）。逐项存在才出。
  List<MediaDetailChip> _heroChips() {
    final int? year = _detail.productionYear;
    final int? episodeCount = _detail.episodeCount;
    final double? rating = _detail.communityRating;
    final int? unplayed = _detail.unplayedChildCount;
    final String duration = _isSeries
        ? ''
        : formatMediaServerDuration(_detail.durationMs);
    return <MediaDetailChip>[
      if (_inLibrary)
        MediaDetailChip(
          t.video_discovery_in_library,
          icon: FushiIcons.libraryAdd,
          tone: MediaDetailChipTone.secondary,
        ),
      if (year != null) MediaDetailChip('$year', icon: FushiIcons.calendar),
      if (_isSeries && episodeCount != null && episodeCount > 0)
        MediaDetailChip(
          t.collection_hero_total_episodes(count: episodeCount),
          icon: FushiIcons.video,
        ),
      if (rating != null && rating > 0)
        MediaDetailChip(
          '★ ${rating.toStringAsFixed(1)}',
          tone: MediaDetailChipTone.primary,
        ),
      if (duration.isNotEmpty)
        MediaDetailChip(duration, icon: FushiIcons.timer),
      // 观看进度（与本地系列详情的「已看完 x/N」同口径）：服务器给出总集数与未看
      // 集数时才出。
      if (_isSeries &&
          episodeCount != null &&
          episodeCount > 0 &&
          unplayed != null)
        MediaDetailChip(
          t.collection_watched_progress(
            done: (episodeCount - unplayed).clamp(0, episodeCount),
            total: episodeCount,
          ),
          icon: FushiIcons.success,
          tone: unplayed <= 0
              ? MediaDetailChipTone.tertiary
              : MediaDetailChipTone.neutral,
        ),
    ];
  }

  /// hero 续播行文案（剧且当前季有未看集才出）。
  /// 主操作会播的那一集的名字（电影 / 还没取到集为 null）。
  String? _resumeEpisodeName() {
    if (!_isSeries || _episodes.isEmpty) return null;
    final int index = _continueIndex;
    return (index >= 0 ? _episodes[index] : _episodes.first).name;
  }

  String? _continueLabel() {
    if (!_isSeries) return null;
    final int index = _continueIndex;
    if (index < 0) return null;
    final MediaServerItem episode = _episodes[index];
    // BUG-4921：集号只认服务器给的 IndexNumber（与集卡同口径，VF5D4O_Tyx），
    // 不拿列表下标冒充——季里缺前几集时下标 +1 与真实集号对不上。缺号就不写集号。
    final int? number = episode.episodeNumber;
    return number == null
        ? '${t.video_continue_watching}  ·  ${episode.name}'
        : '${t.collection_continue_progress(n: number)}  ·  ${episode.name}';
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool canPlay = !_isSeries || _episodes.isNotEmpty;
    final List<String> genres = _detail.genres;
    final ImageProvider? backdrop = mediaServerHeroImage(
      _browser,
      _detail,
      kind: MediaServerImageKind.backdrop,
    );
    final ImageProvider? cover = mediaServerCoverImage(_browser, _detail);
    // 本路由若直接叠在库页浮动工具区底下（外壳不整体下移本分区时），把工具区
    // 高度并进顶部安全区：顶栏胶囊排在页签下方，fanart 背景仍从窗口顶端铺起，
    // [MediaDetailLayout] 照常按 MediaQuery 顶部 padding 让位。外壳整体下移时
    // 这里为 0，不改任何东西。
    final double chromeInset = FushiFloatingChromeInset.of(context);
    final MediaQueryData media = MediaQuery.of(context);
    final ImageProvider? logo = mediaServerHeroImage(
      _browser,
      _detail,
      kind: MediaServerImageKind.logo,
    );
    final Widget? fab = canPlay
        ? MediaDetailResumeFab(
            buttonKey: const ValueKey<String>('media-server-detail-resume-fab'),
            watching: true,
            started: _resumesMidway,
            itemLabel: _resumeEpisodeName(),
            onPressed: _playPrimary,
          )
        : null;
    if (shellRedesignActive(context)) {
      // 重设计外壳：海报面板版式（与本地系列详情 `media_collection_detail_page`
      // 同一套）——整页按封面取色（[MediaPosterDetailTheme]，外壳侧栏 / 顶栏不
      // 跟着变），背景图铺顶、竖版海报整张显示不裁（横图不进海报位，见
      // [VideoPosterDetailHero]），返回键是不带胶囊底色的裸图标、桌面画进窗口
      // 标题行（[MediaPosterDetailChrome]）。下面接同一套版本 / 选集 / 资料区块。
      return MediaQuery(
        data: media.copyWith(
          padding: media.padding.copyWith(top: media.padding.top + chromeInset),
          viewPadding: media.viewPadding.copyWith(
            top: media.viewPadding.top + chromeInset,
          ),
        ),
        child: FushiFloatingChromeInset(
          top: 0,
          child: Scaffold(
            extendBodyBehindAppBar: true,
            body: MediaPosterDetailTheme(
              image: cover,
              fallbackKey: _detail.name,
              child: MediaPosterDetailChrome(
                title: _detail.name,
                child: MediaPosterDetailLayout(
                  controller: _scrollController,
                  bottomPadding: tokens.spacing.page,
                  fab: fab,
                  header: _buildPosterHero(
                    cover: cover,
                    backdrop: backdrop,
                    logo: logo,
                    canPlay: canPlay,
                  ),
                  slivers: _detailSlivers(tokens, genres),
                ),
              ),
            ),
          ),
        ),
      );
    }
    // 本视图是嵌套 Navigator 里的一条路由：没有 Scaffold 就没有 Material 祖先。
    return MediaQuery(
      data: media.copyWith(
        padding: media.padding.copyWith(top: media.padding.top + chromeInset),
        viewPadding: media.viewPadding.copyWith(
          top: media.viewPadding.top + chromeInset,
        ),
      ),
      // 让位已并进 MediaQuery，子树不再重复让。
      child: FushiFloatingChromeInset(
        top: 0,
        child: Scaffold(
          // 背景铺满到窗口顶端，浮动顶栏只是几颗胶囊（不画整宽底带）；让位由
          // [MediaDetailLayout] 按 MediaQuery 顶部 padding 自己处理。
          extendBodyBehindAppBar: true,
          appBar: FushiAppBar(
            title: Text(
              t.video_work_details,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            leading: BackButton(
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            surfaceTintColor: Colors.transparent,
            elevation: 0,
          ),
          // M3E 详情布局：宽屏两栏（左 hero sticky、右版本 / 选集 / 资料），窄屏单列。
          // 滚动控制器挂在正文（两栏时右栏）上：触底分页追加集清单。
          body: MediaDetailLayout(
            controller: _scrollController,
            backdrop: collectionHeroBackdropImage(
              backdrop: backdrop,
              cover: cover,
            ),
            backdropBlur: collectionHeroBackdropBlur(backdrop: backdrop),
            bottomPadding: tokens.spacing.section,
            // 「继续 / 开始观看」悬浮按钮：与 hero 主按钮同一动作（剧 = 续播那一集）。
            fab: fab,
            header: CollectionDetailHero(
              backdrop: backdrop,
              cover: cover,
              coverMaterial: ShelfCoverMaterial.glossyPoster,
              logo: logo,
              title: _detail.name,
              chips: _heroChips(),
              tagNames: genres.take(6).toList(),
              summary: _detail.overview,
              continueLabel: _continueLabel(),
              playLabel: MediaDetailResumeFab.labelFor(
                watching: true,
                started: _resumesMidway,
              ),
              playButtonKey: const ValueKey<String>('media-server-detail-play'),
              onPlay: canPlay ? _playPrimary : null,
              secondaryActions: <Widget>[
                ?_buildDownloadAction(),
                ..._buildLibraryActions(),
              ],
            ),
            slivers: _detailSlivers(tokens, genres),
          ),
        ),
      ),
    );
  }

  /// hero 以下的区块（两套版式共用）：版本 → 选集（剧）→ 作品资料。
  List<Widget> _detailSlivers(FushiDesignTokens tokens, List<String> genres) {
    return <Widget>[
      // 版本在选集之上：剧的集清单可能很长（分页触底追加），放在后面就沉底看不见。
      if (_versionItem case final MediaServerItem versionItem
          when _versionIndex >= 0)
        SliverToBoxAdapter(
          child: MediaServerVersionSection(
            versions: versionItem.versions,
            selectedIndex: _versionIndex,
            focusPrefix: '${widget.session.serverId}-version-${versionItem.id}',
            onSelected: _selectVersion,
          ),
        ),
      if (_isSeries) ...<Widget>[
        SliverToBoxAdapter(child: _buildEpisodeSectionHeader(tokens)),
        ..._buildEpisodeSlivers(tokens),
      ],
      // 简介已在 hero 里（可展开）；这里只留事实行。
      SliverToBoxAdapter(
        child: CollectionWorkDetailsSection(
          overview: _detail.overview,
          showOverview: false,
          facts: <(String, String)>[
            if (genres.isNotEmpty) (t.video_work_genres, genres.join(' · ')),
          ],
        ),
      ),
    ];
  }

  /// 海报面板 hero（重设计外壳）：数据与原 [CollectionDetailHero] 同源（背景图 /
  /// 封面 / logo / 信息胶囊 / 续播行 / 主次按钮与 key），只换视觉。
  Widget _buildPosterHero({
    required ImageProvider? cover,
    required ImageProvider? backdrop,
    required ImageProvider? logo,
    required bool canPlay,
  }) {
    final String? originalTitle = _detail.originalTitle?.trim();
    return VideoPosterDetailHero(
      title: _detail.name,
      mediaType: _isSeries ? 'tv' : 'movie',
      originalTitle:
          originalTitle == null ||
              originalTitle.isEmpty ||
              originalTitle == _detail.name
          ? null
          : originalTitle,
      cover: cover,
      backdrop: backdrop,
      logo: logo,
      logoSemanticsName: _detail.name,
      pills: _heroChips(),
      continueLabel: _continueLabel(),
      summary: _detail.overview,
      primaryAction: MediaDetailPrimaryButton(
        icon: FushiIcons.play,
        label: MediaDetailResumeFab.labelFor(
          watching: true,
          started: _resumesMidway,
        ),
        buttonKey: const ValueKey<String>('media-server-detail-play'),
        onPressed: canPlay ? _playPrimary : null,
      ),
      secondaryActions: <Widget>[
        ?_buildDownloadAction(),
        ..._buildLibraryActions(),
      ],
    );
  }

  /// 「播放」会从中途接着播（电影有断点 / 剧的续播集有断点）：主按钮改叫「继续
  /// 观看」，与 hero 续播行同一口径。
  bool get _resumesMidway {
    if (!_isSeries) return !_detail.played && _detail.positionMs > 0;
    final int index = _continueIndex;
    return index >= 0 && _episodes[index].positionMs > 0;
  }

  /// hero 次按钮「下载到本机」：只有会话接了下载出口才出（见
  /// [MediaServerSession.download]）。电影下自己；剧下续播那一集，同伴是当前季
  /// 已加载的全部集（与「播放」同一份请求形态，由下载出口决定下一集还是整季）。
  Widget? _buildDownloadAction() {
    final MediaServerDownloadHandler? download = widget.session.download;
    if (download == null) return null;
    final bool ready = !_isSeries || _episodes.isNotEmpty;
    return MediaDetailSecondaryButton(
      buttonKey: const ValueKey<String>('media-server-detail-download'),
      icon: FushiIcons.download,
      label: t.remote_video_download,
      onPressed: !ready
          ? null
          : () {
              if (!_isSeries) {
                download(
                  context,
                  MediaServerPlayRequest(
                    browser: _browser,
                    info: _browser.toRemoteVideoInfo(_detail),
                  ),
                );
                return;
              }
              final int index = _continueIndex < 0 ? 0 : _continueIndex;
              download(
                context,
                MediaServerPlayRequest(
                  browser: _browser,
                  info: _browser.toRemoteVideoInfo(_episodes[index]),
                  members: <RemoteVideoInfo>[
                    for (final MediaServerItem e in _episodes)
                      _browser.toRemoteVideoInfo(e),
                  ],
                  initialIndex: index,
                ),
              );
            },
    );
  }

  /// hero 次按钮「加入 / 移出媒体库」：只有会话接了本地库才出（见
  /// [MediaServerSession.library]）。剧在集清单回来前「加入」禁用（与「播放」同门）。
  List<Widget> _buildLibraryActions() {
    if (widget.session.library == null) return const <Widget>[];
    final bool ready = !_isSeries || _episodes.isNotEmpty;
    return <Widget>[
      if (_canAddToLibrary)
        MediaDetailSecondaryButton(
          buttonKey: const ValueKey<String>('media-server-detail-library-add'),
          icon: FushiIcons.libraryAdd,
          label: t.video_online_library_add,
          busy: _libraryBusy,
          onPressed: !ready ? null : () => unawaited(_addToLibrary()),
        ),
      if (_inLibrary)
        MediaDetailSecondaryButton(
          buttonKey: const ValueKey<String>(
            'media-server-detail-library-remove',
          ),
          // 「−」：与「加入」的「+」成对，一眼看出这部已在库里、点了是移出。
          icon: FushiIcons.remove,
          label: t.video_online_library_remove,
          selected: true,
          busy: _libraryBusy,
          onPressed: () => unawaited(_removeFromLibrary()),
        ),
    ];
  }

  String _seasonLabel(MediaServerItem season) => season.seasonNumber != null
      ? t.collection_group_season(n: season.seasonNumber!)
      : season.name;

  /// 「选集」标题（计数胶囊）+ 多季时的季分段（与本地系列详情同一枚浮动胶囊，
  /// [CollectionSeasonTabBar]：Tab / 方向键逐个聚焦、Enter 选中、可横滑）。
  Widget _buildEpisodeSectionHeader(FushiDesignTokens tokens) {
    final TabController? seasonTabs = _seasonTabs;
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacing.section),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          CollectionSectionTitle(
            t.video_episode_list,
            count: _episodes.isEmpty ? null : _episodes.length,
          ),
          if (seasonTabs != null && _seasons.length > 1)
            CollectionSeasonTabBar(
              controller: seasonTabs,
              labels: <String>[
                for (final MediaServerItem season in _seasons)
                  _seasonLabel(season),
              ],
              tabKeys: <Key>[
                for (final MediaServerItem season in _seasons)
                  ValueKey<String>('media-server-season-${season.id}'),
              ],
            ),
          SizedBox(height: tokens.spacing.card),
        ],
      ),
    );
  }

  List<Widget> _buildEpisodeSlivers(FushiDesignTokens tokens) {
    if (_episodesLoading && _episodes.isEmpty) {
      return <Widget>[
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
          sliver: SliverToBoxAdapter(
            child: FushiSkeletonShimmer(
              child: Column(
                children: <Widget>[
                  for (int i = 0; i < 3; i++) ...<Widget>[
                    FushiSkeleton(
                      height: kCollectionEpisodeCardHeight,
                      borderRadius: FushiM3eShape.cardRadius,
                    ),
                    const SizedBox(height: 12),
                  ],
                ],
              ),
            ),
          ),
        ),
      ];
    }
    if (_episodesError != null && _episodes.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.cloudOff,
            tone: FushiPlaceholderTone.error,
            message: t.media_server_items_load_failed,
            detail: '$_episodesError',
            action: FushiFilledButton.icon(
              key: const ValueKey<String>('media-server-episodes-retry'),
              onPressed: () => unawaited(_reloadEpisodes()),
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(t.retry),
            ),
          ),
        ),
      ];
    }
    if (_episodes.isEmpty) {
      return <Widget>[
        SliverToBoxAdapter(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.video,
            message: t.video_episode_list_empty,
          ),
        ),
      ];
    }
    final int continueIndex = _continueIndex;
    final int count = _episodes.length;
    const double spacing = 12;
    // 重设计外壳：分集走剧照格（够宽时网格、窄屏一集一行，见
    // [MediaPosterEpisodeTile]），与本地系列详情同一套；墨水屏照旧 hayase 宽卡。
    final bool posterTiles = shellRedesignActive(context);
    return <Widget>[
      // 与本地系列详情同一套网格几何（[collectionEpisodeColumns] /
      // [kCollectionEpisodeCardHeight]）：宽屏两列、否则一列，卡高固定。
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
        sliver: FushiSliverWidthBuilder(
          builder: (BuildContext context, double crossAxisExtent) {
            final double width = crossAxisExtent;
            final bool stills =
                posterTiles && width >= kMediaPosterEpisodeGridMinWidth;
            final int columns = !posterTiles
                ? collectionEpisodeColumns(width)
                : (stills ? mediaPosterEpisodeColumns(width, spacing) : 1);
            final double columnWidth =
                (width - spacing * (columns - 1)) / columns;
            final double cellHeight = !posterTiles
                ? kCollectionEpisodeCardHeight
                : (stills
                      ? mediaPosterEpisodeTileHeight(
                          columnWidth,
                          textScaler: MediaQuery.textScalerOf(context),
                        )
                      : kMediaPosterEpisodeRowHeight);
            final bool? posterHorizontal = posterTiles ? !stills : null;
            return FushiEntranceScope(
              replayKey: _episodeEpoch,
              child: SliverGrid.builder(
                itemCount: count,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  childAspectRatio: columnWidth / cellHeight,
                  crossAxisSpacing: spacing,
                  mainAxisSpacing: spacing,
                ),
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int index) => _buildEpisodeCard(
                    context,
                    _episodes[index],
                    isContinue: index == continueIndex,
                    posterHorizontal: posterHorizontal,
                  ),
                ),
              ),
            );
          },
        ),
      ),
      if (_episodesLoadingMore)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(tokens.spacing.card),
            child: const FushiLoadingView(compact: true),
          ),
        ),
    ];
  }

  /// 一集一张卡（与本地系列详情同一张 [CollectionEpisodeCard]）：整卡可点 / Enter /
  /// 手柄 A 播放。卡本身是纯视觉（IgnorePointer），点击由外层墨水接、焦点由
  /// [FushiFocusTarget] 接。测试与 itest 按 `media-server-episode-<id>` 定位，key
  /// 放在最外层。
  ///
  /// [posterHorizontal] 非 null = 重设计外壳的剧照格（[MediaPosterEpisodeTile]，
  /// true 时一集一行）；null = 原 hayase 宽卡。数据求值两者同一份。
  Widget _buildEpisodeCard(
    BuildContext context,
    MediaServerItem episode, {
    required bool isContinue,
    bool? posterHorizontal,
  }) {
    final String duration = formatMediaServerDuration(episode.durationMs);
    final int versionCount =
        _episodeVersions[episode.id]?.length ?? episode.knownVersionCount ?? 0;
    final ImageProvider? thumb = mediaServerCoverImage(
      _browser,
      episode,
      kind: episode.hasThumb
          ? MediaServerImageKind.thumb
          : MediaServerImageKind.primary,
    );
    final List<String> meta = <String>[
      if (duration.isNotEmpty) duration,
      if (versionCount > 1) t.media_server_version_count(n: versionCount),
    ];
    final Widget visual = posterHorizontal != null
        ? MediaPosterEpisodeTile(
            image: thumb,
            horizontal: posterHorizontal,
            // 缺集号就不画集号：列表位置不是集号（VF5D4O_Tyx）。
            number: episode.episodeNumber?.toString(),
            title: episode.name,
            meta: meta,
            completed: episode.played,
            positionMs: episode.positionMs,
            progress: mediaServerProgress(episode),
            isContinue: isContinue,
          )
        : CollectionEpisodeCard(
            thumb: collectionEpisodeThumb(context, thumb),
            // 缺集号就不画集号：列表位置不是集号（VF5D4O_Tyx）。
            number: episode.episodeNumber?.toString(),
            title: episode.name,
            summary: episode.overview,
            meta: meta,
            completed: episode.played,
            positionMs: episode.positionMs,
            progress: mediaServerProgress(episode),
            isContinue: isContinue,
          );
    final Widget card = FushiPressScale(
      // 长按 / 右键：重新选版本再播（记住过也问）。不支持多版本的服务器与点按同义。
      // 右键走绑定表（ContextMenuTrigger），右键被别的动作占用时自动让位。
      child: ContextMenuTrigger(
        onInvoke: (Offset _) => unawaited(_showEpisodeMenu(episode)),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: RoundedRectangleBorder(
              borderRadius: FushiM3eShape.cardRadius,
            ),
            canRequestFocus: false,
            onTap: () => unawaited(_openEpisode(episode)),
            onLongPress: () => unawaited(_showEpisodeMenu(episode)),
            child: visual,
          ),
        ),
      ),
    );
    final Widget focusable = FushiFocusRoot.maybeControllerOf(context) == null
        ? card
        : Actions(
            actions: <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  unawaited(_openEpisode(episode));
                  return null;
                },
              ),
            },
            child: FushiFocusTarget(
              id: FushiFocusId(
                '${widget.session.serverId}-episode-${episode.id}',
              ),
              child: card,
            ),
          );
    return KeyedSubtree(
      key: ValueKey<String>('media-server-episode-${episode.id}'),
      child: focusable,
    );
  }
}

/// 「版本」区（多版本电影 / 集的详情页）：版本胶囊行（[FushiSelectableChip]：
/// MD3 filter chip / Apple 液态玻璃胶囊，可 Tab / 方向键逐个聚焦、Enter 选中）
/// + 选中版本的规格行与音轨 / 字幕轨清单。换版本时规格块交叉淡入
/// （[fushiMotionDuration]，墨水屏与「减弱动态效果」下瞬切）。
class MediaServerVersionSection extends StatelessWidget {
  const MediaServerVersionSection({
    required this.versions,
    required this.selectedIndex,
    required this.focusPrefix,
    required this.onSelected,
    super.key,
  });

  final List<MediaServerVersion> versions;
  final int selectedIndex;
  final String focusPrefix;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color secondary = FushiRoleColors.of(context).secondaryLabel;
    final _VersionSummaryStyle summaryStyle = _VersionSummaryStyle.of(context);
    final MediaServerVersion selected = versions[selectedIndex];
    return Padding(
      key: const ValueKey<String>('media-server-versions'),
      padding: EdgeInsets.only(top: tokens.spacing.section),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          CollectionSectionTitle(t.media_server_versions),
          SizedBox(height: tokens.spacing.gap),
          HorizontalDragScrollable(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              // 上下各留 4：玻璃胶囊的投影不被横滚区裁掉。
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacing.page,
                vertical: 4,
              ),
              child: Row(
                children: <Widget>[
                  for (int i = 0; i < versions.length; i++) ...<Widget>[
                    if (i > 0) SizedBox(width: tokens.spacing.gap),
                    FushiSelectableChip(
                      key: ValueKey<String>(
                        'media-server-version-${versions[i].id}',
                      ),
                      label: versions[i].title,
                      selected: i == selectedIndex,
                      allowLabelOverflow: true,
                      focusId: FushiFocusId('$focusPrefix-${versions[i].id}'),
                      onSelected: (bool _) => onSelected(i),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.gap,
              tokens.spacing.page,
              0,
            ),
            child: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.short),
              layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
                alignment: Alignment.topLeft,
                children: <Widget>[...previous, ?current],
              ),
              child: Column(
                key: ValueKey<String>(
                  'media-server-version-info-${selected.id}',
                ),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (selected.qualitySummary.isNotEmpty)
                    Text(
                      selected.qualitySummary,
                      style: tokens.type.listTitle.copyWith(
                        fontWeight: summaryStyle.qualityWeight,
                      ),
                    ),
                  if (selected.audioTracks.isNotEmpty)
                    _trackLine(
                      tokens,
                      secondary,
                      t.video_audio_track,
                      selected.audioTracks,
                    ),
                  if (selected.subtitleTracks.isNotEmpty)
                    _trackLine(
                      tokens,
                      secondary,
                      t.section_video_subtitles,
                      selected.subtitleTracks,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _trackLine(
    FushiDesignTokens tokens,
    Color color,
    String label,
    List<MediaServerStreamTrack> tracks,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        '$label: ${tracks.map((MediaServerStreamTrack s) => s.label).where((String l) => l.isNotEmpty).join(' / ')}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: tokens.type.metadata.copyWith(color: color),
      ),
    );
  }
}

/// 集卡菜单的选择结果。
enum _EpisodeMark { watched, unwatched, through, pickVersion }

/// 版本区「画质摘要」行的字重契约：Apple semibold（列表行标题口径），M3E medium。
@immutable
class _VersionSummaryStyle implements FushiSkinStyle {
  const _VersionSummaryStyle({required this.qualityWeight});

  factory _VersionSummaryStyle.of(BuildContext context) =>
      fushiStyleBySkin<_VersionSummaryStyle>(
        context,
        material: () =>
            const _VersionSummaryStyle(qualityWeight: FontWeight.w500),
        apple: () => const _VersionSummaryStyle(qualityWeight: FontWeight.w600),
      );

  final FontWeight qualityWeight;
}
