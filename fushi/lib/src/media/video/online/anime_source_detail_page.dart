import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/media/downloads/download_source_method.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_action.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_login_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_url.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/media/online/online_work_detail.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/media/video/online/anime_source_library.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/media/video/online/anime_source_video_client.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:url_launcher/url_launcher.dart';

/// 视频源扩展的作品页：详情 + 剧集列表 → 内置播放器（起播默认选线路）。
///
/// 这是三域在线作品页的**版式基准**（2026-09-27「浏览」阶段 2，[OnlineWorkHeader]
/// 等共用件就是从本页抽出来的）：点集**直接进播放器**——取流、默认选线路（扩展标的
/// `preferred` / 排序第一条）都在播放页的「正在连接视频流」阶段做，多条候选
/// （画质 / hoster）不在这里弹选择器拦一道，用户进去后在播放器画质菜单里换线路
/// （[AnimeSourceVideoClient] 的 `RemoteVideoStreamVariants` 能力）。播放页拿到整部
/// 作品的集列表当 `remoteCollectionMembers`，看完自动连播下一集。
///
/// 主操作「继续观看」落到最近看过的那一集：播放页在合集模式下按「成员 id, 0」
/// 记远端断点（`videoRemotePositionEpisodeAtPrefKey`），本页按同一把键取最新的一集。
/// 另有「加入媒体库 / 移出媒体库」「下载全部」与每集的下载按钮（阶段 2b，见
/// [AnimeSourceLibrary]）：入库是每集一行流媒体书，下载交给 app 级下载管理器
/// （任务在「浏览 › 下载」），下完的集就是普通本地视频，点它直接播本地文件。
class AnimeSourceDetailPage extends ConsumerStatefulWidget {
  const AnimeSourceDetailPage({
    required this.manager,
    required this.sourceContext,
    required this.anime,
    super.key,
    this.repositoryOverride,
    this.openPlayer,
    this.openExternal,
    this.subtitleLanguageResolver,
  });

  final MihonManager manager;
  final MihonSourceContext sourceContext;
  final MihonAnime anime;

  /// 测试注入；生产从 `AppModel.database` 建。
  final VideoBookRepository? repositoryOverride;

  /// 测试注入：替换真实播放页的 push（widget 测试里起不了 libmpv）。
  final Future<void> Function(
    BuildContext context,
    AnimeSourceVideoClient client,
    RemoteVideoInfo info,
    int index,
  )?
  openPlayer;

  /// 测试注入：默认用系统浏览器打开（[launchUrl]）。
  final Future<void> Function(Uri url)? openExternal;

  /// 测试注入：默认字幕轨的首选语言；生产读偏好（见 `_preferredSubtitleLanguage`）。
  final String? Function()? subtitleLanguageResolver;

  @override
  ConsumerState<AnimeSourceDetailPage> createState() =>
      _AnimeSourceDetailPageState();
}

class _AnimeSourceDetailPageState extends ConsumerState<AnimeSourceDetailPage> {
  late MihonAnime _anime = widget.anime;
  List<MihonEpisode> _episodes = const <MihonEpisode>[];
  AnimeSourceVideoClient? _client;

  /// 最近看过的一集（按远端断点时间戳取最新）；-1 = 一集都没看过。
  int _resumeIndex = -1;

  /// 本作品各集的入库状态（有在线行 / 已下载 / 库里没有）；读出来之前为 null。
  AnimeSourceEpisodeStatus? _libraryStatus;
  Set<String> get _downloadedIds =>
      _libraryStatus?.downloaded ?? const <String>{};
  bool _libraryBusy = false;
  bool _loading = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _client?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final MihonSourceContext context = widget.sourceContext;
      final MihonAnime details = await widget.manager.animeRuntime
          .getAnimeDetails(
            context.extension,
            context.source,
            _anime,
            preferences: context.preferences,
          );
      final List<MihonEpisode> episodes = await widget.manager.animeRuntime
          .getEpisodes(
            context.extension,
            context.source,
            details,
            preferences: context.preferences,
          );
      if (!mounted) return;
      final List<MihonEpisode> ordered = sortEpisodesForPlayback(episodes);
      _client?.dispose();
      setState(() {
        _anime = details;
        _episodes = ordered;
        _client = AnimeSourceVideoClient(
          manager: widget.manager,
          context: context,
          anime: details,
          episodes: ordered,
          subtitleLanguageResolver:
              widget.subtitleLanguageResolver ?? _preferredSubtitleLanguage,
        );
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error;
      });
      return;
    }
    // 在详情加载的 try 之外：断点只决定「继续观看」落点，读不到不能冒充成「详情
    // 加载失败」。
    _reloadResumeIndex();
    unawaited(_reloadLibraryState());
  }

  AnimeSourceLibrary? _libraryOrNull() {
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null) return null;
    return AnimeSourceLibrary(
      database: appModel.database,
      repository: widget.repositoryOverride,
      // 下载完登记本地行时把在线断点接过去。闭包只抓 appModel（不抓 ref）：下载
      // 可能在本页退出后才完成。
      onlinePositionReader: (String id) => _readOnlinePosition(appModel, id),
    );
  }

  /// 一集的在线断点：与播放页合集模式落盘同一把键 `(成员 id, 0)`（见
  /// `_VideoFushiPageState._remoteEpisodeIdentity`）。没有 / 近起点返回 null。
  static AnimeOnlinePosition? _readOnlinePosition(
    AppModel appModel,
    String id,
  ) {
    int readInt(String key) {
      final Object? raw = appModel.prefsRepo.getPref(key, defaultValue: 0);
      return raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}') ?? 0;
    }

    final int positionMs = readInt(videoRemotePositionEpisodePrefKey(id, 0));
    if (positionMs <= 0) return null;
    return (
      positionMs: positionMs,
      playedAt: readInt(videoRemotePositionEpisodeAtPrefKey(id, 0)),
    );
  }

  Future<void> _reloadLibraryState() async {
    final AnimeSourceVideoClient? client = _client;
    final AnimeSourceEpisodeStatus status;
    try {
      final AnimeSourceLibrary? library = _libraryOrNull();
      if (client == null || library == null) return;
      status = await library.episodeStatus(client);
    } on Object catch (error, stack) {
      // 入库状态只决定按钮是「加入」还是「移出」、哪些集已下载：读不到时页面照常
      // 在线可用，记日志而不是让它变成未捕获的异步错误。
      ErrorLogService.instance.log(
        'AnimeSourceDetailPage.libraryState',
        error,
        stack,
      );
      return;
    }
    if (!mounted || !identical(client, _client)) return;
    setState(() => _libraryStatus = status);
  }

  /// 「加入媒体库」：还有集不在库里（没入过库 / 只下载过其中几集 / 刷新后多了新集）
  /// 就显示。状态还没读出来时也显示（按钮本身在剧集加载完前是禁用的）。
  bool get _canAddToLibrary => _libraryStatus?.canAdd ?? true;

  /// 「移出媒体库」：有在线行可删才显示。已下载的集是普通本地视频，不算。
  bool get _canRemoveFromLibrary => _libraryStatus?.canRemove ?? false;

  /// 「加入媒体库」：每集一行流媒体书，归进作品合集（刷新后再点只补新集）。
  Future<void> _addToLibrary() async {
    final AnimeSourceVideoClient? client = _client;
    final AnimeSourceLibrary? library = _libraryOrNull();
    if (client == null || library == null || _libraryBusy) return;
    setState(() => _libraryBusy = true);
    try {
      final int added = await library.addToLibrary(client);
      FushiToast.show(
        msg: t.video_online_library_added(n: added),
        severity: ToastSeverity.success,
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('AnimeSourceDetailPage.add', error, stack);
      FushiToast.show(msg: '$error', severity: ToastSeverity.error);
    } finally {
      if (mounted) setState(() => _libraryBusy = false);
    }
    await _reloadLibraryState();
  }

  /// 「移出媒体库」：删在线行；已下载的集是普通本地视频，留在库里（删它们走媒体库
  /// 自己的删除，那里有「同时删除本地文件」的确认）。
  Future<void> _removeFromLibrary() async {
    final AnimeSourceVideoClient? client = _client;
    final AnimeSourceLibrary? library = _libraryOrNull();
    if (client == null || library == null || _libraryBusy) return;
    setState(() => _libraryBusy = true);
    try {
      // 一行都没删（状态过期：别处已经移出 / 这些集刚下载完成了本地行）就不报
      // 「已移出」——下面重读状态后按钮自己会更新。
      if (await library.removeFromLibrary(client) > 0) {
        FushiToast.show(msg: t.video_online_library_removed);
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'AnimeSourceDetailPage.remove',
        error,
        stack,
      );
      FushiToast.show(msg: '$error', severity: ToastSeverity.error);
    } finally {
      if (mounted) setState(() => _libraryBusy = false);
    }
    await _reloadLibraryState();
  }

  /// 下载若干集（交给 app 级下载管理器；任务在「浏览 › 下载」）。
  Future<void> _download(List<String> ids) async {
    final AnimeSourceVideoClient? client = _client;
    final AnimeSourceLibrary? library = _libraryOrNull();
    if (client == null || library == null || ids.isEmpty) return;
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    FushiToast.show(msg: t.video_online_download_started);
    await startAnimeEpisodeDownloads(
      manager: manager,
      library: library,
      template: client,
      episodeIds: ids,
    );
    if (mounted) await _reloadLibraryState();
  }

  Future<void> _downloadAll() async {
    final AnimeSourceVideoClient? client = _client;
    if (client == null) return;
    await _download(<String>[
      for (final RemoteVideoInfo info in client.remoteVideos)
        if (!_downloadedIds.contains(info.id)) info.id,
    ]);
  }

  /// 拿不到 AppModel 是正常状态（没有 ProviderScope 的宿主树，如 widget 测试）：
  /// 页面照常展示，只是没有「继续观看」落点。与 `MangaSeriesPage` 同一口径。
  AppModel? get _appModelOrNull {
    try {
      return ref.read(appProvider);
    } on Object {
      return null;
    }
  }

  /// 按远端断点时间戳找最近看过的一集。键与播放页合集模式的落盘同式：
  /// `(成员 id, 0)`（见 `_VideoFushiPageState._remoteEpisodeIdentity`）。
  void _reloadResumeIndex() {
    final AnimeSourceVideoClient? client = _client;
    final AppModel? appModel = _appModelOrNull;
    if (client == null || appModel == null || !mounted) return;
    final List<RemoteVideoInfo> members = client.remoteVideos;
    int best = -1;
    int bestAt = 0;
    for (int index = 0; index < members.length; index++) {
      final Object? at = appModel.prefsRepo.getPref(
        videoRemotePositionEpisodeAtPrefKey(members[index].id, 0),
        defaultValue: 0,
      );
      final int atMs = at is int ? at : 0;
      if (atMs > bestAt) {
        bestAt = atMs;
        best = index;
      }
    }
    if (best != _resumeIndex) setState(() => _resumeIndex = best);
  }

  /// 扩展字幕轨的默认语言：与自动下字幕同一条链（字幕工作台的默认语言 > 默认内容
  /// 语言），都没设就不表态、保持扩展给的轨序。client 起播时才调用（见
  /// [AnimeSourceVideoClient.preferredSubtitleLanguage]）。
  String? _preferredSubtitleLanguage() {
    // 播放页叠在本页之上，本页正常一直挂着；万一已卸载，`ref` 不可用，不表态。
    if (!mounted) return null;
    final AppModel appModel = ref.read(appProvider);
    return resolveSubtitleDownloadLanguage(
      explicitSubtitlePreference: appModel.jimakuDefaultLanguage,
      globalDefaultContentLanguage: appModel.defaultContentLanguage,
    );
  }

  /// 点集即进播放器：取流与选线路交给播放页（它有「正在连接视频流」阶段与失败态，
  /// 没可播流也在那里以 `video_online_stream_none` 报出）。
  Future<void> _play(int index) async {
    final AnimeSourceVideoClient? client = _client;
    if (client == null) return;
    // 已下载到本机的集直接播本地文件（普通本地视频行，进度与在线时同一个 bookUid）。
    final String id = client.remoteVideos[index].id;
    if (_downloadedIds.contains(id) && widget.openPlayer == null) {
      final VideoBookRepository repo =
          widget.repositoryOverride ??
          VideoBookRepository(ref.read(appProvider).database);
      await Navigator.of(context).push(
        adaptivePageRoute<void>(
          context: context,
          builder: (BuildContext context) =>
              VideoFushiPage.neutralized(bookUid: id, repo: repo),
        ),
      );
      _reloadResumeIndex();
      return;
    }
    await _openPlayer(client, index);
  }

  Future<void> _openPlayer(AnimeSourceVideoClient client, int index) async {
    final List<RemoteVideoInfo> members = client.remoteVideos;
    final RemoteVideoInfo info = members[index];
    final Future<void> Function(
      BuildContext,
      AnimeSourceVideoClient,
      RemoteVideoInfo,
      int,
    )?
    override = widget.openPlayer;
    if (override != null) {
      await override(context, client, info, index);
      return;
    }
    final VideoBookRepository repo =
        widget.repositoryOverride ??
        VideoBookRepository(ref.read(appProvider).database);
    await Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => VideoFushiPage.neutralizedRemote(
          info: info,
          repo: repo,
          client: client,
          remoteCollectionMembers: members.length > 1 ? members : null,
          initialEpisodeIndex: members.length > 1 ? index : null,
        ),
      ),
    );
    // 播放页退出时已把断点落进 prefs：回来立刻刷新「继续观看」落点。
    _reloadResumeIndex();
  }

  /// 本源能不能在 app 里登录（运行时接受浏览器登录态、baseUrl 解析得出 host）。
  bool get _loginAvailable =>
      mihonLoginTarget(
        runtime: widget.manager.runtime,
        baseUrl: widget.sourceContext.source.baseUrl,
      ) !=
      null;

  /// 菜单「登录」：与漫画作品页同一个登录页；登完立刻从源重取剧集。
  Future<void> _login() async {
    final bool saved = await openMihonWebLogin(
      context,
      runtime: widget.manager.runtime,
      sourceName: widget.sourceContext.source.name,
      baseUrl: widget.sourceContext.source.baseUrl,
    );
    if (!mounted || !saved) return;
    FushiToast.show(msg: t.mihon_source_login_saved);
    await _load();
  }

  /// 「在网站打开」：源站网页地址（扩展的 `getAnimeUrl`，兜底 baseUrl + url）交给
  /// 系统浏览器。打不开浏览器不算本页错误，只提示。
  Future<void> _openWebsite() async {
    final Uri? url = await resolveMihonAnimeWebUrl(
      runtime: widget.manager.runtime,
      context: widget.sourceContext,
      anime: _anime,
    );
    if (!mounted) return;
    if (url == null) {
      FushiToast.show(
        msg: t.mihon_source_website_unavailable,
        severity: ToastSeverity.warning,
      );
      return;
    }
    try {
      await (widget.openExternal ?? _launchExternal)(url);
    } on Object catch (error) {
      if (!mounted) return;
      FushiToast.show(msg: '$error', severity: ToastSeverity.error);
    }
  }

  static Future<void> _launchExternal(Uri url) async {
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  // ---------------------------------------------------------------------------
  // 多选（长按某集进入 → 底部批量栏「下载所选」）
  // ---------------------------------------------------------------------------

  /// 多选模式下选中的集 id；null = 不在多选模式。
  Set<String>? _selection;

  void _enterSelection([String? id]) {
    setState(() => _selection = <String>{?id});
  }

  void _exitSelection() {
    if (_selection == null) return;
    setState(() => _selection = null);
  }

  void _toggleSelected(String id) {
    final Set<String>? selection = _selection;
    if (selection == null) return;
    setState(() {
      if (!selection.remove(id)) selection.add(id);
    });
  }

  List<String> get _episodeIds => <String>[
    for (final RemoteVideoInfo info
        in _client?.remoteVideos ?? const <RemoteVideoInfo>[])
      info.id,
  ];

  Future<void> _downloadSelected() async {
    final Set<String>? selection = _selection;
    if (selection == null) return;
    final List<String> ids = <String>[
      for (final String id in _episodeIds)
        if (selection.contains(id) && !_downloadedIds.contains(id)) id,
    ];
    _exitSelection();
    await _download(ids);
  }

  Widget _buildBatchActionBar(Set<String> selection) {
    final List<String> ids = _episodeIds;
    return BatchActionBar(
      key: const ValueKey<String>('anime_source_batch_bar'),
      selectedCount: selection.length,
      onSelectAll: () => setState(() => selection.addAll(ids)),
      onInvertSelection: () => setState(() {
        final Set<String> next = <String>{
          for (final String id in ids)
            if (!selection.contains(id)) id,
        };
        selection
          ..clear()
          ..addAll(next);
      }),
      actions: <Widget>[
        FushiIconButton(
          key: const ValueKey<String>('anime_source_download_selected'),
          tooltip: t.manga_online_download_selected,
          icon: FushiIcons.download,
          enabled: selection.any((String id) => !_downloadedIds.contains(id)),
          onTap: () => unawaited(_downloadSelected()),
        ),
        FushiIconButton(
          key: const ValueKey<String>('anime_source_selection_close'),
          tooltip: t.dialog_cancel,
          icon: FushiIcons.close,
          onTap: _exitSelection,
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 页面
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final Set<String>? selection = _selection;
    // 页头只留标题：「在网站打开」「刷新」收进作品头部的「⋯」菜单（M3E 详情骨架）。
    return PopScope(
      // 多选模式下返回键先退出多选，不直接离开作品页。
      canPop: selection == null,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) _exitSelection();
      },
      // 重设计外壳：海报面板版式（与漫画系列 / 视频作品详情同一套，见
      // media_poster_detail.dart），返回键是 [MediaPosterDetailChrome] 的裸图标
      // 页头。扩展源封面是字节流取图、拿不到 ImageProvider，面板按作品名折出
      // 色相。墨水屏走下面的原版式。
      child: shellRedesignActive(context)
          ? Scaffold(
              backgroundColor: fushiPageBackgroundColor(context),
              bottomNavigationBar: selection == null
                  ? null
                  : _buildBatchActionBar(selection),
              body: MediaPosterDetailTheme(
                image: null,
                fallbackKey: _anime.title,
                child: MediaPosterDetailChrome(
                  title: _anime.title,
                  ownPrimaryScroll: true,
                  child: _buildBody(context, poster: true),
                ),
              ),
            )
          : FushiPageScaffold(
              // hero 里已有大标题：顶栏标题等它滚出视口再淡入（不同屏重复）。
              revealTitleAfterScroll: kMediaDetailTitleRevealOffset,
              title: _anime.title,
              subtitle: widget.sourceContext.source.name,
              // 正文铺到悬浮页头底下（脚手架默认）：背景一直画到窗口顶端。
              bottomNavigationBar: selection == null
                  ? null
                  : _buildBatchActionBar(selection),
              body: _buildBody(context, poster: false),
            ),
    );
  }

  Widget _buildBody(BuildContext context, {required bool poster}) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    final bool selecting = _selection != null;
    final int resume = _resumeIndex;
    final bool started = resume >= 0 && resume < _episodes.length;
    // 「继续 / 开始观看」悬浮按钮：与 hero 主按钮同一集；没有分集 / 多选时不出。
    final Widget? fab = _loading || _episodes.isEmpty || selecting
        ? null
        : MediaDetailResumeFab(
            buttonKey: const ValueKey<String>('anime_source_resume_fab'),
            watching: true,
            started: started,
            itemLabel: _episodeTitle(_episodes[started ? resume : 0]),
            onPressed: () => unawaited(_play(started ? resume : 0)),
          );
    final List<Widget> slivers = <Widget>[
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: page),
        sliver: SliverToBoxAdapter(
          child: OnlineWorkSectionTitle(
            t.video_online_episodes_title,
            count: _episodes.isEmpty ? null : _episodes.length,
            trailing: _episodes.isEmpty || _client == null
                ? null
                : FushiIconButtonControl(
                    key: const ValueKey<String>('anime_source_select'),
                    tooltip: selecting ? t.dialog_cancel : t.batch_select,
                    isSelected: selecting,
                    onPressed: selecting
                        ? _exitSelection
                        : () => _enterSelection(),
                    icon: FushiIcon(
                      selecting ? FushiIcons.close : FushiIcons.checklist,
                    ),
                  ),
          ),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: page),
        sliver: _buildEpisodeList(),
      ),
    ];
    if (poster) {
      return FushiEntranceScope(
        child: MediaPosterDetailLayout(
          bottomPadding: page,
          fab: fab,
          header: _buildHeader(poster: true),
          slivers: slivers,
        ),
      );
    }
    return MediaDetailLayout(
      fab: fab,
      header: _buildHeader(poster: false),
      slivers: slivers,
    );
  }

  Widget _buildHeader({required bool poster}) {
    final Object? error = _error;
    final int resume = _resumeIndex;
    final bool canPlay = !_loading && _episodes.isNotEmpty;
    final String? author = _anime.author?.trim();
    final String? artist = _anime.artist?.trim();
    final String? status = _animeStatusLabel(_anime.status);
    // 作品级下载进度（任一集在下）：主按钮下挂波浪条。只订阅整数百分比
    // （BUG-2944），字节级回报不整页重建。
    final List<String> ids = _episodeIds;
    final InterconnectDownloadAggregateBadgeState? downloads =
        _appModelOrNull == null || ids.isEmpty
        ? null
        : ref.watch(
            interconnectDownloadManagerProvider.select(
              (m) => m.aggregateBadgeStateFor(ids),
            ),
          );
    return OnlineWorkHeader(
      posterPanel: poster,
      coverMaterial: ShelfCoverMaterial.glossyPoster,
      cover: MihonSourceImage(
        runtime: widget.manager.runtime,
        cache: widget.manager.coverCache,
        context: widget.sourceContext,
        url: _anime.coverUrl,
      ),
      title: _anime.title,
      overline: widget.sourceContext.source.name,
      chips: <MediaDetailChip>[
        if (author != null && author.isNotEmpty)
          MediaDetailChip(author, icon: FushiIcons.person),
        if (artist != null && artist.isNotEmpty && artist != author)
          MediaDetailChip(artist),
        if (status != null)
          MediaDetailChip(status, tone: _animeStatusTone(_anime.status)),
        if (_canRemoveFromLibrary)
          MediaDetailChip(
            t.video_discovery_in_library,
            key: const ValueKey<String>('anime_source_in_library_chip'),
            icon: FushiIcons.video,
            tone: MediaDetailChipTone.primary,
          ),
        // Aniyomi 扩展从第三方站点取流（10-09「外部来源」提示）。
        ...extensionSourceDetailChips(),
      ],
      genres: splitOnlineWorkGenres(_anime.genre),
      description: _anime.description,
      primaryAction: MediaDetailPrimaryButton(
        buttonKey: const ValueKey<String>('anime_source_play'),
        icon: FushiIcons.play,
        label: _episodes.isEmpty
            ? t.play
            : MediaDetailResumeFab.labelFor(
                watching: true,
                started: resume >= 0 && resume < _episodes.length,
                itemLabel: _episodeTitle(
                  _episodes[resume >= 0 && resume < _episodes.length
                      ? resume
                      : 0],
                ),
              ),
        progress: downloads != null && downloads.isRunning
            ? downloads.percent / 100
            : null,
        onPressed: canPlay
            ? () => unawaited(_play(resume >= 0 ? resume : 0))
            : null,
      ),
      secondaryActions: <Widget>[
        // 「加入」与「移出」各按各的判据，可以同时出现：下载过其中几集后其余集
        // 仍能加入、已入库的作品刷新出新集仍能补；「移出」只删在线行。
        if (_canAddToLibrary)
          MediaDetailSecondaryButton(
            buttonKey: const ValueKey<String>('anime_source_library_add'),
            icon: FushiIcons.libraryAdd,
            label: t.video_online_library_add,
            busy: _libraryBusy,
            onPressed: !canPlay ? null : () => unawaited(_addToLibrary()),
          ),
        if (_canRemoveFromLibrary)
          MediaDetailSecondaryButton(
            buttonKey: const ValueKey<String>('anime_source_library_remove'),
            icon: FushiIcons.remove,
            label: t.video_online_library_remove,
            selected: true,
            busy: _libraryBusy,
            onPressed: () => unawaited(_removeFromLibrary()),
          ),
        MediaDetailSecondaryButton(
          buttonKey: const ValueKey<String>('anime_source_download_all'),
          icon: FushiIcons.download,
          label: t.video_online_download_all,
          onPressed: canPlay ? () => unawaited(_downloadAll()) : null,
        ),
      ],
      moreAdaptiveOverflow: true,
      moreItems: <MediaDetailMenuItem>[
        MediaDetailMenuItem(
          key: const ValueKey<String>('anime_source_open_website'),
          icon: FushiIcons.openInNew,
          label: t.mihon_source_website_open,
          onSelected: () => unawaited(_openWebsite()),
        ),
        // 源站要登录才给剧集 / 片源时的常驻入口（与漫画作品页同一口径）。
        if (_loginAvailable)
          MediaDetailMenuItem(
            key: const ValueKey<String>('anime_source_login'),
            icon: FushiIcons.login,
            label: t.mihon_source_login,
            enabled: !_loading,
            onSelected: () => unawaited(_login()),
          ),
        MediaDetailMenuItem(
          key: const ValueKey<String>('anime_source_refresh'),
          icon: FushiIcons.refresh,
          label: t.refresh,
          enabled: !_loading,
          onSelected: () => unawaited(_load()),
        ),
      ],
      extra: error == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 已有剧集时刷新失败：剧集照常可播，只在头部挂一条提示（没有剧集
                // 时错误占据剧集区，见 [_buildEpisodeList]）。
                if (_episodes.isNotEmpty)
                  FushiInlineNotice(
                    severity: FushiNoticeSeverity.error,
                    message: '$error',
                  ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  // 只放真要显示的按钮：零尺寸子项照样占 spacing。
                  children: <Widget>[
                    if (MihonCloudflareAction.shows(
                      runtime: widget.manager.runtime,
                      error: error,
                    ))
                      MihonCloudflareAction(
                        runtime: widget.manager.runtime,
                        error: error,
                        onVerified: _load,
                      ),
                    // 加载失败时在错误旁给登录入口（判不出是不是因为没登录，不猜）。
                    if (_loginAvailable)
                      MihonLoginAction(
                        runtime: widget.manager.runtime,
                        sourceName: widget.sourceContext.source.name,
                        baseUrl: widget.sourceContext.source.baseUrl,
                        onLoggedIn: _load,
                      ),
                  ],
                ),
              ],
            ),
    );
  }

  /// 剧集区（sliver）：加载骨架 / 错误占位 / 空占位 / 分段剧集列表（错峰进场）。
  Widget _buildEpisodeList() {
    final Object? error = _error;
    if (_loading && _episodes.isEmpty) {
      return SliverToBoxAdapter(
        child: OnlineWorkItemsPlaceholder(
          loading: true,
          emptyText: t.video_online_episodes_empty,
        ),
      );
    }
    if (error != null && _episodes.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: FushiPlaceholderMessage(
            key: const ValueKey<String>('anime_source_error'),
            icon: FushiIcons.error,
            tone: FushiPlaceholderTone.error,
            message: t.error_load_failed,
            detail: '$error',
            action: FushiFilledButton.tonalIcon(
              onPressed: () => unawaited(_load()),
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(t.retry),
            ),
          ),
        ),
      );
    }
    if (_episodes.isEmpty) {
      return SliverToBoxAdapter(
        child: OnlineWorkItemsPlaceholder(
          loading: false,
          emptyText: t.video_online_episodes_empty,
        ),
      );
    }
    return FushiEntranceScope(
      replayKey: _client,
      child: SliverList.builder(
        itemCount: _episodes.length,
        itemBuilder: (BuildContext context, int index) =>
            FushiStaggeredEntrance(
              index: index,
              child: _buildEpisodeRow(index, _episodes.length),
            ),
      ),
    );
  }

  String _episodeTitle(MihonEpisode episode) =>
      episode.name.isNotEmpty ? episode.name : episode.number.toString();

  /// 行首序号胶囊：扩展给的集号（整数不带小数点），没有就按列表位置。
  String _episodeNumber(MihonEpisode episode, int index) {
    final double number = episode.number;
    if (number <= 0) return '${index + 1}';
    return number == number.truncateToDouble()
        ? number.toInt().toString()
        : number.toString();
  }

  Widget _buildEpisodeRow(int index, int count) {
    final MihonEpisode episode = _episodes[index];
    final String? uploaded = episode.uploadedAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            episode.uploadedAt,
          ).toLocal().toString().split(' ').first
        : null;
    final String? scanlator = episode.scanlator?.trim();
    final List<RemoteVideoInfo>? members = _client?.remoteVideos;
    final String? id = members == null || index >= members.length
        ? null
        : members[index].id;
    final bool downloaded = id != null && _downloadedIds.contains(id);
    final Set<String>? selection = _selection;
    // 下载任务快照按行订阅（Consumer），一集的进度变化只重建这一行。
    return Consumer(
      builder: (BuildContext context, WidgetRef ref, Widget? _) {
        final InterconnectDownloadBadgeState? task =
            id == null || downloaded || _appModelOrNull == null
            ? null
            : ref.watch(
                interconnectDownloadManagerProvider.select(
                  (m) => m.badgeStateFor(id),
                ),
              );
        final MediaDetailDownloadState downloadState = downloaded
            ? MediaDetailDownloadState.downloaded
            : switch (task?.status) {
                InterconnectDownloadStatus.running =>
                  MediaDetailDownloadState.downloading,
                InterconnectDownloadStatus.paused =>
                  MediaDetailDownloadState.queued,
                InterconnectDownloadStatus.failed =>
                  MediaDetailDownloadState.failed,
                _ => MediaDetailDownloadState.none,
              };
        final bool running =
            downloadState == MediaDetailDownloadState.downloading;
        return OnlineWorkItemTile(
          key: ValueKey<String>('anime_episode_${episode.url}'),
          index: index,
          count: count,
          number: _episodeNumber(episode, index),
          title: _episodeTitle(episode),
          meta: <String>[
            ?uploaded,
            if (scanlator != null && scanlator.isNotEmpty) scanlator,
            if (downloaded) t.video_online_downloaded,
          ],
          current: index == _resumeIndex,
          downloadState: downloadState,
          downloadProgress: running && task != null && task.percent >= 0
              ? task.percent / 100
              : null,
          selected: selection == null || id == null
              ? null
              : selection.contains(id),
          // 行尾下载钮：已下载 / 下载中由行内状态图标表示；多选时让位给选择。
          trailing: id == null || downloaded || running || selection != null
              ? null
              : FushiIconButtonControl(
                  key: ValueKey<String>('anime_download_$id'),
                  tooltip: t.video_online_download_episode,
                  onPressed: () => unawaited(_download(<String>[id])),
                  icon: const FushiIcon(FushiIcons.download),
                ),
          onTap: selection != null
              ? (id == null ? null : () => _toggleSelected(id))
              : () => unawaited(_play(index)),
          onLongPress: id == null || selection != null
              ? null
              : () => _enterSelection(id),
        );
      },
    );
  }
}

/// Mihon `SAnime.status` → 显示文案（0 = 未知不显示）。取值与扩展 ABI 一致：
/// 1 连载中、2 已完结、3 已授权、4 出版完结、5 已取消、6 休刊。
String? _animeStatusLabel(int status) => switch (status) {
  1 => t.novel_status_ongoing,
  2 => t.novel_status_completed,
  3 => t.novel_status_licensed,
  4 => t.novel_status_publishing_finished,
  5 => t.novel_status_cancelled,
  6 => t.novel_status_on_hiatus,
  _ => null,
};

/// 状态 chip 的语气：连载中 secondary、已完结 tertiary，其余中性。
MediaDetailChipTone _animeStatusTone(int status) => switch (status) {
  1 => MediaDetailChipTone.secondary,
  2 || 4 => MediaDetailChipTone.tertiary,
  _ => MediaDetailChipTone.neutral,
};
