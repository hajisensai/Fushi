part of '../reader_fushi_page.dart';

/// 连续模式章节无缝衔接的 Dart 侧（反馈 R7k887yaJI ③，设计见
/// `docs/specs/2026-11-07-continuous-seamless-chapters-design.md`）。
///
/// JS 模块（`reader_seamless_chapters_script.dart`）在同一文档里挂前后章；用户滚过章界
/// 时它把邻章「晋升」为活动章（DOM 搬家 + 引擎重建索引，一个任务内同步完成），再回调
/// `onSeamlessChapterActivated(to, from, seq)`。这里把阅读器状态换到新章：章号、导航
/// 代际、阅读账本、有声书、按章下发的 cue / 高亮，最后 `ack` 解除 JS 的进度闸。
extension _ReaderSeamlessChapters on _ReaderFushiPageState {
  /// 本次文档的无缝衔接配置（[ReaderEngineConfig] 的三个字段）。开关关、非连续模式、
  /// 双页图片文档时恒为「关」，JS 模块整段不装。
  ({bool active, int index, List<ReaderSeamlessChapterEntry> order})
  _seamlessEngineConfig({required bool continuousMode}) {
    final ReaderSettings s = _settings!;
    final EpubBook? book = _session.book;
    final bool active =
        book != null &&
        readerSeamlessChaptersActive(
          continuousMode: continuousMode,
          settingEnabled: s.continuousSeamlessChapters,
          spreadDocument: _spreadDocumentLoaded,
        );
    if (!active) {
      return (
        active: false,
        index: -1,
        order: const <ReaderSeamlessChapterEntry>[],
      );
    }
    final EpubSpreadMap? map = _session.spreadMap;
    return (
      active: true,
      index: _currentChapter,
      order: readerSeamlessChapterOrder(
        chapterCount: book.chapters.length,
        urlOf: _chapterUrl,
        isAbsorbed: map?.isAbsorbedImageChapter,
      ),
    );
  }

  Future<void> _onSeamlessChapterActivated({
    required int to,
    required int from,
    required int seq,
  }) async {
    final EpubBook? book = _session.book;
    final InAppWebViewController? controller = _controller;
    if (!mounted || book == null || controller == null) return;
    final bool valid =
        to >= 0 &&
        to < book.chapters.length &&
        from == _currentChapter &&
        _settings?.isContinuousMode == true &&
        _settings?.continuousSeamlessChapters == true &&
        !_restoreInFlight &&
        _readerContentReady;
    if (!valid) {
      // 两边对不上（JS 换章时 Dart 正在导航 / 刚切了模式或开关）：不在不一致的状态上
      // 继续，整章重载到 JS 认为的活动章，由现有恢复链收敛。
      debugPrint(
        '[ReaderFushi] seamless activation rejected: to=$to from=$from '
        'current=$_currentChapter restoreInFlight=$_restoreInFlight '
        'ready=$_readerContentReady',
      );
      if (to >= 0 && to < book.chapters.length && !_restoreInFlight) {
        await _navigateToChapter(to, manual: true);
      }
      return;
    }

    // ── 同步部分：第一个 await 之前完成换章，之后到达的任何 JS 回调都看到新章号 ──
    studyDiag('reader', 'seamless → chapter=$to (leave current unit)');
    _progressPollTimer?.cancel();
    unawaited(_studyClock.flush());
    // 与 [_beginNavigation] 同一个采样点：离开那章的当前单元在离开这一刻结算。
    _readLedger.leave();
    // 在线书：阅读中途挂邻章时取回的字数（多半就是正要进的这一章）此刻才能换
    // ——上一章的单元刚结算完（BUG-4809）。
    _applyDeferredOnlineChapterCharCounts();
    _audiobook.controller?.noteManualReaderNavigation();
    // 代际 +1、章号换成 to、恢复目标与可信位置落在新章章首（位置机一次写齐）。
    _dispatchPosition(SeamlessSectionEntered(section: to));
    final int generation = _navigateGeneration;
    _pageTurn.enterSeamlessSection(fromChapter: from, toChapter: to);
    if (_jumpTargetSpan?.chapter != to) _jumpTargetSpan = null;
    _preciseLocateQueue.clear();
    _session.missingImages?.show(to);
    _rebuild(() {});

    bool stale() =>
        !mounted ||
        _navigateGeneration != generation ||
        !identical(controller, _controller);

    try {
      await controller.evaluateJavascript(
        source:
            'window.__fushiSeamless ? window.__fushiSeamless.ack($seq, $generation) : false',
      );
      if (stale()) return;

      // ── 按章重新下发章内数据（与 [_onChapterLoadComplete] 的章内部分同一套）──
      // ack 是代次握手（JS 侧从此用新代次上报），单独先发；其余章内数据先查齐，再拼成
      // 一次 evaluateJavascript（每段只隔离运行时异常；有语法错误时整批不执行，由成败表缺失
      // 归因，见 [ReaderInjectionBatch]）。
      final String? cuesJson = _audiobook.controller != null
          ? await _prepareSentenceAudioCuesJson()
          : null;
      final ({String script, void Function() commit})? audiobookBridge =
          _audiobook.controller != null
          ? await _prepareAudiobookBridge()
          : null;
      final List<FavoriteSentence> chapterFavs = await _mining
          .favoritesForSection(to);
      if (stale()) return;
      final ReaderInjectionResult injected = ReaderInjectionResult.parse(
        await controller.evaluateJavascript(
          source: ReaderInjectionBatch(<ReaderInjectionSegment, String>{
            if (cuesJson != null)
              ReaderInjectionSegment.sentenceAudioCues:
                  'window.fushiReader && '
                  'window.fushiReader.applySentenceAudioCues($cuesJson);',
            if (audiobookBridge != null)
              ReaderInjectionSegment.audiobookBridge: audiobookBridge.script,
            ReaderInjectionSegment.chapterHighlights: _chapterHighlightsScript(
              chapterFavs,
            ),
            ReaderInjectionSegment.resetImagePauseAnchor:
                AudiobookBridge.resetImagePauseAnchorInvocation,
            if (_caretOnReader)
              ReaderInjectionSegment.caretReanchor: readerCaretReanchorScript(
                to > from ? 'forward' : 'backward',
              ),
          }).script,
        ),
      );
      if (stale()) return;
      if (injected.succeeded(ReaderInjectionSegment.audiobookBridge)) {
        audiobookBridge?.commit();
      }
      await _applyJumpTargetMark();
      if (stale()) return;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.seamlessActivated', e, stack);
      return;
    }

    _audiobook.controller?.notifySectionRestoreCompleted(
      currentReaderSection: to,
      success: true,
    );
    _studyClock.ensure();
    _syncReaderPresence();
    unawaited(_refreshProgress());
    _startProgressPoll();
    final int? prefetchTarget = _htmlPrefetchTarget(to);
    if (prefetchTarget != null) _prefetchAdjacentChapter(prefetchTarget);
    unawaited(_prefetchAdjacentChapterImages(to + _pageTurn.advanceDirection));
  }
}
