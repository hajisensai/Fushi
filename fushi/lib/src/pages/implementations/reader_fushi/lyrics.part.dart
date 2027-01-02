// GENERATED-NOTE: extracted from reader_fushi_page.dart (TODO-589 batch1).
part of '../reader_fushi_page.dart';

// 滑动窗口常量（kLyricsModeMaxInitialCues / kLyricsWindowChunk / kLyricsWindowKeep /
// kLyricsWindowEdgeMargin）与裁剪计算在 media/audiobook/lyrics_cue_window_slide.dart。

/// 歌词文档键桥（`onLyricsKey`）里裸 Space 的 token：按 `KeyboardEvent.key` 匹配，
/// 回到 Dart 后走与正文 `onSpaceKey` 同一个 `_resolveWebViewSpaceAction`（有声书激活 →
/// 播放 / 暂停）。
const String kLyricsKeyBridgeSpaceToken = ' ';

/// 歌词文档要交回 Dart 的动作集（反馈 NmpRV-amTY / PHs18V7U3K）。歌词模式下 Flutter
/// `_focusNode` 仍是唯一键盘入口，但 WebView 抢走 OS 焦点后按键只到歌词 DOM：这些动作
/// 的键必须经桥回 Dart，否则 Space 播放 / 暂停、Esc 关查词弹窗 / 退出歌词全部失灵。
///
/// 回传的 token 按阅读器分派计划（[ShortcutSurface.reader]：reader → audiobook →
/// universal）解析，与 `_handleKeyEvent` 同一张表。
const List<ShortcutAction> kLyricsBridgedActions = <ShortcutAction>[
  ShortcutAction.readerDismissDict,
  ShortcutAction.audiobookPlayPause,
  ShortcutAction.audiobookPrevSentence,
  ShortcutAction.audiobookNextSentence,
  ShortcutAction.audiobookReplaySentence,
  ShortcutAction.audiobookSeekBackward,
  ShortcutAction.audiobookSeekForward,
  ShortcutAction.audiobookSpeedUp,
  ShortcutAction.audiobookSpeedDown,
  ShortcutAction.audiobookToggleLyricsMode,
  ShortcutAction.audiobookToggleLyricsMask,
  ShortcutAction.globalBack,
];

/// 歌词文档键桥的 token 表：裸 Space 恒在（[kLyricsKeyBridgeSpaceToken]），其余按注册表
/// **当前**绑定导出 [kLyricsBridgedActions]（改键后下一次装载歌词文档即生效）。绑定成
/// 裸 Space 的动作不另出 token——Space 统一走 Space 解析，同一次按下只回传一次。
List<String> lyricsKeyBridgeTokens(FushiShortcutRegistry registry) => <String>[
  kLyricsKeyBridgeSpaceToken,
  ...spreadKeyBridgeTokens(registry, actions: kLyricsBridgedActions),
];

/// `onLyricsKey` 回传 token 的分类：裸 Space（交给 Space 解析）或一条按键绑定。
/// 解析不了的 token 返回 null（调用方不执行）。
({bool space, InputBinding? binding})? parseLyricsKeyBridgeToken(String token) {
  if (token == kLyricsKeyBridgeSpaceToken) {
    return (space: true, binding: null);
  }
  final InputBinding? binding = InputBinding.fromBridgeToken(token);
  if (binding == null) return null;
  if (binding.key == LogicalKeyboardKey.space && binding.modifiers.isEmpty) {
    return (space: true, binding: null);
  }
  return (space: false, binding: binding);
}

/// 歌词覆盖层 ⋯ 菜单里列出的阅读器操作（与顶栏同一套 [ReaderControlItem]）。
/// 不含：返回（出口是覆盖层的 ✕ / 回到阅读器）、模式切换（就是 ✕）、标题、插图
/// 画廊（覆盖层封面位自带插图入口，见 lyrics_illustration_view）、隐藏工具栏
/// （覆盖层没有工具栏）、三颗传输键（覆盖层自己有播放控件）。
const List<ReaderControlItem> kLyricsOverlayMenuItems = <ReaderControlItem>[
  ReaderControlItem.navigation,
  ReaderControlItem.audiobook,
  ReaderControlItem.audiobookFollow,
  ReaderControlItem.audiobookSeekBack,
  ReaderControlItem.audiobookSeekForward,
  ReaderControlItem.floatingLyric,
  ReaderControlItem.statistics,
  ReaderControlItem.studyTimer,
  ReaderControlItem.fullscreen,
  ReaderControlItem.settings,
];

/// 这一次 ⋯ 菜单实际列出的阅读器操作。[relativeSeekOnScreen]（按下 ⋯ 的那套
/// 布局此刻摆着 ±10 秒键，见 [LyricsMenuAnchor.relativeSeekOnScreen]）时去掉
/// 「后退 / 前进 10 秒」：同一动作在播放器和菜单里各出现一次（反馈 MnVAGO_nry）。
/// 没摆的形态（经典 Apple、新版窄屏收起的迷你条）照列，触屏仍有入口。
List<ReaderControlItem> lyricsOverlayMenuItems({
  required bool relativeSeekOnScreen,
}) => <ReaderControlItem>[
  for (final ReaderControlItem item in kLyricsOverlayMenuItems)
    if (!relativeSeekOnScreen ||
        (item != ReaderControlItem.audiobookSeekBack &&
            item != ReaderControlItem.audiobookSeekForward))
      item,
];

/// 歌词页读数的读口：StudyClock 的会话累计（时长 / 字数）与全书进度（已读 / 总
/// 字数）。歌词模式期间这些数由歌词模式自己产生——字数按句入账、进度取当前句的
/// 全书位置（见 `_settleLyricsCue`），正文不参与。
class _ReaderLyricsClock implements LyricsPlayerClock {
  _ReaderLyricsClock(this._state);

  final _ReaderFushiPageState _state;

  @override
  Duration get position => Duration(
    // 汇点：歌词模式播放时钟（进度显示）。
    milliseconds: _state._audiobook.controller?.globalPosition.sinkMs ?? 0,
  );

  @override
  Duration get duration =>
      _state._audiobook.controller?.totalDuration ?? Duration.zero;

  @override
  LyricsPlayerStats get stats {
    if (!_state.mounted) return LyricsPlayerStats.empty;
    final StudySessionTotals totals = _state._studyClock.sessionTotals();
    return LyricsPlayerStats(
      sessionDurationMs: totals.durationMs,
      sessionChars: totals.chars,
      tracking: totals.active,
      currentChars: _state._progressCurrentChars,
      totalChars: _state._progressTotalChars,
    );
  }
}

/// lyrics + floating-lyric domain methods extracted via part-of (TODO-589
/// batch1); shared private scope. Behaviour-preserving: bodies are verbatim
/// except `setState(` forwarded through the main shell `_rebuild(` helper
/// (extensions cannot call the @protected State.setState directly).
extension _ReaderLyrics on _ReaderFushiPageState {
  // ── Lyrics Mode ──────────────────────────────────────────────────

  Future<void> _toggleLyricsMode() async {
    if (_lyrics.transitioning) return;
    if (_controller == null || _audiobook.controller == null) return;
    final bool entering = !_lyrics.mode;

    if (entering) {
      final List<AudioCue> cues =
          _audiobook.controller!.allBookCuesSnapshot.isNotEmpty
          ? _audiobook.controller!.allBookCuesSnapshot
          : _audiobook.controller!.chapterCuesSnapshot;
      if (cues.isEmpty) return;
    }

    _rebuild(_lyrics.beginTransition);
    try {
      await ReaderFushiSource.instance.setLyricsModeForBook(
        widget.bookKey,
        entering,
      );

      if (entering) {
        // 歌词模式是独立模式：正文 WebView 不卸载（实例复用，BUG-3913），但从此刻
        // 起停在原地、不再跟随音频，位置与统计改由歌词模式按句自己记。进入前收掉
        // 正文上的焦点环（键盘 / 手柄此后作用在歌词层）与正文查词弹窗。
        _exitCaret();
        if (isDictionaryShown) clearDictionaryResult();
        await _resolveAndApplyProfile(
          appModelNoUpdate.database,
          mediaTypeOverride: ProfileMediaKind.lyrics,
        );
        if (!mounted) return;
        // BUG-872：用 allBookCueIdxAtPosition（位置优先）而非 allBookCueIdx，
        // 重开书暂停态下 _currentCue 尚未被播放 tick 填充，allBookCueIdx==-1 会
        // 把入场高亮 clamp 回第一句；按已恢复的播放器位置取正确 cue。
        _lyrics.entryCueIndex =
            _audiobook.controller!.allBookCuesSnapshot.isNotEmpty
            ? _audiobook.controller!.allBookCueIdxAtPosition
            : _audiobook.controller!.currentCueIdx;
        // 首次进入提示改挂「歌词文档就绪」事件（_onLyricsDocumentReady 消费此旗）。
        _lyrics.armHintOnReady();
        // 离开正文这一页：账本在离开那一刻结算它（与正文任何一次跳走同律），之后
        // 账本的单元是歌词里的句子。
        studyDiag('reader', 'enter lyrics mode (leave body page)');
        _readLedger.leave();
        // 正文面脱开：控制器不再拽正文视口、不再请正文跨章。「跟随音频」开关在歌词
        // 模式只管歌词列表自己滚不滚。
        _audiobook.controller!.setReaderDetached(true);
        // 按章装 cue 的书：控制器的当前句改在整书 cue 上解析。
        _useWholeBookCuesForLyrics(_audiobook.controller!);
        // 挂上覆盖层。第一次进入：歌词 WebView 在 onWebViewCreated 里装载歌词文档；
        // 之后（BUG-3913）同一个实例从屏外停放位搬回覆盖层，这里直接重装文档。
        // 就绪前透明（[ReaderLyricsController.pageReady]），上一轮的旧文档不会露出来。
        // 「已挂上过」与就绪复位随这次 _rebuild 一起生效。
        _rebuild(_lyrics.enter);
        notifyPopupBodyWebViewChanged();
        // 查词弹窗换成歌词页主题：Apple 深色档当场生效（app 已是深色时宿主主题
        // 不变、不会发布通知）；MD3 封面取色到达后经宿主通知再换一次。
        _syncDictionaryTheme();
        _syncPanelInset();
        // 当前句成为歌词模式的第一个阅读单元（此刻不入账，翻走才计）；阅读位置 /
        // 进度读数随即归它所有。
        _settleLyricsCue(_audiobook.controller!);
        if (_lyrics.hasWebView) unawaited(_loadLyricsPage());
        // 书中插图：后台探测尺寸、筛掉外字 / 装饰小图，装好后封面位才开始换图。
        unawaited(_prepareLyricsIllustrations());
      } else {
        // 停放前量下歌词 WebView 的尺寸（BUG-3913）：停在屏外时按同一尺寸摆。
        final RenderObject? lyricsBox = _lyrics.webViewKey.currentContext
            ?.findRenderObject();
        if (lyricsBox is RenderBox && lyricsBox.hasSize) {
          _lyrics.park(lyricsBox.size);
        }
        _rebuild(_lyrics.leave);
        notifyPopupBodyWebViewChanged();
        // 查词弹窗立即回到阅读器主题（不等覆盖层卸载后宿主再发布）。
        _syncDictionaryTheme();
        _syncPanelInset();
        await _exitLyricsMode();
        await _resolveAndApplyProfile(appModelNoUpdate.database);
      }
    } finally {
      if (mounted) _rebuild(_lyrics.endTransition);
    }
  }

  /// 装载（重装）歌词文档。七个调用点全是放飞（`unawaited`）：设置热更、进入歌词
  /// 模式、WebView 重建、换窗口……所以错误必须在这里收口——生成文档或
  /// `loadData` 抛错（WebView 正在销毁、换文档）时记进错误日志，不让它变成未处理
  /// 的异步错误。文档没装上时歌词层保持透明（[_lyrics.pageReady] 为 false），用户
  /// 照常能退出歌词模式，下一次触发会重装。
  Future<void> _loadLyricsPage() async {
    try {
      await _loadLyricsPageBody();
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.loadLyricsPage', e, stack);
    }
  }

  Future<void> _loadLyricsPageBody() async {
    final InAppWebViewController? lyricsController = _lyrics.controller;
    if (lyricsController == null || _audiobook.controller == null) return;
    // 新装载代次 + 新歌词文档的 id：上一份文档的事件从这一刻起一律丢弃；就绪复位，
    // 新文档的 JS 从跟随态起步（_lyBrowsing = false）。
    final (:int loadGeneration, :int documentId) = _lyrics.beginDocumentLoad();
    final AudiobookPlayerController ctrl = _audiobook.controller!;
    final LyricsCueWindow cueWindow = LyricsCueWindow.select(
      allBookCues: ctrl.allBookCuesSnapshot,
      chapterCues: ctrl.chapterCuesSnapshot,
      // BUG-872：allBookCueIdxAtPosition 在 _currentCue 未填充时按播放器位置回退，
      // 重开书恢复歌词页时窗口锚到已恢复的当前句而非第一句。
      allBookIndex: ctrl.allBookCueIdxAtPosition >= 0
          ? ctrl.allBookCueIdxAtPosition
          : _lyrics.entryCueIndex,
      chapterIndex: ctrl.currentCueIdx >= 0
          ? ctrl.currentCueIdx
          : _lyrics.entryCueIndex,
    );
    _lyrics.adoptWindow(cueWindow);
    if (_lyrics.cueList.isEmpty) {
      await _toggleLyricsMode();
      return;
    }

    final Color accent = _readerLyricAccentColor();

    String colorToCss(Color c) => readerColorToCssRgba(c);

    // 歌词视图跟正文用同一份自定义字体（FontTarget.body）：它显示的就是这本书的
    // 文本，切个视图不该换字体（同样按本书内容语言取舍有语言范围的字体）。
    // readerSettings 为 null（极早期调用）时退回空串，歌词页保持历史 Noto 链。
    final ReaderFontCss? bodyFont = ReaderFushiSource.readerSettings
        ?.buildCustomFontCss(contentLanguage: _session.contentLanguage);

    final String html = LyricsModeHtml.generate(
      cues: _lyrics.cueList,
      book: _session.book,
      currentIndex: cueWindow.currentIndex,
      loadGeneration: loadGeneration,
      documentId: documentId,
      hasCuesBefore: cueWindow.usesAllBookCues && cueWindow.indexOffset > 0,
      hasCuesAfter:
          cueWindow.usesAllBookCues &&
          cueWindow.indexOffset + cueWindow.cues.length <
              ctrl.allBookCuesSnapshot.length,
      // 覆盖层：歌词 WebView 透明底，背景由设计系统（模糊封面 / 动态取色）画。
      backgroundColor: 'transparent',
      textColor: colorToCss(_lyricsTextColor()),
      accentColor: colorToCss(accent),
      fontSize: ReaderFushiSource.instance.lyricsFontSize,
      marginTop: ReaderFushiSource.instance.lyricsMarginTop,
      marginBottom: ReaderFushiSource.instance.lyricsMarginBottom,
      marginLeft: ReaderFushiSource.instance.lyricsMarginLeft,
      marginRight: ReaderFushiSource.instance.lyricsMarginRight,
      vertical: ReaderFushiSource.instance.lyricsVerticalWriting,
      blur: ReaderFushiSource.instance.lyricsBlur,
      fontFamilyCss: bodyFont?.fontFamily ?? '',
      fontFaceCss: bodyFont?.fontFaces ?? '',
      fontVariationSettings: bodyFont?.fontVariationSettings ?? '',
      theme: _lyrics.htmlTheme,
      textColorOverride: _lyricsCustomTextColor(),
      currentColorOverride: _lyricsCustomHighlightColor(),
      sweep: ReaderFushiSource.instance.lyricsSweep,
      showSkippedText: ReaderFushiSource.instance.lyricsShowSkippedText,
      followLabel: t.audiobook_follow_audio,
      // 标点字形 / 竖排朝向与正文同源（BUG-3281）：同一份内容语言字体链、同一个
      // 竖排字形朝向设置。
      contentLanguage: _session.contentLanguage,
      verticalTextOrientation:
          ReaderFushiSource.readerSettings?.verticalTextOrientation ?? 'mixed',
      verticalCornerQuotes:
          ReaderFushiSource.instance.readerVerticalCornerQuotes,
      keyBridgeScript: webViewKeyBridgeScript(
        handlerName: 'onLyricsKey',
        keys: lyricsKeyBridgeTokens(appModel.shortcutRegistry),
        popupKeys: readerPopupKeyBridgeTokens(
          appModel.shortcutRegistry,
          alwaysTokens: lyricsKeyBridgeTokens(appModel.shortcutRegistry),
        ),
        viaEventBridge: true,
      ),
    );

    if (!mounted ||
        !_lyrics.mode ||
        !_lyrics.isCurrentLoad(loadGeneration) ||
        !identical(lyricsController, _lyrics.controller)) {
      return;
    }
    _lyrics.beginDocumentRequest(loadGeneration);
    try {
      await lyricsController.loadData(
        data: html,
        mimeType: 'text/html',
        encoding: 'utf-8',
        baseUrl: WebUri(
          Uri.parse('https://fushi.local/lyrics')
              .replace(
                queryParameters: <String, String>{
                  'generation': '$loadGeneration',
                },
              )
              .toString(),
        ),
      );
    } catch (_) {
      _lyrics.endDocumentRequest(loadGeneration);
      rethrow;
    }
  }

  /// 用户自定义的歌词文字色（设置「歌词文字色」，哨兵 0 = 未设 → null）。覆盖层主题下
  /// 它覆盖非当前行颜色；未设时跟随设计系统（Apple 白 / MD3 onSurfaceVariant）。
  Color? _lyricsCustomTextColor() {
    final int custom = ReaderFushiSource.instance.lyricsTextColor;
    return custom != 0 ? Color(custom) : null;
  }

  /// 用户自定义的歌词当前行高亮色（设置「当前行高亮色」，哨兵 0 = 未设 → null，
  /// 跟随播放器设计系统）。覆盖层主题下当前行色只认 `--ly-current`，所以每个
  /// 生成 / 热更歌词主题的调用点都必须带上它（源码守卫
  /// lyrics_highlight_color_test.dart）。
  Color? _lyricsCustomHighlightColor() {
    final int custom = ReaderFushiSource.instance.lyricsHighlightColor;
    return custom != 0 ? Color(custom) : null;
  }

  /// TODO-368: 歌词字幕文字色——用户设过自定义色（[ReaderFushiSource.lyricsTextColor]
  /// 非哨兵 0）则用它，否则回退主题文字色 [_themeTextColor]（向后兼容默认跟随主题）。
  Color _lyricsTextColor() {
    final int custom = ReaderFushiSource.instance.lyricsTextColor;
    if (custom != 0) return Color(custom);
    return _themeTextColor();
  }

  /// 歌词 / 悬浮窗高亮强调色：当前明暗下的主题 primary（深色纸底以前硬编码高亮黄，
  /// 用户改主题色它不动；现在两档都跟主题色，深色下的可读性由主题色自己负责——
  /// 编辑页有低对比提示）。
  ///
  /// TODO-953: 必须 context-free。本 getter 经 [AudiobookSession.installReaderSurfaces]
  /// 注入到进程级 session，悬浮窗样式可能在 reader 页 dispose / 未 mounted 之后被求值
  /// （退出书籍后台听书）。原实现浅色支取 reader 页 State.context 上的 ColorScheme
  /// primary，求值时 `State.context`（`_element!`）为 null 抛
  /// "Null check operator used on a null value" → 有声书加载崩溃。改用
  /// [AppModel.buildColorScheme]（themeNotifier 同源，与 `_buildThemeData` 喂给
  /// ThemeData 的 ColorScheme 完全一致，颜色不变），明暗按 [_isReaderThemeDark] 派生，
  /// 彻底去掉对 reader State.context 的脆弱依赖。
  Color _readerLyricAccentColor() {
    return appModel.themeNotifier
        .buildColorScheme(
          _isReaderThemeDark ? Brightness.dark : Brightness.light,
        )
        .primary;
  }

  Future<void> _updateLyricsStyleLive() async {
    final InAppWebViewController? lyricsController = _lyrics.controller;
    if (!mounted || lyricsController == null || !_lyrics.pageReady) return;
    final Color fg = _lyricsTextColor();
    final Color accent = _readerLyricAccentColor();
    final double fontSize = ReaderFushiSource.instance.lyricsFontSize;

    String colorToCss(Color c) => readerColorToCssRgba(c);

    final String fgCss = colorToCss(fg);
    final String accentCss = colorToCss(accent);

    final ReaderFushiSource src = ReaderFushiSource.instance;
    final double mt = src.lyricsMarginTop;
    final double mb = src.lyricsMarginBottom;
    final double ml = src.lyricsMarginLeft;
    final double mr = src.lyricsMarginRight;
    final bool blur = src.lyricsBlur;
    try {
      // 背景恒透明（覆盖层的背景由设计系统画）；主题色走 CSS 变量，这里只热更
      // 字号 / 边距（JS 侧在主题态下跳过字面色改写）。
      await lyricsController.evaluateJavascript(
        source:
            'window.__lyricsUpdateStyle && window.__lyricsUpdateStyle('
            "'transparent','$fgCss','$accentCss',$fontSize,$mt,$mb,$ml,$mr);",
      );
      // TODO-908: 模糊态是独立维度，单独热更（不重建整页），与样式同一路下发。
      await lyricsController.evaluateJavascript(
        source: 'window.__lyricsSetBlur && window.__lyricsSetBlur($blur);',
      );
      // 跳读灰显开关同为 live 维度（只换 body class）。
      await lyricsController.evaluateJavascript(
        source:
            'window.__lyricsSetShowSkipped && '
            'window.__lyricsSetShowSkipped(${src.lyricsShowSkippedText});',
      );
      final LyricsHtmlTheme? theme = _lyrics.htmlTheme;
      if (theme != null) {
        await lyricsController.evaluateJavascript(
          source: LyricsModeHtml.applyThemeInvocation(
            theme,
            textColorOverride: _lyricsCustomTextColor(),
            currentColorOverride: _lyricsCustomHighlightColor(),
            sweep: src.lyricsSweep,
          ),
        );
      }
    } on Exception catch (e, stack) {
      // 与 _applyStylesLive/_reloadWithCurrentSettings 对称：半销毁 WebView 上
      // eval 抛 PlatformException，安全 no-op（lyrics 路径也不再裸露孤儿 await）。
      ErrorLogService.instance.log(
        'ReaderFushi.updateLyricsStyleLive.eval',
        e,
        stack,
      );
      return;
    }
    // cue 文本随字号/边距重排，激活中的焦点环坐标会过期——重测一次跟上新布局。
    if (_caretOnLyrics) await _caretRefresh();
    if (mounted) _rebuild(() {});
  }

  void _showLyricsModeHintIfNeeded() {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    final bool shown = src.getPreference<bool>(
      key: kLyricsModeHintShownPrefShortKey,
      defaultValue: false,
    );
    if (shown || !mounted) return;
    src.setPreference<bool>(key: kLyricsModeHintShownPrefShortKey, value: true);
    unawaited(
      _studyClock.whilePaused(
        () => showAppDialog<void>(
          context: context,
          builder: (BuildContext ctx) => ReaderLyricsModeHintDialog(
            onClose: () => Navigator.of(ctx).pop(),
          ),
        ),
      ),
    );
  }

  /// 退出歌词模式。正文从进歌词那一刻起就停在原地，这里把它一次性对齐到当前句
  /// （与 Niratan `exitLyricsMode` 的 `syncBookmarkToCurrentLyricsCue` 同义）：账本
  /// 离开当前句、撤销正文面脱开、还原按章装的 cue，再按当前句的阅读位置落正文——
  /// 跨章走章节导航（学习单位锚），同章把当前句 reveal 一次。当前句映射不出阅读
  /// 位置（没匹配上正文的句子）时正文留在原地。
  Future<void> _exitLyricsMode() async {
    // 歌词侧状态整体复位（文档作废、插图丢弃、首次提示旗与 cue 窗口清空、当前句去重
    // 复位），取走退出前的阅读位置。
    final ({int chapter, int offset})? readingPoint = _lyrics.resetForExit();
    // 歌词 WebView 停到屏外（BUG-3913：实例复用，不卸载），[_lyrics.controller] 随
    // `_lyrics.mode` 置 null；复位 surface，否则方向键/A 会被误路由到停放中的
    // fushiLyricsCaret。下次进入重装文档，caret 随文档重新注入。
    if (_caretSurface == CaretSurface.lyrics) {
      _rebuild(() => _caretSurface = CaretSurface.none);
    }
    if (isDictionaryShown) clearDictionaryResult();
    // 离开当前句：翻走即计（与正文跳走同律）。此后账本的单元回到正文的页。
    studyDiag('reader', 'exit lyrics mode (leave current sentence)');
    _readLedger.leave();
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (ctrl == null) return;
    final AudioCue? cue = _lyricsReadingCue(ctrl);
    if (readingPoint != null && readingPoint.chapter != _currentChapter) {
      // 正文不在音频所在章：按学习单位锚落到那一句。章装载完成时
      // [_prepareAudiobookBridge] 会按新章重灌控制器的章 cue。脱开保持到这次导航
      // 落定——否则控制器一接回正文面，下一个播放 tick 就会自己再发一次同目标的
      // 跨章，两条导航抢同一章。
      try {
        await _navigateToChapterAndWait(
          readingPoint.chapter,
          charOffset: readingPoint.offset >= 0 ? readingPoint.offset : null,
        );
      } finally {
        ctrl.setReaderDetached(_lyrics.mode && mounted);
      }
      return;
    }
    // 同章（或当前句定不出章）：接回正文面，把按章装的 cue 还给控制器，再把当前句
    // 显式 reveal 一次（滚到那一页），与跟随推进同一条桥。
    ctrl.setReaderDetached(false);
    await _primeAudioCuesForCurrentBook();
    if (!mounted || _lyrics.mode) return;
    final InAppWebViewController? controller = _controller;
    if (controller == null || !_readerContentReady || cue == null) return;
    _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
    // 放飞的高亮必须接住错误：WebView 正在销毁 / 换文档时 evaluateJavascript 会抛，
    // 裸调就是一条未处理的异步错误（BUG-4811 的第四处，c04 没收的那一处）。
    unawaited(
      AudiobookBridge.highlight(
        controller,
        cue: cue,
        reveal: true,
      ).catchError(AudiobookBridge.logHighlightError),
    );
    _scheduleReanchorSettleProgressRefresh();
  }

  // ── 歌词模式自己的阅读位置与统计（2026-11-10）────────────────────────────
  //
  // 歌词模式的阅读单元是**当前句**，口径与正文同一本账（[ReadUnitLedger]：入账额 =
  // 会话翻过的单元并集 ∩ [0, 当前位置)），坐标同为全书绝对学习单位偏移：
  //   * 翻走即计：音频走到下一句（或用户跳到别的句子）那一刻，上一句入账——字数
  //     按句流入，读速不再是「攒一整页、翻页时一次跳涨」；
  //   * 回听撤回：位置退回前面的句子，其后已入账的撤回；再听过去按并集恢复，不
  //     重复计；
  //   * 跳过不计：拖进度 / 点行 / 跳章越过的句子从未成为当前单元；
  //   * 与正文互通：进歌词前在正文翻过的页、歌词里听过的句子在同一个并集里去重。
  // 时长仍是同一只 StudyClock（墙钟 + 空闲门）：播放态每次换句喂门（见
  // [_onCueChanged]），暂停着手动翻看歌词也喂门（[_noteLyricsUserActivity]）。

  /// 歌词模式当前所在的句子：与歌词层高亮同源（整书 cue 上的
  /// [AudiobookPlayerController.lyricsCueAllBookIdx]；没有整书 cue 的书退到控制器的
  /// 章内当前句）。重开书暂停态下按已恢复的播放位置解析（BUG-872）。
  AudioCue? _lyricsReadingCue(AudiobookPlayerController controller) {
    final List<AudioCue> all = controller.allBookCuesSnapshot;
    if (all.isEmpty) return controller.currentCue;
    final int index = controller.lyricsCueAllBookIdx;
    return index >= 0 && index < all.length ? all[index] : null;
  }

  /// 把当前句落定成歌词模式的阅读位置（cue 推进 / 跳句 / 进歌词时各调一次）：
  ///  1. 账本 `arrive(句首, 句尾)`，经「计时开始方式」门（与正文翻页同一判据）；
  ///  2. 全书进度读数取句首的全书位置；
  ///  3. 阅读存档按当前句落库。
  /// 句子映射不出正文区间（没匹配上的句子 / 章字数未就绪）时账本与进度保持上一句
  /// 不动——宁可不计；只知道章时仍更新章名。
  void _settleLyricsCue(AudiobookPlayerController controller) {
    final AudioCue? cue = _lyricsReadingCue(controller);
    // 控制器每次通知都会走到这里（播放态翻转、位置 tick）：同一句只落定一次。
    if (cue == null || !_lyrics.settle(cue)) return;
    final ({int chapter, int offset, int length})? unit =
        _studyUnitForLyricsCue(cue);
    if (unit == null) {
      final int chapter = _chapterIndexForCue(cue);
      if (chapter >= 0) _lyrics.setReadingPoint(chapter, -1);
      return;
    }
    _lyrics.setReadingPoint(unit.chapter, unit.offset);
    final (int, int)? range = lyricsCueReadUnit(
      chapterCumulativeChars: _chapterCumulativeChars,
      chapterCharCounts: _chapterCharCounts,
      chapter: unit.chapter,
      offset: unit.offset,
      length: unit.length,
    );
    if (range != null) {
      _traceArrive(range.$1, range.$2);
      arriveReadUnitThroughStartGate(
        gate: _studyClock.startGate,
        ledger: _readLedger,
        start: range.$1,
        end: range.$2,
        onAutoStart: _studyClock.autoStartOnTurn,
      );
      _progressCurrentChars = range.$1;
    }
    _syncPositionFromCurrentCue();
  }

  /// 一句 cue 在正文里的学习单位区间（章号 + 章内偏移 + 长度）。
  /// - `fushi-cue://`：持久化的 matchable 坐标经 [_studyRangeForAudioFragment] 映射
  ///   （音频 UTF-16 坐标不能直接当学习单位用，BUG-2333）；
  /// - 独立 SRT 书 / SMIL：章号取 SRT 切章映射（[ReaderAudioCueSet.srtChapterOf]）分桶（与恢复路径同口径）或
  ///   cue 自带 `chapterHref`，区间按句文本在该章**唯一**命中取
  ///   （[ChapterTextMap.studySpanOfUniqueText]，多处命中不猜）。
  /// 两条都解不出 → null（不计）。
  ({int chapter, int offset, int length})? _studyUnitForLyricsCue(
    AudioCue cue,
  ) {
    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (frag != null) {
      final StudySpan? range = _studyRangeForAudioFragment(frag);
      if (range == null || range.length <= 0) return null;
      return (
        chapter: frag.sectionIndex,
        offset: range.offset.value,
        length: range.length,
      );
    }
    final EpubBook? book = _session.book;
    if (book == null) return null;
    int chapter = _audioCues.srtChapterOf(cue.sentenceIndex) ?? -1;
    if (chapter < 0) chapter = _chapterIndexForCue(cue);
    if (chapter < 0 || chapter >= book.chapters.length) return null;
    final StudySpan? range = _chapterTextMapFor(
      chapter,
    )?.studySpanOfUniqueText(AudioTextNormalizer.normalize(cue.text));
    if (range == null || range.length <= 0) return null;
    return (chapter: chapter, offset: range.offset.value, length: range.length);
  }

  /// 歌词模式下用户在歌词文档上的输入（手动翻看歌词）：喂时钟的空闲门，与正文滚动
  /// 回传的 `touch()` 同律——暂停着读歌词也算在读。查词不经这里（查词不喂门，与
  /// 正文一致）。
  void _noteLyricsUserActivity() {
    if (!_lyrics.mode) return;
    _studyClock.touch();
  }

  /// 进歌词时：按章装 cue 的书（SMIL 等非整书家族）把控制器的章 cue 换成整书 cue。
  /// 正文不再换章、不会再按章重灌，控制器的当前句 / 上一句下一句要能越过进歌词时
  /// 那一章。退出时由 [_exitLyricsMode] 经 [_primeAudioCuesForCurrentBook] / 章装载
  /// 还原。整书家族两份列表本就等长，不动。
  void _useWholeBookCuesForLyrics(AudiobookPlayerController controller) {
    final List<AudioCue> all = controller.allBookCuesSnapshot;
    if (all.isEmpty) return;
    if (controller.chapterCuesSnapshot.length == all.length) return;
    controller.setChapterCues(all);
  }

  // ── 歌词页：歌词 WebView / 外观 / 操作 ────────────────────────────────
  //
  // 架构（2026-11-10 起）：歌词模式是独立模式。歌词页铺满整页、不透明；正文
  // WebView 实例留着（复用，BUG-3913：Windows 上每新建一个 WebView 都留下一份不
  // 归还的显存）但停在进歌词那一刻的位置，不跟随、不采样、不记账——同一时刻只有
  // 一个 WebView 在工作，另一个停着。本节只负责「显示」：歌词 WebView（透明底）、
  // 设计系统外观（Apple Music / MD3 播放页）与按钮回调；位置与统计见上一节。

  /// 覆盖层。不在歌词模式时：歌词 WebView 挂上过就停在屏外（BUG-3913，实例复用），
  /// 否则是一个零尺寸占位——两者都占主 Stack 同一个孩子位，保持孩子数恒定。
  /// 歌词覆盖层此刻在场（[_buildLyricsOverlay] 挂覆盖层的唯一判据）。在场时它不透明、
  /// 铺满整页，盖住它下面的整个阅读器层。
  bool get _lyricsOverlayShown => _lyrics.mode && _audiobook.controller != null;

  /// 被歌词覆盖层盖住的阅读器层（正文、页面遮罩、顶 / 底 chrome、状态行、悬浮球
  /// 场景）的统一 [TickerMode]：覆盖层在场时这一层看不见，它的 Ticker 与跟随
  /// TickerMode 的周期刷新一律停下。
  ///
  /// 为什么必须停：Android 上正文 WebView 是 Hybrid Composition 平台视图，覆盖层
  /// 画在它上方，Flutter 每出一帧都要把整屏叠层（ImageReader）重新合成、主线程逐块
  /// `Bitmap.wrapHardwareBuffer`、Android 视图树整棵重绘。被盖住的有声书迷你条里
  /// 播放中的波浪进度（[FushiWavyLinearProgress] 逐 vsync repeat）原先一直在要帧，
  /// 把歌词模式播放顶成逐 vsync 出帧、发热（BUG-4126）。
  ///
  /// [slot] 给每层一个稳定 key：Stack 里有条件出现的孩子，不带 key 的同型包装会按
  /// 下标错配。覆盖层自身与查词弹层不经这里。
  Widget _coveredByLyricsOverlay(String slot, Widget child) => TickerMode(
    key: ValueKey<String>('fushi_reader_layer_$slot'),
    enabled: !_lyricsOverlayShown,
    child: child,
  );

  Widget _buildLyricsOverlay() {
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (!_lyricsOverlayShown || ctrl == null) {
      if (!_lyrics.webViewRetained) return const SizedBox.shrink();
      // 同一个 [_lyrics.webViewKey]：进出覆盖层时 Flutter 把整棵 WebView 子树（含
      // 原生实例）搬过去，不销毁重建。
      return ParkedWebViewSlot(
        size: _lyrics.parkedSize,
        child: _buildLyricsWebView(),
      );
    }
    return Positioned.fill(
      // BUG-1692 同款：排在正文 WebView 之后绘制的层自带 RepaintBoundary。
      child: RepaintBoundary(
        child: FocusTraversalGroup(
          child: ListenableBuilder(
            // 计时键的状态（手动暂停旗）与按钮布局随页面 _rebuild 重建，这里只
            // 额外跟播放控制器。
            listenable: ctrl,
            builder: (BuildContext context, Widget? _) {
              return ReaderLyricsPlayerOverlay(
                key: const ValueKey<String>('fushi_lyrics_overlay'),
                lyricsView: _buildLyricsWebView(),
                data: _lyricsPlayerData(ctrl),
                callbacks: _lyricsPlayerCallbacks(ctrl),
                onHtmlThemeChanged: _applyLyricsHtmlTheme,
                visualizer: _lyrics.visualizerShown
                    // 换样式、动画设置（面板里改）、音画同步偏移、插画揭开当场生效，
                    // 暂停着也一样。
                    ? ListenableBuilder(
                        listenable: Listenable.merge(<Listenable?>[
                          ref.read(preferencesRepositoryProvider),
                          _lyricsVisualizerStyleChanges(
                            ref.read(preferencesRepositoryProvider),
                          ),
                          ctrl.delayMs,
                          _lyrics.illustrations,
                        ]),
                        builder: (BuildContext context, Widget? _) =>
                            _buildLyricsVisualizer(ctrl),
                      )
                    : null,
              );
            },
          ),
        ),
      ),
    );
  }

  /// 全屏歌词动画：与音乐歌词页同一个宿主、同一套样式，默认群唱（聊天气泡）。时间轴是当前
  /// 章的句子，说话人来自这本书的选角表（见 [buildAudiobookLyricTimeline]）。
  Widget _buildLyricsVisualizer(AudiobookPlayerController ctrl) {
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    final List<AudioCue> all = ctrl.allBookCuesSnapshot;
    final List<AudioCue> cues = all.isNotEmpty ? all : ctrl.chapterCuesSnapshot;
    int current = all.isEmpty ? ctrl.currentCueIdx : ctrl.lyricsCueAllBookIdx;
    if (current < 0 && all.isNotEmpty) current = ctrl.allBookCueIdxAtPosition;
    final EpubBook? book = _session.book;
    final AudiobookLyricTimeline built = _lyrics.visualizerTimelineFor(
      cues: cues,
      current: current < 0 ? 0 : current,
      chapterOf: _lyricsVisualizerChapterOf,
      textOf: book == null
          ? (AudioCue cue) => cue.text
          : _lyrics.cueTextResolverFor(book).textForCue,
      globalMsOf: ctrl.globalMsOfCue,
      positionOf: _lyricsBookPositionOfCue,
    );
    final LyricsIllustrationController? illustrations = _lyrics.illustrations;
    final MusicPreferences musicPrefs = MusicPreferences(prefs);
    final LyricVisualizerMode mode = _lyricsVisualizerMode(prefs);
    final Widget view = MusicLyricVisualizerView(
      key: const ValueKey<String>('audiobook_visualizer'),
      mode: mode,
      timeline: built.timeline,
      leadAgents: built.leadAgents,
      illustrations: built.illustrations,
      lockedIllustrations: <int>{
        for (final LyricVisualizerIllustration item in built.illustrations)
          if (illustrations?.isLocked(item.id) ?? true) item.id,
      },
      onOpenIllustration: _openVisualizerIllustration,
      agentImages: _lyrics.visualizerAvatars,
      agentMembers: built.agentMembers,
      lineMoods: built.lineMoods,
      contentFont: _lyrics.visualizerFont,
      clock: _ReaderLyricsClock(this),
      offsetMs: built.offsetMs(ctrl.delayMs.value),
      playing: ctrl.isPlaying,
      trackUid: widget.bookKey,
      tunings: musicPrefs.musicVisualizerTunings,
      fontScale: musicPrefs.musicVisualizerFontScale,
      intensity: LyricVisualizerIntensity.fromPref(
        musicPrefs.musicVisualizerIntensity,
      ),
      backgroundId: musicPrefs.musicVisualizerBackground,
      subtitle: LyricVisualizerSubtitleSettings(
        content: LyricVisualizerSubtitleContent.fromPref(
          musicPrefs.musicVisualizerSubtitleContent,
        ),
        hideTranslation: musicPrefs.musicVisualizerSubtitleHide,
        fontScale: musicPrefs.musicVisualizerSubtitleFontScale,
        font: LyricVisualizerSubtitleFont.fromPref(
          musicPrefs.musicVisualizerSubtitleFont,
        ),
      ),
      cover: musicCoverSourceOrNull(coverPath: _session.coverFilePath),
      title: book?.title,
      onExit: _backOutOfLyricsVisualizer,
      onLookup: (LyricVisualizerTextHit hit) => unawaited(
        _lookupInVisualizer(hit, cues[built.cueIndices[hit.timelineIndex]]),
      ),
      lookupLink: _lyrics.visualizerLookup,
      onOpenSettings: () =>
          unawaited(_openReaderPanel(_kReaderPanelVisualizer)),
      onSeek: (int ms) => unawaited(ctrl.seekGlobalMs(ms)),
    );
    // 群唱把插画发进聊天流；其余样式画面里没有放图的地方，走过插画时照歌词页弹插图卡。
    if (mode == LyricVisualizerMode.cappella) return view;
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final Size screen = MediaQuery.sizeOf(context);
    final double cardHeight = math.min(420, screen.height * 0.5);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        view,
        Positioned(
          left: 24 + safe.left,
          bottom: 24 + safe.bottom,
          child: LyricsIllustrationPopupCard(
            controller: illustrations,
            width: math.min(420, screen.width - 48),
            height: cardHeight,
            borderRadius: FushiM3eShape.cardRadius,
            onOpen: _openVisualizerIllustration,
          ),
        ),
      ],
    );
  }

  /// 动画里点插画看大图（未揭开的在大图页里点开遮罩）。
  void _openVisualizerIllustration(int index) =>
      unawaited(_openLyricsIllustrationViewer(index, returnToCover: false));

  /// 这句 cue 属于哪一章（动画按章开新的一段）；认不出为 null。
  int? _lyricsVisualizerChapterOf(AudioCue cue) {
    final SubtitleRematchFragment? at = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (at != null) return at.sectionIndex;
    final int? srt = _audioCues.srtChapterOf(cue.sentenceIndex);
    if (srt != null) return srt;
    final int chapter = _chapterIndexForCue(cue);
    return chapter < 0 ? null : chapter;
  }

  /// 进全屏歌词动画。选角表读不出时照常打开，只是不标名字。
  Future<void> _openLyricsVisualizer() async {
    if (!_lyrics.mode || _lyrics.visualizerShown) return;
    AudiobookSpeakerIndex? speakers;
    AudiobookAvatarsOf? avatarsOf;
    try {
      final TtsCastBundle bundle = await loadTtsCastBundle(
        appModel,
        widget.bookKey,
      );
      if (bundle.cast.lines.isNotEmpty || bundle.cast.cueLines.isNotEmpty) {
        speakers = AudiobookSpeakerIndex.of(bundle.cast);
      }
      final List<String> volumes = <String>[
        for (final TtsCastVolume v in await loadTtsCastVolumes(
          appModel,
          widget.bookKey,
          bundle.series,
        ))
          v.bookKey,
      ];
      final Directory dir = ttsCastAvatarDirFor(appModel);
      final Map<String, int> agents = audiobookAgentIndex(
        speakers?.speakers ?? const <String>[],
      );
      avatarsOf = (int section) => ttsCastAvatarImages(
        bundle.cast,
        dir,
        agents,
        book: widget.bookKey,
        section: section,
        volumes: volumes,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.visualizerCast', e, stack);
    }
    // 读选角表时可能已经退出页面：不再去加载字体。
    if (!mounted || !_lyrics.mode) return;
    final LyricVisualizerFont? font = await _lyricsVisualizerFont();
    if (!mounted || !_lyrics.mode) return;
    _exitCaret();
    if (isDictionaryShown) clearDictionaryResult();
    _rebuild(() => _lyrics.showVisualizer(speakers, avatarsOf, font));
  }

  /// 动画里歌词的字体：与正文、歌词页同一份（用户设的正文字体 → 按书的内容语言回退），
  /// 不跟界面字体——中文界面字体会把日文汉字画成中文字形。
  Future<LyricVisualizerFont?> _lyricsVisualizerFont() async {
    final String? language = _session.contentLanguage;
    final FontChainLanguage scope = FontChainLanguage.content(language);
    final List<String> families =
        await AppFontLoader.resolveAndLoadAll(<Map<String, dynamic>>[
          for (final Map<String, dynamic> font
              in ReaderFushiSource.readerSettings?.customFonts ??
                  const <Map<String, dynamic>>[])
            if (scope.admitsEntry(font)) font,
        ]);
    return LyricVisualizerFont.ofContent(
      languageTag: language,
      platform: defaultTargetPlatform,
      coverage: await SystemFontCatalog.ensureCoverage(),
      customFamilies: families,
    );
  }

  /// 全局矩形换算到页面坐标（查词弹窗的定位坐标系）。
  Rect _globalRectToPage(Rect global) {
    final RenderObject? stack = _pageStackKey.currentContext
        ?.findRenderObject();
    return stack is RenderBox && stack.attached
        ? MatrixUtils.transformRect(
            Matrix4.tryInvert(stack.getTransformTo(null)) ?? Matrix4.identity(),
            global,
          )
        : global;
  }

  /// 动画里点中的字：走歌词点词同一条链路（暂停、副屏、制卡句子与音频都照旧），只是命中的
  /// 句子和位置由动画给出，不经歌词 WebView。
  Future<void> _lookupInVisualizer(LyricVisualizerTextHit hit, AudioCue cue) {
    // 换词：上一个词的高亮先去掉，查到新词再标。
    _lyrics.visualizerLookup.markLookup(null);
    final Rect rect = _globalRectToPage(hit.globalRect);
    final int start =
        latinWordRangeAt(hit.text, hit.charIndex)?.start ?? hit.charIndex;
    return _handleTextSelected(
      ReaderSelectionData(
        text: hit.text.substring(start),
        sentence: hit.text,
        sentenceOffset: start,
        carriesLyricsCueContext: true,
        lyricsCueContext: <String, dynamic>{
          'textFragmentId': cue.textFragmentId,
        },
      ),
      visualizerTap: (
        cue: cue,
        pageRect: rect,
        timelineIndex: hit.timelineIndex,
        start: start,
      ),
    );
  }

  /// 动画里按 Esc：查词弹窗先逐层关，再退出动画（与 [resolveReaderBackStep] 同序）。
  void _backOutOfLyricsVisualizer() {
    if (isDictionaryShown) {
      _caretDismissTopPopup();
    } else {
      _closeLyricsVisualizer();
    }
  }

  void _closeLyricsVisualizer() {
    if (!_lyrics.visualizerShown) return;
    _rebuild(_lyrics.hideVisualizer);
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
  }

  /// 阅读器侧边栏里的「歌词动画」（[_kReaderPanelVisualizer]，只在动画开着时有）。样式参数
  /// 与音乐共用一份，选中的样式和随机开关单独记；只对音乐起作用的几行不列。
  Widget _buildLyricsVisualizerPanel() {
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    return MusicVisualizerPanel(
      omit: kMusicOnlyVisualizerItemIds,
      subtitle: _session.book?.title,
      headerActions: const <Widget>[ReaderSettingsSideButton()],
      style: MusicVisualizerStyleBinding(
        changes: _lyricsVisualizerStyleChanges(prefs),
        mode: () => _lyricsVisualizerMode(prefs),
        random: () => prefs.get(kAudiobookVisualizerRandomPref),
        setMode: (LyricVisualizerMode mode) =>
            prefs.set(kAudiobookVisualizerModePref, mode.prefValue),
        setRandom: (bool random) =>
            prefs.set(kAudiobookVisualizerRandomPref, random),
      ),
    );
  }

  /// 有声书这两个偏好走 [PreferencesRepository.set]，只通知单键监听者、不通知整仓。
  Listenable _lyricsVisualizerStyleChanges(PreferencesRepository prefs) =>
      Listenable.merge(<Listenable>[
        prefs.listenable(kAudiobookVisualizerModePref),
        prefs.listenable(kAudiobookVisualizerRandomPref),
      ]);

  /// 画面上用的样式：开了随机时按这本书挑。
  LyricVisualizerMode _lyricsVisualizerMode(PreferencesRepository prefs) =>
      prefs.get(kAudiobookVisualizerRandomPref)
      ? lyricVisualizerRandomModeFor(widget.bookKey)
      : LyricVisualizerMode.fromPref(prefs.get(kAudiobookVisualizerModePref));

  LyricsPlayerData _lyricsPlayerData(AudiobookPlayerController ctrl) {
    final String? coverPath = _session.coverFilePath;
    final ImageProvider? cover = coverPath == null
        ? null
        : FileImage(File(coverPath));
    return LyricsPlayerData(
      title: _session.book?.title ?? '',
      cover: cover,
      isPlaying: ctrl.isPlaying,
      // 查词临时暂停 + 关弹窗后恢复在途（播放器异步起播）都算「按住」：这期间覆盖层
      // 布局冻结（awLXfD49Ep / M8YDOqJ5Bm）。
      playbackHeldForLookup: _audiobook.playbackHeldForLookup,
      speed: ctrl.selectedSpeed,
      relistenSpeed: ctrl.relistenSpeed,
      lyricsMasked: ReaderFushiSource.instance.lyricsBlur,
      clock: _ReaderLyricsClock(this),
      // 跳转记录的 ↶ / ↷：覆盖层顶栏右侧最前（覆盖层本身就是常驻 chrome）。
      jumpActions: _jumpHistoryToolbarItems(),
      // 同一份跳转记录在全书音频时间轴上的刻度（与迷你播放条 / 有声书面板同源）。
      jumpMarks: _audioJumpMarks(),
      // 章名跟当前句走（正文停在进歌词时的章，不代表音频所在章）。
      chapterLabel: _session.book == null ? null : _currentChapterLabel(),
      statsTimerPaused: _studyClock.manualPause,
      illustrations: _lyrics.illustrations
        // 提示方式随设置面板实时生效（只影响之后的自动弹出，不通知监听者）。
        ?..autoOpenCard =
            ReaderFushiSource.instance.lyricsIllustrationCue ==
            LyricsIllustrationCue.popup,
      sidesMirrored: ReaderFushiSource.instance.lyricsPanelMirrored,
      controlsStyle: ReaderFushiSource.instance.lyricsControlsStyle,
      compactControlsExpanded:
          ReaderFushiSource.instance.lyricsControlsExpanded,
      wideControls: ReaderFushiSource.instance.lyricsControlLayoutFor(
        compact: false,
      ),
      compactControls: ReaderFushiSource.instance.lyricsControlLayoutFor(
        compact: true,
      ),
    );
  }

  LyricsPlayerCallbacks _lyricsPlayerCallbacks(AudiobookPlayerController ctrl) {
    return LyricsPlayerCallbacks(
      onClose: () => unawaited(_toggleLyricsMode()),
      // × 直接退书回书架：走显式退书漏斗（PopScope flush / closeMedia 照常），
      // 且不先关歌词层——这本书记住的歌词模式保持为真，重开仍是歌词模式
      // （BUG-785；反馈 QvYpZODImz）。
      onExitBook: () => unawaited(_exitReaderBook()),
      onPlayPause: () => unawaited(ctrl.togglePlayPause()),
      // 上一句 / 下一句走 skipToCue 漏斗：正文账本按「显式跳句」结算（BUG-1107），
      // 与底栏 / 快捷键同一语义——歌词层自己不碰统计。
      onPreviousCue: () => unawaited(ctrl.skipToPrevCue()),
      onNextCue: () => unawaited(ctrl.skipToNextCue()),
      // 重播当前句同样经 skipToCue 漏斗（playCueAndContinue），统计口径一致。
      onReplayCue: () => unawaited(ctrl.replayCurrentCue()),
      onSeek: (Duration target) =>
          unawaited(ctrl.seekGlobalMs(target.inMilliseconds)),
      onToggleMask: () => unawaited(_toggleLyricsMask()),
      onOpenStatistics: _openReadingStatistics,
      onSpeedChanged: (double speed) => unawaited(ctrl.setSpeed(speed)),
      onMore: (LyricsMenuAnchor anchor) =>
          unawaited(_showLyricsMoreMenu(anchor)),
      onTypography: (LyricsMenuAnchor anchor) =>
          unawaited(_showLyricsTypographyPanel(anchor)),
      // ±10 秒与有声书侧栏同一条 seekRelative 漏斗。
      onSeekRelative: (int seconds) => unawaited(ctrl.seekRelative(seconds)),
      // 计时键：阅读器手动暂停旗（与顶栏计时键、快捷键 P 同一入口）。
      onToggleStatsTimer: _studyClock.toggleManualPause,
      onSpeedPanel: (LyricsMenuAnchor anchor) =>
          unawaited(_showLyricsSpeedPanel(ctrl, anchor)),
      onVolumePanel: (LyricsMenuAnchor anchor) =>
          unawaited(_showAudiobookVolume(ctrl, anchor.context)),
      // 音画同步面板：整本偏移，与设置 › 有声书「音画同步」同一个偏好（反馈
      // G5xYgLcp4p：不必离开歌词模式去设置调）。
      onAvSyncPanel: (LyricsMenuAnchor anchor) =>
          unawaited(_showLyricsAvSyncPanel(ctrl, anchor)),
      onOpenIllustration: (int index, {required bool returnToCover}) =>
          unawaited(
            _openLyricsIllustrationViewer(index, returnToCover: returnToCover),
          ),
      onSwapSides: () => unawaited(_toggleLyricsSides()),
      onCompactControlsExpandedChanged: (bool expanded) =>
          unawaited(_setLyricsControlsExpanded(expanded)),
      // 进度跳转：阅读器导航面板同一段「按字数跳转」（歌词模式落到那句音频）。
      onPositionJump: () => unawaited(_openLyricsPositionJump()),
      // 跳转记录面板（与顶栏 ↶ / ↷ 长按同一个）；还没有记录时键置灰。
      onOpenJumpHistory: _jumpHistory.isEmpty
          ? null
          : () => unawaited(_openJumpHistoryPanel()),
      // 导出当前字幕（反馈 iUtGmIlZiD：转录完直接听，播放页上要能导出字幕）。
      onExportSubtitle: _canExportLyricsSubtitle
          ? () => unawaited(_exportLyricsSubtitle(ctrl))
          : null,
      // 全屏歌词动画（聊天气泡等，与音乐同一套样式）。
      onOpenVisualizer: () => unawaited(_openLyricsVisualizer()),
      onTapBackground: () {
        if (isDictionaryShown) clearDictionaryResult();
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
      },
    );
  }

  /// Aa：歌词文字快捷面板（2026-10，用户：「歌词模式字体调节感觉还需要个入口」）。
  /// 字号写 `lyrics_font_size` 后走热更样式通道（[_updateLyricsStyleLive]，不重载
  /// 歌词页）；竖排写 `lyrics_vertical_writing` 后整页重建（[_loadLyricsPage]，排版
  /// 方向变了热更不够）；「更多歌词设置」打开阅读设置（歌词模式下首页即「歌词
  /// 模式」页）。面板从按钮自己的 context 弹，跟随歌词模式主题。
  ///
  /// 面板压着歌词页期间停表（BUG-2208，与阅读器的面板同一口径）。
  Future<void> _showLyricsTypographyPanel(LyricsMenuAnchor anchor) async {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    await _studyClock.whilePaused(
      () => showLyricsTypographyPanel(
        anchorContext: anchor.context,
        fontSize: src.lyricsFontSize,
        vertical: src.lyricsVerticalWriting,
        onFontSizeChanged: (double v) => unawaited(
          applyLyricsFontSize(
            value: v,
            write: src.setLyricsFontSize,
            applyLive: _updateLyricsStyleLive,
          ),
        ),
        onVerticalChanged: (bool v) => unawaited(
          applyLyricsVertical(
            value: v,
            write: src.setLyricsVerticalWriting,
            reload: _loadLyricsPage,
          ),
        ),
        onOpenMore: () =>
            unawaited(_showAppearanceSheet(initialSettingsTab: 'lyrics')),
      ),
    );
  }

  /// 倍速面板：页面弹（不是按钮自己弹），面板压着歌词页期间停表（BUG-2208，
  /// 与阅读器的面板同一口径）。面板从按钮 context 弹，跟随歌词模式主题。
  Future<void> _showLyricsSpeedPanel(
    AudiobookPlayerController ctrl,
    LyricsMenuAnchor anchor,
  ) async {
    if (!mounted || !anchor.context.mounted) return;
    await _studyClock.whilePaused(
      () => showLyricsSpeedPanel(
        anchorContext: anchor.context,
        speed: ctrl.selectedSpeed,
        onChanged: (double speed) => unawaited(ctrl.setSpeed(speed)),
      ),
    );
  }

  /// 音画同步面板（反馈 G5xYgLcp4p）：与普通阅读模式快捷设置同一个步进器，回调
  /// 同一个 [AudiobookPlayerController.setDelayMs]（夹取 + 立即重查高亮 + 写同一个
  /// 偏好，不另存），偏移即时作用于高亮 / 点句跳转 / 单句试听 / 上下句（BUG-4243
  /// 修好的那条路径）。只调整本偏移，不做逐行偏移（功能黑名单）。面板压着歌词页
  /// 期间停表（BUG-2208），从按钮 context 弹、跟随歌词模式主题。
  Future<void> _showLyricsAvSyncPanel(
    AudiobookPlayerController ctrl,
    LyricsMenuAnchor anchor,
  ) async {
    if (!mounted || !anchor.context.mounted) return;
    await _studyClock.whilePaused(
      () => showLyricsAvSyncPanel(
        anchorContext: anchor.context,
        delayMs: ctrl.delayMs,
        onChanged: ctrl.setDelayMs,
      ),
    );
  }

  /// 「进度跳转」键：打开导航面板并直达「按字数跳转」所在的搜索页（不另写一份
  /// 跳转 UI）。落地走 [_jumpToGlobalCharOffset]——歌词模式下换成音频定位。
  Future<void> _openLyricsPositionJump() async {
    await _openReaderPanel(
      _kReaderPanelNavigation,
      navLanding: _ReaderNavLanding.positionJump,
    );
  }

  /// 按钮布局编辑器（阅读设置「歌词模式」页的「按钮布局」入口）。写偏好后整页
  /// 重建，覆盖层按新布局重排，改动实时可见。
  Future<void> _showLyricsControlLayoutEditor() async {
    if (!mounted) return;
    final ReaderFushiSource src = ReaderFushiSource.instance;
    await _studyClock.whilePaused(
      () => showLyricsControlLayoutEditorSheet(
        context: context,
        read: (bool compact) => src.lyricsControlLayoutFor(compact: compact),
        write: (bool compact, LyricsControlLayout layout) async {
          await src.setLyricsControlLayoutFor(compact: compact, layout: layout);
          if (mounted) _rebuild(() {});
        },
      ),
    );
  }

  /// 布局「更多」区里的歌词按钮在 ⋯ 菜单里的那一项。需要锚点的面板（倍速 / Aa）
  /// 锚在 ⋯ 键上。当前形态下不渲染的按钮（窄屏的左右互换、没有退书回调时的
  /// 书籍模式）返回 null，与覆盖层上的判据一致。
  ReaderHeaderAction? _lyricsControlMenuAction(
    LyricsControlItem item,
    AudiobookPlayerController ctrl,
    LyricsMenuAnchor anchor, {
    required bool wide,
  }) {
    final IconData icon = lyricsControlItemIcon(item);
    final String label = lyricsControlItemLabel(item);
    switch (item) {
      case LyricsControlItem.speed:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_showLyricsSpeedPanel(ctrl, anchor)),
        );
      case LyricsControlItem.studyTimer:
        final bool paused = _studyClock.manualPause;
        return ReaderHeaderAction(
          icon: paused ? FushiIcons.timerOff : FushiIcons.timer,
          label: paused
              ? t.reader_stats_clock_resume
              : t.reader_stats_clock_pause,
          onPressed: _studyClock.toggleManualPause,
        );
      case LyricsControlItem.replayCue:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(ctrl.replayCurrentCue()),
        );
      case LyricsControlItem.mask:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_toggleLyricsMask()),
        );
      case LyricsControlItem.typography:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_showLyricsTypographyPanel(anchor)),
        );
      case LyricsControlItem.statistics:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: _openReadingStatistics,
        );
      case LyricsControlItem.bookMode:
        // 窄屏顶栏 × 前固定摆着「书籍模式」，菜单里不再重复。
        if (!wide) return null;
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_toggleLyricsMode()),
        );
      case LyricsControlItem.swapSides:
        if (!wide) return null;
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_toggleLyricsSides()),
        );
      case LyricsControlItem.positionJump:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_openLyricsPositionJump()),
        );
      case LyricsControlItem.jumpHistory:
        // 还没有跳转记录：菜单项照常列出、置灰。
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: _jumpHistory.isEmpty
              ? null
              : () => unawaited(_openJumpHistoryPanel()),
        );
      case LyricsControlItem.volume:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () =>
              unawaited(_showAudiobookVolume(ctrl, anchor.context)),
        );
      case LyricsControlItem.avSync:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_showLyricsAvSyncPanel(ctrl, anchor)),
        );
      case LyricsControlItem.exportSubtitle:
        if (!_canExportLyricsSubtitle) return null;
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_exportLyricsSubtitle(ctrl)),
        );
      case LyricsControlItem.visualizer:
        return ReaderHeaderAction(
          icon: icon,
          label: label,
          onPressed: () => unawaited(_openLyricsVisualizer()),
        );
    }
  }

  /// 歌词模式能否「导出当前字幕」：TTS 朗读的 cue 只在会话内存里、没有对应的音频
  /// 文件可配，不给这个入口。
  bool get _canExportLyricsSubtitle => _audioCues.ttsCues == null;

  /// 导出当前字幕（反馈 iUtGmIlZiD）：播放器手上的整本 cue 写成单时间轴 SRT，桌面
  /// 存盘、移动端分享。保存框 / 分享面板压着歌词页期间停表（BUG-2208 同一口径）。
  Future<void> _exportLyricsSubtitle(AudiobookPlayerController ctrl) async {
    final List<AudioCue> cues = List<AudioCue>.of(ctrl.allBookCuesSnapshot);
    final List<String> audioPaths = <String>[
      for (final File f in ctrl.audioFiles) f.path,
    ];
    await _studyClock.whilePaused(
      () => runAudiobookSubtitleExport(
        editorContext: context,
        cues: cues,
        audioPaths: audioPaths,
        title: _session.book?.title ?? '',
      ),
    );
  }

  /// 歌词模式按钮的快捷键执行体（[ShortcutAction.audiobookReplaySentence] 等，
  /// 由 `_executeShortcutAction` 派发）。与覆盖层按钮同一漏斗：重播 / ±10 秒 /
  /// 倍速经播放控制器，遮罩写同一个偏好；倍速按面板同一档（0.05×）步进 0.1×。
  void _runLyricsShortcut(
    ShortcutAction action,
    AudiobookPlayerController ctrl,
  ) {
    switch (action) {
      case ShortcutAction.audiobookReplaySentence:
        unawaited(ctrl.replayCurrentCue());
      case ShortcutAction.audiobookSeekBackward:
        unawaited(ctrl.seekRelative(-10));
      case ShortcutAction.audiobookSeekForward:
        unawaited(ctrl.seekRelative(10));
      case ShortcutAction.audiobookSpeedUp:
        unawaited(
          ctrl.setSpeed(AudiobookSpeedSlider.snap(ctrl.selectedSpeed + 0.1)),
        );
      case ShortcutAction.audiobookSpeedDown:
        unawaited(
          ctrl.setSpeed(AudiobookSpeedSlider.snap(ctrl.selectedSpeed - 0.1)),
        );
      case ShortcutAction.audiobookToggleLyricsMode:
        unawaited(_toggleLyricsMode());
      case ShortcutAction.audiobookToggleLyricsMask:
        unawaited(_toggleLyricsMask());
      default:
        break;
    }
  }

  /// 宽屏左右整块互换（偏好 `lyrics_panel_mirrored`）。只换覆盖层布局：歌词
  /// WebView 在 Stack 里的位置不变、只换矩形，不重建平台视图、不重载歌词页。
  Future<void> _toggleLyricsSides() async {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    await src.setLyricsPanelMirrored(!src.lyricsPanelMirrored);
    if (mounted) _rebuild(() {});
  }

  /// 新版窄屏播放卡展开 / 收起（偏好 `lyrics_controls_expanded`，记住上次状态）。
  /// 只换覆盖层布局：歌词 WebView 仍是同一个孩子、只换矩形。
  Future<void> _setLyricsControlsExpanded(bool expanded) async {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    if (src.lyricsControlsExpanded == expanded) return;
    await src.setLyricsControlsExpanded(expanded);
    if (mounted) _rebuild(() {});
  }

  /// 👁：歌词遮罩（听力沉浸模糊，设置项 `lyrics_blur`）。与设置面板同一个偏好。
  Future<void> _toggleLyricsMask() async {
    final ReaderFushiSource src = ReaderFushiSource.instance;
    await src.setLyricsBlur(!src.lyricsBlur);
    if (!mounted) return;
    await _updateLyricsStyleLive();
    if (mounted) _rebuild(() {});
  }

  /// ⋯：阅读器顶栏 / 底栏的完整操作（目录、设置、有声书面板、统计、跟随、全屏…）。
  /// 覆盖层自己只放播放控件，其余能力一律复用 [_readerControlAction]——与顶栏
  /// 按钮同一个真相源，歌词模式不丢任何入口。
  ///
  /// 菜单从按钮自己的 context 弹（[LyricsMenuAnchor.context]）：歌词模式整棵
  /// 子树换了封面取色主题，页面 context 在它之外，从页面弹会是全局表面色。
  Future<void> _showLyricsMoreMenu(LyricsMenuAnchor menuAnchor) async {
    final Rect anchor = menuAnchor.rect;
    final BuildContext menuContext = menuAnchor.context;
    // 布局「更多」区的歌词按钮排在前面，其后是阅读器的完整操作。
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    final bool wide = lyricsPlayerIsWide(MediaQuery.sizeOf(menuContext));
    final List<ReaderHeaderAction> actions = <ReaderHeaderAction>[
      // 新版宽屏右岛放不下、收进 ⋯ 的按钮排最前（顺序 = 岛上的显示顺序）。
      if (ctrl != null)
        for (final LyricsControlItem item in menuAnchor.collapsedItems)
          ?_lyricsControlMenuAction(item, ctrl, menuAnchor, wide: wide),
      if (ctrl != null)
        for (final LyricsControlItem item
            in ReaderFushiSource.instance
                .lyricsControlLayoutFor(compact: !wide)
                .itemsIn(LyricsControlSlot.overflow))
          ?_lyricsControlMenuAction(item, ctrl, menuAnchor, wide: wide),
      if (ctrl != null && ctrl.totalDuration > Duration.zero)
        ReaderHeaderAction(
          icon: FushiIcons.schedule,
          label: t.audiobook_jump_time,
          onPressed: () => unawaited(showAudiobookTimeJump(context, ctrl)),
        ),
      if (ctrl != null &&
          (ctrl.allBookCuesSnapshot.isNotEmpty || ctrl.chapterCueCount > 0))
        ReaderHeaderAction(
          icon: FushiIcons.subtitles,
          label: t.video_subtitle_list,
          onPressed: () => unawaited(_openAudiobookCues()),
        ),
      // 「跳转记录」是布局里的一颗歌词按钮（[LyricsControlItem.jumpHistory]，出厂
      // 在「更多」），不再另外追加，免得 ⋯ 里出现两条。
      for (final ReaderControlItem item in lyricsOverlayMenuItems(
        relativeSeekOnScreen: menuAnchor.relativeSeekOnScreen,
      ))
        if (_shouldRenderReaderControl(item)) _readerControlAction(item),
    ];
    if (actions.isEmpty || !mounted || !menuContext.mounted) return;
    final ReaderHeaderAction? choice = await showFushiMenu<ReaderHeaderAction>(
      context: menuContext,
      // [anchor] 是窗口坐标矩形；换算到菜单路由的 Overlay 由 showFushiMenu 做。
      positionBuilder: fushiMenuGlobalRectPosition(anchor),
      items: <PopupMenuEntry<ReaderHeaderAction>>[
        for (final ReaderHeaderAction action in actions)
          PopupMenuItem<ReaderHeaderAction>(
            value: action,
            enabled: action.onPressed != null,
            child: Row(
              children: <Widget>[
                FushiIcon(action.icon, size: 20),
                const SizedBox(width: 12),
                Flexible(child: Text(action.label)),
              ],
            ),
          ),
      ],
    );
    choice?.onPressed?.call();
  }

  /// 覆盖层外观给出的歌词 HTML 主题（设计系统切换 / 封面取色到达）。
  void _applyLyricsHtmlTheme(LyricsHtmlTheme theme) {
    if (!_lyrics.adoptHtmlTheme(theme)) return;
    final InAppWebViewController? lyrics = _lyrics.controller;
    if (lyrics == null || !_lyrics.pageReady) return;
    _evalLyrics(
      lyrics,
      LyricsModeHtml.applyThemeInvocation(
        theme,
        textColorOverride: _lyricsCustomTextColor(),
        currentColorOverride: _lyricsCustomHighlightColor(),
        sweep: ReaderFushiSource.instance.lyricsSweep,
      ),
      'applyTheme',
    );
  }

  /// 歌词层此刻是否「跟随播放」：「跟随音频」开着、JS 不在手动浏览态、焦点环不在
  /// 歌词上（焦点环激活时 setCue 不滚，视口归焦点环）。不跟随时窗口归用户视口管——
  /// 锚点是视口中线句，播放推进不滑窗口、播放句走出窗口也不重载（重载会把视口拽回
  /// 播放句）。
  bool _lyricsFollowsPlayback(AudiobookPlayerController controller) =>
      controller.followAudio.value &&
      !_lyrics.jsBrowsing &&
      _caretSurface != CaretSurface.lyrics;

  /// 歌词滑动窗口：往 [forward] 方向原地补装至多 [kLyricsWindowChunk] 句（JS
  /// `__lyricsSpliceCues`，不重载文档），同时从另一端卸掉离 [anchor]（整书下标）超过
  /// [kLyricsWindowKeep] 的句子，窗口常驻不超过 [kLyricsModeMaxInitialCues]（计算见
  /// [planLyricsWindowSlide]）。[anchor]：跟随播放时是播放句，手动浏览时是视口中线句。
  /// 触发：播放走近边缘（[_syncLyricsOverlayCue]，只在跟随时）或窗口首 / 末句进入视口
  /// 外扩一屏（JS `onLyricsEdge`）。整书 cue 换了（重新对齐）时退回整页重载。
  ///
  /// 返回 false = 这次什么也没下发（JS 的同向补装请求要由调用方复位）。
  bool _slideLyricsWindow({required bool forward, required int anchor}) {
    final InAppWebViewController? lyrics = _lyrics.controller;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (lyrics == null ||
        ctrl == null ||
        !_lyrics.pageReady ||
        !_lyrics.cueWindowUsesAllBookCues ||
        _lyrics.cueList.isEmpty) {
      return false;
    }
    final List<AudioCue> all = ctrl.allBookCuesSnapshot;
    final int start = _lyrics.cueIndexOffset;
    final int end = start + _lyrics.cueList.length;
    if (!lyricsWindowIsSliceOf<AudioCue>(
      window: _lyrics.cueList,
      offset: start,
      source: all,
    )) {
      unawaited(_loadLyricsPage());
      return true;
    }
    final LyricsWindowSlide? plan = planLyricsWindowSlide(
      total: all.length,
      start: start,
      end: end,
      forward: forward,
      anchor: anchor,
    );
    if (plan == null) return false;
    final int newStart = plan.loadStart;
    final int newEnd = plan.loadEnd;
    final int trimHead = plan.trimHead;
    final int trimTail = plan.trimTail;
    final String rows = forward
        ? LyricsModeHtml.cueRowsHtml(
            cues: all.sublist(end, newEnd),
            book: _session.book,
            before: all[end - 1],
          )
        : LyricsModeHtml.cueRowsHtml(
            cues: all.sublist(newStart, start),
            book: _session.book,
            after: all[start],
          );
    final int keptStart = newStart + trimHead;
    final int keptEnd = newEnd - trimTail;
    _lyrics.adoptSlice(all.sublist(keptStart, keptEnd), keptStart);
    final String prepend = jsonEncode(forward ? '' : rows);
    final String append = jsonEncode(forward ? rows : '');
    _evalLyrics(
      lyrics,
      'if(window.__lyricsSpliceCues)window.__lyricsSpliceCues('
          '$prepend,$append,$trimHead,$trimTail,'
          '${keptStart > 0},${keptEnd < all.length});',
      'spliceCues',
    );
    // 新进来的句子按收藏重新标一遍。
    unawaited(_applyLyricsFavorites());
    return true;
  }

  /// 歌词 WebView 上的 fire-and-forget 求值：半销毁 WebView 抛的异常就地记录，
  /// 不逃出当前 zone（与 `_selectTextAt` 同款兜底）。
  void _evalLyrics(InAppWebViewController lyrics, String source, String tag) {
    unawaited(
      lyrics.evaluateJavascript(source: source).catchError((
        Object e,
        StackTrace s,
      ) {
        ErrorLogService.instance.log('ReaderFushi.lyrics.$tag', e, s);
        return null;
      }),
    );
  }

  /// cue 推进 / 播放态翻转 / seek 时同步歌词层：当前行高亮、（跟随开着时）滚动、
  /// 逐字扫过进度。只碰歌词 WebView，不碰正文、不碰统计。
  void _syncLyricsOverlayCue(
    AudiobookPlayerController controller, {
    required bool forceReveal,
  }) {
    final InAppWebViewController? lyrics = _lyrics.controller;
    if (lyrics == null || !_lyrics.pageReady) return;
    // 正文按章跟随，控制器的 currentCue 是章内 cue；整书下标先按身份映射，映射
    // 不到（跨章过渡的瞬间）再按播放位置在整书 cue 里解析——歌词列表是整书的。
    // 没有整书 cue 的书，歌词列表就是装载时那一章的 cue；正文跨章后控制器换了章
    // cue 列表，歌词跟着重开（否则下标指向的是另一章的句子）。
    if (!_lyrics.cueWindowUsesAllBookCues &&
        controller.chapterCuesSnapshot.isNotEmpty &&
        !identical(controller.chapterCuesSnapshot, _lyrics.cueList)) {
      unawaited(_loadLyricsPage());
      return;
    }
    // 整书 cue 窗口：已装的那段必须仍是控制器**当前**整书 cue 的同一段（元素身份）。
    // reader 每装一章都重灌整书 cue（`_prepareAudiobookBridge`），歌词模式下正文跟着
    // 音频跨章——元素没换 → 窗口照常用，跨章不重载（BUG-4202，旧码装章后无条件整页
    // 重载）；元素换了（重新对齐 / SRT 重建）→ 窗口下标已对不上，先重载，不下发错位
    // 的 setCue。
    if (_lyrics.cueWindowUsesAllBookCues &&
        !lyricsWindowIsSliceOf<AudioCue>(
          window: _lyrics.cueList,
          offset: _lyrics.cueIndexOffset,
          source: controller.allBookCuesSnapshot,
        )) {
      unawaited(_loadLyricsPage());
      return;
    }
    int sourceIdx;
    if (_lyrics.cueWindowUsesAllBookCues) {
      // BUG-3777 R1：播放所在句——跨章过渡期间（后台正文 WebView 被节流、跨章迟迟
      // 完不成）正文跟随句冻结，歌词层照样跟着声音走。
      sourceIdx = controller.lyricsCueAllBookIdx;
    } else {
      sourceIdx = controller.currentCueIdx;
    }
    // 播放态与当前行解耦：下面每条不重载的出口都经 LyricsModeHtml.overlaySyncScript
    // 下发它（BUG-4007 R2），JS 的暂停样式与「浏览 4 秒回到跟随」计时才不会脱节。
    final bool playing = controller.isPlaying;
    // BUG-767: sourceIdx < 0 = 当前 cue 暂不可解析（cue 间隙 / 尚未匹配）。此时保位
    // 不跳、绝不重载（旧码在此重开歌词页 → 无限重载、高亮恒回第一句）。
    if (sourceIdx < 0) {
      _evalLyrics(
        lyrics,
        LyricsModeHtml.overlaySyncScript(playing: playing),
        'setCue',
      );
      return;
    }
    // forceReveal = 显式回到当前句（跟随开关 snap / 字幕搜索跳转）：JS 的
    // __lyricsScrollToCue 会结束手动浏览态，窗口锚点同步回到播放句。
    if (forceReveal) _lyrics.jsBrowsing = false;
    final bool follows = forceReveal || _lyricsFollowsPlayback(controller);
    // 滑动窗口：跟随中播放走近窗口边缘就原地补装下一段（不重载、后面不留空白），
    // 锚点是播放句。手动浏览中窗口锚在用户视口（JS onLyricsEdge 驱动），这里不滑。
    if (_lyrics.cueWindowUsesAllBookCues && follows) {
      final int rel = sourceIdx - _lyrics.cueIndexOffset;
      if (rel >= 0 && rel < _lyrics.cueList.length) {
        if (_lyrics.cueList.length - rel <= kLyricsWindowEdgeMargin) {
          _slideLyricsWindow(forward: true, anchor: sourceIdx);
        } else if (rel < kLyricsWindowEdgeMargin) {
          _slideLyricsWindow(forward: false, anchor: sourceIdx);
        }
      }
    }
    final int idx = sourceIdx - _lyrics.cueIndexOffset;
    if (idx < 0 || idx >= _lyrics.cueList.length) {
      if (!_lyrics.cueWindowUsesAllBookCues) return;
      if (!follows) {
        // 手动浏览中播放句不在窗口里：只摘掉旧高亮，不重载（重载会把视口拽走）。
        // 回到跟随时（onLyricsBrowse(false) / forceReveal）再以播放句为锚重开。
        // 播放态照样下发：继续播放时 JS 起 4 秒回中计时、暂停时停掉它。
        _evalLyrics(
          lyrics,
          LyricsModeHtml.overlaySyncScript(playing: playing, clearCue: true),
          'setCue',
        );
        return;
      }
      // cue 真的移出已载窗口 → 重开窗口居中当前 cue（唯一合法的重载）。
      unawaited(_loadLyricsPage());
      return;
    }
    // followAudio OFF → scroll=false：只换当前行高亮、不自动滚（用户可自由滚动
    // 歌词）。forceReveal（切「跟随音频」ON 触发的 snap 回中）也放行滚动。
    final bool scroll = controller.followAudio.value || forceReveal;
    final AudioCue cue = _lyrics.cueList[idx];
    // 汇点：歌词行进度（显示）与插图按位置弹出。
    final int globalMs = controller.globalPosition.sinkMs;
    _observeLyricsIllustrations(cue, Duration(milliseconds: globalMs));
    final int rawDurMs = cue.endMs - cue.startMs;
    final int durMs = rawDurMs > 0 ? rawDurMs : 1;
    final int posMs =
        globalMs - controller.delayMs.value - controller.globalMsOfCue(cue);
    final double fraction = (posMs / durMs).clamp(0.0, 1.0);
    final double ratePerSec = playing
        ? controller.actualSpeed * 1000 / durMs
        : 0;
    _evalLyrics(
      lyrics,
      LyricsModeHtml.overlaySyncScript(
        playing: playing,
        cue: (
          index: idx,
          scroll: scroll,
          forceReveal: forceReveal,
          fraction: fraction,
          ratePerSec: ratePerSec,
          sentAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
      'setCue',
    );
  }

  /// BUG-3777 R2：回前台 / 歌词文档重新可见时按当前播放位置无条件重推歌词层快照
  /// （当前行 / 播放态 / 扫过进度）。不走正文的 reveal / 跨章门控——那些挡住的是
  /// 正文视口，歌词层是整书列表；滚不滚仍由 [_syncLyricsOverlayCue] 看跟随开关、
  /// JS 看浏览态。
  void _resyncLyricsOverlayToAudio() {
    if (!_lyrics.mode) return;
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (controller == null) return;
    _syncLyricsOverlayCue(controller, forceReveal: false);
  }

  // ── 歌词模式插图（2026-10-07）─────────────────────────────────────────
  //
  // 播放走过书中插图时，覆盖层封面位换成插图（横屏左栏 / 竖屏小封面）。判据见
  // lyrics_illustrations.dart：插图位置是 `EpubImageRef` 的（章, 章内学习单位
  // 偏移），播放位置是当前 cue 的 `fushi-cue://` 片段经 [_studyRangeForAudioFragment]
  // 映射出的同一把尺——与「退出歌词模式时把正文对齐到当前句」同一条映射。

  /// 进歌词模式时探测本书插图：解析每张图的磁盘文件、在 isolate 里读文件头拿像素
  /// 尺寸，经 [classifyLyricsIllustration] 筛掉封面、外字、章节装饰等小图，再按
  /// 当前播放位置定好「已听到」的基线（基线之前的插图不弹出）。
  Future<void> _prepareLyricsIllustrations() async {
    final int generation = _lyrics.beginIllustrationProbe();
    final OpenedEpubBook? opened = _session.opened;
    if (opened == null) return;
    final EpubBook book = opened.book;
    final String extractDir = opened.root.directory;
    final List<EpubImageRef> refs = await opened.images();
    if (!mounted ||
        !_lyrics.mode ||
        !_lyrics.isCurrentIllustrationProbe(generation)) {
      return;
    }
    final Map<String, String> pathByKey = <String, String>{};
    for (final EpubImageRef ref in refs) {
      final File? file = _readerImageFileForUrl(
        ReaderFushiSource.epubUrl(ref.src),
      );
      if (file != null) pathByKey[ref.revealKey] = file.path;
    }
    final String? coverPath = ReaderFushiSource.resolveCoverFilePath(
      extractDir: extractDir,
      coverPath: book.coverHref,
    );
    final Map<String, LyricsIllustrationFileProbe> probes =
        await computeWithRoots(
          probeLyricsIllustrationFiles,
          <String>{
            ...pathByKey.values,
            if (coverPath != null) coverPath,
          }.toList(),
        );
    if (!mounted ||
        !_lyrics.mode ||
        !_lyrics.isCurrentIllustrationProbe(generation)) {
      return;
    }
    final List<LyricsIllustration> items = selectLyricsIllustrations(
      refs: refs,
      pathByKey: pathByKey,
      probes: probes,
      coverPath: coverPath,
    ).items;
    if (items.isEmpty) return;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    final AudioCue? cue = ctrl == null ? null : _lyricsCurrentAudioCue(ctrl);
    final ReaderFushiSource src = ReaderFushiSource.instance;
    final LyricsIllustrationController illustrations =
        LyricsIllustrationController()
          // 竖排从右往左的书：插图翻页方向镜像（反馈 KhrrCkFteH）。
          ..rightToLeft = _isRtlReading
          ..autoOpenCard =
              src.lyricsIllustrationCue == LyricsIllustrationCue.popup
          // 没进停留的卡按「图片暂停」秒数展示后收起。
          ..imagePauseSec = (ctrl == null ? null : () => ctrl.imagePauseSec)
          // 未听到插图的揭开状态与阅读器同一份（插图册 / 正文打码）。
          ..onReveal = _markReaderImageRevealed
          ..load(
            items,
            position: cue == null ? null : _lyricsBookPositionOfCue(cue),
            // 汇点：插图表按位置标记已听到的插图。
            audioPosition: ctrl == null
                ? null
                : Duration(milliseconds: ctrl.globalPosition.sinkMs),
            revealed: _revealedImageKeys,
            blurImages: _settings?.blurImages ?? false,
          );
    _rebuild(() => _lyrics.adoptIllustrations(illustrations));
  }

  /// 播放器当前所在的 cue（整书 cue 优先，按播放位置解析；暂停重开时
  /// `currentCue` 可能还没被 tick 填充）。
  AudioCue? _lyricsCurrentAudioCue(AudiobookPlayerController ctrl) {
    final List<AudioCue> all = ctrl.allBookCuesSnapshot;
    final int index = ctrl.allBookCueIdxAtPosition;
    if (index >= 0 && index < all.length) return all[index];
    return ctrl.currentCue;
  }

  /// cue 在书中的位置（章 + 章内学习单位偏移）。有 `fushi-cue://` 片段的 cue 走
  /// 精确映射；只有章 href 的 cue 退到章首（只认得章首插图）；都没有为 null。
  /// 片段坐标映射不出来（失效坐标）也为 null——不能退到章首：那会把「已听到」
  /// 往回拽、收回正在显示的插图，下一句映射正常时又当成「刚走过」重新弹出。
  LyricsBookPosition? _lyricsBookPositionOfCue(AudioCue cue) {
    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (frag != null && frag.sectionIndex >= 0) {
      final StudyOffset? offset = _studyRangeForAudioFragment(frag)?.offset;
      if (offset == null) return null;
      return LyricsBookPosition(frag.sectionIndex, offset.value);
    }
    final int chapter = _chapterIndexForCue(cue);
    return chapter >= 0 ? LyricsBookPosition(chapter, 0) : null;
  }

  /// cue 推进时喂插图状态机（换图 / 收回都在状态机里判）。
  ///
  /// 「弹出停留」（偏好 `lyrics_illustration_cue` = popup，默认）：顺着播放新走过
  /// 插图时状态机已把插图卡弹出，这里再按「图片暂停」秒数（`imagePauseSec`，与正文
  /// 同一个设置、同一条 [AudiobookPlayerController.triggerImagePause] 原语）停留。
  /// 暂停态、拖进度 / ±10 秒、显式跳句经过插图都不停：只认「正在播、且两次观测
  /// 之间控制器没有登记过跳转（[AudiobookPlayerController.playbackJumpSerial]）」的
  /// 连续播放。同一张插图一次经过只停一次（状态机
  /// 只在新走过时报一次）。
  void _observeLyricsIllustrations(AudioCue cue, Duration audioPosition) {
    final LyricsIllustrationController? illustrations = _lyrics.illustrations;
    if (illustrations == null) return;
    final LyricsBookPosition? position = _lyricsBookPositionOfCue(cue);
    if (position == null) return;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    final ({int jumpSerial, int audioMs})? last = _lyrics
        .swapIllustrationObservation(
          ctrl == null
              ? null
              : (
                  jumpSerial: ctrl.playbackJumpSerial,
                  audioMs: audioPosition.inMilliseconds,
                ),
        );
    // 播放器可能在插图表装好之后才接上：弹卡前对齐「图片暂停」秒数的来源。
    illustrations.imagePauseSec = ctrl == null
        ? null
        : () => ctrl.imagePauseSec;
    final bool revealed = illustrations.observe(
      position,
      audioPosition: audioPosition,
    );
    if (!revealed || ctrl == null) return;
    if (ReaderFushiSource.instance.lyricsIllustrationCue !=
        LyricsIllustrationCue.popup) {
      return;
    }
    final bool continuous =
        last != null &&
        isContinuousLyricsPlayback(
          playing: ctrl.isPlaying,
          previousJumpSerial: last.jumpSerial,
          currentJumpSerial: ctrl.playbackJumpSerial,
          audioDeltaMs: audioPosition.inMilliseconds - last.audioMs,
        );
    if (!continuous) return;
    _lyrics.beginIllustrationStay(ctrl, illustrations);
  }

  /// 插图大图浏览（可缩放，看清印在插图上的文字）。音频照常播放；阅读计时与正文
  /// 态看大图一致（2026-10-25 用户：歌词模式计时要与阅读器行为一致）——大图是整页
  /// 路由，盖住阅读器期间经 [studyCoverTracker] 停表，关掉续表。
  Future<void> _openLyricsIllustrationViewer(
    int index, {
    required bool returnToCover,
  }) async {
    final LyricsIllustrationController? illustrations = _lyrics.illustrations;
    if (illustrations == null || !mounted) return;
    await showLyricsIllustrationViewer(
      context,
      controller: illustrations,
      index: index,
      returnToCover: returnToCover,
    );
  }

  /// 歌词文档就绪（`onLyricsReady` 桥 / onLoadStop 二选一，幂等 finalize 之后）。
  /// 正文与歌词是两个 WebView，歌词就绪与正文就绪互不相干——这里**不**碰
  /// `_readerContentReady`。时钟在进歌词之前已由正文就绪建好（歌词模式只在正文
  /// 就绪后进入，见 `_lyrics.pendingRestore`），这里不另建。
  Future<void> _onLyricsDocumentReady(
    InAppWebViewController controller, {
    required int generation,
  }) async {
    bool currentLyricsLoad() =>
        mounted &&
        _lyrics.mode &&
        _lyrics.isCurrentLoad(generation) &&
        identical(controller, _lyrics.controller);
    if (!currentLyricsLoad()) return;
    _rebuild(_lyrics.markPageReady);
    // 新文档的弹窗键开关按当前可见性补推（[readerPopupKeyBridgeTokens]）。
    _popupKeySync.documentReady();
    // 首次进入歌词模式的提示对话框：挂在歌词文档真正就绪的这一刻消费一次性旗。
    if (_lyrics.takeHintOnReady()) _showLyricsModeHintIfNeeded();
    // 动画开关（系统「减弱动态效果」/ 墨水屏，判据唯一来源 fushiMotionEnabled）：
    // 弹簧滚动改为直接落位。
    final bool reduceMotion = !fushiMotionEnabled(context);
    final LyricsHtmlTheme? theme = _lyrics.htmlTheme;
    await controller.evaluateJavascript(
      source:
          'window.__lyricsReduceMotion = $reduceMotion;'
          "document.body.classList.toggle('ly-reduce', $reduceMotion);"
          '${theme == null ? '' : LyricsModeHtml.applyThemeInvocation(theme, textColorOverride: _lyricsCustomTextColor(), currentColorOverride: _lyricsCustomHighlightColor(), sweep: ReaderFushiSource.instance.lyricsSweep)}',
    );
    if (!currentLyricsLoad()) return;
    // 注入歌词专用行级 caret（键盘/手柄逐词查词），镜像 reader 的 fushiCaret 注入。
    // 文档刚加载，caret inactive；surface 在 _enterCaret 成功时才置 lyrics。
    await controller.evaluateJavascript(
      source: ReaderLyricsCaretScripts.source(),
    );
    if (!currentLyricsLoad()) return;
    await controller.evaluateJavascript(
      source: ReaderLyricsCaretScripts.initInvocation(
        color: _caretRingColorCss(),
        insetTop: 0,
        insetBottom: 0,
      ),
    );
    if (!currentLyricsLoad()) return;
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (ctrl != null) _syncLyricsOverlayCue(ctrl, forceReveal: false);
    await _applyLyricsFavorites();
    if (!currentLyricsLoad()) return;
    // BUG-844: 歌词是独立文档，纯悬停查词开关要在就绪时同步进新文档。
    await _applyHoverAutoLookupLive();
    _lyricsHover.documentReady();
  }

  /// 歌词 WebView（透明底，盖在设计系统画的背景上）。JS 桥只挂歌词文档用得到的：
  /// 选词查词 / 拖选菜单 / 悬停查词 / 点空白 / 中键与点行跳句 / 就绪。
  Widget _buildLyricsWebView() {
    final Widget webView = InAppWebView(
      key: const ValueKey<String>('fushi_lyrics_webview'),
      contextMenu: ContextMenu(
        settings: ContextMenuSettings(hideDefaultSystemContextMenuItems: true),
        menuItems: const <ContextMenuItem>[],
      ),
      initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
        UserScript(
          source:
              'window.onerror=function(m,s,l,c,e){console.error("__FUSHI_JS_ERROR__ "+m+" at "+s+":"+l+":"+c);return false;};',
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
        WebViewMenuDismissBridge.userScript,
      ]),
      initialSettings: InAppWebViewSettings(
        // 透明底：Apple 的模糊封面 / MD3 的动态取色渐变从歌词后面透出来。
        transparentBackground: true,
        disableContextMenu: isWindowsPlatform,
        // BUG-2607 同款：iOS 关原生文本交互，app 自绘选区不受影响。
        isTextInteractionEnabled: !isIOSPlatform,
        // BUG-3356 同款：WKWebView 边缘横滑默认是 WebView 历史前进 / 后退，歌词文档
        // 每次重载都 loadData，侧滑会退回旧文档。
        allowsBackForwardNavigationGestures: false,
        verticalScrollBarEnabled: false,
        horizontalScrollBarEnabled: false,
        overScrollMode: OverScrollMode.NEVER,
        disallowOverScroll: true,
        databaseEnabled: false,
        domStorageEnabled: false,
        // 歌词文档用正文同一份自定义字体（fushi.local 资源），拦截通道与正文一致。
        resourceCustomSchemes: webViewUsesCustomSchemeTransport
            ? <String>[ReaderFushiSource.kResourceScheme]
            : const <String>[],
        useShouldInterceptRequest: !webViewUsesCustomSchemeTransport,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
        useShouldOverrideUrlLoading: true,
      ),
      onWebViewCreated: (InAppWebViewController controller) {
        // 停放中创建完成（进入后立刻退出 / 停放时 renderer 死亡换代）也记下：实例
        // 复用（BUG-3913），下次进入由 _toggleLyricsMode 装载文档。
        _lyrics.attachWebView(controller);
        notifyPopupBodyWebViewChanged();
        unawaited(_loadLyricsPage());
      },
      shouldInterceptRequest:
          (InAppWebViewController controller, WebResourceRequest request) =>
              _interceptRequest(request.url),
      onLoadResourceWithCustomScheme:
          (InAppWebViewController controller, WebResourceRequest request) =>
              _loadResourceWithCustomScheme(request),
      shouldOverrideUrlLoading:
          (InAppWebViewController controller, NavigationAction action) async {
            final String url = action.request.url?.toString() ?? '';
            return _lyrics.isCurrentDocumentUrl(url)
                ? NavigationActionPolicy.ALLOW
                : NavigationActionPolicy.CANCEL;
          },
      onLoadStop: (InAppWebViewController controller, WebUri? url) async {
        await _finalizeLyricsDocumentIfReady(
          controller,
          generation: _lyrics.loadGeneration,
        );
      },
      onReceivedError:
          (
            InAppWebViewController controller,
            WebResourceRequest request,
            WebResourceError error,
          ) {
            if (!(request.isForMainFrame ?? false)) return;
            _lyrics.noteDocumentLoadFailed(request.url.toString());
          },
      onConsoleMessage:
          (InAppWebViewController controller, ConsoleMessage msg) =>
              debugPrint('[LyricsWebView] ${msg.message}'),
      // 非 null 本身就是救命动作（Android renderer 被回收时不传 = 连坐杀 app；
      // WKWebView 内容进程被 jetsam 不接 = 永久白屏）。处置见
      // [_lyrics.deathGuard]：歌词文档无状态，换代重建后由
      // onWebViewCreated 重新装载。
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(_lyrics.deathGuard.handleWebContentTerminated()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(
                _lyrics.deathGuard.handleDeath(
                  didCrash: detail.didCrash,
                  rendererPriorityAtExit: detail.rendererPriorityAtExit,
                ),
              ),
    );
    // 文档就绪前保持透明（WebView 首帧是白底，Windows fork 不完全尊重
    // transparentBackground），就绪后淡入。
    final Widget faded = AnimatedOpacity(
      opacity: _lyrics.pageReady ? 1 : 0,
      duration: fushiMotionDuration(context, FushiMotion.short),
      // renderer 死亡后换代重建（[_lyrics.deathGuard.rebuildKey]），挂在
      // WebView 之上，不动 `fushi_lyrics_webview` 这个 finder 锚点。
      child: KeyedSubtree(
        key: _lyrics.deathGuard.rebuildKey,
        child: PageBodySurface(child: webView),
      ),
    );
    // 与正文同款：宿主腿悬停查词平台（macOS）紧包 MouseRegion。
    final Widget keyed = KeyedSubtree(
      key: _lyrics.webViewKey,
      child: hostOwnsWebViewHoverLookup
          ? MouseRegion(
              opaque: false,
              onEnter: _handleWebViewHostHoverEnter,
              onHover: _handleWebViewHostHover,
              onExit: _handleWebViewHostHoverExit,
              child: faded,
            )
          : WebViewHoverPresence(tracker: _lyricsHover, child: faded),
    );
    // Windows 文字选区右键（查词 / 复制 / 收藏 / 导出片段）：与正文同一个菜单，
    // 选区读 [_surfaceController]。
    if (!isWindowsPlatform) return keyed;
    return ContextMenuTrigger(
      onInvoke: (Offset position) => _showReaderTextContextMenu(position),
      surface: ShortcutSurface.reader,
      child: keyed,
    );
  }

  // ── Floating Lyric ─────────────────────────────────────────────────
  //
  // TODO-291 阶段2：悬浮窗 / 媒体通知的「拉起 + cue 同步 + 控制流订阅」已上移到进程级
  // [AudiobookSession]，让退出书籍后仍能后台听书 + 悬浮刷字。reader 这里只保留：
  // ① reader 主题样式 [_readerFloatingLyricStyle]（attach 期通过 session.installReaderSurfaces
  //    注入，使悬浮窗用 reader 当前书的深色/竖排主题）；
  // ② 桌面悬浮窗点词路由 [_lookupFromFloatingLyric]（attach 期注入，路由进 reader 弹窗）；
  // ③ 设置开关 [_toggleFloatingLyric] / [_toggleMediaNotification]（薄壳，委托 session）。

  /// reader 主题悬浮窗样式（attach 期注入 session）。M3E 配色取阅读器当前明暗下的
  /// app 主题（context-free：`appModel.themeNotifier.theme` / `darkTheme`，不碰 State.context），
  /// 设置快照与 app 级构造点共用同一份（[buildFloatingLyricStyle]）。
  FloatingLyricStyle _readerFloatingLyricStyle({double? fontSize}) {
    return buildFloatingLyricStyle(
      theme: _isReaderThemeDark
          ? appModel.themeNotifier.darkTheme
          : appModel.themeNotifier.theme,
      settings: appModel.audiobookHost.floatingLyricStyleSettings(
        fontSize: fontSize,
      ),
    );
  }

  /// 设置 / 通知 custom action 翻转悬浮窗。委托 [AudiobookSessionHost.toggleFloatingLyricFromControls]
  /// （session 拉起/隐藏 + 偏好读写），失败时按平台显示提示。
  Future<bool> _toggleFloatingLyric() async {
    final bool wasOn = appModel.prefsRepo.showFloatingLyric;
    final bool ok = await appModel.audiobookHost
        .toggleFloatingLyricFromControls();
    if (!ok) {
      // Android needs the OS "draw over other apps" permission, so its
      // failure is a permission prompt; ColorOS OEMs (OPPO / realme /
      // OnePlus) may refuse to grant it outright, so they get workaround
      // guidance instead (TODO-1227). The desktop strip is a runner-owned
      // window with no such permission, so a failure there means window
      // creation failed — show the generic hint instead of a false
      // permission message.
      final String? maker = Platform.isAndroid
          ? await appModel.platformServices.deviceInfo.manufacturer
          : null;
      if (mounted) {
        final String hint = floatingLyricFailureHint(
          isAndroid: Platform.isAndroid,
          manufacturer: maker,
        );
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(
            content: Text(hint),
            duration: const Duration(seconds: 4),
          ),
        );
      }
      return false;
    }
    if (mounted) _rebuild(() {});
    // 刚开启：让悬浮窗用 reader 主题样式（session 默认已是 app 级；attach 期 install 过
    // reader 样式，但若 toggle 在 attach 之前发生则补一次）。
    if (!wasOn) {
      await appModel.audiobookHost.audiobookSession.applyFloatingLyricStyle();
    }
    return true;
  }

  /// Routes a tap on the desktop floating-lyric strip. TODO-872：Windows 上
  /// **优先**弹 867 app 外全局查词覆盖窗（[tryFloatingLyricGlobalLookup] →
  /// [GlobalLookupController.lookupText]，与全局热键同款 NOACTIVATE、跟光标的
  /// 卡片）——主窗被最小化/遮挡着听书时结果也看得见。覆盖窗不可用（控制器未
  /// start / 非 Windows 桌面）才回落下方原 **clipboard lookup pipeline**
  /// (TODO-376). The strip is a separate native always-on-top
  /// window with no DOM selection, so we segment the tapped word
  /// ([floatingLyricSearchTerm] via [Language.wordFromIndex], the same extractor
  /// the Android popup uses) and hand it to [DesktopLookupService.triggerLookup]
  /// — the exact same outlet the desktop clipboard-watch / global-hotkey lookup
  /// uses. Per the user's decision ("复用剪贴板查词那套逻辑"), the result is shown
  /// in the main window's dictionary tab instead of an in-app popup rendered at
  /// the reader's screen centre, and [bringPendingLookupToFront] surfaces the
  /// main window (it is a no-op when already focused — TODO-341).
  ///
  /// On Android the overlay launches `PopupDictFlutterActivity` itself, so this
  /// handler is only exercised by the desktop back-end; on non-desktop hosts it
  /// is a no-op. It also no-ops when no usable word can be segmented.
  ///
  /// 排队 → 唤前台 → 请求首页切到查词 tab。切 tab 让 [HomeDictionaryPage] 挂载，
  /// 它在 initState 无条件消费已存在的 [DesktopLookupService.pendingText] 并展示——
  /// pending 必须在请求切 tab **之前**就位（这里顺序即如此），否则页面挂载时读不到。
  Future<void> _lookupFromFloatingLyric(
    String text,
    int index,
    Rect? wordRect,
  ) async {
    if (!mounted) return;
    // 在 await 之前取会话：覆盖窗查词期间阅读器可能已关掉 / 被换走。
    final AudiobookSession session = ref
        .read(audiobookHostProvider)
        .audiobookSession;
    // TODO-872 — 覆盖窗接手即返回；false 时继续原「切主窗词典 tab」回落路由。
    if (await tryFloatingLyricGlobalLookup(
      appModel: appModel,
      text: text,
      index: index,
      wordRect: wordRect,
    )) {
      // 查词卡弹在阅读器之外，页内弹窗那套「查词时暂停」管不到它：交给会话按住，
      // 关卡信号也由会话自己接（阅读器这时关掉 / 被换走都不影响放手）。
      session.noteFloatingLyricLookupShown();
      return;
    }
    if (!mounted) return;
    // BUG-6170：与覆盖窗路由（tryFloatingLyricGlobalLookup）同一把取词：拉丁词从词首起
    // 查。此前这里直接调日语分词器，点 understand 的 s 查的是 stand。
    final String searchTerm = floatingLyricSearchTerm(
      text: text,
      index: index,
      word: await lookupWordAtIndex(text, index),
    );
    if (searchTerm.isEmpty) return;
    if (!DesktopLookupService.isDesktop) return;
    DesktopLookupService.instance.triggerLookup(searchTerm);
    await DesktopLookupService.instance.bringPendingLookupToFront();
    if (!mounted) return;
    // 显式请求主窗切到查词 tab（与被动剪贴板正交）：HomeDictionaryPage 挂载后消费
    // pendingText 展示结果。不在阅读器内弹 in-app 中心浮层（用户决策）。
    appModel.requestHomeDictionaryTab();
  }

  /// 歌词模式的「上 N 句 / 下 N 句」制卡上下文（BUG-3434）。
  ///
  /// 歌词视图一行就是一条 cue，查词锚点是 [_audiobook.lookupCue]（歌词查词时取自
  /// `__lyricsCueContext.cueIndex`，见 lookup.part.dart）。上下文直接取它在
  /// [_lyrics.cueList] 里的相邻 cue——与视频字幕同一个切法 [cueContextNeighbors]，
  /// 不再去正文 WebView 按 DOM 选区切句（歌词模式下正文没有选区，恒为空）。
  /// 每句的音频区间取**该 cue 自己**的起止与音频文件（[cueContextDraftSentences]
  /// → [miningCueAudioRange]），不走 [_sentenceAudioRangeFor]：后者按查词句的章节号
  /// （[_lookupSectionIndex]）换算句子位置，相邻句跨章时会被换算进查词句所在章、
  /// 合并成整章区间；无位置的普通字幕还会按文本回落到更早的同文句。
  /// 锚点不在歌词列表里时清空上下文，不拿错位的句子凑数。
  int _setLyricsSentenceContextToDraft(int prevCount, int nextCount) {
    final AudioCue? anchor = _audiobook.lookupCue;
    final int anchorIndex = anchor == null
        ? -1
        : _lyrics.cueList.indexOf(anchor);
    final AudiobookPlayerController? audioController = _audiobook.controller;
    final EpubBook? book = _session.book;
    final ({List<MiningDraftSentence> prev, List<MiningDraftSentence> next})
    context = cueContextDraftSentences(
      cues: _lyrics.cueList,
      anchorIndex: anchorIndex,
      prevCount: prevCount,
      nextCount: nextCount,
      audioFileCount: audioController?.audioFiles.length ?? 0,
      // 与当前句（_syncCueSentence）同源：歌词行展示的是正文文本。
      textOf: book == null ? null : _lyrics.cueTextResolverFor(book).textForCue,
      delayMs: audioController?.delayMs.value ?? 0,
      headPadMs: appModel.prefsRepo.miningAudioHeadPadMs,
      tailPadMs: appModel.prefsRepo.miningAudioTailPadMs,
    );
    _mining.draft.setContext(prev: context.prev, next: context.next);
    return _mining.draft.length;
  }

  /// 歌词 WebView 事件的落地点：[ReaderLyricsController.jsRouter] 剥完信封、丢掉过期文档（含已退出歌词
  /// 模式时作废的文档）的事件、解码后交到这里。返回值原样交回 JS。
  FutureOr<Object?> _onLyricsJsEvent(ReaderJsEvent event) {
    switch (event) {
      case ReaderTextSelected():
        if (!_lyrics.mode) return null;
        // 悬停查词背压的显式释放由 router 在这之后统一做（与正文同一份）。
        return _handleTextSelected(
          event.selection,
          controllerLookup: event.controllerLookup,
        );

      case ReaderSelectionMenu():
        if (!_lyrics.mode) return null;
        return _handleSelectionMenu(event.selection);

      case ReaderShiftHover():
        if (!_lyrics.mode) return null;
        _selectTextAt(event.x, event.y, fromHover: true);
        return null;

      // 歌词里点到空白（选词脚本命中空白回 onTapEmpty，歌词页自身命中容器外回
      // onLyricsTapEmpty）：有查词弹窗就关栈；否则只清残留选区。覆盖层自带播放控件，
      // 不再像旧歌词页那样靠点空白唤出底栏。收尾 reclaim 阅读焦点：本次 pointer 手势把
      // OS 焦点交给了 WebView，不夺回就收不到 ESC（BUG-136/756）。
      case ReaderTapEmpty() || LyricsTapEmpty():
        if (_lyricsTapEmptyConsumed()) return null;
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        return null;

      // 歌词文档的鼠标按住连发：与正文同一个落地点，只多一道「仍在歌词模式」。
      case ReaderMouseHoldRepeat():
        if (!_lyrics.mode) return false;
        return _handleReaderWebViewMouseHoldRepeat(event.button);

      // 歌词文档的非左键 `mousedown`（cueIndex = 所在行的 data-cue-index，行外为 -1）。与
      // 正文 `onPointerSeek` 同一条三级阶梯（HBK-AUDIT-221）。
      case LyricsPointerSeek():
        _onLyricsPointerSeek(event);
        return null;

      // 「↺ 跟随音频」胶囊：纯 JS 恢复跟随，回 Dart 只为收回焦点（NmpRV-amTY：点完胶囊
      // 后 Space / Esc 只到 DOM）。
      case LyricsFollowResume():
        if (!_lyrics.mode) return null;
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        return null;

      // 歌词文档键桥落地点（NmpRV-amTY / PHs18V7U3K）：token 由 [lyricsKeyBridgeTokens]
      // 按注册表当前绑定导出，这里只做反解析——裸 Space 走与正文 onSpaceKey 同一个
      // [_resolveWebViewSpaceAction]，其余走与 spread 桥同一个
      // [resolveSpreadKeyBridgeAction]（阅读器分派计划）。执行后收回焦点。
      case LyricsKey():
        if (!_lyrics.mode) return null;
        final ({bool space, InputBinding? binding})? parsed =
            parseLyricsKeyBridgeToken(event.token);
        if (parsed == null) return null;
        final ShortcutAction? action = parsed.space
            ? _resolveWebViewSpaceAction()
            : resolveSpreadKeyBridgeAction(
                appModel.shortcutRegistry,
                parsed.binding!,
              );
        if (action != null) _executeShortcutAction(action);
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        return null;

      // 点在行的字形之外 = 跳到这一句播放（Apple Music / Niratan 点行跳转）。
      case LyricsCueTap():
        final int idx = event.cueIndex;
        if (_audiobook.controller == null) return null;
        if (idx < 0 || idx >= _lyrics.cueList.length) return null;
        // BUG-2276：抽屉压着歌词时，这一下是「点遮罩关抽屉」，不是跳播。
        if (_closeSideSheetForWebViewPointer()) return null;
        if (isDictionaryShown) clearDictionaryResult();
        // 点句跳播 = 退出手动浏览（JS 随后补发 onLyricsBrowse(false)，届时已是同态、不再
        // 重推）：窗口锚点回到播放句，跳到的这句就在窗口里。
        _lyrics.jsBrowsing = false;
        unawaited(
          _audiobook.controller!.playCueAndContinue(_lyrics.cueList[idx]),
        );
        _focusOwnership.reclaim(FocusReclaimCause.gesture);
        return null;

      // BUG-1809：iOS WKWebView 的 loadData() 可返回却不发 onLoadStop。LyricsModeHtml 在
      // DOM API 全部就绪后主动回传；与 onLoadStop 共用幂等 finalize，谁先到谁完成。
      case LyricsReady():
        final InAppWebViewController? controller = _lyrics.controller;
        if (controller == null) return false;
        return _finalizeLyricsDocumentIfReady(
          controller,
          generation: event.generation,
        );

      // 滑动窗口：窗口首 / 末句进入视口外扩一屏 → 原地补装那一侧。锚点：跟随中是播放
      // 句，手动浏览中是视口中线句（BUG-4004 复审：只按播放句裁，暂停后一路往后滑窗口
      // 会无上限变大）。这次没下发拼接时复位 JS 的同向请求位，否则该方向从此不再请求。
      // 文档代号的比对由 router 的信封完成（退出歌词 / 换文档即作废）。
      case LyricsEdge():
        final InAppWebViewController? controller = _lyrics.controller;
        if (!_lyrics.mode || controller == null) return null;
        // 手动浏览中翻到窗口边缘 = 用户在读歌词。
        if (_lyrics.jsBrowsing) _noteLyricsUserActivity();
        final AudiobookPlayerController? ctrl = _audiobook.controller;
        if (ctrl == null) return null;
        final int viewRel = event.viewIndex;
        final int viewAnchor = viewRel >= 0 && viewRel < _lyrics.cueList.length
            ? _lyrics.cueIndexOffset + viewRel
            : -1;
        final int anchor = _lyricsFollowsPlayback(ctrl) || viewAnchor < 0
            ? ctrl.lyricsCueAllBookIdx
            : viewAnchor;
        if (!_slideLyricsWindow(forward: event.forward, anchor: anchor)) {
          _evalLyrics(
            controller,
            'if(window.__lyricsEdgeIdle)'
                'window.__lyricsEdgeIdle(${event.forward ? 1 : -1});',
            'edgeIdle',
          );
        }
        return null;

      // JS 手动浏览态的进出。退出浏览 = 回到跟随：按播放位置重推一次快照——播放句已不在
      // 窗口里就以它为锚重开窗口、走近边缘就滑。
      case LyricsBrowse():
        if (!_lyrics.mode || _lyrics.controller == null) return null;
        if (event.browsing == _lyrics.jsBrowsing) return null;
        _lyrics.jsBrowsing = event.browsing;
        // 进入手动浏览 = 用户自己在翻歌词（喂空闲门）；自动回到跟随不算。
        if (event.browsing) _noteLyricsUserActivity();
        if (!event.browsing) _resyncLyricsOverlayToAudio();
        return null;

      // BUG-3777 R2：歌词文档变回可见（visibilitychange）→ 重推快照。
      case LyricsVisible():
        if (_lyrics.controller != null) _resyncLyricsOverlayToAudio();
        return null;

      // 反馈 0rvPl6s6tR：歌词「手动滚动脱离跟随」的判据诊断（JS 侧每类 30 秒最多一次）。
      case LyricsBrowseDiag():
        ErrorLogService.instance.logDiagnostic(
          'ReaderFushi.lyrics.browse',
          lyricsBrowseDiagLine(
            event.fields,
            regularSyncRunning: syncInProgress.value,
            srsSyncRunning: srsSyncProgress.value != null,
          ),
        );
        return null;

      // 正文表面的事件：歌词 router 不注册（[ReaderJsEvent.specsFor]），到不了这里。
      case ReaderSelectionDragStarted() ||
          ReaderSelectionCleared() ||
          ReaderInjectionSegmentFailed() ||
          ReaderTextMapMismatch() ||
          ReaderRestoreComplete() ||
          ReaderRestoreFailed() ||
          ReaderSeamlessChapterActivated() ||
          ReaderReanchorSettled() ||
          ReaderScrolled() ||
          ReaderEinkScrollPage() ||
          ReaderInternalLink() ||
          ReaderTap() ||
          ReaderVnBlankTap() ||
          ReaderSpreadTapEmpty() ||
          ReaderSpreadKey() ||
          ReaderPageCurlDrag() ||
          ReaderSwipe() ||
          ReaderWheelPaginate() ||
          ReaderSpaceKey() ||
          ReaderBoundarySwipe() ||
          ReaderImageDetected() ||
          ReaderTextLeadsScreenCues() ||
          ReaderImageRevealed() ||
          ReaderImageTap() ||
          ReaderImageContextMenu() ||
          ReaderImageLongPress() ||
          ReaderSpreadReady() ||
          ReaderPointerSeek():
        return null;
    }
  }

  /// 歌词点空白：返回 true = 这一下已被就地消费（关抽屉 / 关查词弹窗），不再 reclaim——
  /// 那两种情况各自的收尾会归还焦点。
  bool _lyricsTapEmptyConsumed() {
    if (!_lyrics.mode) return true;
    if (_closeSideSheetForWebViewPointer()) return true;
    if (isDictionaryShown) {
      clearDictionaryResult();
      return true;
    }
    unawaited(_clearReaderAppSelection());
    return false;
  }

  void _onLyricsPointerSeek(LyricsPointerSeek event) {
    if (!_lyrics.mode) return;
    final int button = event.button;
    final int idx = event.cueIndex;
    // 中键 / 侧键按下同样是把 OS 焦点交给 WebView 的指针手势（NmpRV-amTY），在任何按
    // 动作分流的早退之前收回一次。
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    final FushiShortcutRegistry registry = appModel.shortcutRegistry;
    // ① 位置型：seek 到点击的那一行（只有页内 JS 知道点在哪行）。
    if (isSeekToClickedSentenceButton(registry, button)) {
      final AudiobookPlayerController? ctrl = _audiobook.controller;
      if (ctrl == null) return;
      final AudioCue? cue = cueForLyricsPointer(
        registry,
        button,
        idx,
        _lyrics.cueList,
      );
      if (cue != null) ctrl.playCueAndContinue(cue);
      return;
    }
    // ② 指针归宿主的平台（Windows）上其余绑定由页面根 Listener
    // （[_handleReaderPointerDown]）派发，这里再派一次就是同一次按下触发两回。
    if (hostOwnsWebViewPointerInput) return;
    // ③ 其余一律走与键盘 / 手柄完全相同的执行体。
    final ShortcutAction? action = resolveMouseBindingActionForButton(
      registry: registry,
      button: button,
      surface: ShortcutSurface.reader,
    );
    if (action == null) return;
    _executeShortcutAction(action);
  }
}
