part of '../video_fushi_page.dart';

/// 播放页按「画面从哪来」分的那一半（架构重构 H7 第二步，BUG-5839）。
///
/// [VideoPlaybackBackend] 回答「这一页在放什么来源」（断点键、字幕存哪、收藏身份……），
/// 它住在页面之外、不碰页面状态；而「视频区透明不透明、全屏是路由还是窗口、制卡从本地
/// 媒体裁还是进重放队列、字幕轨面板列什么」这些要动页面状态（setState / OSD / 控制条）
/// 的分流，原先在页面里写成几十处 `if (_backend.rendersInWebPage) … else …`。
///
/// 现在每种画面来源一个实现：本机播放器（libmpv：本地 / 远端流 / 流式原盘）是
/// [_PlayerVideoPlaybackDriver]，网页档是 [_WebVideoPlaybackController]（持站点会话与网页档
/// 的全部状态）。页面只问 [_VideoFushiPageState._driver]，不问「现在是不是网页档」；新加
/// 一种画面来源时每一项都要回答（抽象成员不给默认）。
///
/// 守卫：`test/pages/video_page_backend_branching_guard_test.dart`。
abstract class _VideoPlaybackDriver {
  _VideoPlaybackDriver(this._state);

  final _VideoFushiPageState _state;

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

  /// 换集前能不能预热下一集的内嵌字幕（要本机文件）。
  bool get prewarmsEpisodeSubtitles;

  /// 截不到帧时给用户的说明（[fallback] 是调用方的通用说法）。
  String frameCaptureUnavailableMessage(String fallback);

  /// 网页档里播起的那一集落成的书；null = 仍是打开时那本。
  String? get episodeBookUid;

  // ── 换集 ──

  /// 第 [index] 集能在本页原地换（网页档：同一个 WebView 导航过去）就换并回 true；
  /// 回 false 由页面照常换集 / 换页。
  bool switchEpisodeInPage(int index);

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

  /// 查词弹窗 / 遥控「制卡」。
  Future<MinePopupResult> mineEntry(
    Map<String, String> fields, {
    required bool awaitLocalLanding,
  });

  /// 覆盖最新那张卡。
  Future<MinePopupResult> updateEntry(int noteId, Map<String, String> fields);

  /// 高级制卡分区（要可抽帧 / 裁音的本地媒体）。
  Future<AdvancedMiningSections> advancedMiningSections();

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

  /// 网页档的生成管线能从页面拿到带画面的媒体地址（「参考画面」可用）。
  Future<bool> hasPageSubtitleFrameInput();

  /// 字幕工作台「生成字幕」嵌进来的选项面板。
  Future<WidgetBuilder?> subtitleStudioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
  });

  /// 打开字幕生成管线（[session] 是发起时那一程）。
  Future<void> openSubtitlePipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  });

  /// 生成的字幕文件以什么为档名：网页档 / 远端用片名，本机用视频文件名。
  bool get namesSubtitleFilesByTitle;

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

  /// 退页收尾本 driver 持有的资源。
  void dispose();
}

/// 本机播放器（libmpv）的画面：本地文件、远端流、流式原盘。按后端不同的地方（远端 /
/// 本机 / 原盘）交给 [VideoPlaybackBackend] 与页面里各自的执行体。
final class _PlayerVideoPlaybackDriver extends _VideoPlaybackDriver {
  _PlayerVideoPlaybackDriver(super._state);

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
  bool get prewarmsEpisodeSubtitles => true;

  @override
  String frameCaptureUnavailableMessage(String fallback) => fallback;

  @override
  String? get episodeBookUid => null;

  @override
  bool switchEpisodeInPage(int index) => false;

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
  Future<MinePopupResult> mineEntry(
    Map<String, String> fields, {
    required bool awaitLocalLanding,
  }) =>
      _state._mineFromPlayerMedia(fields, awaitLocalLanding: awaitLocalLanding);

  @override
  Future<MinePopupResult> updateEntry(int noteId, Map<String, String> fields) =>
      _state._updateFromPlayerMedia(noteId, fields);

  @override
  Future<AdvancedMiningSections> advancedMiningSections() =>
      _state._buildAdvancedMiningSectionsImpl();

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
  Future<bool> hasPageSubtitleFrameInput() async => false;

  @override
  Future<WidgetBuilder?> subtitleStudioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
  }) => _state._playerSubtitleStudioPanel(controller, inApp: inApp);

  @override
  Future<void> openSubtitlePipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  }) => _state._openPlayerSubtitlePipeline(
    controller,
    session: session,
    inApp: inApp,
  );

  @override
  bool get namesSubtitleFilesByTitle => _state._backend.remote != null;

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
  void dispose() {}
}
