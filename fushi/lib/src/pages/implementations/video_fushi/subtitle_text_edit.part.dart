part of '../video_fushi_page.dart';

/// 一层手改字幕的存储键（视频 + 字幕源）。
typedef _SubtitleTextOverrideKeys = ({String videoKey, String sourceKey});

/// 手改单条字幕（反馈 gleDreKAvo / dpAsMkUjKT 改文本，N1s4veFrjT 改终点；
/// 字幕工作台「逐句改」打轴，三样都能改：[_editStudioCue]）。
///
/// 数据流：字幕列表行菜单「编辑字幕」/「把终点设到播放头」、字幕工作台的
/// 「逐句改」→ [_saveCueOverride] 写 Drift 表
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
  _SubtitleTextOverrideKeys get _subtitleTextOverrideKeys =>
      _subtitleTextOverrideKeysOf(_episodeSlot.current);

  /// [session] 那一程此刻的「视频 + 字幕源」覆盖层键。
  _SubtitleTextOverrideKeys _subtitleTextOverrideKeysOf(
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

  /// 字幕列表行菜单「编辑字幕」：弹输入框改 [cue] 的文本，保存进覆盖层。
  Future<void> _editCueText(AudioCue cue) async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    // 键在暂停 / 弹输入框之前就取：[cue] 属于此刻的字幕源。输入框开着的时候字幕源可能被换掉
    // （整轨转文字 / ASR 恰好完成并换源），那时再取键会把这条改动存到新源名下。
    final _SubtitleTextOverrideKeys keys = _subtitleTextOverrideKeys;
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
      await _saveCueOverride(
        cue,
        text: edited,
        endMs: cue.endMs,
        keys: keys,
        notice: edited == original
            ? _CueOverrideNotice.textRestored
            : _CueOverrideNotice.textSaved,
      );
    }
    if (mounted) _playbackHolds.release(PlaybackHoldReason.dialog);
  }

  /// 字幕列表行菜单「还原原文」：删掉 [cue] 的文本手改（终点手改留着）。
  Future<void> _restoreCueText(AudioCue cue) async {
    if (!cue.isTextEdited) return;
    await _saveCueOverride(
      cue,
      text: cue.sourceText,
      endMs: cue.endMs,
      keys: _subtitleTextOverrideKeys,
      notice: _CueOverrideNotice.textRestored,
    );
  }

  /// 字幕列表行菜单 / 字幕工作台「把终点设到播放头」（反馈 N1s4veFrjT：话还没说完字幕
  /// 就结束了）：[cue] 的终点改成此刻的播放位置。位置按**字幕时间轴**取（扣掉调轴，
  /// 与当前句判定同一口径 [effectiveSubtitlePositionMs]）；不晚于起点时这句会没有时长，
  /// 提示后不改。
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
    await _saveCueOverride(
      cue,
      text: cue.text,
      endMs: endMs,
      keys: _subtitleTextOverrideKeys,
      notice: endMs == cue.sourceEndMs
          ? _CueOverrideNotice.endRestored
          : _CueOverrideNotice.endSaved,
    );
  }

  /// 字幕列表行菜单「还原终点」：删掉 [cue] 的终点手改（文本手改留着）。
  Future<void> _restoreCueEnd(AudioCue cue) async {
    if (!cue.isEndEdited) return;
    await _saveCueOverride(
      cue,
      text: cue.text,
      endMs: cue.sourceEndMs,
      keys: _subtitleTextOverrideKeys,
      notice: _CueOverrideNotice.endRestored,
    );
  }

  /// 字幕工作台「逐句改」：改 [cue] 的文本 / 起点 / 终点，没给的那几样保持此刻的值。
  ///
  /// 打轴时一秒能来好几次（按键打点、紧接着文字框失焦保存），而一行同时装着三样手改、
  /// 每次整行写：按提交顺序排队，轮到时再取这一句的现值，后一次不会用旧值盖掉前一次。
  /// 键在排队之前取，理由同 [_editCueText]。成功不弹提示——结果就在眼前。
  Future<void> _editStudioCue(
    AudioCue cue, {
    String? text,
    int? startMs,
    int? endMs,
  }) {
    final _SubtitleTextOverrideKeys keys = _subtitleTextOverrideKeys;
    final AudioCue source = cue.uneditedCue ?? cue;
    return _studioCueEdits = _studioCueEdits.then((_) async {
      if (!mounted) return;
      final AudioCue now =
          _controller?.cues
              .where((AudioCue c) => identical(c.uneditedCue ?? c, source))
              .firstOrNull ??
          cue;
      await _saveCueOverride(
        now,
        text: text ?? now.text,
        startMs: startMs ?? now.startMs,
        endMs: endMs ?? now.endMs,
        keys: keys,
        notice: null,
      );
    });
  }

  /// 字幕工作台「还原」：[cue] 的文本与起止手改一并删掉。
  Future<void> _restoreCue(AudioCue cue) async {
    if (cue.uneditedCue == null) return;
    await _saveCueOverride(
      cue,
      text: cue.sourceText,
      startMs: cue.sourceStartMs,
      endMs: cue.sourceEndMs,
      keys: _subtitleTextOverrideKeys,
      notice: cue.isTextEdited
          ? _CueOverrideNotice.textRestored
          : _CueOverrideNotice.endRestored,
    );
  }

  /// 把 [cue] 的手改存成「文本 = [text]、起点 = [startMs]（不给 = 保持现在的起点）、
  /// 终点 = [endMs]」（全都与字幕源相同时删掉这一行），再重读整层交给控制器。一行同时
  /// 装着三样手改，所以每次都按目标值整行写，不会改一样丢一样。[notice] 为 null 时
  /// 成功不提示。
  /// [keys] 是 [cue] 所属的那一层（调用方在弹输入框之前取）；写完时当前层已经不是它
  /// （期间换了字幕源 / 换了集）就不重读——当前层没有变化。
  Future<void> _saveCueOverride(
    AudioCue cue, {
    required String text,
    int? startMs,
    required int endMs,
    required _SubtitleTextOverrideKeys keys,
    required _CueOverrideNotice? notice,
  }) async {
    final VideoEpisodeSession session = _episodeSlot.current;
    final String videoKey = keys.videoKey;
    final String sourceKey = keys.sourceKey;
    final AudioCue source = cue.uneditedCue ?? cue;
    final SubtitleCueOverride? edit = SubtitleCueOverride.resolved(
      source: source,
      text: text,
      startMs: startMs ?? cue.startMs,
      endMs: endMs,
    );
    try {
      if (edit == null) {
        await appModel.database.deleteVideoSubtitleTextOverride(
          videoKey: videoKey,
          sourceKey: sourceKey,
          startMs: source.startMs,
          originalText: source.text,
        );
      } else {
        await appModel.database.upsertVideoSubtitleTextOverride(
          VideoSubtitleTextOverridesCompanion.insert(
            videoKey: videoKey,
            sourceKey: sourceKey,
            startMs: source.startMs,
            originalText: source.text,
            editedText: edit.text ?? source.text,
            editedEndMs: Value<int?>(edit.endMs),
            editedStartMs: Value<int?>(edit.startMs),
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
    } catch (e, st) {
      ErrorLogService.instance.log('video.subtitleTextOverrides.save', e, st);
      _showOsd(
        t.video_subtitle_list_edit_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    if (session.isCurrent && keys == _subtitleTextOverrideKeysOf(session)) {
      await _reloadSubtitleCueOverrides();
      if (!mounted) return;
    }
    if (notice == null) return;
    _showOsd(
      switch (notice) {
        _CueOverrideNotice.textSaved => t.video_subtitle_list_edit_saved,
        _CueOverrideNotice.textRestored => t.video_subtitle_list_edit_restored,
        _CueOverrideNotice.endSaved => t.video_subtitle_list_end_saved,
        _CueOverrideNotice.endRestored => t.video_subtitle_list_end_restored,
      },
      icon: notice.isRestore ? FushiIcons.undo : FushiIcons.edit,
      severity: ToastSeverity.success,
    );
  }
}

/// 一次手改保存成功后提示哪一句话。
enum _CueOverrideNotice {
  textSaved,
  textRestored,
  endSaved,
  endRestored;

  bool get isRestore => this == textRestored || this == endRestored;
}
