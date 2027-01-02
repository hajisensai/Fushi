part of '../reader_fushi_page.dart';

/// 阅读器侧的 TTS 朗读入口：选择「从当前位置朗读 / 继续上次 / 声音设置 / 导入有声书」，
/// 起 [TtsReadAlong] 会话并像录音有声书一样 attach 到本页（高亮、跟随、歌词、制卡
/// 全走有声书既有路径）。
extension _ReaderTtsExtension on _ReaderFushiPageState {
  TtsServices get _ttsServices => TtsServices.of(appModel.prefsRepo);

  /// 当前挂着的是不是 TTS 朗读会话。
  TtsReadAlong? get _ttsReadAlong =>
      TtsReadAlong.forController(_audiobook.controller);

  /// 本书朗读的作品身份（书键 + 系列 + 本书语言），声音按它记（[TtsMediaVoices]）。
  Future<TtsMediaVoiceScope> _ttsMediaVoiceScope() => resolveTtsMediaVoiceScope(
    appModel,
    widget.bookKey,
    globalDefault: appModel.defaultContentLanguage,
  );

  /// 本书朗读用的默认声音：本书 → 系列 + 语言 → 全局使用中。
  Future<TtsMediaVoice?> _ttsMediaVoice() async =>
      _ttsServices.voiceForMedia(await _ttsMediaVoiceScope());

  /// 本书能不能进「有声书工作室」：与书架书卡 / 有声书卡菜单同一个判据
  /// （[audiobookStudioAvailable]，BUG-5827）。听书入口（没挂有声书时）与有声书面板
  /// （挂着有声书 / 朗读时）都按它露出工作室——以前只有听书入口有，挂上音频后顶栏
  /// 按钮与快捷键 B 改开有声书面板，工作室就够不到了。
  bool get _canOpenAudiobookStudio => audiobookStudioAvailable(
    format: _session.format,
    listeningEnabled: _moduleVisibility.isEnabled(ModuleId.listening),
    bookKey: widget.bookKey,
    subtitleBookUid: _audioCues.srtBookUid,
  );

  /// 本书能不能从阅读器直接起 TTS 实时朗读（#6286）：听书模块开着且正文是书籍
  /// （非纯字幕书）即可；即使已挂了部分合成有声书，未合成章节也能切到 TTS 朗读。
  bool get _canStartTtsReading =>
      _moduleVisibility.isEnabled(ModuleId.listening) &&
      _session.book != null &&
      (_audioCues.srtBookUid == null ||
          isPairedSrtBookRow(
            uid: _audioCues.srtBookUid!,
            bookKey: widget.bookKey,
          ));

  /// 没挂有声书时听书入口（顶栏按钮 / 快捷键 B / 底栏）弹的选择。
  Future<void> _openListenEntry() async {
    if (!_moduleVisibility.isEnabled(ModuleId.listening)) return;
    // 本书有录音有声书、只是缺了文件：先说清楚为什么没在播，再给朗读 / 导入入口。
    final AudiobookLaunchAudioIncomplete? refusal = _audiobookLaunchRefusal;
    if (refusal != null) showAudiobookAudioIncomplete(refusal);
    final TtsServices tts = _ttsServices;
    await tts.seedBuiltinVoiceIfUnset();
    final TtsMediaVoice? voice = await _ttsMediaVoice();
    if (!mounted) return;
    final bool hasResume =
        await TtsResumeStore(appModel.database).load(widget.bookKey) != null;
    if (!mounted) return;
    final _ListenEntryChoice? choice = await _studyClock.whilePaused(
      () => showFushiChoiceDialog<_ListenEntryChoice>(
        context: context,
        title: t.audiobook_tts_entry_title,
        icon: FushiIcons.audiobook,
        options: <FushiChoiceOption<_ListenEntryChoice>>[
          FushiChoiceOption<_ListenEntryChoice>(
            value: _ListenEntryChoice.readFromHere,
            label: t.audiobook_tts_read_from_here,
            subtitle: voice == null
                ? t.audiobook_tts_no_voice
                : ttsVoiceDisplayName(voice.preset),
            icon: FushiIcons.voice,
          ),
          if (hasResume && voice != null)
            FushiChoiceOption<_ListenEntryChoice>(
              value: _ListenEntryChoice.resume,
              label: t.audiobook_tts_resume,
              icon: FushiIcons.playCircle,
            ),
          FushiChoiceOption<_ListenEntryChoice>(
            value: _ListenEntryChoice.voiceSettings,
            label: t.audiobook_tts_voice_settings,
            subtitle: t.audiobook_tts_voice_settings_hint,
            icon: FushiIcons.settings,
          ),
          FushiChoiceOption<_ListenEntryChoice>(
            value: _ListenEntryChoice.importAudiobook,
            label: t.audiobook_tts_import_audiobook,
            icon: FushiIcons.importFile,
          ),
          if (_canOpenAudiobookStudio)
            FushiChoiceOption<_ListenEntryChoice>(
              value: _ListenEntryChoice.makeAudiobook,
              label: t.audiobook_studio_title,
              subtitle: t.audiobook_studio_hint,
              icon: FushiIcons.audiobook,
            ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case _ListenEntryChoice.readFromHere:
        if (voice == null) {
          await _openTtsVoiceSettings();
          return;
        }
        await _startTtsReading(resume: false);
      case _ListenEntryChoice.resume:
        await _startTtsReading(resume: true);
      case _ListenEntryChoice.voiceSettings:
        await _openTtsVoiceSettings();
      case _ListenEntryChoice.importAudiobook:
        await _openAudioImportDialog();
      case _ListenEntryChoice.makeAudiobook:
        await _openTtsStudio();
    }
  }

  /// 「制作有声书」工作台。期间有本书的任务做完入库，回来时挂上新有声书。
  Future<void> _openTtsStudio() async {
    final TtsRenderQueue queue = ttsRenderQueueFor(appModel);
    final TtsRenderJob? before = queue.latestFor(widget.bookKey);
    final bool wasDone =
        before != null && before.status == TtsRenderJobStatus.done;
    await _studyClock.whilePaused(
      () => openTtsStudioPage(
        context,
        appModel: appModel,
        bookKey: widget.bookKey,
      ),
    );
    if (!mounted) return;
    final TtsRenderJob? after = queue.latestFor(widget.bookKey);
    final bool completed =
        after != null &&
        after.status == TtsRenderJobStatus.done &&
        (!wasDone || !identical(after, before));
    if (!completed) return;
    try {
      await _resolveAudioSlot(forceReload: true);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.openTtsStudio', e, stack);
    }
    if (mounted) _rebuild(() {});
  }

  /// 朗读声音设置页。朗读进行中时，回来后把本书该用的声音应用到正在进行的
  /// 朗读（在设置页里换了声音 / 改了参数，回来就生效，不必停掉重开）。
  Future<void> _openTtsVoiceSettings() async {
    await _studyClock.whilePaused(
      () => openTtsVoiceSettingsPage(context, _ttsServices),
    );
    if (!mounted || _ttsReadAlong == null) return;
    await _applyMediaTtsVoiceToReading();
  }

  /// 朗读中快速切换声音（播放条 / 有声书面板的声音入口）：选中的声音记到本书
  /// （有系列记到「系列 + 本书语言」）并热切换；「使用默认声音」清掉本书的声音；
  /// 「朗读声音」项进设置页。与其它音频模态一样经共享边界：先收起本页选区 /
  /// 操作条、暂停学习时钟，再弹对话框。
  Future<void> _openTtsVoiceQuickSwitch() async {
    final TtsServices tts = _ttsServices;
    final TtsMediaVoiceScope scope = await _ttsMediaVoiceScope();
    if (!mounted) return;
    final TtsVoiceQuickSwitchChoice? choice = await _studyClock.whilePaused(
      () => showTtsVoiceQuickSwitch(context, tts, scope: scope),
    );
    if (choice == null || !mounted) return;
    if (choice.isManage) {
      await _openTtsVoiceSettings();
      return;
    }
    await applyTtsVoiceQuickSwitchChoice(tts, choice, scope: scope);
    if (!mounted) return;
    await _applyMediaTtsVoiceToReading();
    if (!mounted) return;
    await _noteStudioNarrationVoice();
  }

  /// 制作台给本书（或系列）的旁白配过声音时，旁白与没标说话人的句子一直用那个
  /// 声音（选角表优先于朗读默认声音），快速切换换的只是其余部分——提示一句，
  /// 免得以为没换成。
  Future<void> _noteStudioNarrationVoice() async {
    final TtsReadAlong? readAlong = _ttsReadAlong;
    if (readAlong == null || !readAlong.isMultiVoice) return;
    final TtsCastBundle bundle = await loadTtsCastBundle(
      appModel,
      widget.bookKey,
    );
    if (!mounted) return;
    if (bundle.cast.voiceOf(kTtsNarrator) == null) return;
    FushiToast.show(msg: t.audiobook_tts_voice_narration_from_studio);
  }

  /// 把本书该用的声音（本书 → 系列 + 语言 → 全局使用中）应用到正在进行的朗读：
  /// 能热切换就从当前句句首换声音续播；现有分句放不下新引擎的长度上限时，用新
  /// 声音从当前句重起朗读会话。
  Future<void> _applyMediaTtsVoiceToReading() async {
    final TtsReadAlong? readAlong = _ttsReadAlong;
    if (readAlong == null) return;
    final TtsMediaVoice? voice = await _ttsMediaVoice();
    if (!mounted || !identical(readAlong, _ttsReadAlong)) return;
    if (voice == null) {
      FushiToast.show(
        msg: t.audiobook_tts_no_voice,
        severity: ToastSeverity.warning,
      );
      return;
    }
    // 重起时保持原来的播放 / 暂停状态；位置取换声音那一刻的当前句。
    final bool wasPlaying = _audiobook.controller?.isPlaying ?? false;
    final TtsPlanSentence? sentence = readAlong.currentSentence;
    final TtsVoiceSwitchOutcome outcome;
    try {
      outcome = await readAlong.switchVoice(voice.preset, voice.descriptor);
    } on TtsStartException {
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_tts_voice_incomplete,
          severity: ToastSeverity.warning,
        );
      }
      return;
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.switchTtsVoice', e, stack);
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_tts_start_failed,
          severity: ToastSeverity.error,
        );
      }
      return;
    }
    if (!mounted) return;
    switch (outcome) {
      case TtsVoiceSwitchOutcome.unchanged:
        return;
      case TtsVoiceSwitchOutcome.switched:
        _rebuild(() {});
      case TtsVoiceSwitchOutcome.needsRestart:
        await _startTtsReading(
          resume: false,
          at: sentence == null
              ? null
              : TtsStartAtSentence(
                  section: sentence.section,
                  matchStart: sentence.matchStart,
                ),
          autoplay: wasPlaying,
        );
    }
  }

  /// 起朗读会话：从阅读器当前位置，或（[resume]）上次朗读的断点，或（[at]）
  /// 指定的一句。[autoplay] 为假时只定位不播放。
  Future<void> _startTtsReading({
    required bool resume,
    TtsStartPoint? at,
    bool autoplay = true,
  }) async {
    if (!_moduleVisibility.isEnabled(ModuleId.listening)) return;
    final EpubBook? book = _session.book;
    if (book == null) return;
    await _ttsServices.seedBuiltinVoiceIfUnset();
    if (!mounted) return;
    await appModel.audioCtrl.initialiseHandler();
    if (!mounted) return;
    final AudiobookSession session = appModel.audiobookHost.audiobookSession;
    final bool hadNonTtsAudiobook =
        _audiobook.controller != null && _ttsReadAlong == null;
    _detachAudioSlotFromReader(session);

    final TtsStartAtReader here = TtsStartAtReader(
      section: _currentChapter,
      studyOffset: _tocCharOffsetFor(_currentChapter) ?? 0,
    );
    final SessionBookInfo info = SessionBookInfo(
      bookKey: widget.bookKey,
      audiobook: Audiobook()
        ..bookKey = widget.bookKey
        ..alignmentFormat = 'tts'
        ..alignmentPath = '',
      title:
          ReaderFushiSource.instance.overrideTitleForBookKey(widget.bookKey) ??
          book.title,
      mediaIdentifier: 'fushi://book/${widget.bookKey}',
      isTtsSource: true,
      author: book.author,
      coverPath: _session.coverFilePath,
      statsMediaKey: widget.bookKey,
    );

    FushiToast.show(msg: t.audiobook_tts_preparing);
    final TtsReadAlong readAlong;
    try {
      final TtsMediaVoice? voice = await _ttsMediaVoice();
      readAlong = await TtsReadAlong.start(
        session: session,
        services: _ttsServices,
        book: book,
        info: info,
        startPoint: at ?? (resume ? TtsStartAtResume(fallback: here) : here),
        voice: voice == null
            ? null
            : (preset: voice.preset, descriptor: voice.descriptor),
        autoplay: autoplay,
        resume: TtsResumeStore(appModel.database),
        // 制作台给角色配过声音的书（含系列里记住的声音）：朗读也按角色换声音。
        cast: (await loadTtsCastBundle(appModel, widget.bookKey)).cast,
      );
    } on TtsStartException catch (e) {
      if (!mounted) return;
      FushiToast.show(
        msg: switch (e.problem) {
          TtsStartProblem.noVoice => t.audiobook_tts_no_voice,
          TtsStartProblem.voiceIncomplete => t.audiobook_tts_voice_incomplete,
          TtsStartProblem.emptyBook => t.audiobook_tts_empty_book,
          TtsStartProblem.castVoiceUnavailable =>
            t.audiobook_tts_cast_voice_unavailable,
        },
        severity: ToastSeverity.warning,
      );
      switch (e.problem) {
        case TtsStartProblem.emptyBook:
          break;
        case TtsStartProblem.castVoiceUnavailable:
          // 角色声音在制作台的选角里改。
          await _openTtsStudio();
        case TtsStartProblem.noVoice:
        case TtsStartProblem.voiceIncomplete:
          await _openTtsVoiceSettings();
      }
      if (hadNonTtsAudiobook && mounted && _audiobook.controller == null) {
        await _resolveAudioSlot();
      }
      return;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.startTts', e, stack);
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_tts_start_failed,
          severity: ToastSeverity.error,
        );
      }
      if (hadNonTtsAudiobook && mounted && _audiobook.controller == null) {
        await _resolveAudioSlot();
      }
      return;
    }
    // 提示里带上出错的声音名：声音能在播放中换、多声优时每个角色一个声音，用户
    // 要知道是哪个声音失败了。
    readAlong.onFailure = (TtsFailure failure) {
      final TtsResolvedVoice voice = readAlong.failedVoice;
      FushiToast.show(
        msg:
            '${ttsVoiceDisplayName(voice.preset)}: '
            '${ttsFailureText(failure, descriptor: voice.descriptor)}\n'
            '${t.audiobook_tts_retry_hint}',
        severity: ToastSeverity.error,
      );
    };
    final AudiobookPlayerController? controller = session.controller;
    if (!mounted || controller == null) return;
    // 从这里起的就在正文处；接着断点（或换声音前那一句）念的，看它是不是也在这一章。
    final bool fromHere = at == null && !resume;
    _narrationWithText =
        fromHere || readAlong.currentSentence?.section == _currentChapter
        ? readAlong
        : null;
    await _attachTtsSession(session, readAlong, controller);
  }

  /// 把朗读会话接到本页：与 [_attachExistingSession] 同一套回调，cue 来自会话内存。
  Future<void> _attachTtsSession(
    AudiobookSession session,
    TtsReadAlong readAlong,
    AudiobookPlayerController controller,
  ) async {
    _audioCues.bindTts(cues: readAlong.cues, bookKey: widget.bookKey);
    _installReaderSessionSurfaces(session);
    session.attachReader(this);
    _rebuild(() => _audiobook.bind(controller));
    _reapplyLyricsReaderDetached();
    await _primeAudioCuesForCurrentBook();
    // 朗读是在章节已经加载之后开始的：本章的句子区间要现在交给 WebView，
    // 否则要等下一次章节加载才有高亮。
    final InAppWebViewController? web = _controller;
    if (web != null && mounted) {
      await AudiobookBridge.inject(
        web,
        primaryColor: _themeSentenceAudioHighlightColor(),
      );
      await AudiobookBridge.applySentenceAudioCues(
        web,
        sectionIndex: _currentChapter,
        cues: readAlong.cues,
      );
    }
    _onCueChanged();
  }

  /// 停止朗读（面板「停止朗读」）：停 TTS 会话；若本书本来就有合成/录制有声书，
  /// 重新解析挂回（暂停态，不自动起播），让已合成章节照常可播（#6286）。
  Future<void> _stopTtsReading() async {
    final AudiobookSession session = appModel.audiobookHost.audiobookSession;
    if (_ttsReadAlong == null) return;
    _detachAudioSlotFromReader(session);
    await session.stop();
    if (_lyrics.mode) {
      _lyrics.leave();
      await ReaderFushiSource.instance.setLyricsMode(false);
    }
    final InAppWebViewController? web = _controller;
    if (web != null && mounted) await AudiobookBridge.highlight(web);
    if (!mounted) return;
    await _resolveAudioSlot();
    if (mounted) _rebuild(() {});
  }
}

enum _ListenEntryChoice {
  readFromHere,
  resume,
  voiceSettings,
  importAudiobook,
  makeAudiobook,
}
