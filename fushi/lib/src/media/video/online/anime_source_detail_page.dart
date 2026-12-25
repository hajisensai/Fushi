import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cloudflare_action.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/video/anime_source_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_url.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart'
    show onlineSourceLanguageLabel;
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/media/video/online/anime_source_library.dart';
import 'package:fushi/src/media/video/video_library_overview.dart'
    show formatVideoPosition;
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/media/video/online/anime_source_video_client.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/src/media/manga/mihon/mihon_web_login.dart';

/// 视频源扩展的作品页：详情 + 剧集列表 → 内置播放器（起播默认选线路）。
///
/// 版式是三域共用的 [BookDetailLayout] + `work_detail_sections.dart`。点集**直接进播放器**——取流、默认选线路（扩展标的
/// `preferred` / 排序第一条）都在播放页的「正在连接视频流」阶段做，多条候选
/// （画质 / hoster）不在这里弹选择器拦一道，用户进去后在播放器画质菜单里换线路
/// （[AnimeSourceVideoClient] 的 `RemoteVideoStreamVariants` 能力）。播放页拿到整部
/// 作品的集列表当 `remoteCollectionMembers`，看完自动连播下一集。
///
/// 主操作「继续观看」落到最近看过的那一集：播放页在合集模式下按「成员 id, 0」
/// 记断点（`video_progress (成员 id, 0)`），本页按同一把键取最近留下断点的一集。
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

  /// 各集的观看进度（按集 id）：行尾「看过 / 剩余 N 分钟」。
  Map<String, VideoProgress> _progress = const <String, VideoProgress>{};

  /// 列表方向；播放与连播始终按 [_episodes] 的正序，这里只管显示。
  bool _newestFirst = false;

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
    unawaited(_reloadResumeIndex());
    unawaited(_reloadLibraryState());
  }

  AnimeSourceLibrary? _libraryOrNull() {
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null) return null;
    return AnimeSourceLibrary(
      database: appModel.database,
      repository: widget.repositoryOverride,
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

  /// 按最近播放时刻（`video_progress.played_at`）找最近看过的一集。键与播放页合集模式的落盘同式：
  /// `(成员 id, 0)`（见 `_VideoFushiPageState._remoteEpisodeIdentity`）。
  Future<void> _reloadResumeIndex() async {
    final AnimeSourceVideoClient? client = _client;
    final AppModel? appModel = _appModelOrNull;
    if (client == null || appModel == null || !mounted) return;
    final List<RemoteVideoInfo> members = client.remoteVideos;
    final Map<VideoProgressKey, VideoProgress> progress =
        await VideoProgressStore.of(
          appModel.database,
        ).readMany(<String>[for (final RemoteVideoInfo m in members) m.id]);
    final Map<String, VideoProgress> byId = <String, VideoProgress>{};
    int best = -1;
    int bestAt = 0;
    for (int index = 0; index < members.length; index++) {
      final VideoProgress? p = progress[VideoProgressKey(members[index].id)];
      if (p != null) byId[members[index].id] = p;
      final int atMs = p?.playedAt ?? 0;
      if (atMs > bestAt) {
        bestAt = atMs;
        best = index;
      }
    }
    if (!mounted || !identical(_client, client)) return;
    setState(() {
      _resumeIndex = best;
      _progress = byId;
    });
  }

  /// 扩展字幕轨的默认语言：与自动下字幕同一条链（字幕工作台的默认语言 > 默认内容
  /// 语言），都没设就不表态、保持扩展给的轨序。client 起播时才调用（见
  /// [AnimeSourceVideoClient.preferredSubtitleLanguage]）。
  String? _preferredSubtitleLanguage() {
    // 播放页叠在本页之上，本页正常一直挂着；万一已卸载，`ref` 不可用，不表态。
    if (!mounted) return null;
    final AppModel appModel = ref.read(appProvider);
    return resolveSubtitleDownloadLanguage(
      explicitSubtitlePreference: appModel.prefsRepo.jimakuDefaultLanguage,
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
      unawaited(_reloadResumeIndex());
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
    // 播放页退出时已把断点落进进度表：回来立刻刷新「继续观看」落点。
    unawaited(_reloadResumeIndex());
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
    return PopScope(
      // 多选模式下返回键先退出多选，不直接离开作品页。
      canPop: selection == null,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) _exitSelection();
      },
      // 扩展源封面是带鉴权头的字节流，取到手后由 [MihonSourceImage] 报上来取色。
      child: WorkCoverImageBuilder(
        builder: (BuildContext context, ImageProvider? cover) =>
            WorkDetailScaffold(
              title: _anime.title,
              subtitle: widget.sourceContext.source.name,
              coverImage: cover,
              bottomNavigationBar: selection == null
                  ? null
                  : _buildBatchActionBar(selection),
              child: FushiEntranceScope(
                child: Builder(
                  builder: (BuildContext context) => _buildBody(context, cover),
                ),
              ),
            ),
      ),
    );
  }

  bool get _started => _resumeIndex >= 0 && _resumeIndex < _episodes.length;

  Widget _buildBody(BuildContext context, ImageProvider? cover) {
    final bool selecting = _selection != null;
    final int resume = _started ? _resumeIndex : 0;
    final bool canPlay = !_loading && _episodes.isNotEmpty;
    final String? resumeNumber = _started
        ? _episodeNumber(_episodes[resume], resume)
        : null;
    final String resumeLabel = _episodes.isEmpty
        ? t.play
        : workResumeLabel(
            WorkItemKind.video,
            started: _started,
            itemLabel: _episodeTitle(_episodes[resume]),
            at: resumeNumber,
          );
    final String author = _anime.author?.trim() ?? '';
    final String artist = _anime.artist?.trim() ?? '';
    final String? status = extensionWorkStatusLabel(_anime.status);
    final String language = widget.sourceContext.source.language.trim();
    return BookDetailLayout(
      title: _anime.title,
      meta: <BookDetailMeta>[
        if (author.isNotEmpty) BookDetailMeta(author),
        if (artist.isNotEmpty && artist != author) BookDetailMeta(artist),
        if (status != null) BookDetailMeta(status),
        for (final String genre in splitOnlineWorkGenres(_anime.genre).take(6))
          BookDetailMeta(genre),
        if (_canRemoveFromLibrary)
          BookDetailMeta(
            t.video_discovery_in_library,
            key: const ValueKey<String>('anime_source_in_library_chip'),
            icon: FushiIcons.video,
          ),
        // Aniyomi 扩展从第三方站点取流（10-09「外部来源」提示）。
        for (final MediaDetailChip chip in extensionSourceDetailChips())
          BookDetailMeta(chip.label, icon: chip.icon, key: chip.key),
      ],
      coverMaterial: ShelfCoverMaterial.glossyPoster,
      coverImage: cover,
      cover: MihonSourceImage(
        runtime: widget.manager.runtime,
        cache: widget.manager.coverCache,
        context: widget.sourceContext,
        url: _anime.coverUrl,
      ),
      primaryAction: MediaDetailPrimaryButton(
        buttonKey: const ValueKey<String>('anime_source_play'),
        icon: FushiIcons.play,
        label: resumeLabel,
        onPressed: canPlay ? () => unawaited(_play(resume)) : null,
      ),
      actionsKey: const ValueKey<String>('online_work_actions'),
      actions: _buildActions(canPlay: canPlay),
      synopsisKey: const ValueKey<String>('online_work_description'),
      synopsis: _anime.description,
      notices: _buildNotices(),
      sections: <Widget>[
        SliverToBoxAdapter(
          child: FushiStaggeredEntrance(
            index: 3,
            child: WorkItemsHeader(
              title: t.video_online_episodes_title,
              summary: _episodes.isEmpty
                  ? null
                  : WorkItemKind.video.summary(
                      _episodes.length,
                      at: resumeNumber,
                    ),
              newestFirst: _newestFirst,
              sortKey: const ValueKey<String>('anime_source_sort'),
              onSortToggled: _episodes.length < 2
                  ? null
                  : () => setState(() => _newestFirst = !_newestFirst),
              jumpToCurrentKey: const ValueKey<String>(
                'anime_source_jump_current',
              ),
              onJumpToCurrent: _started
                  ? () => _episodeRows.currentState?.jumpTo(_rowOf(resume))
                  : null,
            ),
          ),
        ),
        _buildEpisodeList(),
      ],
      aside: <Widget>[
        WorkDetailFacts(
          key: const ValueKey<String>('anime_source_facts'),
          facts: <(String, String)>[
            (t.book_detail_field_source, widget.sourceContext.source.name),
            if (author.isNotEmpty) (t.book_edit_author, author),
            if (status != null) (t.browse_rail_status, status),
            if (_episodes.isNotEmpty)
              (
                t.online_work_field_episodes,
                WorkItemKind.video.countLabel(_episodes.length),
              ),
            if (language.isNotEmpty)
              (
                t.mihon_extension_language_filter,
                onlineSourceLanguageLabel(language),
              ),
          ],
        ),
        ?_buildDownloads(),
      ],
      // 与主按钮同一集；没有分集 / 多选时不出。
      fab: !canPlay || selecting
          ? null
          : MediaDetailResumeFab(
              buttonKey: const ValueKey<String>('anime_source_resume_fab'),
              watching: true,
              started: _started,
              labelOverride: resumeLabel,
              onPressed: () => unawaited(_play(resume)),
            ),
    );
  }

  List<MediaDetailMenuItem> _buildActions({required bool canPlay}) {
    final bool selecting = _selection != null;
    return <MediaDetailMenuItem>[
      // 「加入」与「移出」各按各的判据，可以同时出现：下载过其中几集后其余集仍能
      // 加入、已入库的作品刷新出新集仍能补；「移出」只删在线行。
      if (_canAddToLibrary)
        MediaDetailMenuItem(
          key: const ValueKey<String>('anime_source_library_add'),
          icon: FushiIcons.libraryAdd,
          label: t.video_online_library_add,
          busy: _libraryBusy,
          enabled: canPlay,
          onSelected: () => unawaited(_addToLibrary()),
        ),
      if (_canRemoveFromLibrary)
        MediaDetailMenuItem(
          key: const ValueKey<String>('anime_source_library_remove'),
          icon: FushiIcons.remove,
          label: t.video_online_library_remove,
          busy: _libraryBusy,
          onSelected: () => unawaited(_removeFromLibrary()),
        ),
      MediaDetailMenuItem(
        key: const ValueKey<String>('anime_source_download_all'),
        icon: FushiIcons.download,
        label: t.video_online_download_all,
        enabled: canPlay,
        onSelected: () => unawaited(_downloadAll()),
      ),
      MediaDetailMenuItem(
        key: const ValueKey<String>('anime_source_open_website'),
        icon: FushiIcons.openInNew,
        label: t.mihon_source_website_open,
        onSelected: () => unawaited(_openWebsite()),
      ),
      if (_episodes.isNotEmpty && _client != null)
        MediaDetailMenuItem(
          key: const ValueKey<String>('anime_source_select'),
          icon: selecting ? FushiIcons.close : FushiIcons.checklist,
          label: selecting ? t.dialog_cancel : t.batch_select,
          onSelected: selecting ? _exitSelection : () => _enterSelection(),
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
    ];
  }

  List<Widget> _buildNotices() {
    final Object? error = _error;
    if (error == null) return const <Widget>[];
    final List<Widget> remedies = <Widget>[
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
    ];
    return <Widget>[
      // 已有剧集时刷新失败：剧集照常可播，只挂一条提示（没有剧集时错误占据剧集区，
      // 见 [_buildEpisodeList]）。
      if (_episodes.isNotEmpty)
        FushiInlineNotice(
          severity: FushiNoticeSeverity.error,
          message: '$error',
        ),
      if (remedies.isNotEmpty)
        Wrap(spacing: 8, runSpacing: 8, children: remedies),
    ];
  }

  /// 右栏「正在下载」：本作品在下 / 暂停中的集。页面只订阅「有哪几集在下」，进度由
  /// 每条自己订阅，字节级回报不整页重建（BUG-2944）。
  Widget? _buildDownloads() {
    final List<String> ids = _episodeIds;
    if (_appModelOrNull == null || ids.isEmpty) return null;
    final String active = ref.watch(
      interconnectDownloadManagerProvider.select(
        (InterconnectDownloadManager m) => <int>[
          for (int i = 0; i < ids.length; i++)
            if (m.taskFor(ids[i])?.status
                case InterconnectDownloadStatus.running ||
                    InterconnectDownloadStatus.paused)
              i,
        ].join(','),
      ),
    );
    if (active.isEmpty) return null;
    final List<int> indexes = <int>[
      for (final String i in active.split(',')) int.parse(i),
    ];
    final int hidden = indexes.length - _kShownDownloads;
    return Column(
      key: const ValueKey<String>('anime_source_downloads'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        BookDetailSectionTitle(
          t.online_work_downloads_heading,
          top: 0,
          trailing: hidden > 0 ? '${indexes.length}' : null,
        ),
        for (final int i in indexes.take(_kShownDownloads))
          _AnimeDownloadTile(
            key: ValueKey<String>('anime_source_download_tile_${ids[i]}'),
            id: ids[i],
            title: t.online_work_episode(n: _episodeNumber(_episodes[i], i)),
          ),
      ],
    );
  }

  final GlobalKey<WorkItemListState> _episodeRows =
      GlobalKey<WorkItemListState>(debugLabel: 'anime_source_episodes');

  /// 第 [index] 集在列表里的第几行。
  int _rowOf(int index) => _newestFirst ? _episodes.length - 1 - index : index;

  /// 剧集区（sliver）：加载骨架 / 错误占位 / 空占位 / 剧集列表（错峰进场）。
  Widget _buildEpisodeList() {
    final Object? error = _error;
    if (_episodes.isNotEmpty) {
      return FushiEntranceScope(
        replayKey: (_client, _newestFirst),
        child: WorkItemList(
          key: _episodeRows,
          kind: WorkItemKind.video,
          itemCount: _episodes.length,
          currentIndex: _started ? _rowOf(_resumeIndex) : -1,
          expanded: _selection != null,
          itemKey: (int row) => 'anime_episode_${_episodes[_rowOf(row)].url}',
          itemBuilder: (BuildContext context, int row) =>
              _buildEpisodeRow(_rowOf(row)),
        ),
      );
    }
    return SliverToBoxAdapter(
      child: error != null && !_loading
          ? Padding(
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
            )
          : WorkItemsPlaceholder(
              loading: _loading,
              emptyText: t.video_online_episodes_empty,
            ),
    );
  }

  String _episodeTitle(MihonEpisode episode) =>
      episode.name.isNotEmpty ? episode.name : episode.number.toString();

  /// 序号：扩展给的集号（整数不带小数点），没有就按列表位置。
  String _episodeNumber(MihonEpisode episode, int index) =>
      episode.number <= 0 ? '${index + 1}' : workItemNumber(episode.number)!;

  /// 「看过」/「剩余 N 分钟」（片长未知写「看到 M:SS」）；没看过为 null。
  String? _watchStatus(String? id) {
    final VideoProgress? progress = _progress[id];
    if (progress == null) return null;
    if (progress.isCompleted) return WorkItemKind.video.doneLabel;
    final int left = (progress.durationMs ?? 0) - progress.positionMs;
    if (progress.positionMs <= 0) return null;
    return left > 0
        ? t.video_home_remaining_minutes(minutes: (left / 60000).ceil())
        : t.collection_episode_watched_at(
            position: formatVideoPosition(progress.positionMs),
          );
  }

  Widget _buildEpisodeRow(int index) {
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
                  MediaDetailDownloadState.paused,
                InterconnectDownloadStatus.failed =>
                  MediaDetailDownloadState.failed,
                _ => MediaDetailDownloadState.none,
              };
        return WorkItemRow(
          number: _episodeNumber(episode, index),
          title: _episodeTitle(episode),
          status: _watchStatus(id) ?? uploaded,
          details: <String>[
            if (scanlator != null && scanlator.isNotEmpty) scanlator,
          ],
          current: index == _resumeIndex,
          completed: _progress[id]?.isCompleted ?? false,
          downloadState: downloadState,
          downloadProgress: task != null && task.percent >= 0
              ? task.percent / 100
              : null,
          selected: selection == null || id == null
              ? null
              : selection.contains(id),
          download: id == null
              ? null
              : WorkItemDownload(
                  key: ValueKey<String>('anime_download_$id'),
                  tooltip: t.video_online_download_episode,
                  onPressed: () => unawaited(_download(<String>[id])),
                ),
          onTap: selection != null
              ? (id == null ? null : () => _toggleSelected(id))
              : () => unawaited(_play(index)),
          onLongPress: id == null || selection != null
              ? null
              : () => _enterSelection(id),
          onSecondaryTap: id == null || selection != null
              ? null
              : () => _enterSelection(id),
        );
      },
    );
  }
}

/// 「正在下载」最多列几条，再多标题右侧写总数。
const int _kShownDownloads = 5;

/// 「正在下载」的一条：自己订阅进度，只重建自己。
class _AnimeDownloadTile extends ConsumerWidget {
  const _AnimeDownloadTile({required this.id, required this.title, super.key});

  final String id;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ({bool paused, double? progress, int? received, int? total})? task =
        ref.watch(
          interconnectDownloadManagerProvider.select((
            InterconnectDownloadManager m,
          ) {
            final InterconnectDownloadTask? task = m.taskFor(id);
            return task == null
                ? null
                : (
                    paused: task.status == InterconnectDownloadStatus.paused,
                    progress: task.progress,
                    received: task.receivedBytes,
                    total: task.totalBytes,
                  );
          }),
        );
    if (task == null) return const SizedBox.shrink();
    final double? progress = task.progress;
    final int? total = task.total;
    return WorkDownloadProgressTile(
      title: title,
      detail: <String>[
        if (task.paused) t.media_detail_status_download_paused,
        if (progress != null) '${(progress * 100).floor()}%',
        if (total != null && total > 0)
          '${FushiByteFormat.bytes(task.received)} / '
              '${FushiByteFormat.bytes(total)}'
        else if ((task.received ?? 0) > 0)
          FushiByteFormat.bytes(task.received),
      ].join(' · '),
      progress: progress,
      indeterminate: !task.paused,
    );
  }
}
