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
        sectionHost: _sectionLayoutReady.future.then((_) => _resolveNavChapter),
        holdLanding: true,
        onSyncPaused: () {
          if (mounted) showKavitaSyncPausedToast();
        },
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

  /// 用户读到一半选了「使用 Kavita」：跳到第 [index] 章，确认到位才算。
  ///
  /// 等同用户亲手跳章，不走 [_onExternalLanding] 那套让位规则。但手动跳章只在音频念完当前句
  /// 之前算数，之后跟读又把正文拉回音频所在的旧章；暂停着的，一按播放也会拉回去。所以有声书
  /// 不论在不在播都一起定到那一章，与有声书面板「章节」相同，播放 / 暂停照旧。
  Future<KavitaReaderLanding> _jumpToKavitaSection(int index) async {
    // 来源回看 / 临时浏览期间的位置不是阅读进度。
    if (!mounted || _suppressPositionPersist) {
      return KavitaReaderLanding.refused;
    }
    // 被并进后一章的单图片章没有自己的页。
    index = _resolveNavChapter(index);
    await _recordTextJumpDeparture(source: JumpSource.chapter);
    if (!mounted) return KavitaReaderLanding.refused;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (_lyrics.mode) {
      final AudioCue? first = _firstCueOfSection(index);
      if (ctrl != null && first != null) {
        await ctrl.skipToCue(first, jumpSource: JumpSource.chapter);
        if (!mounted) return KavitaReaderLanding.refused;
        if (_readingPositionFromCurrentCue()?.section == index) {
          _syncPositionFromCurrentCue();
          return KavitaReaderLanding.landed;
        }
      }
      // 歌词里没有这一章（或那一句定不出阅读位置）：只有正文到得了。
      await _toggleLyricsMode();
      if (!mounted || _lyrics.mode) return KavitaReaderLanding.refused;
    }
    // 装载途中音频会停下 / 让位，跟不跟读按跳之前算。
    final bool audioLeads = ctrl != null && _audioLeadsReading(ctrl);
    ctrl?.holdCrossChapterUntilCallerSeek();
    bool landed = false;
    try {
      landed = await _navigateToChapterAndWait(index, manual: true);
    } finally {
      if (!landed) ctrl?.releaseCallerSeekHold();
    }
    if (!landed || !mounted) return KavitaReaderLanding.refused;
    final bool audioLanded =
        ctrl == null ||
        await _bringAudioToSection(ctrl, index, audioLeads: audioLeads);
    if (!mounted || _currentChapter != index) {
      return KavitaReaderLanding.refused;
    }
    return audioLanded
        ? KavitaReaderLanding.landed
        : KavitaReaderLanding.landedWithoutAudio;
  }

  /// 正文此刻跟着音频走：正在跟读，或只是被查词按住、关掉弹窗就续播。
  bool _audioLeadsReading(AudiobookPlayerController ctrl) =>
      ctrl.shouldRevealCurrentCue ||
      (ctrl.followAudio.value && _audiobook.playbackHeldForLookup);

  /// 正文定在第 [index] 章：把音频也定到该章首句，播放 / 暂停照旧，返回音频是否在那一章。
  ///
  /// 该章没有句子、或音频定不过去时，[audioLeads]（正文正跟着它走）的停下，否则它念到下一句
  /// 又把正文拉回旧章；之后再按播放的由 [KavitaEpubSyncSession.heldSection] 兜着，不静默上传。
  Future<bool> _bringAudioToSection(
    AudiobookPlayerController ctrl,
    int index, {
    required bool audioLeads,
  }) async {
    if (!_audioIsInSection(ctrl, index)) {
      final AudioCue? first = _firstCueOfSection(index);
      if (first != null) {
        await ctrl.skipToCue(
          first,
          callerPositionsReader: true,
          jumpSource: JumpSource.chapter,
        );
        if (!mounted) return false;
      }
    }
    if (_audioIsInSection(ctrl, index)) {
      ctrl.releaseCallerSeekHold();
      if (_cueOwnsReadingPosition) _syncPositionFromCurrentCue();
      return true;
    }
    // 停下的那一句仍在旧章：登记成手动导航，暂停落地前后的位置通知不把正文拽回去。
    ctrl.releaseCallerSeekHold();
    ctrl.noteManualReaderNavigation();
    if (audioLeads) {
      _audiobook.dropLookupPauseDebt();
      if (ctrl.isPlaying) await ctrl.pause();
    }
    return false;
  }

  /// 音频此刻的那一句在第 [index] 章。按播放位置在全书句子里找：开书时按章装的句子还没有。
  bool _audioIsInSection(AudiobookPlayerController ctrl, int index) {
    final List<AudioCue> all = ctrl.allBookCuesSnapshot;
    final int at = ctrl.allBookCueIdxAtPosition;
    final AudioCue? cue = at >= 0 && at < all.length
        ? all[at]
        : ctrl.currentCue;
    if (cue == null) return false;
    final SubtitleRematchFragment? fragment = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (fragment != null) return fragment.sectionIndex == index;
    return (_audioCues.srtChapterOf(cue.sentenceIndex) ??
            _chapterIndexForCue(cue)) ==
        index;
  }

  /// 开书时的位置是服务器那一侧刚落进来的：有声书也定到那一章，否则在播的马上把正文带回
  /// 旧章，暂停着的一按播放就带回去，再把旧章推上去。
  Future<void> _settleKavitaLandingOnOpen() async {
    final KavitaEpubSyncSession? sync = _session.kavitaSync;
    final int? section = sync?.heldSection;
    if (sync == null || section == null) return;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (ctrl == null || _audioIsInSection(ctrl, section)) {
      await sync.settleLanding();
      return;
    }
    // 在这一章读过了、只是上次有声书没能过来：不再替用户挪音频。
    if (!sync.landedUnread) return;
    if (_lyrics.pendingRestore && _firstCueOfSection(section) == null) {
      _lyrics.pendingRestore = false; // 歌词里没有这一章，留在正文。
    }
    final bool audioLeads = _audioLeadsReading(ctrl);
    final Future<void> settled = _bringAudioToSection(
      ctrl,
      section,
      audioLeads: audioLeads,
    ).then((bool landed) => landed ? sync.settleLanding() : null);
    // 暂停着的不挡开书：有声书在网络上时，定位要等它载入。
    if (audioLeads || _lyrics.pendingRestore) {
      await settled;
    } else {
      unawaited(
        settled.catchError((Object e, StackTrace stack) {
          ErrorLogService.instance.log('ReaderFushi.settleKavita', e, stack);
        }),
      );
    }
  }
}
