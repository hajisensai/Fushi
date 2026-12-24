// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch13).
part of '../video_fushi_page.dart';

/// Subtitle lookup + sentence-favourite domain methods extracted via part-of
/// (TODO-590 batch13); shared private scope. Behaviour-preserving: the method
/// bodies are moved character-for-character except the six `setState(...)`
/// rebuilds (inside [_refreshVideoSentenceFavorite],
/// [_toggleFavoriteSentenceForVideo], [_toggleFavoriteCueForVideo] and
/// [_refreshFavoritedCueCache]) which are routed through the main shell's
/// `_rebuild(...)` forwarder (the established part paradigm — an extension
/// cannot call the @protected `State.setState` directly). No host-class static
/// needed re-qualification: every collaborator ([videoFavoriteCacheKey],
/// [resolveMiningCueForPosition], [statTodayKey], [kFavoriteSentenceSourceVideo],
/// [pushNestedPopup], etc.) is a top-level / mixin symbol in the same library.
///
/// Covers the subtitle-character lookup entry ([_lookupAt]) plus the sentence /
/// cue favourite surface ([_refreshVideoSentenceFavorite],
/// [_toggleFavoriteSentenceForVideo], [_copyCueText], [_isCueFavorited],
/// [_toggleFavoriteCueForVideo], [_refreshFavoritedCueCache],
/// [_videoFavoriteCacheKey], [_matchingVideoFavorites]). The popup-stack
/// infrastructure and the @override mining hooks stay in the main shell.
extension _VideoLookupFavorite on _VideoFushiPageState {
  /// 本页写收藏时记下的远端来源身份（[FavoriteSentence.originSourceId]，BUG-5402）：
  /// 远端页（媒体服务器浏览页直接串流 / 互联对端 / 在线源……）= 播放客户端的
  /// `remoteLibrarySourceId`，此时 bookKey 只是该来源内的条目 id；本机库条目 = null。
  String? get _favoriteOriginSourceId => _backend.favoriteOriginSourceId;

  /// 本页收藏 [bookKey] 那一集时记下的重开规格（[FavoriteSentence.originLocator]，
  /// v180）：只有来源身份 + 条目 id 找不回条目的来源（在线视频源，
  /// [RemoteVideoReopenSpec]）才有，其余 null。
  String? _favoriteOriginLocatorFor(String bookKey) =>
      _backend.favoriteOriginLocatorFor(bookKey);

  /// 点字幕第 [graphemeIndex] 个字符：暂停 → 从该位置起取词 → 推入与阅读器/词典页
  /// 同款的 [DictionaryPopupLayer] 浮层（定位到被点字符的屏幕 [charRect] 附近）。
  ///
  /// [charRect] 来自字符 box 的 `localToGlobal`，是 [FushiAppUiScale] 缩放后的**真实
  /// 屏幕坐标**。浮层子树经 [_buildPopupOverlay] 的 [FushiAppUiScaleNeutralizer] 中和回
  /// 真实视口空间（净变换=1），其坐标系即真实屏幕空间，故这里**直接**用 [charRect] 定位、
  /// 不再换算到缩放画布——界面任意缩放下定位都不偏（BUG-051）。
  ///
  /// 查词/递归查词/单词发音/auto-read/制卡全部走 [DictionaryPageMixin]，与书内一致。
  ///
  /// [origin]：[sentence] 是字幕还是聊天。聊天查词的 [overrideCue] 只是音画锚点，制卡 /
  /// 复制用聊天文本（BUG-6490）。
  ///
  /// [maxGraphemes]：手柄查词模式的选区右端上限（null = 不截，交给词典最长匹配）。
  /// 只把查询串截到前 [maxGraphemes] 个字素（[capSubtitleLookupTerm]），其余不变。
  ///
  /// 返回命中高亮长度（字素数，= 字幕高亮的 `graphemeCount`）；查不到、没查（门控 /
  /// 空词）时返回 0。查词交给了副屏查词页（副屏不回报命中长度）时，[measureMatch]
  /// 为 true（手柄查词模式）就在本机按同一查询量出命中长度
  /// （[measureLookupMatchGraphemes]，走查词缓存、不弹窗不记历史），否则 0。
  Future<int> _lookupAt(
    String sentence,
    int graphemeIndex,
    Rect charRect, {
    AudioCue? overrideCue,
    VideoLookupTextOrigin origin = VideoLookupTextOrigin.subtitle,
    int? maxGraphemes,
    bool measureMatch = false,
  }) async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return 0;
    // BUG-3685：本页（或全屏路由）被别的页面盖住时不起新查词——浮层此刻停靠在屏外，
    // 起了也看不见，却会暂停视频、改高亮。
    if (lookupOwnerRouteCovered) return 0;
    final ({int start, String term}) span = subtitleLookupSpan(
      sentence,
      graphemeIndex,
    );
    final String term = capSubtitleLookupTerm(span.term, maxGraphemes);
    // 先判空再暂停：空词不弹浮层，不能暂停后无浮层可关→恢复路径永不触发（卡暂停）。
    if (term.isEmpty) return 0;
    // Second screen (companion up): the lookup shows on the companion's Lookup
    // tab instead of the in-page popup. The pause still happens, through the
    // same [_pauseForLookup] (the companion registry runs it when it takes the
    // lookup; the companion's close resumes via [_companionLookupClosed]).
    // The rest of the popup path does not run: no anchor sentence / cue /
    // draft (they feed the popup's mining and favourite star; the companion
    // mines from its own lookup), no highlight (it needs the popup's match
    // length). The synchronous isActive check keeps the single-screen path
    // free of an extra await. With a right-end cap the companion gets the
    // capped query itself (charIndex -1 = text is the query), the sentence
    // stays whole for mining.
    if (_companionHook.isActive &&
        await routeCompanionLookup(
          text: maxGraphemes == null ? sentence : term,
          charIndex: maxGraphemes == null
              ? videoCompanionCharIndex(sentence, graphemeIndex)
              : -1,
          sentence: sentence,
        )) {
      if (!measureMatch || !mounted) return 0;
      return measureLookupMatchGraphemes(
        ref.read(dictionaryLookupProvider),
        term,
      );
    }
    if (!mounted) return 0;
    // 「高级制卡」的「查词时画面」就是这一刻。
    _lastLookupPositionMs = controller.positionMs;
    _pauseForLookup(PlaybackHoldReason.lookup);
    _lastLookupSentence = sentence;
    _lastLookupOrigin = origin;
    // TODO-393 / BUG-缓存串味：每次新查词都从「只制当前句」起步，丢弃上一个词的
    // 「上 N 句 / 下 N 句」上下文选择。热槽 WebView 复用使弹窗 DOM 不重载，草稿若不
    // 在此清空，上一个词攒的上下文会带到下一个词的卡（用户报「弹窗会缓存」）。
    _miningDraft.clear();
    // 制卡要裁「用户正在学的那句」的真实声轨音频。锚定 cue 的来源按查词入口分（BUG-966）：
    // 字幕跳转列表点词查词传 [overrideCue]=被点条目（可能远离播放头，点列表只暂停不 seek），
    // 必须优先用它，否则制卡音频锚到播放位置那句、截出别的句子的声音。主画面字幕 overlay
    // 查词不传，回落 currentCue——它在字幕 gap / 末句后被清成 null（BUG-074 字幕条该消失），
    // 而查词往往就发生在字幕刚消失那一瞬，故 null 时按播放位置独立解析（TODO-104b / BUG-188，
    // 只读 controller，不复用被 gap 清空的 UI 状态）。
    // BUG-1592：底部字幕 overlay 现在也透传 [overrideCue]（被点字符所属的那条 cue，主/副
    // 同一口径），故这里的兜底只服务「没有命中项」的入口；按位置解析同样走有效流
    // （主字幕流为空即副字幕流），否则只开副字幕时锚点恒 null → 制卡区间 `0..0`。
    _lastLookupCue = resolveVideoLookupAnchorCue(
      overrideCue: overrideCue,
      currentCue: controller.currentCue,
      cues: controller.miningCues,
      // BUG-3313：取句时钟跟有效流走（文本流 = 字幕时钟；图形时间表 = 真实位置）。
      positionMs: controller.miningPositionMs?.sinkMs ?? 0,
      // TODO-2837：按位置兜底与有效流的 cue 命中同一根轴（主流空落副流时用副轨
      // 生效轴，副轨独立调轴后才不会锚错句）。
      delayMs: controller.miningDelayMs,
    );
    // 反馈 rLCxUJ-2i4：被点的行和别的行同时显示、属于同一句（ASS 把一句拆成几条
    // Dialogue）时，制卡 / 收藏 / 「+句」用整句。高亮仍按被点的行（[sentence]）。
    final AudioCue? anchorCue = _lastLookupCue;
    if (anchorCue != null && origin == VideoLookupTextOrigin.subtitle) {
      _lastLookupSentence = videoLookupMiningSentence(
        cues: controller.cueStreamOwning(anchorCue),
        anchor: anchorCue,
        tappedSentence: sentence,
      );
    }
    final int matchedRunes = await pushNestedPopup(
      query: term,
      selectionRect: charRect,
      controller: _popup,
      replaceStack: true,
      reuseWarmSlot: true,
      autoRead: true,
    );
    if (!mounted) return 0;
    // BUG-2091：按引擎回报的匹配长度在字幕上高亮被查词（阅读器正文查词同语义）。
    // 锚在被点字符所属的 cue（overlay / 字幕列表都经 overrideCue 带出；缺省回落按位置
    // 解析的锚点 cue）；查无结果（0）即不高亮，与阅读器「无词条不高亮」一致。
    final AudioCue? highlightCue = overrideCue ?? _lastLookupCue;
    final int graphemeCount = lookupHighlightGraphemeCount(term, matchedRunes);
    final SubtitleLookupHighlight? nextHighlight =
        graphemeCount > 0 && highlightCue != null && span.start >= 0
        ? SubtitleLookupHighlight(
            sentence: sentence,
            cueStartMs: highlightCue.startMs,
            graphemeStart: span.start,
            graphemeCount: graphemeCount,
          )
        : null;
    if (nextHighlight != _subtitleLookupHighlight) {
      _rebuild(() => _subtitleLookupHighlight = nextHighlight);
    }
    // 刷新查词浮层顶部收藏星标：读收藏镜像同步判定（video-25）。
    _refreshVideoSentenceFavorite();
    return graphemeCount;
  }

  /// 查词按住播放（页内浮层、副屏查词页同一入口，各是一个 [PlaybackHoldReason]）：
  /// 「查词时暂停」开着且视频正在播才暂停并欠一次续播，全部放手后据此恢复（BUG-072）；
  /// 开关关着只登记持有、照常播放（BUG-5934，开关与阅读器 / 漫画朗读共用）。
  /// 查词前本就暂停 / 递归查词（已暂停）时不暂停也不欠，重复调用无副作用
  /// （副屏接手查词时调一次，副屏回报「查词已打开」再调一次）。
  /// 性能（弹窗弹出慢）：暂停是副作用，不该卡住弹窗推送。media_kit/libmpv 的
  /// pause() 在桌面有 IPC 往返延迟，所以 [PlaybackHoldTarget.pause] 不等它。
  void _pauseForLookup(PlaybackHoldReason reason) {
    if (_controller == null) return;
    _playbackHolds.acquire(
      reason,
      pause: ReaderFushiSource.instance.pauseOnLookup,
    );
  }

  /// 副屏查词页上为本页打开的查词关闭了（[resume]：用户关的）或随副屏一起消失
  /// （[resume] 为 false：屏幕被拔 / 顶屏 stop 让副屏退出）。页内浮层还开着或选词
  /// 光标仍激活时由它们继续按着；否则用户关闭则续播，副屏消失只销账、保持暂停
  /// （不在无人操作时自己播起来）。
  void _companionLookupClosed({required bool resume}) {
    if (!mounted) return;
    _playbackHolds.release(PlaybackHoldReason.companionLookup, resume: resume);
  }

  /// 当前查词字幕句是否已收藏：读收藏镜像 [_favoritedVideoSentences]（video-25）。
  ///
  /// 视频句子把 cue.startMs 兼容写入 [FavoriteSentence.normCharOffset]，用
  /// `bookUid + startMs` 指回时间轴；没有 cue 的旧条目继续以 `text + bookUid` 兼容匹配。
  /// 原先每查一个词都 `getAll()` 读出并解析全部收藏句（代价随收藏总量增长），且浮层
  /// 星标读库、字幕条星标读镜像，两份状态。现在同一份镜像；镜像填完由
  /// [_refreshFavoritedCueCache] 补刷当前句。
  void _refreshVideoSentenceFavorite() {
    final bool favorited = _isLookupSentenceFavorited();
    if (mounted && favorited != _currentVideoSentenceIsFavorited) {
      _rebuild(() => _currentVideoSentenceIsFavorited = favorited);
    }
  }

  bool _isLookupSentenceFavorited() => videoSentenceFavoritedInMirror(
    _favoritedVideoSentences,
    sentence: _lastLookupSentence,
    cueStartMs: _lastLookupCue?.startMs,
    episodeIndex: _favoriteSectionIndex,
    isPlaylist: _favoriteIsPlaylist,
  );

  /// 收藏这句那一刻冻结的主 / 副字幕原文（v187，拍板台
  /// `design-favorite-mining-subtitle-tracks`）：[cue] 未 pad 的区间按所属流的调轴换到播放器轴
  /// 取，与本页即时制卡、网页档入队同一实现（[VideoPlayerController.subtitleTrackTextsForCueRange]）。
  /// 本页的收藏句（查词星标 / 字幕列表）与收藏词上下文都经它，批量制卡据此带双字幕。
  /// 没有锚点 cue（无查词命中的收藏）时为 null。
  SubtitleTrackTexts? _favoriteSubtitleTracksFor(AudioCue? cue) => cue == null
      ? null
      : _controller?.subtitleTrackTextsForCueRange(
          anchor: cue,
          startMs: cue.startMs,
          endMs: cue.endMs,
        );

  /// 遥控（手机）收藏的那一行 [cue] 的主 / 副字幕原文：遥控行只带自己的字幕时基区间与所属流
  /// 调轴（[VideoRemoteCue.delayMs]），换到播放器轴后与 [_favoriteSubtitleTracksFor] 同一取法。
  SubtitleTrackTexts? _remoteFavoriteSubtitleTracksFor(VideoRemoteCue cue) =>
      _controller?.subtitleTrackTextsInWindow(
        windowStartMs: miningClipTimeMs(cue.startMs, cue.delayMs),
        windowEndMs: miningClipTimeMs(cue.endMs, cue.delayMs),
      );

  /// 收藏/取消收藏当前查词所在的字幕句（视频端，TODO-047 ④）。来源标
  /// [kFavoriteSentenceSourceVideo]、记 [dateKey]=今日键，使其计入视频统计的「收藏语句」
  /// 卡片，并能在收藏夹页按视频来源展示。不恢复 BUG-123 删除的单词 ☆ 按钮——这是
  /// 句子收藏星标，与书内 [ReaderFushiPage] 的 buildPopupAudioControls 星标同语义。
  Future<void> _toggleFavoriteSentenceForVideo() async {
    final String sentence = _lastLookupSentence;
    if (sentence.isEmpty) {
      _showOsd(t.no_sentence_selected, severity: ToastSeverity.error);
      return;
    }
    final AudioCue? cue = _lastLookupCue;
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(
      appModel.database,
    );
    if (_currentVideoSentenceIsFavorited) {
      for (final FavoriteSentence fav in await _matchingVideoFavorites(
        sentence,
        cue,
      )) {
        await repo.removeById(fav.id);
      }
      _favoriteMirrorRevision++;
      if (mounted) {
        _rebuild(() {
          _currentVideoSentenceIsFavorited = false;
          if (cue != null) {
            _favoritedVideoSentences.remove(
              _videoFavoriteCacheKey(
                sentence.trim(),
                cue.startMs,
                _favoriteSectionIndex,
              ),
            );
          }
          _favoritedVideoSentences.remove(
            _videoFavoriteCacheKey(sentence.trim(), null, null),
          );
        });
      }
      // 加入收藏＝success（绿），移出＝info（蓝）：都执行成功了，但只有「加进去了」
      // 值得一枚对勾；取消收藏染绿会让人以为又收藏了一次。
      _showOsd(
        t.favorite_removed,
        icon: Icons.favorite_border,
        severity: ToastSeverity.info,
      );
      return;
    }
    // 顶栏 ★ 收藏时记下当时查的那个词（顶层结果首个词头），收藏夹在句子旁显示、
    // 批量制卡以它为词条。
    final ({String expression, String reading})? headword = leadingHeadwordOf(
      _popup.entries.isEmpty ? null : _popup.entries.first.result,
    );
    // 星标读的是页内镜像（video-25），页外来源（收藏夹页、同步合并）收藏过这句时镜像可能
    // 还没重填、星标是空心。收藏前按库内同口径匹配确认一次，已在库里就不再写第二条
    // （repo.add 只按 id 去重，不拦内容重复）。
    final bool alreadyInDb = (await _matchingVideoFavorites(
      sentence,
      cue,
    )).isNotEmpty;
    if (!alreadyInDb) {
      // 锚点落在句子所属那一行的时间轴上（原盘「全部播放」= 那一集，BUG-5356）。
      final ({String bookUid, int ms})? anchor = cue == null
          ? null
          : _libraryAnchorAt(cue.startMs);
      final SubtitleTrackTexts? tracks = _favoriteSubtitleTracksFor(cue);
      await repo.add(
        FavoriteSentence(
          // 视频标题尚未加载（_title==null）时回退到 bookUid，保证 bookTitle 永远非空
          // ——收藏夹页 / 统计页都按 bookTitle 展示来源行，空标题会显示成空白条目。
          text: sentence,
          bookTitle: _title ?? _activeBookUid,
          createdAt: DateTime.now(),
          bookKey: anchor?.bookUid ?? _activeBookUid,
          sectionIndex: _favoriteSectionIndex,
          normCharOffset: anchor?.ms,
          normCharLength: cue == null
              ? null
              : (cue.endMs - cue.startMs).clamp(0, 1 << 31).toInt(),
          source: kFavoriteSentenceSourceVideo,
          dateKey: await appModel.database.resolveActiveStatDateKey(
            DateTime.now(),
          ),
          expression: headword?.expression,
          reading: headword?.reading,
          originSourceId: _favoriteOriginSourceId,
          originLocator: _favoriteOriginLocatorFor(
            anchor?.bookUid ?? _activeBookUid,
          ),
          primarySubtitle: tracks?.primary,
          secondarySubtitle: tracks?.secondary,
        ),
      );
    }
    _favoriteMirrorRevision++;
    if (mounted) {
      _rebuild(() {
        _currentVideoSentenceIsFavorited = true;
        // 镜像键一律用 trim 过的文本（与 [_refreshFavoritedCueCache] / [_isCueFavorited]
        // 同口径），否则带首尾空白的查词句收藏后，字幕条星标要等下一次全量重填才亮。
        _favoritedVideoSentences.add(
          _videoFavoriteCacheKey(
            sentence.trim(),
            cue?.startMs,
            _favoriteSectionIndex,
          ),
        );
      });
    }
    _showOsd(
      t.favorite_added,
      icon: Icons.favorite,
      severity: ToastSeverity.success,
    );
  }

  /// 查词浮层顶栏「重播本句」：跳回当前查词那句的句首、起播，播到句尾自动暂停。
  ///
  /// 句尾停在 [VideoPlayerController.replayCue] 里由播放器的句尾判定负责（与「字幕
  /// 结束暂停」偏好共用一套时序），这里只负责选对句子和反馈。
  ///
  /// 不动 [_playbackHolds] 的欠账：它记录的是「查词**之前**是否在播」，是关浮层恢复播放
  /// （BUG-072）的依据；重播是浮层内的临时试听，改写它会让关浮层后的恢复行为跟着
  /// 用户听没听过一句而漂移。
  Future<void> _replayLookupCue() async {
    final AudioCue? cue = _lastLookupCue;
    final VideoPlayerController? controller = _controller;
    if (cue == null || controller == null) {
      _showOsd(t.no_sentence_selected);
      return;
    }
    await _replayCueOnce(controller, cue);
  }

  /// 用户点的「重播这一句」（查词浮层 / 字幕工作台）：句首起播、句尾自动暂停。
  Future<void> _replayCueOnce(VideoPlayerController controller, AudioCue cue) =>
      controller.replayCue(cue);

  /// 查词浮层顶栏「跳到此句」：把播放位置移到当前查词那句的句首，**不改播放状态**
  /// （查词时通常已暂停，跳完仍停在句首）。与字幕跳转列表行的 ▶ / 点行同一入口
  /// （[VideoPlayerController.skipToCue]），前导余量与 cue-snap 行为完全一致。
  Future<void> _jumpToLookupCue() async {
    final AudioCue? cue = _lastLookupCue;
    final VideoPlayerController? controller = _controller;
    if (cue == null || controller == null) {
      _showOsd(t.no_sentence_selected);
      return;
    }
    _recordVideoCueJumpDeparture(cue, source: JumpSource.lookup);
    await controller.skipToCue(cue);
  }

  /// 查词浮层顶栏「复制」：复制当前查词那句的字幕文本。
  ///
  /// 优先复制锚定 cue 的文本（与收藏 / 制卡取的是同一句）；没有 cue 时（无字幕轨、
  /// 或字幕 gap 中查词）回落到 [_lastLookupSentence]，不至于让按钮变成哑的。
  /// 返回是否真的写了剪贴板，供顶栏按钮决定要不要切成 ✓（[CopyFeedback]）。
  bool _copyLookupSentence() {
    final AudioCue? cue = _lastLookupCue;
    final VideoPlayerController? controller = _controller;
    // 反馈 rLCxUJ-2i4：ASS 把一句拆成几条同时显示的行时，复制整句
    // （[simultaneousCueText]，与制卡取句同一判据）。
    // 聊天查词时锚点字幕只是音画时间窗，要复制的是那条聊天（BUG-6490）。
    final String text =
        (_lastLookupOrigin == VideoLookupTextOrigin.subtitle &&
            cue != null &&
            cue.text.trim().isNotEmpty)
        ? simultaneousCueText(
            controller?.cueStreamOwning(cue) ?? <AudioCue>[cue],
            cue,
          )
        : _lastLookupSentence.trim();
    if (text.isEmpty) {
      _showOsd(t.no_sentence_selected);
      return false;
    }
    Clipboard.setData(ClipboardData(text: text));
    _showOsd(
      t.copied_to_clipboard,
      icon: Icons.copy,
      severity: ToastSeverity.success,
    );
    return true;
  }

  /// 从字幕跳转列表面板行内复制某句文本到剪贴板（TODO-152 子A）。不暂停 / 不查词。
  /// 返回是否真的写了剪贴板（[VideoSubtitleJumpPanel.onCopyCue] 的契约）：空句不算
  /// 成功，面板据此决定要不要把行内按钮切成 ✓。判据只此一处，面板不重算。
  bool _copyCueText(AudioCue cue) {
    // 反馈 rLCxUJ-2i4：与这行同时显示的同一句其它行一起复制（[simultaneousCueText]）。
    final List<AudioCue> stream =
        _controller?.cueStreamOwning(cue) ?? <AudioCue>[cue];
    final String text = simultaneousCueText(stream, cue);
    if (text.isEmpty) return false;
    Clipboard.setData(ClipboardData(text: text));
    _showOsd(
      t.copied_to_clipboard,
      icon: Icons.copy,
      severity: ToastSeverity.success,
    );
    return true;
  }

  /// 快捷键「复制当前台词」（_Eb0txdN4H）：画面上正在显示的主字幕；句间空隙里回落到
  /// 按播放位置解析出的那句（与收藏 / 重播同一判据 [_currentCueForAction]）。
  void _copyCurrentSubtitle() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    _copyCurrentLineText(
      videoCurrentLineCopyText(
        activeCues: controller.activeCues,
        cues: controller.cues,
        fallback: _currentCueForAction(),
      ),
      emptyHint: t.no_sentence_selected,
    );
  }

  /// 快捷键「复制当前副字幕台词」（_Eb0txdN4H）：同 [_copyCurrentSubtitle]，取副字幕轨，
  /// 回落按副字幕自己的延迟解析。
  void _copyCurrentSecondarySubtitle() {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    _copyCurrentLineText(
      videoCurrentLineCopyText(
        activeCues: controller.secondaryActiveCues,
        cues: controller.secondaryCues,
        fallback: resolveMiningCueForPosition(
          cues: controller.secondaryCues,
          positionMs: controller.subtitleClockMs?.sinkMs ?? 0,
          delayMs: controller.effectiveSecondaryDelayMs,
        ),
      ),
      emptyHint: t.video_secondary_subtitle_copy_empty,
    );
  }

  void _copyCurrentLineText(String? text, {required String emptyHint}) {
    if (text == null) {
      _showOsd(emptyHint, severity: ToastSeverity.error);
      return;
    }
    Clipboard.setData(ClipboardData(text: text));
    _showOsd(
      t.copied_to_clipboard,
      icon: FushiIcons.copy,
      severity: ToastSeverity.success,
    );
  }

  /// 字幕跳转列表面板某句是否已收藏（同步，读缓存 [_favoritedVideoSentences]）。
  bool _isCueFavorited(AudioCue cue) => videoSentenceFavoritedInMirror(
    _favoritedVideoSentences,
    sentence: cue.text,
    cueStartMs: cue.startMs,
    episodeIndex: _favoriteSectionIndex,
    isPlaylist: _favoriteIsPlaylist,
  );

  /// 从字幕跳转列表面板行内 toggle 某句收藏（TODO-152 子A）。与查词浮层收藏走同一
  /// [FavoriteSentenceRepository]，视频句键优先用 `bookUid + cue.startMs`，并兼容旧
  /// text-only 条目。toggle 后更新缓存集；若恰好是当前查词句，
  /// 同步 [_currentVideoSentenceIsFavorited] 让浮层星标也刷新。
  Future<void> _toggleFavoriteCueForVideo(AudioCue cue) async {
    final String sentence = cue.text.trim();
    if (sentence.isEmpty) return;
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(
      appModel.database,
    );
    final bool wasFavorited = _isCueFavorited(cue);
    if (wasFavorited) {
      for (final FavoriteSentence fav in await _matchingVideoFavorites(
        sentence,
        cue,
      )) {
        await repo.removeById(fav.id);
      }
    } else if ((await _matchingVideoFavorites(sentence, cue)).isEmpty) {
      // 镜像可能落后于页外来源（收藏夹页、同步合并）：库里已有就不写第二条。
      // 锚点按句子所属那一行换算（原盘「全部播放」= 那一集，BUG-5356）。
      final ({String bookUid, int ms}) anchor = _libraryAnchorAt(cue.startMs);
      final SubtitleTrackTexts? tracks = _favoriteSubtitleTracksFor(cue);
      await repo.add(
        FavoriteSentence(
          text: sentence,
          bookTitle: _title ?? _activeBookUid,
          createdAt: DateTime.now(),
          bookKey: anchor.bookUid,
          sectionIndex: _favoriteSectionIndex,
          normCharOffset: anchor.ms,
          normCharLength: (cue.endMs - cue.startMs).clamp(0, 1 << 31).toInt(),
          source: kFavoriteSentenceSourceVideo,
          dateKey: await appModel.database.resolveActiveStatDateKey(
            DateTime.now(),
          ),
          originSourceId: _favoriteOriginSourceId,
          originLocator: _favoriteOriginLocatorFor(anchor.bookUid),
          primarySubtitle: tracks?.primary,
          secondarySubtitle: tracks?.secondary,
        ),
      );
    }
    _favoriteMirrorRevision++;
    if (!mounted) return;
    _rebuild(() {
      if (wasFavorited) {
        _favoritedVideoSentences
          ..remove(
            _videoFavoriteCacheKey(
              sentence,
              cue.startMs,
              _favoriteSectionIndex,
            ),
          )
          ..remove(_videoFavoriteCacheKey(sentence, null, null));
      } else {
        _favoritedVideoSentences.add(
          _videoFavoriteCacheKey(sentence, cue.startMs, _favoriteSectionIndex),
        );
      }
      // 列表 toggle 的若是当前查词那句，同步浮层星标态（两处共用同一收藏记录）。
      if (sentence == _lastLookupSentence.trim()) {
        _currentVideoSentenceIsFavorited = !wasFavorited;
      }
    });
    _showOsd(
      wasFavorited ? t.favorite_removed : t.favorite_added,
      icon: wasFavorited ? Icons.favorite_border : Icons.favorite,
      // 与 [_toggleFavoriteSentenceForVideo] 同口径：加入 success、移出 info。
      severity: wasFavorited ? ToastSeverity.info : ToastSeverity.success,
    );
  }

  /// 拉本视频已收藏句填充 [_favoritedVideoSentences]（打开字幕跳转列表前调一次）。
  /// 只取本 bookKey + video 来源那批，按 `text` 建集供同步查询。
  ///
  /// 镜像在**播放器时间轴**上（键里的起点与 [_isCueFavorited] 拿到的 cue 同轴）：
  /// 原盘「全部播放」时取整条播放列表各集的收藏，按各集起点平移回来（BUG-5356），
  /// 播放头跨集只换库身份、不用重读，新一集已收藏的句子照样亮星。
  ///
  /// 填完补刷查词浮层星标（video-25：浮层星标也读这份镜像，查词可能早于首次填充）。
  /// 读库期间本页又增删过收藏（[_favoriteMirrorRevision] 变了）时，这份快照可能早于
  /// 那次写，丢掉重读——否则刚收藏的句子会被旧快照盖掉。
  Future<void> _refreshFavoritedCueCache() async {
    final String scope = _playerAxisScope;
    final VideoEpisodeSession generation = _episodeSlot.current;
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(
      appModel.database,
    );
    // 镜像从这一刻起是活的：订阅收藏库变更，页外改了收藏也跟着重填。
    _favoriteChangesSub ??= repo.watchChanges().listen(
      (_) {
        if (mounted) unawaited(_refreshFavoritedCueCache());
      },
      onError: (Object error, StackTrace stack) => ErrorLogService.instance.log(
        'VideoFushi.favoriteChanges',
        error,
        stack,
      ),
    );
    final int revision = _favoriteMirrorRevision;
    final List<FavoriteSentence> all = await repo.getAll();
    if (!mounted || !generation.isCurrent || scope != _playerAxisScope) {
      return;
    }
    if (revision != _favoriteMirrorRevision) return _refreshFavoritedCueCache();
    _rebuild(() {
      _favoritedVideoSentences
        ..clear()
        ..addAll(all.map(_favoriteMirrorKey).whereType<String>());
      _currentVideoSentenceIsFavorited = _isLookupSentenceFavorited();
    });
  }

  /// [favorite] 在收藏镜像里的键（播放器时间轴）；不属于本页此刻所播的视频时为 null。
  String? _favoriteMirrorKey(FavoriteSentence favorite) {
    if (favorite.source != kFavoriteSentenceSourceVideo ||
        !_favoriteMirrorCovers(favorite.bookKey)) {
      return null;
    }
    final int? offset = favorite.normCharOffset;
    // 旧条目没有起点：按文本兼容匹配。
    if (offset == null) {
      return _videoFavoriteCacheKey(
        favorite.text.trim(),
        null,
        favorite.sectionIndex,
      );
    }
    final int? startMs = _playerMsOfAnchor(favorite.bookKey, offset);
    if (startMs == null) return null;
    return _videoFavoriteCacheKey(
      favorite.text.trim(),
      startMs,
      favorite.sectionIndex,
    );
  }

  /// 收藏镜像要不要收 [bookKey] 这一行的收藏：本页此刻所播的视频；原盘「全部播放」
  /// 时是整条播放列表里的每一集。
  bool _favoriteMirrorCovers(String? bookKey) {
    if (bookKey == null) return false;
    return _discMenuEpisodes?.hasEpisode(bookKey) ?? bookKey == _activeBookUid;
  }

  String _videoFavoriteCacheKey(String text, int? startMs, int? episodeIndex) =>
      videoFavoriteCacheKey(
        text: text,
        startMs: startMs,
        episodeIndex: episodeIndex,
        isPlaylist: _favoriteIsPlaylist,
      );

  Future<List<FavoriteSentence>> _matchingVideoFavorites(
    String sentence,
    AudioCue? cue,
  ) async {
    final String text = sentence.trim();
    final List<FavoriteSentence> all = await FavoriteSentenceRepository(
      appModel.database,
    ).getAll();
    final int? episodeIndex = _favoriteSectionIndex;
    // 库里的锚点在句子所属那一行的时间轴上（原盘「全部播放」= 那一集，BUG-5356）。
    final ({String bookUid, int ms})? anchor = cue == null
        ? null
        : _libraryAnchorAt(cue.startMs);
    final String bookUid = anchor?.bookUid ?? _activeBookUid;
    // 与镜像判据同一组键（[videoFavoriteMatchesSentence]）：星标亮着就一定删得到。
    return all
        .where(
          (FavoriteSentence s) =>
              s.source == kFavoriteSentenceSourceVideo &&
              s.bookKey == bookUid &&
              videoFavoriteMatchesSentence(
                s,
                sentence: text,
                cueStartMs: anchor?.ms,
                episodeIndex: episodeIndex,
                isPlaylist: _favoriteIsPlaylist,
              ),
        )
        .toList();
  }
}
