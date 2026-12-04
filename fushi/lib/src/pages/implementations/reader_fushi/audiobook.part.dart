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
/// `_srtCueChapterMap` 曾是 [CuesToEpub.splitChapters] 按 cue 重算的人工切章序号，
/// 与 EPUB `_book!.chapters` 的真实 spine index **零映射**（现在从正文读回，见
/// [GeneratedBodyCueChapters]；跨章目标仍按 cue 反查真实章，下面的决策不变）。
/// 把序号直接当 index 导航会滑到错误章——常是目录/nav 页（日文 EPUB spine 首项常是目录）。本函数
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
/// / `buildPopupAudioControls` / `_currentChapterLabel`) remain in the shell,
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

      // 两张内容表都查一次：媒体类型判定只需要知道「有没有」，但语言级绑定要读
      // 它们的 language 列。`audiobooks` 表自身**没有** language 列——有声书的
      // 语言跟着它配对的 srt_books / epub_books 行走，所以这里不按 mediaType
      // 分支去取，两张都取、SRT 优先（有声书多数配 SRT）。
      final srtRow = await db.getSrtBookByBookKey(bookKey);
      final epubRow = await db.getEpubBook(bookKey);

      ProfileMediaKind mediaType;
      if (mediaTypeOverride != null) {
        mediaType = mediaTypeOverride;
      } else {
        mediaType = ProfileMediaKind.epub;
        final abRow = await db.getAudiobookByBookKey(bookKey);
        if (abRow != null) {
          mediaType = ProfileMediaKind.audiobook;
        } else if (srtRow != null) {
          mediaType = ProfileMediaKind.srtbook;
        }
      }

      // 反馈 kEFPY4cuKZ：作品级配置只在这本书的会话里生效（会话覆盖层），不切 App 的
      // 激活配置；页面 dispose 时离开会话。
      await profileVm.enterWorkSession(
        owner: this,
        bookUid: bookKey,
        languageTag: srtRow?.language ?? epubRow?.language,
        mediaType: mediaType,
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

    if (_audiobookController != null && src.volumeKeySentenceNavEnabled) {
      // 句子导航分支自带节流：沿用时间戳语义（HBK-AUDIT-120），与翻页节流不混。
      // speedMs<=0 关闭节流；读 speedMs 即生效，无残留 timer。
      if (speedMs > 0 && _lastVolumeKeyTime != null) {
        final int elapsedMs = DateTime.now()
            .difference(_lastVolumeKeyTime!)
            .inMilliseconds;
        if (elapsedMs < speedMs) return;
      }
      if (goForward) {
        _audiobookController!.skipToNextCue();
      } else {
        _audiobookController!.skipToPrevCue();
      }
      if (speedMs > 0) {
        _lastVolumeKeyTime = DateTime.now();
      }
      return;
    }

    // TODO-737: 翻页分支的节流归一到 _paginate 入口时间戳闸门（固定 throttleMs =
    // defaultScrollingSpeed），与滚轮共用 _lastPaginateTime，删音量键自有翻页节流。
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
    // 「听书」模块关闭：本函数是 reader 侧**唯一**会 initialiseAudioHandler +
    // 起/接管 [AudiobookSession]（媒体通知 + 后台播放）的地方，在这里早退即满足
    // 「模块专属后台下次启动不再拉起」——已在跑的会话不受影响（本函数只在开书 /
    // 换源时调用，不碰 session 已有的播放）。
    if (!_moduleVisibility.isEnabled(ModuleId.listening)) {
      // 歌词模式靠有声书 cue 活着；没有控制器就把它复位，与函数末尾那条
      // 「_audiobookController == null → 关歌词」是同一条不变式。
      if (_lyricsMode) {
        _lyricsMode = false;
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
    await appModel.initialiseAudioHandler();
    final AudiobookSession session = appModel.audiobookSession;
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
      return;
    }

    final AudiobookSessionLauncher launcher = appModel
        .newAudiobookSessionLauncher();
    final AudiobookSessionStartRequest? req = await launcher.resolve(bookKey);
    if (req != null) {
      // 若进程级会话已持有本书控制器（退书后台听书后重进 / 同书重开），直接复用
      // （session.book.bookKey 对 EPUB 是 bookKey、对 SRT 是 uid，与 req.info.bookKey 同源）。
      if (session.isActive && session.book?.bookKey == req.info.bookKey) {
        await _attachExistingSession(session);
      } else {
        await _startAndAttachSession(session, req);
      }
    }

    await _primeAudioCuesForCurrentBook();

    if (_audiobookController == null && _lyricsMode) {
      _lyricsMode = false;
      await ReaderFushiSource.instance.setLyricsModeForBook(
        widget.bookKey,
        false,
      );
    }
  }

  /// 解绑本页当前挂着的会话控制器（不 dispose，会话可能比本页活得久），清空所有
  /// 跟这一个音频槽绑定的缓存，等调用方重新接一个。
  void _detachAudioSlotFromReader(AudiobookSession session) {
    final AudiobookPlayerController? old = _audiobookController;
    if (old == null) return;
    session.detachReader(this);
    // 歌词模式在场时本页给旧控制器挂的「正文面脱开」随解绑一起撤（会话可能比本页
    // 活得久）；新控制器接上后由 [_reapplyLyricsReaderDetached] 补挂。
    if (_lyricsMode) old.setReaderDetached(false);
    old.setReaderVisible(true);
    _audiobookController = null;
    _syncChromePlaybackListener();
    _audiobookBookKey = null;
    _srtBookUid = null;
    _srtCueChapterMap = null;
    _srtChapterRanges = null;
    _srtChapterMapLoad = null;
    _ttsCues = null;
    // 缓存生命周期 = 音频槽绑定：detach 即失效，重接后由
    // _primeAudioCuesForCurrentBook 重灌（_prepareSasayakiCuesJson 复用它，
    // 不再每章重查全书 cue）。
    _cachedAllCues = null;
    _cachedSentenceAudio = false;
    _cueOffsetIndex = null;
  }

  /// 歌词模式在场时换接了控制器（重导入强制重载等）：把「正文面脱开」挂到新控制器
  /// 上，与 [_toggleLyricsMode] 进入分支同一不变式——歌词模式在场 ⇔ 当前控制器的
  /// 正文面脱开。
  void _reapplyLyricsReaderDetached() {
    if (_lyricsMode) _audiobookController?.setReaderDetached(true);
  }

  /// 复用 session 已持有的控制器：装 reader WebView 侧回调 + 监听 cue（经 session 转发）。
  Future<void> _attachExistingSession(AudiobookSession session) async {
    final AudiobookPlayerController? controller = session.controller;
    if (controller == null) return;
    final SessionBookInfo? info = session.book;
    // 恢复 SRT 路径标识（_srtBookUid / _audiobookBookKey），cue 同步分支据此走 SRT/EPUB。
    if (info != null) {
      if (info.isSrtBookSource) {
        _srtBookUid = info.bookKey;
      } else {
        _audiobookBookKey = info.bookKey;
      }
    }
    _installReaderSessionSurfaces(session);
    session.attachReader(this);
    _rebuild(() {
      _audiobookController = controller;
      _syncChromePlaybackListener();
    });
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
        prefs: _sourceReviewActive
            ? SessionPrefs(
                followAudio: false,
                delayMs: req.prefs.delayMs,
                speed: req.prefs.speed,
                positionMs: 0,
                imagePauseSec: req.prefs.imagePauseSec,
                volume: req.prefs.volume,
              )
            : req.prefs,
        persist: SessionPersistCallbacks(
          onPositionWrite: (String key, int positionMs) async {
            if (!_sourceReviewActive) {
              await req.persist.onPositionWrite(key, positionMs);
            }
          },
          onDelayPersist: req.persist.onDelayPersist,
          onSpeedPersist: req.persist.onSpeedPersist,
          onVolumePersist: req.persist.onVolumePersist,
          onImagePausePersist: req.persist.onImagePausePersist,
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
      if (_sourceReviewSession != null &&
          identical(session.controller, controller)) {
        await session.stop();
      }
      return;
    }
    final CardSourceLink? source = _sourceReviewSession?.link;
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
      if (_sourceReviewSession != null &&
          identical(session.controller, controller)) {
        await session.stop();
      }
      return;
    }
    if (req.info.isSrtBookSource) {
      _srtBookUid = req.info.bookKey;
      // 独立 SRT 书没有 EpubBooks 行，正文语言只能从 srt_books 读——不接这一步的话
      // SrtBooks.language 就是又一列「写了没人读」的字段（本次改动要修的正是这种）。
      // 配对 SRT 书（bookKey 非空）走 EPUB 行，语言在开书时已解析，这里不覆盖。
      unawaited(_applySrtBookLanguage(req.info.bookKey));
    } else {
      _audiobookBookKey = req.info.bookKey;
    }
    _installReaderSessionSurfaces(session);
    session.attachReader(this);
    _rebuild(() {
      _audiobookController = controller;
      _syncChromePlaybackListener();
    });
    _reapplyLyricsReaderDetached();
  }

  /// 独立 SRT 书的正文语言：`SrtBooks.language`（用户在卡菜单里指定）> 全局默认。
  ///
  /// 只对 standalone（无 EPUB backing）有意义——配对 SRT 书的正文由 EpubBooks 行
  /// 承载，语言在开书时就解析过了，这里不去覆盖它。
  Future<void> _applySrtBookLanguage(String uid) async {
    if (uid.isEmpty) return;
    final SrtBookRow? row = await appModel.database.getSrtBookByUid(uid);
    if (!mounted) return;
    _explicitContentLanguage = row?.language;
    final String? resolved = resolveContentLanguage(
      explicit: _explicitContentLanguage,
      globalDefault: appModel.prefsRepo.defaultContentLanguage,
    );
    appModel.currentLookupLanguage = resolved;
    if (resolved == _contentLanguage) return;
    _contentLanguage = resolved;
    _invalidateStyleCache();
  }

  /// 把 reader 主题样式 + reader 弹窗查词装进 session（attach 期悬浮窗用 reader 主题）。
  void _installReaderSessionSurfaces(AudiobookSession session) {
    session.installReaderSurfaces(
      floatingLyricStyle: _readerFloatingLyricStyle,
      onFloatingLyricLookup: _lookupFromFloatingLyric,
    );
  }

  Future<void> _primeAudioCuesForCurrentBook() async {
    final AudiobookPlayerController? controller = _audiobookController;
    if (controller == null) return;

    // TTS 朗读：cue 只在会话内存里（每句一条、全是 fushi-cue:// 句级片段）。
    final List<AudioCue>? ttsCues = _ttsCues;
    if (ttsCues != null) {
      controller.setAllBookCues(ttsCues);
      controller.setChapterCues(ttsCues);
      _cachedAllCues = ttsCues;
      _cachedSentenceAudio = true;
      return;
    }

    if (_srtBookUid != null) {
      final SrtBookRepository repo = SrtBookRepository(appModel.database);
      final List<AudioCue> cues = await repo.cuesFor(_srtBookUid!);
      controller.setChapterCues(cues);
      controller.setAllBookCues(cues);
      _cachedAllCues = cues;
      // BUG-395：SRT 书可被 matcher 匹配进真 EPUB（cue 为 sasayaki://），此处不能
      // 硬编码 false——与 _prepareSasayakiCuesJson 的判据保持一致，按 cue 内容计算。
      _cachedSentenceAudio = cues.any(
        (c) => SubtitleRematchCodec.tryDecode(c.textFragmentId) != null,
      );
      await _loadSrtChapterMap();
      return;
    }

    final String? bookKey = _audiobookBookKey;
    if (bookKey == null || _book == null) return;

    final AudiobookRepository repo = AudiobookRepository(appModel.database);
    final List<AudioCue> allCues = await repo.cuesForBook(bookKey);
    controller.setAllBookCues(allCues);
    _cachedAllCues = allCues;
    _cachedSentenceAudio = allCues.any(
      (c) => SubtitleRematchCodec.tryDecode(c.textFragmentId) != null,
    );

    // SRT 格式导入的 Audiobook 在 matcher 全部失败时，cue 的
    // chapterHref 仍为 'srt://default'，按 EPUB 章节 href 查不到。
    // 与 SrtBook 路径对齐，直接用全部 cue。
    if (_cachedSentenceAudio || audiobookCuesUseWholeBookForChapter(allCues)) {
      controller.setChapterCues(allCues);
      return;
    }

    // 歌词模式：正文停着不换章，控制器的当前句在整书 cue 上解析（见
    // [_useWholeBookCuesForLyrics]）；按章装是正文跟随的事。
    if (_lyricsMode) {
      controller.setChapterCues(allCues);
      return;
    }
    final String chapterHref = _book!.chapters[_currentChapter].href;
    final List<AudioCue> chapterCues = await repo.cuesForChapter(
      bookKey: bookKey,
      chapterHref: chapterHref,
    );
    controller.setChapterCues(chapterCues);
  }

  /// 独立字幕书的 cue → 章映射（[_srtCueChapterMap] / [_srtChapterRanges]）：从
  /// **正文本身**读回每章带的 `data-cue-id`（[GeneratedBodyCueChapters]），不按切章
  /// 规则从 cue 重算。正文是「这本书按哪套章节生成」的唯一记录：旧书按 500 cue /
  /// 10 分钟生成、新书按内嵌章节标记 / 音频文件边界生成（[planCueChapters]），重算
  /// 只会与其中一种对得上。章节文件在后台 isolate 读；同一次音频槽绑定只读一次
  /// （书还没开好时不记，下次再读）。
  Future<void> _loadSrtChapterMap() {
    final EpubBook? book = _book;
    final String? uid = _srtBookUid;
    if (book == null || uid == null) return Future<void>.value();
    return _srtChapterMapLoad ??= _readSrtChapterMap(book, uid);
  }

  Future<void> _readSrtChapterMap(EpubBook book, String uid) async {
    final List<String?> paths = <String?>[
      for (int i = 0; i < book.chapters.length; i++) _chapterFilePath(i)?.path,
    ];
    final GeneratedBodyCueChapters body = await compute(
      GeneratedBodyCueChapters.readChapterFiles,
      paths,
    );
    // 读盘期间换了书 / 解绑了音频槽：结果属于旧绑定，丢弃。
    if (!mounted || !identical(book, _book) || uid != _srtBookUid) return;
    _srtCueChapterMap = body.chapterOfCue;
    _srtChapterRanges = body.ranges;
  }

  /// 有声书 fragment（可匹配坐标）在正文里的学习单位区间：只经本章 [ChapterTextMap]
  /// 换算（BUG-2333：可匹配偏移不能直接当学习单位用）。章不在 / 映射表建不出 / 区间
  /// 不合法时返回 null。
  StudySpan? _studyRangeForAudioFragment(SubtitleRematchFragment frag) {
    final EpubBook? book = _book;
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
  /// 已下发给 WebView 的章直接取 [_sanitizedHtmlCache] 里随 HTML 一起建的那份（与运行时
  /// DOM 同源）；还没下发的章（有声书跨章、开书前按 cue 定起点）经
  /// [ReaderResourceSanitizer.chapterTextMap] 走同一条清洗链建，按章 LRU 缓存 3 章——当前章
  /// 与相邻章就够，长有声书一路播下去不该攒下整本书的逐字表。
  ChapterTextMap? _chapterTextMapFor(int section) {
    final EpubResolvedPath? filePath = _chapterFilePath(section);
    final SanitizedChapterHtml? served = filePath == null
        ? null
        : _sanitizedHtmlCache[filePath];
    if (served != null) return served.textMap;
    final String html = _book!.chapters[section].html;
    final ({String html, ChapterTextMap? map})? cached = _chapterTextMaps
        .remove(section);
    final ChapterTextMap? map = cached != null && identical(cached.html, html)
        ? cached.map
        : ReaderResourceSanitizer.chapterTextMap(html);
    _chapterTextMaps[section] = (html: html, map: map);
    while (_chapterTextMaps.length > 3) {
      _chapterTextMaps.remove(_chapterTextMaps.keys.first);
    }
    return map;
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
  bool _restoreFromCurrentAudioCue() {
    final AudioCue? cue = _audiobookController?.cueAtCurrentPositionInBook();
    if (cue == null || _book == null) return false;

    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (frag != null &&
        frag.sectionIndex >= 0 &&
        frag.sectionIndex < _book!.chapters.length) {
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

    if (_srtCueChapterMap != null && _srtChapterRanges != null) {
      final int? srtChapter = _srtCueChapterMap![cue.sentenceIndex];
      final (int, int)? srtRange =
          srtChapter != null &&
              srtChapter >= 0 &&
              srtChapter < _srtChapterRanges!.length
          ? _srtChapterRanges![srtChapter]
          : null;
      if (srtChapter != null &&
          srtRange != null &&
          srtChapter < _book!.chapters.length) {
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
        : _chapterIndexForText(cue.text);
    if (fallbackChapter < 0) return false;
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
    if (_book == null) return -1;
    final String chapterHref = cue.chapterHref.trim();
    if (chapterHref.isEmpty) return -1;
    for (int i = 0; i < _book!.chapters.length; i++) {
      if (_book!.chapters[i].href == chapterHref) {
        return i;
      }
    }
    return -1;
  }

  int _chapterIndexForText(String text) {
    if (_book == null) return -1;
    final String needle = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (needle.length < 6) return -1;
    for (int i = 0; i < _book!.chapters.length; i++) {
      final String chapterText = _book!.chapterPlainText(i);
      if (chapterText.contains(needle)) {
        return i;
      }
    }
    return -1;
  }

  /// TODO-807：把一条 SRT cue 反查回 `_book!.chapters` 的**真实** index。
  ///
  /// `_srtCueChapterMap` 从正文读回（[_loadSrtChapterMap]），value 就是真实章号：
  /// 命中直接用（cue 生成的正文里这句就在那一章）。没命中（正文不是 cue 生成的、
  /// 正文读不到）再按 cue 的 `chapterHref` 精确匹配章节 href，最后按 cue 正文文本
  /// 在各章正文里查（短文本不可靠则放弃）。都失败返回 -1，调用方据此**保位不跳**，
  /// 绝不回退到 index 0。
  int _resolveSrtCueChapter(AudioCue cue) {
    final int? inBody = _srtCueChapterMap?[cue.sentenceIndex];
    if (inBody != null &&
        inBody >= 0 &&
        inBody < (_book?.chapters.length ?? 0)) {
      return inBody;
    }
    final int byHref = _chapterIndexForCue(cue);
    if (byHref >= 0) return byHref;
    return _chapterIndexForText(cue.text);
  }

  void _onCueChanged() {
    if (!mounted || _controller == null) return;
    final AudiobookPlayerController? controller = _audiobookController;
    if (controller == null) return;
    // BUG-2212：听书播放态是阅读输入——每次 cue 推进喂一次空闲门。歌词模式没有
    // 滚动回传（不经滚动采样 `_runScrollSample`），听一小时只计到空闲门 10 分钟；
    // 非歌词模式的跟随也顺带经过（无害，与滚动回传的 touch 幂等）。暂停态的被动
    // 高亮（重开 / 手动跳句）不算播放，不喂。
    if (controller.isPlaying) _studyClock?.touch();
    // BUG-2558：播放态翻转（媒体中心暂停键 / 耳机键 / 播完 / 拔耳机）要立刻把时钟运行
    // 态对齐回判据——后台听书时它是唯一能豁免生命周期停表的输入，而暂停之后没有新的
    // cue 会再来叫醒这里。
    _noteAudiobookPlayingForStudyClock(controller.isPlaying);

    // 这一次通知要不要把当前句滚进视口：状态机随通知给出唯一答案。显式跳句落定的
    // 那一次（反馈 yk2XDOGh-H，暂停中也 reveal）与强制对齐只随它发出的那一次通知生效，
    // 不留到之后某次通知迟到生效；被动更新不受影响（BUG-2961）。
    final RevealDecision revealDecision = controller.revealDecision;

    // 歌词模式是独立模式（2026-11-10 所有者拍板，取代 10-04 的「覆盖层 + 正文在
    // 下面跟随」）：正文面脱开、停在进歌词那一刻的位置；这里只同步歌词层，并把当前
    // 句落定成歌词模式自己的阅读位置 / 阅读单元（[_settleLyricsCue]），随即返回——
    // 下面整段是正文跟随（翻页 / 高亮 / 跨章），歌词模式不走。强制对齐让歌词层把当前
    // 行滚回居中（BUG-757）；正文脱开时状态机不发显式跳句 / 被动跟读的 reveal。
    if (_lyricsMode) {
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
      if (frag == null && _srtCueChapterMap != null) {
        final int? cueChapter = _srtCueChapterMap![cue.sentenceIndex];
        // TODO-807 根因：_srtCueChapterMap 曾是 CuesToEpub.splitChapters 按 cue
        // 重算的「人工切章序号」（≤500cue/≤10min 切），与 _book!.chapters 的真实
        // spine index 零映射。以前把 cueChapter 直接当 chapters index 喂给
        // _navigateToChapter → 跨章时滑到 chapters[cueChapter]，常命中目录/nav
        // 页（日文 EPUB spine 首项常是目录）。导航目标一律经反查
        // （_resolveSrtCueChapter：正文读回的章号，再 chapterHref，再正文文本）；
        // 反查失败一律保位只高亮、绝不导航、绝不回退到 index 0。
        final int realChapter = _resolveSrtCueChapter(cue);
        final int navTarget = audiobookSrtCrossChapterTarget(
          resolvedChapter: realChapter,
          currentChapter: _currentChapter,
          resolvedIsNav: _book?.isChapterNav(realChapter) ?? false,
        );
        if (cueChapter != null && navTarget >= 0) {
          if (reveal && !_restoreInFlight) {
            // TODO-746: land on the cue's real in-chapter position instead of
            // the default progress=0.0 → restoreProgress(0) → scrollToChapterStart
            // six-fold clear (the "slides to chapter 1" symptom). cueChapter is a
            // map hit, so the chapter has structure; a null progress (single-cue
            // chapter) falls back to that chapter's start, which is its real
            // position, not a zero sentinel.
            final List<(int, int)?>? ranges = _srtChapterRanges;
            final (int, int)? range =
                ranges != null && cueChapter >= 0 && cueChapter < ranges.length
                ? ranges[cueChapter]
                : null;
            double? progress;
            if (range != null) {
              final (int first, int last) = range;
              progress = audiobookSrtCrossChapterProgress(
                sentenceIndex: cue.sentenceIndex,
                first: first,
                last: last,
              );
            }
            // 导航的是反查到的真实章节 index（navTarget），不是 splitChapters
            // 序号；navTarget 已剔除「反查不到 / 目录页 / 同章」三种保位情况。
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
        // 分桶变了但反查不到真实章（chapterHref 不匹配、文本
        // 太短、或该 cue 属于一个不作为导航目标的页）→ 不跨章，落到下方统一
        // highlight 收尾（保位只高亮、不归零）。
      }
    }
    // TODO-724：仅当图片暂停开启（imagePauseSec>0）时，cue 推进跨过插图才把视口
    // 滚到插图（配合 Dart 的 triggerImagePause 暂停让用户看见）。imagePauseSec=0
    // 时图片暂停关闭，绝不滚图，否则视口会无预兆跳到不知哪张图（用户报告症状）。
    // 歌词模式到不了这里（上面的歌词分支已返回；插图停留归歌词插图状态机）。
    final bool pauseEnabled = audiobookTextImagePauseEnabled(
      imagePauseSec: controller.imagePauseSec.value,
      lyricsMode: _lyricsMode,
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
    final int edgeGen = ++_audioCueEdgeGen;
    controller.clearCueEdgeWatch();
    _syncAudioCueTail(controller, cue);
    // 本方法是播放器监听的同步回调，高亮只能放飞；WebView 正在销毁 / 换文档时
    // evaluateJavascript 会抛，错误由 logHighlightError 接住记日志（BUG-4811）。
    final Future<void> highlighted = AudiobookBridge.highlight(
      _controller!,
      cue: cue,
      reveal: reveal,
      pauseEnabled: pauseEnabled,
      fromChapterStart: _consumeAudioChapterArrival(cue),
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
    if (_lyricsMode ||
        _restoreInFlight ||
        _book == null ||
        newSection < 0 ||
        newSection >= _book!.chapters.length) {
      _audiobookController?.cancelChapterTransition();
      return;
    }
    // TODO-807（路径 B 守卫）：sasayaki 跨章用 frag.sectionIndex 当真实章 index，
    // 但若该 index 指向 EPUB 目录/nav 页（spine 含目录页时），导航过去就把用户
    // 甩到目录。命中 nav 页则保位不跳（取消跳章守卫、保留当前章），与「反查不到
    // 不跳」语义一致，绝不归零到 index 0。
    if (_book!.isChapterNav(newSection)) {
      _audiobookController?.cancelChapterTransition();
      return;
    }
    // Validate the matched fragment against the target chapter and convert its audio
    // coordinate to a learning-unit anchor before entering the restore chain.
    final AudioCue? cue = _audiobookController?.currentCue;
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
      _audiobookController?.cancelChapterTransition();
      return;
    }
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
      _audiobookController?.cancelChapterTransition();
      return;
    }
    // 章首插图：音频是从上一章**连续读过来**的，目标章第一句之前的插图（章扉画 /
    // 被吸收进宿主顶部的单图片章）已被音频跨过。但新文档里 cue 推进锚点是空的
    // （载入后 resetImagePauseAnchor 归零），__fushiImageBetween(null, el) 直接判无图
    // → 章首图既不触发图片等待、也不揭防剧透遮罩。这里记下「本次到达由音频跨章驱动」，
    // 让落地后第一次真实高亮把文档开头当作上一句锚点（见 _onCueChanged →
    // AudiobookBridge.highlight(fromChapterStart)）。图片章停留序列若已在目标宿主上
    // 停留 + 揭遮罩过（被吸收图片章场景），不再二次触发。
    _audioChapterArrivalSection = pausedOnTarget ? -1 : newSection;
    // BUG-3798：守卫是为这次导航竖的，它的正常解除靠导航的 restore 回执 /
    // 中止收尾。导航被拒（目标经图片合并重定向后落在目录页、WebView / 书已失效）时
    // 两者都不会发生，连 content-ready 兜底都没武装——这里不放，守卫就永久卡 true：
    // cue 冻结在旧句、高亮不再跟随、上下句拿冻结索引算目标。被拒即「本次跨章请求
    // 已取消」的明确信号，由发起方当场释放。
    if (!await _navigateToChapter(newSection, charOffset: studyOffset)) {
      _audioChapterArrivalSection = -1;
      _audiobookController?.cancelChapterTransition();
    }
  }

  /// 消费 [_audioChapterArrivalSection]：仅当目标章已经落地（不在恢复中、当前章就是
  /// 到达章）且本次高亮是一条真实 cue 时返回 true，并清掉标记；其余情况原样保留
  /// （载入期的瞬态 notify、未匹配 cue 的清高亮都不消费，等第一条匹配 cue 落地）。
  bool _consumeAudioChapterArrival(AudioCue? cue) {
    final int section = _audioChapterArrivalSection;
    if (section < 0) return false;
    if (cue == null || cue.textFragmentId.isEmpty) return false;
    if (_restoreInFlight || _currentChapter != section) return false;
    _audioChapterArrivalSection = -1;
    return true;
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
  /// 序列期间用 [_imageChapterPauseInFlight] 防重入，并让控制器在整段序列里持住
  /// [AudiobookPlayerController.holdChapterTransition] 守卫——否则每个中间章载入完成
  /// 的 `notifySectionRestoreCompleted` 会把 `_chapterTransition` 清回 false，下一
  /// tick 可能重入 `onCrossChapter` 乱跳。
  ///
  /// 返回值：序列最后一次停留是否落在 [targetSection] 自己的宿主页上（被吸收单图片章
  /// 场景，TODO-1128：停留 + 揭遮罩已经在目标章顶部做过）。调用方据此决定落地后是否
  /// 还要把章首插图当作「音频刚跨过的图」再处理一次。
  Future<bool> _pauseThroughImageOnlyChapters(int targetSection) async {
    final AudiobookPlayerController? controller = _audiobookController;
    if (controller == null || _book == null || _imageChapterPauseInFlight) {
      return false;
    }
    final List<int> imageChapters = imageOnlyChaptersToPauseBetween(
      fromChapter: _currentChapter,
      toChapter: targetSection,
      pauseSec: controller.imagePauseSec.value,
      chapterCount: _book!.chapters.length,
      isImageOnly: _book!.isImageOnlyChapter,
      isNav: _book!.isChapterNav,
    );
    if (imageChapters.isEmpty) return false;
    _imageChapterPauseInFlight = true;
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
        if (!mounted || _lyricsMode) break;
        final int resolved = _resolveNavChapter(chapter);
        if (resolved == lastResolved) continue;
        lastResolved = resolved;
        // 中间章载入完成会清掉 _chapterTransition；序列未结束前重新持住，防重入跨章。
        controller.holdChapterTransition();
        final bool loaded = await _navigateToChapterAndWait(chapter);
        if (!mounted || _lyricsMode) break;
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
      _imageChapterPauseInFlight = false;
      // 序列收尾：先解除控制器侧的序列守卫，再持住跨章守卫；最终的
      // _navigateToChapter(targetSection) 会再触发一次 notifySectionRestoreCompleted，
      // 此时 _imageChapterPauseActive 已为 false，正常清守卫并落到目标章。
      controller.setImageChapterPauseActive(false);
      controller.holdChapterTransition();
    }
    return pausedOnTarget;
  }

  Future<void> _handleBoundarySkip(int delta) async {
    final AudiobookPlayerController? controller = _audiobookController;
    if (controller == null) return;
    // 「当前章」取阅读位置所在章：歌词模式下正文停在进歌词那一刻的章
    // （`_currentChapter` 不再跟随音频），越界目标要从当前句所在章算，否则在全书
    // 首 / 末句按上一句 / 下一句会把音频甩到正文停着的那一章旁边。
    final int targetSec = _readingChapter + delta;
    if (_book == null || targetSec < 0 || targetSec >= _book!.chapters.length) {
      return;
    }
    final List<AudioCue> targetCues = controller.sentenceAudioCuesForSection(
      targetSec,
    );
    if (targetCues.isEmpty) {
      // 歌词模式下正文面脱开：没有句子的章在歌词里不存在，不去挪停着的正文。
      if (_lyricsMode) return;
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

  /// 分页模式且「跨页句子」选了「读到页边就翻」（默认）。歌词模式正文脱开，不算。
  bool get _audiobookPageEdgeFollowActive =>
      !_lyricsMode &&
      _settings?.viewMode == ReaderViewMode.paginated &&
      ReaderFushiSource.instance.audiobookPageSplitFollow ==
          kAudiobookPageSplitPageEdge;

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
    if (!mounted || gen != _audioCueEdgeGen) return;
    final AudiobookPlayerController? controller = _audiobookController;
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
    final AudiobookPlayerController? controller = _audiobookController;
    if (!mounted ||
        web == null ||
        controller == null ||
        !controller.shouldRevealCurrentCue ||
        !_audiobookPageEdgeFollowActive) {
      return;
    }
    final int gen = ++_audioCueEdgeGen;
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
    final AudiobookPlayerController? controller = _audiobookController;
    if (!mounted ||
        web == null ||
        controller == null ||
        !controller.shouldRevealCurrentCue ||
        !_audiobookPageEdgeFollowActive) {
      return;
    }
    final int gen = ++_audioCueEdgeGen;
    _audioCueTail = null;
    _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
    await AudiobookBridge.dropAudioCueTail(web);
    if (!mounted || gen != _audioCueEdgeGen) return;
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
    if (_lyricsMode && _lookupCue != null) {
      final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
        _lookupCue!.textFragmentId,
      );
      if (frag != null) return frag.sectionIndex;
    }
    return _currentChapter;
  }

  void _cacheMatchableSelection(ReaderSelectionData data) {
    _cachedMatchableSelectionRange =
        data.matchableOffset != null && data.matchableLength != null
        ? (
            offset: data.matchableOffset!,
            length: data.matchableLength!,
            text: data.text,
          )
        : null;
    _cachedMatchableSentenceRange =
        data.sentenceMatchableOffset != null &&
            data.sentenceMatchableLength != null
        ? (
            offset: data.sentenceMatchableOffset!,
            length: data.sentenceMatchableLength!,
          )
        : null;
  }

  /// 查词卡顿（P2）：旧实现每次查词把全书 cue 解码两轮（先按章过滤、再比区间）。现在
  /// 用 [AudioCueOffsetIndex] 缓存本章解码结果，cue 列表实例或章号变了才重建；与
  /// `sentenceAudioCuesForSection` + 顺序首个命中的旧语义逐位相同。
  AudioCue? _findCueForOffset(MatchableOffset matchableOffset) {
    final AudiobookPlayerController? ctrl = _audiobookController;
    if (ctrl == null) return null;
    final List<AudioCue> cues = ctrl.chapterCuesSnapshot;
    AudioCueOffsetIndex? index = _cueOffsetIndex;
    if (index == null || !index.matches(cues, _currentChapter)) {
      index = AudioCueOffsetIndex.build(cues, _currentChapter);
      _cueOffsetIndex = index;
    }
    return index.cueAt(matchableOffset);
  }

  AudioCue? _findCueForSentence(String sentence) {
    if (_srtBookUid == null) return null;
    final List<AudioCue>? allCues = _cachedAllCues;
    if (allCues == null || allCues.isEmpty) return null;

    final int chapter = _currentChapter;
    int startIdx = 0;
    int endIdx = allCues.length;
    final (int, int)? range =
        _srtChapterRanges != null &&
            chapter >= 0 &&
            chapter < _srtChapterRanges!.length
        ? _srtChapterRanges![chapter]
        : null;
    if (range != null) {
      final (int first, int last) = range;
      startIdx = first;
      endIdx = last + 1;
    }

    final String needle = sentence.trim();
    if (needle.isEmpty) return null;

    for (int i = startIdx; i < endIdx && i < allCues.length; i++) {
      if (allCues[i].text.trim() == needle) return allCues[i];
    }
    for (int i = startIdx; i < endIdx && i < allCues.length; i++) {
      if (allCues[i].text.length > 2 && needle.contains(allCues[i].text)) {
        return allCues[i];
      }
    }
    return null;
  }

  List<AudioCue> _sentenceAudioMiningCues(AudioCue? cue) {
    if (_lyricsMode && _lyricsCueList.isNotEmpty) {
      return _lyricsCueList;
    }

    final List<AudioCue>? allCues = _cachedAllCues;
    if (_srtBookUid != null && allCues != null && allCues.isNotEmpty) {
      final int chapter = _currentChapter;
      final (int, int)? range =
          _srtChapterRanges != null &&
              chapter >= 0 &&
              chapter < _srtChapterRanges!.length
          ? _srtChapterRanges![chapter]
          : null;
      if (range != null) {
        final (int first, int last) = range;
        final int safeFirst = first.clamp(0, allCues.length);
        final int safeLast = (last + 1).clamp(safeFirst, allCues.length);
        return allCues.sublist(safeFirst, safeLast);
      }
      return allCues;
    }

    final List<AudioCue> sectionCues =
        _audiobookController?.sentenceAudioCuesForSection(
          _lookupSectionIndex,
        ) ??
        const <AudioCue>[];
    if (sectionCues.isNotEmpty) {
      return sectionCues;
    }

    final List<AudioCue> chapterCues =
        _audiobookController?.chapterCuesSnapshot ?? const <AudioCue>[];
    if (chapterCues.isNotEmpty) {
      return chapterCues;
    }

    // Gap word with no cue and no section/chapter cues: nothing to clip.
    return cue != null ? <AudioCue>[cue] : const <AudioCue>[];
  }

  /// 取与 [_book] 同生命周期的 [LyricsCueTextResolver]（字段在 State 上，见
  /// [_lyricsCueTextResolver]）：它自带三章 LRU 缓存，每次查词都 new 一个等于
  /// 每次查词整章重解析 DOM，白白叠在查词延迟上。
  LyricsCueTextResolver _lyricsCueTextResolverFor(EpubBook book) {
    final LyricsCueTextResolver? cached = _lyricsCueTextResolver;
    if (cached != null && identical(cached.book, book)) return cached;
    return _lyricsCueTextResolver = LyricsCueTextResolver(book);
  }

  void _syncCueSentence() {
    final AudioCue? cue = _lookupCue;
    final EpubBook? book = _book;
    final String cueText = cue == null
        ? ''
        : _lyricsMode && book != null
        ? _lyricsCueTextResolverFor(book).textForCue(cue)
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
    final ({int offset, int length})? span = _miningSpanRange();
    return _sentenceAudioRangeFor(
      sentence: sentence,
      cue: _lookupCue,
      normOffset: span?.offset,
      normLength: span?.length,
    );
  }

  /// 音频使用匹配字符坐标：优先整句，缺失时用选区。学习单位范围不能
  /// 与字幕的 normCharStart/End 比较；旧 payload 没有匹配坐标时保留 null，
  /// 由音频匹配器使用 cue 身份或文本。
  ({int offset, int length})? _miningSpanRange() {
    final ({int offset, int length})? sentenceRange =
        _cachedMatchableSentenceRange;
    if (sentenceRange != null) {
      return sentenceRange;
    }
    final ({int offset, int length, String text})? selectionRange =
        _cachedMatchableSelectionRange;
    if (selectionRange != null) {
      return (offset: selectionRange.offset, length: selectionRange.length);
    }
    return null;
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
    final AudiobookPlayerController? audioController = _audiobookController;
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
      headPadMs: appModel.miningAudioHeadPadMs,
      tailPadMs: appModel.miningAudioTailPadMs,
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
  /// - 纯外字选区：JS 端选区文本剔除 gaiji 图 → [_cachedSelectionRange] 文本为空 →
  ///   走 emptySelection 分支（与「无选区」同一兜底）。
  /// - 跨章 / 跨音频文件：[_sentenceAudioRangeFor] 天生只返回**单个** [AudioPlaybackRange]
  ///   （单 audioFileIndex）；跨文件时只会落在它命中的那一段或返回 null，永不拼跨文件 →
  ///   null / 越界 → unsupportedRange 兜底。D-RANGE 限单 cue/单文件即由此事实兜底。
  void _exportAudiobookClip() {
    final String selectedText =
        _cachedSelectionRange?.text ??
        appModel.currentMediaSource?.currentSentence.text ??
        '';
    final AudiobookPlayerController? ctrl = _audiobookController;
    final int audioFileCount = ctrl?.audioFiles.length ?? 0;
    // BUG-1243：多句拖选必须先按「真实选区 span」建立动态计划，再决定最终裁剪范围。
    // 旧顺序先用 currentSentence 的单句 range 做分类，随后才建多句计划，导致最终传给
    // ffmpeg 的仍是第一句窗口；动态计划又优先拿 cachedSentenceRange，覆盖了跨句选区
    // span，因而退化成「只有第一句声音 + 整段静态高亮」。
    final ({_AudiobookClipDynamicPlan? plan, AudioPlaybackRange? range})
    clipPlan = _buildAudiobookClipPlan(audioFileCount: audioFileCount);
    _AudiobookClipDynamicPlan? dynamicPlan = clipPlan.plan;
    // BUG-1320：多句路径解析出的整段窗口是唯一真相源——**即使它超上限**（此时 plan 为
    // 空、逐句高亮不可用）也必须拿它去分类，分类器会据此判 tooLong 走诚实文案。旧写法
    // 在 plan 为空时一律回落 _currentSentenceAudioRange() 的单句锚，把「太长」洗成
    // 「可导出」（静默产出全文卡片 + 一句声音）或「跨章」（误导提示）。
    final AudioPlaybackRange? sentenceRange =
        clipPlan.range ?? _currentSentenceAudioRange();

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
        if (_audiobookClipExporting) {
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
        // BUG-1321：字幕措辞与 EPUB 选区不一致时禁用逐句高亮（静态精确选区卡，
        // BUG-968 契约不变），但整段音频窗已经通过 sentenceRange 进入 range——静态
        // 回退裁的仍是整段选区音频，不再塌缩成单句。
        if (dynamicPlan != null && !dynamicPlan.cueTextMatches) {
          debugPrint(
            '[ReaderFushi] export-clip: cue text != selection — static '
            'exact-selection card over the full selection window.',
          );
          dynamicPlan = null;
        }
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
  ({_AudiobookClipDynamicPlan? plan, AudioPlaybackRange? range})
  _buildAudiobookClipPlan({required int audioFileCount}) {
    final AudiobookPlayerController? ctrl = _audiobookController;
    if (ctrl == null) return (plan: null, range: null);
    final ({int offset, int length, String text})? selection =
        _cachedMatchableSelectionRange;
    // BUG-1243：导出入口的主锚是用户真实选区；只有没有原生选区（普通点词导出）时
    // 才回退 currentSentence。不能复用 _miningSpanRange 的「句级优先」规则——那是
    // 单句制卡语义，会把跨多句 selection 收窄回当前句。
    final ({int offset, int length})? fallbackRange = _miningSpanRange();
    final AudiobookClipSelectionSpan resolvedSelection =
        resolveAudiobookClipSelectionSpan(
          selectedText: _cachedSelectionRange?.text,
          selectedOffset: selection?.offset,
          selectedLength: selection?.length,
          fallbackText: appModel.currentMediaSource?.currentSentence.text ?? '',
          fallbackOffset: fallbackRange?.offset,
          fallbackLength: fallbackRange?.length,
        );
    final String sentence = resolvedSelection.text;
    // TODO-1115 review M2：分类文本与静态路径（[_exportAudiobookClip] 的 selectedText）
    // 同源——`_cachedSelectionRange?.text ?? currentSentence.text`。此前动态侧只用
    // currentSentence.text，与静态侧 emptySelection 判据不同调（纯外字/无选区时可能一条
    // 判空、另一条判非空）。归一到同一真相源，消除两条路径的边界分歧。
    final String classifyText = resolvedSelection.text;
    final List<AudioCue> allCues = _sentenceAudioMiningCues(_lookupCue);
    final List<AudioCue> span = miningSentenceCueSpan(
      cues: allCues,
      cue: _lookupCue,
      sentence: sentence,
      sectionIndex: _lookupSectionIndex,
      sentenceNormCharOffset: resolvedSelection.offset,
      sentenceNormCharLength: resolvedSelection.length,
    );
    if (span.isEmpty) return (plan: null, range: null);

    final AudioPlaybackRange? globalRange = clipExportGlobalRange(
      span: span,
      allCues: allCues,
      delayMs: ctrl.delayMs.value,
    );
    // TODO-1147（用户回访「高亮迟钝」第二根因·时基不一致）：globalRange 已按 A/V
    // 偏移平移 +delayMs（cue 在音频里真实出现于 startMs+delayMs），帧计划拿它当
    // 时间轴；cue 起止必须同步平移，否则逐句高亮整体偏移 delayMs。
    final List<AudiobookClipCueSpan> cueSpans = clipCueSpansWithDelay(
      span: span,
      delayMs: ctrl.delayMs.value,
    );

    final AudiobookClipMultiCueResult result = classifyAudiobookClipMultiCue(
      selectedText: classifyText,
      audioFileCount: audioFileCount,
      globalRange: globalRange,
      cueSpans: cueSpans,
    );
    // BUG-1320：分类不可导出时**不能**一律 `return null` —— 那会把「窗口超上限」
    // 和「压根没窗口」压成同一个信号，超长选区因此回落单句锚，产出「整段文字的卡片 +
    // 只有一句声音」或弹出误导的「跨章」提示。[audiobookClipPlanRange] 只在真的没窗口
    // 时才返回 null；tooLong 的超限窗口原样透出去，由单句分类器复判成诚实的「太长」。
    final AudioPlaybackRange? planRange = audiobookClipPlanRange(
      kind: result.kind,
      globalRange: globalRange,
    );
    if (!result.isExportable) return (plan: null, range: planRange);

    // Aligned cues are subtitle data, not necessarily the exact EPUB text the
    // user selected. Mismatches must use the static exact-selection card.
    // BUG-1321：不一致时**不再丢弃整个计划**——整段音频窗（globalStart/End）依旧是
    // 选区的真实音频范围，丢掉它会让静态回退退回 currentSentence 单句锚，产出
    // 「全文卡片 + 只有第一句声音」。这里保留窗口、只标记 cueTextMatches=false，
    // 调度方据此禁用逐句高亮（静态精确选区卡），音频仍裁整段。
    final bool cueTextMatches = audiobookClipCueTextMatchesSelection(
      selectedText: classifyText,
      cueSpans: result.cueSpans,
    );

    // TODO-1127：把选区里抽取到的插图按归一化文档位置分配到各 cue 段之后。cue 的
    // normCharStart 从 sasayaki 编码的 textFragmentId 解出（解不出的 cue 传 null，不作
    // 归属锚点）；`span` 与 result.cueSpans 同序等长（classify 只包一层不可变拷贝），故
    // 下标对齐。选区无夹图时 _cachedSelectionImages 为空 → 分配结果全空列表，零差异。
    final List<int?> cueNormStarts = span
        .map((AudioCue c) {
          final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
            c.textFragmentId,
          );
          return (frag != null && frag.normCharStart >= 0)
              ? frag.normCharStart
              : null;
        })
        .toList(growable: false);
    final List<List<Uint8List>> imagesByCueIndex = assignClipImagesToCues(
      cueNormStarts: cueNormStarts,
      images: _cachedSelectionImages,
    );
    return (
      plan: _AudiobookClipDynamicPlan(
        audioFileIndex: result.audioFileIndex,
        globalStartMs: result.globalStartMs,
        globalEndMs: result.globalEndMs,
        cueSpans: result.cueSpans,
        cueTextMatches: cueTextMatches,
        imagesByCueIndex: imagesByCueIndex,
      ),
      range: planRange,
    );
  }

  /// TODO-945 M2-M5：把已验证的 {文本, 音频文件, 起止 ms} 走完整管线——裁音频片段
  /// （M2，复用 [extractAudioSegmentViaFfmpeg]）→ 文本离屏渲 PNG（M3，复用
  /// [renderAudiobookClipTextToPng]）→ 图+音频合成 H.264 .mp4（M4，复用
  /// [synthAudiobookClipVideoViaFfmpeg]）→ 分享/存盘（M5，桌面 FilePicker / 移动
  /// Share）。任一步失败各自 toast，绝不崩。临时文件落专属临时根，桌面导出后清理。
  Future<void> _runAudiobookClipPipeline({
    required String text,
    required File inputFile,
    required int audioFileIndex,
    required int startMs,
    required int endMs,
    _AudiobookClipDynamicPlan? dynamicPlan,
  }) async {
    _audiobookClipExporting = true;

    File? audioClip;
    File? imageFile;
    File? videoFile;
    Directory? framesDir;
    final bool isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    // TODO-2357：**全平台 H.264**，无编码器平台分支。移动端 ffmpeg_kit_next_flutter 与
    // 桌面统一 FFmpeg 同含 libx264（GPL 构建）；此前
    // 的移动 mpeg4 回退（BUG-1322）规格上限低于本导出的 1080×1920，会静默产出解不了
    // 的文件，与更早的 mjpeg/.mov（BUG-809）同型失败。两端统一 .mp4 容器（faststart）。
    // isDesktop 仍用于产物落盘位置与清理策略（桌面存盘 / 移动走系统分享），与编码无关。
    const String videoExt = 'mp4';
    // 防重入标志与 try/finally **同域**（BUG-2542）：置位曾在 try 之外，而本方法的
    // 调用点是 `unawaited(...)`。于是「置位」与「try」之间的 `_readerThemeColors` /
    // `_settings` / `Overlay.maybeOf(context)` 任一抛出，都会变成无人接管的异步
    // 错误——没有 catch、没有 toast、标志永久为真，此后每次点导出都撞在防重入门上
    // 「没反应」。这些读取本身仍必须在首个 await 之前（避免跨 await 用 context），
    // 所以是把它们挪进 try 顶部，而不是把置位推后。
    try {
      FushiToast.show(
        msg: t.audiobook_export_clip_in_progress,
        severity: ToastSeverity.info,
      );

      // 渲图前先抓阅读主题色 + 写排方向 + 字号（在 await 前读，避免跨 await 用 context）。
      final ReaderThemeColors themeColors = _readerThemeColors;
      final bool vertical =
          _settings?.writingMode.startsWith('vertical') ?? false;
      final double baseFontSize = _settings?.fontSize ?? 22;
      final double lineHeight = _settings?.lineHeight ?? 1.65;
      final OverlayState? overlay = Overlay.maybeOf(context);

      final Directory tmpDir = await AppPaths.sessionTempDirectory();
      final String stamp = DateTime.now().millisecondsSinceEpoch.toString();
      final String base = p.join(tmpDir.path, 'audiobook_clip_$stamp');

      // M2：裁完整音频片段（AAC/ADTS）。动态多句时裁**整段** [globalStart, globalEnd]
      // （单一真相源，含 head/放宽的 tail padding）；否则裁单句 range。
      // 输出 .aac（adts 容器）而非 .m4a：旧捆绑的精简 ffmpeg-min（--disable-everything）
      // 只编入 adts/gif/mjpeg/image2 muxer，没有 ipod/mov/m4a muxer，写 .m4a 会让
      // ffmpeg 自动选不存在的 mov muxer → exit -22（EINVAL）。统一 FFmpeg 已含这些 muxer；
      // adts 作为句子音频的既有容器（兼容 Linux 系统 ffmpeg / 外部 ffmpeg，历史原因）保留。
      final int clipStartMs = dynamicPlan?.globalStartMs ?? startMs;
      final int clipEndMs = dynamicPlan?.globalEndMs ?? endMs;
      // BUG-1320：上限放宽到 300s 后，固定 3 分钟合成超时可能小于片段本身时长。
      // 超时随片段时长缩放（3 分钟托底 + 1×时长余量），避免长片段被超时误杀。
      final Duration synthTimeout = Duration(
        milliseconds: 3 * 60 * 1000 + (clipEndMs - clipStartMs),
      );
      // 本机书 = 文件路径；流式书 = 服务器地址 + 此刻现取的鉴权头（占位文件不存在）。
      AudiobookTrackInput? audioInput;
      try {
        audioInput = await _audiobookController?.trackInputFor(audioFileIndex);
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.trackInput',
          e,
          stack,
        );
      }
      final String? clipPath = audioInput == null
          ? null
          : await extractAudioSegmentViaFfmpeg(
              inputPath: audioInput.input,
              httpHeaders: audioInput.headers,
              startMs: clipStartMs,
              endMs: clipEndMs,
              outputPath: '$base.aac',
            );
      if (clipPath == null) {
        // TODO-1005 / BUG-472：M2 裁音频返回 null 此前只弹 toast、零日志（底层早返回
        // 也曾静默）。在管线层补一条带完整上下文的 ErrorLogService，连同底层日志一起
        // 让用户/排障能看到「在哪一步、裁哪段、哪个文件」失败。
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.audioClipFailed',
          'extractAudioSegmentViaFfmpeg returned null '
              '(startMs=$clipStartMs, endMs=$clipEndMs, '
              'durationMs=${clipEndMs - clipStartMs}, input=${inputFile.path})',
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
      audioClip = File(clipPath);

      // M3：文本离屏渲 PNG（沿用阅读主题 / 写排方向 / 字号）。
      if (overlay == null) {
        // TODO-1005 / BUG-472：离屏渲染缺 Overlay 此前只 toast、零日志。
        ErrorLogService.instance.log(
          'ReaderFushi.exportClip.noOverlay',
          'no Overlay available for offscreen text render '
              '(text="$text")',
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
      final AudiobookClipTextLayout layout = computeClipTextLayout(
        textLength: text.runes.length,
        baseFontSize: baseFontSize,
        vertical: vertical,
        lineHeight: lineHeight,
        background: themeColors.bg,
        foreground: themeColors.fg,
        // TODO-1013：逐句高亮跟随色 = 有声书当前句跟读高亮（sasayaki），与阅读器正文
        // `::highlight(fushi-sasayaki)` 同一真相源（ReaderThemeColors.sasayaki），
        // 导出卡片把它当整句背景衬底，复刻「逐句高亮跟随」样式。
        highlight: themeColors.sentenceAudioHighlight,
      );

      videoFile = File('$base.$videoExt');

      // M3/M4：优先动态逐帧高亮跟随（多句序列帧 → image2 合成）；任一步失败回退单句静态。
      bool dynamicOk = false;
      if (dynamicPlan != null) {
        framesDir = Directory('${base}_frames');
        dynamicOk = await _synthDynamicClipVideo(
          plan: dynamicPlan,
          overlay: overlay,
          layout: layout,
          framesDir: framesDir,
          audioClip: audioClip,
          videoFile: videoFile,
          isDesktop: isDesktop,
          timeout: synthTimeout,
        );
        if (!dynamicOk) {
          // 回退：清掉可能半成的序列帧目录，走单句静态。
          await _deleteClipFramesDir(framesDir);
          framesDir = null;
          ErrorLogService.instance.log(
            'ReaderFushi.exportClip.dynamicFallback',
            'dynamic multi-cue clip synth failed, falling back to static '
                '(cues=${dynamicPlan.cueSpans.length})',
            StackTrace.current,
          );
        }
      }

      if (!dynamicOk) {
        // 单句静态回退：整段文本单图 + `-loop 1` 单图合成（原有稳定路径）。
        // TODO-1147 option A: vertical uses the true-vertical offscreen WebView
        // render; horizontal keeps the Flutter raster path. If the WebView path
        // returns null (platform without WebView / render failure), gracefully
        // fall back to Flutter raster (readable horizontal) rather than hard-fail.
        Uint8List? pngBytes;
        if (layout.vertical) {
          pngBytes = await renderAudiobookClipTextViaWebView(
            text: text,
            layout: layout,
          );
        }
        pngBytes ??= await renderAudiobookClipTextToPng(
          overlay: overlay,
          text: text,
          layout: layout,
        );
        if (pngBytes == null) {
          // TODO-1005 / BUG-472：文本图渲染失败此前只 toast、零日志。
          ErrorLogService.instance.log(
            'ReaderFushi.exportClip.textRenderFailed',
            'renderAudiobookClipTextToPng returned null (text="$text")',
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
        // BUG-543：旧移动端 ffmpeg-kit min 变体无 png decoder（有 mjpeg decoder），
        // 旧桌面 ffmpeg-min 同样（统一 FFmpeg 已含 png decoder）。Flutter 只能直出 png/rawRgba，
        // 故把渲出的 png 帧在 Dart 层重编码为 jpeg 再走 mjpeg 解码（既有输出契约，历史原因保留；
        // 此前移动端合成 exit 1 / "unspecified size"）。
        // TODO-1167：静态回退单帧编码同样卸到后台 isolate（UI 线程不被 2MP 解码/编码阻塞）。
        final Uint8List? jpgBytes = await encodeClipTextFrameAsJpgAsync(
          pngBytes,
        );
        if (jpgBytes == null) {
          ErrorLogService.instance.log(
            'ReaderFushi.exportClip.jpgEncodeFailed',
            'encodeClipTextFrameAsJpgAsync returned null '
                '(pngLen=${pngBytes.length}, text="$text")',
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
        imageFile = File('$base.jpg');
        await imageFile.writeAsBytes(jpgBytes);

        final AudiobookClipSynthResult synth =
            await synthAudiobookClipVideoViaFfmpeg(
              imagePath: imageFile.path,
              audioPath: audioClip.path,
              outputPath: videoFile.path,
              // BUG-2940：时长取裁音频用的同一对毫秒值，不靠 `-shortest`。
              durationMs: clipEndMs - clipStartMs,
              width: layout.width,
              height: layout.height,
              // TODO-2357：全平台 libx264，色度统一 yuv420p（编码器参数内定）。
              timeout: synthTimeout,
            );
        if (!synth.isSuccess || synth.outputPath == null) {
          debugPrint(
            '[ReaderFushi] export-clip synth failed: '
            '${synth.failure} ${synth.detail ?? ''}',
          );
          // TODO-1005 / BUG-472：synth 内部已记 ffmpeg 真因；这里补一条管线级摘要，
          // 让失败原因（inputMissing / ffmpegUnavailable / ffmpegFailed / outputMissing）
          // 与上下文一起出现在 in-app 日志页。
          ErrorLogService.instance.log(
            'ReaderFushi.exportClip.synthFailed',
            'video synth failed: ${synth.failure} ${synth.detail ?? ''}',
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
      }
      final String outPath = videoFile.path;

      // M5：分享/存盘（与漫画有声书共用 [deliverAudiobookClipVideo]）。桌面（含
      // Linux）走 FilePicker 存盘；移动走系统 Share，面板没呈现时给诚实文案。
      final AudiobookClipDeliveryOutcome delivered =
          await deliverAudiobookClipVideo(
            videoPath: outPath,
            fileName: 'audiobook_clip_$stamp.$videoExt',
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
      _audiobookClipExporting = false;
      // 清理临时中间文件。桌面端最终视频已 copy 到用户选定路径，可一并清理；移动端
      // 系统 Share 异步读取 outPath，保留视频文件供其读取，仅清理音频/图中间产物。
      await _deleteClipTempFile(audioClip);
      await _deleteClipTempFile(imageFile);
      // TODO-1115：动态路径的 N 帧 JPEG 序列帧目录一并清理（无论成功/回退/桌面/移动）。
      await _deleteClipFramesDir(framesDir);
      if (isDesktop) await _deleteClipTempFile(videoFile);
    }
  }

  /// TODO-1115 动态逐帧高亮：按 [plan] 的 cue 列表批量渲「整段文本 + 逐句高亮」序列帧
  /// 到 [framesDir]，再用 image2 序列帧 + 完整音频合成 [videoFile]。全程成功返回 true；
  /// 任一步失败返回 false（调用方回退单句静态）。
  ///
  /// 每句只渲一次 PNG（去重），后台 isolate 编码为 JPEG 母帧落盘（encodeClipTextFrameAsJpgAsync，
  /// BUG-543 + TODO-1167），再按帧计划里各 [ClipFrameSpec.frameCount] 从母帧复制成连续帧
  /// 编号，喂给 image2 demuxer（`frame_%04d.jpg`），从而复刻「逐句高亮跟随」时间轴。
  Future<bool> _synthDynamicClipVideo({
    required _AudiobookClipDynamicPlan plan,
    required OverlayState overlay,
    required AudiobookClipTextLayout layout,
    required Directory framesDir,
    required File audioClip,
    required File videoFile,
    required bool isDesktop,
    required Duration timeout,
  }) async {
    // BUG-713（用户回访「导出片段高亮进度慢了」根因·帧量化残差）：逐句高亮切换被帧
    // 率量化到 Δ=1000/fps 的网格上。clipFramePlan 用帧中心（round）采样后，句起点 S 的
    // 高亮在视频时刻 round(S/Δ)·Δ 出现，与锁定音频对称误差 ≤Δ/2——12fps 下 Δ≈83ms、
    // 约一半 cue 的高亮晚最多 42ms（>人眼音画同步阈值 ≈45ms 的边缘，主观「滞后」）。
    // TODO-1147(floor→早)/TODO-1256(round→对称) 三次改采样都只在 ±Δ 里挪，没动 Δ 本身。
    // 真正的杠杆是 Δ=1000/fps：母帧按去重的 highlightCueIndex 逐句只渲一次（渲染开销
    // = O(不同句数)，与 fps 无关，见下方 distinctIndices），提 fps 只多廉价的 JPEG 母帧
    // 复制 + ffmpeg 帧，不增内存（TODO-1167 流式，任一时刻只驻一帧）。24fps →
    // Δ≈41.7ms → 最大滞后 ≤20.8ms，两个方向都降到不可感知，从根上消除来回震荡。
    // BUG-1320：上限放宽到 300s 后按总帧数预算收敛 fps（clipExportFps，≤120s 恒 24）。
    final int fps = clipExportFps(
      durationMs: plan.globalEndMs - plan.globalStartMs,
    );
    // 帧计划：每帧此刻高亮哪一句（相邻同句合并计数）。
    final List<AudioCue> planCues = plan.cueSpans
        .map(
          (AudiobookClipCueSpan s) => AudioCue()
            ..bookKey = ''
            ..chapterHref = ''
            ..sentenceIndex = 0
            ..textFragmentId = ''
            ..text = s.text
            ..startMs = s.startMs
            ..endMs = s.endMs
            ..audioFileIndex = plan.audioFileIndex,
        )
        .toList(growable: false);
    final List<ClipFrameSpec> frames = clipFramePlan(
      cues: planCues,
      globalStartMs: plan.globalStartMs,
      globalEndMs: plan.globalEndMs,
      fps: fps,
    );
    if (frames.isEmpty) return false;

    // 去重要渲的高亮下标（每句只渲一次），再批量离屏渲 PNG。TODO-1127：把该句后夹带的
    // 插图（plan.imagesByCueIndex[i]）一并挂进 segment，渲染层会渲在该句文本之下。
    final List<AudiobookClipTextSegment> segments = <AudiobookClipTextSegment>[
      for (int i = 0; i < plan.cueSpans.length; i++)
        AudiobookClipTextSegment(
          text: plan.cueSpans[i].text,
          images: i < plan.imagesByCueIndex.length
              ? plan.imagesByCueIndex[i]
              : const <Uint8List>[],
        ),
    ];
    final List<int> distinctIndices = <int>[];
    for (final ClipFrameSpec spec in frames) {
      if (!distinctIndices.contains(spec.highlightCueIndex)) {
        distinctIndices.add(spec.highlightCueIndex);
      }
    }
    // TODO-1167 流式渲染（安卓 ANR/OOM 根因修复）：原实现先把**全部** N 帧 1080×1920
    // PNG 攒进 pngs 列表（竖排每帧还叠 8.3MB native 位图）→ native OOM，再在 UI isolate
    // 同步无 await 逐帧 encodeClipTextFrameAsJpg（2MP 解码+编码）→ 冻死主线程 ANR。
    // 改为逐帧回调：渲一帧 → 后台 isolate 编码 JPEG → 立刻落盘为「母帧」→ 释放该帧
    // PNG/JPEG，内存里任一时刻只驻留一帧。母帧按去重的 highlightCueIndex 命名（image2
    // 只认 frame_%04d.jpg，master_* 不会被序列 demuxer 命中），帧计划展开时再从母帧复制
    // 成连续编号 frame_%04d.jpg，复刻「逐句高亮跟随」时间轴。横排/竖排同一回调路径同治。
    //
    // BUG-543：两端 ffmpeg 都无 png decoder 但有 mjpeg decoder，故母帧统一为 JPEG
    // （encodeClipTextFrameAsJpgAsync），下游 image2 序列帧契约不变。
    await framesDir.create(recursive: true);
    final Map<int, String> masterJpgPathByIndex = <int, String>{};
    bool frameFailed = false;
    Future<bool> onFrame(int highlightIndex, Uint8List? png) async {
      if (png == null) {
        frameFailed = true;
        return false; // 任一句渲染失败 → 停止渲染，回退单句静态。
      }
      final Uint8List? jpg = await encodeClipTextFrameAsJpgAsync(png);
      if (jpg == null) {
        frameFailed = true;
        return false; // 帧重编码失败 → 回退单句静态。
      }
      final String masterPath = p.join(
        framesDir.path,
        'master_$highlightIndex.jpg',
      );
      await File(masterPath).writeAsBytes(jpg);
      masterJpgPathByIndex[highlightIndex] = masterPath;
      return true;
    }

    // TODO-1147 option A: vertical renders true-vertical frames via offscreen
    // WebView; horizontal keeps the Flutter raster frames (never break). Any null
    // frame triggers the static fallback via onFrame returning false.
    if (layout.vertical) {
      await renderAudiobookClipFramesViaWebView(
        segments: segments,
        layout: layout,
        highlightIndices: distinctIndices,
        onFrame: onFrame,
      );
    } else {
      await renderAudiobookClipFrames(
        overlay: overlay,
        segments: segments,
        layout: layout,
        highlightIndices: distinctIndices,
        onFrame: onFrame,
      );
    }
    if (frameFailed) return false;

    // 落盘序列帧：按帧计划从母帧复制成连续编号 frame_0000.jpg, frame_0001.jpg ...
    int frameNo = 0;
    for (final ClipFrameSpec spec in frames) {
      final String? masterPath = masterJpgPathByIndex[spec.highlightCueIndex];
      if (masterPath == null) return false;
      final File master = File(masterPath);
      for (int i = 0; i < spec.frameCount; i++) {
        final String name = 'frame_${frameNo.toString().padLeft(4, '0')}.jpg';
        await master.copy(p.join(framesDir.path, name));
        frameNo += 1;
      }
    }
    if (frameNo == 0) return false;

    // image2 序列帧 + 完整音频 → H.264 .mp4。
    final AudiobookClipSynthResult synth =
        await synthAudiobookClipFrameSeqVideoViaFfmpeg(
          framesDir: framesDir.path,
          audioPath: audioClip.path,
          outputPath: videoFile.path,
          // BUG-2940：帧计划与音频裁剪是同一对毫秒值（见 _runAudiobookClipPipeline）。
          durationMs: plan.globalEndMs - plan.globalStartMs,
          width: layout.width,
          height: layout.height,
          fps: fps,
          // TODO-2357：全平台 libx264，帧间压缩把逐句高亮的重复帧
          // 压到近零；色度统一 yuv420p（编码器内定）。
          timeout: timeout,
        );
    if (!synth.isSuccess || synth.outputPath == null) {
      debugPrint(
        '[ReaderFushi] export-clip dynamic synth failed: '
        '${synth.failure} ${synth.detail ?? ''}',
      );
      ErrorLogService.instance.log(
        'ReaderFushi.exportClip.dynamicSynthFailed',
        'dynamic seq video synth failed: ${synth.failure} '
            '${synth.detail ?? ''} (frames=$frameNo)',
        StackTrace.current,
      );
      return false;
    }
    return true;
  }

  Future<void> _deleteClipTempFile(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<void> _deleteClipFramesDir(Directory? dir) async {
    if (dir == null) return;
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// 有声书是否已激活（有控制器且本章有 cue）。Space 播放/暂停覆写的统一闸门，
  /// 正文焦点路径与底栏焦点路径（BUG-204）共用同一判据。
  bool get _hasActiveAudiobook =>
      _audiobookController != null && _audiobookController!.chapterCueCount > 0;

  Future<void> _openAudioImportDialog() async {
    // 兜底早退：四个入口（底栏耳机键 / 快速设置面板 / 桌面顶栏 / 快捷键 B）在
    // 「听书」关闭时都已不渲染，这里只挡住将来新接的调用方，不是用户可达路径，
    // 故无需提示。
    if (!_moduleVisibility.isEnabled(ModuleId.listening)) return;
    if (_srtBookUid != null) {
      await _openSrtBookReimport();
      return;
    }
    final AudiobookRepository repo = AudiobookRepository(appModel.database);

    // BUG-2208：导入对话框压着正文期间停表。
    await _withStudyClockPaused(
      () => showAppDialog<void>(
        context: context,
        builder: (ctx) => AudiobookImportDialog(
          prefs: appModel.prefsRepo,
          bookKey: widget.bookKey,
          repo: repo,
          extractDir: _extractDir,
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
  Future<void> _openSrtBookReimport() async {
    final SrtBookRepository repo = SrtBookRepository(appModel.database);
    final SrtBook? book = await repo.findByUid(_srtBookUid!);
    if (book == null || !mounted) return;

    final SrtBookReimportOutcome? outcome = await _withStudyClockPaused(
      () => showAppDialog<SrtBookReimportOutcome>(
        context: context,
        builder: (_) => SrtBookReimportDialog(
          book: book,
          db: appModel.database,
          repo: repo,
        ),
      ),
    );

    if (outcome == null || !mounted) return;

    // 正文被重建 = 本页持有的解析树（_book / 章节 / WebView 里那份 HTML）整体作废。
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

  // ── 文字领读（media/audiobook/text_leads_page_stop.dart）────────────────────

  /// 把 reader 侧条件（偏好选了「文字领读」+ 当前渲染的是 VN 模式）同步给控制器，
  /// 并挂上「刚生效 → 补报当前屏」回调。控制器绑定、设置热更新、布局重载后各调
  /// 一次；跟随开关 / 歌词覆盖层由控制器自己算。
  void _syncAudiobookTextLeads() {
    final AudiobookPlayerController? ctrl = _audiobookController;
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
    final AudiobookPlayerController? ctrl = _audiobookController;
    if (ctrl == null || !ctrl.textLeads) return;
    // 进章 / 恢复位置期间 VN 可能先渲一屏过渡屏再落到目标屏：只认落定后的那一屏
    // （_onRestoreComplete 会强制补报），否则音频会先跳到过渡屏再跳回来。
    if (_restoreInFlight) return;
    final TextLeadsPageBounds? bounds = textLeadsBoundsFromPayload(
      event.payload,
      _cachedAllCues ?? const <AudioCue>[],
    );
    unawaited(ctrl.onReaderPageBounds(bounds, adoptOnly: event.adoptOnly));
  }
}

/// TODO-1115：有声书片段视频「多句连读 + 逐句高亮跟随」动态导出计划（纯数据）。
///
/// [globalStartMs]/[globalEndMs] 是整段完整音频窗口（首句 head-padded start .. 末句
/// tail-padded end，含 A/V 偏移），音频裁剪与帧计划共用。[cueSpans] 是有序（升序）
/// 单文件多句，供逐句高亮渲帧。单句选区时 [cueSpans] 只有一元素，动态路径仍可跑（等价
/// 单句动态），失败时管线回退单句静态。
class _AudiobookClipDynamicPlan {
  const _AudiobookClipDynamicPlan({
    required this.audioFileIndex,
    required this.globalStartMs,
    required this.globalEndMs,
    required this.cueSpans,
    this.cueTextMatches = true,
    this.imagesByCueIndex = const <List<Uint8List>>[],
  });

  final int audioFileIndex;
  final int globalStartMs;
  final int globalEndMs;
  final List<AudiobookClipCueSpan> cueSpans;

  /// BUG-1321：对齐 cue 拼接文本是否与用户真实选区（空白归一化后）完全一致。
  /// false = 字幕措辞与 EPUB 文本有出入——只允许静态精确选区卡（禁逐句高亮渲字幕文本，
  /// BUG-968 契约不变），但**整段音频窗仍然有效**：此前直接丢弃整个计划，导致长选区
  /// 退化成「全文卡片 + 只有第一句声音」。
  final bool cueTextMatches;

  /// TODO-1127：与 [cueSpans] 同下标对齐的「每句后夹带插图」列表（选区里夹在该句之后的
  /// EPUB 插图字节，已降采样）。绝大多数句子为空列表；空则等价旧行为（只渲文本）。
  final List<List<Uint8List>> imagesByCueIndex;
}
