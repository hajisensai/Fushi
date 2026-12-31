part of '../video_fushi_page.dart';

/// 网页档（站点视频，[VideoPlayerController.isWebBackend]）能服务的控制条按钮：逐帧 /
/// 片段导出 / 弹幕都要 libmpv 或本地媒体文件，一律不画；截图与识别画面文字只在站点画面能
/// 截帧时画（[canCaptureFrame]：页面 canvas 截得到的非 DRM 站，或「制卡优先」档——那一档的
/// 帧连加密站也截得到）；音轨只在站点上报了音轨时画
/// （[hasSiteAudioTracks]，目前只有 Netflix）；章节按钮交给通用门控（站点给了片头片尾标记才
/// 有章节）。纯函数，控制条门控 `_shouldRenderControlItem` 与测试同源调用。
@visibleForTesting
bool videoWebBackendSupportsControlItem(
  VideoControlItem item, {
  bool hasSiteAudioTracks = false,
  bool canCaptureFrame = false,
}) {
  switch (item) {
    case VideoControlItem.frameBackward:
    case VideoControlItem.frameForward:
    case VideoControlItem.clipExport:
    case VideoControlItem.danmaku:
      return false;
    case VideoControlItem.audioTrack:
      return hasSiteAudioTracks;
    // 截图 / 识别画面文字：站点画面截得到帧才画。
    case VideoControlItem.screenshot:
    case VideoControlItem.ocrFrame:
      return canCaptureFrame;
    default:
      return true;
  }
}

/// 网页档（站点视频）里键盘 / 手柄 / 自定义按钮触发的视频动作，哪些站点后端服务不了而诚实
/// no-op：着色器对比、逐帧、小窗都要 libmpv 或本地媒体。截图（页面截帧，截不到时
/// `_saveScreenshot` 给 OSD 说明）与上 / 下一章（站点章节 [VideoPlayerController.setWebChapters]）
/// 站点能服务，不在此列——它们曾被一刀切成 no-op，按键「没反应」（BUG-5417）。纯函数，
/// `_buildVideoShortcutActions` 与测试同源调用。
@visibleForTesting
bool videoWebBackendSupportsShortcutAction(ShortcutAction action) {
  switch (action) {
    case ShortcutAction.videoMediaInfo:
    case ShortcutAction.videoToggleShaderCompare:
    case ShortcutAction.videoPreviousFrame:
    case ShortcutAction.videoNextFrame:
    case ShortcutAction.videoToggleMiniWindow:
      return false;
    default:
      return true;
  }
}

/// 待采整轨的确定失败判据（纯函数，见 `_webPendingLiveCueCount`）：站点当前轨已是所请求的那条，
/// 且 live 轨（DOM 采样）在请求之后长出了新 cue。
@visibleForTesting
bool webVideoPendingTrackCaptureFailed({
  required String requestedSiteTrackId,
  required String siteTrackCurrent,
  required int liveCueCountAtRequest,
  required int liveCueCountNow,
}) =>
    requestedSiteTrackId.isNotEmpty &&
    requestedSiteTrackId == siteTrackCurrent &&
    liveCueCountNow > liveCueCountAtRequest;

/// 播放器层这份站点快照该不该挂播放器控件（纯函数，[_VideoWebSource._webPlayerModeFor] 与测试
/// 同源调用）：页面里有视频、站点弹层没打断播放（「还在看吗？」/ 播放错误时要露出站点页面让
/// 用户点）、地址是观看页。播放器层只当播放器，没有「回到网页」这一档
/// （`docs/specs/2026-11-01-one-browser.md`）。
@visibleForTesting
bool webVideoShowsPlayer({
  required bool hasVideo,
  required bool blocked,
  required String href,
}) => hasVideo && !blocked && webVideoIsWatchPage(href);

/// 播放器层该不该因为地址关掉、回到浏览器（纯函数，[_VideoWebSource._onWebNav] 与测试同源
/// 调用）：主框架离开了观看页（Netflix 片尾跳回浏览页、未登录被带去登录页、YouTube 跳出
/// watch）。空地址（还没导航）不算。
@visibleForTesting
bool webVideoLeavesPlayer(String url) =>
    url.isNotEmpty && !webVideoIsWatchPage(url);

/// 网页档设置面板的分组：mpv / 弹幕都作用在 libmpv 或本地文件上，去掉。「画质增强」页签
/// 保留（整页消失会被当成「画质增强按钮没了」，拍板 kp-No6loQi），面板在网页档把这一页画成
/// 档位二选一 + 本档超分（[VideoQuickSettingsSheet.webPlaybackMode]，拍板 cbKi3PN0G7-r2）。
@visibleForTesting
List<settings_dest.VideoGroup> videoWebBackendSettingsGroups(
  List<settings_dest.VideoGroup> groups,
) => <settings_dest.VideoGroup>[
  for (final settings_dest.VideoGroup g in groups)
    if (g != settings_dest.VideoGroup.mpv &&
        g != settings_dest.VideoGroup.danmaku)
      g,
];

/// 网页站点后端的页面侧：Netflix / YouTube 页这类流媒体书在原生播放器页里播放，两档同一套
/// 外观——「画质优先」的站点画面由垫在 Flutter 下面的 WebView2 子窗口（硬件 PlayReady，Netflix
/// 4K）自己画、从透明像素处透出来；「制卡优先」是画在 Flutter 树里的可捕获离屏纹理（软件 DRM
/// ≤1080p，可超分 / 截图）。控制条、字幕叠层、查词、收藏、快捷键全是本页原有的那套，播放动作
/// 经 [WebVideoPlatformPlayer] 变成页面 JS。
///
/// 网页档会话在 [WebVideoPlaybackBackend] 上，其余字段留在主壳——extension 不能带字段。
/// 网页档字幕面板里一条已有 cue 的轨（站点整轨 / live 轨 / 本机导入或下载的 / 这一集生成的）。
typedef VideoWebSubtitleTrackRow = ({String key, String label});

/// 网页档字幕面板里一条还没采到整轨的站点轨（点选去取）。
typedef VideoWebSiteSubtitleRow = ({
  String id,
  String label,
  String status,
  bool selected,
});

/// 网页档设置面板「字幕」分类顶部的轨列表（反馈 WNUWVgsr6Q：网页档曾只列站点轨，「导入字幕
/// 文件」和「副字幕」区都没有）：字幕工作台 + 导入字幕文件 + 关闭 + 每条轨，再加「副字幕」可展开
/// 区（关闭 + 导入字幕文件 + 已采到的轨 + 可按需加载的站点轨）。纯展示，数据与回调由宿主页
/// [_VideoWebSource._buildWebSubtitleTrackRows] 给；widget 测试直接构建它。
@visibleForTesting
class VideoWebSubtitleTrackRows extends StatelessWidget {
  const VideoWebSubtitleTrackRows({
    super.key,
    required this.tracks,
    required this.siteTracks,
    required this.secondarySiteTracks,
    required this.activeKey,
    required this.secondaryKey,
    required this.importEnabled,
    required this.onImport,
    required this.onSelect,
    required this.onSelectSite,
    required this.onSelectSecondary,
    required this.onSelectSecondarySite,
    this.onOpenStudio,
    this.primaryExpanded = false,
    this.secondaryExpanded = false,
    this.bilingualSplit,
    this.secondaryIsSplitLine = false,
    required this.onPrimaryExpansionChanged,
    required this.onSecondaryExpansionChanged,
  });

  /// 主 / 副字幕折叠行上次是展开还是收起；没有主字幕时主字幕行总是展开。
  final bool primaryExpanded;
  final bool secondaryExpanded;
  final ValueChanged<bool> onPrimaryExpansionChanged;
  final ValueChanged<bool> onSecondaryExpansionChanged;

  /// 「双语字幕拆成主副」行；null = 当前主字幕不是双语。
  final Widget? bilingualSplit;

  /// 副字幕此刻是双语主字幕拆出来的另一行。
  final bool secondaryIsSplitLine;

  /// 当前视频已有 cue 的轨（主 / 副字幕区同一份）。
  final List<VideoWebSubtitleTrackRow> tracks;

  /// 主字幕区里还没采到的站点轨。
  final List<VideoWebSiteSubtitleRow> siteTracks;

  /// 副字幕区里可按需取来的站点轨（只有按需加载的轨：站点播放器轨要切站点自己的播放器，
  /// 会连主字幕一起换掉，不能单作副字幕）。
  final List<VideoWebSiteSubtitleRow> secondarySiteTracks;

  /// 当前主字幕轨；null = 主字幕关。
  final String? activeKey;

  /// 当前副字幕轨；null = 副字幕关。
  final String? secondaryKey;

  /// 导入入口可不可点（字幕正在加载时灰掉）。
  final bool importEnabled;

  /// 「导入字幕文件」：参数 = 是否导入成副字幕。
  final ValueChanged<bool> onImport;

  /// 选主字幕轨；null = 关。
  final ValueChanged<String?> onSelect;

  /// 取一条还没采到的站点轨作主字幕（参数 = 站点轨 id）。
  final ValueChanged<String> onSelectSite;

  /// 选副字幕轨；null = 关。
  final ValueChanged<String?> onSelectSecondary;

  /// 取一条按需加载的站点轨作副字幕（参数 = 站点轨 id）。
  final ValueChanged<String> onSelectSecondarySite;

  /// 字幕工作台入口；null = 不显示（这一集用不了工作台）。
  final VoidCallback? onOpenStudio;

  /// 折叠行的副行：正在用的轨名，关着写「关闭字幕」；选中的轨已不在列表里 → null。
  String? _sectionLabel(String? key, List<VideoWebSiteSubtitleRow> site) {
    if (key != null) {
      for (final VideoWebSubtitleTrackRow track in tracks) {
        if (track.key == key) return track.label;
      }
    }
    for (final VideoWebSiteSubtitleRow track in site) {
      if (track.selected) return track.label;
    }
    return key == null ? t.video_subtitle_off : null;
  }

  @override
  Widget build(BuildContext context) {
    final Color? selectedFg = videoPanelSelectedForeground(context);
    final VoidCallback? studio = onOpenStudio;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 字幕工作台：与本机 / 远端字幕菜单同一个入口（生成字幕是工作台里的一项工具，
        // 内嵌生成面板先从页面取媒体地址拉整集音频，见 [_webSubtitleStudioPanel]）。
        if (studio != null) ...<Widget>[
          FushiListTileControl(
            key: const ValueKey<String>('video-web-subtitle-studio'),
            leading: const FushiIcon(FushiIcons.transcribe),
            title: Text(t.video_subtitle_studio_title),
            subtitle: Text(t.video_subtitle_studio_entry_hint),
            onTap: studio,
          ),
          const FushiDividerControl(height: 1),
        ],
        FushiListTileControl(
          key: const ValueKey<String>('video-web-subtitle-import'),
          leading: const FushiIcon(FushiIcons.importFile),
          title: Text(t.video_subtitle_import_file),
          enabled: importEnabled,
          onTap: importEnabled ? () => onImport(false) : null,
        ),
        const FushiDividerControl(height: 1),
        // 主字幕与副字幕同一种折叠行，与本机 / 远端字幕面板一致。
        VideoSubtitleTrackSection(
          key: const ValueKey<String>('video-web-primary-subtitles'),
          icon: const FushiIcon(FushiIcons.subtitles),
          title: t.video_primary_subtitle_sources,
          current: _sectionLabel(activeKey, siteTracks),
          initiallyExpanded: activeKey == null || primaryExpanded,
          onExpansionChanged: onPrimaryExpansionChanged,
          children: <Widget>[
            FushiListTileControl(
              key: const ValueKey<String>('video-web-subtitle-off'),
              leading: const FushiIcon(FushiIcons.subtitlesOff),
              title: Text(t.video_subtitle_off),
              selected: activeKey == null,
              selectedColor: selectedFg,
              onTap: () => onSelect(null),
            ),
            if (tracks.isEmpty && siteTracks.isEmpty)
              FushiListTileControl(
                dense: true,
                leading: const FushiIcon(FushiIcons.subtitles),
                title: Text(t.web_video_no_tracks),
                enabled: false,
              ),
            for (final VideoWebSubtitleTrackRow track in tracks)
              FushiListTileControl(
                key: ValueKey<String>('video-web-subtitle-${track.key}'),
                leading: const FushiIcon(FushiIcons.subtitles),
                title: Text(track.label),
                selected: track.key == activeKey,
                selectedColor: selectedFg,
                onTap: () => onSelect(track.key),
              ),
            for (final VideoWebSiteSubtitleRow track in siteTracks)
              FushiListTileControl(
                key: ValueKey<String>('video-web-site-subtitle-${track.id}'),
                leading: const FushiIcon(FushiIcons.subtitles),
                title: Text(track.label),
                subtitle: Text(track.status),
                selected: track.selected,
                selectedColor: selectedFg,
                onTap: () => onSelectSite(track.id),
              ),
          ],
        ),
        // 副字幕（对照层，同样可逐字符查词）：与本机 / 远端字幕面板同款内联可展开区。
        const FushiDividerControl(height: 1),
        ?bilingualSplit,
        VideoSubtitleTrackSection(
          key: const ValueKey<String>('video-web-secondary-subtitles'),
          icon: const FushiIcon(FushiIcons.subtitles),
          title: t.video_secondary_subtitle_sources,
          current: secondaryIsSplitLine
              ? t.video_subtitle_split_other_line
              : _sectionLabel(secondaryKey, secondarySiteTracks),
          initiallyExpanded: secondaryExpanded,
          onExpansionChanged: onSecondaryExpansionChanged,
          children: <Widget>[
            FushiListTileControl(
              key: const ValueKey<String>('video-web-secondary-subtitle-off'),
              leading: const FushiIcon(FushiIcons.captionsOff),
              title: Text(t.video_subtitle_off),
              selected: secondaryKey == null && !secondaryIsSplitLine,
              selectedColor: selectedFg,
              onTap: () => onSelectSecondary(null),
            ),
            const FushiDividerControl(height: 1),
            FushiListTileControl(
              key: const ValueKey<String>(
                'video-web-secondary-subtitle-import',
              ),
              leading: const FushiIcon(FushiIcons.importFile),
              title: Text(t.video_subtitle_import_file),
              enabled: importEnabled,
              onTap: importEnabled ? () => onImport(true) : null,
            ),
            for (final VideoWebSubtitleTrackRow track in tracks)
              FushiListTileControl(
                key: ValueKey<String>(
                  'video-web-secondary-subtitle-${track.key}',
                ),
                leading: const FushiIcon(FushiIcons.subtitles),
                title: Text(track.label),
                selected: track.key == secondaryKey,
                selectedColor: selectedFg,
                onTap: () => onSelectSecondary(track.key),
              ),
            for (final VideoWebSiteSubtitleRow track in secondarySiteTracks)
              FushiListTileControl(
                key: ValueKey<String>(
                  'video-web-secondary-site-subtitle-${track.id}',
                ),
                leading: const FushiIcon(FushiIcons.subtitles),
                title: Text(track.label),
                subtitle: Text(track.status),
                selected: track.selected,
                selectedColor: selectedFg,
                onTap: () => onSelectSecondarySite(track.id),
              ),
          ],
        ),
      ],
    );
  }
}

/// 网页档（站点视频）的播放控制器（架构重构 H7 第二步，BUG-5839）：持有站点会话
/// [WebVideoSession] 与网页档的全部状态（档位、站点轨与选择、Netflix metadata、换集落书、
/// 窗口全屏、制卡队列……），是播放页 [_VideoPlaybackDriver] 的网页档实现。
///
/// 生命周期：[_VideoFushiPageState] 分流到网页档时建（[open]），挂在页面的
/// [_VideoFushiPageState._pendingDriver] 上（会话还没接上前页面退出也能收尾）；会话接上
/// 的同一刻与 [WebVideoPlaybackBackend] 一起换成页面的 [_VideoFushiPageState._driver]。
/// 页面不再按「是不是网页档」分支，按后端不同的呈现 / 路由都问 driver。
final class _WebVideoPlaybackController extends _VideoPlaybackDriver
    with _NoRemoteItemDriver {
  _WebVideoPlaybackController(super._state);

  /// 站点会话接上时（[open]）与 [_session] 同一刻建，随即装成页面 driver。
  @override
  late WebVideoPlaybackBackend backend;

  /// 接上的站点会话；会话准备好、与 [WebVideoPlaybackBackend] 一起装上页面之前为 null
  /// （那之前到来的会话回调一律不处理，与旧实现「后端还不是网页档」同义）。
  WebVideoSession? _session;

  /// 网页档的 media_kit 播放器后端（页面快照 → player.state）。
  WebVideoPlatformPlayer? _webPlatform;

  /// 本页持有一份底层合成（[acquireUnderlayComposition]），dispose 归还。
  bool _webUnderlayHeld = false;

  /// 持有底层合成期间让路由层页底（[FushiPageBackdrop]）整个让开的那条路由，dispose 恢复。
  Route<Object?>? _webTransparentRoute;

  /// 播放器档（[_webPlayerModeFor]）：否则露出站点页面（观看页还没有视频 / 站点弹层打断）
  /// ——WebView 收输入、整页原样，播放器控件不挂，只留顶部一条细返回条。
  bool _webPlayerMode = false;

  /// 网页档实际用的播放档位（[open] 定）：「画质优先」= 窗口宿主档 + 底层合成
  /// （WebView2 子窗口垫在 Flutter 下面，硬件 DRM）；「制卡优先」= 可捕获档（离屏纹理画在 Flutter
  /// 树里，软件 DRM ≤1080p，帧可截 → 超分 / 截图 / OCR）。两档同一套播放器外观与控件。
  WebVideoHosting _webHosting = WebVideoHosting.windowed;

  /// 这台机器能不能用「画质优先」（引擎支持底层合成）；不能时档位切换只剩「制卡优先」。
  bool _webQualityFirstAvailable = false;

  /// 实测探针（[_observeWebHosting]）：按本页实际档位下结论（[open] 建）。
  WebVideoHostingProbe? _webHostingProbe;

  /// 「制卡优先」档的超分档位（与 mpv 页同一套 Anime4K 文件，经 fork 的 libplacebo 通道跑在
  /// 页面帧上，偏好 [kWebVideoShaderTierPrefKey]）。
  VideoShaderTier _webShaderTier = VideoShaderTier.off;

  /// 「制卡优先」档：用户自己开播时检查过一次可捕获档会话有没有停在静音重放留下的 -100 dB。
  bool _webDuckResidueChecked = false;

  /// 正在因离开观看页 / 「在浏览器中打开」关掉本页（[_exitWebToBrowser] 只跑一次）。
  bool _webExitingToBrowser = false;

  /// 站点正在放广告（glue 在跳 / 快进）：播放器档盖黑屏，快照不进播放器状态。
  bool _webAdShowing = false;

  /// 网页档里播起的那一集落成的书（站点入口打开 / 站内换了集）；null = 仍是打开时那本。
  String? _webEpisodeBookUid;

  /// [_activeBookUid] 此刻代表的那一集的规范地址（[webVideoEpisodeUrl]）；站点入口还没播
  /// 起任何一集时为 null。正在落库的那一集记在 [_webBindingEpisodeUrl]。
  String? _webBoundEpisodeUrl;
  ({String? url, EpisodeStartIntent intent})? _requestedEpisode;
  String? _webBindingEpisodeUrl;

  /// 这一集的书名 / 封面已补全（或补全失败不再重试）的那一集；补全进行中不重入。
  String? _webEpisodeMetaDoneUrl;
  bool _webEpisodeMetaBusy = false;

  /// 站点当前视频身份、它名下的字幕轨与当前选择（与内置网页播放器同一份
  /// [WebVideoTrackSelection]）。
  final WebVideoTrackSelection _webTrackSel = WebVideoTrackSelection();

  /// 本机字幕档并成的轨（[_selectWebLocalSubtitleTrack]）key → 文件路径。
  final Map<String, String> _webLocalSubtitlePaths = <String, String>{};

  /// 这一集生成的字幕（完整管线产物，登记在这一集的书 `subtitleSource` 上，重进时读回）：
  /// 作为一条可选轨并进 [_webTrackSel.tracks]（key 见 [webVideoGeneratedTrackKey]），站点换了视频
  /// key 而仍是这一集时按新 key 重挂。
  ({String bookUid, String path, List<AudioCue> cues})? _webGeneratedSubtitle;

  /// 已读过生成字幕登记的那一集的书：每集只读一次（换集后重读）。
  String? _webGeneratedCheckedBookUid;

  /// 站点播放器自己的字幕轨清单（Netflix）与它当前开着的轨；用户 / 默认选轨请求的那条在采到
  /// 整轨前记在 [WebVideoTrackSelection.pendingKey]（`videoKey|lang`），采到即选中；每集只替用户
  /// 自动开一次。
  List<WebVideoSiteTrack> _webSiteTracks = const <WebVideoSiteTrack>[];
  String _webSiteTrackCurrent = '';
  String? _webSiteTrackAutoVideoKey;

  /// 待采整轨的确定失败判据（P2-1）：请求那一刻 live 轨已有的 cue 数。站点已切到所请求的轨、
  /// live 轨在那之后又长出新 cue（= 播放器已在显示这条轨的文字，文件早已下完），整轨却没截到
  /// → 截获失败，面板显示失败而不是永远「加载中」。bridge 的抓取失败回执同样落到这里。
  int _webPendingLiveCueCount = 0;
  final Set<String> _webFailedTrackKeys = <String>{};

  /// 用户亲手选过字幕轨 / 音轨（面板点选）：此后不再按语言偏好替用户改（P1-5）。站点会把用户的
  /// 选择带到下一集，所以整个页面会话有效。
  bool _webSubtitleUserChosen = false;
  bool _webAudioUserChosen = false;

  /// 待恢复的重放前状态（[VideoFushiPage.webReturnState]）；逐拍对齐，见 `_applyWebPendingRestore`。
  WebMineRestoreTracker? _webPendingRestore;

  /// 这一集待做的续播判定（打开 / 换集时按书的 `lastPositionMs` 建；见 `_applyWebResumeSeek`）。
  WebVideoResumeSeek? _webResumeSeek;
  String? _webAudioAutoVideoKey;

  /// 当前选中的是站点的图片字幕：Fushi 叠层画不了，站点自己的字幕层要显示出来。
  bool _webSiteImageTrackShown = false;

  /// 已经为哪一个打断 / 错误状态（`videoKey#blocker`）提示过：同一次打断只提示一次。
  String _webBlockerNotified = '';

  /// Netflix metadata（剧集 / 片头片尾标记）：按播放 id 缓存（同一部剧各集共用一份）；在途请求
  /// 记 id 防重。
  final Map<String, NetflixTitleMetadata> _webNetflixMeta =
      <String, NetflixTitleMetadata>{};
  final Set<String> _webNetflixMetaRequested = <String>{};

  /// 已向站点要过、还没回执的 Netflix metadata id（回执只认这里面的）。
  final Set<String> _webNetflixMetaInFlight = <String>{};

  /// 要失败过的 Netflix metadata id → 失败时页面上的 videoKey。同一个视频文档里不再要（页面
  /// 条件没变，再要还是失败）；换了视频文档（重新加载 / 换集）再要一次。旧实现失败一次本页
  /// 永久放弃，选集 / 封面就一直没有（BUG-3801）。
  final Map<String, String> _webNetflixMetaFailedAt = <String, String>{};

  /// 网页档的全屏 = 窗口全屏（不推全屏路由：WebView2 子窗口不会跟着进新路由）。
  bool _webWindowFullscreen = false;
  bool _webWindowFullscreenTransitioning = false;

  /// 网页档制卡只入队（硬件 DRM 画面截不到、没有本地媒体源），由内置档逐句重放落卡。
  late final WebMineQueueStore _webMineQueue = WebMineQueueStore(
    _state.appModel.database,
  );

  /// 网页档的空闲自动制卡：用户暂停后离开电脑，换到内置档静音重放队列，跑完换回本页
  /// （`web_mine_idle.dart`；仅 Windows）。
  WebMineIdleScheduler? _webMineIdle;

  /// 站点 WebView 的稳定身份：视频区 Stack 里有无 `<video>` 两种布局之间不重建它。
  final GlobalKey _webSurfaceKey = GlobalKey(debugLabel: 'video-web-surface');

  /// 网页站流媒体书的入口（[_state._initVideo] 分流到这里）。两档都在本页播、同一套播放器外观与控件，
  /// 差别只在渲染管线（拍板 cbKi3PN0G7-r2）：
  /// · 「画质优先」（[WebVideoHosting.windowed]）：窗口宿主档 + 底层合成，WebView2 子窗口垫在
  ///   Flutter 下面，硬件 DRM（Netflix 最高 4K），帧截不到——制卡排队、之后换可捕获档重放；
  /// · 「制卡优先」（[WebVideoHosting.builtin]）：可捕获档离屏纹理画在 Flutter 树里，软件 DRM
  ///   ≤1080p，帧可截——超分、截图、识别画面文字都能用。
  /// 档位 = [VideoFushiPage.webHosting] ?? 偏好与默认规则（[resolveWebVideoHostingFromPrefs]：
  /// 手动选择 > 按站点实测 > DRM 且能高于 1080p 的预判 > 制卡优先）。拿不到底层合成（引擎不支持 /
  /// 申请失败）时「画质优先」播不了，落到「制卡优先」。
  Future<void> open(VideoBookRow row) async {
    final bool underlay = await underlayCompositionSupported();
    if (!_state.context.mounted) return;
    final WebVideoHosting wanted =
        _state.widget.webHosting ??
        resolveWebVideoHostingFromPrefs(
          _state.appModel.prefsRepo.getPref,
          siteKey: webVideoSiteKey(
            Uri.parse(rootRegistry.localPathOrEmpty(row.videoPath)),
          ),
          underlaySupported: underlay,
          displayHeightPx: webVideoDisplayHeightPx(_state.context),
        );
    WebVideoHosting hosting = WebVideoHosting.builtin;
    // 「画质优先」此刻能不能用：引擎支持底层合成，且真去申请时没被拒（申请失败也落到制卡优先，
    // 顶栏 / 设置面板就不能再把它当成可切的一档）。
    bool qualityFirstAvailable = underlay;
    if (wanted == WebVideoHosting.windowed && underlay) {
      qualityFirstAvailable = await acquireUnderlayComposition();
    }
    if (wanted == WebVideoHosting.windowed && qualityFirstAvailable) {
      if (!_state.mounted) {
        // dispose 已在 await 期间跑过（那时还没持有），这份由这里归还。
        unawaited(releaseUnderlayComposition());
        return;
      }
      hosting = WebVideoHosting.windowed;
      _webUnderlayHeld = true;
      // 站点画面从透明像素处透出来：本页的路由层页底（底色 + 背景装饰）必须让开，
      // 否则网页被整个盖住、看着像「加载不出来」。
      // （initState 里同步调起本方法，路由只能在 await 之后取。）
      final Route<Object?>? route = _state.context.mounted
          ? ModalRoute.of(_state.context)
          : null;
      if (route != null) {
        _webTransparentRoute = route;
        setFushiPageRouteTransparent(route, true);
      }
    }
    if (!_state.mounted) return;
    _webHosting = hosting;
    _webQualityFirstAvailable = qualityFirstAvailable;
    _webHostingProbe = WebVideoHostingProbe(hosting: hosting);
    _webShaderTier = webVideoShaderTierFromPref(
      _state.appModel.prefsRepo.getPref(kWebVideoShaderTierPrefKey),
    );
    await _initWebSource(row);
  }

  /// 「制卡优先」档的 WebView（含进程死亡后重建的）建好：挂超分（着色器绑在这个 WebView 上，
  /// 新 WebView 建好时整套重挂，死前那份随旧 WebView 作废）。
  void _onWebCaptureSurfaceCreated() => unawaited(_applyWebShaderTier());

  /// 「制卡优先」档截画面（[WebVideoPlatformPlayer.surfaceCapture]）：截图 / 识别画面文字用。
  Future<Uint8List?> _captureWebSurface(
    WebVideoSession session,
    String format,
  ) => session.captureSurface(png: format == 'image/png');

  /// 网页档截不到帧时给用户的说明：「画质优先」档（站点自己画、加密站截不到）指明要切到
  /// 「制卡优先」；其余情况（画面还没出来）用调用方给的 [fallback]。
  String _webFrameCaptureUnavailableMessage(String fallback) =>
      _attached && _webHosting == WebVideoHosting.windowed
      ? t.web_video_mode_capture_needed
      : fallback;

  /// 把 [_webShaderTier] 挂到「制卡优先」档的 WebView 上（fork 的 libplacebo 通道，与制卡重放
  /// 宿主页同一套 [loadWebVideoShaderTexts] / [applyWebVideoShaders]）。返回 fork 是否按档位
  /// 生效（关 = 收下空链；其余档 = 收下且着色器文件读到了）；「画质优先」档不经捕获、着色器
  /// 无从生效，什么都不做、回 false。
  Future<bool> _applyWebShaderTier() async {
    final Object? viewId = _session?.platformViewId;
    if (_webHosting != WebVideoHosting.builtin || viewId == null) return false;
    final VideoShaderTier tier = _webShaderTier;
    try {
      final List<String> texts = await loadWebVideoShaderTexts(tier);
      final bool accepted = await applyWebVideoShaders(viewId, texts);
      // 诊断（进 error_log）：档位 / 文本数 / fork 是否收下——分别对应文件缺失、DLL 缺失、
      // 通道不通，真机排障时不用猜。
      ErrorLogService.instance.log(
        'VideoFushi.web',
        'shaders tier=${tier.name} texts=${texts.length} '
            'accepted=$accepted viewId=$viewId',
      );
      return accepted && (tier == VideoShaderTier.off || texts.isNotEmpty);
    } catch (e, st) {
      ErrorLogService.instance.log('VideoFushi.web.shaders', e, st);
      return false;
    }
  }

  /// 设置面板「画质增强」页签里选超分档位：记偏好（与制卡重放宿主页同一个键）并当场挂上。
  /// 没挂上（着色器文件缺失 / fork 不收）就用 OSD 说清楚，不让面板上的选中态冒充已生效。
  Future<void> _selectWebShaderTier(VideoShaderTier tier) async {
    if (tier == _webShaderTier) return;
    _state._rebuild(() => _webShaderTier = tier);
    await _state.appModel.prefsRepo.setPref(
      kWebVideoShaderTierPrefKey,
      tier.name,
    );
    final bool ok = await _applyWebShaderTier();
    if (ok || !_state.mounted || _webShaderTier != tier) return;
    _state._showOsd(
      t.web_video_mode_shaders_failed,
      severity: ToastSeverity.error,
    );
  }

  /// 建会话（脚本 / 4K 环境 / 登录 cookie）→ 网页播放器后端 → [VideoPlayerController.loadWeb]，
  /// 再按本地分支同一批页面状态收尾（调轴 / 倍速 / 字幕样式 / 控件布局 / 进度 / 观看统计 /
  /// 收藏 / 查词浮层预热）。跳过的是只对 libmpv 或本地文件成立的那些：缩略图预览、内嵌字幕
  /// 预热、字体抽取、音轨恢复、弹幕。会话准备好之前是普通加载态；之后视频区最底层就是站点
  /// 页面（登录页在有视频之前就要能用）。
  Future<void> _initWebSource(VideoBookRow row) async {
    _state._setLoadingPhase(_VideoLoadPhase.connecting);
    final VideoPlaybackSettingsRow? playbackRow = await _state._playbackSettings
        .row(row.bookUid);
    _state._delayMs = playbackRow?.delayMs ?? 0;
    _state._secondaryDelayMs = playbackRow?.secondaryDelayMs;
    await _state._restorePagePlaybackPreferences();
    // 浏览器共享的站点设置（广告拦截 / 网页深色 / 网站设置）：与 app 内浏览器同一个服务、同一份
    // 偏好，见 `web_video_browser_settings.dart`。与浏览器标签页同法：建 WebView 前先等缓存
    // 引擎进内存（本地反序列化，不等网络），否则首页子资源请求与 documentStart 取的
    // cosmetic 都落在空引擎上；联网刷新过期列表留在后台。
    final WebAdblockService adblock = _state.ref.read(
      webAdblockServiceProvider,
    );
    await warmWebVideoAdblock(adblock, logTag: 'VideoFushi.web.adblockLoad');
    if (!_state.mounted) return;
    final bool captureFirst = _webHosting == WebVideoHosting.builtin;
    final WebVideoSession session =
        WebVideoSession(
            bookUid: _state._activeBookUid,
            pageUrl: rootRegistry.localPathOrEmpty(row.videoPath),
            hosting: _webHosting,
            // 「制卡优先」：可捕获档（软件 DRM 垫片 + Chrome UA），离屏纹理画在 Flutter 树里；输入归属
            // 由 [_wrapWebVideoSurface] 的命中测试管，不经底层合成。
            softwareDrm: captureFirst,
            underlay: !captureFirst,
            onSurfaceCreated: captureFirst
                ? (_) => _onWebCaptureSurfaceCreated()
                : null,
            onTrack: _onWebTrack,
            onState: _onWebState,
            onKeyToken: _onWebKeyToken,
            onPageLookup: _onWebPageLookup,
            hoverLookupModifier: () =>
                ReaderFushiSource.instance.hoverLookupModifier,
            onSeekDone: (WebVideoSeekDone done) =>
                _webPlatform?.applySeekDone(done),
            onDocumentReady: () => _webPlatform?.applyDocumentReplaced(),
            onCommandFailed: (String command, String _) =>
                _webPlatform?.applyCommandFailed(command),
            onTrackFailed: _onWebTrackFailed,
            onNetflixMetadata: _onWebNetflixMetadata,
            adblock: adblock,
            browserPrefs: _state.appModel.prefsRepo,
          )
          ..qualityTargetHeight =
              _state.appModel.prefsRepo.youtubeQualityTargetHeight;
    final VideoPlayerController controller = VideoPlayerController()
      ..setBilingualSplit(_state._preferredBilingualSplit);
    final WebVideoPlatformPlayer platform = WebVideoPlatformPlayer(
      evaluate: session.evaluate,
      surfaceCapture: captureFirst
          ? (String format) => _captureWebSurface(session, format)
          : null,
    );
    // loadWeb 起 Player 之后，后端随 controller.dispose 一起释放；之前失败要自己放。
    bool handedToPlayer = false;
    try {
      await session.prepare(shortcuts: _state.appModel.shortcutRegistry);
      if (!_state.mounted) {
        session.dispose();
        controller.dispose();
        unawaited(platform.dispose());
        return;
      }
      _state._pendingController = controller;
      handedToPlayer = true;
      _webBoundEpisodeUrl = _state.widget.webSite == null
          ? webVideoEpisodeUrl(rootRegistry.localPathOrEmpty(row.videoPath))
          : null;
      await controller.loadWeb(
        platform: platform,
        bookUid: _state._activeBookUid,
        pageUrl: rootRegistry.localPathOrEmpty(row.videoPath),
        initialSpeed: _state._playbackSpeed,
        initialVolume: _state._playbackVolume,
      );
    } on Exception catch (e, st) {
      // WebView2 Runtime 缺失 / 用户数据目录被占 / 资产缺失：落进带返回键的失败态。
      ErrorLogService.instance.log('VideoFushi.web', e, st);
      session.dispose();
      controller.dispose();
      if (!handedToPlayer) unawaited(platform.dispose());
      _state._pendingController = null;
      if (_state.mounted) {
        _state._rebuild(() {
          _state._failed = true;
          _state._failReason = t.video_load_failed_generic;
        });
      }
      return;
    }
    if (!_state.mounted) {
      session.dispose();
      return;
    }
    controller.setDelayMs(_state._delayMs);
    controller.setSecondaryDelayMs(_state._secondaryDelayMs);
    controller.onPositionWrite = _state._recordWebProgress;
    _state._titleNotifier.value = row.title;
    session.mainFrameUrl.addListener(_onWebNav);
    _state._rebuild(() {
      // 会话、后端与 driver 同一刻接上：此后页面按网页档呈现 / 路由。
      _session = session;
      backend = WebVideoPlaybackBackend(session);
      _state._installDriver(this);
      _webPlatform = platform;
      _state._controller = controller;
      _state._pendingController = null;
      _state._title = row.title;
      _state._failed = false;
      _state._failureHealsOnOpen = false;
      _state._failReason = null;
      _state._failTorrentVideo = null;
      _state._currentVideoPath = null;
      // 页级加载态到此为止：视频区从这一帧起就是站点页面（登录 / 选人），有了 <video>
      // 再挂播放器控件。
      _state._videoReadyToShow = true;
    });
    _state._syncVolumeDisplay(controller.volume);
    // 手机遥控：与本地片源同一个绑定（[_registerVideoRemote]），字幕轨 / 在线字幕 / 制卡
    // 按网页档分流。
    _state._registerVideoRemote(controller);
    // 章节来自站点（Netflix 片头片尾标记，[setWebChapters]）：按钮随有无章节出现 / 消失。
    _state._attachControllerChapterListener(controller);
    _adoptHandedOverFullscreenForWeb();
    _state._focusOwnership.reclaimAfterFrame(FocusReclaimCause.contentReady);
    _state._seedWarmPopup();
    unawaited(_state._refreshFavoritedCueCache());
    unawaited(_state._refreshStagedMineCount());
    if (Platform.isWindows) _startWebMineIdle();
    final WebMineReturnState? restore = _state.widget.webReturnState;
    if (restore != null) {
      // 制卡重放换回来的：用户重放前的选择就是「亲手选过的」，不让每集首次的语言偏好盖掉。
      _webSubtitleUserChosen = true;
      _webAudioUserChosen = true;
      _webPendingRestore = WebMineRestoreTracker(restore, now: DateTime.now());
    } else {
      // 打开的就是某一集的书：续播到 Fushi 记下的进度（不靠站点账号书签，2ajU2PuEDA）。
      final String? bound = _webBoundEpisodeUrl;
      if (bound != null) {
        _webResumeSeek = WebVideoResumeSeek.forBook(
          episodeUrl: bound,
          lastPositionMs: row.lastPositionMs,
          intent: _state.widget.initialEpisodeIntent,
          mode: _state.appModel.prefsRepo.videoResumeMode,
        );
      }
    }
    // 站点入口还没有书：进度 / 观看统计等播起某一集落库后再接（[_bindWebEpisode]）。
    if (_webBoundEpisodeUrl == null) {
      controller.rebindWebBook(null);
    } else {
      _state._ensureWatchTracker(controller, row.title);
    }
  }

  /// 页面快照 → 播放器状态；换集 / 有无视频的切换驱动选轨、输入归属与布局。
  void _onWebState(WebVideoPlaybackState state) {
    final WebVideoSession? session = _session;
    if (!_state.mounted || session == null) return;
    if (state.ad != _webAdShowing) {
      _state._rebuild(() => _webAdShowing = state.ad);
    }
    // 广告的位置 / 时长 / 16 倍速 / 静音不是正片的：不进播放器状态（也就不会写进度）。
    if (state.ad) return;
    _webPlatform?.applySnapshot(
      state,
      volume: state.volume,
      muted: state.muted,
      buffering: state.buffering,
    );
    final bool videoChanged = state.videoKey != _webTrackSel.videoKey;
    if (videoChanged) {
      final bool generatedWasActive =
          _webTrackSel.activeKey != null &&
          _webTrackSel.activeKey ==
              webVideoGeneratedTrackKey(_webTrackSel.videoKey);
      // 站内换了视频：新视频的播放头不能写进上一集的进度，先断开，播放器档再按地址重绑。
      _state._controller?.rebindWebBook(null);
      _webTrackSel.beginVideo(state.videoKey);
      _webFailedTrackKeys.clear();
      // 上一集选的图片字幕轨不跟到新视频（新文档的 glue 也已按宿主开关藏起站点字幕）。
      _setWebSiteImageTrackShown(false);
      _reselectWebTrack();
      // 仍是已落书的这一集（站点只是换了视频 key）：生成字幕按新 key 重挂，原来选着就接着选。
      if (webVideoEpisodeUrl(state.href) == _webBoundEpisodeUrl) {
        _installWebGeneratedTrack(select: generatedWasActive);
      }
      // YouTube 直播回放的聊天回放跟着视频走（C7c1ck6RMU，与 mpv 流同一个探测）：是已落书的
      // 这一集就探测；站内点去了别的视频先撤掉，那一集落书后（[_bindWebEpisode]）再探测。
      unawaited(_state._loadLiveChatForCurrentVideo());
    }
    if (!listEquals(state.siteTracks, _webSiteTracks) ||
        state.siteTrackCurrent != _webSiteTrackCurrent) {
      _state._rebuild(() {
        _webSiteTracks = state.siteTracks;
        _webSiteTrackCurrent = state.siteTrackCurrent;
      });
    }
    _checkWebPendingTrackCapture();
    _applyWebPendingRestore(state);
    _applyWebResumeSeek(state);
    _maybeRequestDefaultSiteTrack();
    _syncWebAudioTracks(state);
    _syncWebNetflixMetadata(state);
    _notifyWebBlocker(state);
    _observeWebHosting(state);
    _restoreWebDuckResidue(state);
    final bool playerMode = _webPlayerModeFor(state);
    session.syncInput(playerMode: playerMode, videoChanged: videoChanged);
    if (playerMode) unawaited(_bindWebEpisode(state));
    final VideoPlayerController? controller = _state._controller;
    if (controller != null) _state._syncVolumeDisplay(controller.volume);
    // 标题后缀站点实际解码的分辨率：4K 档画质够不够一眼可见。
    final String base = _state._bookRow?.title ?? _state._title ?? '';
    final String title = state.hasVideo && state.videoHeight > 0
        ? '$base · ${state.videoHeight}p'
        : base;
    if (_state._titleNotifier.value != title) {
      _state._titleNotifier.value = title;
    }
    if (playerMode != _webPlayerMode) {
      // 视频控件与站点提示层交替挂同一个节点。进播放器时 WebView 停收输入；
      // 反向切换仅在原本持焦时交接，不从弹窗、输入框或其他路由夺焦。
      final bool handOver = _state._videoFocusNode.hasFocus;
      _state._rebuild(() => _webPlayerMode = playerMode);
      if ((playerMode || handOver) &&
          ModalRoute.isCurrentOf(_state.context) != false) {
        _state._focusOwnership.reclaimAfterFrame(
          FocusReclaimCause.surfaceRemounted,
        );
      }
    }
    // 播放器档 / 落书 / 加密状态都可能刚变：「打开就生成字幕」按最新的页面快照再判一次。
    _state._maybeRunSubtitleGenerateLaunch();
  }

  /// 逐拍喂实测探针（按本页实际档位下结论），结论按站点记下（下次默认档位据此定）。
  void _observeWebHosting(WebVideoPlaybackState state) {
    final WebVideoHostingVerdict? verdict = _webHostingProbe?.observe(state);
    final Uri? uri = Uri.tryParse(state.href);
    if (verdict == null || uri == null || uri.host.isEmpty) return;
    unawaited(
      recordWebVideoHostingVerdict(
        getPref: _state.appModel.prefsRepo.getPref,
        setPref: _state.appModel.prefsRepo.setPref,
        siteKey: webVideoSiteKey(uri),
        verdict: verdict,
      ),
    );
  }

  /// 「制卡优先」档与制卡重放宿主共用可捕获档环境：静音重放中途进程被杀时，Windows 会把这个
  /// 环境的会话音量一直留在 -100 dB。用户自己开播时检查一次、就地还原（与内置网页播放器同一段）。
  void _restoreWebDuckResidue(WebVideoPlaybackState state) {
    if (_webDuckResidueChecked ||
        _webHosting != WebVideoHosting.builtin ||
        !state.isPlaying ||
        !Platform.isWindows) {
      return;
    }
    _webDuckResidueChecked = true;
    unawaited(
      LoopbackGalAudioSource.restoreDuckedSessions(
        webVideoCapturableUserDataFolder(),
      ),
    );
  }

  /// 播放器档里正在播的这一集 = 本页的书：同一集只把进度写回接上；换了集（站点入口里点了
  /// 某一集 / 站内下一集）就把这一集落成书（[ensureWebVideoEpisodeBook]，已有则复用）、
  /// 本页身份原子地换过去——进度、观看统计、收藏、制卡队列、字幕 cue 的 bookKey 都跟着走
  /// （与原盘选片 `_bindDiscPlaylist` 同一套换身份）。
  Future<void> _bindWebEpisode(WebVideoPlaybackState state) async {
    final VideoPlayerController? controller = _state._controller;
    final WebVideoSession? session = _session;
    final String? url = webVideoEpisodeUrl(state.href);
    if (controller == null || session == null || url == null) return;
    // 站内点进了 YouTube 播放列表里的视频：选集面板跟上那份列表（拍板台 zGXhhMAglH）。
    _state._adoptWebHrefPlaylist(state.href);
    if (url == _webBoundEpisodeUrl) {
      controller.rebindWebBook(_state._activeBookUid);
      unawaited(_refreshWebEpisodeBook(state, url));
      unawaited(_restoreWebGeneratedSubtitle());
      return;
    }
    if (url == _webBindingEpisodeUrl) return;
    _webBindingEpisodeUrl = url;
    final String siteTitle =
        _state.widget.webSite?.title ?? webVideoSiteDefaultTitle(url);
    VideoBookRow? row;
    try {
      final String metaTitle = _webEpisodeMetaTitle(state.href);
      row = await ensureWebVideoEpisodeBook(
        _state.widget.repo,
        episodeUrl: url,
        title: metaTitle.isNotEmpty
            ? metaTitle
            : state.videoTitle.isNotEmpty
            ? state.videoTitle
            : webVideoEpisodeTitle(
                pageTitle: state.title,
                episodeUrl: url,
                siteTitle: siteTitle,
              ),
      );
    } catch (e, st) {
      ErrorLogService.instance.log('VideoFushi.webEpisode', e, st);
    }
    // 这一集的两条调轴在逐条播放设置里（v183 F5b）。
    final VideoPlaybackSettingsRow? playbackRow = row == null
        ? null
        : await _state._playbackSettings.row(row.bookUid);
    if (_webBindingEpisodeUrl == url) _webBindingEpisodeUrl = null;
    final WebVideoPlaybackState? latest = session.lastState;
    if (!_state.mounted ||
        row == null ||
        !identical(_state._controller, controller) ||
        !identical(_session, session) ||
        latest == null ||
        webVideoEpisodeUrl(latest.href) != url) {
      return;
    }
    final VideoBookRow bound = row;
    // 站内换到了另一集（落到另一本书上）：新一程，上一集还在途的任务（含各类任务票）
    // 作废。网页档的断点由站点状态回调按书落（[_VideoFushiPageState._recordWebProgress]），旧一程没有要
    // 另落的。
    _state._episodeSlot.open(
      _state._localEpisodeIdentity(bound.bookUid),
      exit: const VideoEpisodeExit.discard(),
    );
    _state._rebuild(() {
      _webEpisodeBookUid = bound.bookUid;
      _webBoundEpisodeUrl = url;
      _state._bookRow = bound;
      _state._title = bound.title;
      _state._delayMs = playbackRow?.delayMs ?? 0;
      _state._secondaryDelayMs = playbackRow?.secondaryDelayMs;
      _state._favoritedVideoSentences.clear();
      _webTrackSel.clearTracks();
    });
    session.bookUid = bound.bookUid;
    // 每集一本书的列表里原地换了集：面板当前集跟上（列表外的视频收掉列表）。
    _state._syncStreamBookCurrentEpisode();
    controller.setDelayMs(_state._delayMs);
    controller.setSecondaryDelayMs(_state._secondaryDelayMs);
    controller.setCues(const <AudioCue>[]);
    controller.rebindWebBook(bound.bookUid);
    // 已采到的轨带着旧 bookKey：让 glue 按新身份整轨重投。
    unawaited(session.replayCues());
    _state._ensureWatchTracker(controller, bound.title);
    unawaited(_state._refreshFavoritedCueCache());
    unawaited(_state._refreshStagedMineCount());
    // 站点剧集 metadata 先于这一集落书到了：这一集现在才有书，收进它的剧合集。
    final String? boundWatchId = _webNetflixWatchId(url);
    final NetflixTitleMetadata? boundMeta = boundWatchId == null
        ? null
        : _webNetflixMeta[boundWatchId];
    if (boundMeta != null) unawaited(_linkWebSeries(boundMeta));
    unawaited(_restoreWebGeneratedSubtitle());
    final requested = _requestedEpisode;
    _requestedEpisode = null;
    // 换到的这一集以前看过：与开页同一口径续播（2ajU2PuEDA）；制卡重放的恢复在途时让它。
    _webResumeSeek = _webPendingRestore == null
        ? WebVideoResumeSeek.forBook(
            episodeUrl: url,
            lastPositionMs: bound.lastPositionMs,
            intent: requested != null && requested.url == url
                ? requested.intent
                : EpisodeStartIntent.listSelect,
            mode: _state.appModel.prefsRepo.videoResumeMode,
          )
        : null;
    unawaited(_state._loadLiveChatForCurrentVideo());
  }

  /// 把库里这部剧已落书的各集收进它的 playlist 合集（GBDddvjDsj / BUG-4024：继续观看 /
  /// 视频库按剧归组、续播带系列上下文）。metadata 到达（顺带收编本修复前散着的集）与新一集
  /// 落书两处触发，幂等。
  Future<void> _linkWebSeries(NetflixTitleMetadata meta) async {
    try {
      await linkWebVideoSeriesEpisodes(_state.appModel.database, meta);
    } catch (e, st) {
      ErrorLogService.instance.log('VideoFushi.webSeries', e, st);
    }
  }

  /// 已绑定的这一集还是占位书名 / 没封面，而页面已经给出真名 / 封面：补上（每集最多跑一次
  /// 成功的补全；站点 SPA 里真名往往晚于播放几百毫秒才出来，所以按快照重试）。
  Future<void> _refreshWebEpisodeBook(
    WebVideoPlaybackState state,
    String url,
  ) async {
    final VideoBookRow? row = _state._bookRow;
    if (row == null ||
        _webEpisodeMetaDoneUrl == url ||
        _webEpisodeMetaBusy ||
        isWebVideoSiteBookUid(row.bookUid)) {
      return;
    }
    final bool needsTitle = webVideoEpisodeTitleIsPlaceholder(
      row.title,
      rootRegistry.localPathOrEmpty(row.videoPath),
    );
    final bool needsCover =
        row.coverPath == null ||
        rootRegistry.localPathOrEmpty(row.coverPath!).isEmpty;
    if (!needsTitle && !needsCover) {
      _webEpisodeMetaDoneUrl = url;
      return;
    }
    // 站点 metadata（Netflix：「作品 · S1E2 集名」+ 剧照）优于页面 DOM / og（播放器档里 DOM
    // 标题常被藏、播放页没有 og:image）。
    final String metaTitle = _webEpisodeMetaTitle(state.href);
    final String metaCover = _webEpisodeMetaCover(state.href);
    final String videoTitle = metaTitle.isNotEmpty
        ? metaTitle
        : state.videoTitle;
    final String pageImage = metaCover.isNotEmpty ? metaCover : state.imageUrl;
    if (needsTitle && videoTitle.isEmpty && !needsCover) return;
    _webEpisodeMetaBusy = true;
    try {
      final VideoBookRow updated = await refreshWebVideoEpisodeBook(
        _state.widget.repo,
        row,
        videoTitle: videoTitle,
        pageImage: pageImage,
      );
      if (!_state.mounted || _state._bookRow?.bookUid != updated.bookUid) {
        return;
      }
      if (!identical(updated, row)) {
        _state._rebuild(() {
          _state._bookRow = updated;
          _state._title = updated.title;
        });
      }
      final bool titleDone = !webVideoEpisodeTitleIsPlaceholder(
        updated.title,
        rootRegistry.localPathOrEmpty(updated.videoPath),
      );
      final bool coverDone =
          updated.coverPath != null &&
          rootRegistry.localPathOrEmpty(updated.coverPath!).isNotEmpty;
      if (titleDone && coverDone) _webEpisodeMetaDoneUrl = url;
    } catch (e, st) {
      ErrorLogService.instance.log('VideoFushi.webEpisodeMeta', e, st);
      _webEpisodeMetaDoneUrl = url;
    } finally {
      _webEpisodeMetaBusy = false;
    }
  }

  String _webEpisodeMetaTitle(String href) {
    final String? watchId = _webNetflixWatchId(href);
    final NetflixTitleMetadata? meta = watchId == null
        ? null
        : _webNetflixMeta[watchId];
    return meta == null ? '' : meta.displayTitleFor(watchId!);
  }

  String _webEpisodeMetaCover(String href) {
    final String? watchId = _webNetflixWatchId(href);
    final NetflixTitleMetadata? meta = watchId == null
        ? null
        : _webNetflixMeta[watchId];
    return meta == null ? '' : meta.coverFor(watchId!);
  }

  /// 这份快照该不该挂播放器控件（[webVideoShowsPlayer]）。站点弹层打断时播放器控件让开、露出
  /// 站点页面让用户点；弹层没了（快照 blk 回空）自动回到播放器。
  bool _webPlayerModeFor(WebVideoPlaybackState state) => webVideoShowsPlayer(
    hasVideo: state.hasVideo,
    blocked: state.isBlocked,
    href: state.href,
  );

  void _onWebTrack(WebVideoTrack track) {
    if (!_state.mounted) return;
    _webTrackSel.tracks[track.key] = track;
    if (track.cues.isNotEmpty) _webFailedTrackKeys.remove(track.key);
    _reselectWebTrack(updatedKey: track.key);
    // live 轨长了：待采整轨的失败判据可能成立了。
    if (track.isLive) _checkWebPendingTrackCapture();
  }

  /// bridge 回报某条整轨抓取失败：在途的那条落成失败（面板显示失败、可点选重试）。
  void _onWebTrackFailed(String key) {
    if (!_state.mounted) return;
    _state._rebuild(() {
      _webFailedTrackKeys.add(key);
      if (_webTrackSel.pendingKey == key) _webTrackSel.pendingKey = null;
    });
  }

  int _webLiveCueCount() =>
      _webTrackSel
          .tracks['${_webTrackSel.videoKey}|$kWebVideoLiveTrackLang']
          ?.cues
          .length ??
      0;

  /// 待采整轨的确定失败判据（[webVideoPendingTrackCaptureFailed]）。
  void _checkWebPendingTrackCapture() {
    final String? pending = _webTrackSel.pendingKey;
    if (pending == null) return;
    final int tilde = pending.indexOf('~');
    final String requestedId = tilde >= 0 ? pending.substring(tilde + 1) : '';
    if (!webVideoPendingTrackCaptureFailed(
      requestedSiteTrackId: requestedId,
      siteTrackCurrent: _webSiteTrackCurrent,
      liveCueCountAtRequest: _webPendingLiveCueCount,
      liveCueCountNow: _webLiveCueCount(),
    )) {
      return;
    }
    ErrorLogService.instance.log(
      'VideoFushi.web',
      'site subtitle shown but full track not captured: $pending',
    );
    _onWebTrackFailed(pending);
  }

  /// 轨集 / 当前视频变化后重选当前轨并灌进 controller（同轨更新也要灌：live 轨边看边长）。
  /// 选择与重灌判据和内置网页播放器同一份 [WebVideoTrackSelection.reselect]。
  void _reselectWebTrack({String? updatedKey}) {
    final VideoPlayerController? controller = _state._controller;
    if (controller == null || !controller.isWebBackend) return;
    final WebVideoTrackReselect r = _webTrackSel.reselect(
      updatedKey: updatedKey,
      preferredLanguage: _webPreferredSubtitleLanguage,
    );
    // 副字幕层（对照轨）：与主轨同一次重选得出，换了才重灌（选 / 关 / 换视频 / 那条采到）。
    if (r.secondaryReload) controller.setSecondaryCues(r.secondaryCues);
    if (!r.reload) return;
    controller.setCues(r.cues);
    final int? pos = controller.positionMs;
    if (pos != null) controller.updateCueForPosition(pos);
    if (r.changed) _state._rebuild(() {});
  }

  /// 默认字幕语言（与内置网页播放器同一条偏好链，[webVideoPreferredSubtitleLanguage]）。
  /// 「打开就生成字幕」带了网页上正看着的字幕语言时以它为准（同 [_subtitleLanguageTag]）。
  String? get _webPreferredSubtitleLanguage =>
      _state.widget.subtitleGenerateLaunch?.subtitleLanguage ??
      webVideoPreferredSubtitleLanguage(
        subtitleWorkbenchLanguage:
            _state.appModel.prefsRepo.jimakuDefaultLanguage,
        bookLanguage: _state._declaredContentLanguage,
        defaultContentLanguage: _state.appModel.defaultContentLanguage,
      );

  /// 加载 [track] 的整轨：站点播放器轨（Netflix）让播放器切过去，它随即下载那条字幕文件、bridge
  /// 截下整轨；按需加载的占位轨（YouTube 等，[WebVideoSiteTrack.isLazy]）让站点桥去取。整轨到了由
  /// [_reselectWebTrack] 选中并钉住（[_webTrackSel.pendingKey]）。
  void _requestWebSiteTrack(WebVideoSiteTrack track, {bool byUser = false}) {
    final WebVideoSession? session = _session;
    if (session == null) return;
    if (byUser) _webSubtitleUserChosen = true;
    _webTrackSel.subtitlesOff = false;
    if (track.isLazy) {
      _requestWebLazyTrack(session, track);
      return;
    }
    unawaited(
      session.evaluate(
        'window.__fushiWebVideo.selectNetflixTrack(${jsonEncode(track.id)})',
      ),
    );
    if (track.imageBased) {
      // 图片字幕截不到文字：不进 Fushi 叠层，让站点自己画（不可查词）。
      _webTrackSel.pendingKey = null;
      _webTrackSel.pinnedKey = null;
      _webTrackSel.activeKey = null;
      _setWebSiteImageTrackShown(true);
      _reselectWebTrack();
      _state._rebuild(() {});
      return;
    }
    _setWebSiteImageTrackShown(false);
    _markWebTrackRequested(track.storeKey(_webTrackSel.videoKey));
  }

  /// 记下显式请求的整轨：早已采到就直接钉住，否则等它到（[_webTrackSel.pendingKey]）。
  void _markWebTrackRequested(String key) {
    _webFailedTrackKeys.remove(key);
    _webPendingLiveCueCount = _webLiveCueCount();
    if (_webTrackSel.tracks[key]?.cues.isNotEmpty ?? false) {
      // 早已采到（Netflix 选回之前看过的轨不会重新下载）：直接选中。
      _webTrackSel.pendingKey = null;
      _webTrackSel.pinnedKey = key;
    } else {
      _webTrackSel.pendingKey = key;
    }
    _reselectWebTrack();
    _state._rebuild(() {});
  }

  /// 按需加载的占位轨：让站点桥取整轨（glue `requestLazyTrack` → providers
  /// `fushiRequestLazyTrack`）。整轨照常经 `{type:'track'}` 到；取不到时桥发失败回执
  /// （`{type:'trackFailed'}` → [_onWebTrackFailed]）。页面答「已不是占位」而 Dart 这边也没有
  /// 这条整轨（换了视频 / 清单过期），同样是确定的失败。
  void _requestWebLazyTrack(WebVideoSession session, WebVideoSiteTrack track) {
    _setWebSiteImageTrackShown(false);
    final String key = track.storeKey(_webTrackSel.videoKey);
    _markWebTrackRequested(key);
    if (_webTrackSel.pendingKey != key) return; // 早已采到
    _fetchWebLazyTrack(
      session,
      key,
      wanted: () => _webTrackSel.pendingKey == key,
    );
  }

  /// 让站点桥取按需加载的整轨 [key]（主字幕请求与副字幕请求共用）。页面答「不可请求」时，
  /// 这条仍被 [wanted] 等着、也没采到就落成失败（[_onWebTrackFailed]）。
  void _fetchWebLazyTrack(
    WebVideoSession session,
    String key, {
    required bool Function() wanted,
  }) {
    unawaited(
      session
          .evaluate(
            'window.__fushiWebVideo.requestLazyTrack(${jsonEncode(key)})',
          )
          .then((Object? result) {
            if (!_state.mounted || result == 'requested') return;
            if (wanted() &&
                !(_webTrackSel.tracks[key]?.cues.isNotEmpty ?? false)) {
              ErrorLogService.instance.log(
                'VideoFushi.web',
                'lazy subtitle track not requestable ($result): $key',
              );
              _onWebTrackFailed(key);
            }
          }),
    );
  }

  void _setWebSiteImageTrackShown(bool shown) {
    if (_webSiteImageTrackShown == shown) return;
    _webSiteImageTrackShown = shown;
    unawaited(_session?.setNativeSubtitlesHidden(!shown));
  }

  /// 每集首次（P1-5）：按首选字幕语言替用户选一条站点字幕轨——即使站点已默认开着别的语言
  /// （Netflix 按账号习惯默认开英文）。用户在面板里亲手选过 / 关掉字幕后不再干预。没有首选
  /// 语言的轨时：站点字幕关着、也没采到任何整轨，就开第一条文字轨（否则无字可查）。
  void _maybeRequestDefaultSiteTrack() {
    if (_webTrackSel.subtitlesOff ||
        _webSubtitleUserChosen ||
        _webSiteTracks.isEmpty ||
        _webSiteTrackAutoVideoKey == _webTrackSel.videoKey ||
        // 这一集生成的字幕已选上（重进时读回的登记）：不再替用户换成站点轨。
        _webTrackSel.pinnedKey ==
            webVideoGeneratedTrackKey(_webTrackSel.videoKey)) {
      return;
    }
    _webSiteTrackAutoVideoKey = _webTrackSel.videoKey;
    final WebVideoSiteTrack? preferred = pickWebVideoSiteTrackForLanguage(
      _webSiteTracks,
      _webPreferredSubtitleLanguage,
    );
    if (preferred != null) {
      if (preferred.id != _webSiteTrackCurrent ||
          _webTrackSel.activeKey != preferred.storeKey(_webTrackSel.videoKey)) {
        _requestWebSiteTrack(preferred);
      }
      return;
    }
    if (_webSiteTrackCurrent.isNotEmpty ||
        _currentWebTracks().any((WebVideoTrack t) => !t.isLive)) {
      return;
    }
    final WebVideoSiteTrack? firstText = _webSiteTracks
        .where((WebVideoSiteTrack t) => !t.imageBased)
        .firstOrNull;
    if (firstText != null) _requestWebSiteTrack(firstText);
  }

  /// 站点音轨（P1-4）：音轨清单由 [WebVideoPlatformPlayer] 变成 media_kit 的音轨，原生的音轨菜单 /
  /// 侧栏「音频」照常工作；这里同步选中态，并在每集首次按内容语言偏好替用户选一次（P1-5）。
  void _syncWebAudioTracks(WebVideoPlaybackState state) {
    final String current = state.siteAudioTrackCurrent;
    if (current.isNotEmpty && current != _state._currentAudioTrackId) {
      _state._rebuild(() => _state._currentAudioTrackId = current);
    }
    if (_webAudioUserChosen ||
        state.siteAudioTracks.isEmpty ||
        _webAudioAutoVideoKey == state.videoKey) {
      return;
    }
    _webAudioAutoVideoKey = state.videoKey;
    final WebVideoSiteTrack? preferred = pickWebVideoSiteTrackForLanguage(
      state.siteAudioTracks,
      _state._declaredContentLanguage ?? _state.appModel.defaultContentLanguage,
    );
    final VideoPlayerController? controller = _state._controller;
    if (preferred == null || preferred.id == current || controller == null) {
      return;
    }
    final AudioTrack? track = controller.audioTracks
        .where((AudioTrack t) => t.id == preferred.id)
        .firstOrNull;
    if (track != null) unawaited(controller.selectAudioTrack(track));
  }

  /// 站点弹层打断播放（[WebVideoPlaybackState.blocker]）：[_webPlayerModeFor] 已让位给网页档，这里
  /// 告诉用户为什么画面没了（同一次打断只说一次）。
  void _notifyWebBlocker(WebVideoPlaybackState state) {
    if (!state.isBlocked || !state.hasVideo) {
      if (!state.isBlocked) _webBlockerNotified = '';
      return;
    }
    final String token = '${state.videoKey}#${state.blocker}';
    if (_webBlockerNotified == token) return;
    _webBlockerNotified = token;
    ErrorLogService.instance.log(
      'VideoFushi.web',
      'playback blocked by site: ${state.blocker} (${state.href})',
    );
    final String code = state.blockerErrorCode;
    _state._showOsd(
      state.blocker == 'interrupt'
          ? t.web_video_blocked_interrupt
          : code.isEmpty
          ? t.web_video_blocked_error_generic
          : t.web_video_blocked_error(code: code),
      icon: FushiIcons.webAsset,
      prominent: true,
      severity: state.blocker == 'interrupt'
          ? ToastSeverity.info
          : ToastSeverity.warning,
    );
  }

  // ── Netflix 剧集 / 章节（P2-2）───────────────────────────────────────────

  /// Netflix 播放页的播放 id（`/watch/<id>`）；不是 Netflix 播放页为 null。
  String? _webNetflixWatchId(String href) {
    final String? url = webVideoEpisodeUrl(href);
    if (url == null || !url.startsWith('https://www.netflix.com/watch/')) {
      return null;
    }
    return url.substring('https://www.netflix.com/watch/'.length);
  }

  /// 正在看的这一集有 metadata 就用（剧集面板 / 章节），没有就向站点要（每个 id 在途只一次；
  /// 失败记日志，换了视频文档再要，见 [_webNetflixMetaFailedAt]）。
  void _syncWebNetflixMetadata(WebVideoPlaybackState state) {
    final String? watchId = _webNetflixWatchId(state.href);
    if (watchId == null) return;
    final NetflixTitleMetadata? meta = _webNetflixMeta[watchId];
    if (meta != null) {
      _applyWebNetflixMetadata(meta, watchId, state.durationMs);
      return;
    }
    if (!state.hasVideo || _webNetflixMetaInFlight.contains(watchId)) return;
    final String? failedAt = _webNetflixMetaFailedAt[watchId];
    if (failedAt != null) {
      if (failedAt == state.videoKey) return;
      _webNetflixMetaFailedAt.remove(watchId);
    } else if (!_webNetflixMetaRequested.add(watchId)) {
      return;
    }
    _webNetflixMetaInFlight.add(watchId);
    unawaited(
      _session?.evaluate(
        'window.__fushiWebVideo.fetchNetflixMetadata(${jsonEncode(watchId)})',
      ),
    );
  }

  void _onWebNetflixMetadata(String movieId, String? text, String error) {
    // 回执来自页面（不可信）：只认本页确实发出过、还没回的那个 id，且原文里真有这一集
    // ——否则页面可以随手投一份伪造的剧集 / 剧照 / 片头标记给任意 id。
    if (!_webNetflixMetaInFlight.remove(movieId)) return;
    if (!_state.mounted) return;
    void failed() =>
        _webNetflixMetaFailedAt[movieId] = _session?.lastState?.videoKey ?? '';
    if (text == null) {
      failed();
      return;
    }
    final NetflixTitleMetadata? meta = parseNetflixMetadata(text);
    if (meta != null && !meta.describes(movieId)) {
      ErrorLogService.instance.log(
        'VideoFushi.web',
        'netflix metadata $movieId: response does not contain that episode',
      );
      failed();
      return;
    }
    if (meta == null) {
      ErrorLogService.instance.log(
        'VideoFushi.web',
        'netflix metadata $movieId: unrecognised shape',
      );
      failed();
      return;
    }
    _webNetflixMeta[movieId] = meta;
    for (final NetflixEpisode e in meta.episodes) {
      _webNetflixMeta[e.id] = meta;
      _webNetflixMetaRequested.add(e.id);
    }
    unawaited(_linkWebSeries(meta));
    final WebVideoPlaybackState? state = _session?.lastState;
    final String? watchId = state == null
        ? null
        : _webNetflixWatchId(state.href);
    if (watchId != null && _webNetflixMeta[watchId] == meta) {
      _applyWebNetflixMetadata(meta, watchId, state!.durationMs);
      // 封面 / 真名补全原本只在下一份快照触发：暂停时 metadata 到了也立刻补（BUG-3801）。
      if (_webPlayerMode) unawaited(_bindWebEpisode(state));
    }
  }

  /// metadata → 剧集面板（[_state._episodes]，换集走 [_switchWebEpisode]）+ 章节（片头片尾标记）。
  void _applyWebNetflixMetadata(
    NetflixTitleMetadata meta,
    String watchId,
    int? durationMs,
  ) {
    final List<String> urls = <String>[
      for (final NetflixEpisode e in meta.episodes) e.watchUrl,
    ];
    final int index = meta.indexOfEpisode(watchId);
    final List<String> current = <String>[
      for (final _PlaylistEpisodeRef e in _state._episodes)
        if (_siteUrlOf(e) case final String url) url,
    ];
    if (!listEquals(urls, current) || index != _state._currentEpisode) {
      _state._rebuild(() {
        // 站点自己的剧集（Netflix）就是这一集的列表上下文，不再是每集一本书的列表。
        _state._streamBookEpisodes = false;
        _state._episodes = <_PlaylistEpisodeRef>[
          for (final NetflixEpisode e in meta.episodes)
            _PlaylistEpisodeRef(
              title: meta.displayTitleFor(e.id),
              displayTitle: e.title.isEmpty ? null : e.title,
              // 剧集面板按标题解析季 / 集号（collectionGroupKeyForFilename）：给它标准形状。
              path: videoEpisodeToken(e.seasonSeq, e.seq),
              coverUrl: e.stillUrl.isEmpty ? null : e.stillUrl,
              coverCacheKey: e.stillUrl.isEmpty ? null : 'netflix:${e.id}',
              siteUrl: e.watchUrl,
            ),
        ];
        _state._currentEpisode = index < 0 ? 0 : index;
      });
    }
    final VideoPlayerController? controller = _state._controller;
    if (controller == null || !controller.isWebBackend) return;
    controller.setWebChapters(
      netflixChaptersFromMarkers(
        meta.markersFor(watchId),
        NetflixChapterLabels(
          recap: t.web_video_chapter_recap,
          intro: t.web_video_chapter_intro,
          main: t.web_video_chapter_main,
          credits: t.web_video_chapter_credits,
        ),
        durationMs: durationMs,
      ),
    );
  }

  /// 剧集面板里一集在本页原地换集时导航到的站点地址：每集一本书的列表
  /// （[_VideoFushiPageState._streamBookEpisodes]）是这一集自己的地址，站点剧集（Netflix）
  /// 是 [_PlaylistEpisodeRef.siteUrl]；其余列表（本地 / 远端播放列表）没有。
  String? _siteUrlOf(_PlaylistEpisodeRef episode) =>
      _state._streamBookEpisodes ? episode.path : episode.siteUrl;

  /// 剧集面板 / 上下一集 / 自动连播选了第 [index] 集：同一个 WebView 导航过去（站点播放页），
  /// 之后的落书 / 进度 / 字幕由 [_onWebState] 按新地址接上。
  void _switchWebEpisode(int index, EpisodeStartIntent intent) {
    final WebVideoSession? session = _session;
    final List<_PlaylistEpisodeRef> episodes = _state._episodes;
    final String? url = index < 0 || index >= episodes.length
        ? null
        : _siteUrlOf(episodes[index]);
    if (session == null || url == null) return;
    _requestedEpisode = (url: webVideoEpisodeUrl(url), intent: intent);
    unawaited(session.loadUrl(url));
  }

  /// 站点播放器里还没采到整轨的字幕轨（面板里列在已采到的轨后面，点选加载）。
  List<WebVideoSiteTrack> _unloadedWebSiteTracks() {
    final Set<String> loaded = <String>{
      for (final WebVideoTrack track in _currentWebTracks()) track.key,
    };
    return <WebVideoSiteTrack>[
      for (final WebVideoSiteTrack track in _webSiteTracks)
        if (!loaded.contains(track.storeKey(_webTrackSel.videoKey))) track,
    ];
  }

  /// 已采到的整轨在面板里的名字：站点显示名（「English [CC]」）优先，live 轨用固定文案。
  String _webTrackLabel(WebVideoTrack track) {
    if (track.isLive) return t.web_video_track_live;
    if (track.lang == kWebVideoGeneratedTrackLang) {
      return t.web_video_track_generated;
    }
    if (track.siteTrackId.isNotEmpty) {
      for (final WebVideoSiteTrack site in _webSiteTracks) {
        if (site.id == track.siteTrackId && site.name.isNotEmpty) {
          return site.name;
        }
      }
    }
    return track.lang;
  }

  /// 还没采到的站点轨在面板里的状态行；[secondary] = 副字幕区那一行（在途看副字幕的选择）。
  String _webSiteTrackStatus(
    WebVideoSiteTrack track, {
    bool secondary = false,
  }) {
    if (track.imageBased) return t.web_video_track_image;
    final String key = track.storeKey(_webTrackSel.videoKey);
    if (_webFailedTrackKeys.contains(key)) return t.web_video_track_failed;
    final String? requested = secondary
        ? _webTrackSel.secondaryKey
        : _webTrackSel.pendingKey;
    if (requested == key) return t.web_video_track_loading;
    return t.web_video_track_site;
  }

  /// 当前视频可选的站点字幕轨（有 cue 的才列）。
  List<WebVideoTrack> _currentWebTracks() => _webTrackSel.currentTracks;

  void _selectWebTrack(String? key) {
    _webSubtitleUserChosen = true;
    _webTrackSel.choose(key);
    _setWebSiteImageTrackShown(false);
    _reselectWebTrack();
    _state._rebuild(() {});
  }

  /// 设置面板「字幕」分类顶部的轨列表（网页档，[VideoWebSubtitleTrackRows]）：字幕工作台（生成
  /// 字幕、对照表、跳转、拆分）+ 导入字幕文件 + 关闭 + 每条轨（站点轨、下载 / 导入 / 拆分出的
  /// 本机轨、这一集生成的字幕）+ 副字幕区。导入本地字幕只需解析成 cue、登记成一条轨
  /// （[_importWebSubtitleFile]），不需要本地媒体；自动获取 / 转录 / 对轴这些行才要，网页档不列。
  Widget _buildWebSubtitleTrackRows(BuildContext context) {
    final List<WebVideoTrack> tracks = _currentWebTracks();
    final List<WebVideoSiteTrack> siteTracks = _unloadedWebSiteTracks();
    final VideoPlayerController? controller = _state._controller;
    final String? secondaryKey = _webTrackSel.secondaryKey;
    return VideoWebSubtitleTrackRows(
      tracks: <VideoWebSubtitleTrackRow>[
        for (final WebVideoTrack track in tracks)
          (key: track.key, label: _webTrackLabel(track)),
      ],
      siteTracks: <VideoWebSiteSubtitleRow>[
        for (final WebVideoSiteTrack track in siteTracks)
          (
            id: track.id,
            label: track.name.isEmpty ? track.lang : track.name,
            status: _webSiteTrackStatus(track),
            selected: track.imageBased && track.id == _webSiteTrackCurrent,
          ),
      ],
      secondarySiteTracks: <VideoWebSiteSubtitleRow>[
        for (final WebVideoSiteTrack track in siteTracks)
          if (track.isLazy && !track.imageBased)
            (
              id: track.id,
              label: track.name.isEmpty ? track.lang : track.name,
              status: _webSiteTrackStatus(track, secondary: true),
              selected: secondaryKey == track.storeKey(_webTrackSel.videoKey),
            ),
      ],
      activeKey: _webTrackSel.activeKey,
      secondaryKey: secondaryKey,
      importEnabled: !_state._subtitleLoadingShown,
      onImport: (bool secondary) =>
          unawaited(_pickAndImportWebSubtitle(secondary: secondary)),
      onSelect: _selectWebTrack,
      onSelectSite: (String id) {
        final WebVideoSiteTrack? track = _webSiteTrackById(id);
        if (track != null) _requestWebSiteTrack(track, byUser: true);
      },
      onSelectSecondary: _selectWebSecondaryTrack,
      onSelectSecondarySite: (String id) {
        final WebVideoSiteTrack? track = _webSiteTrackById(id);
        if (track != null) _requestWebSecondarySiteTrack(track);
      },
      primaryExpanded: _state._prefs.get(
        kVideoPrimarySubtitleSectionExpandedPref,
      ),
      secondaryExpanded: _state._prefs.get(
        kVideoSecondarySubtitleSectionExpandedPref,
      ),
      onPrimaryExpansionChanged: (bool expanded) => unawaited(
        _state._prefs.set(kVideoPrimarySubtitleSectionExpandedPref, expanded),
      ),
      onSecondaryExpansionChanged: (bool expanded) => unawaited(
        _state._prefs.set(kVideoSecondarySubtitleSectionExpandedPref, expanded),
      ),
      bilingualSplit: controller == null
          ? null
          : _state._bilingualSplitRow(controller),
      secondaryIsSplitLine: controller?.secondaryIsSplitFromPrimary ?? false,
      onOpenStudio:
          controller != null && _state._subtitleStudioAvailable(controller)
          ? () => unawaited(_state._openSubtitleStudio(controller))
          : null,
    );
  }

  WebVideoSiteTrack? _webSiteTrackById(String id) {
    for (final WebVideoSiteTrack track in _webSiteTracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  /// 选副字幕轨（null = 关）：与主轨同一次重选灌进副层（[_reselectWebTrack]）。
  void _selectWebSecondaryTrack(String? key) {
    _webTrackSel.chooseSecondary(key);
    if (key == null) _state._controller?.clearSecondaryCues();
    _reselectWebTrack();
    _state._rebuild(() {});
  }

  /// 把一条按需加载的站点轨取来作副字幕：先选上（采到时由 [_reselectWebTrack] 灌进副层），
  /// 不动主字幕的请求 / 钉住状态。早已采到就直接显示。
  void _requestWebSecondarySiteTrack(WebVideoSiteTrack track) {
    final WebVideoSession? session = _session;
    if (session == null || !track.isLazy || track.imageBased) return;
    final String key = track.storeKey(_webTrackSel.videoKey);
    _webFailedTrackKeys.remove(key);
    _selectWebSecondaryTrack(key);
    if (_webTrackSel.tracks[key]?.cues.isNotEmpty ?? false) return;
    _fetchWebLazyTrack(
      session,
      key,
      wanted: () => _webTrackSel.secondaryKey == key,
    );
  }

  /// 把本机字幕文件 [path]（手动导入 / 拖放的、手机下载的在线字幕、工作台拆分出的日语字幕）
  /// 作为一条轨并进当前视频的站点轨并选中（[secondary] = 选成副字幕）。网页轨的显示名取 lang
  /// （[_webTrackLabel]）：本机档用文件名。
  void _selectWebLocalSubtitleTrack(
    String path,
    List<AudioCue> cues, {
    bool secondary = false,
  }) {
    final String name = p.basename(path);
    // 同一个文件还是同一条轨；同名的另一个文件是另一条，不顶掉已经选着的那条。
    final String videoKey = _webTrackSel.videoKey;
    String key = '$videoKey|download:$name';
    for (int n = 2; !p.equals(_webLocalSubtitlePaths[key] ?? path, path); n++) {
      key = '$videoKey|download:$n/$name';
    }
    _webLocalSubtitlePaths[key] = path;
    _webTrackSel.tracks[key] = WebVideoTrack(
      key: key,
      videoKey: _webTrackSel.videoKey,
      lang: name,
      cues: cues,
    );
    if (secondary) {
      _selectWebSecondaryTrack(key);
      return;
    }
    _selectWebTrack(key);
  }

  /// 网页档「导入字幕文件」（主字幕行与副字幕区同一入口）：弹文件选择器挑 srt / vtt / ass / ssa
  /// → [_importWebSubtitleFile]。
  Future<void> _pickAndImportWebSubtitle({required bool secondary}) async {
    final String? path = await pickSystemFilePath(
      context: _state.context,
      allowedExtensions: const <String>{'srt', 'vtt', 'ass', 'ssa'},
    );
    _state._focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    if (path == null) return;
    await _importWebSubtitleFile(path, secondary: secondary);
  }

  /// 网页档按路径导入字幕（面板导入、拖放到播放区、桌面 CLI `video sub-import` 共用）：拷进
  /// 字幕目录（[_state._copyImportedSubtitleIntoLibrary]）→ 解析成 cue → 作为当前站点视频的一条轨
  /// 登记并选为主 / 副字幕。返回登记的本机路径；格式不支持、解析不出 cue、站点还没报上视频、
  /// 期间换了视频时为 null。
  Future<String?> _importWebSubtitleFile(
    String path, {
    required bool secondary,
  }) async {
    if (subtitleFormatForPath(path) == null) {
      _state._showOsd(
        t.video_subtitle_import_unsupported,
        severity: ToastSeverity.error,
      );
      return null;
    }
    final VideoPlayerController? controller = _state._controller;
    final String videoKey = _webTrackSel.videoKey;
    if (controller == null || videoKey.isEmpty) {
      // 站点还没报上视频（登录 / 选人页）：轨无处可挂。
      _state._showOsd(
        t.video_subtitle_load_failed(label: p.basename(path)),
        severity: ToastSeverity.error,
      );
      return null;
    }
    final ImportedVideoSubtitle? imported = await _state
        ._copyImportedSubtitleIntoLibrary(
          path,
          inUse: <String>{
            ?_webLocalSubtitlePaths[secondary
                ? _webTrackSel.activeKey
                : _webTrackSel.secondaryKey],
          },
          // 还没落成一集书时 bookUid 是整个站点的：按视频分目录。
          storageKey: isWebVideoSiteBookUid(_state._activeBookUid)
              ? '${_state._activeBookUid}#$videoKey'
              : null,
        );
    if (imported == null ||
        !_state.mounted ||
        !identical(_state._controller, controller) ||
        _webTrackSel.videoKey != videoKey) {
      return null;
    }
    final String applyPath = imported.path!;
    final List<AudioCue> cues = imported.result.cues;
    _selectWebLocalSubtitleTrack(applyPath, cues, secondary: secondary);
    _state._showOsd(t.video_subtitle_switched(label: p.basename(applyPath)));
    return applyPath;
  }

  // ── 字幕生成（完整管线）────────────────────────────────────────────────────
  //
  // 网页档没有本机媒体：从页面取媒体地址（web_video_subtitle_media.dart：YouTube 现取
  // audio-only 流；其它站点用 <video> 直链或页面为这个视频请求过的 HLS / DASH 清单，带页面
  // 同一身份的 UA / Referer / Cookie），把整集音频拉成本机副本（与在线流同一个
  // [appVideoStreamSubtitleAudioStager]），再走 [AppVideoSubtitleService.resolveStream]。
  // 产物登记在这一集的书上（`video_books.subtitleSource`），作为一条可选轨并进站点轨。

  /// 网页档这一集能不能跑字幕生成管线（[webVideoSubtitlePipelineAvailable]）。EME 加密流
  /// （Netflix）客观拉不出音频，入口不出现；媒体地址拿不拿得到开拉时问页面。
  bool get _canRunWebSubtitlePipeline => webVideoSubtitlePipelineAvailable(
    webMode: _attached,
    playerMode: _webPlayerMode,
    episodeBound: _webSubtitleEpisodeUrl != null,
    encrypted: _session?.lastState?.encrypted ?? false,
    asrSupported: isAsrSupported,
  );

  /// 已落成书的这一集的规范地址；站点入口还没播起任何一集时为 null。
  String? get _webSubtitleEpisodeUrl {
    final String? url = _webBoundEpisodeUrl;
    if (!_attached ||
        url == null ||
        isWebVideoSiteBookUid(_state._activeBookUid)) {
      return null;
    }
    return url;
  }

  /// 网页档这一集整集音频副本的身份（[WebVideoSubtitleEpisode]：这一集的地址 + 站点音轨、
  /// 副本 / 导出字幕的文件名用的标题、产物登记到的书）。
  WebVideoSubtitleEpisode? _webWholeAudioIdentity() {
    final String? url = _webSubtitleEpisodeUrl;
    if (url == null) return null;
    return WebVideoSubtitleEpisode(
      episodeUrl: url,
      title: _state._bookRow?.title ?? _state._title ?? url,
      bookUid: _state._activeBookUid,
      audioTrack: _session?.lastState?.siteAudioTrackCurrent ?? '',
    );
  }

  /// 页面媒体地址的 Referer / YouTube 视频 id 用的观看页地址（[webVideoSubtitlePageUrl]）。
  String _webSubtitlePageUrl(WebVideoSession session) =>
      webVideoSubtitlePageUrl(
        session,
        fallback: _webBoundEpisodeUrl ?? session.pageUrl,
      );

  /// AI 校对参考画面的视频地址（[webVideoSubtitleFrameInput]）；YouTube / 拿不到媒体为 null。
  Future<({String url, Map<String, String> headers})?> _webSubtitleFrameInput(
    WebVideoSession session,
  ) => webVideoSubtitleFrameInput(
    probe: () => session.evaluate('window.__fushiWebVideo.mediaSource()'),
    pageUrl: _webSubtitlePageUrl(session),
    cookieHeader: session.cookieHeaderFor,
  );

  /// 开拉这一集的整集音频（同一集已在拉就接上那一次）；不在可生成的这一集时 null。
  VideoStreamSubtitleAudioStaging? _startWebWholeAudio() {
    final VideoPlayerController? controller = _state._controller;
    final WebVideoSession? session = _session;
    final WebVideoSubtitleEpisode? id = _webWholeAudioIdentity();
    if (controller == null || session == null || id == null) return null;
    return startWebVideoSubtitleAudio(
      session: session,
      episode: id,
      durationMs: controller.durationMs ?? 0,
      pageUrl: () => _webSubtitlePageUrl(session),
    );
  }

  /// 这一集的管线目标（[webVideoSubtitleTarget]）：产物登记成这一集的书的字幕（页面关了也
  /// 生效，重进时读回，见 [_restoreWebGeneratedSubtitle]）。副本已被清掉时 null。
  Future<AppVideoSubtitleTarget?> _webSubtitleTarget(File audio) async {
    final WebVideoSession? session = _session;
    final WebVideoSubtitleEpisode? id = _webWholeAudioIdentity();
    if (session == null || id == null) return null;
    return webVideoSubtitleTarget(
      service: appVideoSubtitleService(_state.appModel),
      repo: _state.widget.repo,
      session: session,
      episode: id,
      pageUrl: _webSubtitlePageUrl(session),
      audio: audio,
      contentLanguage: _state._declaredContentLanguage,
    );
  }

  /// 「生成字幕」（工作台里那一行按钮）：先把整集音频拉到本机（进度对话框，可取消），再打开
  /// 与本机视频同一个管线面板；任务结束后把产物作为一条轨选中。
  Future<void> _openWebSubtitlePipeline(
    VideoPlayerController controller,
  ) async {
    final WebVideoSubtitleEpisode? id = _webWholeAudioIdentity();
    if (id == null) return;
    bool isCurrent() =>
        _state.mounted &&
        identical(_state._controller, controller) &&
        _webWholeAudioIdentity()?.key == id.key;
    final File? audio = await _state._stageWholeAudioWithDialog(
      key: id.key,
      title: id.title,
      start: _startWebWholeAudio,
      logTag: 'video.webSubtitleAudio',
    );
    if (audio == null || !isCurrent()) return;
    final AppVideoSubtitleTarget? target = await _webSubtitleTarget(audio);
    if (target == null || !isCurrent() || !_state.context.mounted) return;
    await showVideoSubtitleGenerateSheet(
      context: _state.context,
      service: appVideoSubtitleService(_state.appModel),
      target: target,
      prefs: PrefsRepoVideoSubtitleGeneratePrefs(_state.appModel.prefsRepo),
      openAiSettings: pushAiSettingsPage,
      onJobStarted: (AppVideoSubtitleJob job) => unawaited(
        _applyWebPipelineSubtitleWhenDone(
          controller,
          job,
          audio.path,
          id.bookUid,
        ),
      ),
      // 播放器里正显示的站点字幕交给 AI 校对当参考（按副本路径对上这一集）。
      pinnedEvidence: () =>
          _state._playerSubtitleEvidence(controller, audio.path),
    );
  }

  /// 工作台内嵌的网页档生成面板：先拉整集音频（[VideoStreamSubtitleAudioPanel]，有进度、可
  /// 取消、拿不到媒体时说明原因；已拉好 / 正在拉时直接接上），拉好后原地换成本机管线面板。
  /// 换了集 / 播放器重建之后不再开拉、不再出面板。
  WidgetBuilder? _webSubtitleStudioPanel(
    VideoPlayerController controller, {
    bool autoFetchAudio = false,
  }) {
    final WebVideoSubtitleEpisode? id = _webWholeAudioIdentity();
    if (id == null) return null;
    bool isCurrent() =>
        _state.mounted &&
        identical(_state._controller, controller) &&
        _webWholeAudioIdentity()?.key == id.key;
    final AppVideoSubtitleService service = appVideoSubtitleService(
      _state.appModel,
    );
    return (BuildContext context) => VideoStreamSubtitleAudioPanel(
      autoStart: autoFetchAudio,
      existing: () => appVideoStreamSubtitleAudioStager.existing(
        key: id.key,
        title: id.title,
      ),
      inflight: () => appVideoStreamSubtitleAudioStager.inflight(id.key),
      start: () => isCurrent() ? _startWebWholeAudio() : null,
      onFailed: (Object error, StackTrace stack) =>
          ErrorLogService.instance.log('video.webSubtitleAudio', error, stack),
      ready: (File audio) async {
        if (!isCurrent()) return null;
        final AppVideoSubtitleTarget? target = await _webSubtitleTarget(audio);
        if (target == null || !isCurrent()) return null;
        Map<String, List<SubtitleEvidenceTrack>> pinnedEvidence() => isCurrent()
            ? _state._playerSubtitleEvidence(controller, audio.path)
            : const <String, List<SubtitleEvidenceTrack>>{};
        return (BuildContext context) => VideoSubtitleGenerateSheet(
          embedded: true,
          service: service,
          target: target,
          prefs: PrefsRepoVideoSubtitleGeneratePrefs(_state.appModel.prefsRepo),
          openAiSettings: pushAiSettingsPage,
          onJobStarted: (AppVideoSubtitleJob job) => unawaited(
            _applyWebPipelineSubtitleWhenDone(
              controller,
              job,
              audio.path,
              id.bookUid,
            ),
          ),
          pinnedEvidence: pinnedEvidence,
        );
      },
    );
  }

  /// 管线结束后：页面还停在同一个播放器、同一集（[bookUid]）就把产物作为生成字幕轨装上并
  /// 选中（产物已由落点登记到书上，页面关了 / 换了集也照样在重进时读回）；跳过了就说明原因。
  Future<void> _applyWebPipelineSubtitleWhenDone(
    VideoPlayerController controller,
    AppVideoSubtitleJob job,
    String audioPath,
    String bookUid,
  ) async {
    await job.done;
    bool isCurrent() =>
        _state.mounted &&
        identical(_state._controller, controller) &&
        _state._activeBookUid == bookUid;
    if (!isCurrent() || job.status != AppVideoSubtitleJobStatus.succeeded) {
      return;
    }
    final VideoSubtitleEpisodeResult? result = webVideoSubtitleJobEpisode(
      job,
      audioPath,
    );
    if (result == null) return;
    final String? output = result.outputPath;
    if (!result.exported || output == null) {
      _state._showOsd(
        videoSubtitleEpisodeStatusLabel(result, language: job.options.language),
        severity: ToastSeverity.warning,
      );
      return;
    }
    final List<AudioCue> cues = await _state._loadExternalSubtitleCues(
      output,
      bookUid,
    );
    if (!isCurrent()) return;
    if (cues.isEmpty) {
      _state._showOsd(
        t.video_subtitle_load_failed(label: p.basename(output)),
        severity: ToastSeverity.error,
      );
      return;
    }
    _webGeneratedSubtitle = (bookUid: bookUid, path: output, cues: cues);
    _webGeneratedCheckedBookUid = bookUid;
    _webSubtitleUserChosen = true;
    _installWebGeneratedTrack(select: true);
    _state._showOsd(
      t.video_subtitle_switched(label: t.web_video_track_generated),
    );
  }

  /// 重进 / 换到某一集时读回这一集的书登记的生成字幕（`subtitleSource`，由管线落点写）：
  /// 文件还在就作为生成字幕轨装上；用户这次会话里还没亲手选过轨时直接选中。每集只读一次。
  Future<void> _restoreWebGeneratedSubtitle() async {
    final String bookUid = _state._activeBookUid;
    if (_webSubtitleEpisodeUrl == null ||
        _webGeneratedCheckedBookUid == bookUid) {
      return;
    }
    _webGeneratedCheckedBookUid = bookUid;
    final VideoBookRow? row = await _state.appModel.database
        .getVideoBookByBookUid(bookUid);
    final String source;
    if (localSubtitleFileOf(row?.subtitleSource) case final String path
        when await File(path).exists()) {
      source = path;
    } else {
      return;
    }
    final List<AudioCue> cues = await _state._loadExternalSubtitleCues(
      source,
      bookUid,
    );
    if (!_state.mounted || _state._activeBookUid != bookUid || cues.isEmpty) {
      return;
    }
    _webGeneratedSubtitle = (bookUid: bookUid, path: source, cues: cues);
    _installWebGeneratedTrack(
      select: !_webSubtitleUserChosen && !_webTrackSel.subtitlesOff,
    );
  }

  /// 把这一集的生成字幕（[_webGeneratedSubtitle]）挂到当前视频 key 下（不是这一集的、还没有
  /// 视频 key 时不挂）；[select] 时钉住它（撤掉还在途的站点轨请求，免得后到的站点轨抢走）。
  void _installWebGeneratedTrack({required bool select}) {
    final ({String bookUid, String path, List<AudioCue> cues})? generated =
        _webGeneratedSubtitle;
    if (generated == null ||
        generated.bookUid != _state._activeBookUid ||
        _webTrackSel.videoKey.isEmpty) {
      return;
    }
    final String key = webVideoGeneratedTrackKey(_webTrackSel.videoKey);
    _webTrackSel.tracks[key] = WebVideoTrack(
      key: key,
      videoKey: _webTrackSel.videoKey,
      lang: kWebVideoGeneratedTrackLang,
      cues: generated.cues,
      languageCode: webVideoGeneratedSubtitleLanguage(generated.path),
    );
    if (select) {
      _webTrackSel.subtitlesOff = false;
      _webTrackSel.pendingKey = null;
      _setWebSiteImageTrackShown(false);
      _webTrackSel.pinnedKey = key;
    }
    _reselectWebTrack();
    _state._rebuild(() {});
  }

  /// 网页档里按住 Shift 悬停在站点文字上：顶层查词窗口在光标处弹出（它是独立的置顶窗口，
  /// 不受收输入的 WebView2 子窗口挡点击）。站点页面不是字幕：不暂停、不锚 cue。
  void _onWebPageLookup(WebVideoLookupRequest request) {
    if (!_state.mounted || _webPlayerMode) return;
    final String term = subtitleLookupTerm(
      request.sentence,
      request.graphemeIndex,
    );
    if (term.isEmpty) return;
    unawaited(
      GlobalLookupController.instance.lookupText(
        term,
        sentence: request.sentence,
        autoRead: false,
        // 「制卡后行为」归视频那一行（拍板台 8ldy3d8XFA）。
        hostModule: ModuleId.video,
      ),
    );
  }

  /// WebView2 持焦（登录页里点过）时截获的视频快捷键：走与键盘同一张动作表。
  void _onWebKeyToken(String token) {
    if (!_state.mounted) return;
    final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
      registry: _state.appModel.shortcutRegistry,
      token: token,
      surface: ShortcutSurface.video,
    );
    if (hit == null || hit.ranOnPopup) return;
    final ShortcutAction action = hit.action;
    // 网页档里 Esc 归站点自己（关站内弹窗 / 菜单），不当成「退一级」。
    if (action == ShortcutAction.globalBack && !_webPlayerMode) return;
    final VideoPlayerController? controller = _state._controller;
    if (controller == null) {
      if (action == ShortcutAction.globalBack) {
        _state._handleVideoEscapeAction();
      }
      return;
    }
    videoActionCallbacks(
      _state._buildVideoShortcutActions(controller),
    )[action]?.call();
  }

  /// 网页档的全屏：窗口全屏（与本地视频进全屏同一组 runner 调用），不推全屏路由——
  /// WebView2 子窗口挂在本页的平台视图上，不会跟进新路由。
  ///
  /// 进 / 退是异步的 runner 调用：切换在途时再来的请求（双击 + 快捷键、站点全屏钮连发）直接
  /// 丢弃，否则两次翻转交错会让 [_webWindowFullscreen] 与窗口真实状态反相（标志说「窗口」、窗口
  /// 却还全屏，之后每一次切换都反着来）。
  Future<void> _toggleWebWindowFullscreen() async {
    if (_webWindowFullscreenTransitioning) return;
    _webWindowFullscreenTransitioning = true;
    final bool enter = !_webWindowFullscreen;
    _state._rebuild(() => _webWindowFullscreen = enter);
    try {
      if (enter) {
        await _state._enterVideoNativeFullscreen();
      } else {
        await _state._exitVideoNativeFullscreen();
      }
    } finally {
      _webWindowFullscreenTransitioning = false;
    }
    if (_state.mounted) {
      _state._focusOwnership.reclaimAfterFrame(FocusReclaimCause.chromeToggled);
    }
  }

  /// 从全屏页换集而来的网页档新页（[VideoFushiPage.initialFullscreen]）：本地分支等就绪后压
  /// media_kit 全屏路由，但站点画面是 WebView2 子窗口、跟不进新路由（会被路由盖成黑屏）。网页档
  /// 的全屏就是窗口全屏——把认领来的原生全屏原样收作 [_webWindowFullscreen]，不再压路由，按钮、
  /// Esc 与退页都按网页档的全屏收口。
  void _adoptHandedOverFullscreenForWeb() {
    _state._initialFullscreen.settle();
    if (!_state._ownsHandedOverNativeFullscreen) return;
    _state._ownsHandedOverNativeFullscreen = false;
    _state._rebuild(() => _webWindowFullscreen = true);
  }

  /// 视频槽：站点 WebView 垫在最底层（稳定 key，有无 <video> 两种布局之间不重建）；有视频时
  /// 上面是原生 [Video]（透明底）+ 控制条，没视频 / 站点弹层打断时只在顶部留一条细返回条
  /// （[_buildWebReturnBar]，淡入淡出）、站点页面让在它下面。
  Widget _wrapWebVideoSurface(Widget video) {
    final WebVideoSession? session = _session;
    if (session == null) return video;
    final bool hasVideo = _webPlayerMode;
    // 「制卡优先」档的 WebView 是 Flutter 树里的纹理：播放器档里它不接命中测试（点击 / 滚轮 /
    // 拖动落到上面的播放器，与「画质优先」档让子窗口停收输入同义），露出站点页面时照常收输入。
    final Widget surface = WebVideoSurface(
      key: _webSurfaceKey,
      session: session,
    );
    // 站点页面让在顶部返回条下面（[WebVideoSurfaceLayers]），返回钮不压在 WebView 上——收输入
    // 的 WebView2 子窗口会先于 Flutter 吃掉落在它矩形里的点击。
    return WebVideoSurfaceLayers(
      siteFocusNode: _state._videoFocusNode,
      surface: session.underlay
          ? surface
          : IgnorePointer(ignoring: hasVideo, child: surface),
      hasVideo: hasVideo,
      video: video,
      adCover: _webAdShowing
          ? ColoredBox(
              key: const ValueKey<String>('video-web-ad-cover'),
              color: Colors.black,
              child: Center(
                child: Text(
                  t.web_video_ad_skipping,
                  style: _state._videoControlTitleStyle(),
                ),
              ),
            )
          : null,
      returnBar: _buildWebReturnBar(),
      // 露出站点页面时也要看得到短提示：播放器档的 OSD 层挂在控制条里，这里补一层。
      osd: _state._buildOsdOverlay(),
    );
  }

  /// 播放器层露出站点页面时的细返回条（[WebVideoReturnBar]）：返回（关掉本层，与返回键同一条
  /// [_state._handleBackOrExit]）、标题、「在浏览器中打开」（[_exitWebToBrowser]）。
  Widget _buildWebReturnBar() {
    final WebVideoSession? session = _session;
    return WebVideoReturnBar(
      title: _state._titleNotifier,
      onBack: () => unawaited(_state._handleBackOrExit()),
      onOpenInBrowser: session == null
          ? null
          : () => _exitWebToBrowser(
              session.mainFrameUrl.value.isNotEmpty
                  ? session.mainFrameUrl.value
                  : session.pageUrl,
            ),
    );
  }

  /// 主框架地址变了（[WebVideoSession.mainFrameUrl] 的监听者）：离开观看页就回浏览器
  /// （[webVideoLeavesPlayer]）。
  void _onWebNav() {
    final WebVideoSession? session = _session;
    if (session == null) return;
    final String url = session.mainFrameUrl.value;
    if (webVideoLeavesPlayer(url)) _exitWebToBrowser(url);
  }

  /// 关掉播放器层、在浏览器里打开 [url]：浏览器交接过来的（[VideoFushiPage.webBackToBrowser]）
  /// 把地址交回那个标签页（[WebVideoBrowserReturn]）再关页；从视频库打开的没有浏览器可回，
  /// 先落进度再把本页换成一个浏览器页。只跑一次。
  ///
  /// 这条路径是**被动**的（站点自己跳页：Netflix 片尾回 /browse、会话过期跳登录页），触发时本页
  /// 上面可能压着对话框 / 弹出菜单：先按身份把压在本页路由上面的路由弹掉（[popRoutesAbove]），
  /// 之后的 pop / pushReplacement 作用的才是本页——否则关掉的是对话框、视频页留在下面继续占着
  /// 底层合成。本页路由已不在栈里时什么都不做、也不登记回程地址（不给下一次交接留过期地址）。
  void _exitWebToBrowser(String url) {
    final Uri? target = Uri.tryParse(url);
    final ModalRoute<dynamic>? ownRoute = _state.mounted
        ? ModalRoute.of(_state.context)
        : null;
    if (ownRoute == null ||
        !ownRoute.isActive ||
        _webExitingToBrowser ||
        target == null ||
        (target.scheme != 'http' && target.scheme != 'https')) {
      return;
    }
    while (_state._dismissTopForegroundLayer()) {}
    if (!popRoutesAbove(Navigator.of(_state.context), ownRoute)) return;
    _webExitingToBrowser = true;
    if (_state.widget.webBackToBrowser) {
      WebVideoBrowserReturn.offer(target);
      _state._exitVideoPage();
      return;
    }
    unawaited(_replaceWebWithBrowser(ownRoute, target));
  }

  Future<void> _replaceWebWithBrowser(
    ModalRoute<dynamic> ownRoute,
    Uri target,
  ) async {
    await _state._controller?.flushPosition();
    if (!_state.context.mounted) return;
    final NavigatorState nav = Navigator.of(_state.context);
    // 落进度期间又弹出来的层同样先收掉；本页已被别的路径关掉就不再换。
    if (!popRoutesAbove(nav, ownRoute)) return;
    unawaited(
      nav.pushReplacement(
        fushiWebBrowserRoute(_state.context, target.toString()),
      ),
    );
  }

  /// 网页档制卡（[_state._onMineEntryImpl] 分流到这里）：**只入队**（schema v90 `web_mine_queue`），
  /// 冻结点击那一刻的 Anki 字段与锚点 cue 时间窗；之后切到可捕获的内置档逐句重放录音 +
  /// 截帧再落卡（[_runWebMineQueue]）。无锚点 cue（还没查过词 / 无字幕轨）时退回纯字段制卡。
  Future<MinePopupResult> _onWebMineEntry(Map<String, String> fields) async {
    final VideoPlayerController? controller = _state._controller;
    final AudioCue? cue =
        _state._lockedMiningCue ??
        _state._lastLookupCue ??
        controller?.currentCue;
    final VideoBookRow? row = _state._bookRow;
    if (controller == null || cue == null || row == null) {
      return _state._mineFieldsOnly(_withLookupSentence(fields));
    }
    // 区间与句子同本机播放器制卡一份实现：草稿合并、首尾留白、字幕延迟、「高级制卡」的起止
    // 偏移、聊天查词用聊天文本（BUG-6490）。
    final VideoMiningRange range = applyVideoMiningOverrides(
      _state._resolveVideoMiningRange(controller),
      MiningRequestOverrides.readFrom(fields),
    );
    final ({int startMs, int endMs}) window = _webSentenceWindow(
      controller,
      cue,
    );
    final WebVideoMineSnapshot snapshot = _webMineSnapshot(
      row: row,
      fields: fields,
      sentence:
          withVideoMiningSentence(fields, range.sentence)['sentence'] ?? '',
      cueSentence: range.cueSentence,
      subtitleTracks: range.subtitleTracks,
      speechSubtitle: _state._lookupTextSpeechSubtitle(controller, cue),
      sentenceStartMs: window.startMs,
      sentenceEndMs: window.endMs,
      clipStartMs: range.clipStartMs,
      clipEndMs: range.clipEndMs,
    );
    // 草稿已冻结进快照；popup.js 收到 queued 回包时同步归零上下文角标。
    final bool Function() sameDraft = _state._miningDraft.captureRevision();
    final bool Function() sameLookup = PopupMineTask.captureOrigin();

    // YouTube 与浏览器扩展同一条路（[mineWebVideoCueDirectOrQueue]）：按视频 id + 字幕时间窗从
    // 真实视频流裁画面与音频，点下就在后台制卡——不回放，也就没有「回放时没全屏 / 外放声音 /
    // 字幕换了语言」这些问题；裁不出来才退回队列。
    final String? youtubeId = snapshot.youtubeVideoId;
    if (youtubeId != null) {
      _state._trackBackgroundMine(
        _mineWebYoutubeCue(
          await snapshot.directPayload(youtubeId),
          () => _enqueueWebMine(snapshot),
        ),
      );
      if (sameDraft()) _state._miningDraft.clear();
      _state._showOsd(t.web_video_mine_background, icon: FushiIcons.checklist);
      return const MinePopupResult.queued();
    }
    await PopupMineTask.mediaReady();
    await _enqueueWebMine(snapshot);
    if (sameLookup() && sameDraft()) _state._miningDraft.clear();
    // 卡还没真落地：弹窗画「已加入」✓、不回查 Anki（TODO-448）。空回执会被弹窗当成失败
    // （「导出卡片失败」），用户再点一次就重复入队。
    return const MinePopupResult.queued();
  }

  /// 被查的那句放进字段（弹窗 payload 从不带句子，只写字段的制卡 / 覆盖要宿主补）。
  Map<String, String> _withLookupSentence(Map<String, String> fields) {
    final VideoPlayerController? controller = _state._controller;
    return withVideoMiningSentence(
      fields,
      _state
          ._videoMiningText(
            controller,
            _state._lockedMiningCue ??
                _state._lastLookupCue ??
                controller?.currentCue,
          )
          .sentence,
    );
  }

  /// 制卡句（含草稿里的上下文句）**未留白**的时间窗，播放器轴。
  ({int startMs, int endMs}) _webSentenceWindow(
    VideoPlayerController controller,
    AudioCue cue,
  ) {
    final AudioPlaybackRange own = AudioPlaybackRange(
      audioFileIndex: 0,
      startMs: cue.startMs,
      endMs: cue.endMs,
    );
    final AudioPlaybackRange merged =
        _state._miningDraft.composeAudioRange(own) ?? own;
    final int delayMs = controller.delayMsForCue(cue);
    return (
      startMs: miningClipTimeMs(merged.startMs, delayMs),
      endMs: miningClipTimeMs(merged.endMs, delayMs),
    );
  }

  /// 点下这一刻冻结：YouTube 直裁失败退回入队时已过了几秒，用户可能换了集 / 换了字幕轨。
  WebVideoMineSnapshot _webMineSnapshot({
    required VideoBookRow row,
    required Map<String, String> fields,
    required String sentence,
    required String? cueSentence,
    required SubtitleTrackTexts? subtitleTracks,
    required Future<bool> speechSubtitle,
    required int sentenceStartMs,
    required int sentenceEndMs,
    required int clipStartMs,
    required int clipEndMs,
  }) {
    final WebVideoPlaybackState? state = _session?.lastState;
    return WebVideoMineSnapshot(
      bookUid: _state._activeBookUid,
      videoKey: _webTrackSel.videoKey,
      href: state != null && state.href.isNotEmpty
          ? state.href
          : rootRegistry.localPathOrEmpty(row.videoPath),
      documentTitle: row.title,
      fields: fields,
      sentence: sentence,
      cueSentence: cueSentence,
      subtitleTracks: subtitleTracks,
      speechSubtitle: speechSubtitle,
      sentenceStartMs: sentenceStartMs,
      sentenceEndMs: sentenceEndMs,
      clipStartMs: clipStartMs,
      clipEndMs: clipEndMs,
    );
  }

  Future<void> _enqueueWebMine(WebVideoMineSnapshot snapshot) async {
    await snapshot.enqueueTo(_webMineQueue);
    await _state._refreshStagedMineCount();
    if (_state.mounted) {
      _state._showOsd(
        t.web_video_mine_queued(count: _state._stagedMineCount.value),
        icon: FushiIcons.checklist,
      );
    }
  }

  /// YouTube 后台制卡的结局只剩 OSD 能告诉用户（弹窗早已画了「已加入」）。直裁拿不到媒体退回
  /// 制卡队列（[enqueue] 自己报「已入队」）；与取媒体无关的失败（Anki 未配置 / 落卡失败等）
  /// 或连入队也失败则抛出，由 [_state._trackBackgroundMine] 报错并记日志。
  Future<void> _mineWebYoutubeCue(
    ImmersionMinePayload payload,
    Future<void> Function() enqueue,
  ) async {
    // 统计用发起时冻结的库与归属：直裁要等流解析 + 裁剪，落卡时可能已经换集 / 离页。
    final FushiDatabase mineDb = _state.appModel.database;
    final ({String bookKey, String title}) statIdentity =
        _state._studyStatsIdentity;
    await PopupMineTask.mediaReady();
    final RemoteMineResult? res = await mineWebVideoCueDirectOrQueue(
      mineDirect: () => _state.appModel.syncHost
          .createRemoteMiningService()
          .mineImmersion(payload),
      enqueue: enqueue,
      onFallback: (String reason) => ErrorLogService.instance.log(
        'VideoFushi.web',
        'YouTube direct mine failed, queued for replay: $reason',
      ),
    );
    if (res == null) return;
    switch (res.result) {
      case 'success':
        // 新制成功计入视频统计：与本页其它制卡（[_recordVideoMineStat]）、内置网页
        // 播放器页的直裁、队列重放落卡同一笔账——改走直裁不该让 YouTube 的卡不再计数。
        unawaited(_state._recordVideoMineStat(mineDb, statIdentity));
        _state._showMineOsd(
          t.card_exported(deck: res.deckName ?? ''),
          MineToastStatus.added,
        );
      case 'duplicate':
        _state._showMineOsd(t.card_duplicate, MineToastStatus.duplicate);
      default:
        throw StateError(res.message ?? res.detail ?? res.result);
    }
  }

  /// 顶栏常驻档位标识本体（拍板 cbKi3PN0G7-r2「要更显眼一点」）：图标 + 档位名的胶囊，一点就换到
  /// 另一档；另一档用不了（引擎不支持底层合成，「画质优先」播不了）时点开设置面板「画质增强」
  /// 页签看说明。小窗 / 沉浸锁下不画（→ null）。Apple 把它作为普通条目放进右上玻璃胶囊最前面
  /// （[_state._appleTopTrailingGroup]，不另画实心底）；M3E 见 [_webHostingTopBarButton]。
  Widget? _webHostingButton({required bool desktop}) {
    if (!_attached || _state._inMiniWindow || _state._immersiveLocked.value) {
      return null;
    }
    final WebVideoHosting current = _webHosting;
    final WebVideoHosting other = otherWebVideoMode(current);
    final bool canSwitch = _webHostingAvailable(other);
    return _state._chromeSkin.webModeChip(
      _state,
      hosting: current,
      tooltip: canSwitch
          ? t.web_video_mode_chip_tooltip(
              mode: webVideoModeTitle(current),
              other: webVideoModeTitle(other),
            )
          : t.web_video_mode_chip_tooltip_settings(
              mode: webVideoModeTitle(current),
            ),
      onPressed: () {
        _state._pokeControlsVisible();
        if (canSwitch) {
          unawaited(_switchWebHosting(other));
        } else {
          _state._showPlayerSettings(
            initialCategory: settings_dest.VideoGroup.shaders.name,
          );
        }
      },
    );
  }

  /// M3E 顶栏的档位标识：挂在右上组最前面。
  Widget? _webHostingTopBarButton({required bool desktop}) {
    final Widget? button = _webHostingButton(desktop: desktop);
    if (button == null) return null;
    return Padding(
      key: const ValueKey<String>('video_web_hosting_top_bar'),
      padding: EdgeInsetsDirectional.only(end: 8 * _state._videoUiScale),
      child: button,
    );
  }

  /// [hosting] 这一档此刻能不能用：「画质优先」要引擎支持底层合成。
  bool _webHostingAvailable(WebVideoHosting hosting) =>
      hosting == WebVideoHosting.builtin || _webQualityFirstAvailable;

  /// 换档（顶栏档位标识 / 设置面板「画质增强」页签）：按站点记下手动选择（下次默认就是它），
  /// 本页原地换成同一集的新播放器页（集 / 轨 / 位置一并带过去，[VideoFushiPage.webReturnState]）。
  /// 站点入口还没播起任何一集时没有可带的状态，新页从站点入口重开。
  Future<void> _switchWebHosting(WebVideoHosting target) async {
    if (target == _webHosting || !_webHostingAvailable(target)) return;
    final WebVideoSession? session = _session;
    final WebVideoPlaybackState? state = session?.lastState;
    final Uri? site = Uri.tryParse(
      session?.pageUrl ??
          rootRegistry.tryResolveNullable(_state._bookRow?.videoPath) ??
          '',
    );
    if (site != null && site.host.isNotEmpty) {
      await _state.appModel.prefsRepo.setPref(
        kWebVideoHostingManualBySitePrefKey,
        recordManualWebVideoHosting(
          _state.appModel.prefsRepo.getPref(
            kWebVideoHostingManualBySitePrefKey,
          ),
          webVideoSiteKey(site),
          target,
        ),
      );
    }
    await _state._controller?.flushPosition();
    if (!_state.context.mounted) return;
    // 站点入口：播起某一集后本页身份已换成那一集的书（[_bindWebEpisode]），按那本书重开；还没
    // 播起就仍从站点入口开。
    final bool episodeBound =
        _state.widget.webSite == null || _webBoundEpisodeUrl != null;
    await Navigator.of(_state.context).pushReplacement(
      adaptivePageRoute<void>(
        context: _state.context,
        builder: (_) => VideoFushiPage.neutralized(
          bookUid: episodeBound ? _state._activeBookUid : _state.widget.bookUid,
          repo: _state.widget.repo,
          webSite: episodeBound ? null : _state.widget.webSite,
          webBackToBrowser: _state.widget.webBackToBrowser,
          webReturnState: episodeBound && state != null
              ? WebMineReturnState.of(state)
              : null,
          webHosting: target,
          // 选集面板的列表上下文（拍板台 zGXhhMAglH）随换档带过去。
          playlistCollectionId: _state.widget.playlistCollectionId,
          youtubePlaylistId: _state._streamBookYoutubePlaylistId,
        ),
      ),
    );
  }

  /// 跑制卡队列：同一本书原地换成制卡重放宿主（内置网页播放器页，可捕获档），画面一就绪就自动
  /// 逐句重放落卡（[WebVideoFushiPage.autoRunMineQueue]）。[idle] = 空闲自动制卡的交接：
  /// 那边静音跑、有输入即让位，跑完换回本页（[WebVideoFushiPage.returnHostingAfterMining]）。
  Future<void> _runWebMineQueue({bool idle = false}) async {
    final WebVideoPlaybackState? state = _session?.lastState;
    await _state._controller?.flushPosition();
    if (!_state.context.mounted) return;
    await Navigator.of(_state.context).pushReplacement(
      adaptivePageRoute<void>(
        context: _state.context,
        builder: (_) => WebVideoFushiPage.neutralized(
          bookUid: _state._activeBookUid,
          repo: _state.widget.repo,
          autoRunMineQueue: true,
          // 手动 / 空闲都回到本页这一档（重放前的集 / 轨 / 位置一并带过去、再带回来）。
          returnHostingAfterMining: _webHosting,
          idleAutoMining: idle,
          mineReturnState: state == null ? null : WebMineReturnState.of(state),
          returnToBrowser: _state.widget.webBackToBrowser,
          playlistCollectionId: _state.widget.playlistCollectionId,
          youtubePlaylistId: _state._streamBookYoutubePlaylistId,
        ),
      ),
    );
  }

  /// 每拍站点状态过一次续播判定（[WebVideoResumeSeek]，一次性）。制卡重放的恢复
  /// （[_webPendingRestore]）在途时先让它：那份状态本身就带着位置。
  void _applyWebResumeSeek(WebVideoPlaybackState state) {
    final WebVideoResumeSeek? resume = _webResumeSeek;
    if (resume == null || _webPendingRestore != null) return;
    final int? seek = resume.step(state);
    if (resume.done) _webResumeSeek = null;
    final VideoPlayerController? controller = _state._controller;
    if (seek != null && controller != null) unawaited(controller.seekMs(seek));
  }

  /// 每拍站点状态到来时把 [_webPendingRestore] 对齐一次；每项动作最多首发 + 一次补发
  /// （[WebMineRestoreTracker]）。
  void _applyWebPendingRestore(WebVideoPlaybackState state) {
    final WebMineRestoreTracker? tracker = _webPendingRestore;
    if (tracker == null) return;
    final WebVideoSession? session = _session;
    if (session == null) return;
    final WebMineRestorePlan? plan = tracker.step(state, DateTime.now());
    if (plan == null) {
      _webPendingRestore = null;
      return;
    }
    final String? href = plan.navigateHref;
    if (href != null) {
      unawaited(session.loadUrl(href));
      return;
    }
    final String? text = plan.selectTextTrack;
    if (text != null) {
      if (text.isEmpty) {
        _selectWebTrack(null);
        unawaited(
          session.evaluate("window.__fushiWebVideo.selectNetflixTrack('')"),
        );
      } else {
        final WebVideoSiteTrack? track = state.siteTracks
            .where((WebVideoSiteTrack t) => t.id == text)
            .firstOrNull;
        if (track != null) _requestWebSiteTrack(track, byUser: true);
      }
    }
    final String? audio = plan.selectAudioTrack;
    final VideoPlayerController? controller = _state._controller;
    if (audio != null && controller != null) {
      final AudioTrack? track = controller.audioTracks
          .where((AudioTrack t) => t.id == audio)
          .firstOrNull;
      if (track != null) unawaited(controller.selectAudioTrack(track));
    }
    final int? seek = plan.seekMs;
    if (seek != null && controller != null) unawaited(controller.seekMs(seek));
    switch (plan.setPlaying) {
      case true:
        if (controller != null) unawaited(controller.play());
      case false:
        if (controller != null) unawaited(controller.pause());
      case null:
        break;
    }
  }

  /// 空闲判定：用户在播放器档里暂停了、队列非空、整机 2 分钟没输入 → 交接到内置档。
  void _startWebMineIdle() {
    _webMineIdle?.dispose();
    final WebMineIdleScheduler scheduler = WebMineIdleScheduler(
      canStart: () =>
          _state.mounted &&
          _attached &&
          _webPlayerMode &&
          !WebMineIdleScheduler.silentCaptureUnavailable &&
          _state._stagedMineCount.value > 0 &&
          !(_session?.lastState?.isPlaying ?? true),
      onIdle: () => unawaited(_runWebMineQueue(idle: true)),
      // 交接后本页即被替换；让位由内置档那一页负责。
      onUserActive: () {},
    );
    _webMineIdle = scheduler;
    scheduler.start();
  }

  /// dispose：归还窗口全屏租约（全屏态不随路由消失）、拆会话、归还底层合成。
  @override
  void dispose() {
    _webMineIdle?.dispose();
    _webMineIdle = null;
    if (_webWindowFullscreen) {
      _webWindowFullscreen = false;
      // 窗口全屏态不随路由消失：本页切进去的要还回去，借用来的（用户自己开的）原样留着
      // （BUG-6025，[WindowFullscreenLease]）。
      unawaited(WindowFullscreenLease.exit());
    }
    final WebVideoSession? session = _session;
    if (session != null && !session.underlay) {
      // 「制卡优先」档住在可捕获档的独立 cookie 罐：这里登录的站点会话抄回共享罐（app 内浏览器，
      // BUG-3801；与内置网页播放器页关页同一条）。「画质优先」档本来就住在共享罐里，不抄
      // （抄可捕获档只会拿它的旧值盖掉新值，BUG-4818）。
      final Uri? site = Uri.tryParse(session.pageUrl);
      if (site != null && site.host.isNotEmpty) {
        unawaited(syncWebVideoLoginToBrowser(site));
      }
    }
    session?.mainFrameUrl.removeListener(_onWebNav);
    session?.dispose();
    final Route<Object?>? transparentRoute = _webTransparentRoute;
    if (transparentRoute != null) {
      _webTransparentRoute = null;
      setFushiPageRouteTransparent(transparentRoute, false);
    }
    if (_webUnderlayHeld) {
      _webUnderlayHeld = false;
      unawaited(releaseUnderlayComposition());
    }
  }

  /// 网页档的手机字幕轨列表：与设置面板网页档轨列表同一份（[_buildWebSubtitleTrackRows]）——
  /// 已采到整轨的站点轨 / 下载的字幕，再加站点里还没采到的轨（选中后由站点下载、bridge
  /// 截下）。图片字幕只能让站点自己画（不可查词），照样可选。
  Future<List<VideoRemoteSubtitleOption>> _remoteWebSubtitleOptions() async =>
      <VideoRemoteSubtitleOption>[
        for (final WebVideoTrack track in _currentWebTracks())
          VideoRemoteSubtitleOption(
            id: videoRemoteSubtitleOptionId('web:${track.key}'),
            label: _webTrackLabel(track),
            kind: track.siteTrackId.isEmpty && !track.isLive
                ? 'external'
                : 'embedded',
            selected: track.key == _webTrackSel.activeKey,
            selectable: true,
          ),
        for (final WebVideoSiteTrack track in _unloadedWebSiteTracks())
          VideoRemoteSubtitleOption(
            id: videoRemoteSubtitleOptionId('site:${track.id}'),
            label: track.name.isEmpty ? track.lang : track.name,
            kind: track.imageBased ? 'graphic' : 'embedded',
            selected: track.imageBased && track.id == _webSiteTrackCurrent,
            selectable: true,
          ),
      ];

  /// 网页档手机选主字幕（null = 关闭）：与设置面板网页档轨行同一入口
  /// （[_selectWebTrack] / [_requestWebSiteTrack]）。
  Future<void> _selectRemoteWebSubtitleOption(String? id) async {
    if (!_state.mounted || !_attached) {
      throw const VideoRemoteException(409, 'no_video');
    }
    if (id == null) {
      _selectWebTrack(null);
      return;
    }
    for (final WebVideoTrack track in _currentWebTracks()) {
      if (videoRemoteSubtitleOptionId('web:${track.key}') == id) {
        _selectWebTrack(track.key);
        return;
      }
    }
    for (final WebVideoSiteTrack track in _unloadedWebSiteTracks()) {
      if (videoRemoteSubtitleOptionId('site:${track.id}') == id) {
        _requestWebSiteTrack(track, byUser: true);
        return;
      }
    }
    throw const VideoRemoteException(404, 'subtitle_track_missing');
  }

  /// 网页档的在线字幕：落盘后解析成 cue，作为当前站点视频的一条轨登记进 [_webTrackSel.tracks]
  /// 并选中。网页档的字幕都按「站点视频 → 轨」管（[_reselectWebTrack] 每次轨集变化按轨
  /// 重灌 controller），直接 setCues 会被下一次站点轨回报覆盖；登记成轨后设置面板网页档
  /// 轨列表同样列出它、可切回。
  Future<VideoRemoteSubtitleApply> _downloadRemoteWebOnlineSubtitle(
    VideoPlayerController controller,
    String id,
  ) async {
    final VideoRemotePlaybackBinding? binding = _state._videoRemoteBinding;
    final String identity = _state._videoRemoteIdentity(controller);
    final String path = await _state._remoteOnlineSubtitles.download(id);
    final List<AudioCue> cues = await loadVideoRemoteSubtitleFile(
      path,
      _state._activeBookUid,
    );
    return () async {
      if (!_state.mounted) throw const VideoRemoteException(409, 'no_video');
      if (binding == null ||
          !identical(_state._videoRemoteBinding, binding) ||
          !identical(_state._controller, controller) ||
          _state._videoRemoteIdentity(controller) != identity) {
        throw const VideoRemoteException(409, 'session_changed');
      }
      if (cues.isEmpty) {
        throw const VideoRemoteException(409, 'subtitle_track_unavailable');
      }
      _selectWebLocalSubtitleTrack(path, cues);
    };
  }

  /// 网页档的遥控制卡：与本页网页档制卡（[_onWebMineEntry]）同一条分流——YouTube 按视频
  /// id + 字幕时间窗从真实视频流裁音频与画面、当场出卡，裁不出来退回队列；其它站点没有可截的本地媒体，
  /// 冻结字段与时间窗进网页制卡队列，之后切到可捕获档逐句重放落卡（手机收到「已收下」）。
  Future<Map<String, Object?>> _mineRemoteWebCue(
    VideoRemoteCue cue,
    Map<String, dynamic> request,
    VideoRemoteMineSelection selection,
  ) async {
    final VideoBookRow? row = _state._bookRow;
    if (!_state.mounted || !_attached || row == null) {
      throw const VideoRemoteException(409, 'no_video');
    }
    final VideoRemoteMineRequest parsed = parseVideoRemoteMineRequest(request);
    final VideoPlayerController? controller = _state._controller;
    if (controller == null) throw const VideoRemoteException(409, 'no_video');
    // 与手机试听同一个窗（含首尾留白与调轴，BUG-3350）：服务端 YouTube 裁剪不再加留白。
    final ({int clipStartMs, int clipEndMs}) window = _state
        ._remoteVideoMiningWindow(
          controller,
          cue,
          selection.startMs,
          selection.endMs,
        );
    final int startMs = miningClipTimeMs(selection.startMs, cue.delayMs);
    final int endMs = miningClipTimeMs(selection.endMs, cue.delayMs);
    final WebVideoMineSnapshot snapshot = _webMineSnapshot(
      row: row,
      fields: parsed.fields,
      sentence: videoRemoteMineSentence(selection, parsed.sentence),
      cueSentence: selection.cueSentence,
      // 主 / 副字幕原文取手机冻结的合并区间（未 pad，换到播放器轴），与本机遥控制卡同一取法。
      subtitleTracks: controller.subtitleTrackTextsInWindow(
        windowStartMs: startMs,
        windowEndMs: endMs,
      ),
      speechSubtitle: _state._cueSpeechSubtitle(controller, null),
      sentenceStartMs: startMs,
      sentenceEndMs: endMs,
      clipStartMs: window.clipStartMs,
      clipEndMs: window.clipEndMs,
    );

    final String? youtubeId = snapshot.youtubeVideoId;
    if (youtubeId != null) {
      // 裁不出来退回队列（[mineWebVideoCueDirectOrQueue]，与本页制卡同一条分流）。
      final RemoteMineResult? res = await mineWebVideoCueDirectOrQueue(
        mineDirect: () async => _state.appModel.syncHost
            .createRemoteMiningService()
            .mineImmersion(await snapshot.directPayload(youtubeId)),
        enqueue: () => _enqueueWebMine(snapshot),
        onFallback: (String reason) => ErrorLogService.instance.log(
          'VideoFushi.web',
          'remote YouTube direct mine failed, queued for replay: $reason',
        ),
      );
      if (res != null) {
        return <String, Object?>{
          'success': res.result == 'success',
          if (res.result == 'duplicate') 'duplicate': true,
          if (res.result != 'success' && res.result != 'duplicate')
            'error': 'mining_failed',
        };
      }
    } else {
      await _enqueueWebMine(snapshot);
    }
    return <String, Object?>{
      ...const MinePopupResult.queued().toJson(),
      'success': true,
    };
  }

  // ── [_VideoPlaybackDriver]：网页档的呈现与路由 ──

  /// 会话已接上（装成页面 driver 之后恒真；之前到来的会话回调不处理）。
  bool get _attached => _session != null;

  @override
  bool get videoShowsThroughPage => true;

  @override
  bool get showsSitePage => !_webPlayerMode;

  @override
  bool get debugSitePlayerMode => _webPlayerMode;

  @override
  Widget wrapVideoSurface(Widget video) => _wrapWebVideoSurface(video);

  /// 站点画面是 WebView2 子窗口，不会跟进新推的全屏路由——只做窗口全屏，页面本身铺满。
  @override
  Future<void> toggleFullscreen(BuildContext context) =>
      _toggleWebWindowFullscreen();

  @override
  bool get inWindowFullscreen => _webWindowFullscreen;

  @override
  Future<void> leaveWindowFullscreen() async {
    if (_webWindowFullscreen) await _toggleWebWindowFullscreen();
  }

  /// 站点画面是 WebView2 子窗口，主窗缩成小窗塞不下站点布局，系统画中画也拿不到这条画面。
  @override
  bool get hasMiniWindow => false;

  @override
  Widget? hostingButton({required bool desktop}) =>
      _webHostingButton(desktop: desktop);

  @override
  Widget? hostingTopBarButton({required bool desktop}) =>
      _webHostingTopBarButton(desktop: desktop);

  /// 逐帧 / 截图 / 片段导出 / 音轨都要 libmpv 或本地媒体，判据见
  /// [videoWebBackendSupportsControlItem]。
  @override
  bool supportsControlItem(VideoControlItem item) =>
      videoWebBackendSupportsControlItem(
        item,
        hasSiteAudioTracks: _state._controller?.audioTracks.isNotEmpty ?? false,
        canCaptureFrame: _state._controller?.canCaptureFrame ?? false,
      );

  /// mpv / 弹幕都作用在 libmpv 或本地文件上，站点视频用不上；「画质增强」页签画成网页档的
  /// 档位二选一 + 本档超分（拍板 cbKi3PN0G7-r2）。
  @override
  List<settings_dest.VideoGroup> settingsGroups(
    List<settings_dest.VideoGroup> groups,
  ) => videoWebBackendSettingsGroups(groups);

  @override
  VideoWebPlaybackModeHost get playbackModeHost => VideoWebPlaybackModeHost(
    current: _webHosting,
    qualityFirstAvailable: _webQualityFirstAvailable,
    onSelectMode: (WebVideoHosting mode) => unawaited(_switchWebHosting(mode)),
    shaderTier: _webShaderTier,
    onSelectShaderTier: (VideoShaderTier tier) =>
        unawaited(_selectWebShaderTier(tier)),
  );

  @override
  Future<void> setQualityTarget(int height) async {
    await _session?.setQualityTarget(height);
  }

  /// 网页档的音轨只有站点上报了才有（目前只有 Netflix）。
  @override
  bool get offersAudioPanel =>
      _state._controller?.audioTracks.isNotEmpty ?? false;

  /// 网页档剧集没有本机文件可预热。
  @override
  bool get prewarmsEpisodeSubtitles => false;

  @override
  String frameCaptureUnavailableMessage(String fallback) =>
      _webFrameCaptureUnavailableMessage(fallback);

  @override
  String? get episodeBookUid => _webEpisodeBookUid;

  /// 剧集来自站点（Netflix metadata）或每集一本书的列表（YouTube 播放列表 / 合集），换集 =
  /// 同一个 WebView 导航到那一集的播放页；落书 / 进度 / 字幕身份由 [_onWebState] 按新地址
  /// 接上。列表里那一集不是网页站地址（合集里混着直链 / 本地文件）就照本地换集换页，新页
  /// 按它自己的地址分流。
  @override
  Future<bool> switchEpisodeInPage(
    int index, {
    required EpisodeStartIntent intent,
  }) async {
    if (_state._streamBookEpisodes &&
        !shouldOpenInWebVideoPlayer(_state._episodes[index].path)) {
      return false;
    }
    _switchWebEpisode(index, intent);
    return true;
  }

  /// 右键菜单不给音轨 / 截图 / 片段导出（硬件 DRM 画面、没有本地媒体）。
  @override
  bool get offersPlayerContextItems => false;

  /// 字幕轨由站点与它自己的导入管（[VideoWebSubtitleTrackRows]）。
  @override
  bool get offersSubtitleFiles => false;

  /// 站点视频每次 seek 都是一次站点跳转：只在松手时 seek。
  @override
  bool get seeksWhileDragging => false;

  /// 要 libmpv 的动作（逐帧 / 小窗 / 着色器对比）诚实 no-op，判据只在
  /// [videoWebBackendSupportsShortcutAction] 写一次；截图与上 / 下一章站点能服务（BUG-5417）。
  @override
  bool supportsShortcutAction(ShortcutAction action) =>
      videoWebBackendSupportsShortcutAction(action);

  /// 站点音量是 0..100 的线性刻度。
  @override
  double? miningClipGainDb({
    required bool followPlayback,
    required double? volume,
  }) => videoMiningClipGainDb(
    followPlayback: followPlayback,
    volume: volume,
    webBackend: true,
  );

  /// 网页档的「路径」是观看页 URL（`watch?v=…` 当文件名没有意义），有标题取标题（BUG-5417）。
  @override
  String screenshotSourcePathOrTitle() =>
      _state._screenshotSourceOf(title: _state._title, preferTitle: true);

  /// 生成的字幕固定占一个轨 key；导入 / 拆分出的本机字幕按文件认；站点自己的轨不是。
  @override
  Future<bool> isSpeechSubtitleTrack({required bool secondary}) {
    final String? key =
        (secondary ? _webTrackSel.secondaryKey : null) ??
        _webTrackSel.activeKey;
    if (key == webVideoGeneratedTrackKey(_webTrackSel.videoKey)) {
      return Future<bool>.value(true);
    }
    final String? path = _webLocalSubtitlePaths[key];
    return path == null
        ? Future<bool>.value(false)
        : _state._isSpeechSubtitlePath(path);
  }

  @override
  bool get namesSubtitleFilesByTitle => true;

  @override
  RemoteDiscMenuSource? get discSource => null;

  @override
  void attachPlaybackListeners(VideoPlayerController controller) {}

  @override
  Widget bufferingNoticeOverlay() => const SizedBox.shrink();

  /// 音轨 id 是站点的（每部作品各自一套），不落库 / 不进互联；站点自己会把选择带到下一集。
  /// 用户亲手选过之后不再按语言偏好替他改（P1-5）。
  @override
  Future<void> rememberAudioTrack(
    VideoPlayerController controller,
    AudioTrack track, {
    required String bookUid,
    required VideoEpisodeSession generation,
  }) async {
    _webAudioUserChosen = true;
    _state._rebuild(() => _state._currentAudioTrackId = track.id);
    _state._showOsd(
      t.video_audio_track_switched(
        label: _state._trackLabel(track.title, track.language, track.id),
      ),
    );
  }

  @override
  bool get popupMineDefersWrite =>
      _state._controller != null &&
      (_state._lastLookupCue ?? _state._controller?.currentCue) != null &&
      _state._bookRow != null;

  /// 画面归站点（硬件 DRM 截不到）、没有本地媒体源——只入队，由内置档重放落卡。
  @override
  Future<MinePopupResult> mineEntry(
    Map<String, String> fields, {
    required bool awaitLocalLanding,
  }) => _onWebMineEntry(fields);

  /// 覆盖最新那张卡：没有可裁的媒体，只覆盖字段（mixin 路径）。
  @override
  Future<MinePopupResult> updateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => _state._updateFieldsOnly(note, _withLookupSentence(fields));

  /// 没有可抽帧 / 裁音的本地媒体（dump-cache）：句子可改，音频 / 图片只能选要不要。
  @override
  Future<AdvancedMiningSections> advancedMiningSections() =>
      _state._buildWebAdvancedMiningSections();

  /// 待制卡是 web_mine_queue（等内置档重放），不是看完再制卡的暂存。
  @override
  Future<void> refreshStagedMineCount() async {
    final int pending = await _webMineQueue.pendingCount(_state._activeBookUid);
    if (_state.mounted) _state._stagedMineCount.value = pending;
  }

  /// 角标数是重放队列（留给内置档），退页不提交任何东西。
  @override
  bool get commitsStagedMinesOnExit => false;

  /// 「画质优先」档截不到帧，提示切到可截图的「制卡优先」（拍板 cbKi3PN0G7-r2）。
  @override
  String stagedMineBadge(int staged) => _webHosting == WebVideoHosting.windowed
      ? t.web_video_mode_mine_queued_switch(count: staged)
      : t.web_video_mode_mine_queued(count: staged);

  /// 切到可捕获的内置档逐句重放落卡。
  @override
  Future<void> openStagedMines() => _runWebMineQueue();

  /// 字幕轨来自站点（bridge 抓的整集轨 + DOM 采样 live 轨）+ 本机导入的轨，副字幕同样按
  /// 「站点视频 → 轨」管（[VideoWebSubtitleTrackRows]）。
  @override
  Widget subtitleTrackRows(
    BuildContext context,
    VideoPlayerController controller,
  ) => _buildWebSubtitleTrackRows(context);

  @override
  bool get canRunPageSubtitlePipeline => _canRunWebSubtitlePipeline;

  @override
  bool get pageMediaEncrypted => _session?.lastState?.encrypted ?? false;

  /// YouTube 现取的是纯音频流、没有画面（[_webSubtitleFrameInput]）。
  @override
  Future<bool> hasPageSubtitleFrameInput() async {
    final WebVideoSession? session = _session;
    return session != null && await _webSubtitleFrameInput(session) != null;
  }

  /// 先从页面取媒体地址把整集音频拉到本机，再换成本机管线面板。
  @override
  Future<WidgetBuilder?> subtitleStudioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
    bool autoFetchAudio = false,
  }) async =>
      _webSubtitleStudioPanel(controller, autoFetchAudio: autoFetchAudio);

  @override
  Future<void> openSubtitlePipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  }) => _openWebSubtitlePipeline(controller);

  /// 与手机下载的字幕同一条路，作为一条本机轨并进站点轨并选中。
  @override
  Future<void> adoptSplitSubtitle(
    VideoPlayerController controller,
    String target, {
    required bool Function() isCurrent,
  }) async {
    final List<AudioCue> cues = await _state._loadExternalSubtitleCues(
      target,
      _state._activeBookUid,
    );
    if (!isCurrent()) return;
    _selectWebLocalSubtitleTrack(target, cues);
  }

  /// 没有本机视频文件，字幕登记成站点视频的一条轨（反馈 WNUWVgsr6Q：此前遇到没有视频
  /// 文件直接早退，拖放字幕到网页档播放区静默无反应）。
  @override
  bool get acceptsSubtitleImport => true;

  @override
  Future<void> importSubtitleFile(
    VideoPlayerController controller,
    String path,
  ) async {
    await _importWebSubtitleFile(path, secondary: false);
  }

  /// 登记成站点视频的一条轨（主 / 副字幕都可），与面板「导入字幕文件」同一条链路。
  @override
  Future<String> importSubtitleFromRemote(
    _VideoPagePlaybackRemote remote,
    VideoPlayerController controller,
    String path, {
    required bool secondary,
  }) async {
    final List<_VideoOsdMessage> osd = <_VideoOsdMessage>[];
    final String? done = await remote._collectingOsd(
      osd,
      () => _importWebSubtitleFile(path, secondary: secondary),
    );
    if (done == null) {
      throw VideoRemoteFailure(
        'failed',
        _VideoPagePlaybackRemote._failureText(osd, '字幕没有导入'),
      );
    }
    return done;
  }

  /// 视频路径恒空、站内换片不一定换书（站点入口还没落书时 bookUid 不动），身份另加站点
  /// 视频 key。
  @override
  String get remoteIdentitySuffix => _webTrackSel.videoKey;

  @override
  Object? remotePrimaryTrack(VideoPlayerController controller) =>
      _webTrackSel.activeKey;

  @override
  Future<Map<String, Object?>> mineRemoteCue(
    VideoRemoteCue cue,
    Map<String, dynamic> request,
    VideoRemoteMineSelection selection,
  ) => _mineRemoteWebCue(cue, request, selection);

  @override
  Future<List<VideoRemoteSubtitleOption>> remoteSubtitleOptions() =>
      _remoteWebSubtitleOptions();

  @override
  Future<void> selectRemoteSubtitleOption(String? id) =>
      _selectRemoteWebSubtitleOption(id);

  @override
  Future<VideoRemoteSubtitleApply> downloadRemoteOnlineSubtitle(
    VideoPlayerController controller,
    String id,
  ) => _downloadRemoteWebOnlineSubtitle(controller, id);

  @override
  String? get liveChatEpisodeUrl => _webBoundEpisodeUrl;

  @override
  String? get siteHref => _session?.lastState?.href;

  @override
  int get debugVideoHeight => _session?.lastState?.videoHeight ?? 0;

  @override
  Future<String?> debugEvalJs(String js) async => _session?.evaluateRaw(js);

  @override
  WebVideoHosting? get debugWebHosting => _webHosting;

  @override
  Future<WebVideoCaptureStats?> debugWebCaptureStats() =>
      readWebVideoCaptureStats(_session?.platformViewId);
}
