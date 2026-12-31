// GENERATED-NOTE: extracted from reader_fushi_page.dart (TODO-589 batch5).
part of '../reader_fushi_page.dart';

/// TODO-746　SRT cue cross-chapter in-chapter progress (0..1). When
/// `span = last - first <= 0` (single-cue chapter / no resolvable in-chapter
/// offset) returns null — callers must then preserve the current scroll and
/// never fall back to chapter-start zero. Reuses the restore-path formula
/// `((sentenceIndex - first) / span)`, removing three duplicated copies.
@visibleForTesting
double? audiobookSrtCrossChapterProgress({
  required int sentenceIndex,
  required int first,
  required int last,
}) {
  final int span = last - first;
  if (span <= 0) return null;
  return ((sentenceIndex - first) / span).clamp(0.0, 1.0);
}

/// TODO-746　sasayaki cue cross-chapter in-chapter progress (0..1). When
/// `chapterChars <= 0` (chapter char count unknown / empty chapter) returns
/// null — callers must then preserve the current scroll and never zero.
/// Both values use learning units: audio fragment positions are
/// [MatchableOffset]s and must go through the chapter's [ChapterTextMap] first
/// (the type makes passing one here a compile error, BUG-2333).
@visibleForTesting
double? audiobookSentenceAudioCrossChapterProgress({
  required StudyOffset studyCharOffset,
  required int chapterChars,
}) {
  if (chapterChars <= 0) return null;
  return (studyCharOffset.value / chapterChars).clamp(0.0, 1.0);
}

/// 普通 EPUB + SRT 音频在 matcher 未能落到 EPUB 章节时，cue 仍保留
/// `srt://default`。这种书没有可按 chapterHref 再筛的本章 cue，reader 应把全书
/// cue 当作当前章节 cue 使用。
@visibleForTesting
bool audiobookCuesUseWholeBookForChapter(List<AudioCue> allCues) {
  return allCues.isNotEmpty &&
      allCues.every(
        (AudioCue cue) => cue.chapterHref == SrtParser.defaultChapter,
      );
}

/// 正文 WebView 的 cue 推进跨过插图时，是否把视口滚到插图停住（JS
/// `__fushiImagePauseAdvance` 的 `pauseEnabled`，纯函数）。
///
/// * 「图片暂停」关着（[imagePauseSec] = 0）：绝不滚图（TODO-724）。
/// * 歌词模式：一律不滚。插图停留归歌词插图状态机（`lyrics.part.dart`
///   `_observeLyricsIllustrations`，「弹出停留」与「红点」两种提示都在那里），正文
///   WebView 的 `onImageDetected` 在歌词模式下没有消费者；若仍放开，隐藏的正文视口会
///   停在插图上而不是当前句，退出歌词模式时正文就落在那张图上。
@visibleForTesting
bool audiobookTextImagePauseEnabled({
  required int imagePauseSec,
  required bool lyricsMode,
}) => imagePauseSec > 0 && !lyricsMode;

/// TODO-807　SRT 被动跨章导航目标决策（纯函数）。
///
/// SRT 切章映射（[ReaderAudioCueSet.srtChapterOf]）曾是 [CuesToEpub.splitChapters] 按
/// cue 重算的人工切章序号，与 EPUB `_session.book!.chapters` 的真实 spine index **零
/// 映射**（现在从正文读回，见 [GeneratedBodyCueChapters]；配对进用户 EPUB 的书没有
/// 映射，跨章目标仍按 cue 反查真实章，下面的决策不变）。把序号直接当 index 导航会
/// 滑到错误章——常是目录/nav 页（日文 EPUB spine 首项常是目录）。本函数
/// 收口决策：
///   * [resolvedChapter] < 0（按 chapterHref / 正文都反查不到真实章）→ 返回 -1
///     「保位不跳」，**绝不**回退到 index 0。
///   * 反查到的章是目录/nav 页（[resolvedIsNav]）→ 返回 -1 保位。
///   * 与当前章相同 → 返回 -1（无需导航）。
///   * 否则返回 [resolvedChapter] 作为真实导航目标。
@visibleForTesting
int audiobookSrtCrossChapterTarget({
  required int resolvedChapter,
  required int currentChapter,
  required bool resolvedIsNav,
}) {
  if (resolvedChapter < 0) return -1;
  if (resolvedIsNav) return -1;
  if (resolvedChapter == currentChapter) return -1;
  return resolvedChapter;
}

/// TODO-1037　跨章推进经过的「独立成章纯图片页」决策（纯函数）。
///
/// 有声书章节推进完全由 cue 驱动；纯图片章没有 cue，于是 cue 驱动的跨章会一步从
/// 文本章 [fromChapter] 跳到下一个有文本的章 [toChapter]，中间整章是图片的章从不
/// 挂载、从不停留——即使用户开了「图片等待」也跳过（图片等待原本只在已渲染章同一
/// DOM 内相邻 cue 锚点间生效，跨章两锚点在不同章 DOM）。
///
/// 本函数收口决策：返回 [fromChapter] 与 [toChapter] **之间（开区间，两端都不含）**
/// 按阅读顺序排列、需要停留展示的纯图片章 index 列表。
///   * `pauseSec <= 0`（图片等待关）→ 返回空列表，调用方按原跨章直跳。
///   * `from`/`to` 任一越界、或 `from == to`、或两章相邻（中间无章）→ 空列表。
///   * 中间章里 [isImageOnly] 为真且 [isNav] 为假者按顺序收集；非图片章 / 目录页
///     不停留（目录页停留无意义，且与被动跨章不落 nav 页的既有语义一致）。
///
/// 支持 [fromChapter] > [toChapter]（理论上的回退跨章）：按从 from 向 to 的阅读
/// 方向逐章枚举，保证停留顺序对用户自然（先看见先经过的图）。
@visibleForTesting
List<int> imageOnlyChaptersToPauseBetween({
  required int fromChapter,
  required int toChapter,
  required int pauseSec,
  required int chapterCount,
  required bool Function(int index) isImageOnly,
  required bool Function(int index) isNav,
}) {
  if (pauseSec <= 0) return const <int>[];
  if (fromChapter == toChapter) return const <int>[];
  if (fromChapter < 0 || toChapter < 0) return const <int>[];
  if (fromChapter >= chapterCount || toChapter >= chapterCount) {
    return const <int>[];
  }
  final int step = toChapter > fromChapter ? 1 : -1;
  final List<int> out = <int>[];
  for (int i = fromChapter + step; i != toChapter; i += step) {
    if (i < 0 || i >= chapterCount) break;
    if (isNav(i)) continue;
    if (isImageOnly(i)) out.add(i);
  }
  return out;
}

/// audiobook domain helpers (profile resolution / audio-slot + session
/// attach / cue priming + SRT chapter map / position restore-from-cue /
/// volume-key sentence nav / cue-change sync + cross-chapter + boundary
/// skip / lookup-cue + sentence-audio-range resolution / audio import)
/// extracted via part-of (TODO-589 batch5); shared private scope.
/// Behaviour-preserving: bodies are byte-for-byte verbatim except the four
/// `setState(` calls (in `_attachExistingSession`, `_startAndAttachSession`,
/// `_openAudioImportDialog`, `_openSrtBookAudioPicker`) forwarded through the
/// main shell `_rebuild(` helper (extensions cannot call the @protected
/// State.setState directly). No class static is referenced, so no static
/// qualification was needed.
///
/// No member of this group is an `@override` or calls a `@protected`
/// `BaseSourcePageState` member, so nothing had to stay behind in the shell
/// on those grounds. The `@override` reader-audiobook-view forwarders
/// (`onReaderCueChanged` / `onCueCrossChapter` / `onBoundarySkip` /
/// `clearDictionaryResult` / `supportsSentenceDraft`), the open-book
/// orchestrator (`_initBook`) and the audiobook chrome (`_buildAudiobookBar`
/// / `_readerPopupHostActions` / `_currentChapterLabel`) remain in the shell,
/// reachable via the shared private class scope.
extension _ReaderAudiobook on _ReaderFushiPageState {
  Future<void> _resolveAndApplyProfile(
    FushiDatabase db, {
    ProfileMediaKind? mediaTypeOverride,
  }) async {
    try {
      final ProfileViewModel profileVm = ref.read(
        profileViewModelProvider.notifier,
      );

      final String bookKey = widget.bookKey;

      // 媒体类型与内容语言的判据与书架「作品配置」共用一份（[resolveBookProfileContext]）。
      final ({ProfileMediaKind mediaType, String? languageTag}) bookContext =
          await resolveBookProfileContext(db, bookKey);

      // 反馈 kEFPY4cuKZ：作品级配置只在这本书的会话里生效（会话覆盖层），不切 App 的
      // 激活配置；页面 dispose 时离开会话。
      await profileVm.enterWorkSession(
        owner: this,
        bookUid: bookKey,
        languageTag: bookContext.languageTag,
        mediaType: mediaTypeOverride ?? bookContext.mediaType,
      );
    } catch (e, st) {
      debugPrint(
        '[ReaderFushi] profile resolution failed (non-fatal): $e\n$st',
      );
    }
  }

  /// TODO-131: profile 解析+应用 → 阅读器设置刷新。两步有依赖（profile 切换可能
  /// 改哪份 profile-scoped 设置生效），故内部串行；整条与书本定位/解析链并行。
  Future<void> _resolveProfileAndSettings(FushiDatabase db) async {
    await _resolveAndApplyProfile(db);
    if (!mounted) return;
    if (ReaderFushiSource.readerSettings == null) {
      final ReaderSettings rs = ReaderSettings(db);
      await rs.initialise();
      ReaderFushiSource.readerSettings = rs;
    }
  }

  void _setupVolumeKeyHandlers() {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    VolumeKeyChannel.instance.setHandlers(
      onVolumeUp: () => _onVolumeKey(isUp: true),
      onVolumeDown: () => _onVolumeKey(isUp: false),
    );
    VolumeKeyChannel.instance.setInterceptEnabled(true);
    debugPrint(
      '[ReaderFushi] volume key handlers installed '
      '(inverted=${src.volumePageTurningInverted})',
    );
  }

  void _onVolumeKey({required bool isUp}) {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    // 音量键翻页/句子导航共用固定节流（原可调「翻页速度」已移除，TODO-737）。
    final int speedMs = ReaderFushiSource.defaultScrollingSpeed;
    final bool inverted = src.volumePageTurningInverted;
    final bool goForward = inverted ? isUp : !isUp;

    if (_audiobook.controller != null && src.volumeKeySentenceNavEnabled) {
      // 句子导航分支自带节流：沿用时间戳语义（HBK-AUDIT-120），与翻页节流不混。
      // speedMs<=0 关闭节流；读 speedMs 即生效，无残留 timer。
      if (!_pageTurn.acceptVolumeSentenceStep(speedMs)) return;
      if (goForward) {
        _audiobook.controller!.skipToNextCue();
      } else {
        _audiobook.controller!.skipToPrevCue();
      }
      return;
    }

    // TODO-737: 翻页分支的节流归一到 _paginate 入口时间戳闸门（固定 throttleMs =
    // defaultScrollingSpeed），与滚轮共用同一个翻页节流时间戳，删音量键自有翻页节流。
    _paginate(
      goForward
          ? ReaderNavigationDirection.forward
          : ReaderNavigationDirection.backward,
      throttleMs: speedMs,
    );
  }

  /// 解析并接管本书的有声书会话（TODO-291 阶段2）。
  ///
  /// 控制器现由进程级 [AudiobookSession] 持有。reader 不再自己 new / dispose 控制器，
  /// 而是：① 若已有同书的后台会话 → 直接复用（退书后台听书再进，无缝接回）；
  /// ② 否则让 session 起新会话；③ attach reader 的 WebView 侧回调。
  ///
  /// [forceReload] = true 时（导入新音频后重解析）先 stop 旧会话，逼 session 重新 load
  /// 新音频；首次开书 = false，优先复用既有后台会话。
  Future<void> _resolveAudioSlot({bool forceReload = false}) async {
    // 早退、抛错都停在「没核对过」。
    _recordingSlot = _RecordingSlot.unresolved;
    // 「听书」模块关闭：本函数是 reader 侧**唯一**会 initialiseAudioHandler +
    // 起/接管 [AudiobookSession]（媒体通知 + 后台播放）的地方，在这里早退即满足
    // 「模块专属后台下次启动不再拉起」——已在跑的会话不受影响（本函数只在开书 /
    // 换源时调用，不碰 session 已有的播放）。
    if (!_moduleVisibility.isEnabled(ModuleId.listening)) {
      // 歌词模式靠有声书 cue 活着；没有控制器就把它复位，与函数末尾那条
      // 「_audiobook.controller == null → 关歌词」是同一条不变式。
      if (_lyrics.mode) {
        _lyrics.leave();
        await ReaderFushiSource.instance.setLyricsModeForBook(
          widget.bookKey,
          false,
        );
      }
      return;
    }
    // TODO-perf（开媒体反馈）：openMedia 已改为不阻塞等 audio_service 冷启，这里
    // 是 handler 的真正消费点（session attach/start 挂媒体通知与控制流）——await
    // 同一份记忆化 future 补齐时序契约；已就绪时立即返回，零额外开销。
    await appModel.audioCtrl.initialiseHandler();
    final AudiobookSession session = appModel.audiobookHost.audiobookSession;
    // 旧引用是 session 控制器：先 detach（不 dispose）。reader 字段清掉等下面重接。
    _detachAudioSlotFromReader(session);
    if (forceReload && session.isActive) {
      // 导入了新音频：必须重 load，stop 旧会话让 session.start 走全新加载分支。
      await session.stop();
    }

    final String bookKey = widget.bookKey;

    // 本书正在 TTS 朗读（退书后台继续听再进来）：接回朗读会话，不去解析录音有声书——
    // 两者同一个 bookKey，按录音那条路接会把库里的 cue 灌进朗读会话。
    final AudiobookPlayerController? sessionController = session.controller;
    final TtsReadAlong? reading = TtsReadAlong.forController(sessionController);
    if (reading != null &&
        sessionController != null &&
        (session.book?.isTtsSource ?? false) &&
        session.book?.bookKey == bookKey) {
      await _attachTtsSession(session, reading, sessionController);
      // 后台朗读期间本书该用的声音可能在别处（设置页 / 同系列的另一卷）换过：
      // 接回时应用上，否则会话一直沿用开始朗读时的声音。
      if (mounted) await _applyMediaTtsVoiceToReading();
      // 朗读占着会话，录音有声书没接上；有没有它仍要说清楚。
      _recordingSlot = switch (await appModel
          .newAudiobookSessionLauncher()
          .resolve(bookKey)) {
        AudiobookLaunchNoAudio() => _RecordingSlot.none,
        AudiobookLaunchReady() ||
        AudiobookLaunchAudioIncomplete() => _RecordingSlot.unavailable,
      };
      return;
    }

    final AudiobookSessionLauncher launcher = appModel
        .newAudiobookSessionLauncher();
    final AudiobookLaunchResult launch = await launcher.resolve(bookKey);
    _audiobookLaunchRefusal = null;
    switch (launch) {
      case AudiobookLaunchReady(:final AudiobookSessionStartRequest request):
        // 若进程级会话已持有本书控制器（退书后台听书后重进 / 同书重开），直接复用
        // （session.book.bookKey 对 EPUB 是 bookKey、对 SRT 是 uid，与
        // request.info.bookKey 同源）。
        if (session.isActive && session.book?.bookKey == request.info.bookKey) {
          await _attachExistingSession(session);
        } else {
          await _startAndAttachSession(session, request);
        }
        // 起动失败只提示、不抛：接没接上看控制器。
        _recordingSlot = _audiobook.controller == null
            ? _RecordingSlot.unavailable
            : _RecordingSlot.attached;
      case AudiobookLaunchNoAudio():
        _recordingSlot = _RecordingSlot.none;
      case final AudiobookLaunchAudioIncomplete refusal:
        // 登记的音频缺文件：不起会话（BUG-6019），但要说清楚缺的是哪个、怎么修——
        // 以前这里静默，书打开了却不出声。
        _audiobookLaunchRefusal = refusal;
        _recordingSlot = _RecordingSlot.unavailable;
        if (mounted) showAudiobookAudioIncomplete(refusal);
    }

    await _primeAudioCuesForCurrentBook();

    if (_audiobook.controller == null && _lyrics.mode) {
      _lyrics.leave();
      await ReaderFushiSource.instance.setLyricsModeForBook(
        widget.bookKey,
        false,
      );
    }
  }

  /// 解绑本页当前挂着的会话控制器（不 dispose，会话可能比本页活得久），清空所有
  /// 跟这一个音频槽绑定的缓存，等调用方重新接一个。
  void _detachAudioSlotFromReader(AudiobookSession session) {
    final AudiobookPlayerController? old = _audiobook.controller;
    if (old == null) return;
    session.detachReader(this);
    // 歌词模式在场时本页给旧控制器挂的「正文面脱开」随解绑一起撤（会话可能比本页
    // 活得久）；新控制器接上后由 [_reapplyLyricsReaderDetached] 补挂。
    if (_lyrics.mode) old.setReaderDetached(false);
    old.setReaderVisible(true);
    _audiobook.unbind();
    // cue 生命周期 = 音频槽绑定：detach 即失效，重接后由
    // _primeAudioCuesForCurrentBook 重灌（_prepareSentenceAudioCuesJson 复用它，
    // 不再每章重查全书 cue）。
    _audioCues.clear();
  }

  /// 歌词模式在场时换接了控制器（重导入强制重载等）：把「正文面脱开」挂到新控制器
  /// 上，与 [_toggleLyricsMode] 进入分支同一不变式——歌词模式在场 ⇔ 当前控制器的
  /// 正文面脱开。
  void _reapplyLyricsReaderDetached() {
    if (_lyrics.mode) _audiobook.controller?.setReaderDetached(true);
  }

  /// 复用 session 已持有的控制器：装 reader WebView 侧回调 + 监听 cue（经 session 转发）。
  Future<void> _attachExistingSession(AudiobookSession session) async {
    final AudiobookPlayerController? controller = session.controller;
    if (controller == null) return;
    final SessionBookInfo? info = session.book;
    // 恢复 cue 来源身份（SRT uid / 有声书 bookKey），cue 同步分支据此走 SRT/EPUB。
    if (info != null) {
      if (info.isSrtBookSource) {
        _audioCues.bindSrtBook(info.bookKey);
        _syncReaderPresence();
      } else {
        _audioCues.bindAudiobook(info.bookKey);
      }
    }
    _installReaderSessionSurfaces(session);
    session.attachReader(this);
    _rebuild(() => _audiobook.bind(controller));
    _reapplyLyricsReaderDetached();
    // 同步一次当前 cue 到 WebView（暂停态也即时高亮）。
    _onCueChanged();
  }

  /// 起新会话并 attach。失败弹提示。
  Future<void> _startAndAttachSession(
    AudiobookSession session,
    AudiobookSessionStartRequest req,
  ) async {
    AudiobookPlayerController? controller;
    try {
      controller = await session.start(
        info: req.info,
        audioFiles: req.audioFiles,
        prefs: _mining.reviewActive
            ? SessionPrefs(
                followAudio: false,
                delayMs: req.prefs.delayMs,
                speed: req.prefs.speed,
                positionMs: 0,
                volume: req.prefs.volume,
              )
            : req.prefs,
        persist: SessionPersistCallbacks(
          onPositionWrite: (String key, int positionMs) async {
            if (!_mining.reviewActive) {
              await req.persist.onPositionWrite(key, positionMs);
            }
          },
          onDelayPersist: req.persist.onDelayPersist,
          onSpeedPersist: req.persist.onSpeedPersist,
          onVolumePersist: req.persist.onVolumePersist,
          onFollowAudioPersist: req.persist.onFollowAudioPersist,
        ),
        // 灌扁平全书 cue 作初值（_primeAudioCuesForCurrentBook 随后按章节精确覆盖）；
        // 与后台听书路径共用 req.cues，使 attach 前的瞬态也有 cue（TODO-354）。
        cues: req.cues,
        remote: req.remote,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.startSession', e, stack);
      debugPrint('[ReaderFushi] audiobook session start failed: $e');
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_load_error,
          severity: ToastSeverity.error,
        );
      }
      return;
    }
    if (controller == null) return;
    if (!mounted) {
      if (_mining.review != null && identical(session.controller, controller)) {
        await session.stop();
      }
      return;
    }
    final CardSourceLink? source = _mining.review?.link;
    if (source?.startMs != null && source?.audioFileIndex != null) {
      try {
        await controller.restoreToFileOffset(
          fileIndex: source!.audioFileIndex!,
          positionMs: source.startMs!,
        );
      } catch (error, stackTrace) {
        ErrorLogService.instance.log(
          'ReaderFushi.restoreCardSource',
          error,
          stackTrace,
        );
        if (identical(session.controller, controller)) await session.stop();
        if (mounted) FushiToast.show(msg: t.card_source_review_invalid);
        return;
      }
    }
    if (!mounted) {
      if (_mining.review != null && identical(session.controller, controller)) {
        await session.stop();
      }
      return;
    }
    if (req.info.isSrtBookSource) {
      _audioCues.bindSrtBook(req.info.bookKey);
      _syncReaderPresence();
      // 独立 SRT 书没有 EpubBooks 行，正文语言只能从 srt_books 读——不接这一步的话
      // SrtBooks.language 就是又一列「写了没人读」的字段（本次改动要修的正是这种）。
      // 配对 SRT 书（bookKey 非空）走 EPUB 行，语言在开书时已解析，这里不覆盖。
      unawaited(_applySrtBookLanguage(req.info.bookKey));
    } else {
      _audioCues.bindAudiobook(req.info.bookKey);
    }
    _installReaderSessionSurfaces(session);
    session.attachReader(this);
    final AudiobookPlayerController started = controller;
    _rebuild(() => _audiobook.bind(started));
    _reapplyLyricsReaderDetached();
  }

  /// 独立 SRT 书的正文语言：`SrtBooks.language`（用户在卡菜单里指定）> 所在作品的
  /// 默认语言 > 全局默认。
  ///
  /// 只对 standalone（无 EPUB backing）有意义——配对 SRT 书的正文由 EpubBooks 行
  /// 承载，语言在开书时就解析过了，这里不去覆盖它。
  Future<void> _applySrtBookLanguage(String uid) async {
    if (uid.isEmpty) return;
    final String? declared = await declaredSrtBookContentLanguage(
      appModel.database,
      uid,
    );
    if (!mounted) return;
    final bool changed = _session.setExplicitContentLanguage(
      declared,
      globalDefault: appModel.prefsRepo.defaultContentLanguage,
    );
    appModel.currentLookupLanguage = _session.contentLanguage;
    if (!changed) return;
    _chapterContent.invalidateStyle();
  }

  /// 把 reader 主题样式 + reader 弹窗查词装进 session（attach 期悬浮窗用 reader 主题）。
  void _installReaderSessionSurfaces(AudiobookSession session) {
    session.installReaderSurfaces(
      floatingLyricStyle: _readerFloatingLyricStyle,
      onFloatingLyricLookup: _lookupFromFloatingLyric,
    );
  }

  Future<void> _primeAudioCuesForCurrentBook() async {
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (controller == null) return;

    // TTS 朗读：cue 只在会话内存里（每句一条、全是 fushi-cue:// 句级片段）。
    final List<AudioCue>? ttsCues = _audioCues.ttsCues;
    if (ttsCues != null) {
      controller.setAllBookCues(ttsCues);
      controller.setChapterCues(ttsCues);
      _audioCues.adoptTtsCues(ttsCues);
      return;
    }

    final String? srtUid = _audioCues.srtBookUid;
    if (srtUid != null) {
      final List<AudioCue> cues = await AudiobookCueStore.of(
        appModel.database,
      ).cuesOf(AudiobookCueOwner.srtBook(srtUid));
      controller.setChapterCues(cues);
      controller.setAllBookCues(cues);
      // BUG-395：SRT 书可被 matcher 匹配进真 EPUB（cue 为 sasayaki://），逐句音频判据
      // 不能硬编码 false——与 _prepareSentenceAudioCuesJson 一致，按 cue 内容计算。
      _audioCues.adoptAllCues(cues);
      await _ensureSrtChapterMap();
      return;
    }

    final String? bookKey = _audioCues.audiobookBookKey;
    if (bookKey == null || _session.book == null) return;

    final List<AudioCue> allCues = await AudiobookCueStore.of(
      appModel.database,
    ).cuesOf(AudiobookCueOwner.book(bookKey));
    controller.setAllBookCues(allCues);
    _audioCues.adoptAllCues(allCues);

    // SRT 格式导入的 Audiobook 在 matcher 全部失败时，cue 的
    // chapterHref 仍为 'srt://default'，按 EPUB 章节 href 查不到。
    // 与 SrtBook 路径对齐，直接用全部 cue。
    if (_audioCues.sentenceAudio ||
        audiobookCuesUseWholeBookForChapter(allCues)) {
      controller.setChapterCues(allCues);
      return;
    }

    // 歌词模式：正文停着不换章，控制器的当前句在整书 cue 上解析（见
    // [_useWholeBookCuesForLyrics]）；按章装是正文跟随的事。
    if (_lyrics.mode) {
      controller.setChapterCues(allCues);
      return;
    }
    final String chapterHref = _session.book!.chapters[_currentChapter].href;
    final List<AudioCue> chapterCues = await AudiobookRepository(
      appModel.database,
    ).cuesForChapter(bookKey: bookKey, chapterHref: chapterHref);
    controller.setChapterCues(chapterCues);
  }

  /// SRT 书的 cue → 正文章映射（[ReaderAudioCueSet.ensureSrtChapterMap]）：从**正文
  /// 本身**读回每章带的 `data-cue-id`（[GeneratedBodyCueChapters]），不按切章规则从
  /// cue 重算——正文是这本书按哪套章节生成的唯一记录（旧书 500 cue / 10 分钟，新书
  /// 内嵌章节标记 / 音频文件边界，见 [planCueChapters]）。章节文件在后台 isolate 读；
  /// 同一次音频槽绑定只读一次，书还没开好时不读（下次再读）。
  Future<void> _ensureSrtChapterMap() {
    final EpubBook? book = _session.book;
    if (book == null) return Future<void>.value();
    final List<String?> paths = <String?>[
      for (int i = 0; i < book.chapters.length; i++) _chapterFilePath(i)?.path,
    ];
    return _audioCues.ensureSrtChapterMap(
      () => computeWithRoots(GeneratedBodyCueChapters.readChapterFiles, paths),
    );
  }

  /// 有声书 fragment（可匹配坐标）在正文里的学习单位区间：只经本章 [ChapterTextMap]
  /// 换算（BUG-2333：可匹配偏移不能直接当学习单位用）。章不在 / 映射表建不出 / 区间
  /// 不合法时返回 null。
  StudySpan? _studyRangeForAudioFragment(SubtitleRematchFragment frag) {
    final EpubBook? book = _session.book;
    if (book == null ||
        frag.sectionIndex < 0 ||
        frag.sectionIndex >= book.chapters.length) {
      return null;
    }
    return _chapterTextMapFor(frag.sectionIndex)?.studySpanOfMatchable(
      MatchableOffset(frag.normCharStart),
      MatchableOffset(frag.normCharEnd),
    );
  }

  /// 某章的坐标映射表。调用方保证 [section] 在范围内。
  ///
  /// 已下发给 WebView 的章直接取 [_chapterContent] 里随 HTML 一起建的那份（与运行时
  /// DOM 同源）；还没下发的章（有声书跨章、开书前按 cue 定起点）由 [_chapterTextMaps]
  /// 走同一条清洗链建，用到之前经 [_warmChapterTextMap] 在后台备好。
  ChapterTextMap? _chapterTextMapFor(int section) {
    final SanitizedChapterHtml? served = _servedChapterHtml(section);
    if (served != null) return served.textMap;
    return _chapterTextMaps.of(_session.book!.chapters[section]);
  }

  SanitizedChapterHtml? _servedChapterHtml(int section) {
    final EpubResolvedPath? filePath = _chapterFilePath(section);
    return filePath == null ? null : _chapterContent.servedHtml(filePath);
  }

  /// 后台备好 [section] 的坐标映射表（已下发 / 已备好 / 越界时什么都不做）。
  Future<void> _warmChapterTextMap(int section) {
    final EpubBook? book = _session.book;
    if (book == null ||
        section < 0 ||
        section >= book.chapters.length ||
        _servedChapterHtml(section) != null) {
      return Future<void>.value();
    }
    return _chapterTextMaps.warm(book.chapters[section]);
  }

  /// 播放推进到 [cue]：把它所在章与下一章的坐标映射表备好，听到章界时不在 UI isolate
  /// 上现扫整章（正文不跟随 / 歌词模式下这两章都没有下发过）。
  void _warmTextMapsAhead(AudioCue? cue) {
    if (cue == null) return;
    final int? section =
        SubtitleRematchCodec.tryDecode(cue.textFragmentId)?.sectionIndex ??
        // 没有正文坐标的 cue（SRT 书）只有歌词模式按句文本查映射表
        // （[_studyUnitForLyricsCue]）。
        (_lyrics.mode ? _audioCues.srtChapterOf(cue.sentenceIndex) : null);
    if (section == null) return;
    unawaited(_warmChapterTextMap(section));
    unawaited(_warmChapterTextMap(section + 1));
  }

  /// 以播放器**当前位置**对应的 cue 作开书起点。返回 false = 算不出（无控制器 /
  /// 无 cue / cue 反查不到章）。BUG-3430 起只在没有阅读存档时调用（阅读存档是主
  /// 位置，这里只兜底首次打开 / 进度被清的书）。
  ///
  /// 三条反查路径（sasayaki fragment → SRT 切章表 → href/正文兜底）统一由
  /// [_setOpenResumePoint] 落到起点字段：那里一次写齐七个字段，存档分支残留的锚不会
  /// 在 restoreToCharOffset 里压过分数、把视口拽回旧位置。
  ///
  /// BUG-2333 起 fragment 那条路还经 [_studyRangeForAudioFragment] 把**音频 UTF-16
  /// 坐标**映射成学习单位偏移，因此它能给出精确字符锚（charOffset）；无 fragment 的正文兜底也必须
  /// 唯一匹配正文来取得字符锚，SRT 切章表仍使用章内分数。
  Future<bool> _restoreFromCurrentAudioCue() async {
    final AudioCue? cue = _audiobook.controller?.cueAtCurrentPositionInBook();
    if (cue == null || _session.book == null) return false;

    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (frag != null) {
      await _warmChapterTextMap(frag.sectionIndex);
      if (!mounted || _session.book == null) return false;
    }
    if (frag != null &&
        frag.sectionIndex >= 0 &&
        frag.sectionIndex < _session.book!.chapters.length) {
      // TODO-746: reuse the shared in-chapter progress helper (DRY). On initial
      // open a null (unknown char count) falls back to 0.0 = chapter start,
      // which is a sane initial anchor and preserves the original behaviour.
      //
      // BUG-2333：`frag.normCharStart` 是**音频 UTF-16 坐标**，不能直接当章内学习
      // 单位偏移用（那正是本轮修的混用）。先经 [_studyRangeForAudioFragment] 映射
      // 成学习范围，映射不出就不动起点、让调用方回退阅读进度。
      final StudyOffset? studyOffset = _studyRangeForAudioFragment(
        frag,
      )?.offset;
      if (studyOffset == null) return false;
      _setOpenResumePoint(
        chapter: frag.sectionIndex,
        progress:
            audiobookSentenceAudioCrossChapterProgress(
              studyCharOffset: studyOffset,
              chapterChars: _chapterCharCounts[frag.sectionIndex],
            ) ??
            0.0,
        // 有了上面的映射，cue 派生的起点也有精确字符锚了（旧注释说的「没有锚、
        // charOffset 取 -1」是映射存在之前的事实）。
        charOffset: studyOffset.value,
        source: 'audio cue',
      );
      return true;
    }

    final int? srtChapter = _audioCues.srtChapterOf(cue.sentenceIndex);
    if (srtChapter != null) {
      final (int, int)? srtRange = _audioCues.srtChapterRange(srtChapter);
      if (srtRange != null && srtChapter < _session.book!.chapters.length) {
        final (int first, int last) = srtRange;
        // TODO-746: reuse the shared in-chapter progress helper (DRY). On
        // initial open a null (single-cue chapter) falls back to 0.0 =
        // chapter start, preserving the original restore behaviour.
        _setOpenResumePoint(
          chapter: srtChapter,
          progress:
              audiobookSrtCrossChapterProgress(
                sentenceIndex: cue.sentenceIndex,
                first: first,
                last: last,
              ) ??
              0.0,
          source: 'SRT cue',
        );
        return true;
      }
    }

    final int chapter = _chapterIndexForCue(cue);
    final int fallbackChapter = chapter >= 0
        ? chapter
        : await _chapterIndexForText(cue.text);
    if (!mounted || fallbackChapter < 0) return false;
    await _warmChapterTextMap(fallbackChapter);
    if (!mounted || _session.book == null) return false;
    // 章节命中只完成了第一步。无持久化字符坐标的 cue 需继续在正文中唯一定位，
    // 在创建 WebView 前直接给出字符锚；找不到/重复时保留阅读存档。
    final StudySpan? range = _chapterTextMapFor(
      fallbackChapter,
    )?.studySpanOfUniqueText(AudioTextNormalizer.normalize(cue.text));
    if (range == null || range.length <= 0) return false;
    _setOpenResumePoint(
      chapter: fallbackChapter,
      progress:
          audiobookSentenceAudioCrossChapterProgress(
            studyCharOffset: range.offset,
            chapterChars: _chapterCharCounts[fallbackChapter],
          ) ??
          0.0,
      charOffset: range.offset.value,
      source: 'audio cue text href=${cue.chapterHref}',
    );
    return true;
  }

  int _chapterIndexForCue(AudioCue cue) {
    if (_session.book == null) return -1;
    final String chapterHref = cue.chapterHref.trim();
    if (chapterHref.isEmpty) return -1;
    for (int i = 0; i < _session.book!.chapters.length; i++) {
      if (_session.book!.chapters[i].href == chapterHref) {
        return i;
      }
    }
    return -1;
  }

  /// 句子文本 [text] 首次出现在正文第几章；太短（不可靠）或找不到为 -1。只给开书选
  /// 起点用一次（[_restoreFromCurrentAudioCue]），逐句回调不许走这里。
  Future<int> _chapterIndexForText(String text) async {
    final OpenedEpubBook? opened = _session.opened;
    if (opened == null) return -1;
    final String needle = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (needle.length < 6) return -1;
    return opened.chapterIndexContaining(needle);
  }

  void _onCueChanged() {
    if (!mounted || _controller == null) return;
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (controller == null) return;
    // BUG-2212：听书播放态是阅读输入——每次 cue 推进喂一次空闲门。歌词模式没有
    // 滚动回传（不经滚动采样 `_runScrollSample`），听一小时只计到空闲门 10 分钟；
    // 非歌词模式的跟随也顺带经过（无害，与滚动回传的 touch 幂等）。暂停态的被动
    // 高亮（重开 / 手动跳句）不算播放，不喂。
    if (controller.isPlaying) _studyClock.touch();
    // BUG-2558：播放态翻转（媒体中心暂停键 / 耳机键 / 播完 / 拔耳机）要立刻把时钟运行
    // 态对齐回判据——后台听书时它是唯一能豁免生命周期停表的输入，而暂停之后没有新的
    // cue 会再来叫醒这里。
    _studyClock.noteAudiobookPlaying(controller.isPlaying);
    _warmTextMapsAhead(controller.currentCue);

    // 这一次通知要不要把当前句滚进视口：状态机随通知给出唯一答案。显式跳句落定的
    // 那一次（反馈 yk2XDOGh-H，暂停中也 reveal）与强制对齐只随它发出的那一次通知生效，
    // 不留到之后某次通知迟到生效；被动更新不受影响（BUG-2961）。
    final RevealDecision revealDecision = controller.revealDecision;

    // 歌词模式是独立模式（2026-11-10 所有者拍板，取代 10-04 的「覆盖层 + 正文在
    // 下面跟随」）：正文面脱开、停在进歌词那一刻的位置；这里只同步歌词层，并把当前
    // 句落定成歌词模式自己的阅读位置 / 阅读单元（[_settleLyricsCue]），随即返回——
    // 下面整段是正文跟随（翻页 / 高亮 / 跨章），歌词模式不走。强制对齐让歌词层把当前
    // 行滚回居中（BUG-757）；正文脱开时状态机不发显式跳句 / 被动跟读的 reveal。
    if (_lyrics.mode) {
      final bool lyricsForceReveal = switch (revealDecision) {
        ForceReveal() => true,
        NoReveal() || PassiveReveal() || NavigationReveal() => false,
      };
      _syncLyricsOverlayCue(controller, forceReveal: lyricsForceReveal);
      _settleLyricsCue(controller);
      return;
    }

    final bool reveal = switch (revealDecision) {
      NoReveal() => false,
      PassiveReveal() || NavigationReveal() || ForceReveal() => true,
    };
    final AudioCue? cue = controller.currentCue;
    if (cue != null) {
      final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
        cue.textFragmentId,
      );
      if (frag != null && frag.sectionIndex != _currentChapter) {
        unawaited(
          AudiobookBridge.highlight(
            _controller!,
          ).catchError(AudiobookBridge.logHighlightError),
        );
        return;
      }
      if (frag == null && _audioCues.hasSrtChapterMap) {
        final int? cueChapter = _audioCues.srtChapterOf(cue.sentenceIndex);
        // TODO-807：映射从正文本身读回（[ReaderAudioCueSet.srtChapterOf]），值就是
        // 真实 spine 章号，不是按 cue 重算的「人工切章序号」。不在映射里的 cue（正文
        // 不是 cue 生成的）没有可信的章：一律保位只高亮、绝不导航、绝不回退到
        // index 0，也不去全书正文里找——找到了也不拿它导航，白读整本书。
        final int navTarget = cueChapter == null
            ? -1
            : audiobookSrtCrossChapterTarget(
                resolvedChapter: cueChapter,
                currentChapter: _currentChapter,
                resolvedIsNav: _session.book?.isChapterNav(cueChapter) ?? false,
              );
        if (cueChapter != null && navTarget >= 0) {
          if (reveal && !_restoreInFlight) {
            // TODO-746: land on the cue's real in-chapter position instead of
            // the default progress=0.0 → restoreProgress(0) → scrollToChapterStart
            // six-fold clear (the "slides to chapter 1" symptom). cueChapter is a
            // map hit, so the chapter has structure; a null progress (single-cue
            // chapter) falls back to that chapter's start, which is its real
            // position, not a zero sentinel.
            final (int, int)? range = _audioCues.srtChapterRange(cueChapter);
            double? progress;
            if (range != null) {
              final (int first, int last) = range;
              progress = audiobookSrtCrossChapterProgress(
                sentenceIndex: cue.sentenceIndex,
                first: first,
                last: last,
              );
            }
            // navTarget 已剔除「不在映射里 / 目录页 / 同章」三种保位情况。
            _navigateToChapter(navTarget, progress: progress ?? 0.0);
          } else {
            unawaited(
              AudiobookBridge.highlight(
                _controller!,
              ).catchError(AudiobookBridge.logHighlightError),
            );
          }
          return;
        }
        // 不在映射里、或该 cue 属于一个不作为导航目标的页 → 不跨章，落到下方统一
        // highlight 收尾（保位只高亮、不归零）。
      }
    }
    // TODO-724：仅当图片暂停开启（imagePauseSec>0）时，cue 推进跨过插图才把视口
    // 滚到插图（配合 Dart 的 triggerImagePause 暂停让用户看见）。imagePauseSec=0
    // 时图片暂停关闭，绝不滚图，否则视口会无预兆跳到不知哪张图（用户报告症状）。
    // 歌词模式到不了这里（上面的歌词分支已返回；插图停留归歌词插图状态机）。
    final bool pauseEnabled = audiobookTextImagePauseEnabled(
      imagePauseSec: controller.imagePauseSec,
      lyricsMode: _lyrics.mode,
    );
    // TODO-825：cue 权威驱动视口跟随时（reveal=true）AudiobookBridge.highlight 会经 JS
    // scrollToTarget 用 behavior:'smooth' 平滑滚动到当前句。这条程序化跟随滚动必须武装 B-3
    // settle 保护窗（与 恢复/缩放/换样式 三条 reanchor commit 同机制，见 eaa151581）：smooth
    // 动画跨多帧落定，落定那帧 WebView 回弹的 scroll 经 _handleReaderScroll 回传 → 若不抑制就
    // 触发 _refreshProgress setState 重绘 + 可能命中 TODO-798 非自愿归零判据被反手二次滚动 =
    // 「停下→被拽回」闪屏。在发起跟随滚动前开 settle 窗（[ProgrammaticScrollIssued]），落定
    // 尾沿的 scroll 一律不采样不落库，从源头消除二次反弹——动画保留，闪烁治住。
    // reveal=false（被动高亮/暂停态）不滚视口，不打点，不影响用户自控滚动落库。
    if (reveal) {
      _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
    }
    // 分页「读到页边就翻」（反馈 tUJsiLpL9d）：旧的句内观察作废，揭示后按新量的分界重挂；
    // 「已翻到后半截」只在音频仍在那句后半截时保留（JS 揭示同一句时据此停在后半截页）。
    final int edgeGen = _audiobook.nextCueEdgeGen();
    controller.clearCueEdgeWatch();
    _syncAudioCueTail(controller, cue);
    // 本方法是播放器监听的同步回调，高亮只能放飞；WebView 正在销毁 / 换文档时
    // evaluateJavascript 会抛，错误由 logHighlightError 接住记日志（BUG-4811）。
    final Future<void> highlighted = AudiobookBridge.highlight(
      _controller!,
      cue: cue,
      reveal: reveal,
      pauseEnabled: pauseEnabled,
      fromChapterStart: _audiobook.consumeChapterArrival(
        cue: cue,
        currentChapter: _currentChapter,
        restoreInFlight: _restoreInFlight,
      ),
    );
    if (reveal && cue != null && _audiobookPageEdgeFollowActive) {
      unawaited(
        highlighted
            .then((_) => _armAudioCuePageEdge(cue, edgeGen))
            .catchError(AudiobookBridge.logHighlightError),
      );
    } else {
      unawaited(highlighted.catchError(AudiobookBridge.logHighlightError));
    }
    // reveal 落定后的进度补刷（B-3 窗吃掉了跟随滚动的 scroll 回传，见方法注释）。
    if (reveal) _scheduleReanchorSettleProgressRefresh();
    // TODO-718（真机铁证·2026-06-25）：只有 cue 权威驱动视图时（reveal=播放跟随 / 显式
    // reveal / forceReveal）才用 cue 位置覆盖落库的阅读位置。**被动高亮**——重开 / 暂停态把
    // 当前 cue 高亮上去（reveal=false）——绝不覆盖用户的滚动阅读位置：否则恢复后的位置被
    // 暂停中的音频 cue 拽走（真机：restore=244 被 cue ns=995 覆盖成 440、charOffset 退化成
    // -1，无论阅读位置还是有声书位置每次重开都回到那条固定 cue ≈ 章首）。followAudio OFF +
    // 播放时 reveal 亦为 false（用户自控滚动，不自动跟读）→ 位置跟滚动不跟 cue，符合预期。
    // 播放且跟读期 reveal=true → 仍正常用 cue 落库，不回归 724。
    if (reveal) {
      _syncPositionFromCurrentCue();
    }
  }

  Future<void> _handleCueCrossChapter(int newSection) async {
    // 歌词模式下正文面脱开，控制器不会发跨章；这里兜住进歌词那一刻在途的那一次
    // （回调已排队）——正文不换章，放掉守卫。
    if (_lyrics.mode ||
        _restoreInFlight ||
        _session.book == null ||
        newSection < 0 ||
        newSection >= _session.book!.chapters.length) {
      _audiobook.controller?.cancelChapterTransition();
      return;
    }
    // TODO-807（路径 B 守卫）：sasayaki 跨章用 frag.sectionIndex 当真实章 index，
    // 但若该 index 指向 EPUB 目录/nav 页（spine 含目录页时），导航过去就把用户
    // 甩到目录。命中 nav 页则保位不跳（取消跳章守卫、保留当前章），与「反查不到
    // 不跳」语义一致，绝不归零到 index 0。
    if (_session.book!.isChapterNav(newSection)) {
      _audiobook.controller?.cancelChapterTransition();
      return;
    }
    // Validate the matched fragment against the target chapter and convert its audio
    // coordinate to a learning-unit anchor before entering the restore chain.
    final AudioCue? cue = _audiobook.controller?.currentCue;
    final SubtitleRematchFragment? frag = cue == null
        ? null
        : SubtitleRematchCodec.tryDecode(cue.textFragmentId);
    // 阅读位置的字符锚是 DB `char_offset`（学习单位）的冻结口径，在这里离开类型。
    final int? studyOffset = cue != null && frag?.sectionIndex == newSection
        ? _studyRangeForAudioFragment(frag!)?.offset.value
        : null;
    // 章尾未匹配 cue（frag == null）：本章最后一句已播完、正在播的这条没匹配上正文，
    // 控制器按播放邻居判定把目标定为下一章（见
    // AudiobookCueIndex.unmatchedCueCrossChapterTarget）。它没有
    // 字符锚可落，落到目标章章首即可（音频此刻就在那一章的开头）；只有匹配 cue 才
    // 要求解得出学习单元锚。
    final bool unmatchedChapterEnd = cue != null && frag == null;
    if (studyOffset == null && !unmatchedChapterEnd) {
      _audiobook.controller?.cancelChapterTransition();
      return;
    }
    // 从这里起正文由音频带着走：途中停留的插图章也不是用户翻到的，停下时就会存位置、上报。
    _noteAudioLed(newSection);
    // TODO-1037：cue 驱动的跨章会一步跳过「独立成章的纯图片页」（无 cue 故从不
    // 被推进看见），图片等待对它彻底失效。跨章落定前先把中间纯图片章逐个导航过去
    // 并停留 imagePauseSec 秒，让用户看见每张整章插图，再继续到目标文本章。
    final bool pausedOnTarget = await _pauseThroughImageOnlyChapters(
      newSection,
    );
    // BUG-1277：图片章停留会跨越多个 await；期间 route 可能已 dispose。
    // dispose 会 detach reader，但已经在飞的回调仍会从上面的 Future 返回。此时既不能
    // 再进入 _navigateToChapter/setState，也不能把图片序列 finally 持住的跨章守卫
    // 留给进程级有声书 session；取消本次 transition 后终止旧 reader 的导航。
    if (!mounted || _controller == null) {
      _audiobook.controller?.cancelChapterTransition();
      return;
    }
    // 章首插图：音频是从上一章**连续读过来**的，目标章第一句之前的插图（章扉画 /
    // 被吸收进宿主顶部的单图片章）已被音频跨过。但新文档里 cue 推进锚点是空的
    // （载入后 resetImagePauseAnchor 归零），__fushiImageBetween(null, el) 直接判无图
    // → 章首图既不触发图片等待、也不揭防剧透遮罩。这里记下「本次到达由音频跨章驱动」，
    // 让落地后第一次真实高亮把文档开头当作上一句锚点（见 _onCueChanged →
    // AudiobookBridge.highlight(fromChapterStart)）。图片章停留序列若已在目标宿主上
    // 停留 + 揭遮罩过（被吸收图片章场景），不再二次触发。
    _audiobook.markChapterArrival(pausedOnTarget ? -1 : newSection);
    // BUG-3798：守卫是为这次导航竖的，它的正常解除靠导航的 restore 回执 /
    // 中止收尾。导航被拒（目标经图片合并重定向后落在目录页、WebView / 书已失效）时
    // 两者都不会发生，连 content-ready 兜底都没武装——这里不放，守卫就永久卡 true：
    // cue 冻结在旧句、高亮不再跟随、上下句拿冻结索引算目标。被拒即「本次跨章请求
    // 已取消」的明确信号，由发起方当场释放。
    if (!await _navigateToChapter(newSection, charOffset: studyOffset)) {
      _audiobook.markChapterArrival(-1);
      _audiobook.controller?.cancelChapterTransition();
    }
  }

  /// TODO-1037：跨章推进若跨过「独立成章的纯图片章」，且图片等待开启
  /// (`imagePauseSec > 0`)，则在落到目标章 [targetSection] 前，按阅读顺序对每个
  /// 中间纯图片章导航过去并停留展示。
  ///
  /// 多个连续图片章逐个停留（先经过先看见，对用户最自然）。每章：
  ///   1. [_navigateToChapterAndWait] 导航并等其载入完成（拿到稳定渲染）；
  ///   2. [AudiobookPlayerController.awaitImageChapterPause] 暂停播放并 await
  ///      imagePauseSec 秒，复用 triggerImagePause 同一套暂停/恢复原语（坑1：进来
  ///      时正在跟随播放，由该方法主动 pause→等→play，不照搬「非播放即早退」）。
  ///
  /// 坑2（锚点重置时序）：每次导航完成时 `_onChapterLoadComplete` 会调
  /// `AudiobookBridge.resetImagePauseAnchor` 把 `__fushiPrevHighlight` 归零，这对
  /// 本路径无害——纯图片章无 cue、不依赖 DOM 内相邻锚点判定，且到达目标章后锚点
  /// 自然重置，cue 推进干净续上。
  ///
  /// 序列期间用 [ReaderAudiobookBinding.imageChapterPauseInFlight] 防重入，并让控制器在整段序列里持住
  /// [AudiobookPlayerController.holdChapterTransition] 守卫——否则每个中间章载入完成
  /// 的 `notifySectionRestoreCompleted` 会把 `_chapterTransition` 清回 false，下一
  /// tick 可能重入 `onCrossChapter` 乱跳。
  ///
  /// 返回值：序列最后一次停留是否落在 [targetSection] 自己的宿主页上（被吸收单图片章
  /// 场景，TODO-1128：停留 + 揭遮罩已经在目标章顶部做过）。调用方据此决定落地后是否
  /// 还要把章首插图当作「音频刚跨过的图」再处理一次。
  Future<bool> _pauseThroughImageOnlyChapters(int targetSection) async {
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (controller == null ||
        _session.book == null ||
        _audiobook.imageChapterPauseInFlight) {
      return false;
    }
    final List<int> imageChapters = imageOnlyChaptersToPauseBetween(
      fromChapter: _currentChapter,
      toChapter: targetSection,
      pauseSec: controller.imagePauseSec,
      chapterCount: _session.book!.chapters.length,
      isImageOnly: _session.book!.isImageOnlyChapter,
      isNav: _session.book!.isChapterNav,
    );
    if (imageChapters.isEmpty) return false;
    _audiobook.beginImageChapterPause();
    bool pausedOnTarget = false;
    // TODO-1037（重入竞态根因修复）：整段序列期间让控制器持住跨章守卫。每个中间章
    // 载入完成会**同步**调 notifySectionRestoreCompleted——它原本无条件清
    // _chapterTransition 并同步 _updateCurrentCue，此刻音频仍在播放（pause 要等本次
    // 导航 await 返回后才发起）、cue 仍指目标文本章 → 重入 _maybeEmitCrossChapter
    // 一步跳过剩余图片章（f3e4d2e52 症状复现）。置此标志后 notifySectionRestoreCompleted
    // 见序列在途即保持守卫不放、不重算，序列收尾置回 false 由落到目标章的导航正常清。
    controller.setImageChapterPauseActive(true);
    try {
      // TODO-1128：被吸收单图片章与其宿主文本章共享同一虚拟页（图片内联在宿主顶部）。
      // 连续多张被吸收图片会 resolve 到同一宿主——只在该宿主上停留一次，不逐图重载宿主
      // （避免闪烁 + 重复停留）。非吸收图片章 resolve 到自身，行为不变。
      int lastResolved = -1;
      for (final int chapter in imageChapters) {
        if (!mounted || _lyrics.mode) break;
        final int resolved = _resolveNavChapter(chapter);
        if (resolved == lastResolved) continue;
        lastResolved = resolved;
        // 中间章载入完成会清掉 _chapterTransition；序列未结束前重新持住，防重入跨章。
        controller.holdChapterTransition();
        final bool loaded = await _navigateToChapterAndWait(chapter);
        if (!mounted || _lyrics.mode) break;
        if (!loaded) continue;
        // BUG-898：停留前揭开该纯图片章的防剧透模糊图（此路径无 cue，不经区间揭遮罩
        // 原语 __fushiRevealBlurredBetween，否则音频停在一张仍模糊的图上）。
        final InAppWebViewController? webCtrl = _controller;
        if (webCtrl != null) {
          await AudiobookBridge.revealAllBlurred(webCtrl);
        }
        await controller.awaitImageChapterPause();
        pausedOnTarget = resolved == _resolveNavChapter(targetSection);
      }
    } finally {
      _audiobook.endImageChapterPause();
      // 序列收尾：先解除控制器侧的序列守卫，再持住跨章守卫；最终的
      // _navigateToChapter(targetSection) 会再触发一次 notifySectionRestoreCompleted，
      // 此时 _imageChapterPauseActive 已为 false，正常清守卫并落到目标章。
      controller.setImageChapterPauseActive(false);
      controller.holdChapterTransition();
    }
    return pausedOnTarget;
  }

  /// 用户把音频挪到了另一章（面板跳章、上下句跨章、拖进度）：那是他挑的地方，正文跟过去不算
  /// 「音频带走的」。还在音频原来那一章里挪的不算挑章，等同接着播。挪的可能是朗读，录音有声书
  /// 到没到另算（[_recordingSettled]）。
  void _handleUserAudioSeek(AudioCue? target) {
    final AudiobookPlayerController? controller = _audiobook.controller;
    final KavitaEpubSyncSession? sync = _session.kavitaSync;
    if (target == null || controller == null || sync == null) return;
    final int? section = _sectionOfCue(target);
    if (section == null || _audioIsInSection(controller, section)) return;
    sync.onUserJumped(
      section,
      recordingSettled: _recordingSettled(audioThere: true),
    );
  }

  Future<void> _handleBoundarySkip(int delta) async {
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (controller == null) return;
    // 「当前章」取阅读位置所在章：歌词模式下正文停在进歌词那一刻的章
    // （`_currentChapter` 不再跟随音频），越界目标要从当前句所在章算，否则在全书
    // 首 / 末句按上一句 / 下一句会把音频甩到正文停着的那一章旁边。
    final int targetSec = _readingChapter + delta;
    if (_session.book == null ||
        targetSec < 0 ||
        targetSec >= _session.book!.chapters.length) {
      return;
    }
    final List<AudioCue> targetCues = controller.sentenceAudioCuesForSection(
      targetSec,
    );
    if (targetCues.isEmpty) {
      // 歌词模式下正文面脱开：没有句子的章在歌词里不存在，不去挪停着的正文。
      if (_lyrics.mode) return;
      _session.kavitaSync?.onUserJumped(targetSec);
      await _navigateToChapter(targetSec);
      return;
    }
    // 章首 / 章尾的上一句 / 下一句：同样是显式句子导航，暂停中也让正文跟到目标章
    // 的那一句（反馈 yk2XDOGh-H）。
    await controller.skipToCue(
      targetCues.first,
      revealReader: true,
      jumpSource: JumpSource.chapter,
    );
  }

  /// BUG-1107（断点 B·幻象字数）：显式跳句（[AudiobookPlayerController.skipToCue]
  /// 漏斗——音量键句子导航 / 快捷键 / 底栏「上一句·下一句」/ 媒体通知按钮全部汇聚
  /// 到那里）在物理 seek 之前回调到此。
  ///
  /// 语义：**音频跳过的段落不算已读**。账本 `leave()`：结算当前页（用户在这页，翻走
  /// 即计），并清空当前单元——跟随滚动落到目标 cue 后的首个 `_refreshProgress` 只是
  /// 「到达」新单元，旧位置 → 目标 cue 之间被跳过的正文从未成为当前单元、不计。
  /// 后跳（上一句）同理：目标页若已在会话并集里，翻走时结算为 0（重听不重复计）。
  void _handleExplicitCueJump(AudioCue cue) {
    studyDiag(
      'reader',
      'explicit cue jump → sentence=${cue.sentenceIndex} '
          '${cue.startMs}ms (leave current unit)',
    );
    _readLedger.leave();
  }

  /// 分页模式且「跨页句子」选了要在句内推进的方式（「读到页边就翻」默认，或「按行
  /// 推进」）。歌词模式正文脱开，不算。
  bool get _audiobookPageEdgeFollowActive =>
      !_lyrics.mode &&
      _settings?.viewMode == ReaderViewMode.paginated &&
      audiobookPageSplitWatchesCueEdge(
        ReaderFushiSource.instance.audiobookPageSplitFollow,
      );

  /// 「已翻到后半截」的记录只在音频仍在同一句、且没回到翻页时刻之前时保留；否则作废
  /// 并通知 JS，下次揭示回到句首页（seek 回句首、重听本句、换句）。
  void _syncAudioCueTail(AudiobookPlayerController controller, AudioCue? cue) {
    final ({AudioCue cue, int fromMs})? tail = _audioCueTail;
    if (tail == null) return;
    final BestKnownPositionMs clock = controller.cueClock;
    if (cue != null &&
        sameTextLeadsCue(tail.cue, cue) &&
        clock.fileIndex == cue.audioFileIndex &&
        // 汇点：按 cue 时钟判是否回到翻页时刻之前（同一句内按位置取页）。
        clock.sinkMs >= tail.fromMs) {
      return;
    }
    _audioCueTail = null;
    unawaited(
      AudiobookBridge.dropAudioCueTail(
        _controller!,
      ).catchError(AudiobookBridge.logHighlightError),
    );
  }

  /// 揭示落定后取这句的跨页分界（JS 在揭示时已量好），挂句内观察。
  Future<void> _armAudioCuePageEdge(AudioCue cue, int gen) async {
    final InAppWebViewController? web = _controller;
    if (!mounted || web == null) return;
    final ({int before, int total})? split =
        await AudiobookBridge.audioCuePageSplit(web, cue.textFragmentId);
    _setAudioCueEdgeWatch(cue, split, gen);
  }

  /// 按 JS 量出的下一个分界 [split] 挂句内观察：到点翻到后半截；已翻到后半截（
  /// [_audioCueTail] 是这句）时同时看音频有没有退回翻页时刻之前——同一句内的快退 /
  /// 拖进度不换当前句、不会经 [_onCueChanged]，只能由这枚观察把页面带回句首页。
  void _setAudioCueEdgeWatch(
    AudioCue cue,
    ({int before, int total})? split,
    int gen,
  ) {
    if (!mounted || !_audiobook.isCueEdgeGen(gen)) return;
    final AudiobookPlayerController? controller = _audiobook.controller;
    final AudioCue? current = controller?.currentCue;
    if (controller == null ||
        current == null ||
        !sameTextLeadsCue(current, cue)) {
      return;
    }
    final int? atMs = split == null
        ? null
        : audiobookCueSplitMs(
            cue: cue,
            charsBefore: split.before,
            totalChars: split.total,
          );
    final ({AudioCue cue, int fromMs})? tail = _audioCueTail;
    final int? rewindBelowMs = tail != null && sameTextLeadsCue(tail.cue, cue)
        ? tail.fromMs
        : null;
    if (atMs == null && rewindBelowMs == null) return;
    controller.setCueEdgeWatch(
      cue: cue,
      atMs: atMs,
      rewindBelowMs: rewindBelowMs,
      onReached: () {
        if (atMs == null) return;
        unawaited(
          _onAudioCuePageEdge(
            cue,
            atMs,
          ).catchError(AudiobookBridge.logHighlightError),
        );
      },
      onRewound: () => unawaited(
        _onAudioCueRewound(cue).catchError(AudiobookBridge.logHighlightError),
      ),
    );
  }

  /// 声音到达下一页第一个字：翻到后半截所在页（跟读淡入），记下后半截；一句跨三页时
  /// 接着挂下一个分界。只在仍处于跟随态（播放中、跟随音频开）时翻。
  Future<void> _onAudioCuePageEdge(AudioCue cue, int atMs) async {
    final InAppWebViewController? web = _controller;
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (!mounted ||
        web == null ||
        controller == null ||
        !controller.shouldRevealCurrentCue ||
        !_audiobookPageEdgeFollowActive) {
      return;
    }
    final int gen = _audiobook.nextCueEdgeGen();
    // 与 cue 跟随同一套 B-3 settle 窗（TODO-825）：翻页落定的 scroll 回传不触发二次复位。
    _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
    _audioCueTail = (cue: cue, fromMs: atMs);
    final ({int before, int total})? next =
        await AudiobookBridge.revealAudioCueTail(web, cue.textFragmentId);
    if (!mounted) return;
    _scheduleReanchorSettleProgressRefresh();
    _setAudioCueEdgeWatch(cue, next, gen);
  }

  /// 已翻到后半截后音频在同一句内退回翻页时刻之前（快退 / 拖进度）：作废后半截记录，
  /// 按句首重新揭示这句（回到句首页），再按新量的分界重挂观察。只在跟随态下做。
  Future<void> _onAudioCueRewound(AudioCue cue) async {
    final InAppWebViewController? web = _controller;
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (!mounted ||
        web == null ||
        controller == null ||
        !controller.shouldRevealCurrentCue ||
        !_audiobookPageEdgeFollowActive) {
      return;
    }
    final int gen = _audiobook.nextCueEdgeGen();
    _audioCueTail = null;
    _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
    await AudiobookBridge.dropAudioCueTail(web);
    if (!mounted || !_audiobook.isCueEdgeGen(gen)) return;
    // 同一句重揭：上一句锚点就是这句，跨图判定天然为空，pauseEnabled 无从生效。
    await AudiobookBridge.highlight(
      web,
      cue: cue,
      reveal: true,
      pauseEnabled: false,
      fromChapterStart: false,
    );
    if (!mounted) return;
    _scheduleReanchorSettleProgressRefresh();
    await _armAudioCuePageEdge(cue, gen);
  }

  /// 听书跟随 reveal（`AudiobookBridge.highlight(reveal: true)`）落定后补刷一次进度。
  ///
  /// reveal 前开了 B-3 settle 窗（[ProgrammaticScrollIssued]）（TODO-825 治闪屏）：分页 /
  /// VN 的 reveal 是瞬时翻页（JS 调用内落定），连续模式是 smooth 动画（多帧）——两者
  /// 落定那几帧的 scroll 回传都落在窗内被 `_handleReaderScroll` 直接 return，新页不会
  /// 经 scroll 通道 arrive，只能等 10s 轮询；`ReadUnitLedger` 是翻走即计，晚 arrive 就
  /// 晚结算上一页（且期间若关书 / 跳句，新页整页漏计）。这里按同一个窗常量
  /// [ReadingPositionMachine.settleWindow] 排在窗关之后补刷一次：瞬时 reveal 此刻早已落定；smooth
  /// 动画若还没停，窗关后的尾沿 scroll 回传本就会照常再刷（同单元重复采样是 no-op）。
  /// 单 Timer 复位：连续 cue 推进只保留最后一次。BUG-2227 起 `_handleReaderScroll`
  /// 在 B-3 窗内丢弃 scroll 回传时也排这一个 Timer（同一个窗、同一个补刷语义）。
  void _scheduleReanchorSettleProgressRefresh() {
    _revealProgressRefreshTimer?.cancel();
    _revealProgressRefreshTimer = Timer(
      ReadingPositionMachine.settleWindow,
      () {
        _revealProgressRefreshTimer = null;
        if (!mounted) return;
        unawaited(_refreshProgress());
      },
    );
  }

  int get _lookupSectionIndex {
    if (_lyrics.mode && _audiobook.lookupCue != null) {
      final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
        _audiobook.lookupCue!.textFragmentId,
      );
      if (frag != null) return frag.sectionIndex;
    }
    return _currentChapter;
  }

  List<AudioCue> _sentenceAudioMiningCues(AudioCue? cue) {
    if (_lyrics.mode && _lyrics.cueList.isNotEmpty) {
      return _lyrics.cueList;
    }

    final List<AudioCue>? srtCues = _audioCues.srtMiningCues(_currentChapter);
    if (srtCues != null) return srtCues;

    final List<AudioCue> sectionCues =
        _audiobook.controller?.sentenceAudioCuesForSection(
          _lookupSectionIndex,
        ) ??
        const <AudioCue>[];
    if (sectionCues.isNotEmpty) {
      return sectionCues;
    }

    final List<AudioCue> chapterCues =
        _audiobook.controller?.chapterCuesSnapshot ?? const <AudioCue>[];
    if (chapterCues.isNotEmpty) {
      return chapterCues;
    }

    // Gap word with no cue and no section/chapter cues: nothing to clip.
    return cue != null ? <AudioCue>[cue] : const <AudioCue>[];
  }

  void _syncCueSentence() {
    final AudioCue? cue = _audiobook.lookupCue;
    final EpubBook? book = _session.book;
    final String cueText = cue == null
        ? ''
        : _lyrics.mode && book != null
        ? _lyrics.cueTextResolverFor(book).textForCue(cue)
        : cue.text;
    if (cueText.isNotEmpty) {
      appModel.currentMediaSource?.setCurrentCueSentence(
        selection: FushiTextSelection(text: cueText),
      );
    } else {
      appModel.currentMediaSource?.clearCurrentCueSentence();
    }
  }

  /// TODO-104a / BUG-172：当前正查这一句对应的句子音频区间（已含 A/V 同步偏移）。
  /// 抽出来给「制卡」与「上 N 句 / 下 N 句」上下文共用，确保两条路径裁的是同一句同一
  /// 区间。返回 null 表示无音频文件，或无法从当前 cue / 句子 span 解析出区间。
  AudioPlaybackRange? _currentSentenceAudioRange() {
    final String sentence =
        appModel.currentMediaSource?.currentSentence.text ?? '';
    final ({int offset, int length})? span = _selection.matchableSpan;
    return _sentenceAudioRangeFor(
      sentence: sentence,
      cue: _audiobook.lookupCue,
      normOffset: span?.offset,
      normLength: span?.length,
    );
  }

  /// TODO-393：把任意一句（当前句或上下文句）按其整书归一化偏移解析成句子音频区间
  /// （已含 A/V 同步偏移）。上下文句没有 cue，[cue] 传 null，纯靠 [normOffset]/
  /// [normLength] 在本 section 的 cue 列表里定位（[miningSentenceAudioRange] 支持）。
  /// 无音频文件或解析不出区间时返回 null（调用方退化为只合文本）。
  AudioPlaybackRange? _sentenceAudioRangeFor({
    required String sentence,
    AudioCue? cue,
    int? normOffset,
    int? normLength,
  }) {
    final AudiobookPlayerController? audioController = _audiobook.controller;
    final List<File>? audioFiles = audioController?.audioFiles;
    if (audioFiles == null) return null;
    final AudioPlaybackRange? clip = miningSentenceAudioRange(
      cues: _sentenceAudioMiningCues(cue),
      cue: cue,
      sentence: sentence,
      sectionIndex: _lookupSectionIndex,
      sentenceNormCharOffset: normOffset,
      sentenceNormCharLength: normLength,
      delayMs: audioController?.delayMs.value ?? 0,
      headPadMs: appModel.prefsRepo.miningAudioHeadPadMs,
      tailPadMs: appModel.prefsRepo.miningAudioTailPadMs,
    );
    if (clip == null ||
        clip.audioFileIndex < 0 ||
        clip.audioFileIndex >= audioFiles.length) {
      return null;
    }
    return clip;
  }

  /// TODO-945 M1：有声书查词弹窗「导出片段视频」入口。**M1 不做任何 ffmpeg / 视频
  /// 合成**——只把当前查词选区扩成整句 cue 区间（复用 [_currentSentenceAudioRange]），
  /// 用纯函数 [classifyAudiobookClipSelection] 判定四类边界（空选区 / 纯外字 / 跨章 /
  /// 跨音频文件），逐类打日志 + 安全兜底（toast，不崩），可导出时打出
  /// {文本, startMs, endMs, audioFileIndex, 文件路径} 供 M2 起步。
  ///
  /// 边界与数据流事实（实测，见 audiobook_clip_export_test.dart）：
  /// - 纯外字选区：JS 端选区文本剔除 gaiji 图 → [ReaderSelectionController.selectionRange] 文本为空 →
  ///   走 emptySelection 分支（与「无选区」同一兜底）。
  /// - 跨章 / 跨音频文件：[_sentenceAudioRangeFor] 天生只返回**单个** [AudioPlaybackRange]
  ///   （单 audioFileIndex）；跨文件时只会落在它命中的那一段或返回 null，永不拼跨文件 →
  ///   null / 越界 → unsupportedRange 兜底。D-RANGE 限单 cue/单文件即由此事实兜底。
  /// 导出入口：先探 WebView 运行时（片段导出只剩 HTML 渲染一条路，BUG-6137），
  /// 缺失就在这里说清缺什么，而不是裁完音频、渲到一半才以 textRenderFailed 失败；
  /// 通过后才读选区并走 [_exportAudiobookClip]（探测之后再取选区，防重入门仍在
  /// 同步体里，探测期间的重复点击不会放过两次）。
  void _requestAudiobookClipExport() {
    unawaited(_exportAudiobookClipAfterRuntimeProbe());
  }

  Future<void> _exportAudiobookClipAfterRuntimeProbe() async {
    final AudiobookClipMissingRuntime? missingRuntime =
        await probeAudiobookClipMissingRuntime();
    if (!mounted) return;
    if (missingRuntime != null) {
      ErrorLogService.instance.log(
        'ReaderFushi.exportClip.webViewRuntimeMissing',
        'clip export needs a WebView runtime: $missingRuntime',
        StackTrace.current,
      );
      FushiToast.show(
        msg: missingRuntime == AudiobookClipMissingRuntime.linuxWpe
            ? t.audiobook_export_clip_needs_wpe
            : t.audiobook_export_clip_needs_webview2,
        severity: ToastSeverity.error,
      );
      return;
    }
    _exportAudiobookClip();
  }

  void _exportAudiobookClip() {
    final String selectedText =
        _selection.lyricsSelection?.text ??
        _selection.selectionRange?.text ??
        appModel.currentMediaSource?.currentSentence.text ??
        '';
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    final int audioFileCount = ctrl?.audioFiles.length ?? 0;
    // BUG-1243：多句拖选必须先按「真实选区 span」建立动态计划，再决定最终裁剪范围。
    // 旧顺序先用 currentSentence 的单句 range 做分类，随后才建多句计划，导致最终传给
    // ffmpeg 的仍是第一句窗口；动态计划又优先拿 cachedSentenceRange，覆盖了跨句选区
    // span，因而退化成「只有第一句声音 + 整段静态高亮」。
    final ({AudiobookClipPlan? plan, AudioPlaybackRange? range}) clipPlan =
        _buildAudiobookClipPlan(audioFileCount: audioFileCount);
    AudiobookClipPlan? dynamicPlan = clipPlan.plan;
    // BUG-1320：多句路径解析出的整段窗口是唯一真相源——**即使它超上限**（此时 plan 为
    // 空、逐句高亮不可用）也必须拿它去分类，分类器会据此判 tooLong 走诚实文案。旧写法
    // 在 plan 为空时一律回落 _currentSentenceAudioRange() 的单句锚，把「太长」洗成
    // 「可导出」（静默产出全文卡片 + 一句声音）或「跨章」（误导提示）。
    //
    // 有原生选区时多句路径同样是唯一真相源：解析不出窗口（选区跨章 / 跨音频文件 /
    // 定位不到 cue）就如实拒绝，绝不回落当前句——那会产出「选了三句、只有一句声音」
    // 的片段，违背「选区的字和音频至少都要包含」。只有普通点词（无原生选区）才以
    // 当前句为锚。
    final ({int offset, int length, String text})? nativeSelection =
        _selection.matchableSelectionRange;
    final bool hasNativeSelection =
        _selection.lyricsSelection != null ||
        (nativeSelection != null && nativeSelection.length > 0);
    final AudioPlaybackRange? sentenceRange =
        clipPlan.range ??
        (hasNativeSelection ? null : _currentSentenceAudioRange());

    final AudiobookClipBoundaryResult result = classifyAudiobookClipSelection(
      selectedText: selectedText,
      audioFileCount: audioFileCount,
      sentenceRange: sentenceRange,
    );

    switch (result.kind) {
      case AudiobookClipBoundaryKind.emptySelection:
        debugPrint(
          '[ReaderFushi] export-clip M1: empty/gaiji-only selection — '
          'no renderable text (selectedText.isEmpty).',
        );
        // TODO-1005 / BUG-472：此前只 debugPrint，in-app 日志页空白。补 ErrorLogService
        // 让「ffmpeg 还没跑就失败」也落进可查日志。
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.emptySelection',
          'empty/gaiji-only selection (no renderable text); '
              'audioFileCount=$audioFileCount',
          StackTrace.current,
        );
        FushiToast.show(
          msg: t.audiobook_export_clip_no_text,
          severity: ToastSeverity.error,
        );
        return;
      case AudiobookClipBoundaryKind.noAudio:
        debugPrint(
          '[ReaderFushi] export-clip M1: no audio files for this book '
          '(audioFileCount=$audioFileCount).',
        );
        // TODO-1005 / BUG-472：此前只 debugPrint，in-app 日志页空白。补 ErrorLogService。
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.noAudio',
          'no audio files for this book (audioFileCount=$audioFileCount); '
              'selectedText="${selectedText.trim()}"',
          StackTrace.current,
        );
        FushiToast.show(
          msg: t.audiobook_export_clip_no_selection,
          severity: ToastSeverity.error,
        );
        return;
      case AudiobookClipBoundaryKind.unsupportedRange:
        debugPrint(
          '[ReaderFushi] export-clip M1: no single-file cue range '
          '(cross-chapter / cross-file / gap). sentenceRange='
          '${sentenceRange == null ? 'null' : 'file=${sentenceRange.audioFileIndex} '
                    '${sentenceRange.startMs}->${sentenceRange.endMs}ms'}, '
          'audioFileCount=$audioFileCount.',
        );
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.unsupportedRange',
          'selection has no single-file cue range (cross-chapter/cross-file)',
          StackTrace.current,
        );
        FushiToast.show(
          msg: t.audiobook_export_clip_unsupported_range,
          severity: ToastSeverity.error,
        );
        return;
      case AudiobookClipBoundaryKind.tooLong:
        // BUG-1320：超时长上限此前并进 unsupportedRange，同章长选区被误报「跨章或
        // 跨音频文件」。分类层已拆出 tooLong，这里给诚实文案（含上限）。
        debugPrint(
          '[ReaderFushi] export-clip: range too long '
          '(${sentenceRange == null ? 'null' : '${sentenceRange.endMs - sentenceRange.startMs}ms'} '
          '> ${kAudiobookClipMaxDurationMs}ms) — refusing export.',
        );
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.rangeTooLong',
          'selection range too long, refusing export '
              '(durationMs=${sentenceRange == null ? -1 : sentenceRange.endMs - sentenceRange.startMs} > '
              'maxMs=$kAudiobookClipMaxDurationMs, '
              'text="${selectedText.trim()}")',
          StackTrace.current,
        );
        FushiToast.show(
          msg: t.audiobook_export_clip_too_long,
          severity: ToastSeverity.error,
        );
        return;
      case AudiobookClipBoundaryKind.exportable:
        final AudioPlaybackRange range = result.range!;
        final List<File> audioFiles = ctrl?.audioFiles ?? const <File>[];
        final File? inputFile = range.audioFileIndex < audioFiles.length
            ? audioFiles[range.audioFileIndex]
            : null;
        if (inputFile == null) {
          // 越界已被 classify 拦在 unsupportedRange，这里只是 null-safety 兜底。
          // TODO-1005 / BUG-472：此前只 toast、零日志，in-app 日志页空白。补
          // ErrorLogService（沿用同款 input/startMs/endMs 字段）让该兜底也可查。
          ErrorLogService.instance.log(
            'ReaderFushi.exportClip.inputFileNull',
            'exportable range has no input audio file '
                '(audioFileIndex=${range.audioFileIndex}, '
                'audioFileCount=${audioFiles.length}, '
                'startMs=${range.startMs}, endMs=${range.endMs}, '
                'durationMs=${range.endMs - range.startMs}, '
                'text="${selectedText.trim()}")',
            StackTrace.current,
          );
          FushiToast.show(
            msg: t.audiobook_export_clip_unsupported_range,
            severity: ToastSeverity.error,
          );
          return;
        }
        // D4 时长上限已收进 classifyAudiobookClipSelection（BUG-1320，tooLong 分支
        // 在上面给诚实文案），此处不再有散装特判。
        // M2-M5：裁音频 → 渲文本图 → H.264 .mp4 合成 → 分享/存盘。异步推进，
        // 先给一个反馈 toast；失败在管线内各自 toast。防重入：导出进行中再点直接忽略。
        if (_audiobook.clipExporting) {
          // 从前是裸 return：这是整条链路上唯一**完全静默**的用户可达早退——无
          // toast、无日志、无 debugPrint。一旦上一次导出卡住把标志钉在 true
          // （见 _runAudiobookClipPipeline 的 try/finally 说明），此后每次点导出
          // 都撞在这里，用户看到的就是「点了没反应」（BUG-2542）。视频页同性质的
          // 防重入门一直是会提示的（video_fushi/clip_export.part.dart），这边只是
          // 漏了。
          FushiToast.show(
            msg: t.audiobook_export_clip_in_progress,
            severity: ToastSeverity.info,
          );
          return;
        }
        // 拍板 GQoBc2cIjq（取代 BUG-968 的「不一致降级为静态选区卡」）：字幕措辞与
        // EPUB 选区不一致、或 cue 宽于选区时，计划照常走逐句高亮——画面显示的就是
        // 覆盖这段音频的完整 cue 文本，选区由 plan.selectionEmphasis 加强调。音频窗
        // 与画面同源于一组 cue，不再出现「一句静态字 + 多句声音」。
        // TODO-1115：尝试多句连读 + 逐句高亮跟随。把选区映射到有序 cue 列表；≥1 句即走
        // 动态路径（单句时自然退化为单句动态，仍可回退单句静态）。跨章/跨文件 span 为空
        // → dynamicPlan 为 null → 直接走原单句静态路径（never break userspace）。
        // TODO-1115 review M1：根因护栏。音频裁剪走静态 `range`（由 range.audioFileIndex
        // 选 inputFile），但起止 ms 走 dynamicPlan.globalStartMs/globalEndMs（由 span 独立
        // 解析出的 dynamicPlan.audioFileIndex 定的坐标系）。二者理论可分歧（静态走
        // `_expandAroundCue`/`_cueRange` 兜底，动态走 `_collectSpanCues` 优先序）；一旦
        // dynamicPlan.audioFileIndex != range.audioFileIndex，就会拿 A 文件的 ms 偏移去裁
        // B 文件 → 错音频 + 错高亮。此处不用 assert（release 会被剥离），用运行时判据：
        // 分歧则放弃动态、令 dynamicPlan=null，回退单句静态（宁可回退不出错产物）。
        if (dynamicPlan != null &&
            dynamicPlan.audioFileIndex != range.audioFileIndex) {
          debugPrint(
            '[ReaderFushi] export-clip: dynamic/static audioFileIndex '
            'divergence (dynamic=${dynamicPlan.audioFileIndex} '
            'static=${range.audioFileIndex}) — falling back to single-cue '
            'static to avoid cutting the wrong audio file.',
          );
          ErrorLogService.instance.log(
            'ReaderFushi.exportClip.audioFileIndexDivergence',
            'dynamic audioFileIndex=${dynamicPlan.audioFileIndex} '
                '!= static range.audioFileIndex=${range.audioFileIndex}; '
                'dropping dynamic plan, falling back to single-cue static '
                '(dynamicCues=${dynamicPlan.cueSpans.length})',
            StackTrace.current,
          );
          dynamicPlan = null;
        }
        debugPrint(
          '[ReaderFushi] export-clip start: text="${selectedText.trim()}" '
          'audioFileIndex=${range.audioFileIndex} '
          'startMs=${range.startMs} endMs=${range.endMs} '
          'durationMs=${range.endMs - range.startMs} '
          'file=${inputFile.path} '
          'dynamicCues=${dynamicPlan?.cueSpans.length ?? 0}',
        );
        unawaited(
          _runAudiobookClipPipeline(
            text: selectedText.trim(),
            inputFile: inputFile,
            audioFileIndex: range.audioFileIndex,
            startMs: range.startMs,
            endMs: range.endMs,
            dynamicPlan: dynamicPlan,
          ),
        );
        return;
    }
  }

  /// TODO-1115：把当前选区映射成「多句连读 + 逐句高亮」动态导出计划。返回 null 表示无法
  /// 走动态路径（span 为空 / 跨文件 / 分类不可导出），调用方回退单句静态。
  ///
  /// 单一真相源：[globalRange] 用 [clipExportGlobalRange]（首句 head-padded ..
  /// 末句尾 padding 放宽到 [kClipExportTailPadMs]，中间句连续不被 tailCap 切），供音频
  /// 裁剪与帧计划共用，避免二者窗口漂移。
  ({AudiobookClipPlan? plan, AudioPlaybackRange? range})
  _buildAudiobookClipPlan({required int audioFileCount}) {
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (ctrl == null) return (plan: null, range: null);
    // 歌词页拖选：盖住哪几行就是哪几条 cue，不经坐标 / 文本反查（歌词文档没有章内坐标，
    // 反查会退回选区第一句，重复台词还会认到别处）。
    final LyricsCueSelection? lyricsSelection = _selection.lyricsSelection;
    final int? lyricsStart = lyricsSelection?.normStart;
    final int? lyricsEnd = lyricsSelection?.normEnd;
    final ({int offset, int length, String text})? selection =
        lyricsSelection != null && lyricsStart != null && lyricsEnd != null
        ? (
            offset: lyricsStart,
            length: lyricsEnd - lyricsStart,
            text: lyricsSelection.text,
          )
        : _selection.matchableSelectionRange;
    // BUG-1243：导出入口的主锚是用户真实选区；只有没有原生选区（普通点词导出）时
    // 才回退 currentSentence。不能复用 matchableSpan 的「句级优先」规则——那是
    // 单句制卡语义，会把跨多句 selection 收窄回当前句。
    final ({int offset, int length})? fallbackRange = _selection.matchableSpan;
    final AudiobookClipSelectionSpan resolvedSelection =
        resolveAudiobookClipSelectionSpan(
          selectedText:
              lyricsSelection?.text ?? _selection.selectionRange?.text,
          selectedOffset: selection?.offset,
          selectedLength: selection?.length,
          fallbackText:
              lyricsSelection?.text ??
              appModel.currentMediaSource?.currentSentence.text ??
              '',
          fallbackOffset: fallbackRange?.offset,
          fallbackLength: fallbackRange?.length,
        );
    final String sentence = resolvedSelection.text;
    // TODO-1115 review M2：分类文本与静态路径（[_exportAudiobookClip] 的 selectedText）
    // 同源——`_selection.selectionRange?.text ?? currentSentence.text`。此前动态侧只用
    // currentSentence.text，与静态侧 emptySelection 判据不同调（纯外字/无选区时可能一条
    // 判空、另一条判非空）。归一到同一真相源，消除两条路径的边界分歧。
    final String classifyText = resolvedSelection.text;
    final List<AudioCue> allCues = _sentenceAudioMiningCues(
      _audiobook.lookupCue,
    );
    final List<AudioCue> span = lyricsSelection != null
        ? singleFileCueSpan(lyricsSelection.cues)
        : miningSentenceCueSpan(
            cues: allCues,
            cue: _audiobook.lookupCue,
            sentence: sentence,
            sectionIndex: _lookupSectionIndex,
            sentenceNormCharOffset: resolvedSelection.offset,
            sentenceNormCharLength: resolvedSelection.length,
          );
    if (span.isEmpty) return (plan: null, range: null);

    // 画面文本取 EPUB 正文（带振假名），不取 cue.text 听写稿；首尾补到选区边界、cue
    // 之间没被认领的正文并进前一句——选区的字一个不少（resolveClipSegments）。解不出
    // 正文（字幕合成书 / 未匹配 cue）时退回 cue 文本。
    final EpubBook? book = _session.book;
    final int? selectionOffset = resolvedSelection.offset;
    final int? selectionLength = resolvedSelection.length;
    return buildAudiobookClipPlan(
      span: span,
      allCues: allCues,
      delayMs: ctrl.delayMs.value,
      audioFileCount: audioFileCount,
      selectedText: classifyText,
      bookTexts: book == null
          ? null
          : _lyrics
                .cueTextResolverFor(book)
                .resolveClipSegments(
                  cues: span,
                  selectionSectionIndex: _lookupSectionIndex,
                  selectionNormStart: selectionOffset,
                  selectionNormEnd:
                      selectionOffset == null || selectionLength == null
                      ? null
                      : selectionOffset + selectionLength,
                ),
      images: _selection.images,
    );
  }

  /// TODO-945 M2-M5：把已验证的 {文本, 音频文件, 起止 ms} 交给公共管线
  /// [synthAudiobookClip]（裁音频 → 渲画面 → 合成 .mp4，与 `audiobook clip` 操作同一份），
  /// 再分享 / 存盘（桌面 FilePicker / 移动 Share）。任一步失败都 toast，绝不崩。
  Future<void> _runAudiobookClipPipeline({
    required String text,
    required File inputFile,
    required int audioFileIndex,
    required int startMs,
    required int endMs,
    AudiobookClipPlan? dynamicPlan,
  }) async {
    _audiobook.beginClipExport();

    String? videoPath;
    final bool isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    // 防重入标志与 try/finally **同域**（BUG-2542）：本方法的调用点是 `unawaited(...)`，
    // 置位之后、try 之外的任何抛出都会让标志永久为真，此后每次点导出都「没反应」。主题
    // 与设置的读取仍必须在首个 await 之前（避免跨 await 用 context），所以放在 try 顶部。
    try {
      FushiToast.show(
        msg: t.audiobook_export_clip_in_progress,
        severity: ToastSeverity.info,
      );
      final AudiobookClipStyle style = audiobookClipStyleFor(
        colors: _readerThemeColors,
        settings: _settings,
        contentLanguage: _session.contentLanguage,
      );
      final Directory tmpDir = await AppPaths.sessionTempDirectory();
      final String stamp = DateTime.now().millisecondsSinceEpoch.toString();

      // 本机书 = 文件路径；流式书 = 服务器地址 + 此刻现取的鉴权头（占位文件不存在）。
      AudiobookTrackInput? audioInput;
      try {
        audioInput = await _audiobook.controller?.trackInputFor(audioFileIndex);
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.trackInput',
          e,
          stack,
        );
      }
      final AudiobookClipPipelineResult result = await synthAudiobookClip(
        text: text,
        input: audioInput,
        startMs: startMs,
        endMs: endMs,
        plan: dynamicPlan,
        style: style,
        basePath: p.join(tmpDir.path, 'audiobook_clip_$stamp'),
      );
      videoPath = result.videoPath;
      if (videoPath == null) {
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.failed',
          'clip pipeline failed at ${result.failure} (input=${inputFile.path})',
          StackTrace.current,
        );
        if (mounted) {
          FushiToast.show(
            msg: t.audiobook_export_clip_failed,
            severity: ToastSeverity.error,
          );
        }
        return;
      }

      // M5：分享/存盘（与漫画有声书共用 [deliverAudiobookClipVideo]）。桌面（含
      // Linux）走 FilePicker 存盘；移动走系统 Share，面板没呈现时给诚实文案。
      final AudiobookClipDeliveryOutcome delivered =
          await deliverAudiobookClipVideo(
            videoPath: videoPath,
            fileName: 'audiobook_clip_$stamp.mp4',
            subject: text,
            isDesktop: isDesktop,
          );
      if (mounted) toastAudiobookClipDelivery(delivered);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.exportClip.pipeline', e, stack);
      debugPrint('[ReaderFushi] export-clip pipeline error: $e');
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_export_clip_failed,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      _audiobook.endClipExport();
      // 桌面端成品已 copy 到用户选定路径，清掉；移动端系统 Share 异步读取原文件，保留。
      final String? video = videoPath;
      if (isDesktop && video != null) {
        await deleteAudiobookClipTemp(File(video));
      }
    }
  }

  /// 有声书是否已激活（有控制器且本章有 cue）。Space 播放/暂停覆写的统一闸门，
  /// 正文焦点路径与底栏焦点路径（BUG-204）共用同一判据。
  bool get _hasActiveAudiobook =>
      _audiobook.controller != null &&
      _audiobook.controller!.chapterCueCount > 0;

  Future<void> _openAudioImportDialog() async {
    // 兜底早退：四个入口（底栏耳机键 / 快速设置面板 / 桌面顶栏 / 快捷键 B）在
    // 「听书」关闭时都已不渲染，这里只挡住将来新接的调用方，不是用户可达路径，
    // 故无需提示。
    if (!_moduleVisibility.isEnabled(ModuleId.listening)) return;
    if (_audioCues.srtBookUid != null) {
      await _openSrtBookReimport();
      return;
    }
    final AudiobookRepository repo = AudiobookRepository(appModel.database);

    // BUG-2208：导入对话框压着正文期间停表。
    await _studyClock.whilePaused(
      () => showAppDialog<void>(
        context: context,
        builder: (ctx) => AudiobookImportDialog(
          prefs: appModel.prefsRepo,
          bookKey: widget.bookKey,
          repo: repo,
          extractDir: _session.extractDir,
        ),
      ),
    );

    try {
      // 导入了新音频：强制重 load（停旧会话再起新），否则同书会复用旧控制器不换源。
      await _resolveAudioSlot(forceReload: true);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.openAudioImport', e, stack);
      debugPrint('[ReaderFushi] resolveAudioSlot after import failed: $e');
    }
    if (mounted) _rebuild(() {});
  }

  /// 阅读器内「重新导入」字幕书：音频与字幕两半在同一个对话框里换
  /// （[SrtBookReimportDialog] -> [reimportSrtBook] 唯一写入路径）。
  ///
  /// 旧实现只能换音频（`ReaderSrtAudioPickerDialog`），字幕书的字幕在首次导入后
  /// 无处可换——用户报的「有声书没办法重新导入 / 导不了字幕文件」即此。
  Future<void> _openSrtBookReimport({String? initialTranscriptPath}) async {
    final SrtBookRepository repo = SrtBookRepository(appModel.database);
    final SrtBook? book = await repo.findByUid(_audioCues.srtBookUid!);
    if (book == null || !mounted) return;

    final SrtBookReimportOutcome? outcome = await _studyClock.whilePaused(
      () => showAppDialog<SrtBookReimportOutcome>(
        context: context,
        builder: (_) => SrtBookReimportDialog(
          book: book,
          db: appModel.database,
          repo: repo,
          initialTranscriptPath: initialTranscriptPath,
          stopPlayback: () => _stopForSrtBookReimport(book.uid),
        ),
      ),
    );

    if (!mounted) return;
    if (outcome == null) {
      // 导入到一半没成（字幕读不出句子等）又关掉：播放已经为导入停了，接回来。
      if (_audiobook.controller == null) {
        await _resolveAudioSlot();
        if (mounted) _rebuild(() {});
      }
      return;
    }

    // 正文被重建 = 本页持有的解析树（_session.book / 章节 / WebView 里那份 HTML）整体作废。
    // 就地热换正文要重跑开书全流程（解析 -> 分页 -> 恢复位置），而恢复锚点本身也
    // 已经失效；退回书架让用户重开是唯一不会读到半新半旧内容的做法。
    if (outcome.bodyRebuilt) {
      FushiToast.show(
        msg: t.srt_book_reimport_body_rebuilt,
        severity: ToastSeverity.info,
      );
      // 经 [_exitReaderBook]：歌词模式下 PopScope 不得把它截成「关歌词层」，
      // 否则会留在解析树已作废的阅读器里。
      unawaited(_exitReaderBook());
      return;
    }

    try {
      // 换了音频：强制重 load（停旧会话再起新），否则同书会复用旧控制器不换源。
      await _resolveAudioSlot(forceReload: true);
      // 换了字幕但没重建正文（无配对 EPUB 的孤儿字幕书）：cue 已整组换过，
      // 控制器里那份是旧的，必须重灌。
      if (outcome.subtitleReplaced) {
        await _primeAudioCuesForCurrentBook();
      }
      if (mounted) _rebuild(() {});
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.srtBookReimport', e, stack);
      debugPrint('[ReaderFushi] srtBookReimport failed: $e');
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_load_error,
          severity: ToastSeverity.error,
        );
      }
    }
  }

  /// 字幕书写入之前：本页先与会话解绑，再真停掉会话。退书时本页会把控制器的位置写回库
  /// （[_syncAndFlushPosition]），留着旧控制器就是拿旧字幕编码的毫秒数盖掉刚换算好的进度。
  Future<void> _stopForSrtBookReimport(String uid) async {
    final AudiobookSession session = ref
        .read(audiobookHostProvider)
        .audiobookSession;
    await _audiobook.controller?.flushPosition();
    _detachAudioSlotFromReader(session);
    if (mounted) _rebuild(() {});
    await session.stopIfPlayingAny(<String>[uid, widget.bookKey]);
  }

  // ── 文字领读（media/audiobook/text_leads_page_stop.dart）────────────────────

  /// 把 reader 侧条件（偏好选了「文字领读」+ 当前渲染的是 VN 模式）同步给控制器，
  /// 并挂上「刚生效 → 补报当前屏」回调。控制器绑定、设置热更新、布局重载后各调
  /// 一次；跟随开关 / 歌词覆盖层由控制器自己算。
  void _syncAudiobookTextLeads() {
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (ctrl == null) return;
    ctrl.onTextLeadsActivated = _adoptTextLeadsScreen;
    ctrl.setTextLeadsRequested(
      textLeadsRequestedFor(
        linkDirection: ReaderFushiSource.instance.audiobookLinkDirection,
        vnMode: _settings?.isVnMode ?? false,
      ),
    );
  }

  /// 本页与控制器解绑（控制器是会话对象，比页面活得久）：撤掉回调并关掉文字领读。
  void _detachAudiobookTextLeads(AudiobookPlayerController ctrl) {
    ctrl.onTextLeadsActivated = null;
    ctrl.setTextLeadsRequested(false);
  }

  /// 文字领读刚生效：补报当前屏，只登记范围（屏幕不是用户翻到的，不挪音频）。
  void _adoptTextLeadsScreen() => _requestTextLeadsScreenReport(adopt: true);

  /// 让引擎强制补报一次当前屏（宿主契约方法，只有 VN 有「屏」；分页 / 连续显式不报，
  /// 见 core.js `R.wholeDocumentSemantics`）。[adopt] = 只登记范围（见
  /// [AudiobookPlayerController.onReaderPageBounds] 的 `adoptOnly`）；恢复 / 跨章落定
  /// 的补报不是 adopt——那一屏是用户翻章 / 跳章落到的，音频要跟过去。
  void _requestTextLeadsScreenReport({required bool adopt}) {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    unawaited(
      controller
          .evaluateJavascript(
            source:
                'if(window.fushiReader)'
                'window.fushiReader.reportTextLeadsScreenCues(true,$adopt);',
          )
          .catchError((Object e, StackTrace s) {
            ErrorLogService.instance.log('ReaderFushi.textLeadsReport', e, s);
            return null;
          }),
    );
  }

  /// VN 引擎 `onTextLeadsScreenCues` 回调：当前屏句子首尾 → 控制器。
  void _onTextLeadsScreenCues(ReaderTextLeadsScreenCues event) {
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (ctrl == null || !ctrl.textLeads) return;
    // 进章 / 恢复位置期间 VN 可能先渲一屏过渡屏再落到目标屏：只认落定后的那一屏
    // （_onRestoreComplete 会强制补报），否则音频会先跳到过渡屏再跳回来。
    if (_restoreInFlight) return;
    final TextLeadsPageBounds? bounds = textLeadsBoundsFromPayload(
      event.payload,
      _audioCues.allCues ?? const <AudioCue>[],
    );
    unawaited(ctrl.onReaderPageBounds(bounds, adoptOnly: event.adoptOnly));
  }
}
