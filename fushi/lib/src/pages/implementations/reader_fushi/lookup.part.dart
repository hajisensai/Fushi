// GENERATED-NOTE: extracted from reader_fushi_page.dart (TODO-589 batch3).
part of '../reader_fushi_page.dart';

/// lookup (查词 / text-selection → dictionary) domain helpers extracted via
/// part-of (TODO-589 batch3); shared private scope. Behaviour-preserving:
/// bodies are byte-for-byte verbatim except the two `setState(` calls in
/// `_checkFavoriteStatus` forwarded through the main shell `_rebuild(` helper
/// (extensions cannot call the @protected State.setState directly); no class
/// static is referenced, so no static qualification was needed.
///
/// Two members stay in the main shell, lifted out of this method group:
/// the `@override onAllPopupsDismissed` (Dart extensions cannot satisfy a
/// superclass virtual contract) and `_runLookupAndHighlight` (it calls the
/// `@protected` `BaseSourcePageState.prunePopupStack`, which the analyzer
/// rejects from an extension body — `invalid_use_of_protected_member`). Both
/// remain reachable from here via the shared private class scope.
extension _ReaderLookup on _ReaderFushiPageState {
  // ── Text Selection → Dictionary ───────────────────────────────────

  /// [fromHover]（默认 false）透传给 [ReaderSelectionScripts.selectInvocation]：
  /// true 表示悬停查词路径（onShiftHover / onDismissBarrierHover），命中空白不再
  /// fire `onTapEmpty`（TODO-851，消操作栏闪烁）；false 是真点击路径，行为不变。
  Future<void> _selectTextAt(
    double cssX,
    double cssY, {
    bool fromHover = false,
  }) async {
    // 坐标是「用户正在看的那份文档」的局部 CSS 坐标：歌词覆盖层在场时是歌词
    // WebView，否则是正文（[_surfaceController] / [_surfaceWebViewKey] 同口径）。
    final InAppWebViewController? surface = _surfaceController;
    if (surface == null) return;
    const int maxLength = 400;
    try {
      await surface.evaluateJavascript(
        source: ReaderSelectionScripts.selectInvocation(
          cssX,
          cssY,
          maxLength,
          fromHover: fromHover,
        ),
      );
    } catch (e, stack) {
      // TODO-678（BUG-005 同根因）：onTap / onShiftHover / onDismissBarrierHover
      // 都 fire-and-forget 调本方法（不 await、不 catch），半销毁 WebView 上
      // evaluateJavascript 抛 MissingPluginException 会无主逃当前 zone。`_controller
      // != null` 防不了通道已废，必须就地兜底；选词失败 no-op，不影响后续手势。
      ErrorLogService.instance.log('ReaderFushi.selectTextAt.eval', e, stack);
    }
  }

  /// BUG-712 ①：把点词门控（chrome 可见性 / highlightOnTap）只读镜像同步进阅读器
  /// JS 的 `window.__fushiTapGate`。Dart 是唯一写者：初始值随 setup 脚本注入，
  /// 之后 chrome 翻转（[_toggleChrome]）与设置热更新
  /// （onSettingsChangedLive）各刷一次。JS 侧据此在 tap 命中时直接 selectText
  /// （砍掉 onTap→Dart→eval 来回）；镜像缺失时 JS 回落旧 onTap 链，行为安全。
  /// fire-and-forget：半销毁 WebView 的 eval 异常就地吞掉（同 [_selectTextAt] 成例）。
  void _syncTapGateJs() {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    final bool lookup = ReaderFushiSource.instance.highlightOnTap;
    try {
      controller
          .evaluateJavascript(
            source:
                'window.__fushiTapGate = '
                '{ chrome: $_tapGateChrome, lookup: $lookup, maxLen: 400 };',
          )
          .catchError((Object e, StackTrace s) {
            ErrorLogService.instance.log('ReaderFushi.syncTapGate', e, s);
            return null;
          });
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.syncTapGate', e, stack);
    }
  }

  /// "Pause on lookup": a lookup opened, from the in-page popup path
  /// ([_handleTextSelected], [PlaybackHoldReason.lookup]) or on the
  /// dual-screen companion (any lookup it shows while this page owns the
  /// context, incl. ones started on its transcript,
  /// [PlaybackHoldReason.companionLookup]). Pauses a playing audiobook and
  /// owes it a resume, paid when every lookup has closed
  /// ([_releaseLookupPause]). Idempotent: an already paused audiobook is left
  /// alone.
  void _pauseForLookup(PlaybackHoldReason reason) {
    _lookupHolds.acquire(
      reason,
      pause: ReaderFushiSource.instance.pauseOnLookup,
    );
  }

  /// The in-page popup stack closed (from [onAllPopupsDismissed]). A
  /// companion lookup still open for this page keeps the pause: its close
  /// resumes ([_companionLookupClosed]).
  void _clearLookupState() {
    _releaseLookupPause(PlaybackHoldReason.lookup, resume: true);
  }

  /// The companion's lookup for this page closed ([resume]: the user closed
  /// it) or went away with it ([resume] false). An in-page popup still open
  /// keeps the pause: its close resumes.
  void _companionLookupClosed({required bool resume}) {
    if (!mounted) return;
    _releaseLookupPause(PlaybackHoldReason.companionLookup, resume: resume);
  }

  /// [reason] lets go of the audiobook. The last holder letting go plays it
  /// again when [resume] (the lookup was closed, see
  /// [_resumeAudiobookAfterLookup]); otherwise the owed resume is only
  /// dropped and it stays paused.
  void _releaseLookupPause(PlaybackHoldReason reason, {required bool resume}) {
    final bool owed = _lookupHolds.resumeOwed;
    final bool resumed = _lookupHolds.release(reason, resume: resume);
    if (owed && !resumed && !_lookupHolds.resumeOwed) _lookupPauseDebtDropped();
  }

  /// 制卡后「关闭弹窗、不续播」: drops the owed resume; the holders keep
  /// holding and their close no longer plays.
  void _dropLookupPauseDebt() {
    if (!_lookupHolds.resumeOwed) return;
    _lookupHolds.surrender();
    _lookupPauseDebtDropped();
  }

  void _lookupPauseDebtDropped() {
    _lookupRestartCue = null;
    // The lyrics overlay reads playbackHeldForLookup: rebuild for it.
    _rebuild(() {});
  }

  /// [PlaybackHoldTarget.resume] of the audiobook: the lookup holds are all
  /// released and the pause was theirs.
  void _resumeAudiobookAfterLookup() {
    final AudiobookPlayerController? ctrl = _audiobookController;
    if (ctrl != null) {
      // 恢复是异步的（激活链 + 等播放器真正起播）：在途期间仍算查词「按住」，
      // 否则歌词覆盖层会在「已不按住、还没在播」的间隙里把它当成用户暂停、复位
      // 底栏并重排（awLXfD49Ep）。播放器真的起播、或这次激活不会起播（被拒 /
      // 已请求停止）时撤掉——不能等 `play()` 的 Future：原生后端上它挂到下一次
      // 暂停才完成，会把恢复后的整段播放都记成「按住」（见 lookupResumeHoldReleased）。
      _lookupResumeInFlight = true;
      // 查词后从句首重播：页内弹窗查词记下了 [_lookupRestartCue]；副屏伴侣查词不走
      // 选区解析，没有它，退到暂停时正在播的句子（lookupRestartCue 的 currentCue）。
      final AudioCue? restartCue = lookupRestartCue(
        restartEnabled: ReaderFushiSource.instance.restartSentenceAfterLookup,
        alreadyPlaying: ctrl.isPlaying,
        lookupCue: _lookupRestartCue,
        currentCue: ctrl.currentCue,
      );
      _lookupRestartCue = null;
      final Future<void> resumed = restartCue == null
          ? ctrl.play()
          : _resumeLookupFromSentence(ctrl, restartCue);
      unawaited(
        resumed.catchError((Object e, StackTrace stack) {
          ErrorLogService.instance.log('ReaderFushi.lookupResume', e, stack);
        }),
      );
      unawaited(
        lookupResumeHoldReleased(
          playback: ctrl,
          isPlaying: () => ctrl.isPlaying,
          resume: resumed,
        ).then((_) {
          if (!mounted || !_lookupResumeInFlight) return;
          // 覆盖层读 playbackHeldForLookup：撤掉按住要重建，不靠控制器之后碰巧 notify。
          _rebuild(() => _lookupResumeInFlight = false);
        }),
      );
    }
    // BUG-1344：DOM/CSS 选区由整栈关闭的异步收尾显式 await；不能在这里
    // fire-and-forget 后马上 reclaim 焦点，否则 macOS WKWebView 会把失焦灰选区绘在
    // 清理完成之前并残帧。
  }

  /// 查词后「从句首重播」：先跳到 [cue] 句首，再走与原地续播同一个 `play()`。
  /// 不用 `playCueAndContinue`：它的 Future 在起播之前就完成，查词按住
  /// （[lookupResumeHoldReleased]）会提前撤掉；这里返回的仍是 `play()` 的 Future。
  /// 跳句定位失败（对齐数据无效）时 `skipToCue` 原地不动，照常原地续播。
  Future<void> _resumeLookupFromSentence(
    AudiobookPlayerController ctrl,
    AudioCue cue,
  ) async {
    await ctrl.skipToCue(cue);
    // await 期间用户可能退出有声书（控制器被换掉 / dispose）。
    if (!mounted || !identical(_audiobookController, ctrl)) return;
    await ctrl.play();
  }

  /// 清除 WebView 内的选区高亮（[ReaderSelectionScripts.clearInvocation]）。
  /// 半销毁 WebView 上 evaluateJavascript 抛 MissingPluginException，就地吞掉并
  /// 记日志：调用方会 await，但平台视图销毁竞态仍应 no-op，不能阻断焦点归还。
  Future<void> _clearSelectionJs() async {
    try {
      await _surfaceController?.evaluateJavascript(
        source: ReaderSelectionScripts.clearInvocation(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.clearLookupState.eval',
        e,
        stack,
      );
    }
  }

  Future<void> _highlightAndShowPopup(
    int highlightCount,
    Rect fallbackRect,
  ) async {
    // BUG-717 ②：把「显示弹窗」与「正文高亮 eval」解耦。旧实现先 `await` 高亮 eval（打在
    // 正在渲染 EPUB 的大 reader WebView 上，其忙于分页/滚动/渲染时每次 JS 往返 stall 到
    // 数十 ms），`finally` 才 `showDeferredPopup` —— 弹窗显示 + 弹窗 WebView 内容注入被
    // 死死串在繁忙大 WebView 之后，是 app 内查词比 app 外覆盖窗慢数倍的主乘数。
    //
    // 现改为：先用原始选区 rect **立即显示**（弹窗 WebView 注入与下面的高亮 eval 分属两个
    // WebView、并行不争用），高亮 eval 异步回来拿到精修后的词 bbox 再经 [reanchorTopPopup]
    // 重锚（多字去屈折时高亮比选区宽，重锚保证弹窗不覆盖被查词 BUG-767；代次守卫防迟到
    // 回调错位到新查词弹窗）。高亮副作用（正文里高亮被查词）随之从「弹窗前」变「弹窗后
    // ~一跳」，与 app 外一致（app 外根本不在正文高亮）。
    final int generation = activeLookupGeneration;
    showDeferredPopup(selectionRect: fallbackRect);
    final InAppWebViewController? surface = _surfaceController;
    if (highlightCount <= 0 || surface == null) return;
    try {
      final raw = await surface.evaluateJavascript(
        source: ReaderSelectionScripts.highlightInvocation(highlightCount),
      );
      if (!mounted) return;
      final rect = ReaderSelectionScripts.highlightRectFromResult(
        raw,
        topOffset: 0,
      );
      if (rect != null) {
        reanchorTopPopup(_surfaceRectToPage(rect), generation);
      }
    } catch (e, stack) {
      // BUG-005 同根因（TODO-678）：WebView 半销毁（页面 teardown / 设置 reload 重建
      // 瞬态）时其 per-instance method channel 的 setMethodCallHandler(null) 已摘除，
      // evaluateJavascript 抛 MissingPluginException。`_controller != null` 守卫只防
      // null，防不了通道已废 —— 必须 try/catch 兜底。弹窗已显示，重锚失败仅停在选区
      // rect（查词弹窗不中断）。
      ErrorLogService.instance.log(
        'ReaderFushi.highlightAndShowPopup.eval',
        e,
        stack,
      );
    }
  }

  /// Sends a tapped word to the companion: the whole sentence with the tapped
  /// index (so the Lookup tab can scan from it and mine the sentence), or the
  /// selected text when the page reported no sentence. A controller lookup's
  /// capped [query] cuts the scanned source at the cap
  /// ([readerControllerCompanionLookup]).
  Future<bool> _routeLookupToCompanion(
    ReaderSelectionData data, {
    String? query,
  }) {
    final ({String text, int charIndex, String sentence}) args =
        readerControllerCompanionLookup(
          text: data.text,
          sentence: data.sentence,
          sentenceOffset: data.sentenceOffset,
          query: query,
        );
    return routeCompanionLookup(
      text: args.text,
      charIndex: args.charIndex,
      sentence: args.sentence,
    );
  }

  /// 选词来源：JS 回传的 `fromHover`（Shift 悬停 / 悬停查词）是悬停，其余是明确的
  /// 点击 / 按键。
  LookupOrigin _lookupOriginOf(ReaderSelectionData data) =>
      data.fromHover ? LookupOrigin.hover : LookupOrigin.explicit;

  /// ssJjbvbAbs：把正文选区换成从被点字起扫的那份（[resolveRubySnapSelection] 判定
  /// ruby 组首查到的词覆盖不到被点的字时调）。半销毁 WebView 上 eval 抛异常时记日志并
  /// 当作没换成——查词按吸附后的选区继续，查的与亮的仍是同一份。
  Future<bool> _adoptRubySnapTap(String expectedText) async {
    final InAppWebViewController? surface = _surfaceController;
    if (surface == null) return false;
    try {
      final Object? raw = await surface.evaluateJavascript(
        source: ReaderSelectionScripts.adoptRubySnapTapInvocation(expectedText),
      );
      return raw == 'true';
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.adoptRubySnapTap.eval',
        e,
        stack,
      );
      return false;
    }
  }

  /// A word was selected in the book / lyrics (tap, hover, keyboard caret,
  /// controller lookup mode). A pending controller lookup
  /// ([_ReaderControllerLookupTarget.lookupAtCursor]) is claimed here by the
  /// token its payload carries ([controllerLookup], null for tap / hover /
  /// keyboard-caret payloads): its cap
  /// cuts the query and it gets the match length back in graphemes (0 when
  /// nothing matched; measured locally when the lookup went to the companion).
  Future<void> _handleTextSelected(
    ReaderSelectionData data, {
    Object? controllerLookup,
  }) async {
    final ReaderControllerLookupRequest? controller = _controllerLookupTarget
        ?._claim(controllerLookup);
    int matched = 0;
    try {
      if (data.text.isEmpty) {
        return;
      }
      // Dual-screen companion: when it is up the lookup opens on the second
      // screen's Lookup tab and the page shows no popup (no popup highlight:
      // its undo is tied to the popup closing). "Pause on lookup" still
      // applies: the companion registry runs [_pauseForLookup] when it takes
      // the lookup and the panel's close resumes ([_companionLookupClosed]).
      // Same path for paginated, continuous and vn modes and the audiobook
      // view. The synchronous check keeps the single-screen path free of an
      // await.
      //
      // ruby 组首吸附只是先试：组首查到的词覆盖不到被点的字（义训「じょうろ鼬」点「鼬」）就改用
      // 从被点字起扫的选区，伴屏路由与下面的查词 / 高亮 / 句子与偏移缓存都跟随最终采用的这一份
      // （伴屏按 sentenceOffset 扫词，必须在判定之后发，否则伴屏查到的还是「じょうろ」）。
      data = await resolveRubySnapSelection(
        data,
        matchedLength: lookupMatchedCharCount,
        adoptTapStart: _adoptRubySnapTap,
      );
      if (!mounted) return;
      // 手柄查词模式的选区右端上限：把从光标起扫到的查询词截到 maxGraphemes 个字素，
      // 其它（句子、偏移、高亮起点）不变。点按 / 悬停 / 键盘光标查词没有 controller，原样。
      if (controller != null) {
        _controllerLookupTarget?._recordScanned(data.text);
      }
      final ({String text, List<FushiRubySpan> rubySpans}) query =
          readerControllerCappedQuery(
            data.text,
            data.rubySpans,
            maxGraphemes: controller?.maxGraphemes,
          );
      if (_companion.isActive &&
          await _routeLookupToCompanion(data, query: query.text)) {
        // 副屏查词页自己扫词、不回报命中长度：手柄查词模式要的命中长度由本机按
        // 同一查询量（走查词缓存，不弹窗不记历史），与歌词 / 视频 / 漫画同一入口。
        if (controller != null && mounted) {
          matched = await measureLookupMatchGraphemes(
            ref.read(dictionaryLookupProvider),
            query.text,
            rubySpans: query.rubySpans,
          );
        }
        return;
      }
      if (!mounted) return;
      _removeSelectionActionBar();
      // TODO-393 / BUG-缓存串味：每次新查词（换词 / 换句）都从「只制当前句」起步，丢弃
      // 上一个词的「上 N 句 / 下 N 句」上下文选择。热槽 WebView 复用使弹窗 DOM 不重载，
      // 草稿若不在此清空，上一个词攒的上下文会带到下一个词的卡（用户报「弹窗会缓存」）。
      _miningDraft.clear();

      _pauseForLookup(PlaybackHoldReason.lookup);

      final Map<String, double>? rect = data.rect;
      final Rect selectionRect = rect != null
          ? _surfaceRectToPage(
              Rect.fromLTWH(
                rect['x'] ?? 0,
                rect['y'] ?? 0,
                rect['width'] ?? 0,
                rect['height'] ?? 0,
              ),
            )
          : Rect.fromCenter(
              center: Offset(
                MediaQuery.of(context).size.width / 2,
                MediaQuery.of(context).size.height / 2,
              ),
              width: 1,
              height: 1,
            );

      // TODO-956：契约——选中可见词 ⇒ currentSentence 必非空。data.sentence 在歌词 /
      // 合成有声书 / 竖排空段 DOM 等模式可能回空（即便 JS 已有块级 textContent 兜底），
      // 而 data.text 由本方法开头 `if (data.text.isEmpty) return;` 守卫保证非空。空 sentence
      // 时退回选中的词，杜绝收藏读点（chrome.part.dart）误报「未选择句子」。
      if (_lyricsMode) {
        appModel.currentMediaSource?.setCurrentSentence(
          selection: FushiTextSelection(
            text: ReaderSelectionScripts.resolveCurrentSentenceText(
              data.sentence,
              data.text,
            ),
          ),
        );
        _cachedSentenceOffset = data.sentenceOffset;
        _cacheMatchableSelection(data);
        _cachedSelectionRange = null;
        _cachedSentenceRange = null;
        _cachedSelectionSectionIndex = null;
        _lookupCue = null;
        // 歌词点词不带插图：上一次正文原生选区抽出的图不属于这次查词，留着会被
        // 片段导出渲进这张卡。
        _resetSelectionImages();
        try {
          // TODO-678（BUG-005 同根因）：把歌词 cue context 的 evaluateJavascript 纳入
          // try —— 半销毁 WebView 上它抛 MissingPluginException，此前 eval 在 try 之外
          // 会让整个歌词查词分支（含 _runLookupAndHighlight）被打断、弹窗不显示。纳入后
          // 失败则 _lookupCue 退回 currentCue fallback，查词照常继续。
          // 查词卡顿：歌词文档选词时已把 `__lyricsCueContext` 同步放进 payload
          // （fireTextSelected），直接用它，省掉查词前对歌词 WebView 的一次 eval 来回。
          // payload 不带这个键（正文文档 / 旧 payload）才回去读一次，行为与旧实现一致。
          final Map<String, dynamic>? ctx;
          if (data.carriesLyricsCueContext) {
            ctx = data.lyricsCueContext;
          } else {
            final Object? ctxRaw = await _lyricsController?.evaluateJavascript(
              source: 'JSON.stringify(window.__lyricsCueContext || null)',
            );
            ctx = ctxRaw is String && ctxRaw != 'null'
                ? jsonDecode(ctxRaw) as Map<String, dynamic>
                : null;
          }
          if (ctx != null) {
            final String? fragId = ctx['textFragmentId'] as String?;
            final int? cueIdx = (ctx['cueIndex'] as num?)?.toInt();
            if (fragId != null && fragId.isNotEmpty) {
              final SubtitleRematchFragment? frag =
                  SubtitleRematchCodec.tryDecode(fragId);
              if (frag != null) {
                _cachedMatchableSelectionRange = (
                  offset: frag.normCharStart,
                  length: frag.normCharEnd - frag.normCharStart,
                  text: data.text,
                );
                _cachedMatchableSentenceRange = (
                  offset: frag.normCharStart,
                  length: frag.normCharEnd - frag.normCharStart,
                );
                final StudySpan? studyRange = _studyRangeForAudioFragment(frag);
                // 选区 / 句范围存的是收藏与制卡要落库的学习单位坐标（冻结口径），
                // 在这里离开类型。
                _cachedSelectionRange = studyRange == null
                    ? null
                    : (
                        offset: studyRange.offset.value,
                        length: studyRange.length,
                        text: data.text,
                      );
                _cachedSentenceRange = studyRange == null
                    ? null
                    : (
                        offset: studyRange.offset.value,
                        length: studyRange.length,
                      );
                // BUG-492：歌词 cue 选区所属章号取自 fragment（与 _lookupSectionIndex 同源）。
                _cachedSelectionSectionIndex = frag.sectionIndex;
              }
            }
            if (cueIdx != null &&
                cueIdx >= 0 &&
                cueIdx < _lyricsCueList.length) {
              _lookupCue = _lyricsCueList[cueIdx];
            }
          }
        } catch (e, stack) {
          ErrorLogService.instance.log(
            'ReaderFushi.lyricsCueContext',
            e,
            stack,
          );
        }
        _lookupCue ??= _audiobookController?.currentCue;
        if (_lookupHolds.resumeOwed) _lookupRestartCue = _lookupCue;
        _syncCueSentence();
        matched = lookupMatchedGraphemes(
          query.text,
          await _runLookupAndHighlight(
            query.text,
            selectionRect,
            origin: _lookupOriginOf(data),
            rubySpans: query.rubySpans,
          ),
        );
        _checkFavoriteStatus();
        return;
      }

      // cue 解析三级回退，从最强的判据开始：
      // ① `audioCuePayload` 是 JS 在点击处直接回传的 **cue 身份**
      //    （`fushiReader.cueIdAtPoint` 的 `{type:'sid'|'frag', id}`），不做任何坐标
      //    运算，对本轮修的「学习单位 / 音频 UTF-16 两套坐标混用」天然免疫；
      // ② 没有 payload 的书（DOM 里不带 cue id）退到按**音频坐标** matchableOffset
      //    在本章 cue 的 fragment 区间里反查——比原先按句子文本找精确；
      // ③ 仍无命中再退到句子文本匹配（见下方 _findCueForSentence）。
      // 与选区操作条「从此句播放」/ 查词状态填充共用 [_cueForSelectionData]，三条路径对
      // 同一处选区永远认同一句。
      //
      // BUG-4824：整组选区状态（句子、句偏移、cue、选区 / 句子范围、所属章号）在
      // `await` 查词**之前**一次写齐，写点是与拖选菜单 / 原生选区共用的
      // [_applyLookupStateFromSelectionData]。原先范围与章号写在 await 之后：查词在飞时
      // 是「新句子 + 新 cue + 旧选区范围」，连点两个词时先点那次的尾段还会在后点那次
      // 之后落下，留下与弹窗不符的范围（收藏 / 制卡 / 导出都读它）。
      _applyLookupStateFromSelectionData(data);
      if (_lookupHolds.resumeOwed) _lookupRestartCue = _lookupCue;
      _syncCueSentence();

      matched = lookupMatchedGraphemes(
        query.text,
        await _runLookupAndHighlight(
          query.text,
          selectionRect,
          origin: _lookupOriginOf(data),
          rubySpans: query.rubySpans,
        ),
      );
      _checkFavoriteStatus();
    } finally {
      controller?.complete(matched);
    }
  }

  Future<void> _checkFavoriteStatus() async {
    final String sentence =
        appModel.currentMediaSource?.currentSentence.text ?? '';
    if (sentence.isEmpty) {
      if (_currentSentenceIsFavorited) {
        _rebuild(() => _currentSentenceIsFavorited = false);
      }
      return;
    }
    final sentenceRange =
        _cachedSentenceRange ??
        (_cachedSelectionRange != null
            ? (
                offset: _cachedSelectionRange!.offset,
                length: _cachedSelectionRange!.length,
              )
            : null);
    // BUG-494：拿匹配条目的精确 id（未收藏 → null），供 toggle 用 removeById 精确删单条。
    final String? matchedId =
        await FavoriteSentenceRepository(appModel.database).matchedFavoriteId(
          text: sentence,
          bookKey: widget.bookKey,
          sectionIndex: _favoriteSectionIndex,
          normCharOffset: sentenceRange?.offset,
        );
    final bool favorited = matchedId != null;
    if (mounted && favorited != _currentSentenceIsFavorited) {
      _rebuild(() => _currentSentenceIsFavorited = favorited);
    }
  }

  /// 把「当前可交互文档」WebView 的局部矩形映射成页面主 Stack 坐标（查词弹窗的
  /// 定位坐标系）。正文 WebView 铺满 Stack、原点重合，映射为恒等；歌词 WebView
  /// 在覆盖层的歌词栏里（宽屏是右栏），必须加上它相对 Stack 的偏移，否则弹窗会
  /// 落到左栏封面上。RenderBox 不可用时原样返回（退化为旧行为，不崩）。
  Rect _surfaceRectToPage(Rect local) {
    if (!_lyricsMode) return local;
    final RenderObject? web = _lyricsWebViewKey.currentContext
        ?.findRenderObject();
    final RenderObject? stack = _pageStackKey.currentContext
        ?.findRenderObject();
    if (web is! RenderBox ||
        stack is! RenderBox ||
        !web.attached ||
        !stack.attached ||
        !web.hasSize) {
      return local;
    }
    final Offset origin = stack.globalToLocal(web.localToGlobal(Offset.zero));
    return local.shift(origin);
  }
}
