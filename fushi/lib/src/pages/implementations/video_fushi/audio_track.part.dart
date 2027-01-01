// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch9).
part of '../video_fushi_page.dart';

/// Audio-track domain methods extracted via part-of (TODO-590 batch9); shared
/// private scope. Behaviour-preserving: bodies are verbatim except the lone
/// `setState(() => _currentAudioTrackId = track.id)` rebuild inside
/// [_selectAudioTrack] is routed through the main shell's `_rebuild(...)`
/// forwarder (the established part paradigm — an extension cannot call the
/// @protected `State.setState` directly). Everything else is moved
/// character-for-character.
///
/// Covers persisted audio-track restoration ([_restoreAudioTrack]), explicit
/// track selection ([_selectAudioTrack]), the settings-panel entry point
/// ([_showAudioTrackMenu], TODO-1351 now routes to the settings sheet's `audio`
/// category), the in-panel audio-track UI ([_buildAudioTrackSettingsSection]) and
/// the shared track-label helper ([_trackLabel], also consumed by the
/// subtitle/remote domains).
///
/// The instance field (`_currentAudioTrackId`), the `_VideoSidePanelKind` enum,
/// and every collaborator getter/method (`_videoChromeColorScheme`,
/// `_showVideoSidePanel`, `_showOsd`, the `widget.repo` audio-track persistence,
/// the controller's `audioTracks` / `selectAudioTrack`) stay in the main shell;
/// the extension reads/calls instance members through the shared private scope.
extension _VideoAudioTrack on _VideoFushiPageState {
  /// 若有持久化音轨偏好 [_currentAudioTrackId]，在 [controller] 的 audioTracks 里
  /// 按 id 匹配并切换，恢复用户上次选的音轨（退出重进 / 换集复用）。
  ///
  /// audioTracks 在 libmpv `open` 后才**逐步**填充，时机随设备 / 片源不定。最早固定等
  /// 300ms 单次匹配（常落空）；后来改成 200ms × 20 次有界轮询，超过 4 秒（大 REMUX、
  /// 慢盘）就静默放弃。现在交给控制器的事件驱动等待 [VideoPlayerController.waitForAudioTrack]：
  /// 目标轨一出现就切，换片 / 卸载 / 期间用户自己选了轨即放弃（返回 null）。
  Future<void> _restoreAudioTrack(VideoPlayerController controller) async {
    if (controller.isBlurayNavigationSession) return;
    final String? wantId = _currentAudioTrackId;
    if (wantId == null || wantId.isEmpty) return;
    final AudioTrack? track = await controller.waitForAudioTrack(wantId);
    if (track == null ||
        !mounted ||
        _controller != controller ||
        _currentAudioTrackId != wantId) {
      return;
    }
    await controller.selectAudioTrack(track);
  }

  /// 选中某音轨：切轨，切上了才持久化 id（换集复用）+ 提示；切不上退回还在放的那条并提示
  /// （[AudioTrackChoiceCommit]）。返回切上了没有。
  Future<bool> _selectAudioTrack(
    VideoPlayerController controller,
    AudioTrack track,
  ) async {
    if (_discLearningBlocked) return false;
    final String bookUid = _activeBookUid;
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.audio,
    );
    final VideoEpisodeSession generation = choice.session;
    choice.land();
    final String? previous = _currentAudioTrackId;
    // 选择先落定再等原生：断流恢复在新流上按它接回音轨（[_restoreAudioTrack]），等
    // 旧流那次下发返回才记，恢复读到的就还是上一条轨，新流放的和用户选的对不上。
    _rebuild(() => _currentAudioTrackId = track.id);
    // 按画面来源记（网页档的音轨 id 是站点的，不落库，
    // [_WebVideoPlaybackController.rememberAudioTrack]）；来源与键在选的当时捕获，切上
    // 之后才写，那时可能已经换了集。
    final _VideoPlaybackDriver driver = _driver;
    final EpisodeProgressKey progressKey = _progressKeyOf(generation);
    final AudioTrackChoiceOutcome outcome = await _audioChoiceCommit.choose(
      trackId: track.id,
      current: previous,
      isEpisodeCurrent: () => generation.isEpisodeCurrent,
      apply: () => controller.selectAudioTrack(track),
      persist: () => driver.rememberAudioTrack(
        track,
        bookUid: bookUid,
        progressKey: progressKey,
      ),
      outcomeKnown: () => mounted && identical(_controller, controller),
      onFailure: (Object error, StackTrace stack) => ErrorLogService.instance
          .log('VideoFushi.selectAudioTrack', error, stack),
    );
    // 期间又选了另一条 / 换了集：选中态与提示归后一次。
    if (!mounted || !choice.holds) return outcome.applied;
    final String label = _trackLabel(track.title, track.language, track.id);
    if (!outcome.applied) {
      _rebuild(() => _currentAudioTrackId = outcome.effectiveTrackId);
      _showOsd(
        t.video_audio_track_switch_failed(label: label),
        severity: ToastSeverity.error,
      );
      return false;
    }
    _showOsd(t.video_audio_track_switched(label: label));
    return true;
  }

  /// 本机播放器选了音轨：持久化 id（换集复用）。
  Future<void> _persistAudioTrackChoice(
    AudioTrack track, {
    required _VideoPlaybackDriver driver,
    required String bookUid,
    required EpisodeProgressKey progressKey,
  }) async {
    // 同系列音轨记忆（schema v52）：合集内选音轨写系列级，全系列共享；单文件视频走
    // per-book；远端流按稳定远端 uid 落带戳键对 + 上报 host（BUG-1636）。落点由来源决定
    // （[_VideoPlaybackDriver.saveAudioTrack]）。卡片片段回看中暂存、继续观看时补存
    // （BUG-3490）：落点与键在切换当时捕获。
    final _PlaybackChoiceKey key = (
      progressUid: progressKey.uid,
      bookUid: bookUid,
      collectionId: widget.playlistCollectionId,
    );
    await _saveReviewableChoice(
      _ReviewChoiceKind.audioTrack,
      () => driver.saveAudioTrack(track.id, key),
    );
  }

  /// 弹音轨切换（顶栏 ♪ 按钮 / 右键菜单共用）。TODO-1351：音轨切换收进设置面板的
  /// 「音频」分类（取代原来外面浮的音轨侧栏），此入口直接把设置面板开在 `audio` tab。
  void _showAudioTrackMenu(
    VideoPlayerController _, {
    VideoControlSlot? sourceSlot,
  }) {
    _showPlayerSettings(sourceSlot: sourceSlot, initialCategory: 'audio');
  }

  /// TODO-1351：设置面板「音频」分类里的音轨切换区（取代外面浮的音轨侧栏）。用
  /// [Builder] 让配色随设置面板自身主题解析（M3E 下是面板中性深色主题：选中轨是
  /// secondaryContainer 圆角色块 + onSecondaryContainer 前景；Apple 照旧强调色）。轨列表
  /// 读 controller 的 audioTracks、选中态 [_currentAudioTrackId]，点某轨走既有
  /// [_selectAudioTrack]（切轨 + 持久化 + OSD）。空列表显示占位。
  Widget _buildAudioTrackSettingsSection(VideoPlayerController controller) {
    return Builder(
      builder: (BuildContext context) {
        final Color? selectedFg = videoPanelSelectedForeground(context);
        final List<AudioTrack> tracks = controller.audioTracks;
        if (tracks.isEmpty) {
          return FushiListTileControl(
            dense: true,
            leading: const FushiIcon(Icons.audiotrack),
            title: Text(t.video_audio_track_empty),
            enabled: false,
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final AudioTrack track in tracks)
              FushiListTileControl(
                dense: true,
                leading: const FushiIcon(Icons.audiotrack),
                title: Text(_trackLabel(track.title, track.language, track.id)),
                selected: _currentAudioTrackId == track.id,
                selectedColor: selectedFg,
                trailing: _currentAudioTrackId == track.id
                    ? FushiIcon(FushiIcons.check, color: selectedFg)
                    : null,
                onTap: () => unawaited(_selectAudioTrack(controller, track)),
              ),
          ],
        );
      },
    );
  }

  String _trackLabel(String? title, String? language, String id) {
    if ((title ?? '').isNotEmpty) return title!;
    if ((language ?? '').isNotEmpty) return language!;
    return id;
  }
}
