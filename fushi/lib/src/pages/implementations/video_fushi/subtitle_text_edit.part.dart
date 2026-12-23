part of '../video_fushi_page.dart';

/// 手改单条字幕（反馈 gleDreKAvo / dpAsMkUjKT 改文本，N1s4veFrjT 改终点；
/// 字幕工作台「逐句改」打轴，三样都能改）。
///
/// 数据流：字幕列表行菜单「编辑字幕」/「把终点设到播放头」、字幕工作台的
/// 「逐句改」→ [_cueEditor]（[SubtitleCueEditor]，排队写）→ Drift 表
/// `video_subtitle_text_overrides`（键 = 视频 + 字幕源 + 起点 + 原文）→
/// [_reloadSubtitleCueOverrides] 读回这一层覆盖交给
/// [VideoPlayerController.setCueOverrides]，控制器把命中的 cue 换成改后副本——
/// 画面字幕、字幕列表、查词、制卡读的都是控制器的 cue，一处换处处生效。
///
/// 覆盖随「视频 + 字幕源」切换：[_currentSubtitleSource] 每次写入、以及控制器每次
/// 换上一份新 cue（[VideoPlayerController.onCuesReplaced]）都重读一次，换源 / 换集 /
/// 重载后照样生效；不同源互不影响（ASR 产物每次是新文件 = 新源）。
extension _VideoSubtitleTextEdit on _VideoFushiPageState {
  /// 当前这一集的覆盖层视频键（与远端字幕偏好同一口径，见 [RemoteVideoPlaybackBackend.episodeIdentity]）。
  String get _subtitleTextOverrideVideoKey =>
      _subtitleTextOverrideVideoKeyOf(_episodeSlot.current);

  /// [session] 那一程的覆盖层视频键（异步路径 await 之后用）。
  String _subtitleTextOverrideVideoKeyOf(VideoEpisodeSession session) {
    final EpisodeProgressKey(uid: String uid, episodeIndex: int episode) =
        _progressKeyOf(session);
    return subtitleTextOverrideVideoKey(uid, episode);
  }

  /// 当前主字幕源的覆盖层源键。
  String get _subtitleTextOverrideSourceKey =>
      subtitleTextOverrideSourceKey(_currentSubtitleSource);

  /// 此刻「视频 + 字幕源」的覆盖层键。
  SubtitleOverrideKeys get _subtitleTextOverrideKeys =>
      _subtitleTextOverrideKeysOf(_episodeSlot.current);

  /// [session] 那一程此刻的「视频 + 字幕源」覆盖层键。
  SubtitleOverrideKeys _subtitleTextOverrideKeysOf(
    VideoEpisodeSession session,
  ) => (
    videoKey: _subtitleTextOverrideVideoKeyOf(session),
    sourceKey: _subtitleTextOverrideSourceKey,
  );

  /// 按当前「视频 + 字幕源」从库里重读手改字幕并交给控制器。并发调用只认最后一次
  /// （[VideoEpisodeTaskKind.subtitleTextOverride]）：先发后到的旧读取不会盖掉新源的覆盖。
  Future<void> _reloadSubtitleCueOverrides() async {
    final VideoEpisodeTask seq = _episodeSlot.beginTask(
      VideoEpisodeTaskKind.subtitleTextOverride,
    );
    final String videoKey = _subtitleTextOverrideVideoKey;
    final String sourceKey = _subtitleTextOverrideSourceKey;
    SubtitleCueOverrides overrides;
    try {
      overrides = SubtitleCueOverrides.fromRows(
        await appModel.database.getVideoSubtitleTextOverrides(
          videoKey: videoKey,
          sourceKey: sourceKey,
        ),
      );
    } catch (e, st) {
      ErrorLogService.instance.log('video.subtitleTextOverrides.load', e, st);
      overrides = SubtitleCueOverrides.empty;
    }
    if (!mounted || !seq.isCurrent) return;
    _controller?.setCueOverrides(overrides);
  }

  /// 把「视频 + 字幕源」绑给播放器里现在这份主字幕（[SubtitleCueLayer]）：之后改其中任何
  /// 一句都写到这一层，哪怕那时字幕已经换掉。字幕源指针每次写入、播放器每次换上新 cue
  /// 都绑一次。
  void _bindSubtitleCueLayer([VideoPlayerController? controller]) {
    final VideoEpisodeSession session = _episodeSlot.current;
    (controller ?? _controller)?.cueLayer.bind(
      _subtitleTextOverrideKeys,
      session: session,
    );
  }

  /// [_cueEditor] 写完 [keys] 那一层：播放器用的还是它才重读——期间换了字幕源 / 换了集，
  /// 当前层没有变化。
  Future<void> _onSubtitleCueWritten(SubtitleOverrideKeys keys) async {
    if (!mounted || keys != _subtitleTextOverrideKeys) return;
    await _reloadSubtitleCueOverrides();
  }

  void _onSubtitleCueWriteFailed(Object error, StackTrace stack) {
    ErrorLogService.instance.log(
      'video.subtitleTextOverrides.save',
      error,
      stack,
    );
    if (!mounted) return;
    _showOsd(t.video_subtitle_list_edit_failed, severity: ToastSeverity.error);
  }

  /// [saved] 写成了就提示 [message]（失败由 [_onSubtitleCueWriteFailed] 提示）。
  Future<void> _announceCueEdit(
    Future<bool> saved,
    String message, {
    bool restored = false,
  }) async {
    if (!await saved || !mounted) return;
    _showOsd(
      message,
      icon: restored ? FushiIcons.undo : FushiIcons.edit,
      severity: ToastSeverity.success,
    );
  }

  /// 字幕列表行菜单「编辑字幕」：弹输入框改 [cue] 的文本，保存进覆盖层。
  Future<void> _editCueText(AudioCue cue) async {
    if (_controller == null) return;
    // 打字时视频别往前跑：编辑期间按住播放，关掉对话框后放手（原来在播才续）。
    _playbackHolds.acquire(PlaybackHoldReason.dialog, pause: true);
    final String original = cue.sourceText;
    final String? edited = await showFushiTextInputDialog(
      context: context,
      title: t.video_subtitle_list_edit,
      message: cue.isTextEdited
          ? t.video_subtitle_list_edit_original(text: original)
          : null,
      initialValue: cue.text,
      icon: FushiIcons.edit,
      maxLines: 4,
    );
    if (!mounted) return;
    if (edited != null && edited != cue.text) {
      final bool restored = edited == original;
      await _announceCueEdit(
        _cueEditor.edit(cue, text: edited),
        restored
            ? t.video_subtitle_list_edit_restored
            : t.video_subtitle_list_edit_saved,
        restored: restored,
      );
    }
    if (mounted) _playbackHolds.release(PlaybackHoldReason.dialog);
  }

  /// 字幕列表行菜单「还原原文」：删掉 [cue] 的文本手改（起止手改留着）。
  Future<void> _restoreCueText(AudioCue cue) async {
    if (!cue.isTextEdited) return;
    await _announceCueEdit(
      _cueEditor.restore(
        cue,
        fields: const <SubtitleCueField>{SubtitleCueField.text},
      ),
      t.video_subtitle_list_edit_restored,
      restored: true,
    );
  }

  /// 字幕列表行菜单「把终点设到播放头」（反馈 N1s4veFrjT：话还没说完字幕就结束了）：
  /// [cue] 的终点改成此刻的播放位置。位置按**字幕时间轴**取（扣掉调轴，与当前句判定同一
  /// 口径 [effectiveSubtitlePositionMs]）；不晚于起点时这句会没有时长，提示后不改。
  Future<void> _setCueEndToPlayhead(AudioCue cue) async {
    final VideoPlayerController? controller = _controller;
    final int? positionMs = controller?.positionMs;
    if (controller == null || positionMs == null) return;
    final int endMs = effectiveSubtitlePositionMs(
      positionMs,
      controller.delayMs,
    );
    if (endMs <= cue.startMs) {
      _showOsd(
        t.video_subtitle_list_end_before_start,
        severity: ToastSeverity.warning,
      );
      return;
    }
    if (endMs == cue.endMs) return;
    final bool restored = endMs == cue.sourceEndMs;
    await _announceCueEdit(
      _cueEditor.edit(cue, endMs: endMs),
      restored
          ? t.video_subtitle_list_end_restored
          : t.video_subtitle_list_end_saved,
      restored: restored,
    );
  }

  /// 字幕列表行菜单「还原终点」：删掉 [cue] 的终点手改（文本与起点手改留着）。
  Future<void> _restoreCueEnd(AudioCue cue) async {
    if (!cue.isEndEdited) return;
    await _announceCueEdit(
      _cueEditor.restore(
        cue,
        fields: const <SubtitleCueField>{SubtitleCueField.end},
      ),
      t.video_subtitle_list_end_restored,
      restored: true,
    );
  }

  /// 字幕工作台「还原」：[cue] 的文本与起止手改一并删掉。
  Future<void> _restoreCue(AudioCue cue) => _announceCueEdit(
    _cueEditor.restore(cue),
    t.video_subtitle_studio_line_restored,
    restored: true,
  );
}
