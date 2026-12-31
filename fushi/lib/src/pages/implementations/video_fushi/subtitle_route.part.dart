part of '../video_fushi_page.dart';

/// 播放页的字幕路线（架构重构 H7 第三步 2/2，BUG-5839）。
///
/// 字幕选择存在哪已经是后端的存取策略（`VideoSubtitleStore`），但「挑哪一套例程去拿 /
/// 应用字幕」原先仍在页面里按后端分：`subtitle.part.dart` 里远端流一套 `_applyRemote*`、
/// 本机一套 `_select*`，字幕面板的行、关闭 / 导入 / 删档清回、副字幕恢复、在线字幕检索的
/// 番名、生成字幕的面板与管线、整集音频、遥控字幕命令，各自写一遍
/// `if (_backend.remote != null) … else …`，远端例程再自己伸手拿后端的客户端与条目。
///
/// 现在两条路线各是一个对象，由画面来源 driver 给出（[_VideoPlaybackDriver.subtitleRoute]）：
/// - [_LibrarySubtitleRoute]：本机库书 / 流式原盘会话 / 网页档——字幕源是本机文件、
///   容器内嵌轨（本机或原盘 VM 可抽取）与导入的档案；原盘会话里 host 能跑的那部分
///   （按（盘, title）定位）经 `_driver.discSource` 取盘。
/// - [_RemoteSubtitleRoute]：远端流——字幕源是后端默认字幕、host 外挂、host / 流内封轨、
///   YouTube 字幕轨与本机导入的档案，字幕档一律经后端的字幕来源端点
///   （[VideoSubtitleSourceProvider]）要，类型上就是远端流，不判空。
///
/// 页面只问路线，不问「现在是不是远端」。新加一种路线时每一项都要回答（抽象成员不给默认）。
///
/// 守卫：`test/pages/video_page_backend_branching_guard_test.dart`。
sealed class _VideoSubtitleRoute {
  const _VideoSubtitleRoute(this._state);

  final _VideoFushiPageState _state;

  // ── 字幕面板 ─────────────────────────────────────────────────────────────

  /// 主字幕「没有选择」就是「关闭」：远端不落库，关闭只清内存选择，`null` 也算关闭；
  /// 本机有显式关闭哨兵，`null` 是「无偏好」。
  bool get unsetPrimaryMeansOff;

  /// 字幕面板「导入字幕文件」行。
  Future<void> pickAndImportPrimary(VideoPlayerController controller);

  /// 字幕面板主字幕「关闭」行（也是遥控 `subtitleOff`）。
  Future<void> turnOffPrimary(VideoPlayerController controller);

  /// 副字幕「关闭」（也是删档清回副字幕、遥控 `subtitleOff --secondary`）。
  Future<void> turnOffSecondary(VideoPlayerController controller);

  /// 主字幕轨行里「关闭」之后列的那组字幕源行。
  List<Widget> primarySourceRows(
    BuildContext context,
    VideoPlayerController controller,
    Color? selectedForeground,
  );

  /// 副字幕可展开区的行。
  List<Widget> secondaryRows(
    BuildContext context,
    VideoPlayerController controller,
  );

  // ── 恢复 / 应用 ──────────────────────────────────────────────────────────

  /// 视频就绪后恢复副字幕（[persisted] / [ref] 已排除无偏好与显式关闭）。
  Future<void> restoreSecondary(
    VideoPlayerController controller,
    VideoEpisodeSession generation, {
    required String persisted,
    required SubtitleTrackRef ref,
    required VideoTrackRestore? restore,
  });

  /// 在线下载的字幕档 [path] 应用成主字幕（已登记进字幕轨列表的其余几条之外）。
  Future<void> applyDownloaded(VideoPlayerController controller, String path);

  /// 保存主字幕选择 [source]（持久化编码）时一并落的描述：远端合集换成员时按它沿用兄弟
  /// 成员的选择（BUG-5464）。本机路线的选择按书落库、不沿用，null。
  RemoteSubtitleChoiceDescriptor? describePrimaryChoice(String source);

  // ── 在线字幕检索 ─────────────────────────────────────────────────────────

  /// Jimaku 等在线字幕检索的番名；算不出返回 null（= 不显示入口）。
  String? searchQuery();

  /// 检索预填的集号；算不出返回 null。
  int? searchEpisodeNumber();

  /// 检索预填的作品名与季号，按刮削绑定核对过；算不出番名返回 null。
  Future<VideoSubtitleTerms?> searchTerms();

  /// 设备端语音重定时产物的档名主干。
  String retimedSubtitleBaseName();

  // ── 生成字幕 / 整集音频 ───────────────────────────────────────────────────

  /// 字幕工作台里嵌的「生成字幕」面板；这一集跑不了管线时 null。[autoFetchAudio] 见
  /// [_VideoPlaybackDriver.subtitleStudioPanel]（本机文件不用拉，忽略它）。
  Future<WidgetBuilder?> studioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
    bool autoFetchAudio = false,
  });

  /// 打开「生成字幕」管线。
  Future<void> openPipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  });

  /// [session] 这一程能不能把在线流的整集音频拉到本机。
  bool streamsWholeAudio(VideoEpisodeSession session);

  /// 本机没有视频文件时，[session] 这一程的整集音频（host 裁 / 在线流拉到本机）；
  /// 拿不到 null。
  Future<_SubtitleTimingAudio?> wholeTimingAudio(
    VideoPlayerController controller,
    VideoEpisodeSession session,
  );

  // ── 遥控 / CLI ───────────────────────────────────────────────────────────

  /// 遥控字幕状态的轨表；[session] 是遥控命令发起时的这一程（await 之后仍按它读）。
  Future<List<VideoRemoteSubtitleTrack>> remoteControlTracks(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    VideoEpisodeSession session,
  );

  /// [remoteControlTracks] 的同步读法：此刻已经知道的轨表（同一份行模型，不触发枚举；
  /// 本机路线在字幕面板 / 遥控还没枚举过时可能为空）。竖屏工具栏「⋯ → 副字幕」按它
  /// 显示当前副字幕轨名（[_VideoFushiPageState._secondarySubtitleTrackLabel]）。
  List<VideoRemoteSubtitleTrack> loadedTracks(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
  );

  /// 遥控选字幕（[source] 是轨表里的持久化值）。
  Future<void> remoteControlSelect(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String source, {
    required bool secondary,
    required VideoSubtitlePickOrigin origin,
  });

  /// 遥控导入字幕档 [path]。
  Future<void> remoteControlImport(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String path, {
    required bool secondary,
  });

  /// 遥控整轨 OCR：找到 [source] 那条图形轨、核对能整轨取数，给出标签与开跑入口。
  Future<_SubtitleOcrRun> remoteControlOcr(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String source,
  );

  /// 测试钩子：把远端第 [streamIndex] 条内嵌轨选为主 / 副字幕。
  Future<void> debugApplyRemoteEmbeddedTrack(
    VideoPlayerController controller,
    int streamIndex, {
    required bool secondary,
  });
}

/// 遥控整轨 OCR 的一次开跑：轨的标签与开跑入口。
typedef _SubtitleOcrRun = ({
  String label,
  Future<void> Function(_GraphicOcrConsentGates consent) run,
});

/// 本机库书 / 流式原盘会话 / 网页档的字幕路线（见 [_VideoSubtitleRoute]）。
final class _LibrarySubtitleRoute extends _VideoSubtitleRoute {
  const _LibrarySubtitleRoute(super._state);

  @override
  bool get unsetPrimaryMeansOff => false;

  @override
  Future<void> pickAndImportPrimary(VideoPlayerController controller) =>
      _state._pickAndImportSubtitle(controller);

  @override
  Future<void> turnOffPrimary(VideoPlayerController controller) =>
      _state._selectSubtitleOff(controller);

  @override
  Future<void> turnOffSecondary(VideoPlayerController controller) =>
      _state._selectSecondarySubtitleOff(controller);

  @override
  List<Widget> primarySourceRows(
    BuildContext context,
    VideoPlayerController controller,
    Color? selectedForeground,
  ) => _state._libraryPrimarySubtitleRows(
    context,
    controller,
    selectedForeground,
  );

  @override
  List<Widget> secondaryRows(
    BuildContext context,
    VideoPlayerController controller,
  ) => _state._buildLibrarySecondarySubtitleRows(context, controller);

  @override
  Future<void> restoreSecondary(
    VideoPlayerController controller,
    VideoEpisodeSession generation, {
    required String persisted,
    required SubtitleTrackRef ref,
    required VideoTrackRestore? restore,
  }) => _state._restoreLibrarySecondarySubtitle(
    controller,
    generation,
    persisted: persisted,
    ref: ref,
    restore: restore,
  );

  @override
  Future<void> applyDownloaded(VideoPlayerController controller, String path) =>
      _state._applyDownloadedLibrarySubtitle(controller, path);

  @override
  String? searchQuery() => _state._librarySubtitleSearchQuery();

  @override
  int? searchEpisodeNumber() => _state._librarySubtitleSearchEpisode();

  @override
  Future<VideoSubtitleTerms?> searchTerms() async =>
      switch (_state._currentVideoPath) {
        final String path when path.trim().isNotEmpty =>
          _state._librarySubtitleTerms(path),
        _ => null,
      };

  @override
  String retimedSubtitleBaseName() =>
      p.basename(_state._currentVideoPath ?? 'subtitle');

  @override
  Future<WidgetBuilder?> studioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
    bool autoFetchAudio = false,
  }) => _state._librarySubtitleStudioPanel(controller, inApp: inApp);

  @override
  Future<void> openPipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  }) => _state._openLibrarySubtitlePipeline(controller, inApp: inApp);

  @override
  bool streamsWholeAudio(VideoEpisodeSession session) => false;

  @override
  Future<_SubtitleTimingAudio?> wholeTimingAudio(
    VideoPlayerController controller,
    VideoEpisodeSession session,
  ) => _state._discTitleTimingAudio(controller);

  @override
  Future<List<VideoRemoteSubtitleTrack>> remoteControlTracks(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    VideoEpisodeSession session,
  ) => remoteControl._libraryTracks(controller, session);

  @override
  List<VideoRemoteSubtitleTrack> loadedTracks(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
  ) => remoteControl._libraryTracksLoaded(
    controller,
    _state._episodeSlot.current,
  );

  @override
  Future<void> remoteControlSelect(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String source, {
    required bool secondary,
    required VideoSubtitlePickOrigin origin,
  }) => remoteControl._selectLibrarySubtitle(
    controller,
    source,
    secondary: secondary,
    origin: origin,
  );

  @override
  Future<void> remoteControlImport(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String path, {
    required bool secondary,
  }) => remoteControl._importLibrarySubtitle(
    controller,
    path,
    secondary: secondary,
  );

  @override
  Future<_SubtitleOcrRun> remoteControlOcr(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String source,
  ) => remoteControl._libraryOcrRun(controller, source);

  @override
  RemoteSubtitleChoiceDescriptor? describePrimaryChoice(String source) => null;

  @override
  Future<void> debugApplyRemoteEmbeddedTrack(
    VideoPlayerController controller,
    int streamIndex, {
    required bool secondary,
  }) async => throw StateError('not a remote stream: no remote embedded track');
}

/// 远端流的字幕路线（见 [_VideoSubtitleRoute]）。
final class _RemoteSubtitleRoute extends _VideoSubtitleRoute {
  _RemoteSubtitleRoute(super._state, this.backend);

  final RemoteVideoPlaybackBackend backend;

  /// 后端的字幕来源端点（内嵌轨抽取、外挂下载、图形轨计时、整集音频）。
  VideoSubtitleSourceProvider get sources => backend.subtitleSources;

  @override
  RemoteSubtitleChoiceDescriptor? describePrimaryChoice(String source) =>
      describeRemoteSubtitleChoice(
        source: source,
        embeddedTracks:
            _state._episodeSlot.current.state.remoteEmbeddedSubtitleTracks,
        videoFileName: _currentVideoFileName,
      );

  /// 当前远端集的视频文件名（host 外挂字幕的尾巴按它切，BUG-5464）：合集成员 / 单视频
  /// 取 [RemoteVideoInfo.fileName]；host-playlist（一个 info 多集）的文件名不是这一集的，
  /// 不给。
  String? get _currentVideoFileName {
    if (backend.isCollection) return backend.info.fileName;
    final RemoteVideoInfo info = backend.info;
    if (info.isPlaylist || _state._streamBookEpisodes) return null;
    return info.fileName;
  }

  @override
  bool get unsetPrimaryMeansOff => true;

  @override
  Future<void> pickAndImportPrimary(VideoPlayerController controller) =>
      _state._pickAndImportRemoteSubtitle(controller);

  @override
  Future<void> turnOffPrimary(VideoPlayerController controller) =>
      _state._clearRemoteSubtitle(controller);

  @override
  Future<void> turnOffSecondary(VideoPlayerController controller) =>
      _state._clearRemoteSecondarySubtitle(controller);

  @override
  List<Widget> primarySourceRows(
    BuildContext context,
    VideoPlayerController controller,
    Color? selectedForeground,
  ) => _state._remotePrimarySubtitleRows(
    sources,
    context,
    controller,
    selectedForeground,
  );

  @override
  List<Widget> secondaryRows(
    BuildContext context,
    VideoPlayerController controller,
  ) => _state._buildRemoteSecondarySubtitleRows(sources, context, controller);

  @override
  Future<void> restoreSecondary(
    VideoPlayerController controller,
    VideoEpisodeSession generation, {
    required String persisted,
    required SubtitleTrackRef ref,
    required VideoTrackRestore? restore,
  }) => _state._restoreRemoteSecondarySubtitle(
    sources,
    controller,
    persisted,
    generation,
    ref,
    restore: restore,
  );

  @override
  Future<void> applyDownloaded(VideoPlayerController controller, String path) =>
      _state._applyDownloadedRemoteSubtitle(controller, path);

  @override
  String? searchQuery() => _state._remoteSubtitleSearchQuery(backend);

  @override
  int? searchEpisodeNumber() => _state._remoteSubtitleSearchEpisode(backend);

  @override
  Future<VideoSubtitleTerms?> searchTerms() async =>
      _state._remoteSubtitleTerms(backend);

  /// 远端视频的音轨是 host 裁好的临时文件，名字没有意义；新档按片名命名。
  @override
  String retimedSubtitleBaseName() => _state._title ?? backend.info.title;

  @override
  Future<WidgetBuilder?> studioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
    bool autoFetchAudio = false,
  }) => _state._remoteSubtitleStudioPanel(
    backend,
    controller,
    inApp: inApp,
    autoFetchAudio: autoFetchAudio,
  );

  @override
  Future<void> openPipeline(
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  }) => _state._openRemoteSubtitlePipeline(
    backend,
    controller,
    session: session,
    inApp: inApp,
  );

  @override
  bool streamsWholeAudio(VideoEpisodeSession session) =>
      videoStreamSubtitleAudioAvailable(
        isRemote: true,
        hasHostTarget: sources.hostTarget(session.identity) != null,
        miningSource: _state._controller?.miningSource,
        miningAudioSource: _state._controller?.miningAudioSource,
      );

  @override
  Future<_SubtitleTimingAudio?> wholeTimingAudio(
    VideoPlayerController controller,
    VideoEpisodeSession session,
  ) => _state._remoteWholeTimingAudio(backend, controller, session);

  @override
  Future<List<VideoRemoteSubtitleTrack>> remoteControlTracks(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    VideoEpisodeSession session,
  ) async => loadedTracks(remoteControl, controller);

  @override
  List<VideoRemoteSubtitleTrack> loadedTracks(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
  ) => <VideoRemoteSubtitleTrack>[
    for (final _RemoteSubtitleRow row in remoteControl._remoteRows(
      sources,
      controller,
    ))
      row.track,
  ];

  @override
  Future<void> remoteControlSelect(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String source, {
    required bool secondary,
    required VideoSubtitlePickOrigin origin,
  }) => remoteControl._selectRemoteSubtitle(
    sources,
    controller,
    source,
    secondary: secondary,
    origin: origin,
  );

  @override
  Future<void> remoteControlImport(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String path, {
    required bool secondary,
  }) => remoteControl._importRemoteSubtitle(
    controller,
    path,
    secondary: secondary,
  );

  @override
  Future<_SubtitleOcrRun> remoteControlOcr(
    _VideoPagePlaybackRemote remoteControl,
    VideoPlayerController controller,
    String source,
  ) async => remoteControl._remoteOcrRun(sources, controller, source);

  @override
  Future<void> debugApplyRemoteEmbeddedTrack(
    VideoPlayerController controller,
    int streamIndex, {
    required bool secondary,
  }) async {
    final VideoEpisodeSession session = _state._episodeSlot.current;
    final RemoteVideoEmbeddedSubtitleTrack? track = _state
        ._remoteEmbeddedTrackByStreamIndex(session, streamIndex);
    if (track == null) {
      throw StateError('no remote embedded track $streamIndex');
    }
    await (secondary
        ? _state._applyRemoteEmbeddedSecondarySubtitle(
            sources,
            controller,
            track,
          )
        : _state._applyRemoteEmbeddedSubtitle(sources, controller, track));
  }
}
