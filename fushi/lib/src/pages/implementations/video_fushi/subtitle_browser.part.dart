part of '../video_fushi_page.dart';

/// 全屏字幕浏览器（拍板 3g6YdW5W91-rest 第 4 项，设计图 4-0 / 4-a）的页面接线。
///
/// 它是叠在播放区上的一层，不是路由：查词浮层认本页路由在栈顶才肯开
/// （[lookupOwnerRouteCovered]），推一条路由上去就查不了词。列表复用侧栏那份
/// [VideoSubtitleJumpPanel]，查词、收藏、改字幕与侧栏同一条路。
///
/// 入口：手机画面中间三分之一上滑（[_subtitleBrowserSwipe]）、竖屏把下半屏的列表往上拉、
/// 侧栏页头「展开」、快捷键。暂停记在 [_playbackHolds] 上，退出时按进入前的状态续播。
extension _VideoSubtitleBrowser on _VideoFushiPageState {
  bool get _subtitleBrowserAvailable {
    final VideoPlayerController? controller = _controller;
    return controller != null &&
        controller.cues.isNotEmpty &&
        !_discLearningBlocked;
  }

  void _onSubtitleBrowserEnter() {
    _playbackHolds.acquire(PlaybackHoldReason.subtitleBrowser, pause: true);
    _hideControlPopover();
  }

  void _onSubtitleBrowserExit() {
    _subtitleBrowserMine.value = null;
    _playbackHolds.release(PlaybackHoldReason.subtitleBrowser);
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
  }

  /// 页头「展开」/ 快捷键。
  void _openSubtitleBrowser() {
    if (!_subtitleBrowserAvailable) {
      _showOsd(t.video_subtitle_list_empty);
      return;
    }
    _subtitleBrowser.open();
  }

  void _toggleSubtitleBrowser() => _subtitleBrowser.isOpen
      ? _subtitleBrowser.close()
      : _openSubtitleBrowser();

  void _dragSubtitleBrowserBy(double downwardDelta) => _subtitleBrowser.dragBy(
    -downwardDelta / math.max(MediaQuery.sizeOf(context).height, 1),
  );

  void _endSubtitleBrowserDrag(double downwardVelocity) =>
      _subtitleBrowser.dragEnd(-downwardVelocity);

  /// 手机画面中间三分之一的上滑手势，交给 fork 的移动控制条；设置里关掉时为 null，
  /// 亮度 / 音量恢复各占一半。
  MaterialCenterVerticalSwipe? get _subtitleBrowserSwipe =>
      _asbConfig.subtitleBrowserSwipeGesture
      ? MaterialCenterVerticalSwipe(
          // 没有字幕时中间这一份仍归亮度 / 音量。
          enabled: () => _subtitleBrowserAvailable,
          onStart: _subtitleBrowser.dragStart,
          onUpdate: _dragSubtitleBrowserBy,
          onEnd: _endSubtitleBrowserDrag,
        )
      : null;

  /// 把浏览器叠到播放区 [child] 上。[windowHost]：窗口页那处（桌面全屏时另有一处在全屏
  /// 路由里），两处只让看得见的画。
  Widget _withSubtitleBrowser(
    VideoPlayerController controller,
    Widget child, {
    required bool windowHost,
  }) => VideoSubtitleBrowserHost(
    controller: _subtitleBrowser,
    enabled: () => windowHost != _isVideoFullscreenRoute,
    overlay: (BuildContext _) => _buildOsdOverlay(),
    builder: (BuildContext context) => FocusScope(
      autofocus: true,
      child: ValueListenableBuilder<SubtitleBrowserMineRange?>(
        valueListenable: _subtitleBrowserMine,
        builder:
            (BuildContext context, SubtitleBrowserMineRange? mine, Widget? _) =>
                _buildSubtitleBrowserPage(context, controller, mine),
      ),
    ),
    child: child,
  );

  Widget _buildSubtitleBrowserPage(
    BuildContext context,
    VideoPlayerController controller,
    SubtitleBrowserMineRange? mine,
  ) {
    final ColorScheme cs = _videoChromeColorScheme(context);
    return VideoSubtitleBrowserView(
      background: VideoSubtitleJumpPanel.columnSurfaceColor(
        context,
        colorScheme: cs,
      ),
      safeInsets: obstructedSafeInsets(
        MediaQuery.paddingOf(context),
        sensorHousingEdge.value,
      ),
      listBuilder: (BuildContext context, double width, EdgeInsets insets) =>
          _buildSubtitleJumpPanel(
            controller,
            key: const ValueKey<String>('video-subtitle-browser-panel'),
            width: width,
            safeInsets: insets,
            colorScheme: cs,
            browser: VideoSubtitleBrowserConfig(
              onBack: _subtitleBrowser.close,
              onMineCue: _startSubtitleBrowserMine,
              secondaryTextOf: _subtitleBrowserSecondaryText,
              episodeLabel: _subtitleBrowserEpisodeLabel,
              mineRange: mine == null
                  ? null
                  : (startMs: mine.startMs, endMs: mine.endMs),
              onHeaderDragStart: (DragStartDetails _) =>
                  _subtitleBrowser.dragStart(),
              onHeaderDragUpdate: (DragUpdateDetails details) =>
                  _dragSubtitleBrowserBy(details.delta.dy),
              onHeaderDragEnd: (DragEndDetails details) =>
                  _endSubtitleBrowserDrag(details.velocity.pixelsPerSecond.dy),
            ),
          ),
      card: mine == null
          ? null
          : VideoSubtitleMiningCard(
              // 同一次长按里改范围不换卡，再长按别的行才换。
              key: ObjectKey(_subtitleBrowserMineSession),
              initialRange: mine,
              fontFamily: appModel.subtitleFontFamily,
              textScale: _videoUiScale,
              lookup: _matchSubtitleBrowserWord,
              previewBuilder:
                  (
                    BuildContext _,
                    SubtitleBrowserWordMatch match,
                    VoidCallback onReady,
                  ) => VideoSubtitleMinePreview(
                    key: _subtitleBrowserPreview,
                    result: match.result,
                    onReady: onReady,
                  ),
              onRangeChanged: (SubtitleBrowserMineRange next) =>
                  _subtitleBrowserMine.value = next,
              onMine: _mineFromSubtitleBrowser,
              onClose: () => _subtitleBrowserMine.value = null,
            ),
    );
  }

  String? get _subtitleBrowserEpisodeLabel {
    if (!_isPlaylist) return null;
    final List<VideoEpisodeEntry> episodes = _episodePanelEntries();
    if (_currentEpisode < 0 || _currentEpisode >= episodes.length) return null;
    final String title = episodes[_currentEpisode].title.trim();
    return title.isEmpty ? null : title;
  }

  /// 副字幕设了模糊 / 隐藏时不把译文摆在每行下面：那是用户自己选的「先别给我看」。
  String _subtitleBrowserSecondaryText(AudioCue cue) {
    final VideoPlayerController? controller = _controller;
    if (controller == null ||
        _prefs.videoSecondarySubtitleObscureMode !=
            VideoSubtitleObscureMode.none) {
      return '';
    }
    return subtitleBrowserSecondaryText(
      cue,
      controller.secondaryCues,
      secondaryShiftMs:
          controller.effectiveSecondaryDelayMs - controller.delayMs,
    );
  }

  /// 长按一行（或点行尾「制卡」）：例句从正在播放的那句连到这一句。
  void _startSubtitleBrowserMine(AudioCue cue, int graphemeIndex) {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !_discExtractionAllowed(controller)) return;
    final List<AudioCue> cues = controller.cues;
    final int current = resolveFollowCueIndex(
      cues: cues,
      currentCueIndex: controller.currentCueIndex,
      positionMs: subtitleListPositionMs(controller),
      follow: true,
    );
    final SubtitleBrowserMineRange? range = SubtitleBrowserMineRange.fromPress(
      sentences: subtitleBrowserSentences(cues),
      pressed: cue,
      current: current < 0 ? null : cues[current],
      grapheme: graphemeIndex,
    );
    if (range == null) return;
    _subtitleBrowserMineSession = Object();
    _subtitleBrowserMine.value = range;
  }

  /// 例句第 [grapheme] 个字起，用现有词典最长匹配取词（不引分词器）。
  Future<SubtitleBrowserWordMatch?> _matchSubtitleBrowserWord(
    String text,
    int grapheme,
  ) async {
    final ({int start, String term}) span = subtitleLookupSpan(text, grapheme);
    if (span.term.isEmpty) return null;
    final DictionarySearchResult result;
    try {
      result = await ref
          .read(dictionaryLookupProvider)
          .lookup(
            LookupQuery(rawTerm: span.term, maxTerms: appModel.maximumTerms),
          );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('VideoSubtitleBrowser.lookup', error, stack);
      return null;
    }
    final ({String expression, String reading})? headword = leadingHeadwordOf(
      result,
    );
    if (headword == null) return null;
    final int count = lookupMatchedGraphemes(
      span.term,
      lookupHighlightCharCount(
        result: result,
        searchTerm: span.term,
        language: JapaneseLanguage.instance,
      ),
    );
    return SubtitleBrowserWordMatch(
      start: span.start,
      count: math.max(count, 1),
      expression: headword.expression,
      reading: headword.reading,
      result: result,
    );
  }

  /// 点「制卡」：把范围写进多句草稿，走查词弹窗点「+」的同一个落卡入口
  /// （[_onMineEntryImpl]），图片固定取停住的这一帧。
  Future<bool> _mineFromSubtitleBrowser(
    SubtitleBrowserMineRange range,
    SubtitleBrowserWordMatch match,
  ) async {
    final Map<String, String>? payload = await _subtitleBrowserPreview
        .currentState
        ?.payloadFor(expression: match.expression, reading: match.reading);
    final VideoPlayerController? controller = _controller;
    if (!mounted || controller == null) return false;
    if (payload == null) {
      _showOsd(
        t.favorites_batch_mine_render_failed,
        severity: ToastSeverity.error,
      );
      return false;
    }
    await writeDictionaryMediaCache(payload['dictionaryMedia'] ?? '');
    if (!mounted) return false;
    MiningDraftSentence entry(SubtitleBrowserSentence sentence) =>
        MiningDraftSentence(
          sentence: sentence.text,
          audioRange: AudioPlaybackRange(
            audioFileIndex: 0,
            startMs: sentence.startMs,
            endMs: sentence.endMs,
          ),
        );
    _lastLookupPositionMs = controller.positionMs;
    // 卡拉 OK 合成的整句行不在字幕流里，仍是主字幕轴上的一句。
    _lastLookupCue = range.wordCue;
    _lastLookupSentence = range.anchor.text;
    _miningDraft
      ..clear()
      ..setContext(
        prev: <MiningDraftSentence>[
          for (final SubtitleBrowserSentence s in range.before) entry(s),
        ],
        next: <MiningDraftSentence>[
          for (final SubtitleBrowserSentence s in range.after) entry(s),
        ],
      );
    final MinePopupResult result = await _onMineEntryImpl(
      MiningRequestOverrides.attach(
        payload,
        MiningRequestOverrides(
          videoImageMode: VideoMiningImageMode.currentFrame.wireName,
        ),
      ),
    );
    return result.accepted || result.queued;
  }
}
