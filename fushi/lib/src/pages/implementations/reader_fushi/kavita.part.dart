part of '../reader_fushi_page.dart';

/// 阅读器侧的 Kavita 进度同步接线：全部逻辑在 `media/kavita/kavita_epub_sync.dart`，
/// 本扩展只负责拿到阅读器的上下文（服务器清单、冲突弹窗、dispose 时机）。
extension _ReaderKavitaExtension on _ReaderFushiPageState {
  /// 为 Kavita 绑定书建同步会话（打开时拉取 + 决策）。非 Kavita 书直接返回。
  /// 任何失败只记日志，绝不影响开书。
  Future<void> _attachKavitaSync(FushiDatabase db, EpubBookRow row) async {
    if (!isKavitaBookMetadata(row.sourceMetadata)) return;
    // 登记「这本书正开在阅读器里」：后台进度对账跳过它，系列页关书后等它的最后
    // 一次推送（dispose 里 [ReaderBookSession.releaseKavita] 配对释放）。
    _session.markKavitaOpen();
    try {
      final KavitaEpubSyncSession? session = await KavitaEpubSyncSession.attach(
        db: db,
        row: row,
        servers: appModelNoUpdate.prefsRepo.kavitaServers,
        apiFor: KavitaApiRegistry.instance.apiFor,
        promptConflict:
            (KavitaProgress server, ReaderPositionRow? local) async {
              // 弹不出来不算用户看过。
              if (!mounted || local == null) {
                throw StateError('reader is gone');
              }
              return showKavitaProgressConflictDialog(
                context,
                localSection: local.sectionIndex,
                serverSection: server.pageNum,
              );
            },
        jumpTo: _jumpToKavitaSection,
        onSectionCountMismatch: (int serverSections, int localSections) {
          if (!mounted) return;
          FushiToast.show(
            msg: t.kavita_sync_section_mismatch(
              server: '$serverSections',
              local: '$localSections',
            ),
            severity: ToastSeverity.warning,
          );
        },
      );
      if (!mounted) {
        unawaited(session?.close());
        return;
      }
      _session.adoptKavitaSync(session);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi._attachKavitaSync', e, stack);
    }
  }

  /// 用户读到一半选了「使用 Kavita」：跳到第 [index] 章，确认到位才返回 true。
  ///
  /// 等同用户亲手跳章，不走 [_onExternalLanding] 那套让位规则。但手动跳章只在音频念完当前句
  /// 之前算数，之后跟读又把正文拉回音频所在的旧章；所以正在跟读时音频一起跳过去，与有声书
  /// 面板「章节」相同，歌词模式下的跳章也本来就是跳音频。
  Future<bool> _jumpToKavitaSection(int index) async {
    // 来源回看 / 临时浏览期间的位置不是阅读进度。
    if (!mounted || _suppressPositionPersist) return false;
    await _recordTextJumpDeparture(source: JumpSource.chapter);
    if (!mounted) return false;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (_lyrics.mode) {
      final AudioCue? first = _firstCueOfSection(index);
      if (ctrl != null && first != null) {
        await ctrl.skipToCue(first, jumpSource: JumpSource.chapter);
        if (!mounted) return false;
        if (_readingPositionFromCurrentCue()?.section == index) {
          _syncPositionFromCurrentCue();
          return true;
        }
      }
      // 歌词里没有这一章（或那一句定不出阅读位置）：只有正文到得了。
      await _toggleLyricsMode();
      if (!mounted || _lyrics.mode) return false;
    }
    final bool audioLeads = ctrl != null && _audioLeadsReading(ctrl);
    if (audioLeads) ctrl.holdCrossChapterUntilCallerSeek();
    bool landed = false;
    try {
      landed = await _navigateToChapterAndWait(index, manual: true);
    } finally {
      if (audioLeads && !landed) ctrl.releaseCallerSeekHold();
    }
    if (!landed || !mounted) return false;
    if (audioLeads) await _bringAudioToSection(ctrl, index);
    return mounted && _currentChapter == _resolveNavChapter(index);
  }

  /// 正文此刻跟着音频走：正在跟读，或只是被查词按住、关掉弹窗就续播。
  bool _audioLeadsReading(AudiobookPlayerController ctrl) =>
      ctrl.shouldRevealCurrentCue ||
      (ctrl.followAudio.value && _audiobook.playbackHeldForLookup);

  /// 正文已定在第 [index] 章：把音频也定到该章首句。该章没有句子、或音频定不过去时停下音频，
  /// 否则它念到下一句又把正文拉回旧章。
  Future<void> _bringAudioToSection(
    AudiobookPlayerController ctrl,
    int index,
  ) async {
    final AudioCue? first = _firstCueOfSection(index);
    if (first != null) {
      await ctrl.skipToCue(
        first,
        callerPositionsReader: true,
        jumpSource: JumpSource.chapter,
      );
      if (!mounted) return;
      final AudioCue? now = ctrl.currentCue;
      if (now != null && _cueIsInSection(now, index)) {
        if (_cueOwnsReadingPosition) _syncPositionFromCurrentCue();
        return;
      }
    }
    // 停下的那一句仍在旧章：登记成手动导航，暂停落地前后的位置通知不把正文拽回去。
    ctrl.releaseCallerSeekHold();
    ctrl.noteManualReaderNavigation();
    _audiobook.dropLookupPauseDebt();
    if (ctrl.isPlaying) await ctrl.pause();
  }

  bool _cueIsInSection(AudioCue cue, int index) {
    final SubtitleRematchFragment? fragment = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (fragment != null) return fragment.sectionIndex == index;
    return (_audioCues.srtChapterOf(cue.sentenceIndex) ??
            _chapterIndexForCue(cue)) ==
        index;
  }

  /// 开书时采用了服务器进度，正文会恢复到那一章：音频此刻就在跟读（退书后还在后台播），或
  /// 开书后要回到歌词模式（阅读位置恒归当前句）时，音频也得过去，否则正文马上被它带回旧章
  /// 再推上去。暂停着的有声书不动：按播放由音频接管是既定行为（BUG-3430）。
  Future<void> _alignAudioToAdoptedKavitaSection() async {
    final int? section = _session.kavitaSync?.adoptedSection;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (section == null || ctrl == null) return;
    if (_lyrics.pendingRestore && _firstCueOfSection(section) == null) {
      _lyrics.pendingRestore = false; // 歌词里没有这一章，留在正文。
    }
    if (_lyrics.pendingRestore || _audioLeadsReading(ctrl)) {
      await _bringAudioToSection(ctrl, section);
    }
  }
}
