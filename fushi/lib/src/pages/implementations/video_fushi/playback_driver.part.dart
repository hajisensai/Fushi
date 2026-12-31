part of '../video_fushi_page.dart';

/// 播放页按「画面从哪来」分的那一半（架构重构 H7 第二步，BUG-5839）。
///
/// [VideoPlaybackBackend] 回答「这一页在放什么来源」（断点键、字幕存哪、收藏身份……），
/// 它住在页面之外、不碰页面状态；而「视频区透明不透明、全屏是路由还是窗口、制卡从本地
/// 媒体裁还是进重放队列、字幕轨面板列什么」这些要动页面状态（setState / OSD / 控制条）
/// 的分流，原先在页面里写成几十处 `if (_backend.rendersInWebPage) … else …`。
///
/// 现在每种来源一个实现：本机播放器（libmpv）按后端再分三份——本机库书
/// [_LocalPlayerDriver]、远端流 [_RemoteStreamPlayerDriver]、流式原盘
/// [_RemoteDiscPlayerDriver]（共用 [_PlayerVideoPlaybackDriver]），网页档是
/// [_WebVideoPlaybackController]（持站点会话与网页档的全部状态）。driver 持有它对应的
/// 后端（[backend]），页面的 [_VideoFushiPageState._backend] 就是 `_driver.backend`——
/// 两者同一刻换、不会错配。页面只问 driver，不问「现在是不是网页档 / 远端流 / 原盘」；
/// 新加一种来源时每一项都要回答（抽象成员不给默认；没有远端条目的三种来源共用的回答
/// 收在 [_NoRemoteItemDriver]，按类显式混入）。
///
/// 第三步（第 6 批 h7-s3）：本机播放器 driver 按后端拆三份，页面里 `_backend.remote` /
/// `_backend.remoteDisc` 的非字幕决策与 `controller.isWebBackend` 都收进这里。
/// 第三步 2/2（h7-s4）：字幕路线（`subtitle.part.dart` / 遥控字幕命令）也由 driver 给出
/// （[subtitleRoute]，见 `subtitle_route.part.dart`），远端 host 字幕端点是后端的
/// [VideoSubtitleSourceProvider]；页面里不再有任何按后端类型的分支。
///
/// 守卫：`test/pages/video_page_backend_branching_guard_test.dart`。
abstract class _VideoPlaybackDriver {
  _VideoPlaybackDriver(this._state);

  final _VideoFushiPageState _state;

  /// 本 driver 服务的来源后端（页面的 [_VideoFushiPageState._backend]）。
  VideoPlaybackBackend get backend;

  // ── 呈现 ──

  /// 视频区透明：画面在 Flutter 下面（站点 WebView2 子窗口从透明像素处透出来），页底与
  /// 画面槽都不能垫不透明底色。
  bool get videoShowsThroughPage;

  /// 此刻露出的是站点页面本身（登录 / 选人 / 站内弹层），不是播放器：顶栏实色、播放器
  /// 控件不挂。
  bool get showsSitePage;

  /// 测试钩子 [VideoFushiTestHooks.debugWebHasVideo]：网页档已进播放器档。
  bool get debugSitePlayerMode;

  /// 视频槽外面再包的一层（网页档：站点 WebView 垫在最底层）。
  Widget wrapVideoSurface(Widget video);

  /// 切全屏：本机播放器推 / 退全屏路由，网页档是窗口全屏（子窗口跟不进新路由）。
  Future<void> toggleFullscreen(BuildContext context);

  /// 正处在没有全屏路由的窗口全屏里（网页档）。
  bool get inWindowFullscreen;

  /// 退出窗口全屏（退页 / Esc 一级）；不在窗口全屏时什么都不做。
  Future<void> leaveWindowFullscreen();

  /// 有没有小窗（桌面小窗 / 系统画中画）：网页档没有。
  bool get hasMiniWindow;

  /// 档位标识（网页档「画质优先 / 制卡优先」）：Apple 底栏条目、M3E 顶栏条目；没有为 null。
  Widget? hostingButton({required bool desktop});
  Widget? hostingTopBarButton({required bool desktop});

  // ── 控制条 / 设置 ──

  /// 控制条里 [item] 这个按钮这一来源能不能服务。
  bool supportsControlItem(VideoControlItem item);

  /// 设置面板的分组（网页档去掉只对 libmpv / 本地文件成立的分组）。
  List<settings_dest.VideoGroup> settingsGroups(
    List<settings_dest.VideoGroup> groups,
  );

  /// 设置面板「画质增强」页签的网页档档位宿主；没有为 null。
  VideoWebPlaybackModeHost? get playbackModeHost;

  /// YouTube 画质目标改了：网页档当场让站点换档。
  Future<void> setQualityTarget(int height);

  /// 侧栏有没有「音频」页签。
  bool get offersAudioPanel;

  /// 右键菜单里要 libmpv 帧 / 本地媒体的条目（音轨、截图、片段导出）给不给。
  bool get offersPlayerContextItems;

  /// 字幕工作台给不给「在线搜索字幕」「导入字幕文件」。
  bool get offersSubtitleFiles;

  // ── 输入 ──

  /// 拖动进度条时边拖边 seek（网页档每次 seek 都是一次站点导航，只在松手时 seek）。
  bool get seeksWhileDragging;

  /// 快捷键 [action] 这一来源能不能服务；不能的诚实 no-op。
  bool supportsShortcutAction(ShortcutAction action);

  /// 换集前能不能预热下一集的内嵌字幕（要本机文件）。
  bool get prewarmsEpisodeSubtitles;

  /// 截不到帧时给用户的说明（[fallback] 是调用方的通用说法）。
  String frameCaptureUnavailableMessage(String fallback);

  /// 网页档里播起的那一集落成的书；null = 仍是打开时那本。
  String? get episodeBookUid;

  // ── 换集 ──

  /// 第 [index] 集能在本页原地换（网页档：同一个 WebView 导航过去；远端流的单条目多集：
  /// 按 host 集序号重新取流）就换并回 true；回 false 由页面照常换页。
  Future<bool> switchEpisodeInPage(
    int index, {
    required EpisodeStartIntent intent,
  });

  /// 多集共用同一个条目身份（远端单条目多集：收藏 / 制卡按集下标区分）；否则每集是
  /// 独立的书，书 uid 已定位到集。
  bool get episodesShareOneEntry;

  /// 收藏 [favorite] 落在本条目的另一集上：能在本页原地开那一集就开、回 true。
  /// 开那一集会起播（远端单条目多集走 `_openRemoteFavoriteEpisode`），所以带标记：
  /// 经这个接口的调用是登记过的出声调用点（`fushi_playback_play_sites`）。
  @startsPlayback
  Future<bool> openFavoriteEpisodeInPage(FavoriteSentence favorite);

  /// 测试钩子：本页原地开第 [index] 集（只有远端流能这样开）。
  Future<void> debugOpenEpisode(int index);

  /// 同一集按 [positionMs] 重新取流（换线路 / 换档 / 断流恢复）；没有可重取的流回 false。
  /// [silentRecovery] 为 true 时走无感热恢复：不弹居中切换遮罩，尽量复用当前字幕与页面状态。
  Future<bool> reloadStream(
    VideoEpisodeSession session, {
    required int positionMs,
    bool silentRecovery = false,
  });

  // ── 起播 ──

  /// 流式原盘的盘源（交给 [VideoPlayerController.load]）；不是原盘会话为 null。
  RemoteDiscMenuSource? get discSource;

  /// 按卡片来源链接的指纹核验字节（远端字节在 host 上，回跳前已由 host 核验过）。
  bool get verifiesSourceFingerprint;

  /// [session] 这条流需要杜比视界重整形提示。
  bool requiresDolbyVisionReshape(VideoEpisodeSession session);

  /// 载入后按来源挂的播放器监听（远端流：暂停 / 继续即时上报；原盘：反复缓冲提示）。
  void attachPlaybackListeners(VideoPlayerController controller);

  /// 这集没记住过副字幕时按语言偏好挑一条本地可选源挂上。
  bool get appliesDefaultSecondarySubtitle;

  /// 进度条悬停缩略图能从视频文件取帧。
  bool get grabsThumbnailsFromFile;

  /// 识别主题曲区间（要可解码的本机文件）。
  bool get detectsThemeSongs;

  /// 资源缺失时能修库行（删除条目 / 重新指定文件）。
  bool get offersLibraryRepair;

  /// 画面字节是本机文件（遥控对轴 / 片段导出这类按本机文件做的命令能服务）。
  bool get hasDeviceVideoFile;

  /// 遥控在线字幕检索 / 下载按哪个本机视频对齐内嵌轨；没有本机文件为 null。
  String? get onlineSubtitleVideoPath;

  /// 原盘反复缓冲提示条（不是原盘会话时是空占位）。
  Widget bufferingNoticeOverlay();

  // ── 身份 / 标题 ──

  /// 来源给的标题（加载 / 失败页在本页还没标题时用）；没有为 null。
  String? get sourceTitle;

  /// 来源上的条目 id（媒体追踪完结上报、弹幕指纹、host 裁音频段）；没有为 null。
  String? get sourceItemId;

  /// 弹幕手动匹配的初始关键词（本页没有本机路径时）。
  String get danmakuMatchKeyword;

  /// 外部链接接管本页时登记的视频书 uid（调用方交进来的远端条目没有本机书，为 null）。
  String? get externalNavigationVideoUid;

  /// 截图文件名的来源（路径取文件名主干，或标题）。
  String screenshotSourcePathOrTitle();

  // ── 播放选择 ──

  /// 记下音轨 / 主字幕调轴 / 副字幕调轴（远端流：按远端 uid 落带戳偏好并上报 host；其余：
  /// 合集写系列级、单视频写逐条设置）。
  Future<void> saveAudioTrack(String trackId, _PlaybackChoiceKey key);
  Future<void> savePrimaryDelay(int delayMs, _PlaybackChoiceKey key);
  Future<void> saveSecondaryDelay(int? delayMs, _PlaybackChoiceKey key);

  // ── 音轨 ──

  /// 选中音轨之后的记忆与提示（本机播放器：落库 / 上报 host；网页档：音轨 id 是站点的，
  /// 只记「用户亲手选过」）。
  Future<void> rememberAudioTrack(
    VideoPlayerController controller,
    AudioTrack track, {
    required String bookUid,
    required VideoEpisodeSession generation,
  });

  // ── 制卡 ──

  /// 本次新建只暂存，跳过写卡前的本机权限和去向选择。
  bool get popupMineDefersWrite;

  /// 查词弹窗 / 遥控「制卡」。
  Future<MinePopupResult> mineEntry(
    Map<String, String> fields, {
    required bool awaitLocalLanding,
  });

  /// 覆盖最新那张卡。
  Future<MinePopupResult> updateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  );

  /// 高级制卡分区（要可抽帧 / 裁音的本地媒体）。
  Future<AdvancedMiningSections> advancedMiningSections();

  /// 句子音频跟随播放音量的增益（[volume] 是播放器此刻的音量刻度）。
  double? miningClipGainDb({
    required bool followPlayback,
    required double? volume,
  });

  /// 刷新待制卡角标数。
  Future<void> refreshStagedMineCount();

  /// 退页时把待制卡写入（网页档的角标是重放队列，留给内置档，不提交）。
  bool get commitsStagedMinesOnExit;

  /// 待制卡角标上的说明。
  String stagedMineBadge(int staged);

  /// 点角标：本机播放器打开待制卡队列，网页档切到可捕获档逐句重放落卡。
  Future<void> openStagedMines();

  // ── 字幕 ──

  /// 设置面板的字幕轨行。
  Widget subtitleTrackRows(
    BuildContext context,
    VideoPlayerController controller,
  );

  /// 本页能跑网页档字幕生成管线（先从页面取媒体地址拉整集音频）。
  bool get canRunPageSubtitlePipeline;

  /// 页面上的主视频是 EME 加密流（DRM）：音频客观拉不出来，字幕生成管线永远跑不了。
  /// 只有网页档知道（页面快照的 `encrypted`）；本机 / 远端流恒 false。
  bool get pageMediaEncrypted;

  /// 网页档的生成管线能从页面拿到带画面的媒体地址（「参考画面」可用）。
  Future<bool> hasPageSubtitleFrameInput();

  /// 字幕工作台「生成字幕」嵌进来的选项面板。[autoFetchAudio]：要先拉整集音频的面板
  /// （在线流 / 网页档）打开即开拉，不等用户点（[_VideoSubtitle._openSubtitleStudio]）。
  Future<WidgetBuilder?> subtitleStudioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
    bool autoFetchAudio = false,
  });

  /// 打开字幕生成管线（[session] 是发起时那一程）。
  Future<void> openSubtitlePipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  });

  /// 生成的字幕文件以什么为档名：网页档 / 远端用片名，本机用视频文件名。
  bool get namesSubtitleFilesByTitle;

  /// 主字幕（[secondary] = 副字幕）现在选着的那条是不是语音识别生成的，制卡据此打标签。
  /// 选中的是哪条在返回前同步读完。
  Future<bool> isSpeechSubtitleTrack({required bool secondary});

  /// 字幕路线（H7 第三步 2/2）：挑哪一套例程去拿 / 应用字幕——本机库书、原盘会话、网页档
  /// 走 [_LibrarySubtitleRoute]，远端流走 [_RemoteSubtitleRoute]（经后端的字幕来源端点）。
  _VideoSubtitleRoute get subtitleRoute;

  /// [session] 这一程在互联 host 上的定位（host 裁音频、收字幕、跑管线、导出片段的端点）；
  /// 来源不是互联 host 上的视频时 null。
  InterconnectHostVideoTarget? hostVideoTargetOf(VideoEpisodeSession session);

  /// 拆出来的日文字幕 [target] 落盘后接进播放器。
  Future<void> adoptSplitSubtitle(
    VideoPlayerController controller,
    String target, {
    required bool Function() isCurrent,
  });

  /// 拖放 / 面板导入外挂字幕在这一来源上有地方挂（本机要有视频文件）。
  bool get acceptsSubtitleImport;

  /// 导入外挂字幕文件 [path]（主字幕）。
  Future<void> importSubtitleFile(
    VideoPlayerController controller,
    String path,
  );

  /// 桌面控制通道 `video sub-import`：导入字幕并回结果说明。
  Future<String> importSubtitleFromRemote(
    _VideoPagePlaybackRemote remote,
    VideoPlayerController controller,
    String path, {
    required bool secondary,
  });

  // ── 片段导出 ──

  /// 片段导出的源身份（起点与终点必须落在同一个源上）；null = 要先下载到本机。
  String? get clipExportSourceKey;

  /// 标起点前确认来源能导出（远端问 host 认不认端点，不认当场说明）。
  Future<bool> confirmClipExportSupported();

  /// 导出默认文件名取自哪（[startPath] 是起点时的源身份）。
  String clipExportNameSource(String startPath);

  /// 导出 [startPath] 上 `startMs..endMs` 这一段到 [outputPath]。
  Future<VideoClipExportResult> exportClip({
    required VideoPlayerController controller,
    required String startPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    required int? audioStreamIndex,
    required int? audioStreamCount,
  });

  // ── 手机遥控 ──

  /// 遥控会话身份里按来源追加的那一段（网页档：站点视频 key）。
  String get remoteIdentitySuffix;

  /// 遥控状态里的主字幕轨。
  Object? remotePrimaryTrack(VideoPlayerController controller);

  Future<Map<String, Object?>> mineRemoteCue(
    VideoRemoteCue cue,
    Map<String, dynamic> request,
    VideoRemoteMineSelection selection,
  );

  Future<List<VideoRemoteSubtitleOption>> remoteSubtitleOptions();

  Future<void> selectRemoteSubtitleOption(String? id);

  Future<VideoRemoteSubtitleApply> downloadRemoteOnlineSubtitle(
    VideoPlayerController controller,
    String id,
  );

  // ── 直播聊天 ──

  /// 已落书、站点此刻仍在播的那一集地址与站点当前地址（网页档）。
  String? get liveChatEpisodeUrl;
  String? get siteHref;

  // ── 测试钩子 ──

  int get debugVideoHeight;
  Future<String?> debugEvalJs(String js);

  /// 网页档当前的播放方式（「制卡优先」/「画质优先」）；播放器档为 null。
  WebVideoHosting? get debugWebHosting;

  /// 「制卡优先」档截取链路体检（BUG-5893）；播放器档为 null。
  Future<WebVideoCaptureStats?> debugWebCaptureStats();

  /// 退页收尾本 driver 持有的资源。
  void dispose();
}

/// 播放选择（音轨 / 调轴）落点的键，在切换那一刻捕获（卡片片段回看中暂存、继续观看时
/// 补存，BUG-3490）：[progressUid] 是这一集的进度键 uid（远端：成员 id），[bookUid] 是
/// 本页的书，[collectionId] 是合集（有则写系列级）。
typedef _PlaybackChoiceKey = ({
  String progressUid,
  String bookUid,
  int? collectionId,
});

/// 没有远端条目的来源（本机库书、流式原盘会话、网页档）共用的回答：身份是本页的书
/// uid，播放选择写库行 / 系列级，片段导出 / 缩略图 / 主题曲按本机路径判（路径不是本机
/// 文件时各入口自己的路径判据兜住），没有来源条目 id，也没有在本页原地重新取流这回事。
mixin _NoRemoteItemDriver on _VideoPlaybackDriver {
  @override
  bool get episodesShareOneEntry => false;

  @override
  _VideoSubtitleRoute get subtitleRoute => _LibrarySubtitleRoute(_state);

  @override
  InterconnectHostVideoTarget? hostVideoTargetOf(VideoEpisodeSession session) =>
      null;

  @override
  Future<bool> openFavoriteEpisodeInPage(FavoriteSentence favorite) async =>
      false;

  @override
  Future<void> debugOpenEpisode(int index) =>
      throw StateError('only a remote stream opens episodes in page');

  @override
  Future<bool> reloadStream(
    VideoEpisodeSession session, {
    required int positionMs,
    bool silentRecovery = false,
  }) async => false;

  @override
  bool get verifiesSourceFingerprint => true;

  @override
  bool requiresDolbyVisionReshape(VideoEpisodeSession session) => false;

  @override
  bool get appliesDefaultSecondarySubtitle => true;

  @override
  bool get grabsThumbnailsFromFile => true;

  @override
  bool get detectsThemeSongs => true;

  @override
  bool get offersLibraryRepair => true;

  @override
  bool get hasDeviceVideoFile => true;

  @override
  String? get onlineSubtitleVideoPath => _state._currentVideoPath;

  @override
  String? get sourceTitle => null;

  @override
  String? get sourceItemId => null;

  @override
  String get danmakuMatchKeyword => '';

  @override
  String? get externalNavigationVideoUid => _state._activeBookUid;

  @override
  Future<void> saveAudioTrack(String trackId, _PlaybackChoiceKey key) =>
      _state._saveLibraryAudioTrack(trackId, key);

  @override
  Future<void> savePrimaryDelay(int delayMs, _PlaybackChoiceKey key) =>
      _state._saveLibraryPrimaryDelay(delayMs, key);

  @override
  Future<void> saveSecondaryDelay(int? delayMs, _PlaybackChoiceKey key) =>
      _state._saveLibrarySecondaryDelay(delayMs, key);

  @override
  String? get clipExportSourceKey => _state._currentVideoPath;

  @override
  Future<bool> confirmClipExportSupported() async => true;

  @override
  String clipExportNameSource(String startPath) => startPath;

  @override
  Future<VideoClipExportResult> exportClip({
    required VideoPlayerController controller,
    required String startPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    required int? audioStreamIndex,
    required int? audioStreamCount,
  }) => _state._exportClipFile(
    controller: controller,
    inputPath: startPath,
    startMs: startMs,
    endMs: endMs,
    outputPath: outputPath,
    audioStreamIndex: audioStreamIndex,
    audioStreamCount: audioStreamCount,
  );
}

/// 本机播放器（libmpv）的画面：本地文件、远端流、流式原盘三份共用的呈现与路由。按后端
/// 不同的回答在三个子类（[_LocalPlayerDriver] / [_RemoteStreamPlayerDriver] /
/// [_RemoteDiscPlayerDriver]）。
abstract final class _PlayerVideoPlaybackDriver extends _VideoPlaybackDriver {
  _PlayerVideoPlaybackDriver(super._state);

  /// 双语字幕拆成上下两行显示时没有单独选副字幕：副字幕那行就出自主字幕那一份。
  @override
  Future<bool> isSpeechSubtitleTrack({required bool secondary}) =>
      _state._isSpeechSubtitleSource(
        (secondary ? _state._currentSecondarySubtitleSource : null) ??
            _state._currentSubtitleSource,
      );

  @override
  bool get videoShowsThroughPage => false;

  @override
  bool get showsSitePage => false;

  @override
  bool get debugSitePlayerMode => false;

  @override
  Widget wrapVideoSurface(Widget video) => video;

  @override
  Future<void> toggleFullscreen(BuildContext context) => isFullscreen(context)
      ? _state._exitVideoFullscreen(context)
      : _state._pushNeutralizedVideoFullscreen(context);

  @override
  bool get inWindowFullscreen => false;

  @override
  Future<void> leaveWindowFullscreen() async {}

  @override
  bool get hasMiniWindow => true;

  @override
  Widget? hostingButton({required bool desktop}) => null;

  @override
  Widget? hostingTopBarButton({required bool desktop}) => null;

  @override
  bool supportsControlItem(VideoControlItem item) => true;

  @override
  List<settings_dest.VideoGroup> settingsGroups(
    List<settings_dest.VideoGroup> groups,
  ) => groups;

  @override
  VideoWebPlaybackModeHost? get playbackModeHost => null;

  @override
  Future<void> setQualityTarget(int height) async {}

  @override
  bool get offersAudioPanel => true;

  @override
  bool get offersPlayerContextItems => true;

  @override
  bool get offersSubtitleFiles => true;

  @override
  bool get seeksWhileDragging => true;

  @override
  bool supportsShortcutAction(ShortcutAction action) => true;

  @override
  bool get prewarmsEpisodeSubtitles => true;

  @override
  String frameCaptureUnavailableMessage(String fallback) => fallback;

  @override
  String? get episodeBookUid => null;

  @override
  Future<void> rememberAudioTrack(
    VideoPlayerController controller,
    AudioTrack track, {
    required String bookUid,
    required VideoEpisodeSession generation,
  }) => _state._persistAudioTrackChoice(
    track,
    bookUid: bookUid,
    generation: generation,
  );

  @override
  bool get popupMineDefersWrite =>
      resolveVideoMineDispatch(
        preferred: _state._prefs.videoOnlineMiningMode,
        mediaSource: _state._controller?.miningSource,
        overwrite: false,
        sourceReview: _state._sourceReviewSession != null,
        awaitLocalLanding: false,
      ) ==
      VideoMineDispatch.deferred;

  @override
  Future<MinePopupResult> mineEntry(
    Map<String, String> fields, {
    required bool awaitLocalLanding,
  }) =>
      _state._mineFromPlayerMedia(fields, awaitLocalLanding: awaitLocalLanding);

  @override
  Future<MinePopupResult> updateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => _state._updateFromPlayerMedia(note, fields);

  @override
  Future<AdvancedMiningSections> advancedMiningSections() =>
      _state._buildAdvancedMiningSectionsImpl();

  /// libmpv 的音量刻度（0..volumeMax，按 mpv 立方曲线）。
  @override
  double? miningClipGainDb({
    required bool followPlayback,
    required double? volume,
  }) => videoMiningClipGainDb(
    followPlayback: followPlayback,
    volume: volume,
    webBackend: false,
  );

  @override
  Future<void> refreshStagedMineCount() =>
      _state._refreshPlayerStagedMineCount();

  @override
  bool get commitsStagedMinesOnExit => true;

  @override
  String stagedMineBadge(int staged) => t.video_mine_queue_badge(count: staged);

  @override
  Future<void> openStagedMines() => _state._openVideoMineQueue();

  @override
  Widget subtitleTrackRows(
    BuildContext context,
    VideoPlayerController controller,
  ) => _state._buildPlayerSubtitleTrackRows(context, controller);

  @override
  bool get canRunPageSubtitlePipeline => false;

  @override
  bool get pageMediaEncrypted => false;

  @override
  Future<bool> hasPageSubtitleFrameInput() async => false;

  @override
  Future<WidgetBuilder?> subtitleStudioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
    bool autoFetchAudio = false,
  }) => subtitleRoute.studioPanel(
    controller,
    inApp: inApp,
    autoFetchAudio: autoFetchAudio,
  );

  @override
  Future<void> openSubtitlePipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  }) => subtitleRoute.openPipeline(controller, session: session, inApp: inApp);

  @override
  Future<void> adoptSplitSubtitle(
    VideoPlayerController controller,
    String target, {
    required bool Function() isCurrent,
  }) => _state._adoptSplitSubtitleIntoPlayer(
    controller,
    target,
    isCurrent: isCurrent,
  );

  @override
  bool get acceptsSubtitleImport => _state._currentVideoPath != null;

  @override
  Future<void> importSubtitleFile(
    VideoPlayerController controller,
    String path,
  ) => _state._importExternalSubtitleInner(controller, path);

  @override
  Future<String> importSubtitleFromRemote(
    _VideoPagePlaybackRemote remote,
    VideoPlayerController controller,
    String path, {
    required bool secondary,
  }) =>
      remote._importSubtitleIntoPlayer(controller, path, secondary: secondary);

  @override
  String get remoteIdentitySuffix => '';

  @override
  Object? remotePrimaryTrack(VideoPlayerController controller) =>
      controller.activeSubtitleTrackId;

  @override
  Future<Map<String, Object?>> mineRemoteCue(
    VideoRemoteCue cue,
    Map<String, dynamic> request,
    VideoRemoteMineSelection selection,
  ) => _state._mineRemoteVideoCue(cue, request, selection);

  @override
  Future<List<VideoRemoteSubtitleOption>> remoteSubtitleOptions() =>
      _state._remoteSubtitleOptions();

  @override
  Future<void> selectRemoteSubtitleOption(String? id) =>
      _state._selectRemoteSubtitleOption(id);

  @override
  Future<VideoRemoteSubtitleApply> downloadRemoteOnlineSubtitle(
    VideoPlayerController controller,
    String id,
  ) => _state._downloadRemoteOnlineSubtitle(controller, id);

  @override
  String? get liveChatEpisodeUrl => null;

  @override
  String? get siteHref => null;

  @override
  int get debugVideoHeight => 0;

  @override
  Future<String?> debugEvalJs(String js) async => null;

  @override
  WebVideoHosting? get debugWebHosting => null;

  @override
  Future<WebVideoCaptureStats?> debugWebCaptureStats() async => null;

  @override
  void dispose() {}
}

/// 本机库书（本地文件 / 每集一本书的列表）。换集是换页（新页按兄弟集的书起播）。
final class _LocalPlayerDriver extends _PlayerVideoPlaybackDriver
    with _NoRemoteItemDriver {
  _LocalPlayerDriver(super._state);

  @override
  final LocalVideoPlaybackBackend backend = const LocalVideoPlaybackBackend();

  @override
  Future<bool> switchEpisodeInPage(
    int index, {
    required EpisodeStartIntent intent,
  }) async => false;

  @override
  bool get namesSubtitleFilesByTitle => false;

  @override
  RemoteDiscMenuSource? get discSource => null;

  @override
  void attachPlaybackListeners(VideoPlayerController controller) {}

  @override
  Widget bufferingNoticeOverlay() => const SizedBox.shrink();

  @override
  String screenshotSourcePathOrTitle() =>
      _state._screenshotSourceOf(title: _state._title, preferTitle: false);
}

/// 流式原盘会话：盘在已配对 host 上，libmpv 经 HTTP 读它；本机没有这张盘的库行。按集的
/// 原盘标题由盘菜单在本页导航，不按集取流。
final class _RemoteDiscPlayerDriver extends _PlayerVideoPlaybackDriver
    with _NoRemoteItemDriver {
  _RemoteDiscPlayerDriver(super._state, this.backend);

  @override
  final RemoteDiscVideoPlaybackBackend backend;

  @override
  Future<bool> switchEpisodeInPage(
    int index, {
    required EpisodeStartIntent intent,
  }) async => false;

  @override
  bool get namesSubtitleFilesByTitle => false;

  @override
  RemoteDiscMenuSource get discSource => backend.disc;

  /// 经网络读盘会反复缓冲：喂给 [RemoteDiscBufferingMonitor]，必要时提示下载到本机。
  @override
  void attachPlaybackListeners(VideoPlayerController controller) {
    controller.addListener(_state._onRemoteDiscBufferingChanged);
  }

  @override
  Widget bufferingNoticeOverlay() =>
      _state._buildRemoteDiscBufferingNoticeOverlay(backend.disc);

  @override
  String screenshotSourcePathOrTitle() =>
      _state._screenshotSourceOf(title: _state._title, preferTitle: false);
}

/// 远端流（互联 host、媒体服务器、书架流媒体书、在线视频源）：字节在来源上，本机没有
/// 文件；身份是来源上的条目 id，播放选择落本机偏好并上报来源。
final class _RemoteStreamPlayerDriver extends _PlayerVideoPlaybackDriver {
  _RemoteStreamPlayerDriver(super._state, this.backend);

  @override
  final RemoteVideoPlaybackBackend backend;

  @override
  late final _RemoteSubtitleRoute subtitleRoute = _RemoteSubtitleRoute(
    _state,
    backend,
  );

  @override
  InterconnectHostVideoTarget? hostVideoTargetOf(VideoEpisodeSession session) =>
      backend.subtitleSources.hostTarget(session.identity);

  /// 单条目多集（host 一个 id、按集序号取流）：本页按集重新取流；每集一本流媒体书的
  /// 列表（[_VideoFushiPageState._streamBookEpisodes]）和本地合集一样换页。
  @override
  Future<bool> switchEpisodeInPage(
    int index, {
    required EpisodeStartIntent intent,
  }) async {
    if (_state._streamBookEpisodes) return false;
    await _state._switchRemoteEpisodeInPage(backend, index, intent: intent);
    return true;
  }

  @override
  bool get episodesShareOneEntry => !_state._streamBookEpisodes;

  @override
  Future<bool> openFavoriteEpisodeInPage(FavoriteSentence favorite) async {
    await _state._openRemoteFavoriteEpisode(backend, favorite);
    return true;
  }

  @override
  Future<void> debugOpenEpisode(int index) => _state._openRemoteEpisode(
    backend,
    index,
    startIntent: EpisodeStartIntent.listSelect,
    exit: _state._remoteEpisodeExit(backend),
  );

  @override
  Future<bool> reloadStream(
    VideoEpisodeSession session, {
    required int positionMs,
    bool silentRecovery = false,
  }) async {
    await _state._loadRemoteStream(
      backend,
      session,
      // 必须是 explicitCue，否则 near-end 判据会把「快看完时换档 / 换线路」直接
      // 归零回片头。
      startIntent: EpisodeStartIntent.explicitCue,
      initialPositionMsOverride: positionMs,
      silentRecovery: silentRecovery,
    );
    return true;
  }

  /// 生成的字幕文件以片名为档名（本机没有视频文件名可借）。
  @override
  bool get namesSubtitleFilesByTitle => true;

  @override
  RemoteDiscMenuSource? get discSource => null;

  /// 远端字节在 host 上，本机没有文件可比指纹：回跳前已由 host 对原文件算指纹核验过
  /// （见 card_source_router 的 resolveRemoteCardSourceVideo）。
  @override
  bool get verifiesSourceFingerprint => false;

  @override
  bool requiresDolbyVisionReshape(VideoEpisodeSession session) =>
      session.state.remoteSourceRequiresDolbyVisionReshape;

  /// 播放态翻转即时上报暂停 / 继续。
  @override
  void attachPlaybackListeners(VideoPlayerController controller) {
    controller.addListener(_state._syncRemotePlaybackPausedState);
  }

  /// 远端的副字幕默认只来自记住的选择（没有本地可选源可按偏好挑）。
  @override
  bool get appliesDefaultSecondarySubtitle => false;

  @override
  bool get grabsThumbnailsFromFile => false;

  @override
  bool get detectsThemeSongs => false;

  @override
  bool get offersLibraryRepair => false;

  @override
  bool get hasDeviceVideoFile => false;

  @override
  String? get onlineSubtitleVideoPath => null;

  @override
  Widget bufferingNoticeOverlay() => const SizedBox.shrink();

  @override
  String? get sourceTitle => backend.info.title;

  @override
  String? get sourceItemId => backend.info.id;

  /// 流播没有本地路径：用 host 下发的文件名（旧 host 没有就用标题——标题不是文件名，
  /// 不去「扩展名」）。
  @override
  String get danmakuMatchKeyword {
    final RemoteVideoInfo info = backend.info;
    final String? fileName = info.fileName;
    return fileName != null && fileName.isNotEmpty
        ? p.basenameWithoutExtension(fileName)
        : info.title;
  }

  /// 调用方交进来的条目（互联 host / 媒体服务器浏览器 / 收藏跳转）没有本机书。
  @override
  String? get externalNavigationVideoUid =>
      backend.handedOverInfo == null ? _state._activeBookUid : null;

  @override
  String screenshotSourcePathOrTitle() => _state._screenshotSourceOf(
    title: _state._title ?? backend.handedOverInfo?.title,
    preferTitle: false,
  );

  @override
  Future<void> saveAudioTrack(String trackId, _PlaybackChoiceKey key) =>
      _state._saveRemoteAudioTrack(trackId, key.progressUid);

  @override
  Future<void> savePrimaryDelay(int delayMs, _PlaybackChoiceKey key) =>
      _state._saveRemotePrimaryDelay(delayMs, key.progressUid);

  @override
  Future<void> saveSecondaryDelay(int? delayMs, _PlaybackChoiceKey key) =>
      _state._saveRemoteSecondaryDelay(delayMs, key.progressUid);

  /// 互联 host：`host 视频 id + host 集下标`；其它远端（媒体服务器 / 在线源 / 直链，没有
  /// host 端裁切）为 null，入口据此要求先下载到本机。
  @override
  String? get clipExportSourceKey => _state._remoteClipExportSourceKey();

  @override
  Future<bool> confirmClipExportSupported() =>
      _state._remoteHostSupportsClipExport();

  /// 远端没有本机路径：用作品标题当文件名主干（扩展名随后恒换成 .mp4）。
  @override
  String clipExportNameSource(String startPath) => '${backend.info.title}.mp4';

  @override
  Future<VideoClipExportResult> exportClip({
    required VideoPlayerController controller,
    required String startPath,
    required int startMs,
    required int endMs,
    required String outputPath,
    required int? audioStreamIndex,
    required int? audioStreamCount,
  }) => _state._exportRemoteClipFile(
    controller: controller,
    startMs: startMs,
    endMs: endMs,
    outputPath: outputPath,
    audioStreamIndex: audioStreamIndex,
    audioStreamCount: audioStreamCount,
  );
}
