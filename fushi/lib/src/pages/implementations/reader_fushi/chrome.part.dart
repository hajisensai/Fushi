// GENERATED-NOTE: extracted from reader_fushi_page.dart (TODO-589 batch7).
part of '../reader_fushi_page.dart';

/// chrome domain (page-turn pagination / reader image viewer + context menu /
/// media-notification toggle / bottom chrome bars + chrome insets / appearance
/// settings sheet / bookmarks + TOC labels / page-info probe / chapter reload /
/// top reading-progress bar / reader theme colours / dictionary-theme sync /
/// section-highlight refresh / favourite-sentence toggle) extracted via
/// part-of (TODO-589 batch7); shared private scope.
///
/// Behaviour-preserving: bodies are byte-for-byte verbatim except (1) the five
/// `setState(` calls (`_toggleChrome`, `_reloadWithCurrentSettings`,
/// `_onThemeChanged`, and the two in `_toggleFavoriteSentence`) forwarded
/// through the main-shell `_rebuild(` helper (extensions cannot call the
/// @protected `State.setState` directly), and (2) the class static that stays
/// in the shell because its other call sites live in the still-in-shell WebView
/// region — `_colorToCssRgba` (called from `_customThemeTextCss`) — referenced
/// here fully qualified as `_ReaderFushiPageState._colorToCssRgba`.
///
/// The two class statics whose only call sites moved with this domain
/// (`_themeMap`, used by `_readerThemeColors`; `_didScroll`, used by
/// `_paginate`) move here as extension statics and are referenced by bare name
/// (no qualification needed). The `@override` host member
/// `_readerPopupHostActions` (and the related `_readerChromeHeight` getter /
/// `_readerChromeBaseHeight` constant) cannot
/// live on an extension and stay in the shell, reachable via the shared private
/// class scope.
extension _ReaderChrome on _ReaderFushiPageState {
  /// TODO-1229 案A：章界连续输入穿透守卫。滚轮惯性节流（450ms）远短于换章加载
  /// （数百 ms restore），跨章那一下之后排队的翻页 tick 会在新章 restore 未落定时
  /// 立即再翻——章首插图页/首页整页被越过；更糟 fushiReader 尚未就绪时
  /// evaluateJavascript 返 null → _didScroll(null)=false → 又 _handlePageTurnLimit →
  /// **跳两章**。本 getter 只在「自己发起的装载在飞 / 恢复在飞 / 内容未就绪」这三个
  /// 瞬态窗口为真（全由位置机持有）；正常连续翻页三者皆稳态，不受影响。恢复的每一种
  /// 失败（含看门狗）都把位置机收回空闲并撤遮罩，故绝不会永久卡死翻页。
  bool get _paginationInFlight =>
      _restoreInFlight ||
      !_readerContentReady ||
      _position.state.awaitingDocument;

  /// BUG-2424：消费一次积压的翻页意图并重放。
  ///
  /// 在 [_onRestoreComplete] 的收尾（新章内容就绪、`fushiReader` 可用）之后调用，
  /// 所以重放时的页边界判定是在**已就绪**的状态上做的——这正是原始「跳两章」
  /// （在飞时 `evaluateJavascript` 返 null 被 `_didScroll` 误读成页边界）消失的原因。
  ///
  /// 消费到「队列空」或「又进入在飞」为止，两种出口都必要：
  ///   * 重放导致**跨章** → `_paginationInFlight` 立刻为真 → 退出循环，剩余意图由那次
  ///     导航的 content-ready 再次进来消费，串成 1:1 的链；
  ///   * 重放只是**章内翻页**（新章还有下一页）→ 不会再有 content-ready 把我们叫醒，
  ///     必须就地继续消费，否则剩余意图一直压到下一次跨章才突然连翻。
  ///
  /// 重放**不过翻页输入节流**（[ReaderPageTurnController.acceptPageTurnInput]）——该节流
  /// 限的是「用户新输入的速率」，
  /// 而积压意图早已是用户按下过的、被延后执行的输入，再节流一次就等于又丢一遍。
  ///
  /// 防重入闸（[ReaderPageTurnController.beginReplay]）：本方法在 await 期间可能被另一个
  /// content-ready
  /// 完成点再次调用（spreadReady / 兜底超时与 onRestoreComplete 并非互斥），两个
  /// 循环同时消费同一个队列会让意图乱序落到不同章上。
  Future<void> _replayPendingPageTurn() async {
    if (!_pageTurn.beginReplay()) return;
    try {
      while (mounted && _controller != null && !_paginationInFlight) {
        final ReaderNavigationDirection? next = _pageTurn.takeQueued();
        if (next == null) return;
        await _paginate(next);
      }
    } finally {
      _pageTurn.endReplay();
    }
  }

  Future<void> _paginate(
    ReaderNavigationDirection direction, {
    int throttleMs = 0,
  }) async {
    if (_controller == null) {
      return;
    }
    // TODO-737: 翻页输入节流闸门归一到此唯一入口。各源传不同 throttleMs：滚轮
    // wheelPageTurnInterval(450)、音量键固定 defaultScrollingSpeed(100)、键盘/手柄 0。
    // 时间戳语义（与音量键句子导航节流 / HBK-AUDIT-120 一致）：读 throttleMs 时即生效，
    // 无残留 timer。
    //
    // BUG-2424：节流必须排在在飞判定**之前**。它是用户在设置里配的「滚轮翻页间隔」，
    // 语义是「每隔这么久接受一次翻页输入」——**统一管所有滚轮翻页，含跨章**，与分页/
    // 连续模式无关。放在在飞判定之后的话，换章加载期到达的输入会绕过限速直接入队，
    // 落定后一次性连翻，等于用户配的速率对跨章不生效。
    // 过了节流 = 这一次输入被**接受**，占掉一个翻页配额，所以此刻就 stamp——哪怕它
    // 接着要进队列等重放。不 stamp 的话，加载期内的每一个 tick 都会被接受入队。
    if (!_pageTurn.acceptPageTurnInput(throttleMs)) return;
    if (_paginationInFlight) {
      // BUG-2424：换章加载期到达的输入**排队**而不是丢弃。旧实现在这里直接 return，
      // 用户在换章那几百毫秒里拨的滚轮石沉大海（「按了没反应，要再按一次」）。
      // 此刻仍不能就地执行——`fushiReader` 未就绪、`evaluateJavascript` 返 null 会被
      // `_didScroll` 误读成页边界而多跨一章（原始「跳两章」的成因之一）——所以存下
      // 意图，由 [_replayPendingPageTurn] 在 content-ready 之后重放，那时判定是在
      // 已就绪状态上做的。重放不再过节流：这一格在**入队前**就已经过了。
      _pageTurn.enqueue(direction);
      return;
    }
    // Lyrics mode renders LyricsModeHtml — a vertical cue list with no
    // fushiReader paginator. paginate() there no-ops in JS (the
    // `window.fushiReader && ...` guard short-circuits) and returns undefined,
    // which _didScroll reads as a page edge → _handlePageTurnLimit →
    // _navigateToChapter, swapping the lyrics page for an EPUB chapter (the
    // text vanishes). Swipe paths already guard this (onSwipe/onBoundarySwipe);
    // the keyboard/gamepad/volume shortcut path funnels through here, so this is
    // the single choke point that must bail in lyrics mode.
    if (_lyrics.mode) {
      return;
    }
    if (_settings?.isContinuousMode == true) {
      final dynamic result = await _controller!.evaluateJavascript(
        source: ReaderPaginationScripts.paginateInvocation(direction),
      );
      if (!mounted || _controller == null) return;
      if (!_didConsumePageTurn(result)) {
        // BUG-2424：跨章冷却闸门已删除。这里的判定发生在 `fushiReader` 已就绪之后
        // （result 是真实的 paginate 返回值，不是在飞时的 null），所以「一次输入最多
        // 一次跨章」由这条路径本身保证，不需要再叠一层时间窗。
        _handlePageTurnLimit(direction.jsValue);
      } else {
        await _refreshProgress();
        if (!mounted || _controller == null) return;
        if (_didScroll(result)) await _caretReanchor(direction);
      }
      return;
    }
    // 卷页：Flutter 覆盖层播动画，记账（下面的 _paginateStep）在提交那一刻走一次。
    if (_pageCurlEnabled) {
      await _pageCurlTurn(direction);
      return;
    }
    await _paginateStep(direction);
  }

  /// 分页模式的一步翻页（闸门已过）：JS paginate + 进度刷新 + caret 重锚，翻不动
  /// 就跨章。卷页的提交 / 回落也只走这里。
  Future<void> _paginateStep(ReaderNavigationDirection direction) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    final dynamic result = await controller.evaluateJavascript(
      source: ReaderPaginationScripts.paginateInvocation(direction),
    );
    if (!mounted || _controller == null) return;
    if (_didConsumePageTurn(result)) {
      // 墨水屏全刷：真换了屏才计（VN 只把当前屏打字渐显完的 revealed 不算）。
      if (_didScroll(result)) _noteEinkPageTurn();
      await _refreshProgress();
      if (!mounted || _controller == null) return;
      if (_didScroll(result)) await _caretReanchor(direction);
    } else {
      // BUG-2424：同上——分页模式的跨章判定同样发生在 JS 已就绪之后，冷却闸门已删除。
      _handlePageTurnLimit(direction.jsValue);
    }
  }

  // ── Image Viewer ──────────────────────────────────────────────────

  File? _readerImageFileForUrl(String imgUrl) {
    final Uri? uri = Uri.tryParse(imgUrl);
    final EpubExtractRoot? root = _session.root;
    if (uri == null || root == null) return null;
    if (uri.host != ReaderFushiSource.kHost) return null;
    // BUG-6206：剥 `/epub/` 与解码只经引擎的单一实现（与资源拦截器同口径，坏转义退回
    // 原文而不是抛错）。
    final String? epubPath = epubPathOfResourceUrlPath(uri.path);
    if (epubPath == null) return null;
    // BUG-1218：与资源服务同一个越界解析器（真实路径保留大小写），否则大小写敏感
    // 平台上图片查看器 / 分享取不到 EPUB 内插图。
    final File? file = root.resolve(epubPath)?.file;
    if (file == null || !file.existsSync()) return null;
    return file;
  }

  Future<void> _showReaderImageContextMenu(
    String imgUrl,
    Offset webViewOffset,
  ) async {
    if (!mounted) return;
    if (!isWindowsPlatform) {
      await _showReaderImageActions(imgUrl);
      return;
    }
    final RenderBox? box = context.findRenderObject() as RenderBox?;
    final Offset global = box?.localToGlobal(webViewOffset) ?? webViewOffset;
    await _showReaderImageContextMenuAtGlobalPosition(imgUrl, global);
  }

  /// 菜单本体（锚点经 Overlay 映射、尺寸写常量，BUG-381 / BUG-1438）在
  /// illustration_zoom_viewer.dart 的 [showImageCopyContextMenu]，与书架端插图册
  /// 共用；这里只解析文件、决定 Windows 才弹。
  Future<void> _showReaderImageContextMenuAtGlobalPosition(
    String imgUrl,
    Offset globalPosition, {
    BuildContext? menuContext,
  }) async {
    if (!mounted || !isWindowsPlatform) return;
    final BuildContext anchor = menuContext ?? context;
    await showImageCopyContextMenu(
      anchor,
      globalPosition,
      onCopy: () => _copyReaderImageToClipboard(imgUrl),
      onSave: () => _saveReaderImage(imgUrl),
      onSearch: () => _searchReaderImage(anchor, imgUrl),
    );
  }

  // TODO-954：阅读器文字选区右键菜单（Windows）。完全复用图片右键的「锚点经 Overlay
  // RenderBox 映射、菜单尺寸写常量」范式（见上方 BUG-381 / BUG-1438 长注释）：菜单随
  // 界面大小缩放这件事由它所在的缩放画布负责，代码不再手动乘 scale，而鼠标锚点与
  // WebView 命中测试不受影响。导出项仅在本书有音频 cue 时出现；其它两项恒在。
  Future<void> _showReaderTextContextMenu(Offset globalPosition) async {
    if (!mounted || !isWindowsPlatform) return;
    // onSecondaryTapDown does not await this Future. Gate before the first JS
    // await so repeated right-clicks cannot stack multiple PopupMenuRoutes.
    if (!_selection.beginTextContextMenu()) return;
    try {
      // 没有原生选区文本就不弹菜单（右键空白处不打扰）。
      // 本方法从 onSecondaryTapDown fire-and-forget 调用，异常会逃出当前 zone 被记为
      // fatal（main.dart runZonedGuarded）——WebView 半销毁 / 插件通道异常时右键
      // evaluateJavascript 会抛 PlatformException / MissingPluginException，表现为闪退。
      // 与孪生的 _fillLookupStateFromNativeSelection / _copyNativeSelectionToClipboard
      // 同款：eval 必须 try/catch 吞掉。BUG-927。
      Object? rawText;
      try {
        rawText = await _surfaceController?.evaluateJavascript(
          source: ReaderSelectionScripts.nativeSelectionTextInvocation(),
        );
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderFushi.showReaderTextContextMenu',
          e,
          stack,
        );
        return;
      }
      final String selectedText =
          ReaderSelectionScripts.nativeSelectionTextFromResult(rawText);
      if (selectedText.isEmpty) return;
      if (!mounted) return;

      // Capture before the Flutter menu takes focus. Favorite must consume
      // this immutable selection, never a later WebView selection or lookup cache.
      final int bodySection = _currentChapter;
      final ReaderSelectionData? nativeSelection =
          await _fillLookupStateFromNativeSelection();
      if (!mounted) return;
      final ReaderMenuSelection? favoriteSelection = nativeSelection == null
          ? null
          : _menuSelectionFor(nativeSelection, bodySection);

      // A native WebView2 popup surface is above Flutter routes on Windows. Move
      // it back to the warm slot before opening the Flutter context menu; pruning
      // does not clear the reader's native text selection.
      _webviewPrunePopupStack(0);

      // 菜单锚点只给窗口坐标，换算由 [showFushiContextMenu] 在菜单路由自己的
      // Overlay 里做（BUG-381 / 1438 同族收口）；菜单尺寸照旧不乘界面缩放。
      final bool hasAudio =
          _audiobook.controller != null &&
          _audiobook.controller!.chapterCueCount > 0;

      final String? action = await showFushiContextMenu<String>(
        context: context,
        globalPosition: globalPosition,
        items: <PopupMenuEntry<String>>[
          FushiPopupMenuItem<String>(
            value: 'search',
            icon: FushiIcons.search,
            label: t.search,
          ),
          FushiPopupMenuItem<String>(
            value: 'copy',
            icon: FushiIcons.copy,
            label: t.copy,
          ),
          // BUG-854：选区菜单补「收藏」——与桌面底栏 / 查词弹窗顶栏的收藏句子
          // （`_toggleFavoriteSentence`）同一后端，仅入口不同。
          FushiPopupMenuItem<String>(
            value: 'favorite',
            icon: FushiIcons.star,
            label: t.action_favorite,
          ),
          if (_session.uid != null && favoriteSelection?.offset != null)
            FushiPopupMenuItem<String>(
              value: 'annotate',
              icon: FushiIcons.edit,
              label: t.reader_annotation_add,
            ),
          if (hasAudio)
            FushiPopupMenuItem<String>(
              value: 'export',
              icon: FushiIcons.video,
              label: t.audiobook_export_clip,
            ),
        ],
      );
      if (!mounted) return;
      switch (action) {
        case 'search':
          final size = MediaQuery.of(context).size;
          final Rect rect = Rect.fromCenter(
            center: Offset(size.width / 2, size.height / 3),
            width: 1,
            height: 1,
          );
          _webviewPrunePopupStack(0);
          // BUG-455：右键查词不经 tap（_handleTextSelected），必须显式把原生选区写进查词
          // 状态，否则弹窗顶栏「收藏句子」读 currentSentence 为空 → 误报「未选择句子」。
          // 句级解析失败（无 norm 区间）也要满足非空契约：退回选中文本本身。
          final ReaderSelectionData? sel =
              await _fillLookupStateFromNativeSelection();
          if (!mounted) return;
          if (sel == null) {
            appModel.currentMediaSource?.setCurrentSentence(
              selection: FushiTextSelection(text: selectedText),
            );
          }
          // BUG-1344：状态/夹图提取完成后、打开弹窗前清原生选区。否则 WKWebView
          // 失焦时会留下灰色高亮，直到切换应用才触发下一次重绘。
          await _clearReaderAppSelection();
          if (!mounted) return;
          await searchDictionaryResult(
            searchTerm: selectedText,
            selectionRect: rect,
            rubySpans: sel != null && sel.text == selectedText
                ? sel.rubySpans
                : const <FushiRubySpan>[],
          );
          if (mounted) _checkFavoriteStatus();
          return;
        case 'copy':
          await Clipboard.setData(ClipboardData(text: selectedText));
          FushiToast.show(
            msg: t.copied_to_clipboard,
            severity: ToastSeverity.success,
          );
          // 复制是终结动作：清掉刻意保留的原生选区，和移动端拖选菜单的 'copy'
          // （_clearReaderAppSelection）对齐。否则残留的原生蓝色选区会一直卡住后续
          // 查词（见 webview.part.dart pointerup 里对 nativeMoved 的处理）。BUG-927。
          await _clearReaderAppSelection();
          return;
        case 'annotate':
          if (favoriteSelection != null) {
            await _annotateSelection(favoriteSelection);
          }
          return;
        case 'favorite':
          if (favoriteSelection == null) {
            FushiToast.show(
              msg: t.no_sentence_selected,
              severity: ToastSeverity.error,
            );
            return;
          }
          await _toggleFavoriteSentence(selection: favoriteSelection);
          await _clearReaderAppSelection();
          return;
        case 'export':
          await _exportAudiobookClipFromSelection();
          return;
        default:
          return;
      }
    } finally {
      _selection.endTextContextMenu();
    }
  }

  // TODO-1317：移动端「长按拖选」松手后弹的选区菜单（复制 / 查词）。BUG-609 把拖选松手直接
  // 送去查词，丢了「选中一段文本区间复制」的原有能力（用户报「长按没有选择了，变成长按选择
  // 文字查词了」）。这里让拖选出的 app 自绘选区（`window.fushiSelection.selection`，非原生
  // 选区，不复活 TODO-1279 掉的双选区）在松手后弹菜单：选「复制」把整段选区文本进剪贴板，选
  // 「查词」复用 tap 查词的 [_handleTextSelected]（查词弹窗内含制卡）。两者共存，不再二选一
  // 只剩查词。锚点用与图片右键同一套「WebView 局部坐标经 [_webViewKey] RenderBox ->
  // 全局 -> Overlay 本地」映射（BUG-381 范式，界面缩放被渲染变换链自动吸收）。菜单被取消或
  // 复制完都清掉 app 选区高亮；查词路径由 [_handleTextSelected] 自行收敛到词典匹配长度。
  Future<void> _handleSelectionMenu(ReaderSelectionData data) async {
    if (!mounted) return;
    final ModalRoute<Object?>? owner = ModalRoute.of(context);
    if (_panel.sideSheetOpen ||
        _panel.sessionOpen ||
        _studyClock.modalHeld ||
        (owner != null && !owner.isCurrent)) {
      // A delayed WebView message must not recreate controls over another route.
      await _clearReaderAppSelection();
      return;
    }
    if (data.text.isEmpty) {
      await _clearReaderAppSelection();
      return;
    }

    // BUG-1236：这里必须是非模态 OverlayEntry。showMenu 会 push 带全屏
    // ModalBarrier 的 PopupRoute，菜单在场时 WebView 里的选区手柄收不到触摸。
    _selection.showActionBar(
      _menuSelectionFor(data, _currentChapter),
      overlay: () => Overlay.maybeOf(context),
      builder: _buildSelectionActionBar,
    );
  }

  Widget _buildSelectionActionBar(BuildContext overlayContext) {
    final ReaderMenuSelection? selection = _selection.actionBarSelection;
    if (selection == null) return const SizedBox.shrink();
    final ReaderSelectionData data = selection.data;

    final RenderBox? overlayBox =
        Overlay.of(overlayContext).context.findRenderObject() as RenderBox?;
    if (overlayBox == null || !overlayBox.hasSize) {
      return const SizedBox.shrink();
    }
    final Size overlaySize = overlayBox.size;
    // BUG-1438：本操作条是插进**根 Overlay** 的 OverlayEntry，落在全局
    // FushiAppUiScale 的缩放画布内，已天然跟随界面大小；不得再乘
    // _readerImageMenuScale（那是给中和层内 chrome 用的），否则视觉尺寸是 scale²。
    final RenderBox? webBox =
        _surfaceWebViewKey.currentContext?.findRenderObject() as RenderBox?;
    // 本操作条要同时避开两样东西，所以两个矩形分开传：
    //   data.rect        —— 选区**正文**（首字 rect），面板的锚点（与原实现同源）；
    //   data.handlesRect —— 两端 32px 手柄触控盒的并集，只是**要避开的障碍**。
    // 合并成一个矩形传（此前 `handlesRect ?? rect`）会把锚点也换成手柄并集：横排两球挂在
    // 字下方、并集 top 落在正文里；竖排起球在字上方、页顶放不下时会翻到并集底端 —— 面板
    // 于是从选区头部掉到选区尾部下方。
    // 两个矩形的角都过同一条变换链（WebView local -> global -> Overlay local），吸收界面缩放。
    Rect? mapToOverlay(Map<String, double>? r) {
      if (r == null || webBox == null) return null;
      final double rx = r['x'] ?? 0;
      final double ry = r['y'] ?? 0;
      final Offset topGlobal = webBox.localToGlobal(Offset(rx, ry));
      final Offset bottomGlobal = webBox.localToGlobal(
        Offset(rx + (r['width'] ?? 0), ry + (r['height'] ?? 0)),
      );
      return Rect.fromPoints(
        overlayBox.globalToLocal(topGlobal),
        overlayBox.globalToLocal(bottomGlobal),
      );
    }

    final Rect? gripsRect = mapToOverlay(data.handlesRect);
    // 按**单个球**避让（data.handlesBoxes）；只有并集时退回并集，两者都没有就不避让。
    final List<Rect> gripBoxes = <Rect>[];
    final List<Map<String, double>>? rawGripBoxes = data.handlesBoxes;
    if (rawGripBoxes != null) {
      for (final Map<String, double> box in rawGripBoxes) {
        final Rect? mapped = mapToOverlay(box);
        if (mapped != null) gripBoxes.add(mapped);
      }
    } else if (gripsRect != null) {
      gripBoxes.add(gripsRect);
    }
    final Rect selectionRect =
        mapToOverlay(data.rect) ??
        gripsRect ??
        Rect.fromLTWH(0, overlaySize.height / 2, 0, 0);

    final bool hasAudio =
        _audiobook.controller != null &&
        _audiobook.controller!.chapterCueCount > 0;
    final ThemeData theme = Theme.of(overlayContext);
    // 工具条高度：MD3 条与 Apple 玻璃胶囊同高。定位由
    // [ReaderSelectionToolbarLayout] 负责，这个常量只服务 Apple 分支的形状
    // （`const LiquidRoundedSuperellipse(borderRadius: barHeight / 2)` 要求它是 const）。
    const double barHeight = kMinInteractiveDimension;

    ReaderSelectionActionItem item(
      IconData icon,
      String label,
      String action,
    ) => ReaderSelectionActionItem(
      icon: icon,
      label: label,
      onPressed: () => unawaited(_runSelectionAction(action)),
    );

    final List<ReaderSelectionActionItem>
    actionItems = <ReaderSelectionActionItem>[
      item(FushiIcons.search, t.search, 'search'),
      item(FushiIcons.copy, t.copy, 'copy'),
      if (isAndroidPlatform) item(FushiIcons.share, t.share, 'share'),
      if (isAndroidPlatform)
        item(FushiIcons.travelExplore, t.selection_web_search, 'webSearch'),
      item(FushiIcons.star, t.action_favorite, 'favorite'),
      if (_session.uid != null && selection.canAnnotateInActionBar)
        item(FushiIcons.edit, t.reader_annotation_add, 'annotate'),
      // 反馈 C9wcnKaPq_：触屏的「跳到这句播放」入口（鼠标走中键）。排在「收藏」后、
      // 「导出片段」前；操作条按宽度降级时前 3 颗常驻不受影响。
      if (hasAudio)
        item(FushiIcons.playCircle, t.play_from_cue, 'playFromSentence'),
      if (hasAudio) item(FushiIcons.video, t.audiobook_export_clip, 'export'),
    ];

    // 2026-10 体验优化：原本整条 Row 套 FittedBox(scaleDown)，按钮一多就被等比
    // 缩到 0.5 倍（字和触控目标都太小）。改由 [ReaderSelectionActionBar] 按可用
    // 宽度降级：带文字 → 只图标 + Tooltip → 前 3 颗常驻 + ⋮ 溢出菜单。
    return Positioned.fill(
      child: CustomSingleChildLayout(
        delegate: ReaderSelectionToolbarLayout(
          selectionRect: selectionRect,
          gripBoxes: gripBoxes,
          safeInsets: MediaQuery.paddingOf(overlayContext),
        ),
        // M3E：Expressive 浮动操作条；Apple：iOS 26 文本编辑菜单——浮在正文上的
        // 液态玻璃胶囊（控件层），高度同 MD3 条（[barHeight]），定位算法不变。
        // iOS / macOS 正文是原生 WebView 平台视图，着色器采不到它，走
        // BackdropFilter 回退。
        child: FushiSkinSwitch(
          material: (BuildContext context) => ReaderSelectionActionBar(
            color:
                theme.popupMenuTheme.color ??
                theme.colorScheme.surfaceContainerHigh,
            items: actionItems,
          ),
          apple: (BuildContext context) => LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return Align(
                alignment: Alignment.center,
                child: GlassContainer(
                  useOwnLayer: true,
                  quality: fushiGlassQuality(overlayContext, prominent: true),
                  settings: fushiGlassSettingsOverPlatformView(overlayContext),
                  shape: const LiquidRoundedSuperellipse(
                    borderRadius: barHeight / 2,
                  ),
                  platformViewBackdrop: fushiGlassOverPlatformView(
                    overlayContext,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4.0),
                    child: ReaderGlassSelectionActionRow(
                      items: actionItems,
                      maxWidth: constraints.maxWidth - 8.0,
                      barHeight: barHeight,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _runSelectionAction(String action) async {
    final ReaderMenuSelection? taken = _selection.takeActionBar();
    if (taken == null) return;
    final ReaderSelectionData data = taken.data;
    if (!mounted) return;
    switch (action) {
      case 'search':
        // Reuse the tap lookup pipeline verbatim: the drag payload IS a
        // ReaderSelectionData, so currentSentence / cue / highlight convergence
        // / popup all behave exactly like a tap-word lookup. The grips are for
        // adjusting the range before lookup; once we converge to the matched
        // word they no longer describe the selection, so drop the grips (the
        // converged highlight stays for the popup).
        await _hideReaderSelectionHandles();
        await _handleTextSelected(data);
        return;
      case 'copy':
        await Clipboard.setData(ClipboardData(text: data.text));
        FushiToast.show(
          msg: t.copied_to_clipboard,
          severity: ToastSeverity.success,
        );
        await _clearReaderAppSelection();
        return;
      case 'share':
        final bool shared = await SelectionExternalActions.instance.shareText(
          data.text,
        );
        if (mounted && !shared) {
          FushiToast.show(
            msg: t.selection_share_failed,
            severity: ToastSeverity.error,
          );
        }
        await _clearReaderAppSelection();
        return;
      case 'webSearch':
        final bool opened = await SelectionExternalActions.instance.searchWeb(
          data.text,
        );
        if (mounted && !opened) {
          FushiToast.show(
            msg: t.selection_web_search_unavailable,
            severity: ToastSeverity.error,
          );
        }
        await _clearReaderAppSelection();
        return;
      case 'annotate':
        await _annotateSelection(taken);
        return;
      case 'favorite':
        await _toggleFavoriteSentence(selection: taken);
        await _clearReaderAppSelection();
        return;
      case 'playFromSentence':
        await _playFromSelectionSentence(data);
        return;
      case 'export':
        // TODO-1366: same backend as desktop (_exportAudiobookClip) but fed from
        // the app-drawn selection payload; clear grips + highlight afterward.
        await _exportAudiobookClipFromSelectionData(data);
        await _clearReaderAppSelection();
        return;
      default:
        return;
    }
  }

  // Clear the reader's app-drawn selection (fushi-selection CSS Custom Highlight)
  // *and* the native selection with it: ReaderSelectionScripts.clearInvocation()
  // runs fushiSelection.clearSelection(), whose first statement is
  // `window.getSelection()?.removeAllRanges()` (reader_selection_scripts.dart
  // `clearSelection`). BUG-1344 depends on that — WKWebView otherwise paints the
  // defocused native selection as a grey block that survives app switching.
  // Best-effort: a half-torn-down WebView throws MissingPluginException on eval;
  // swallow it (nothing to clear).
  Future<void> _clearReaderAppSelection() async {
    _selection.removeActionBar();
    try {
      await _surfaceController?.evaluateJavascript(
        source: ReaderSelectionScripts.clearInvocation(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.clearReaderAppSelection',
        e,
        stack,
      );
    }
  }

  // TODO-954 / BUG-455：把当前**原生选区**（`window.getSelection()`）解析成与 tap 查词
  // （onTextSelected → [_handleTextSelected]）等价的查词状态——currentSentence /
  // [_audiobook.lookupCue] / 选区快照（[ReaderSelectionController.adoptSelectionData]），但**不**触发 highlight / 弹窗 / 暂停。右键「查词」「导出片段」
  // 与移动端原生菜单「查词」都不经 tap 查词，必须显式补这套状态，否则：导出读不到 cue 区间；
  // 查词弹窗顶栏「收藏句子」读 currentSentence 为空 → 误报「未选择句子」(BUG-455)。
  // 用 [ReaderSelectionScripts.nativeSelectionSentenceRangeInvocation] 从原生选区端点算句级
  // normOffset/normLength（复用 tap 路径同一套 JS）；currentSentence 经
  // [ReaderSelectionScripts.resolveCurrentSentenceText] 保证非空（句子优先、派生不出退回
  // 选中词）。返回解析出的 [ReaderSelectionData]；无选区 / 选区文本为空时返回 null（调用方
  // 据此走各自的空选区兜底，查词路径再对 null 退回选中文本本身补满非空契约）。
  Future<ReaderSelectionData?> _fillLookupStateFromNativeSelection() async {
    Object? raw;
    try {
      raw = await _surfaceController?.evaluateJavascript(
        source: ReaderSelectionScripts.nativeSelectionSentenceRangeInvocation(),
      );
    } catch (e, stack) {
      // BUG-005 同根因（TODO-678）：半销毁 WebView / window.fushiSelection 未注入时
      // eval 抛 MissingPluginException / TypeError，且本方法被菜单 fire-and-forget 调用，
      // 异常会逃当前 zone。失败退回 null —— 菜单「查词」调用方据此用 selectedText 兜底
      // 补满 currentSentence 非空契约，导出路径走空选区文案。
      ErrorLogService.instance.log(
        'ReaderFushi.fillLookupStateFromNativeSelection.eval',
        e,
        stack,
      );
      return null;
    }
    if (!mounted) return null;
    Map<String, dynamic>? json;
    if (raw is String) {
      final String trimmed = raw.trim();
      if (trimmed.isNotEmpty && trimmed != 'null') {
        try {
          final Object? decoded = jsonDecode(trimmed);
          if (decoded is Map) json = Map<String, dynamic>.from(decoded);
        } catch (_) {
          json = null;
        }
      }
    } else if (raw is Map) {
      json = Map<String, dynamic>.from(raw);
    }
    if (json == null) return null;
    final ReaderSelectionData data = ReaderSelectionData.fromJson(json);
    if (data.text.isEmpty) return null;

    // TODO-1366：状态填充与移动端拖选菜单「导出片段」共用 _fillLookupStateFromSelectionData
    // （currentSentence 非空契约 + cue + 归一化区间 + 章号）。原生选区路径的选区此刻仍在，
    // 故抽取选区夹带插图（extractNativeImages: true）；移动端自绘拖选无原生选区，传 false。
    await _fillLookupStateFromSelectionData(data, extractNativeImages: true);
    return data;
  }

  /// [data] 所在的有声书句子（cue）。三级回退见 [_fillLookupStateFromSelectionData]
  /// 的注释；查词状态填充与选区操作条「从此句播放」共用这一份解析，两条路径对同一处
  /// 选区永远认同一句。纯查询，不改任何查词状态。
  AudioCue? _cueForSelectionData(ReaderSelectionData data) {
    // 歌词选区自带 cue 身份；只选中跳读灰显行时没有对应的句子，不拿文本去猜。
    final LyricsCueSelection? lyrics = _lyricsSelectionFor(data);
    if (lyrics != null) return lyrics.cues.firstOrNull;
    final List<AudioCue>? allCues = _audioCues.allCues;
    AudioCue? cue = data.audioCuePayload != null && allCues != null
        ? cueForPointerPayload(data.audioCuePayload!, allCues)
        : null;
    // 查词卡顿（P2）：音频坐标反查走 [ReaderAudioCueSet.cueForOffset] 的预解码索引，
    // 本章解码一次，播放器 cue 列表实例或章号变了才重建。
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    cue ??= data.matchableOffset != null && ctrl != null
        ? _audioCues.cueForOffset(
            ctrl.chapterCuesSnapshot,
            _currentChapter,
            MatchableOffset(data.matchableOffset!),
          )
        : null;
    cue ??= _audioCues.srtCueForSentence(data.sentence, _currentChapter);
    return cue;
  }

  /// BUG-6394：在菜单接管选区前确定位置。歌词文档与正文可以不在同一章。
  ReaderMenuSelection _menuSelectionFor(
    ReaderSelectionData data,
    int bodySection,
  ) {
    final LyricsSelectionRows? rows = data.lyricsRows;
    if (!_lyrics.mode && rows == null) {
      return ReaderMenuSelection.body(data, bodySection);
    }
    final EpubBook? book = _session.book;
    if (rows == null || book == null || !_lyrics.mode) {
      return ReaderMenuSelection.lyrics(data, null);
    }
    return ReaderMenuSelection.lyrics(
      data,
      resolveLyricsStudySelection(
        rows: rows,
        window: _lyrics.cueList,
        text: data.text,
        mapFor: (int section) => section >= 0 && section < book.chapters.length
            ? _chapterTextMapFor(section)
            : null,
        chapterOf: (AudioCue cue) =>
            _audioCues.srtChapterOf(cue.sentenceIndex) ??
            _chapterIndexForCue(cue),
      ),
    );
  }

  /// 歌词页选区盖住的 cue；不在歌词模式 / payload 不带行信息时为 null。
  LyricsCueSelection? _lyricsSelectionFor(ReaderSelectionData data) {
    final LyricsSelectionRows? rows = data.lyricsRows;
    if (!_lyrics.mode || rows == null) return null;
    return resolveLyricsCueSelection(
      rows: rows,
      window: _lyrics.cueList,
      text: data.text,
    );
  }

  /// 反馈 C9wcnKaPq_：选区操作条「从此句播放」——触屏上「跳到这句播放」的入口。
  /// 左键 / 单击只查词（合成书与 EPUB 书一致），鼠标有中键（`onPointerSeek`），触屏没有
  /// 中键，于是由「长按句子 → 操作条 → 从此句播放」承担；两种书走同一条路。解析不到
  /// 句子（选区落在无音频的段落）时提示，不静默无反应。
  Future<void> _playFromSelectionSentence(ReaderSelectionData data) async {
    final AudiobookPlayerController? controller = _audiobook.controller;
    await _clearReaderAppSelection();
    if (!mounted || controller == null) return;
    if (!identical(_audiobook.controller, controller)) return;
    final AudioCue? cue = _cueForSelectionData(data);
    if (cue == null) {
      FushiToast.show(
        msg: t.audiobook_play_from_selection_no_cue,
        severity: ToastSeverity.error,
      );
      return;
    }
    controller.playCueAndContinue(cue);
  }

  /// TODO-1366：把一个已解析的 [ReaderSelectionData]（tap 查词 / 移动端拖选菜单 payload /
  /// 原生选区解析结果同构）填进导出/查词所需的选区状态——currentSentence（非空契约）、
  /// [_audiobook.lookupCue]、选区快照（[ReaderSelectionController.adoptSelectionData]：选区 /
  /// 句范围、句偏移、所属章号）——但**不**触发 highlight / 弹窗 / 暂停。
  /// [extractNativeImages] 为 true 时（右键 / 原生 ActionMode 菜单，选区仍是原生选区）额外
  /// 抽取选区夹带的 EPUB 插图；移动端自绘拖选无原生选区，传 false → 插图列表清空（不泄漏
  /// 上一次原生选区抽出的图）。
  Future<void> _fillLookupStateFromSelectionData(
    ReaderSelectionData data, {
    required bool extractNativeImages,
  }) async {
    _applyLookupStateFromSelectionData(data);
    if (!extractNativeImages) return;
    // TODO-1127：与选区状态同批抽取选区里夹带的 EPUB 插图（供片段导出把图渲进卡片）。
    // 抽图要 eval + 读文件 + 降采样；这期间选区状态可能已被点词 / 关弹窗 / 另一次
    // 选区换掉（每个选区写点都换令牌，见 [ReaderSelectionController.imagesOwner]），那就
    // 不是这次选区的图了。
    final Object owner = _selection.imagesOwner;
    final List<({int normOffset, Uint8List bytes})> images =
        await _extractSelectionClipImages();
    _selection.adoptImages(owner, images);
  }

  /// [_fillLookupStateFromSelectionData] 的同步段，也是「选区 → 查词 / 导出状态」的
  /// **唯一写点**：一次写齐 currentSentence、句偏移、音频坐标选区、[_audiobook.lookupCue]、
  /// 学习单位坐标的选区 / 句子范围与所属章号，并清空上一次选区抽出的插图。
  ///
  /// 同步是契约（BUG-4824）：点词查词要在 `await` 词典查询**之前**调它，这一组字段
  /// 才不会出现「新句子 + 新 cue + 旧选区范围」的混合态，连点两个词时先点的那次
  /// 也没有 await 之后的尾段可以盖掉后点的那次。往这里加 await 就把这个保证拆了。
  void _applyLookupStateFromSelectionData(ReaderSelectionData data) {
    // currentSentence 非空契约（与 lookup.part.dart tap 写点一致）：句子优先、退回选中词。
    appModel.currentMediaSource?.setCurrentSentence(
      selection: FushiTextSelection(
        text: ReaderSelectionScripts.resolveCurrentSentenceText(
          data.sentence,
          data.text,
        ),
      ),
    );
    // cue 解析三级回退，从最强的判据开始：
    // ① `audioCuePayload` 是 JS 在点击处直接回传的 **cue 身份**
    //    （`fushiReader.cueIdAtPoint` 的 `{type:'sid'|'frag', id}`），不做任何坐标
    //    运算，对本轮修的「学习单位 / 音频 UTF-16 两套坐标混用」天然免疫；
    // ② 没有 payload 的书（DOM 里不带 cue id）退到按**音频坐标** matchableOffset
    //    在本章 cue 的 fragment 区间里反查——比原先按句子文本找精确；
    // ③ 仍无命中再退到句子文本匹配（[ReaderAudioCueSet.srtCueForSentence]）。
    _audiobook.lookupCue = _cueForSelectionData(data);
    // 选区快照一次写齐（句偏移、音频 / 学习单位坐标的选区与句范围、所属章号），并清空
    // 上一次选区抽出的插图——插图只属于抽出它的那次原生选区，原生选区路径随后由
    // [_fillLookupStateFromSelectionData] 重新抽取。BUG-492：章号快照在 lookupCue 写入
    // 之后取（歌词模式下 [_lookupSectionIndex] 读 lookupCue 的 fragment）。
    _selection.adoptSelectionData(
      data,
      sectionIndex: _lookupSectionIndex,
      lyricsSelection: _lyricsSelectionFor(data),
    );
  }

  /// TODO-1366：移动端拖选菜单「导出片段」。拖选是 app 自绘选区（无原生选区），故从菜单
  /// payload [data]（含句级 normOffset/normLength，与 tap / 原生选区同构）填状态，再走既有
  /// [_exportAudiobookClip] 导出链（四类边界兜底：空选区 / 无音频 / 跨章跨文件 / 可导出
  /// 原样生效）。与桌面右键 / 原生 ActionMode 的「导出片段」共用同一后端动作。
  Future<void> _exportAudiobookClipFromSelectionData(
    ReaderSelectionData data,
  ) async {
    if (data.text.isEmpty) {
      FushiToast.show(
        msg: t.audiobook_export_clip_no_text,
        severity: ToastSeverity.error,
      );
      return;
    }
    await _fillLookupStateFromSelectionData(data, extractNativeImages: false);
    if (!mounted) return;
    _requestAudiobookClipExport();
  }

  /// TODO-1366：只隐藏拖选起止手柄（不清选区 / 高亮）——查词收敛到匹配词后，手柄不再描述
  /// 整段拖选区间，隐藏它们但保留收敛后的查词高亮供弹窗用。半销毁 WebView 上 eval 抛异常，
  /// 吞掉（无手柄可隐藏）。
  Future<void> _hideReaderSelectionHandles() async {
    _selection.removeActionBar();
    try {
      await _surfaceController?.evaluateJavascript(
        source: 'window.fushiSelection.hideSelectionHandles()',
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.hideReaderSelectionHandles',
        e,
        stack,
      );
    }
  }

  /// TODO-1127：从**当前原生选区**抽取夹带的 EPUB 插图字节（供片段导出渲进卡片）。
  /// JS `nativeSelectionImages` 返回图的绝对 URL + 归一化文档位置；这里把每个 URL 经
  /// [_readerImageFileForUrl] 解析成解压目录文件（**不走网络**），读字节、按需降采样
  /// （复用 [downsampleCardScreenshot] 护体积）。裸矢量 `.svg` 文件 `Image.memory` 无法
  /// 解码 → 跳过并记日志（光栅封面 <svg><image> 的内层位图已由 JS 侧解析为真实位图 URL）。
  Future<List<({int normOffset, Uint8List bytes})>>
  _extractSelectionClipImages() async {
    final InAppWebViewController? controller = _surfaceController;
    if (controller == null) {
      return const <({int normOffset, Uint8List bytes})>[];
    }
    Object? raw;
    try {
      raw = await controller.evaluateJavascript(
        source: ReaderSelectionScripts.nativeSelectionImagesInvocation(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.extractSelectionClipImages.eval',
        e,
        stack,
      );
      return const <({int normOffset, Uint8List bytes})>[];
    }
    if (!mounted) return const <({int normOffset, Uint8List bytes})>[];
    final List<({String src, int normOffset})> refs =
        ReaderSelectionScripts.clipSelectionImagesFromResult(raw);
    if (refs.isEmpty) return const <({int normOffset, Uint8List bytes})>[];
    final List<({int normOffset, Uint8List bytes})> images =
        <({int normOffset, Uint8List bytes})>[];
    for (final ({String src, int normOffset}) ref in refs) {
      final File? file = _readerImageFileForUrl(ref.src);
      if (file == null) continue;
      final String ext = p.extension(file.path).toLowerCase();
      if (ext == '.svg') {
        // 裸矢量 SVG：Image.memory 不解码矢量图，跳过（光栅封面内层位图另由 JS 解析）。
        ErrorLogService.instance.log(
          'ReaderFushi.extractSelectionClipImages.skipSvg',
          'skip vector SVG clip image (Image.memory cannot decode): '
              '${file.path}',
          StackTrace.current,
        );
        continue;
      }
      try {
        final Uint8List bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        // 降采样护体积（长边 1000px / JPEG q90，与制卡截图同档）；小图/无法解码时
        // downsampleCardScreenshot 原样返回，绝不把有效插图变空。BUG-933：解码/编码
        // 卸到后台 isolate，避免逐张插图的纯 Dart CPU 阻塞 UI。
        final Uint8List downsampled = await downsampleCardScreenshotAsync(
          bytes,
        );
        images.add((normOffset: ref.normOffset, bytes: downsampled));
      } on NativeLibraryUnavailableError {
        rethrow;
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderFushi.extractSelectionClipImages.read',
          e,
          stack,
        );
      }
    }
    return images;
  }

  // TODO-954：从当前**原生选区**解析句级 cue 区间后走既有导出链 [_exportAudiobookClip]。
  // 右键导出没经过 tap 查词（onTextSelected），故先经 [_fillLookupStateFromNativeSelection]
  // 把 _audiobook.lookupCue / 选区快照 / currentSentence 填成与
  // tap 路径同样的状态（不含 highlight / popup / 暂停）——导出与查词解耦正是本 TODO 的诉求——
  // 让 [_exportAudiobookClip] 的四类边界兜底（空选区 / 无音频 / 跨章跨文件 / 可导出）原样生效。
  Future<void> _exportAudiobookClipFromSelection() async {
    final ReaderSelectionData? data =
        await _fillLookupStateFromNativeSelection();
    if (!mounted) return;
    if (data == null) {
      // 无选区 / 解析失败：走与 _exportAudiobookClip 空选区分支一致的兜底文案。
      FushiToast.show(
        msg: t.audiobook_export_clip_no_text,
        severity: ToastSeverity.error,
      );
      return;
    }
    _requestAudiobookClipExport();
  }

  /// 长按正文图片：弹全局图片动作面板（保存 / 分享，见 image_actions_sheet.dart），
  /// 与缩放看图、插图册、书架端插图册、歌词模式插图同一个面板、同一份动作本体；
  /// 这里只把 fushi.local URL 解析成本书解压目录里的文件。
  Future<void> _showReaderImageActions(String imgUrl) async {
    final File? file = _readerImageFileForUrl(imgUrl);
    if (file == null) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    await showImageActionsSheet(context, file: file);
  }

  /// Windows 右键菜单的「保存图片」：与面板同一份保存实现。
  Future<void> _saveReaderImage(String imgUrl) async {
    final File? file = _readerImageFileForUrl(imgUrl);
    if (file == null) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    await runImageAction(context, ImageAction.save, file);
  }

  /// Windows 右键菜单的「用图片搜索」：与面板同一条裁切 → 确认 → 上传流程。
  Future<void> _searchReaderImage(BuildContext anchor, String imgUrl) async {
    final File? file = _readerImageFileForUrl(imgUrl);
    if (file == null) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!anchor.mounted) return;
    await runImageAction(anchor, ImageAction.search, file);
  }

  Future<void> _copyReaderImageToClipboard(String imgUrl) async {
    final File? file = _readerImageFileForUrl(imgUrl);
    if (file == null) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    await copyImageFileToClipboard(file);
  }

  /// [resolvedFile] 非空 = 兄弟卷插图（BUG-2521）：文件由卷上下文解析、不经本书
  /// 解压目录，右键分享菜单也不挂（它按 [imgUrl] 在本书目录里找文件，找不到）。
  Future<void> _openImageViewer(String imgUrl, {File? resolvedFile}) async {
    final File? file = resolvedFile ?? _readerImageFileForUrl(imgUrl);
    if (file == null) return;
    await _clearReaderAppSelection();
    if (!mounted) return;
    final bool contextMenu = resolvedFile == null;
    // BUG-2208：全屏看图期间停表（路由 pop 后按判据续表）。
    unawaited(
      _studyClock.whilePaused(
        () => Navigator.push(
          context,
          illustrationZoomRoute(
            context,
            (BuildContext routeContext) => ContextMenuTrigger(
              // 右键菜单改由绑定表决定唤出键（默认仍是右键）；右键被别的动作占用时自动让位。
              onInvoke: isWindowsPlatform && contextMenu
                  ? (Offset position) => unawaited(
                      _showReaderImageContextMenuAtGlobalPosition(
                        imgUrl,
                        position,
                        menuContext: routeContext,
                      ),
                    )
                  : null,
              surface: ShortcutSurface.reader,
              // 缩放查看本体与书架端插图册同一份（illustration_zoom_viewer.dart）。
              // 长按（移动端）= 全局图片动作面板；兄弟卷插图也有文件，同样可存。
              child: IllustrationZoomViewer(
                file: file,
                diagnosticTag: 'ReaderFushiPage.imageViewer',
                onLongPress: isWindowsPlatform
                    ? null
                    : () => unawaited(
                        showImageActionsSheet(routeContext, file: file),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── Illustration Gallery (TODO-723) ───────────────────────────────────
  // Browse every image in the book in reading order, with the image(s) in the
  // current chapter marked, scrolled into view on open. Tapping a thumbnail
  // reuses [_openImageViewer] (no second zoom path); "jump to this illustration"
  // reuses [_navigateToChapter] (no second navigation path). Reads
  // [_currentChapter] only -- never writes reader/WebView state.

  /// 揭开一张书中图片的防剧透遮罩（[key] = 归一化 `revealKey`）：内存集 + Drift
  /// `revealed_images` + 正文 WebView 里同一张图当场去模糊。插图册「仍要查看」与
  /// 歌词模式插图大图浏览「点一下揭开」共用这一条，揭开状态在各表面之间一致。
  void _markReaderImageRevealed(String key) {
    _lyrics.illustrations?.syncReveal(key, true);
    if (!_revealedImageKeys.add(key)) return;
    final String? bookUid = _session.uid;
    if (bookUid != null) {
      unawaited(
        appModel.database.markImageRevealed(
          bookUid,
          key,
          DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    unawaited(
      _controller?.evaluateJavascript(
        source:
            '''
      (function() {
        var key = ${jsonEncode(key)};
        if (window.__fushiMarkImageRevealed) {
          window.__fushiMarkImageRevealed(key);
        }
        if (!window.__fushiImageRevealKey) return;
        document.querySelectorAll('img.blurred, svg.blurred').forEach(function(el) {
          if (window.__fushiImageRevealKey(el) === key) el.classList.remove('blurred');
        });
      })();
    ''',
      ),
    );
  }

  Future<void> _openGallery() async {
    final OpenedEpubBook? opened = _session.opened;
    if (opened == null) return;
    final EpubBook book = opened.book;
    await _clearReaderAppSelection();
    if (!mounted) return;
    final List<EpubImageRef> images = await opened.images();
    if (!mounted || !identical(_session.book, book)) return;
    final cue = _lyrics.mode ? _readingPositionFromCurrentCue() : null;
    final int currentChapter = cue?.section ?? _currentChapter;
    final List<TtuTocEntry> toc = _buildTtuToc();
    // 章内位置也要带过去：插图册与书架端插图库用同一把尺判「读到没读到」
    // （BUG-2559）。缓存的分数属于别的章时（刚跳章、还没回报进度）退到章首 0，
    // 与落库时的同款判据一致。
    final int currentNormCharOffset =
        ((cue?.progress ?? _position.state.committedIn(currentChapter).progress)
                    .clamp(0.0, 1.0) *
                10000)
            .round();
    // BUG-2208：插图画廊是从阅读器 push 出去的全页路由，压住期间停表。
    unawaited(
      _studyClock.whilePaused(
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (BuildContext routeContext) => ReaderGalleryPage(
              // 节头用真实章名（TOC 命中）；命不中时页面自己退到「第 N 章」。
              chapterLabelFor: _currentChapterLabelFor,
              // 按目录分节：一个 xhtml 装好几话的书，插图按章内位置归到各话；
              // 连续几页插图同属一话时合成一节。与顶栏章名同一份目录与判据。
              toc: ReaderGalleryToc(
                entries: toc,
                currentEntry: resolveCurrentTocEntry(
                  toc,
                  currentChapter,
                  _tocCharOffsetFor(currentChapter),
                ),
              ),
              images: images,
              currentChapter: currentChapter,
              currentNormCharOffset: currentNormCharOffset,
              blurImages: _settings?.blurImages ?? false,
              revealedImageKeys: _revealedImageKeys,
              unreadOverride: _lyrics.mode
                  ? _lyrics.illustrations?.unreadAt
                  : null,
              onRevealImage: _markReaderImageRevealed,
              onUnrevealImage: (String key) {
                _lyrics.illustrations?.syncReveal(key, false);
                if (!_revealedImageKeys.remove(key)) return;
                final String? bookUid = _session.uid;
                if (bookUid != null) {
                  unawaited(
                    appModel.database.unmarkImageRevealed(bookUid, key),
                  );
                }
                unawaited(
                  _controller?.evaluateJavascript(
                    source:
                        '''
                  (function() {
                    var key = ${jsonEncode(key)};
                    if (window.__fushiUnmarkImageRevealed) {
                      window.__fushiUnmarkImageRevealed(key);
                    }
                    if (!window.__fushiImageRevealKey) return;
                    document.querySelectorAll('img.block-img, svg.block-img').forEach(function(el) {
                      if (window.__fushiImageRevealKey(el) === key) el.classList.add('blurred');
                    });
                  })();
                ''',
                  ),
                );
              },
              fileForRef: (EpubImageRef ref) =>
                  _readerImageFileForUrl(ReaderFushiSource.epubUrl(ref.src)),
              onOpenImage: (EpubImageRef ref) =>
                  _openImageViewer(ReaderFushiSource.epubUrl(ref.src)),
              onJumpTo: (EpubImageRef ref) {
                Navigator.pop(routeContext);
                unawaited(() async {
                  await _recordTextJumpDeparture(source: JumpSource.gallery);
                  await _navigateToChapter(ref.jumpChapterIndex, manual: true);
                }());
              },
              volumeSwitch: _galleryVolumeSwitch(routeContext),
            ),
          ),
        ),
      ),
    );
  }

  // ── Media Notification ────────────────────────────────────────────
  // TODO-291 阶段2：媒体通知的 cue/播放态同步已上移到 [AudiobookSession] 常驻执行。
  // reader 只保留设置开关，翻转后委托 session 装/清通知卡片。

  Future<void> _toggleMediaNotification() async {
    final bool newValue = !appModel.prefsRepo.showMediaNotification;
    await appModel.prefsRepo.setShowMediaNotification(newValue);
    appModel.audiobookHost.audiobookSession.onMediaNotificationToggled(
      enabled: newValue,
    );
  }

  // ── Bottom Chrome ─────────────────────────────────────────────────

  /// 收放控制栏的唯一入口：点正文空白、点状态行 / 页眉 / 顶部进度、快捷键（BUG-1423）
  /// 都走这里。怎么收放只看底栏是哪种形态：
  ///  * 悬浮：用户看到的是 [_chromeTransientVisible]，[_showChrome] 只是「底栏是否启用」
  ///    的持久开关，翻它什么也不会发生，所以进 [_handleFloatingChromeReveal]；
  ///  * 占位：没有临时可见态，由 [_toggleChrome] 收放，正文随预留重排。
  ///
  /// 「悬浮控制栏」开关只定栏浮在正文上还是占位置，不决定点击有没有反应（BUG-6830）。
  void _toggleControlBar() {
    // 顶栏和底栏被关掉：它们不存在，唤不出来（开回来走悬浮球或设置）。
    if (_toolbarsHidden) return;
    if (_bottomBarFloating) {
      // _bottomBarFloating ⇒ _anyChromeFloating，所以这里恒被消费；断言锁住这个
      // 蕴含关系，防止将来有人把 _anyChromeFloating 的定义改窄后此路静默变 no-op。
      final bool handled = _handleFloatingChromeReveal();
      assert(handled, 'a floating bottom bar must enable floating chrome');
      _focusOwnership.reclaim(FocusReclaimCause.chromeToggled);
      return;
    }
    _toggleChrome();
  }

  void _toggleChrome() {
    // 顶栏和底栏被关掉：栏唤不出来也收不起来（本就不在）。
    if (_toolbarsHidden) return;
    _rebuild(() {
      _showChrome = !_showChrome;
    });
    _applyChromeInsets(
      preserveDockedPosition: !_floatingToolbars && !_lyrics.mode,
    );
    // BUG-712 ①：chrome 可见性是 JS 侧点词门控镜像的一半，翻转即同步。
    _syncTapGateJs();
    // TODO-700 T8: the bottom chrome bar is wrapped in ExcludeFocus (see
    // [_buildAudiobookBar]/[_buildSettingsBar]), so its controls are never
    // focus-traversal targets — focus always lives on the reading content
    // ([_focusNode]). Showing the bar must NOT move focus into it (the old
    // `moveFocusToChrome` path is gone): the bar is a touch/mouse + key-glyph
    // surface, not a directional-nav destination. Keeping focus on the content
    // means directional keys keep turning the page and hidden shortcuts are
    // never short-circuited by a focused bar.
    //
    // Cause is [FocusReclaimCause.chromeToggled], NOT `overlayClosed`: the bar is
    // this page's own chrome, not an overlay stacked on top of it, so there is no
    // other legitimate focus owner to yield to. `chromeToggled` therefore skips
    // the strict content-ready/lyrics/caret/popup gating that `overlayClosed`
    // carries — this reclaim is a re-assertion (a no-op when the content already
    // holds focus), and gating it would silently drop the keyboard in lyrics mode
    // or before content is ready.
    _focusOwnership.reclaim(FocusReclaimCause.chromeToggled);
  }

  // ── 关掉顶栏和底栏（悬浮球接管）────────────────────────────────────
  // 偏好 `hide_toolbars`（设置 → 阅读界面，或顶栏 / 底栏 / 悬浮球上的同一颗键）
  // 在应用内悬浮球开着时生效（[readerToolbarsHidden]）：顶栏 / 底栏（含悬浮态临时
  // 唤出）一律不画，任何唤出 / 切换入口（点空白、点顶部进度、M / 手柄 Y、VN 空白
  // 点、歌词 / 双页空白点）都打不开它们。状态镜像在
  // [ReaderChromeController.toolbarsHidden]，布局判据经 [_chromeBarsExpanded]，
  // 点词门控经 [_tapGateChrome]。
  //
  // 出口全在悬浮球上：阅读器场景把返回 / 设置 / 开回栏固定在球上
  // （[kReaderToolbarsTakeoverItems]），球不给「关闭」键
  // （[_buildReaderFloatingBallScene]）；返回键（Esc / 系统返回 / 手柄 B）照常退书。

  /// 按偏好与应用内悬浮球开关同步 [_toolbarsHidden]；没变就什么都不做（偏好仓库
  /// 任一键变化都会调进来）。变了就重下 chrome 预留并重锚（挤压态的栏占位随之
  /// 变化；悬浮态预留恒 0，这里是 no-op），并同步点词门控。[reanchor] 为 false
  /// 时由调用方自己重下预留（设置页的重锚通道）。
  void _syncToolbarsHidden({bool reanchor = true}) {
    if (!mounted) return;
    final bool hidden = readerToolbarsHidden(
      hideToolbarsPreference: ReaderFushiSource.instance.hideToolbars,
      inAppFloatingBallEnabled: appModelNoUpdate.prefsRepo.floatingBallInApp,
    );
    if (_toolbarsHidden == hidden) return;
    _rebuild(() {
      _chrome.toolbarsHidden = hidden;
    });
    if (reanchor) {
      unawaited(
        _applyChromeInsetsAndReanchor().catchError((Object e, StackTrace s) {
          ErrorLogService.instance.log('ReaderFushi.syncToolbarsHidden', e, s);
        }),
      );
    }
    // 点词门控镜像读 [_tapGateChrome]（含栏关掉位），翻转即同步。
    _syncTapGateJs();
  }

  /// 顶栏 / 底栏 / 悬浮球上那颗开关键的执行体。
  Future<void> _setHideToolbars(bool hide) async {
    await setHideReaderToolbars(appModelNoUpdate, hide);
    if (!mounted) return;
    _syncToolbarsHidden();
    _focusOwnership.reclaim(FocusReclaimCause.chromeToggled);
  }

  Future<void> _applyChromeInsets({bool preserveDockedPosition = false}) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null || !_readerContentReady) return;
    final int generation = _navigateGeneration;
    // TODO-975：底栏预留经单一真相源 _readerBottomReserve（悬浮态恒 0、挤压态含底栏高
    // + 系统 inset），取代散落的 `_showChrome ? height+inset : inset` 三元式。
    final double top = _readerTopOffset;
    final double bottom = _readerBottomReserve;
    final double left = _viewport.leftInset;
    final double right = _viewport.rightInset;
    // 下发给 WebView 的 chrome 预留是「正文四边空带」的唯一来源；用户报「悬浮态
    // 顶部空带依旧在」时，导出的诊断日志里能直接看到每次下发的分项，不必再猜。
    studyDiag(
      'chrome',
      'insets top=$top bottom=$bottom left=$left right=$right '
          'sysTop=${_viewport.topInset} sysBottom=${_viewport.bottomInset} '
          'header=$_desktopHeaderReserve progress=$_topProgressReserve '
          'bar=$_bottomChromeReserve footerBand=$_statusFooterBand '
          'floating=$_bottomBarFloating showChrome=$_showChrome',
    );
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        _navigateGeneration == generation &&
        top == _readerTopOffset &&
        bottom == _readerBottomReserve &&
        left == _viewport.leftInset &&
        right == _viewport.rightInset;
    await controller.evaluateJavascript(
      source: ReaderPaginationScripts.setChromeInsetsInvocation(
        top,
        bottom,
        left,
        right,
        preserveDockedPosition,
      ),
    );
    if (!isCurrent()) return;
    // Keep the cursor's "is on the current page" viewport in sync with the chrome
    // (it changes the usable bottom inset) so the next enter()/move() lands inside
    // the visible page, and re-measure the ring for the reflow.
    await controller.evaluateJavascript(
      source: ReaderCaretScripts.initInvocation(
        color: _caretRingColorCss(),
        insetTop: top,
        insetBottom: bottom,
      ),
    );
    if (isCurrent()) await _caretRefresh();
  }

  /// BUG-467（TODO-975 回归修复）：内容首次就绪时确定性补下一次 chrome insets。
  ///
  /// 根因——底栏预留 [_bottomChromeReserve] 经 TODO-975 改为门控 `_hasEverLoaded &&
  /// _showChrome`，但**初始 WebView HTML** 在 [_buildWebView] 里用 `chromeBottomInset:
  /// _readerBottomReserve` 求值时 `_hasEverLoaded` 仍为 false → 初始 HTML 只预留了系统
  /// 底 inset（多数桌面/手势导航机为 0），把底栏高度漏掉。TODO-975 之前的旧式
  /// `_showChrome ? _readerChromeHeight + _viewport.bottomInset : _viewport.bottomInset`
  /// 不依赖 `_hasEverLoaded`、`_showChrome` 默认 true，故首屏即正确预留；而内容就绪后
  /// （`_hasEverLoaded` 翻 true）又**没有任何代码重下 chrome insets**，于是 WebView 永远
  /// 停在「底栏未预留」状态——正文列（尤其竖排 vertical-rl，字形沿物理纵轴流到屏底）
  /// 直接画进底栏区域（BUG-467「文字去到底栏」）。
  ///
  /// 修复：在每个内容首次就绪的落点（`_hasEverLoaded` 翻 true 处）补一次
  /// [_applyChromeInsets]，把此刻已正确的 [_readerBottomReserve]（含底栏高）下发给
  /// WebView。幂等且零行为变化于 975 语义——悬浮态仍预留 0、关进度仍 0，因为读的还是
  /// 同一组派生 getter；只是把「内容就绪后从未补发」这个漏洞补上。歌词模式由
  /// [_applyChromeInsets] 自身的 `_lyrics.mode` 早返回挡掉（歌词走 Flutter 侧 padding）。
  void _reapplyChromeInsetsAfterFirstLoad() {
    unawaited(
      _applyChromeInsets().catchError((Object e, StackTrace s) {
        ErrorLogService.instance.log(
          'ReaderFushi.reapplyChromeInsetsAfterFirstLoad',
          e,
          s,
        );
      }),
    );
  }

  /// TODO-975：预留高发生变化（开/关顶部进度、挤压↔悬浮切换）后，先下发新 chrome
  /// insets，再走样式重锚编排保住连续模式滚动位置。复用 [_reanchorForStyleChange]
  /// 的两阶段 begin→commit + `_reanchorPending` 串行旗（传当前样式 JSON，begin 重设
  /// CSS 是幂等的），避免裸改 inset 引发的 reflow 把 window.scrollY 归零弹回章首。
  /// 分页模式 JS 侧整体 no-op，连续模式才真重锚（与现有重锚路径门控一致）。
  Future<void> _applyChromeInsetsAndReanchor() async {
    await _applyChromeInsets();
    if (!mounted || _controller == null || _settings == null) {
      return;
    }
    await _reanchorForStyleChange(_currentStyleJson());
  }

  // ── Floating chrome reveal (TODO-975) ────────────────────────────────
  // 悬浮模式（顶部进度 / 底栏）：**点击是唯一的开关**——点一下唤出、再点一下收起，
  // 中间不计时、不自动消失（用户 2026-09-14 拍板：悬浮控制栏只认点击，鼠标移动不
  // 得唤出，移动端单击同为开 / 关）。改 _chromeTransientVisible 不改预留高（悬浮恒
  // 0），故纯显隐不重锚。挤压模式不调用这套。
  //
  // 自动收起计时器只剩 VN 推进一条路还在用（[_revealFloatingChromeForVnAdvance]）：
  // 那里「点空白」已被翻页占死，收起没有第二条手势通道，理由见该方法。

  void _cancelChromeAutoHide() => _chrome.cancelAutoHide();

  /// 武装自动收起：计时到点由 [ReaderChromeController] 收起临时可见态并通知重建。
  void _armChromeAutoHide() {
    final int millis = ReaderFushiSource.instance.autoHideChromeMillis;
    _chrome.armAutoHide(Duration(milliseconds: millis));
  }

  /// VN 空白点推进时用的「保证悬浮 chrome 可见并重新计时」——与
  /// [_handleFloatingChromeReveal] 的**区别是不 toggle**：那个是纯开关（点一下开、
  /// 再点一下关），而 VN 空白点是「翻页」，顺手把底栏顶上来只是副作用，绝不能因为
  /// 连点两下就把菜单关掉。
  ///
  /// **全页唯一还武装自动收起的地方**（其余路径按用户 2026-09-14 的裁决改成纯点击
  /// 开关）。VN 例外不是遗留：它把「点空白」整个绑成了翻页，栏被顶出来之后就没有
  /// 第二条手势通道能把它收回去（触屏连快捷键都没有），计时是唯一的出口。
  /// 每次推进都重新 [_armChromeAutoHide]：停手后按设置的时长收起，连续翻页期间常驻。
  void _revealFloatingChromeForVnAdvance() {
    if (!_anyChromeFloating) return;
    if (!_chromeTransientVisible) {
      _rebuild(() {
        _chromeTransientVisible = true;
      });
    }
    _armChromeAutoHide();
  }

  /// 点击空白 / 顶部进度 / 快捷键时调用（仅当存在任一悬浮 chrome）：**纯开关**——
  /// 可见即收起，收起即唤出，且唤出后不武装任何计时器（用户 2026-09-14：栏一旦
  /// 被点出来就留着，只有下一次点击能关掉它）。返回 true 表示本次点击被消费。
  ///
  /// 仍调 [_cancelChromeAutoHide]：VN 推进路径可能刚武装过一次计时，收起时必须把
  /// 它一起停掉，否则计时到点会对着已收起的栏再通知一次。
  bool _handleFloatingChromeReveal() {
    if (!_anyChromeFloating) return false;
    // 栏被关掉：本次点击照样算被消费（不落到别的分支），但栏不出来。
    if (_toolbarsHidden) return true;
    _cancelChromeAutoHide();
    _rebuild(() {
      _chromeTransientVisible = !_chromeTransientVisible;
    });
    return true;
  }

  /// BUG-1195：VN（视觉小说）模式下一次「空白点击」的唯一落点。
  ///
  /// 旧实现在 JS 侧 [_gestureEnd] 里直接 `window.fushiReader.paginate('forward')`
  /// 并 return，抢在查词 / `onTapEmpty` 之前把每一次空白点都吃掉——而 `onTapEmpty`
  /// 是触屏唯一能唤出控制栏的通道，于是 VN 下底栏（悬浮态默认几秒后自动收起）一旦
  /// 收起就永远唤不回来。现在 JS 只回传「这是一次 VN 空白点」，翻页还是唤栏由 Dart
  /// 这个**状态拥有者**判定（chrome 可见性只有 Dart 知道：悬浮态的真值是
  /// `_chromeTransientVisible`，JS 侧 `__fushiTapGate.chrome` 镜像的是 `_showChrome`，
  /// 悬浮态下恒 true，根本区分不出「已自动收起」）。
  ///
  /// 顺带修好一处旧漏：JS 直调 paginate 会丢弃返回值，屏到章末返回 "limit" 也没人
  /// 处理 → VN 点击推进到章末就卡住。现在走 [_paginate] 这个唯一翻页入口，跨章
  /// （[_handlePageTurnLimit]）/ 节流 / caret 重锚全部与滑动、键盘路径一致。
  ///
  /// BUG-1245：悬浮底栏已隐藏时，这一下只唤栏、不推进。用户看到“底栏出来”的同时
  /// 丢掉当前句属于双重副作用；底栏已经可见时，下一次空白点击才推进。
  /// indZkg2A0I：按「点击翻页区域」模板分发一次**没有点到文字**的点击。
  ///
  /// 坐标是视口 CSS 坐标，[viewportWidth] / [viewportHeight] 为 `innerWidth` /
  /// `innerHeight`。命中翻页区就翻页、夺回焦点并返回 true；未命中（模板关闭 / 点在中间 /
  /// 坐标缺失）返回 false，调用方照旧走工具栏分支。三种 view mode 共用 [_paginate]，含义见
  /// reader_tap_zones.dart；歌词覆盖层有自己的桥，不经这里。
  bool _turnPageByTapZone({
    required double? x,
    required double? y,
    required double? viewportWidth,
    required double? viewportHeight,
  }) {
    if (_lyrics.mode) return false;
    final ReaderTapZoneLayout layout = ReaderFushiSource.instance.tapZoneLayout;
    if (layout == ReaderTapZoneLayout.disabled) return false;
    final ({double x, double y})? point = normalizeReaderTapPoint(
      x: x,
      y: y,
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
    );
    if (point == null) return false;
    final ReaderNavigationDirection? direction = readerTapZoneTurn(
      layout,
      x: point.x,
      y: point.y,
      rtl: _isRtlReading,
    );
    if (direction == null) return false;
    // 本次 pointer 手势把 OS 焦点交给了 WebView（BUG-136）。
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    unawaited(_paginate(direction));
    return true;
  }

  /// 正文「空白单击」的唯一语义：JS 选词判空白回传的 `onTapEmpty`，以及「单击查词」
  /// 关闭时落到正文上的 `onTap`（GitHub #3088：关掉单击查词后点正文就是点空白，不能被
  /// 吞掉）。坐标与视口尺寸缺省 ⇒ 不参与点击翻页区域模板（标题行单击）。
  void _handleReaderBlankTap({
    double? x,
    double? y,
    double? viewportWidth,
    double? viewportHeight,
  }) {
    // TODO-1027：有可见查词弹窗时，这一击是 dismiss barrier 转发的真点击命中空白
    // （onDismissBarrierTap → _selectTextAt 命中真空白才 fire onTapEmpty）。此时按
    // barrier 旧语义清整栈（clearDictionaryResult → onAllPopupsDismissed 续播
    // BUG-072 / 保留热槽 BUG-092），不走下面的隐藏控制栏分支。
    if (isDictionaryShown) {
      clearDictionaryResult();
      return;
    }
    // TODO-1366：点空白取消残留的拖选（app 自绘选区 + 起止手柄）。拖选松手弹的
    // 菜单被 dismiss 后不再清选区（留着让用户拖手柄改选），于是「点空白 = 取消选择」
    // 成为自然清除路径；无选区时 clearSelection 是空操作，零副作用。
    unawaited(_clearReaderAppSelection());
    // indZkg2A0I：点击翻页区域模板认领两侧（或上下）三分之一；中间三分之一与
    // 关闭模板时落到下面原来的工具栏分支。查词弹窗在场时上面已经 return，
    // 所以「点空白关弹窗」永远先于翻页。
    if (_turnPageByTapZone(
      x: x,
      y: y,
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
    )) {
      return;
    }
    _toggleControlBar();
    // Tap on empty space handed OS focus to the WebView; reclaim it so
    // ESC still exits the book afterward (BUG-136).
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
  }

  void _handleVnBlankTap() {
    if (_lyrics.mode) return;
    // 与 onTapEmpty 同语义：有可见查词弹窗时，本次点击只清弹窗栈（BUG-072 续播 /
    // BUG-092 热槽），既不翻页也不动控制栏。
    if (isDictionaryShown) {
      clearDictionaryResult();
      return;
    }
    // 与 onTapEmpty 同语义（TODO-1366）：点空白顺带清掉残留的 app 自绘选区。
    _clearReaderAppSelection();
    // 本次 pointer 手势把 OS 焦点交给了 WebView，不夺回 Flutter _focusNode 就收不到
    // ESC（BUG-136）。翻页与唤栏两条分支都要。
    _focusOwnership.reclaim(FocusReclaimCause.gesture);
    // 栏被关掉由决策表裁决（只推进），这里不另开分支。
    dispatchReaderVnBlankTapAction(
      readerVnBlankTapAction(
        chromeExpanded: _showChrome,
        bottomBarFloating: _bottomBarFloating,
        transientVisible: _chromeTransientVisible,
        toolbarsHidden: _toolbarsHidden,
      ),
      expandChrome: _toggleChrome,
      revealChrome: _revealFloatingChromeForVnAdvance,
      advance: () => unawaited(_paginate(ReaderNavigationDirection.forward)),
    );
  }

  /// TODO-693: appUiScale（整体界面缩放）变化时把连续模式阅读位置重锚回原字符，避免
  /// 弹回章节开头。
  ///
  /// 根因：连续模式阅读位置是裸 `window.scrollY`，没有分页模式的
  /// `registerSnapScroll`/`lockRootViewport` 保护。FushiAppUiScale 用新 scale 重建两层
  /// FittedBox/SizedBox → reader 子树（含 WebView 平台视图）box.size 过渡帧抖动 → 击穿
  /// SetSizeDedup → native put_Bounds → WebView2 reflow 把 document scrollY 瞬时归 0；
  /// 归零后连续模式无任何机制拉回，于是被章内 scroll 回传通道（onReaderScroll）当作真实
  /// 滚动落库 progress≈0 → 弹回章节开头。
  ///
  /// 方案（镜像 JS 侧 setChromeInsets 的 `_reanchorPending` 串行契约，Dart 两阶段编排）：
  /// 1. 在缩放重建那一帧**同步**采样首个可见字符偏移并置 `_reanchorPending`
  ///    （[ReaderPaginationScripts.beginUiScaleReanchorInvocation]）——置旗挡住 reflow
  ///    自发的归零 scroll 经 webview.part.dart 的 `_reanchorPending` 守卫不再回传，
  ///    污染不到可信位置 / 落库。
  /// 2. 等过渡帧 settle（box.size 是 FittedBox 逐帧过渡，单帧 rAF 不保证稳定，沿用
  ///    [_syncPageSize] 的 `addPostFrameCallback` settle 时机）后把锚滚回视口首边并清旗
  ///    （[ReaderPaginationScripts.commitUiScaleReanchorInvocation]）。
  ///
  /// 门控（与 [_syncPageSize] / [_applyChromeInsets] / [_refreshProgress] 一致）：控制器
  /// 释放 / 内容未就绪 / 歌词模式 / 恢复期（`_restoreInFlight`）/ 分页模式都不触发。分页
  /// 模式即使误调，JS 侧 `beginUiScaleReanchor` 在分页 `window.fushiReader` 缺席，
  /// `typeof` 守卫使其整体 no-op。
  Future<void> _reanchorContinuousForUiScale() {
    // 实际两阶段编排（门控 → begin → intResult → postFrame → commit）抽到 top-level
    // [runUiScaleReanchorOrchestration]，用回调注入 WebView 求值 / postFrame 调度 /
    // 存活复检 / 错误上报，使其能在 headless 单测下真执行（TODO-697）。这里只负责把本
    // State 的实例字段绑进那些回调，行为与原内联实现逐句等价。
    return runUiScaleReanchorOrchestration(
      // 运行中改缩放：恢复期程序化滚动中不重锚（门控真值表在位置机里）。
      gateAllowed: _position.state.mayReanchor(
        ReanchorKind.uiScale,
        controllerAvailable: _controller != null,
        continuousMode: _settings?.isContinuousMode == true,
      ),
      // 阶段 1：同步采样锚 + 置旗。必须先于过渡帧落地，使后续 reflow 归零 scroll 被
      // _reanchorPending 守卫挡在落库之外。
      evalBegin: () => _controller!.evaluateJavascript(
        source: ReaderPaginationScripts.beginUiScaleReanchorInvocation(),
      ),
      // 阶段 2：等过渡帧 settle 后提交滚动并清旗，并开 settle 窗（B-3）。
      evalCommit: () async {
        await _controller!.evaluateJavascript(
          source: ReaderPaginationScripts.commitUiScaleReanchorInvocation(),
        );
        // TODO-797 同根因 sibling：缩放重锚 commit 清旗后的 settle 尾沿与恢复重锚一样会被
        // reflow 归零落库 progress≈0 → 弹回章首，三条重锚 commit 一律开 settle 窗。
        if (mounted) {
          _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
        }
      },
      schedulePostFrame: (void Function() commit) =>
          WidgetsBinding.instance.addPostFrameCallback((_) => commit()),
      stillAlive: () => mounted && _controller != null,
      onBeginError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('ReaderFushi.reanchorContinuousForUiScale.begin', e, stack),
      onCommitError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('ReaderFushi.reanchorContinuousForUiScale.commit', e, stack),
    );
  }

  /// TODO-718: 退出再进的**恢复完成重锚**（连续模式）。在 [_onRestoreComplete] 里、
  /// `_restoreInFlight` 刚被置 false 之后那一刻调用——此时恢复脚本
  /// （`restoreToCharOffset`/`restoreProgress`）已把视口滚到锚点落定，但随后的 WebView
  /// settle reflow 会把裸 `window.scrollY` 瞬时归 0（连续模式无分页的 snap/lock 保护），
  /// 归零后被 [_handleReaderScroll]（门控已全放行）当真实滚动落库 progress≈0 → 弹回章首。
  ///
  /// 复用与 [_reanchorContinuousForUiScale] 完全相同的两阶段 begin→commit 序列与
  /// `_reanchorPending` 串行旗（[runUiScaleReanchorOrchestration]）：阶段1 同步采样恢复后
  /// 落定的首个可见字符锚 + 置旗（webview.part.dart 的 `_reanchorPending` 守卫挡住归零
  /// scroll 不回传落库），阶段2 等过渡帧 settle 后把锚滚回视口首边并清旗。差异只在门控：
  /// 走 [ReanchorKind.restore]（不看恢复在飞——本路径恰在恢复刚落定那一刻）。
  Future<void> _reanchorContinuousAfterRestore() {
    return runUiScaleReanchorOrchestration(
      // 恢复完成路径专用门控：调用点恰在恢复刚落定那一刻。
      gateAllowed: _position.state.mayReanchor(
        ReanchorKind.restore,
        controllerAvailable: _controller != null,
        continuousMode: _settings?.isContinuousMode == true,
      ),
      // 阶段 1：取恢复自己的精确字符锚 + 置旗。BUG-2652：不能现场采样——iOS 上同一个
      // WKWebView 原地换章后视口头几帧会瞬时读成 0，采到的就是章首（见 JS
      // beginRestoreReanchor）。无精确锚（progress / fragment 恢复）时 JS 退回采样。
      evalBegin: () => _controller!.evaluateJavascript(
        source: ReaderPaginationScripts.beginRestoreReanchorInvocation(),
      ),
      // 阶段 2：等过渡帧 settle 后提交滚动并清旗，并开 settle 窗（B-3）。
      evalCommit: () async {
        await _controller!.evaluateJavascript(
          source: ReaderPaginationScripts.commitUiScaleReanchorInvocation(),
        );
        // TODO-797：commit 清旗后，连续模式 WebView settle reflow 仍会在随后几帧把裸
        // window.scrollY 瞬时归 0，归零 scroll 落库 → 退出再进恒章首。三条重锚 commit 一律
        // 开同一个 settle 窗（以前三处各自手打时间戳，恢复路径漏打过一次）。
        if (mounted) {
          _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
        }
      },
      schedulePostFrame: (void Function() commit) =>
          WidgetsBinding.instance.addPostFrameCallback((_) => commit()),
      stillAlive: () => mounted && _controller != null,
      onBeginError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('ReaderFushi.reanchorContinuousAfterRestore.begin', e, stack),
      onCommitError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('ReaderFushi.reanchorContinuousAfterRestore.commit', e, stack),
      // TODO-933：恢复重锚 commit 清旗后确定性补刷一次进度。根因——_onRestoreComplete 里
      // 紧跟 _reanchorContinuousAfterRestore() 调的首发 _refreshProgress() 撞上 begin 刚同步
      // 置的 _reanchorPending=true，stableProgressInvocation 返 null → 早退 → _progressCurrentChars
      // 保持 null → 顶部进度条隐藏（要滑一下旗清后才出）。这里挂在清旗之后补刷，旗已清不再撞旗，
      // 首屏进度条确定性可见。只此恢复路径补刷；缩放/样式重锚不传 onAfterCommit，行为不变。
      //
      // TODO-1309：连续模式在 commit 清 `_reanchorPending` + 打 B-3 settle 窗**之后**应用
      // 排队的章内精确定位（跨章文本搜索跳转的 scrollToSearchMatch）——此刻已 settle，落点
      // 不会被尾沿 reflow 冲回章首；先应用再补刷，让随后的 _refreshProgress 读到并落库 match
      // 位置（等价于「同章已 settle 时直接 scrollToSearchMatch」那条本就正常的路径）。
      onAfterCommit: () async {
        await _applyPendingPreciseLocate();
        // BUG-2961：恢复重锚的锚是「恢复开始那一刻」的位置（音频跨章时即进章那一句）。
        // 提交与它相隔的帧数没有上界——App 在后台时帧被冻结，提交积压到回前台才执行，
        // 此时音频早已走远，提交把跟随音频的视口拽回旧句。重锚落定后视口归属交还给
        // 跟随音频：正在跟随播放时重新投影到当前 cue（暂停 / 手动翻页 / 未跟随时不动）。
        _audiobook.controller?.resyncReaderToAudio();
        await _refreshProgress();
      },
    );
  }

  /// TODO-736 B-1/B-2（必补点2）：样式变更（字号/字体/主题）两阶段 settle-aware 重锚。
  ///
  /// 由 [_applyStylesLive] 在裸套 CSS 兜底后调用。复用与 [_reanchorContinuousForUiScale]
  /// 完全相同的两阶段 begin→commit 编排（[runUiScaleReanchorOrchestration]）与
  /// `_reanchorPending` 串行旗，差异：
  ///   ① 用样式专用入口 [ReaderPaginationScripts.beginStyleReanchorInvocation]（同步换 CSS
  ///      + 采精确锚 + 失效 metrics + 置旗）/ [commitStyleReanchorInvocation]（settle 后滚回
  ///      + 清旗），**不复用** appUiScale 那对（那对只采锚滚回不换 CSS，改字号会坏）。
  ///   ② 门控走 [ReanchorKind.style]（两种排版模式都放行，不限连续）。
  ///   ③ commit 完成（无论成败）开 settle 窗（[ProgrammaticScrollIssued]，B-3）：窗内
  ///      [_handleReaderScroll] 回传的尾沿 scroll 不采样不落库，
  ///      治 reflow settle 尾沿把瞬态归零 scroll 当真实滚动落库 → 翻页多次改字号跳章首。
  ///
  /// settle 检测沿用 [_syncPageSize] 的单帧 `addPostFrameCallback`（与 TODO-718 编排一致·
  /// 保守首版）。真机若改字号锚偏一点再加多帧探测（follow-up，本次不做）。
  Future<void> _reanchorForStyleChange(String jsonCss) {
    return runUiScaleReanchorOrchestration(
      gateAllowed: _position.state.mayReanchor(
        ReanchorKind.style,
        controllerAvailable: _controller != null,
        continuousMode: _settings?.isContinuousMode == true,
      ),
      // 阶段 1：同步换 CSS + 采精确锚 + 置旗（必须先于 reflow 落地，挡住归零 scroll 污染落库）。
      evalBegin: () => _controller!.evaluateJavascript(
        source: ReaderPaginationScripts.beginStyleReanchorInvocation(jsonCss),
      ),
      // 阶段 2：等过渡帧 settle 后滚回 + 清旗 + 开 settle 窗（B-3）。
      evalCommit: () async {
        await _controller!.evaluateJavascript(
          source: ReaderPaginationScripts.commitStyleReanchorInvocation(),
        );
        // B-3：清旗那一刻开窗（commit 即清 _reanchorPending）。无论 JS 是否真有锚可滚，
        // settle 都已发生。
        if (mounted) {
          _dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));
        }
      },
      schedulePostFrame: (void Function() commit) =>
          WidgetsBinding.instance.addPostFrameCallback((_) => commit()),
      stillAlive: () => mounted && _controller != null,
      onBeginError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('ReaderFushi.reanchorForStyleChange.begin', e, stack),
      onCommitError: (Object e, StackTrace stack) => ErrorLogService.instance
          .log('ReaderFushi.reanchorForStyleChange.commit', e, stack),
    );
  }

  // Shared scaffold for the two bottom chrome bars ([_buildAudiobookBar] /
  // [_buildSettingsBar]): Positioned(bottom) -> ExcludeFocus -> FocusScope ->
  // Column(min) -> ReaderChromeScaler-scaled bar -> bottom-inset ColoredBox.
  //
  // TODO-700 T8: ExcludeFocus removes every bar control from the focus traversal
  // pool so the reading content ([_focusNode]) is the only home for focus. The
  // bar stays operable by touch/mouse but is never a directional-nav destination,
  // so it can neither steal a hidden shortcut nor strand the page-turn keys.
  // _chromeFocusScope is kept as the bar's structural scope; its `.hasFocus` is
  // now always false, which the `gesture` branch of [_canOwnReaderFocus] relies
  // on. The audiobook bar passes a ValueKey so element identity survives the
  // play-bar ↔ settings-bar swap; the settings bar passes none (as before).
  Widget _wrapBottomChromeBar({Key? key, required Widget bar}) {
    return Positioned(
      key: key,
      left: MediaQuery.viewPaddingOf(context).left,
      right: MediaQuery.viewPaddingOf(context).right,
      // 桌面端底栏（有声书播放条）唤出时盖住状态行，但把状态行的文字并进播放条右端
      // （[_buildBarStatusText]）——底部只有一条，而不是播放条 + 状态行叠两条。
      // 竖屏读数独立成行时它并进这块遮罩的最底部（[_statusFooterInBottomBar]），
      // 底栏整体仍贴屏底；只有读数行画在别处时底栏才坐在它的底部带之上。
      bottom: _separatePlaybackStatus && !_statusFooterInBottomBar
          ? _statusFooterPaintedBand
          : 0,
      // BUG-1692：底栏排在 WebView **之后**绘制。不自带 RepaintBoundary 就会并进
      // 页面级 RepaintBoundary 那张 cull rect = 整窗的 PictureLayer，macOS engine
      // 把整窗写进 FlutterMutatorView 的 _hitTestIgnoreRegion，整块 WebView 收不到
      // 任何鼠标事件。包一层让底栏自成一张只覆盖自身高度的图层。
      child: RepaintBoundary(
        child: ExcludeFocus(
          child: FocusScope(
            node: _chromeFocusScope,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ReaderChromeScaler(
                  scale: _readerChromeScale,
                  baseHeight: _ReaderFushiPageState._readerChromeBaseHeight,
                  child: bar,
                ),
                // 竖屏读数行并进这块遮罩的最底部（居中），底栏的背景因此一路盖到
                // 屏底——它自带背景与系统底 inset 带，故与下面那条 inset 垫片
                // 二选一，不会叠两层。
                if (_statusFooterInBottomBar)
                  _buildStatusFooterRow(centered: true)
                else
                  ColoredBox(
                    color: _chromeSurfaceColor(),
                    child: SizedBox(
                      height: _separatePlaybackStatus
                          ? 0
                          : _viewport.bottomInset,
                      width: double.infinity,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomChrome() {
    // 底栏可见性只取决于用户意图（_showChrome）和「首次冷加载是否完成」
    // （_hasEverLoaded，只置 true、从不复位），不再耦合每次切章都会翻转的
    // _readerContentReady。否则切章时 _readerContentReady=false 会把底栏硬卸载
    // 成 SizedBox.shrink()，新章就绪后又突然挂回，造成底栏闪烁。冷启动首章
    // 渲染前 _hasEverLoaded 仍为 false，底栏照旧不显示，行为不变。
    // TODO-975：悬浮模式额外受 _chromeTransientVisible 门控（_bottomBarShouldPaint）；
    // 挤压模式恒随 _hasEverLoaded && _showChrome（旧行为）。
    // 歌词覆盖层在场：底栏排在查词弹层之后（要盖住弹层），却必须在歌词覆盖层之下——
    // 覆盖层自带全套播放控件，⋯ 菜单里是底栏 / 顶栏的全部操作。这里只停画，
    // 预留高不受影响（正文版面不随进出歌词变化）。
    if (_floatingToolbars) return _buildFloatingBottomChrome();
    if (_lyrics.mode || !_bottomBarShouldPaint) {
      return const SizedBox.shrink();
    }
    if (_audiobook.controller != null) {
      return _buildAudiobookBar();
    }
    // 底栏三个槽位（用户在布局编辑器里拖进来的按钮）有货才画；默认布局底栏为空，
    // 全部职能在顶部工具栏 [_buildDesktopHeader]。有声书播放条是媒体传输面，
    // 在场时底栏槽位的按钮并进它的右端（[_buildAudiobookBar]）。
    if (!_bottomSlotsHaveButtons) {
      return const SizedBox.shrink();
    }
    return _buildSettingsBar();
  }

  // ── 按钮布局（ReaderControlLayout，与视频页同一套泛型模型）──────────────

  /// 窄窗（手机竖屏，< [kReaderControlCompactWidth]）用手机那份按钮布局。
  bool get _readerCompactWidth =>
      MediaQuery.sizeOf(context).width < kReaderControlCompactWidth;

  ReaderControlLayout get _controlLayout =>
      appModel.readerControlLayoutFor(compact: _readerCompactWidth);

  /// 工具栏样式：悬浮（默认，M3E floating toolbar）/ 贴边（整宽实体条）。
  String get _toolbarStyle => appModel.prefsRepo.readerToolbarStyle;
  bool get _floatingToolbars => readerToolbarsFloating(_toolbarStyle);

  /// 底部 chrome 的内容高（不含系统底 inset / 状态行带），挤压态据此预留。
  ///
  /// 贴边样式：有声书播放条或底栏槽位有按钮时一条 [_readerChromeHeight]。悬浮
  /// 样式：迷你播放条（按实渲高，随系统字号长高）与底部悬浮工具栏（64）按需叠放，
  /// 中间 8，再加离状态行的外边距 [kReaderFloatingBarMargin]。
  double get _bottomChromeExtent {
    final bool audio = _audiobook.controller != null;
    final bool dock = _bottomSlotsHaveButtons;
    if (!audio && !dock) return 0;
    if (!_floatingToolbars) return _readerChromeHeight;
    double extent = kReaderFloatingBarMargin;
    if (audio) {
      extent += audiobookMiniPlayerScaledExtent(textScaler: _chromeTextScaler);
    }
    if (dock) extent += kFushiFloatingToolbarExtent;
    if (audio && dock) extent += kFushiFloatingToolbarFabGap;
    return extent;
  }

  /// 歌词模式下「歌词 ⇄ 阅读」键被布局放进了「更多」：它是歌词页回正文最直接的
  /// 入口，顶栏强制把它提到常驻位（与旧版窄窗不许折进 ⋮ 同一口径）。
  bool get _modeTogglePromoted =>
      _lyrics.mode &&
      _controlLayout
          .itemsIn(ReaderControlSlot.overflow)
          .contains(ReaderControlItem.modeToggle);

  /// 「更多」溢出菜单里的动作（布局的 overflow 槽，减去被提到常驻位的模式键）。
  /// 两种顶栏都只从这里取，不各自拼接。
  List<ReaderHeaderAction> _overflowControlActions() => <ReaderHeaderAction>[
    for (final ReaderControlItem item in _renderableControlsIn(
      ReaderControlSlot.overflow,
    ))
      if (item != ReaderControlItem.title &&
          !(item == ReaderControlItem.modeToggle && _modeTogglePromoted))
        _readerControlAction(item),
  ];

  /// 按钮的功能分组（M3E button group 的组间留白）：0 导航类 / 1 阅读与工具类 /
  /// 2 有声书类。布局里相邻且同组的按钮并成一组。
  int _readerControlGroup(ReaderControlItem item) => switch (item) {
    ReaderControlItem.navigation ||
    ReaderControlItem.bookmarks ||
    ReaderControlItem.jumpHistory ||
    ReaderControlItem.gallery ||
    ReaderControlItem.statistics => 0,
    ReaderControlItem.audiobook => 2,
    _ when item.isAudiobookTransport => 2,
    _ => 1,
  };

  /// 顶栏「⋯」里恒在的「本作品配置：…」（拍板台 design-avatar-combo-placement ④）：这本书此刻按
  /// 哪几层绑定的哪份组合解析，点开是这部作品的最终生效值表（[showWorkComboDialog]）。解析入参取
  /// 本页进作品会话时登记的那份（[WorkProfileScope.contextOf]），不在这里另判媒体类型 / 语言。
  FushiToolbarItem? _workComboMenuItem() {
    final WorkProfileScope scope = WorkProfileScope.instance;
    final WorkComboContext? work = scope.contextOf(this);
    final ProfileUiState profiles = ref.read(profileViewModelProvider);
    return workComboToolbarItem(
      work: work,
      layers: scope.sessionOf(this)?.layers ?? const {},
      listedNames: <int, String>{
        for (final ProfileRow p in profiles.profiles) p.id: p.name,
      },
      defaultName: profiles.activeProfile?.name ?? '',
      onOpen: () {
        if (work == null) return;
        unawaited(
          showWorkComboDialog(
            context,
            editing: ref.read(profileViewModelProvider.notifier),
            work: work,
            title: _session.book?.title ?? '',
            askName: askWorkComboSaveAsName,
          ),
        );
      },
    );
  }

  /// 桌面顶栏的 ⋮：布局「更多」槽（[_overflowControlActions]）之后跟恒在的「本作品配置」
  /// （[_workComboMenuItem]）。悬浮顶栏把后者放进 `menu:` 固定区，两处取的是同一个来源。
  List<ReaderHeaderAction> _desktopHeaderOverflowActions() =>
      <ReaderHeaderAction>[
        ..._overflowControlActions(),
        if (_workComboMenuItem() case final FushiToolbarItem combo)
          ReaderHeaderAction(
            key: combo.key,
            icon: combo.icon,
            label: combo.label,
            onPressed: combo.onPressed,
          ),
      ];

  FushiToolbarItem _toolbarItem(ReaderHeaderAction a) => a.toToolbarItem();

  /// 把一串按钮按 [_readerControlGroup] 切成相邻同组的若干组。
  List<List<FushiToolbarItem>> _groupedToolbarItems(
    Iterable<ReaderControlItem> items, {
    bool inBottomBar = false,
  }) {
    final List<List<FushiToolbarItem>> groups = <List<FushiToolbarItem>>[];
    int? last;
    for (final ReaderControlItem item in items) {
      if (item == ReaderControlItem.title) continue;
      final int g = _readerControlGroup(item);
      if (last != g || groups.isEmpty) {
        groups.add(<FushiToolbarItem>[]);
        last = g;
      }
      groups.last.add(
        _toolbarItem(_readerControlAction(item, inBottomBar: inBottomBar)),
      );
    }
    return groups;
  }

  /// 悬浮胶囊的配色：跟随阅读纸色调和（纸色上叠一层正文色），让胶囊落在米色 /
  /// 夜间纸上不突兀；选中态取主题（secondaryContainer / Apple 强调色）。
  ///
  /// 「跟随主题」时（非玻璃设计）改用 M3E 阅读配色的 [FushiReaderPalette.chromeContainer]
  /// （neutral 92 / 17，surfaceContainerHigh 一族）：与纸色同色相、层级分明，
  /// 不再是正文色叠灰。
  FushiFloatingToolbarColors _floatingToolbarColors() {
    final Color bg = _themeBackgroundColor();
    final Color fg = _themeTextColor();
    final FushiReaderPalette? palette = _followThemePalette;
    final _ReaderFloatingChromeStyle style = _ReaderFloatingChromeStyle.of(
      context,
    );
    return FushiFloatingToolbarColors(
      container:
          (palette == null ? null : style.paletteContainer(palette)) ??
          Color.alphaBlend(fg.withValues(alpha: style.paperTintAlpha), bg),
      foreground: fg,
    );
  }

  /// 按钮在当前运行态下是否渲染（与布局正交：布局说「放哪」，这里说「此刻有没有」）。
  bool _shouldRenderReaderControl(ReaderControlItem item) {
    switch (item) {
      case ReaderControlItem.back:
      case ReaderControlItem.statistics:
      case ReaderControlItem.studyTimer:
      case ReaderControlItem.title:
      case ReaderControlItem.settings:
        return true;
      // 歌词模式必须挂着有声书控制器（[_toggleLyricsMode] 进入分支的前置），没有
      // 控制器就没有可切的歌词，这颗键整个不出现。
      case ReaderControlItem.modeToggle:
        return _audiobook.controller != null;
      // 章节导航在歌词模式也要在：歌词文档是全书 cue 的连续列表，「跳章」在这里
      // 是把音频定位到该章首句（[_jumpToChapterAnchor] 的歌词分支），不是换文档。
      // 用户反馈「歌词模式没有跳章节按钮」（BUG-2596）——旧码把它和图集一起藏掉。
      case ReaderControlItem.navigation:
        return true;
      // 书签与收藏句：书签需要书的稳定 uid（[_session.uid]），收藏句不需要——uid 缺失时
      // 面板只显示收藏句，按钮照样有用，故恒渲染（歌词模式书签按当前句定位）。
      case ReaderControlItem.bookmarks:
        return true;
      // 跳转记录：没跳转过也照常渲染（动作置灰，见 [_readerControlAction]），入口
      // 不随历史有无忽隐忽现（拍板台 ymMpf0raAu）。
      case ReaderControlItem.jumpHistory:
        return true;
      case ReaderControlItem.gallery:
        return !_lyrics.mode;
      // 「听书」模块关掉时整颗不渲染（不是画一个点了没反应的按钮）。
      case ReaderControlItem.audiobook:
        return _moduleVisibility.isEnabled(ModuleId.listening);
      // 桌面才有窗口可全屏，移动端不渲染这颗按钮。
      case ReaderControlItem.fullscreen:
        return desktopWindowFullscreenSupported;
      case ReaderControlItem.toolbars:
        return true;
      // 有声书传输键：没挂控制器就没有可控的音频，整颗不出现（不论拖在哪个槽）。
      case ReaderControlItem.audiobookPrev:
      case ReaderControlItem.audiobookPlayPause:
      case ReaderControlItem.audiobookNext:
      case ReaderControlItem.audiobookSeekBack:
      case ReaderControlItem.audiobookSeekForward:
      case ReaderControlItem.audiobookFollow:
        return _audiobook.controller != null;
      // 悬浮字幕显示的是有声书当前句：没挂控制器没有可显示的；没有原生悬浮窗后端的
      // 平台（iOS）整颗不出现。
      case ReaderControlItem.floatingLyric:
        return _audiobook.controller != null && FloatingLyricChannel.supported;
    }
  }

  List<ReaderControlItem> _renderableControlsIn(ReaderControlSlot slot) =>
      _controlLayout
          .itemsIn(slot)
          .where(_shouldRenderReaderControl)
          .toList(growable: false);

  bool get _bottomSlotsHaveButtons => ReaderControlSlot.values
      .where((ReaderControlSlot s) => s.isBottom)
      .any((ReaderControlSlot s) => _renderableControlsIn(s).isNotEmpty);

  /// 一颗按钮的动作描述（图标按运行态、文案带快捷键、pinned 决定窄窗是否折进 ⋮）。
  /// 布局只决定它在哪个槽；这里是「按下去干什么」的唯一真相源。
  ///
  /// [inBottomBar]：这颗画在底栏（播放条 / 悬浮工具栏），上一句 / 下一句跟随「反转底栏
  /// 前进后退按钮」——与播放条自带那两颗同一实现（[audiobookSkipKeys]）：箭头不动，动作
  /// 与名称互换。顶栏、悬浮球上的不跟随（那是底栏的设置）。
  ReaderHeaderAction _readerControlAction(
    ReaderControlItem item, {
    bool inBottomBar = false,
  }) {
    final bool lyrics = _lyrics.mode;
    switch (item) {
      case ReaderControlItem.back:
        return ReaderHeaderAction(
          icon: FushiIcons.back,
          label: t.back,
          pinned: true,
          semanticsId: 'fushi.reader.header.back',
          // 与面板「退出」同一条路：maybePop 触发 PopScope → onWillPop
          // （落位置 flush / closeMedia / 关书同步，BUG-782）。
          onPressed: () => unawaited(Navigator.of(context).maybePop()),
        );
      case ReaderControlItem.modeToggle:
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_lyrics_mode_button'),
          icon: lyrics ? FushiIcons.readingMode : FushiIcons.lyrics,
          label: lyrics ? t.book_mode : t.lyrics_mode,
          pinned: lyrics,
          semanticsId: 'fushi.reader.header.lyrics_mode',
          onPressed: () => unawaited(_toggleLyricsMode()),
        );
      case ReaderControlItem.navigation:
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_navigation_button'),
          icon: FushiIcons.bulletList,
          label: t.section_navigation,
          tooltip: _shortcutTooltip(
            t.section_navigation,
            ShortcutAction.readerOpenNavigation,
          ),
          pinned: true,
          semanticsId: 'fushi.reader.header.navigation',
          onPressed: () =>
              unawaited(_showAppearanceSheet(initialSubPage: 'location')),
        );
      case ReaderControlItem.bookmarks:
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_bookmarks_button'),
          icon: FushiIcons.bookmark,
          label: t.reader_control_bookmarks,
          semanticsId: 'fushi.reader.header.bookmarks',
          onPressed: () => unawaited(
            _showAppearanceSheet(initialSubPage: _kReaderNavSubPageBookmarks),
          ),
        );
      case ReaderControlItem.jumpHistory:
        // 还没有跳转记录：按钮 / 菜单项照常列出、置灰（onPressed = null），与歌词
        // 模式的 [LyricsControlItem.jumpHistory] 一致。
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_jump_history_button'),
          icon: FushiIcons.history,
          label: t.media_jump_history_title,
          semanticsId: 'fushi.reader.header.jump_history',
          onPressed: _jumpHistory.isEmpty
              ? null
              : () => unawaited(_openJumpHistoryPanel()),
        );
      case ReaderControlItem.gallery:
        return ReaderHeaderAction(
          icon: FushiIcons.collections,
          label: t.reader_gallery_tooltip,
          tooltip: _shortcutTooltip(
            t.reader_gallery_tooltip,
            ShortcutAction.readerOpenGallery,
          ),
          onPressed: _openGallery,
        );
      case ReaderControlItem.statistics:
        return ReaderHeaderAction(
          icon: FushiIcons.statistics,
          label: t.reading_statistics,
          tooltip: _shortcutTooltip(
            t.reading_statistics,
            ShortcutAction.readerOpenStatistics,
          ),
          semanticsId: 'fushi.reader.header.statistics',
          onPressed: _openReadingStatistics,
        );
      case ReaderControlItem.studyTimer:
        // 与状态行计时键 [ReaderStudyClockButton]、快捷键同一入口；图标按手动暂停
        // 旗换（[_studyClock.toggleManualPause] 经 _rebuild 翻旗，顶栏 / 悬浮球
        // 随之重建），文案是「按下去会怎样」。
        final bool paused = _studyClock.manualPause;
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_study_timer_button'),
          icon: paused ? FushiIcons.timerOff : FushiIcons.timer,
          label: paused
              ? t.reader_stats_clock_resume
              : t.reader_stats_clock_pause,
          tooltip: _shortcutTooltip(
            paused ? t.reader_stats_clock_resume : t.reader_stats_clock_pause,
            ShortcutAction.readerToggleStudyClock,
          ),
          semanticsId: 'fushi.reader.control.study_timer',
          onPressed: _studyClock.toggleManualPause,
        );
      case ReaderControlItem.title:
        // 书名不是按钮：顶栏由 showsTitle 决定画不画，底栏槽位不接受它。
        return ReaderHeaderAction(
          icon: FushiIcons.title,
          label: _session.book?.title ?? '',
          onPressed: null,
        );
      case ReaderControlItem.audiobook:
        return ReaderHeaderAction(
          icon: FushiIcons.audiobook,
          label: t.section_audiobook,
          tooltip: _shortcutTooltip(
            t.section_audiobook,
            ShortcutAction.readerOpenAudiobook,
          ),
          semanticsId: 'fushi.reader.header.audiobook',
          // 已挂有声书（含 TTS 朗读）→ 侧栏面板；没有 → 听书入口（朗读 / 导入）。
          onPressed: _audiobook.controller != null
              ? () =>
                    unawaited(_showAppearanceSheet(initialSubPage: 'audiobook'))
              : _openListenEntry,
        );
      case ReaderControlItem.fullscreen:
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_fullscreen_button'),
          icon: _viewport.windowFullscreen
              ? FushiIcons.fullscreenExit
              : FushiIcons.fullscreen,
          label: t.shortcut_action_global_toggle_fullscreen,
          semanticsId: 'fushi.reader.bottom.fullscreen',
          onPressed: () => unawaited(_changeReaderWindowFullscreen()),
        );
      case ReaderControlItem.toolbars:
        // 栏里的这颗只会在「栏还在」时被看见；栏关掉后它被固定在悬浮球上
        // （[kReaderToolbarsTakeoverItems]），那时就是开回栏的入口。图标 / 文案按
        // 运行态给出「按下去会怎样」。
        final bool hidden = _toolbarsHidden;
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_toolbars_button'),
          icon: hidden ? FushiIcons.webAsset : FushiIcons.webAssetOff,
          label: hidden ? t.reader_toolbars_show : t.reader_toolbars_hide,
          semanticsId: 'fushi.reader.control.toolbars',
          onPressed: () => unawaited(_setHideToolbars(!hidden)),
        );
      case ReaderControlItem.settings:
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_settings_button'),
          icon: FushiIcons.settings,
          label: t.reader_settings_section,
          tooltip: _shortcutTooltip(
            t.reader_settings_section,
            ShortcutAction.readerOpenMenu,
          ),
          pinned: true,
          semanticsId: 'fushi.reader.bottom.settings',
          onPressed: () => unawaited(_showAppearanceSheet()),
        );
      // ── 有声书传输键：语义与底栏播放条 [AudiobookPlayBar] 逐颗对齐——上一句 /
      // 下一句跟随「跳转方式」偏好（0 = 按句，N = 按 N 秒），播放键按运行态换图标
      // （页面经 [ReaderAudiobookBinding] 的 chrome 监听在播放态翻转时重建）。渲染门保证
      // 这里的控制器非空。
      case ReaderControlItem.audiobookPrev:
      case ReaderControlItem.audiobookNext:
        final bool previous = item == ReaderControlItem.audiobookPrev;
        final ({AudiobookSkipKey left, AudiobookSkipKey right}) keys =
            audiobookSkipKeys(
              controller: _audiobook.controller!,
              skipActionSeconds: ReaderFushiSource.instance.skipActionSeconds,
              invertSkip:
                  inBottomBar &&
                  ReaderFushiSource.instance.invertAudiobookSkipDirection,
            );
        final AudiobookSkipKey key = previous ? keys.left : keys.right;
        return ReaderHeaderAction(
          icon: key.icon,
          label: key.tooltip,
          semanticsId: previous
              ? 'fushi.reader.control.audiobook_prev'
              : 'fushi.reader.control.audiobook_next',
          onPressed: key.onPressed,
        );
      case ReaderControlItem.audiobookPlayPause:
        final bool playing = _audiobook.controller!.isPlaying;
        return ReaderHeaderAction(
          icon: playing ? FushiIcons.pause : FushiIcons.play,
          label: playing ? t.pause : t.play,
          semanticsId: 'fushi.reader.control.audiobook_play_pause',
          onPressed: () => unawaited(_audiobook.controller!.togglePlayPause()),
        );
      case ReaderControlItem.audiobookSeekBack:
        return ReaderHeaderAction(
          icon: FushiIcons.replay10,
          label: '-10s',
          semanticsId: 'fushi.reader.control.audiobook_seek_back',
          onPressed: () => unawaited(_audiobook.controller!.seekRelative(-10)),
        );
      case ReaderControlItem.audiobookSeekForward:
        return ReaderHeaderAction(
          icon: FushiIcons.forward10,
          label: '+10s',
          semanticsId: 'fushi.reader.control.audiobook_seek_forward',
          onPressed: () => unawaited(_audiobook.controller!.seekRelative(10)),
        );
      case ReaderControlItem.audiobookFollow:
        final bool on = _audiobook.controller!.followAudio.value;
        return ReaderHeaderAction(
          icon: on ? FushiIcons.link : FushiIcons.linkOff,
          label: on ? t.follow_audio_on_tooltip : t.follow_audio_off_tooltip,
          semanticsId: 'fushi.reader.control.audiobook_follow',
          onPressed: () => _audiobook.controller!.setFollowAudio(!on),
        );
      case ReaderControlItem.floatingLyric:
        // 与阅读设置里的「显示悬浮字幕」同一个入口（[_toggleFloatingLyric]：拉起 /
        // 收起 + 偏好读写 + 失败提示，成功后 _rebuild 换图标）。
        final bool on = ref
            .read(preferencesRepositoryProvider)
            .showFloatingLyric;
        return ReaderHeaderAction(
          key: const ValueKey<String>('fushi_reader_floating_lyric_button'),
          icon: on ? FushiIcons.subtitles : FushiIcons.subtitlesOff,
          label: t.floating_lyric_toggle_action,
          semanticsId: 'fushi.reader.control.floating_lyric',
          onPressed: () => unawaited(_toggleFloatingLyric()),
        );
    }
  }

  List<ReaderHeaderAction> _readerControlActionsIn(ReaderControlSlot slot) =>
      <ReaderHeaderAction>[
        for (final ReaderControlItem item in _renderableControlsIn(slot))
          if (item != ReaderControlItem.title) _readerControlAction(item),
      ];

  /// 底栏槽位里的一颗按钮（与顶栏同款图标按钮）。
  Widget _readerControlButton(ReaderHeaderAction a) =>
      a.toButton(color: _themeTextColor());

  /// 底栏三槽（左 / 中 / 右）排成一行：`[左…] Spacer [中…] Spacer [右…]`；
  /// 中槽为空时只剩左右两端。
  List<Widget> _bottomSlotButtons() {
    final List<ReaderHeaderAction> left = _readerControlActionsIn(
      ReaderControlSlot.bottomLeft,
    );
    final List<ReaderHeaderAction> center = _readerControlActionsIn(
      ReaderControlSlot.bottomCenter,
    );
    final List<ReaderHeaderAction> right = _readerControlActionsIn(
      ReaderControlSlot.bottomRight,
    );
    return <Widget>[
      for (final ReaderHeaderAction a in left) _readerControlButton(a),
      const Spacer(),
      for (final ReaderHeaderAction a in center) _readerControlButton(a),
      if (center.isNotEmpty) const Spacer(),
      for (final ReaderHeaderAction a in right) _readerControlButton(a),
    ];
  }

  Widget _buildAudiobookBar() {
    final AudiobookPlayerController ctrl = _audiobook.controller!;
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        return _wrapBottomChromeBar(
          key: const ValueKey<String>('fushi_play_bar'),
          bar: AudiobookPlayBar(
            controller: ctrl,
            skipActionSeconds: ReaderFushiSource.instance.skipActionSeconds,
            onOpenSettings: () =>
                unawaited(_showAppearanceSheet(initialSubPage: 'audiobook')),
            onOpenCueList: () => unawaited(_openAudiobookCues()),
            backgroundColor: _chromeSurfaceColor(),
            foregroundColor: _themeTextColor(),
            reversed: appModel.prefsRepo.reverseReaderBottomBar,
            // TODO-830: per-reader 功能反转（getter 内部走 readerSettings?
            // 分层，否则退化全局）；与 reversed 的位置镜像维度正交。
            invertSkip: ReaderFushiSource.instance.invertAudiobookSkipDirection,
            omitKeys: _audiobookKeysInBottomSlots(),
            leading: _bottomSlotBarButtons(
              ReaderControlSlot.bottomLeft,
              only: (ReaderControlItem item) => item.audiobookBarKey != null,
            ),
            center: _bottomSlotBarButtons(
              ReaderControlSlot.bottomCenter,
              only: (ReaderControlItem item) => item.audiobookBarKey != null,
            ),
            // 桌面端：播放条唤出时覆盖状态行，阅读追踪 / 进度并进条右端。
            // 底栏槽位里的按钮并进播放条右端（播放条在场时底栏只有这一条），
            // 状态读数仍在最右——它单独走 trailingStatus，拿到条尾真实剩余宽度
            // 按实测宽度降级 / 缩放，不进按钮那段横向滚动容器（那里宽度无界）。
            trailing: _buildAudiobookBarTrailing(ctrl),
            trailingStatus: _playbackStatusInline
                ? _buildBarStatusText()
                : null,
            showSettingsButton: !_desktopChromeEnabled,
          ),
        );
      },
    );
  }

  /// 用户摆进底栏槽位 [slot] 的按钮，[only] 筛掉不在这里画的。
  List<Widget> _bottomSlotBarButtons(
    ReaderControlSlot slot, {
    required bool Function(ReaderControlItem item) only,
  }) => <Widget>[
    for (final ReaderControlItem item in _renderableControlsIn(slot))
      if (item != ReaderControlItem.title && only(item))
        _readerControlButton(_readerControlAction(item, inBottomBar: true)),
  ];

  /// 用户单独摆进底栏的播放条自带键（上一句 / 播放 / 下一句 / 跟随）：按用户摆的位置画，
  /// 播放条就不再画自己那颗，两种底栏样式同一条规则（拍板 CfPoi106am-layout）。没单独摆的
  /// 仍由播放条画，哪颗都不会两份、也不会一份都没有。
  Set<AudiobookBarKey> _audiobookKeysInBottomSlots() => <AudiobookBarKey>{
    for (final ReaderControlSlot slot in ReaderControlSlot.values)
      if (slot.isBottom)
        for (final ReaderControlItem item in _renderableControlsIn(slot))
          ?item.audiobookBarKey,
  };

  /// 播放条右端：右槽的全部按钮，以及左 / 中槽里除传输键之外的（传输键在条上有自己的
  /// 位置，见 [AudiobookPlayBar.leading]；其余的放不下时在这里横滚）。
  Widget _buildAudiobookBarTrailing(AudiobookPlayerController ctrl) {
    final List<Widget> buttons = <Widget>[
      for (final ReaderControlSlot slot in ReaderControlSlot.values)
        if (slot.isBottom)
          ..._bottomSlotBarButtons(
            slot,
            only: (ReaderControlItem item) =>
                slot == ReaderControlSlot.bottomRight ||
                item.audiobookBarKey == null,
          ),
      // TTS 朗读：播放条上直接换声音（不必进面板 / 设置页）。
      if (_ttsReadAlong != null)
        _readerControlButton(
          ReaderHeaderAction(
            key: const ValueKey<String>('fushi_play_bar_tts_voice_switch'),
            icon: FushiIcons.voice,
            label: t.audiobook_tts_voices_section,
            tooltip:
                '${t.audiobook_tts_voices_section}: '
                '${ttsVoiceDisplayName(_ttsReadAlong!.preset)}',
            onPressed: () => unawaited(_openTtsVoiceQuickSwitch()),
          ),
        ),
      Builder(
        builder: (BuildContext anchor) =>
            _readerControlButton(_volumeAction(ctrl, anchor)),
      ),
    ];
    return Row(mainAxisSize: MainAxisSize.min, children: buttons);
  }

  ReaderHeaderAction _volumeAction(
    AudiobookPlayerController ctrl,
    BuildContext anchor,
  ) => ReaderHeaderAction(
    key: const ValueKey<String>('fushi_play_bar_volume'),
    icon: ctrl.volume <= 0 ? FushiIcons.volumeOff : FushiIcons.volumeUp,
    label: t.audio_volume,
    tooltip: '${t.audio_volume} ${AudiobookVolumeSlider.format(ctrl.volume)}',
    opensMenu: true,
    onPressed: () => unawaited(_showAudiobookVolume(ctrl, anchor)),
  );

  Future<void> _showAudiobookVolume(
    AudiobookPlayerController ctrl,
    BuildContext anchor,
  ) async {
    if (!mounted || !anchor.mounted) return;
    await _studyClock.whilePaused(
      () => showLyricsAnchoredPanel(
        anchorContext: anchor,
        builder: (BuildContext context) => ListenableBuilder(
          listenable: ctrl,
          builder: (BuildContext context, Widget? child) =>
              AudiobookVolumePanel(
                volume: ctrl.volume,
                onChanged: (double value) => unawaited(ctrl.setVolume(value)),
              ),
        ),
      ),
    );
  }

  /// 悬浮球的阅读器场景按钮（docs/specs/2026-09-28-floating-ball.md）：按钮布局
  /// 里的每颗按钮（书名除外）都能放进球，放哪几颗由 设置 → 悬浮球 → 阅读器 决定
  /// （出厂是有声书的上一句 / 播放暂停 / 下一句），执行体与顶栏 / 底栏同一个
  /// [_readerControlAction]。首章加载前不给按钮；此刻渲染不了的按钮（例如书没挂
  /// 有声书时的传输键）不登记，宿主就跳过它。球本身画在根上的应用内悬浮球宿主里。
  ///
  /// 顶栏和底栏被关掉时球接管它们：[kReaderToolbarsTakeoverItems]（返回 / 设置 /
  /// 开回栏）不看勾选固定在球上，歌词模式再加模式切换键（顶栏在歌词模式也强制
  /// 保留它：那是回正文最直接的入口）；宿主据此不给「关闭悬浮球」。
  /// 悬浮球 AI 上下文用的 mm:ss（超过一小时为 h:mm:ss）。
  String _formatAiContextDuration(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final int h = d.inHours;
    final String mmss = '${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
    return h > 0 ? '$h:$mmss' : mmss;
  }

  /// AI 助手的阅读器上下文（当前书和位置，spec §6.4）：悬浮球场景与顶栏「问 AI」
  /// 共用这一份。
  Map<String, Object?> _readerAiContext() {
    final AudiobookPlayerController? audio = _audiobook.controller;
    final int pct =
        ((_position.state.committed?.progress ?? 0).clamp(0.0, 1.0) * 100)
            .round();
    return <String, Object?>{
      'itemKind': 'book',
      'itemId': _session.uid ?? widget.bookKey,
      'itemTitle': _session.book?.title,
      'position': 'chapter ${_currentChapter + 1} · $pct%',
      if (audio != null && audio.isPlaying)
        // 汇点：AI 上下文里的播放位置文本（显示）。
        'audiobookPosition': _formatAiContextDuration(
          Duration(milliseconds: audio.globalPosition.sinkMs),
        ),
    };
  }

  Widget _buildReaderFloatingBallScene() {
    return FloatingBallScene(
      scope: FloatingBallScope.reader,
      aiContext: _readerAiContext,
      pinnedIds: <String>[
        if (_hasEverLoaded && _toolbarsHidden) ...<String>[
          for (final ReaderControlItem item in kReaderToolbarsTakeoverItems)
            item.storageValue,
          if (_lyrics.mode) ReaderControlItem.modeToggle.storageValue,
        ],
      ],
      actions: <String, ReaderHeaderAction>{
        if (_hasEverLoaded)
          for (final ReaderControlItem item in ReaderControlItem.values)
            if (item != ReaderControlItem.title &&
                _shouldRenderReaderControl(item))
              item.storageValue: _readerControlAction(item),
      },
    );
  }

  /// 小说页的窗口全屏切换（底栏按钮的执行体）。
  ///
  /// 与漫画页 `_changeMangaFullscreen` 同一范式：**先读 native 真值再取反**，而不是翻
  /// 自己那份镜像——用户可能刚用快捷键（默认 F11）切过，镜像会落后，按镜像取反就会
  /// 出现「点一下没反应、要点两下」。镜像只用来选图标。
  ///
  /// 串行闸 [ReaderViewportController.beginFullscreenTransition] 挡住 native 往返
  /// 期间的重入；按钮本身不置灰（状态更新常早于 finally 清闸，置灰会让按钮闪一下）。
  Future<void> _changeReaderWindowFullscreen() async {
    if (!desktopWindowFullscreenSupported ||
        !_viewport.beginFullscreenTransition()) {
      return;
    }
    try {
      final bool next =
          !((await readDesktopWindowFullscreen()) ??
              _viewport.windowFullscreen);
      if (!mounted) return;
      final bool? applied = await setDesktopWindowFullscreen(next);
      if (!mounted || applied == null) return;
      if (_viewport.windowFullscreen != applied) {
        _rebuild(() => _viewport.adoptWindowFullscreen(applied));
      }
    } finally {
      _viewport.endFullscreenTransition();
    }
  }

  /// 「返回上一级」在小说页的最后一级：**先退窗口全屏，没有全屏才退书**。
  ///
  /// 用户裁定 Esc 也要能退全屏。放在退书之前是唯一合理的次序——全屏是盖在书上面的一层
  /// 呈现态，而「返回」在本页一贯是「退掉最上面那层」（词典弹窗先于退书是同一条阶梯）。
  /// 漫画页的 PopScope 里有等价的一级，视频页则由它自己的全屏路由阶梯负责。
  ///
  /// [Navigator.of] 必须在第一个 await **之前**取：await 之后 context 可能已失效，
  /// 跨 async gap 用 BuildContext 是 lint 明令禁止的（也确实会炸）。
  Future<void> _exitWindowFullscreenOrPopReader() async {
    final NavigatorState navigator = Navigator.of(context);
    if (await exitWindowFullscreenIfActive()) {
      // 镜像必须在**这条**路径上也复位。只在按钮那条成功路径上复位是不够的：Esc 退掉
      // 的是同一个全屏，不同步的话底栏图标会稳定停在「退出全屏」上，而窗口早已不是全屏
      // 了 —— 图标撒谎，而且不会自愈（下一次按按钮读的是 native 真值，图标只是在那之后
      // 才碰巧变对）。
      if (mounted && _viewport.windowFullscreen) {
        _rebuild(() => _viewport.adoptWindowFullscreen(false));
      }
      return;
    }
    if (!mounted) return;
    await navigator.maybePop();
  }

  /// 程序化「退出书籍」：面板「退出」按钮、重导入后正文作废等**明确要离开本书**
  /// 的路径一律走这里，而不是裸 `maybePop()`。
  ///
  /// 仍然走 `maybePop()`（不绕过 PopScope → onWillPop 的 flush / closeMedia /
  /// 关书同步，BUG-782），只是在途期间挂上 [_exitBookRequested]，让 PopScope 里
  /// 的返回阶梯（[resolveReaderBackStep]：词典弹窗先关）只拦用户的路由返回、不把
  /// 显式退书截成「关弹窗」。旗标在 `maybePop()` 完成后立即撤下：PopScope 回调是在
  /// `maybePop()` 内部同一调用链里被调用的；若顶上压着别的路由（`maybePop` 弹的是
  /// 它），旗标也不会残留去影响之后的系统返回。
  ///
  /// 退出时**不**先关歌词层：那会把持久化的 lyrics_mode 写成 false，重开书就不再
  /// 恢复歌词模式（BUG-785）。歌词模式期间的正文面脱开由 dispose 撤销。
  Future<void> _exitReaderBook() async {
    final NavigatorState navigator = Navigator.of(context);
    _exitBookRequested = true;
    try {
      await navigator.maybePop();
    } finally {
      _exitBookRequested = false;
    }
  }

  /// 进页时把底栏全屏按钮的图标镜像对到 native 真值一次。
  ///
  /// 没有这一次读取，「在别处（漫画页 / 视频页 / 上一本书）进的全屏里打开本书」会让图标
  /// 从第一帧起就是错的 —— 镜像默认 false，而窗口是全屏的。漫画页的
  /// `_readInitialFullscreenState` 是同一件事的同一份做法。
  ///
  /// 只读不写：读到什么就照着画什么图标，绝不在进页时替用户改窗口状态。
  Future<void> _readInitialWindowFullscreenState() async {
    final bool? fullscreen = await readDesktopWindowFullscreen();
    if (!mounted ||
        fullscreen == null ||
        fullscreen == _viewport.windowFullscreen) {
      return;
    }
    _rebuild(() => _viewport.adoptWindowFullscreen(fullscreen));
  }

  /// 底栏（无有声书播放条时）：只在用户把按钮拖进底栏槽位后才出现，内容全部
  /// 来自 [ReaderControlLayout]（默认布局底栏为空，职能都在顶部工具栏）。
  /// 「反转底栏」（reverseReaderBottomBar）仍是整体镜像。
  Widget _buildSettingsBar() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool reversed = appModel.prefsRepo.reverseReaderBottomBar;
    final List<Widget> barItems = _bottomSlotButtons();
    return _wrapBottomChromeBar(
      key: const ValueKey<String>('fushi_reader_bottom_slots_bar'),
      bar: ColoredBox(
        color: _chromeSurfaceColor(),
        child: SizedBox(
          height: _ReaderFushiPageState._readerChromeBaseHeight,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
            child: Row(
              children: reversed ? barItems.reversed.toList() : barItems,
            ),
          ),
        ),
      ),
    );
  }

  // TODO-796: resolve a TOC entry's href to its spine chapter index through the
  // same canonicalization [EpubBook.resolveInternalLink] uses, so a cover/front-
  // matter entry whose href differs only by `./` / `%xx` / case is matched (not
  // dropped, which used to shove the real first chapter into row 0 and make a
  // "Cover" tap jump to chapter 1).
  int _tocHrefToChapterIndex(String? href) {
    if (_session.book == null) return -1;
    return _session.book!.chapterIndexForHref(href);
  }

  Future<void> _showAppearanceSheet({
    String? initialSubPage,
    String? initialSettingsTab,
  }) async {
    // 2026-10 整合：导航 / 有声书 / 阅读设置 / 统计四类侧板同一时刻只开一个，
    // 统一走 [_openReaderPanel]（面板开着时只原地换内容，见 [ReaderPanelSwitcher]）。
    final String kind = switch (initialSubPage) {
      'location' => _kReaderPanelNavigation,
      _kReaderNavSubPageBookmarks => _kReaderPanelNavigation,
      'audiobook' when _audiobook.controller != null => _kReaderPanelAudiobook,
      _ => _kReaderPanelSettings,
    };
    await _openReaderPanel(
      kind,
      initialSettingsTab: initialSettingsTab,
      navLanding: initialSubPage == _kReaderNavSubPageBookmarks
          ? _ReaderNavLanding.bookmarks
          : _ReaderNavLanding.contents,
    );
  }

  /// 有声书面板的「字幕」页（贴边播放条的字幕列表键、歌词模式「更多」里的同名项）。
  Future<void> _openAudiobookCues() =>
      _openReaderPanel(_kReaderPanelAudiobook, audiobookCues: true);

  /// 打开（或原地切换到）[kind] 面板。
  ///
  /// 面板已开着 → 只改种类（[ReaderPanelController.switchTo]），路由不动、内容交叉淡入（约定「从一个切到
  /// 另一个不关再开」）。否则开一条侧板路由（宽窗贴边 / 窄窗底部 sheet，各平台
  /// 共用；停靠边是用户在设置页头换过的那一侧，默认右）。
  ///
  /// 停表：导航 / 有声书 / 设置压着正文期间停表（BUG-2208），统计侧板不停表
  /// （它自己画实时秒表）——按当前种类实时持有 / 释放阅读时钟的一层停表
  /// （[ReaderPanelController.attach]），切换种类时跟着变。
  ///
  /// [navLanding]：导航面板直接落在哪一页（工具栏「书签」键 → 书签段；歌词模式
  /// 「进度跳转」键 → 「按字数跳转」所在的搜索页）。只作用于本次会话里**第一次**
  /// 构建的导航内容——用户随后在面板间切走再切回导航时按普通导航打开。面板已开着
  /// 时只切种类，不改已建好的导航内容。[audiobookCues]：有声书面板直接落在「字幕」页，
  /// 同样只作用于第一次构建。
  Future<void> _openReaderPanel(
    String kind, {
    String? initialSettingsTab,
    _ReaderNavLanding navLanding = _ReaderNavLanding.contents,
    bool audiobookCues = false,
  }) async {
    if (_settings == null || _controller == null || _session.book == null) {
      return;
    }
    if (_panel.switchTo(kind)) return;
    // 重入守卫：快速连点时按钮按下到 show 之间的 DB 读 await 期间会二次进入、弹出
    // 两个面板。会话置位必须在第一个 await 之前，复位放 finally（异常也复位）。
    // BUG-969：置位后重建，让顶部进度 pill 在抽屉打开期间摘掉 BackdropFilter blur
    // （见 _buildTopProgressBar / topProgressPillShowsBlur），关闭后再挂回。
    if (!_panel.tryBeginSession()) return;
    _rebuild(() {});
    final ValueNotifier<String> notifier = ValueNotifier<String>(kind);
    // 侧板路由本身也是盖住阅读器的模态路由：原地切到统计页（它自己画实时秒表）时
    // 豁免学习计时。豁免随路由构造带上（StudyClockTransparentSettings.when），推路由
    // 当帧生效，切种类在事件里改这个开关，不在 build 里补登记（BUG-3994）。
    final ValueNotifier<bool> statisticsShown = ValueNotifier<bool>(
      kind == _kReaderPanelStatistics,
    );
    void onKindChanged() {
      statisticsShown.value = notifier.value == _kReaderPanelStatistics;
    }

    try {
      // _settings 就是 ReaderFushiSource.readerSettings 本体（见 initState 绑定），
      // 面板控件经 ReaderFushiSource.instance.ttu* 实时读写同一对象，开面板前后都
      // 无需设置同步。
      final FavoriteSentenceRepository favRepo = FavoriteSentenceRepository(
        appModel.database,
      );
      final List<FavoriteSentence> favorites = await _mining.favoritesForBook();
      // 书签列表归整个面板会话所有（可变）：面板内容按种类 key 重建时 sheet 从这份
      // 重新初始化，所以加 / 删必须同步写回这里（见 [_buildQuickSettingsSheet] 的
      // 包装回调），否则切走再切回导航会退回打开时的旧列表。「当前页区间」不在这里
      // 取快照：有声书跟读 / 改排版都会在面板开着时挪页，由 sheet 用到时现取。
      final List<Bookmark> bookmarks = _session.uid == null
          ? <Bookmark>[]
          : List<Bookmark>.of(await _bookmarksForBook());
      if (!mounted) return;
      _ReaderNavLanding landingPending = navLanding;
      bool cuesPending = audiobookCues;
      // 先挂豁免监听再交给面板 controller：换种类时先改豁免、再改停表（与合并前
      // 同一监听里的顺序一致）。
      notifier.addListener(onKindChanged);
      _panel.attach(notifier);
      await _presentSideSheet(
        side: ReaderSideSheetSide.right,
        movableSettings: true,
        // 动画面板要看得见背后正在变的画面。
        startsHalf: kind == _kReaderPanelVisualizer,
        switcher: _readerPanelSwitcher(notifier),
        studyClockTransparentWhen: statisticsShown,
        builder: (_) => ValueListenableBuilder<String>(
          valueListenable: notifier,
          builder: (BuildContext ctx, String current, Widget? _) {
            return AnimatedSwitcher(
              duration: fushiMotionDuration(ctx, FushiMotion.medium),
              switchInCurve: FushiMotion.enter,
              switchOutCurve: FushiMotion.exit,
              transitionBuilder: (Widget child, Animation<double> a) =>
                  FadeTransition(
                    opacity: a,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0.04, 0),
                        end: Offset.zero,
                      ).animate(a),
                      child: child,
                    ),
                  ),
              child: KeyedSubtree(
                key: ValueKey<String>('fushi_reader_panel_$current'),
                child: _buildReaderPanelContent(
                  current,
                  favorites: favorites,
                  favRepo: favRepo,
                  bookmarks: bookmarks,
                  navLanding: () {
                    if (current != _kReaderPanelNavigation) {
                      return _ReaderNavLanding.contents;
                    }
                    final _ReaderNavLanding pending = landingPending;
                    landingPending = _ReaderNavLanding.contents;
                    return pending;
                  },
                  audiobookCues: () {
                    if (current != _kReaderPanelAudiobook) return false;
                    final bool pending = cuesPending;
                    cuesPending = false;
                    return pending;
                  },
                  initialSettingsTab: initialSettingsTab,
                ),
              ),
            );
          },
        ),
      );

      _syncDictionaryTheme();
      // BUG-2213：面板里可能改了空闲门分钟数，关掉即生效（不必等下次起表）。
      _studyClock.refreshIdleTimeout();
    } finally {
      notifier.removeListener(onKindChanged);
      // notifier / statisticsShown 不 dispose：路由 Future 在反向转场之前完成，内容
      // （及其 ValueListenableBuilder 监听）在转场期间仍挂着，提前 dispose 会断言；
      // studyCoverTracker 在路由出栈（didPop）时已退订 statisticsShown。
      _panel.endSession(notifier);
      // 复位后重建把 blur 挂回 pill（dispose 后不能 setState，纯赋值已够）。
      if (mounted) _rebuild(() {});
    }
  }

  /// 侧板旁的面板切换工具栏（宽 / 平板档）：导航 /（有声书）/（歌词动画）/ 阅读设置 / 统计。
  ReaderPanelSwitcher _readerPanelSwitcher(ValueNotifier<String> notifier) {
    final bool audiobook =
        _audiobook.controller != null &&
        _moduleVisibility.isEnabled(ModuleId.listening);
    return ReaderPanelSwitcher(
      current: notifier,
      onSelect: (String id) => notifier.value = id,
      items: <({String id, IconData icon, String label})>[
        (
          id: _kReaderPanelNavigation,
          icon: FushiIcons.bulletList,
          label: t.section_navigation,
        ),
        if (audiobook)
          (
            id: _kReaderPanelAudiobook,
            icon: FushiIcons.audiobook,
            label: t.section_audiobook,
          ),
        if (_lyrics.visualizerShown)
          (
            id: _kReaderPanelVisualizer,
            icon: FushiIcons.animation,
            label: t.music_visualizer_open,
          ),
        (
          id: _kReaderPanelSettings,
          icon: FushiIcons.settings,
          label: t.reader_settings_section,
        ),
        (
          id: _kReaderPanelStatistics,
          icon: FushiIcons.statistics,
          label: t.reading_statistics,
        ),
      ],
    );
  }

  /// 某一类面板的内容（外壳 / 页头由各自的 [ReaderSideSheet] 画）。
  ///
  /// [navLanding] / [audiobookCues] 在构建导航 / 有声书内容时问一次「这次直达哪一页」
  /// （一次性，见 [_openReaderPanel]）。
  Widget _buildReaderPanelContent(
    String kind, {
    required List<FavoriteSentence> favorites,
    required FavoriteSentenceRepository favRepo,
    required List<Bookmark> bookmarks,
    required _ReaderNavLanding Function() navLanding,
    required bool Function() audiobookCues,
    String? initialSettingsTab,
  }) {
    switch (kind) {
      case _kReaderPanelStatistics:
        return _buildStatisticsSheet();
      case _kReaderPanelVisualizer:
        return _buildLyricsVisualizerPanel();
      case _kReaderPanelNavigation:
        return _buildQuickSettingsSheet(
          favorites: favorites,
          favRepo: favRepo,
          bookmarks: bookmarks,
          navLanding: navLanding(),
          presentation: ReaderQuickSettingsPresentation.sideSheetNavigation,
          initialSubPage: 'location',
        );
      case _kReaderPanelAudiobook when _audiobook.controller != null:
        return _buildQuickSettingsSheet(
          favorites: favorites,
          favRepo: favRepo,
          bookmarks: bookmarks,
          audiobookCues: audiobookCues(),
          presentation: ReaderQuickSettingsPresentation.audiobookPanel,
          initialSubPage: 'audiobook',
        );
      default:
        return _buildQuickSettingsSheet(
          favorites: favorites,
          favRepo: favRepo,
          bookmarks: bookmarks,
          presentation: ReaderQuickSettingsPresentation.sideSheetAppearance,
          initialSettingsTab: initialSettingsTab,
        );
    }
  }

  /// 侧栏路由的唯一入口（导航 / 设置 / 有声书 / 统计共用）。
  ///
  /// 进来先停自动收起：VN 翻页刚武装过的计时不该在抽屉开着时把背后的工具栏收走。
  /// 关掉抽屉**不再**重新武装——控制栏现在只由点击开关，关个抽屉就让它几秒后自己
  /// 消失正是用户要去掉的那种「非点击的关」。
  Future<void> _presentSideSheet({
    required ReaderSideSheetSide side,
    required WidgetBuilder builder,
    bool movableSettings = false,
    bool startsHalf = false,
    ReaderPanelSwitcher? switcher,
    ValueListenable<bool>? studyClockTransparentWhen,
  }) async {
    _cancelChromeAutoHide();
    // 正文让位：占位由面板布局后自己报；路由一开始退场（返回值先于退场动画完成）就收回，
    // 此后面板还挂着的那段动画里再报的占位不听。
    final ValueNotifier<ReaderPanelOccupancy?> occupancy =
        ValueNotifier<ReaderPanelOccupancy?>(null);
    void onOccupancyChanged() => _requestPanelInset(occupancy.value);
    occupancy.addListener(onOccupancyChanged);
    // BUG-2276：透明遮罩形态开始 / 结束的唯一两点在
    // [ReaderPanelController.whileSideSheet]，[_closeSideSheetForWebViewPointer] 只读。
    // 面板关闭（任何退出路径）后把键盘焦点还给正文 / WebView 键盘桥
    // （focus-ownership.md：覆盖层一律经 guardOverlay 归还）。窄窗（手机竖屏）
    // 面板从底部升起，宽窗贴边（readerPanelPresentationFor）。
    await _panel.whileSideSheet(() async {
      // BUG-3059: DOM grips and the host action bar share this route boundary.
      await _clearReaderAppSelection();
      if (!mounted) return;
      await _focusOwnership.guardOverlay<void>(() async {
        try {
          if (movableSettings) {
            await showReaderSettingsSideDialog<void>(
              context: context,
              preferences: appModel.prefsRepo,
              bottomSheetWhenCompact: true,
              bottomSheetStartsHalf: startsHalf,
              switcher: switcher,
              studyClockTransparentWhen: studyClockTransparentWhen,
              occupancy: occupancy,
              builder: builder,
            );
            return;
          }
          await showReaderSideSheet<void>(
            context: context,
            side: side,
            bottomSheetWhenCompact: true,
            bottomSheetStartsHalf: startsHalf,
            switcher: switcher,
            studyClockTransparentWhen: studyClockTransparentWhen,
            occupancy: occupancy,
            builder: builder,
          );
        } finally {
          occupancy.removeListener(onOccupancyChanged);
          _requestPanelInset(null);
        }
      });
    });
  }

  /// 侧板报来的占位（null = 没有侧板，或它是底部 sheet）。
  void _requestPanelInset(ReaderPanelOccupancy? occupancy) {
    _panelOccupancy = occupancy;
    _syncPanelInset();
  }

  /// 把正文区对到当前该有的让位。歌词模式不让位：画面不是排版正文，让了只会白白重排
  /// 底下那一页，所以进出歌词模式也要重对一次。
  void _syncPanelInset() {
    if (!mounted) return;
    unawaited(
      _panelInsetRunner.trigger().catchError((Object e, StackTrace s) {
        ErrorLogService.instance.log('ReaderFushi.panelInset', e, s);
      }),
    );
  }

  /// 一次让位 = 旧排版上采锚 → 换上新正文区 → 新几何布局好后重排一次并落回锚。同宽
  /// （面板间切换、窗口窄到不让位）整体跳过。由 [_panelInsetRunner] 串行，连点开合只按
  /// 最后的状态补一趟。
  Future<void> _applyPanelInset() async {
    final ReaderPanelInsetHostState? host = mounted
        ? ReaderPanelInsetHost.maybeOf(context)
        : null;
    if (host == null) return;
    ReaderPanelOccupancy? target() => _lyrics.mode ? null : _panelOccupancy;
    if (!host.wouldChange(target())) {
      host.adopt(target());
      return;
    }
    // 正文还没就绪（正在装章）：直接换，恢复完成后的 [_syncPageSize] 会按新宽补排。
    final InAppWebViewController? controller = _readerContentReady
        ? _controller
        : null;
    if (controller != null) {
      final Object? anchor = await controller.evaluateJavascript(
        source: ReaderPaginationScripts.beginViewportResizeInvocation(),
      );
      if (!mounted || !host.mounted) return;
      _viewport.resizeAnchor = anchor is num ? anchor.toInt() : -1;
    }
    try {
      host.adopt(target());
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) await _syncPageSize();
    } finally {
      _viewport.resizeAnchor = -1;
      if (mounted && controller != null && identical(controller, _controller)) {
        await controller.evaluateJavascript(
          source: ReaderPaginationScripts.endViewportResizeInvocation(),
        );
      }
    }
  }

  /// BUG-2276：正文 WebView 上报的一次点击落在「侧抽屉正压着正文」的状态里时，
  /// 把它当成对遮罩的点击——关掉抽屉并**吞掉**这次点击（返回 true，调用方立即
  /// return，不再翻页 / 查词 / 收放控制栏）。
  ///
  /// 抽屉是路由，故走 [Navigator.maybePop]（与面板内「退出书籍」按钮同款：不绕过
  /// 任何 PopScope）。判据与「为什么 macOS 上这次点击会漏过 modal barrier」见
  /// [readerWebViewPointerClosesSideSheet]；其它平台该判据恒假，此方法恒返回
  /// false，行为与修复前逐字相同。
  bool _closeSideSheetForWebViewPointer() {
    if (!mounted) return false;
    final ModalRoute<Object?>? owner = ModalRoute.of(context);
    if (!readerWebViewPointerClosesSideSheet(
      sideSheetOpen: _panel.sideSheetOpen,
      readerRouteIsCurrent: owner == null || owner.isCurrent,
    )) {
      return false;
    }
    unawaited(Navigator.of(context).maybePop());
    return true;
  }

  /// 组装书内快捷设置面板（居中对话框 / 移动端 sheet / 桌面端右侧抽屉共用同一份
  /// 回调接线，只有 [presentation] 不同）。
  Widget _buildQuickSettingsSheet({
    required List<FavoriteSentence> favorites,
    required FavoriteSentenceRepository favRepo,
    required List<Bookmark> bookmarks,
    required ReaderQuickSettingsPresentation presentation,
    _ReaderNavLanding navLanding = _ReaderNavLanding.contents,
    bool audiobookCues = false,
    String? initialSubPage,
    String? initialSettingsTab,
  }) {
    final List<TtuTocEntry> toc = _buildTtuToc();
    // 快照一次：[AppModel.moduleVisibility] 每读一次都重新合成一个 Set，下面三个
    // 有声书回调都要问它。
    final bool listeningEnabled = _moduleVisibility.isEnabled(
      ModuleId.listening,
    );
    return ReaderQuickSettingsSheet(
      controller: _audiobook.controller,
      openAudiobookCues: audiobookCues,
      toc: toc,
      nsfw: MediaNsfwTarget.book(widget.bookKey),
      coverPath: _session.coverFilePath,
      readerProgress: (_readingChapter, _session.book!.chapters.length),
      readerCharOffset: _readingTocCharOffset,
      onJumpSection: (int index, String? fragment) async {
        await _jumpToChapterAnchor(
          index,
          fragment,
          source: JumpSource.tableOfContents,
        );
      },
      // BUG-782：退出必须走 maybePop() 而非直接 pop()。直接 Navigator.pop()
      // 会绕过阅读器 PopScope(canPop:false) 的 onPopInvokedWithResult，使
      // onWillPop 整条链全部跳过——onSourcePagePop 的最终位置 flush（BUG-203）、
      // appModel.closeMedia 里对 fushiBooksProvider/bookLastReadAtProvider 的
      // invalidate（BUG-777 依赖它刷新书架「继续阅读」hero 与进度）、以及
      // triggerAutoSyncAfterClose 关书自动同步都不会触发。maybePop() 触发
      // PopScope 回调 → onWillPop() → nav.pop()，与「退出书籍」快捷键分支
      // （caret.part.dart 的 readerExitBook，schema v6 从 readerDismissDict
      // 拆出）走的是同一条退出路径。经 [_exitReaderBook]：歌词层在场时 PopScope
      // 不得把这次显式退书截成「关歌词层」。
      onExitReader: () {
        unawaited(_exitReaderBook());
      },
      ref: ref,
      isFushiReader: true,
      initialSubPage: initialSubPage,
      onStyleChanged: _applyStylesLive,
      onThemeChanged: _onThemeChanged,
      extractDir: _session.extractDir,
      onReloadChapter: _reloadWithCurrentSettings,
      onLyricsReload: _loadLyricsPage,
      // 「听书」关掉时三个有声书回调一律传 null——面板侧已有「回调为空就不渲染
      // 该行」的既有契约，用同一条通道关掉「导入音频 / 换对齐文件 / 设备端转录」。
      // 字幕书随时能换音频；普通书只在还没挂有声书时给导入入口，挂上之后换音频 / 换
      // 对齐文件走有声书面板。
      onAudioImport:
          listeningEnabled &&
              (_audioCues.srtBookUid != null || _audiobook.controller == null)
          ? _openAudioImportDialog
          : null,
      // 有声书面板「资源」页：对齐文件只对 EPUB 有声书开放（standalone SRT 书的字幕走
      // _openSrtBookReimport 一条路）；转录两种书都开放，产物各交给自己的导入对话框。
      // 有声书工作室（BUG-5827）：挂着有声书 / 朗读时顶栏按钮与快捷键 B 开的是本面板，
      // 不再弹听书入口，工作室必须在这里也有一行；判据与听书入口、书架卡菜单同一个。
      onOpenAudiobookStudio: _canOpenAudiobookStudio
          ? () => unawaited(_openTtsStudio())
          : null,
      onStopTts: _ttsReadAlong != null
          ? () => unawaited(_stopTtsReading())
          : null,
      onOpenTtsVoices: _ttsReadAlong != null
          ? () => unawaited(_openTtsVoiceSettings())
          : null,
      onSwitchTtsVoice: _ttsReadAlong != null
          ? () => unawaited(_openTtsVoiceQuickSwitch())
          : null,
      onPickAlignment:
          listeningEnabled &&
              _audioCues.srtBookUid == null &&
              _ttsReadAlong == null &&
              _audiobook.controller != null
          ? () => unawaited(_openAlignmentImportDialog())
          : null,
      onTranscribe:
          listeningEnabled &&
              _ttsReadAlong == null &&
              _audiobook.controller != null &&
              isAsrSupported
          ? () => unawaited(_transcribeFromAudiobookPanel())
          : null,
      // 带锚点的子章节按锚点定位音频（HBK040）：与开书 / 跨章恢复同一条换算。
      cueStudyOffset: (SubtitleRematchFragment f) =>
          _studyRangeForAudioFragment(f)?.offset,
      lyricsMode: _lyrics.mode,
      onToggleLyricsMode: _toggleLyricsMode,
      onOpenLyricsControlLayout: () =>
          unawaited(_showLyricsControlLayoutEditor()),
      showFloatingLyric: appModel.prefsRepo.showFloatingLyric,
      onToggleFloatingLyric: _toggleFloatingLyric,
      floatingLyricFontSize: appModel.prefsRepo.floatingLyricFontSize,
      onFloatingLyricFontSizeChanged: (v) async {
        await appModel.prefsRepo.setFloatingLyricFontSize(v);
        // 整份样式重推（与设置页同一条链路）：只推几项会把圆角 / 窗宽 / 字体等
        // 未传字段打回原生默认值（快捷设置改一次字号圆角就没了）。
        await appModel.audiobookHost.audiobookSession.applyFloatingLyricStyle();
      },
      floatingLyricClickLookup: appModel.prefsRepo.floatingLyricClickLookup,
      onFloatingLyricClickLookupChanged: (bool value) async {
        await appModel.prefsRepo.setFloatingLyricClickLookup(value);
        await FloatingLyricChannel.setClickLookupEnabled(value);
      },
      showMediaNotification: appModel.prefsRepo.showMediaNotification,
      onToggleMediaNotification: _toggleMediaNotification,
      charProgress: _progressCurrentChars != null && _progressTotalChars != null
          ? (_progressCurrentChars!, _progressTotalChars!)
          : null,
      // 字数跳转（进度跳转）在歌词模式同样开放：[_jumpToGlobalCharOffset] 在歌词
      // 模式把目标字数换成那句音频定位（与 BUG-2596 的跳章同一语义），不碰正文
      // 文档。书内搜索仍只在正文接（歌词模式的「搜索」页搜字幕 cue，见下）。
      onJumpToCharOffset: (int globalOffset) =>
          _jumpToGlobalCharOffset(globalOffset),
      chapterCharProgress:
          _footerChapterCurrentChars != null && _footerChapterTotalChars != null
          ? (_footerChapterCurrentChars!, _footerChapterTotalChars!)
          : null,
      epubBook: _session.book,
      chapterLabel: _currentChapterLabel(),
      onSearchJump: _lyrics.mode ? null : _jumpToSearchResult,
      favoriteSentences: favorites,
      favoritePositionLabel: _favoritePositionLabel,
      bookmarkPositionLabel: (Bookmark bm) => _bookPositionLabel(
        bm.sectionIndex,
        bm.charOffset >= 0 ? bm.charOffset : null,
      ),
      onDeleteFavorite: (fav) async {
        await favRepo.removeById(fav.id);
        _mining.invalidateFavorites();
        if (fav.sectionIndex == _currentChapter || _lyrics.mode) {
          await _refreshSectionHighlights(fav.sectionIndex ?? _currentChapter);
        }
      },
      // BUG-5081：已收藏的句子改色。仓库写颜色 + 颜色时钟（同步 / 备份合并按它取新），
      // 正文按新颜色重新上色。
      onRecolorFavorite: (FavoriteSentence fav, String color) async {
        await favRepo.setColor(fav.id, color);
        _mining.invalidateFavorites();
        if (fav.sectionIndex == _currentChapter || _lyrics.mode) {
          await _refreshSectionHighlights(fav.sectionIndex ?? _currentChapter);
        }
      },
      onJumpToFavorite: _jumpToFavoriteSentence,
      // 书签：书的稳定 uid 缺失时整段不接线（面板按回调为空不出书签段）。加 / 删
      // 同步写回会话列表 [bookmarks]（见 [_openReaderPanel]）。
      bookmarks: bookmarks,
      openBookmarks: navLanding == _ReaderNavLanding.bookmarks,
      openPositionJump: navLanding == _ReaderNavLanding.positionJump,
      resolveBookmarkPage: _session.uid == null
          ? null
          : () async => (await _bookmarkPagePosition())?.range,
      onAddBookmark: _session.uid == null
          ? null
          : () async {
              final Bookmark? added = await _addBookmarkAtCurrentPosition();
              if (added != null) bookmarks.insert(0, added);
              return added;
            },
      onDeleteBookmark: _session.uid == null
          ? null
          : (Bookmark bookmark) async {
              await _deleteBookmark(bookmark);
              bookmarks.removeWhere(
                (Bookmark b) =>
                    identical(b, bookmark) ||
                    (b.id != null && b.id == bookmark.id),
              );
            },
      onEditBookmark: _session.uid == null
          ? null
          : (Bookmark bookmark, BookmarkTextEdit edit) async {
              final Bookmark? saved = await saveBookmarkTextEdit(
                appModel.database,
                bookmark,
                edit,
              );
              if (saved == null) return null;
              final int index = bookmarks.indexWhere(
                (Bookmark b) => b.id == saved.id,
              );
              if (index >= 0) bookmarks[index] = saved;
              return saved;
            },
      onJumpToBookmark: _session.uid == null ? null : _jumpToBookmark,
      bookmarkChapterLabel: (Bookmark bm) => _currentChapterLabelFor(
        bm.sectionIndex,
        charOffset: bm.charOffset >= 0 ? bm.charOffset : null,
      ),
      onPlayFavorite: _audiobook.controller == null
          ? null
          : (fav) async {
              final AudioCue? target = _favoriteAudioCue(fav);
              if (target != null) {
                await _audiobook.controller!.playRange(
                  AudioPlaybackRange(
                    audioFileIndex: target.audioFileIndex,
                    startMs: target.startMs,
                    endMs: target.endMs,
                  ),
                );
              }
            },
      presentation: presentation,
      onOpenStatistics: _openReadingStatistics,
      // 导航抽屉（Ctrl+F / 工具栏目录键）在桌面端打开即聚焦书内搜索框；移动端
      // 不 autofocus，否则软键盘顶起来就把章节目录压掉半屏（见判据文档）。
      autofocusSearch: readerNavigationAutofocusesSearch(
        navigationPresentation:
            presentation == ReaderQuickSettingsPresentation.sideSheetNavigation,
        desktop: isDesktopPlatform,
      ),
      initialSideSheetTab: _chrome.lastSettingsTab,
      requestedSideSheetTab: initialSettingsTab,
      onSideSheetTabChanged: (String id) => _chrome.lastSettingsTab = id,
      expandedTocParents: _chrome.expandedTocParents,
      volumeSwitch: _tocVolumeSwitch(),
      // 歌词模式的「搜索」页搜字幕（音频 cue）：正文搜索在歌词页里没有目标，字幕
      // 才是歌词页上看得见的东西。
      lyricsCueSearch: _lyrics.mode ? _lyricsCueSearch() : null,
      audioJumpMarks: () => _audioJumpMarks() ?? _kNoJumpMarks,
      bookJumpMarks: () => _bookJumpMarks() ?? _kNoJumpMarks,
      onOpenJumpHistory: _jumpHistory.isEmpty
          ? null
          : () => unawaited(_openJumpHistoryPanel()),
    );
  }

  // ── 歌词模式字幕搜索 ──────────────────────────────────────────────────

  /// 歌词模式导航侧板「搜索」页的接线：被搜的是歌词层同一来源的 cue（整书 cue；
  /// 没有整书 cue 的书用当前章 cue，与 [LyricsCueWindow.select] 同一取舍）。cue
  /// 文本只在第一次搜索时抽出一次，搜索本身在后台 isolate 跑。
  ReaderLyricsCueSearch? _lyricsCueSearch() {
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (controller == null) return null;
    final List<AudioCue> all = controller.allBookCuesSnapshot;
    final List<AudioCue> cues = all.isNotEmpty
        ? all
        : controller.chapterCuesSnapshot;
    if (cues.isEmpty) return null;
    List<String>? texts;
    // 结果行上标的章名按 chapterHref 记一次（几十章，结果最多 200 行）。
    final Map<String, String> chapterLabels = <String, String>{};
    return ReaderLyricsCueSearch(
      cues: cues,
      search: (String query) => searchLyricsCueTextsOffUi(
        texts ??= <String>[for (final AudioCue c in cues) c.text],
        query,
      ),
      locationLabel: (AudioCue cue) {
        final String chapter = chapterLabels.putIfAbsent(cue.chapterHref, () {
          final int section =
              _session.book?.chapterIndexForHref(cue.chapterHref) ?? -1;
          return section < 0 ? '' : _currentChapterLabelFor(section);
        });
        final String time = FushiTimeFormat.clockPadded(
          Duration(milliseconds: controller.globalMsOfCue(cue)),
        );
        return chapter.isEmpty ? time : '$chapter · $time';
      },
      onJump: _jumpToLyricsCue,
    );
  }

  /// 字幕搜索点结果：与歌词层点行跳句同一条路（[AudiobookPlayerController.
  /// playCueAndContinue]，暂停态也跳并开播），再强制把歌词层滚到这一句居中——
  /// 「跟随音频」关着时 cue 推进不滚，不强制就停在原处；目标在已载窗口外时
  /// [_syncLyricsOverlayCue] 会以它为中心重开窗口。
  Future<void> _jumpToLyricsCue(AudioCue cue) async {
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (controller == null || !_lyrics.mode) return;
    if (isDictionaryShown) clearDictionaryResult();
    await controller.playCueAndContinue(cue);
    if (!mounted || !_lyrics.mode) return;
    _syncLyricsOverlayCue(controller, forceReveal: true);
  }

  // ── 同合集卷切换（BUG-2521） ──────────────────────────────────────────

  /// 开书后装载同合集卷上下文；当前书的已解析结构 seed 进缓存（不重复解析）。
  Future<void> _loadVolumeContext(FushiDatabase db) async {
    final String? uid = _session.uid;
    final OpenedEpubBook? opened = _session.opened;
    if (uid == null || opened == null) return;
    try {
      final ReaderVolumeContext? ctx = await loadReaderVolumeContext(
        db,
        bookUid: uid,
      );
      if (!mounted || ctx == null) return;
      _session.adoptVolumeContext(ctx, opened);
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.loadVolumeContext', e, stack);
    }
  }

  /// 兄弟卷目录（不可查看的 PDF / 漫画卷给空表 → 面板只剩「打开本卷」）。
  Future<List<TtuTocEntry>> _volumeTocOf(int volume) async {
    final ReaderVolume v = _session.volumeContext!.volumes[volume];
    if (!v.canPeek) return const <TtuTocEntry>[];
    final OpenedEpubBook opened = await _session.volumeBooks.bookFor(v);
    return buildTtuTocForBook(
      opened.book,
      autoLabel: (int n) => t.auto_chapter(n: n),
    );
  }

  ReaderTocVolumeSwitch? _tocVolumeSwitch() {
    final ReaderVolumeContext? ctx = _session.volumeContext;
    if (ctx == null) return null;
    return ReaderTocVolumeSwitch(
      labels: <String>[for (final ReaderVolume v in ctx.volumes) v.title],
      currentIndex: ctx.currentIndex,
      tocOf: _volumeTocOf,
      onJump: (int volume, int? chapterIndex) =>
          _switchToVolume(volume, chapterIndex: chapterIndex),
    );
  }

  ReaderGalleryVolumeSwitch? _galleryVolumeSwitch(BuildContext routeContext) {
    final ReaderVolumeContext? ctx = _session.volumeContext;
    if (ctx == null) return null;
    return ReaderGalleryVolumeSwitch(
      labels: <String>[for (final ReaderVolume v in ctx.volumes) v.title],
      currentIndex: ctx.currentIndex,
      imagesOf: (int volume) async {
        final ReaderVolume v = ctx.volumes[volume];
        if (!v.canPeek) {
          return const ReaderGalleryVolumeImages(
            images: <EpubImageRef>[],
            fileForRef: _noVolumeImage,
          );
        }
        final OpenedEpubBook opened = await _session.volumeBooks.bookFor(v);
        return ReaderGalleryVolumeImages(
          images: await opened.images(),
          fileForRef: (EpubImageRef ref) => volumeImageFile(v, ref),
        );
      },
      onJumpTo: (int volume, EpubImageRef ref) {
        Navigator.pop(routeContext);
        unawaited(_switchToVolume(volume, chapterIndex: ref.jumpChapterIndex));
      },
      onOpenImage: (int volume, EpubImageRef ref, File file) =>
          _openImageViewer(
            ReaderFushiSource.epubUrl(ref.src),
            resolvedFile: file,
          ),
    );
  }

  static File? _noVolumeImage(EpubImageRef _) => null;

  /// 切到同合集第 [volume] 卷：与返回键同一条退出链，只是末尾从 `nav.pop()` 换成
  /// `openMedia(pushReplacement)`——不能裸换路由，否则本书最终位置丢、
  /// `_currentMediaItem` 仍指旧书。链的三段按各自性质分开等：
  /// - 位置 / 统计 flush（[onSourcePagePop]）是 drift 写，**不等**（BUG-2119 口径：
  ///   一条毒化连接能让它永远挂住，等它 = 切卷按钮静默失灵）；
  /// - [AppModel.closeMedia] 是平台态复位（系统栏 / 会话指针），**必须等
  ///   完再 open**：它在后台跑会把新书刚设好的 `mediaOpenNotifier` 复位；
  /// - 关书自动同步照旧触发。
  ///
  /// [chapterIndex] null = 按该卷保存位置打开；非 null = 落到该章章首（Bookmark
  /// 无章内锚，跨卷只能到章首）。调用方须先 pop 自己的面板 / 画廊路由，让阅读器
  /// 路由回到栈顶。与返回键共用 [_popInProgress] 单飞门（只上不下：跑完本页就没了）。
  Future<void> _switchToVolume(int volume, {int? chapterIndex}) async {
    final ReaderVolumeContext? ctx = _session.volumeContext;
    if (ctx == null || volume == ctx.currentIndex || !mounted) return;
    if (_popInProgress) return;
    _popInProgress = true;
    final ReaderVolume target = ctx.volumes[volume];
    final MediaItem item = buildCollectionReaderMediaItem(
      bookKey: target.bookKey,
      title: target.title,
      format: target.format,
    );
    final Bookmark? bookmark = chapterIndex == null
        ? null
        : Bookmark(
            sectionIndex: chapterIndex,
            normCharOffset: 0,
            label: '',
            createdAt: DateTime.now(),
          );
    final MediaSource? closing = appModel.currentMediaSource;
    final MediaItem? closingItem = widget.item;
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    persistInBackground(
      persist: onSourcePagePop,
      onPersistError: (Object error, StackTrace stack) => ErrorLogService
          .instance
          .log('ReaderFushi.switchVolumeFlush', error, stack),
    );
    if (closing != null) {
      await appModel.closeMedia(
        ref: ref,
        mediaSource: closing,
        item: closingItem,
      );
    }
    if (closingItem != null && messenger != null) {
      triggerAutoSyncAfterClose(
        db: appModel.database,
        mediaIdentifier: closingItem.mediaIdentifier,
        messenger: messenger,
        onReport: appModel.syncHost.presentSyncPrompts,
      );
    }
    if (!mounted) return;
    await appModel.openMedia(
      ref: ref,
      mediaSource: item.getMediaSource(appModel: appModel),
      item: item,
      initialBookmarkJump: bookmark,
      pushReplacement: true,
      waitUntilClosed: false,
    );
  }

  /// 画字数进度的部件：[_progress] 一变就只重建它自己。返回值可以是 [Positioned]
  /// （中间没有 RenderObject，仍是 Stack 的直接孩子）。
  Widget _withProgress(Widget Function() build) => ListenableBuilder(
    listenable: _progress,
    builder: (BuildContext _, Widget? _) => build(),
  );

  /// 画当前章名的 chrome：章名随章内位置变（同一 xhtml 装多话、目录靠锚点分节），
  /// 所以跟着进度源重取，**换了一条**才重建。
  Widget _withChapterLabel(Widget Function() build) =>
      ListenableSelector<String>(
        listenable: _progress,
        select: _currentChapterLabel,
        builder: (BuildContext _, String _) => build(),
      );

  String _currentChapterLabel() {
    return _currentChapterLabelFor(
      _readingChapter,
      charOffset: _readingTocCharOffset,
    );
  }

  /// 「现在读到哪一章」：正文模式是正文挂载的章；歌词模式是当前句所在章（正文停在
  /// 进歌词那一刻的章，不代表音频走到哪）。
  int get _readingChapter => _lyrics.mode
      ? (_lyrics.readingPoint?.chapter ?? _currentChapter)
      : _currentChapter;

  /// 与 [_readingChapter] 配对的章内位置（学习单位，判目录项用）。
  int? get _readingTocCharOffset {
    if (!_lyrics.mode) return _tocCharOffsetFor(_currentChapter);
    final ({int chapter, int offset})? point = _lyrics.readingPoint;
    if (point == null) return _tocCharOffsetFor(_currentChapter);
    return point.offset >= 0 ? point.offset : null;
  }

  /// 章 [chapterIndex]（章内位置 [charOffset]，`countStudyChars` 口径，null / 负数
  /// 视作章首）落在哪条目录项上的章名。同一 xhtml 装多话、目录靠锚点分节的书，
  /// 只给章号会落到该章的**第一话**，要分清第几话必须带章内位置——旧实现从目录
  /// 末尾往前找第一个 `index <= 章号` 的条目，同章多条时永远命中最后一话。
  String _currentChapterLabelFor(int chapterIndex, {int? charOffset}) {
    if (_session.book == null) return '';
    final List<TtuTocEntry> toc = _buildTtuToc();
    final int? entry = resolveCurrentTocEntry(toc, chapterIndex, charOffset);
    if (entry != null) return toc[entry].label;
    return t.auto_chapter(n: chapterIndex + 1);
  }

  /// 判「读到哪条目录项」用的章 [chapter] 内位置：优先取阅读器最近回报的精确
  /// 字符偏移；还没回报时（刚开书 / 刚跳章）依次退到本次导航的目标锚点、按章内
  /// 分数折算的估计值；都没有返回 null（按章首处理）。位置缓存属于别的章时同样
  /// 返回 null。
  int? _tocCharOffsetFor(int chapter) {
    final ReadingAnchor? committed = _position.state.committed;
    if (committed == null || committed.section != chapter) return null;
    if (committed.charOffset >= 0) return committed.charOffset;
    final String? fragment = _position.state.target.fragment;
    if (fragment != null) {
      final int? anchor = _session.tocAnchorCharOffsetFor(chapter, fragment);
      if (anchor != null) return anchor;
    }
    if (chapter >= 0 &&
        chapter < _chapterCharCounts.length &&
        _chapterCharCounts[chapter] > 0) {
      return (committed.progress.clamp(0.0, 1.0) * _chapterCharCounts[chapter])
          .round();
    }
    return null;
  }

  /// 压平后的目录。顶栏章名每帧都要查它（[_currentChapterLabelFor]），而压平要走
  /// 整棵 TOC 树并逐条解析 href → 章号，故按书缓存在会话里
  /// （[ReaderBookSession.flatToc]）：它只依赖书（`toc` 与 `chapterIndexForHref` 都是
  /// 书自身的只读数据）与锚点偏移，换书才失效，重排版/换样式不影响。
  List<TtuTocEntry> _buildTtuToc() => _session.flatToc(_flattenTtuToc);

  List<TtuTocEntry> _flattenTtuToc(EpubBook book) {
    final List<EpubTocItem> toc = book.toc;
    if (toc.isEmpty) {
      return List<TtuTocEntry>.generate(
        book.chapters.length,
        (i) => TtuTocEntry(
          index: i,
          label: t.auto_chapter(n: i + 1),
        ),
      );
    }
    // TODO-1333: 压平交给纯函数 flattenTtuTocEntries，它保留所有解析到的章、不再因
    // 「图片合并」把被吸收的单图片章从目录里删掉（那会在整本书目录都指向被吸收图片章
    // 时清空章节列表）。被吸收章的目录跳转由导航层 _resolveNavChapter 重定向到宿主章。
    return flattenTtuTocEntries(
      toc,
      _tocHrefToChapterIndex,
      anchorCharOffset: _session.tocAnchorCharOffsetFor,
    );
  }

  /// [forViewport]：视口变化（拖窗口 / 折叠 / 侧板让位）让单双页换了，不是用户改设置。
  Future<void> _reloadWithCurrentSettings({bool forViewport = false}) async {
    if (_controller == null) return;
    _chapterContent.invalidateAll();
    // TODO-1128: structural layout changes routed through onLayoutReloadLive
    // (spread mode/direction, merge-image toggle) may change the virtual-page
    // map, so rebuild it from the current settings before reloading. Cheap and
    // idempotent when nothing structural changed.
    _rebuildSpreadMap();
    // TODO-1128：结构性重载（含开/关「图片合并」）可能把当前章变成被吸收单图片章
    // （它没有自己的页）。重建 map 后立即重定向到宿主文本章章首，使重载加载宿主
    // （图片内联在顶部）而非独立单图页，避免重复。非吸收章 no-op。
    final int hostChapter = _resolveNavChapter(_currentChapter);
    if (hostChapter != _currentChapter) {
      _dispatchPosition(SectionRedirected(section: hostChapter));
    }
    if (_lyrics.mode) unawaited(_loadLyricsPage());
    final InAppWebViewController controller = _controller!;
    final int generation = _navigateGeneration;
    final int chapter = _currentChapter;
    // 侧板让位途中进度快照正被挡着（返回 null），用让位前采到的锚；它随让位结束清掉，
    // 先记下再等 JS。
    final int resizeAnchor = _viewport.resizeAnchor;
    final dynamic result;
    try {
      result = await controller.evaluateJavascript(
        source: ReaderPaginationScripts.stableProgressInvocation(),
      );
    } catch (e, stack) {
      // 半销毁的 WebView 上 evaluateJavascript 抛 PlatformException；此处尚未改
      // 任何恢复状态，安全 no-op 返回（此前这是 try 块外的孤儿 await，会逃 zone）。
      ErrorLogService.instance.log(
        'ReaderFushi.reloadWithCurrentSettings.eval',
        e,
        stack,
      );
      return;
    }
    if (!mounted ||
        generation != _navigateGeneration ||
        chapter != _currentChapter ||
        !identical(controller, _controller)) {
      return;
    }
    final ReaderStableProgressDetails? snapshot =
        parseReaderStableProgressDetails(result);
    // BUG-162 / TODO-219: reload 是同章程序化重建，优先沿用稳定精确锚；
    // stable gate 暂时不给快照时保留同章的可信位置，避免把瞬态章首 0 当新位置。
    final ReadingAnchor cached = _position.state.committedIn(_currentChapter);
    _viewport.holdRestoredAnchor =
        forViewport || (snapshot?.geometryHeld ?? false);
    _dispatchPosition(
      NavigationStarted(
        section: _currentChapter,
        target: ReaderRestoreAnchor(
          progress: snapshot?.progress ?? cached.progress,
          charOffset: resizeAnchor >= 0
              ? resizeAnchor
              : snapshot?.charOffset ?? cached.charOffset,
        ),
        now: DateTime.now(),
      ),
    );
    debugPrint(
      '[ReaderFushi] reloadWithCurrentSettings: '
      'chapter=$_currentChapter target=${_position.state.target} '
      'generation=$_navigateGeneration '
      'continuous=${_settings?.isContinuousMode}',
    );

    try {
      await _loadChapterDirectly(_currentChapter);
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi.reloadWithCurrentSettings',
        e,
        stack,
      );
      debugPrint('[ReaderFushi] reloadWithCurrentSettings failed: $e');
      // BUG-3798：重载已经递增了导航代际（上一代在飞导航的回执此后一律判旧丢弃），
      // 装载又失败 = 这一代的回执也永远不会来。走统一失败收尾，连同有声书跨章守卫
      // 一起释放。
      _abandonNavigation(RestoreAbandonCause.documentLoadFailed);
    }
  }

  // ── Desktop header (ッツ / Hoshi Reader 形态) ──────────────────────

  /// 各平台顶部工具栏：左「← 返回 /（歌词⇄阅读）/ 导航 / 插图 / 统计」，居中书名，
  /// 右「有声书导入 / 全屏 / 外观设置」。取代桌面端的底部设置栏，与底栏同一台显隐
  /// 状态机（[_bottomBarShouldPaint]：悬浮态点空白唤出 + 自动收起；挤压态常驻并占
  /// [_desktopHeaderReserve]）。
  ///
  /// **歌词模式同样在场**（[_desktopChromeEnabled]），但动作按模式取舍：导航与插图
  /// 在歌词页是空转——翻章会把歌词文档换成 EPUB 章节（[_paginate] 为此专门早返回），
  /// 画廊也没有对应的正文位置——故只在正文模式挂；换来的是「歌词 ⇄ 阅读」这颗模式键，
  /// 歌词模式下它是**唯一**可见的回正文入口（另一处在设置抽屉的排版页里），所以那时
  /// 强制 `pinned`，窄窗也不许折进 ⋮ 溢出菜单。
  ///
  /// 纯指针面：包 ExcludeFocus，不进焦点遍历池（与 [_wrapBottomChromeBar] 同一规则，
  /// TODO-700 不变式）。BUG-1692：排在 WebView 之后绘制，必须自带 RepaintBoundary。
  /// 快捷键只进 tooltip（`插图画廊 (G)`），可见标签只放功能名——窄窗底栏把
  /// `导航 · Ctrl+F` 截成乱码（10-06 反馈）；触屏平台不挂（BUG-3040）。
  String _shortcutTooltip(String label, ShortcutAction action) {
    return tooltipWithShortcutHint(
      label,
      appModel.shortcutRegistry.bindingsFor(action).keyboardBindings,
      keyboardHints: isDesktopPlatform,
    );
  }

  Widget _buildDesktopHeader() {
    if (_floatingToolbars) return _buildFloatingHeader();
    if (!_desktopChromeEnabled || !_bottomBarShouldPaint) {
      return const SizedBox.shrink();
    }
    final Color fg = _themeTextColor();
    final ReaderControlLayout layout = _controlLayout;
    return Positioned(
      top: _topChromeInset,
      left: MediaQuery.viewPaddingOf(context).left,
      right: MediaQuery.viewPaddingOf(context).right,
      // 焦点排除在 ReaderDesktopHeader 内部（纯指针面，TODO-700 不变式）；底栏的
      // ExcludeFocus 外壳仍唯一在 _wrapBottomChromeBar（守卫 reader_focus_chrome_excluded）。
      child: RepaintBoundary(
        child: ReaderDesktopHeader(
          key: const ValueKey<String>('fushi_desktop_header'),
          height: _desktopHeaderBaseHeight,
          title: layout.showsTitle ? (_session.book?.title ?? '') : '',
          // 章名跟着书名这颗槽位开关一起开合（同一个标题槽），歌词模式下没有「当前
          // 章」可言（文档换成了歌词）——那时只留书名。
          chapter: layout.showsTitle && !_lyrics.mode
              ? _currentChapterLabel()
              : '',
          textColor: fg,
          backgroundColor: _chromeSurfaceColor(),
          // 左 / 右两组按钮来自布局的 topLeft / topRight 槽（用户可在设置里拖动）；
          // pinned = 窄窗紧凑形态仍保留的按钮，其余收进 ⋮ 溢出菜单。
          leading: <ReaderHeaderAction>[
            ..._readerControlActionsIn(ReaderControlSlot.topLeft),
            if (_modeTogglePromoted)
              _readerControlAction(ReaderControlItem.modeToggle),
          ],
          // 跳转记录的 ↶ / ↷ 排在右侧动作区最前（钉住，窄窗不收进 ⋮）。
          trailing: <ReaderHeaderAction>[
            ..._jumpHistoryHeaderActions(),
            ..._readerControlActionsIn(ReaderControlSlot.topRight),
          ],
          // 布局的「更多」槽（2026-10 精简：中频按钮）恒在 ⋮ 菜单；「跳转记录」是
          // 布局里的一颗按钮（[ReaderControlItem.jumpHistory]），不再另外追加。
          overflowActions: _desktopHeaderOverflowActions(),
        ),
      ),
    );
  }

  /// 悬浮工具栏样式的顶部（M3 Expressive floating toolbar，默认）：浮在正文上的
  /// 三块胶囊——`[← 返回] [书名 · 章名（点它开导航）] …… [主操作按钮组 | ⋯]`，
  /// 不占满宽、不画整条底色。显隐与底栏同一台状态机（[_bottomBarShouldPaint]：
  /// 点中间唤出 / 再点收起），出现 / 消失走 M3E 弹簧（[FushiChromeReveal]）。
  ///
  /// 纯指针面：整块 ExcludeFocus，不进焦点遍历池（TODO-700 不变式，快捷键 /
  /// 手柄照旧经注册表直达各动作）。BUG-1692：排在 WebView 之后绘制，自带
  /// RepaintBoundary。
  Widget _buildFloatingHeader() {
    if (!_desktopChromeEnabled || !_hasEverLoaded) {
      return const SizedBox.shrink();
    }
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    final ReaderControlLayout layout = _controlLayout;
    final List<FushiToolbarItem> leading = <FushiToolbarItem>[
      for (final ReaderHeaderAction a in _readerControlActionsIn(
        ReaderControlSlot.topLeft,
      ))
        _toolbarItem(a),
      if (_modeTogglePromoted)
        _toolbarItem(_readerControlAction(ReaderControlItem.modeToggle)),
    ];
    return Positioned(
      key: const ValueKey<String>('fushi_floating_header'),
      top: _topChromeInset + kReaderFloatingBarMargin,
      left: viewPadding.left + kReaderFloatingBarMargin,
      right: viewPadding.right + kReaderFloatingBarMargin,
      child: RepaintBoundary(
        child: FushiChromeReveal(
          visible: _bottomBarShouldPaint,
          from: AxisDirection.up,
          child: FushiFloatingTopBar(
            excludeFocus: true,
            // 标题压在正文上：Apple 也垫底（反馈 -JpWlEuH5N）。
            titleBacking: true,
            leading: leading,
            title: layout.showsTitle ? (_session.book?.title ?? '') : '',
            // 章名跟着书名这颗槽位开关一起开合；歌词模式下没有「当前章」可言。
            subtitle: layout.showsTitle && !_lyrics.mode
                ? _currentChapterLabel()
                : '',
            titleTooltip: t.section_navigation,
            onTitleTap: () =>
                unawaited(_showAppearanceSheet(initialSubPage: 'location')),
            // 跳转记录的 ↶ / ↷ 单独成组排在最前（优先级最高，最后才收进 ⋯）。
            actions: <List<FushiToolbarItem>>[
              if (_jumpHistoryToolbarItems()
                  case final List<FushiToolbarItem> jump when jump.isNotEmpty)
                jump,
              ..._groupedToolbarItems(
                _renderableControlsIn(ReaderControlSlot.topRight),
              ),
            ],
            overflow: <FushiToolbarItem>[
              for (final ReaderHeaderAction a in _overflowControlActions())
                _toolbarItem(a),
            ],
            menu: <FushiToolbarItem>[?_workComboMenuItem()],
            colors: _floatingToolbarColors(),
          ),
        ),
      ),
    );
  }

  /// 悬浮工具栏样式的底部：有声书在场时一条悬浮迷你播放条（点它展开有声书面板）；布局
  /// 底栏槽位有按钮时（手机出厂：导航 / 有声书 / 设置 / 统计）一条居中的悬浮工具栏
  /// （纯图标，名称进 tooltip / 语义；用户 2026-10-06「小说的底部栏文字也砍掉」）。两者
  /// 都在时迷你条在上、工具栏在下。
  ///
  /// 坐在状态行带之上（状态行照常贴屏底，不并进胶囊），左右与底部留
  /// [kReaderFloatingBarMargin]。歌词覆盖层在场时不画（它自带全套播放控件）。
  /// 纯指针面（ExcludeFocus，TODO-700 不变式）；BUG-1692 自带 RepaintBoundary。
  Widget _buildFloatingBottomChrome() {
    if (!_hasEverLoaded) return const SizedBox.shrink();
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    final List<List<FushiToolbarItem>> dock = <List<FushiToolbarItem>>[
      for (final ReaderControlSlot slot in <ReaderControlSlot>[
        ReaderControlSlot.bottomLeft,
        ReaderControlSlot.bottomCenter,
        ReaderControlSlot.bottomRight,
      ])
        ..._groupedToolbarItems(_renderableControlsIn(slot), inBottomBar: true),
    ];
    final bool hasDock = dock.any((List<FushiToolbarItem> g) => g.isNotEmpty);
    if (ctrl == null && !hasDock) return const SizedBox.shrink();
    final FushiFloatingToolbarColors colors = _floatingToolbarColors();
    final Widget? player = ctrl == null
        ? null
        : AudiobookMiniPlayer(
            key: const ValueKey<String>('fushi_play_bar'),
            controller: ctrl,
            omitKeys: _audiobookKeysInBottomSlots(),
            coverPath: _session.coverFilePath,
            chapterLabel: _lyrics.mode ? null : _currentChapterLabel(),
            skipActionSeconds: ReaderFushiSource.instance.skipActionSeconds,
            invertSkip: ReaderFushiSource.instance.invertAudiobookSkipDirection,
            colors: colors,
            jumpMarks: _audioJumpMarks(),
            onOpenPanel: () =>
                unawaited(_showAppearanceSheet(initialSubPage: 'audiobook')),
          );
    // 有声书面板自带全套播放控件，开着时迷你条让位；关掉或换成别的面板就回来。位置
    // 照留，正文不重排。
    final Widget? mini = player == null
        ? null
        : ValueListenableBuilder<String?>(
            valueListenable: _panel.openKind,
            child: player,
            builder: (BuildContext context, String? kind, Widget? child) {
              final bool visible = kind != _kReaderPanelAudiobook;
              return FushiChromeReveal(
                key: const ValueKey<String>('fushi_mini_player_reveal'),
                visible: visible,
                from: AxisDirection.down,
                child: TickerMode(enabled: visible, child: child!),
              );
            },
          );
    Widget buildDock(BuildContext anchor) => FushiFloatingToolbar(
      key: const ValueKey<String>('fushi_reader_floating_dock'),
      // 纯图标的 M3E 悬浮工具栏：按钮等距排开，不画组间竖分隔线（几颗
      // 各自成组的单按钮之间插分隔只会把一条短胶囊切碎）。
      groups: <List<FushiToolbarItem>>[
        <FushiToolbarItem>[
          for (final List<FushiToolbarItem> g in dock) ...g,
          if (ctrl != null) _toolbarItem(_volumeAction(ctrl, anchor)),
        ],
      ],
      colors: colors,
    );
    final Widget? toolbar = !hasDock
        ? null
        : ctrl == null
        ? buildDock(context)
        : ListenableBuilder(
            listenable: ctrl,
            builder: (BuildContext anchor, Widget? child) => buildDock(anchor),
          );
    final Widget body;
    if (mini != null && toolbar != null) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          mini,
          const SizedBox(height: kFushiFloatingToolbarFabGap),
          Center(child: toolbar),
        ],
      );
    } else if (mini != null) {
      body = mini;
    } else {
      body = Center(child: toolbar);
    }
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    return Positioned(
      key: const ValueKey<String>('fushi_floating_bottom_chrome'),
      left: viewPadding.left + kReaderFloatingBarMargin,
      right: viewPadding.right + kReaderFloatingBarMargin,
      bottom: _statusFooterPaintedBand + kReaderFloatingBarMargin,
      child: RepaintBoundary(
        child: ExcludeFocus(
          child: FocusScope(
            node: _chromeFocusScope,
            child: FushiChromeReveal(
              visible: !_lyrics.mode && _bottomBarShouldPaint,
              from: AxisDirection.down,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: kReaderFloatingBottomMaxWidth,
                  ),
                  child: body,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 顶部工具栏「统计」：右侧侧栏「统计」——实时秒表 + 暂停键 / 本次字数与
  /// 字时 / 阅读位置（本章、全书进度与还需时间）/ 今日（时长、字数、查词、制卡）/
  /// 近 7 天 / 本书累计 / 打开完整记录。
  ///
  /// 此前是 640px 居中对话框并经 `_studyClock.whilePaused` 停表（BUG-2208：弹层压着
  /// 正文不算阅读）。侧栏不遮正文、正文照常可读，故**不停表**——样稿要的就是一块
  /// 实时走的秒表加一颗暂停键（[_studyClock.toggleManualPause]，与状态行计时块
  /// 同一入口）。
  void _openReadingStatistics() {
    unawaited(_openReaderPanel(_kReaderPanelStatistics));
  }

  /// 统计侧板内容（[_openReaderPanel] 的 statistics 种类）。
  Widget _buildStatisticsSheet() {
    return ReaderStatisticsSheet(
      sessionTotals: _studyClock.sessionTotals,
      loadBookTotals: _loadReaderBookStatTotals,
      progress: () => (
        chapterCurrent: _footerChapterCurrentChars,
        chapterTotal: _footerChapterTotalChars,
        bookCurrent: _progressCurrentChars,
        bookTotal: _progressTotalChars,
      ),
      onTogglePause: _studyClock.toggleManualPause,
      onOpenFullRecords: () {
        Navigator.of(context).maybePop();
        unawaited(_openStatisticsCenter());
      },
    );
  }

  /// 统计侧栏「打开完整记录」→ 统计中心（阅读 tab）。侧栏本身不停表，但这是
  /// 压住正文的全页路由（BUG-2208），与画廊同款经 [ReaderStudyClockController.whilePaused]。
  Future<void> _openStatisticsCenter() async {
    if (!mounted) return;
    await _clearReaderAppSelection();
    if (!mounted) return;
    await _studyClock.whilePaused(
      () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const StatisticsCenterPage(initialTab: StatsCenterTab.reading),
        ),
      ),
    );
  }

  /// 有声书面板「对齐文件」：打开导入对话框并预填当前音频（对话框内可选文件 /
  /// 转录），关掉后按导入后的同一条路重载音频槽。
  Future<void> _openAlignmentImportDialog({
    String? initialAlignmentPath,
  }) async {
    final Audiobook? audiobook = _audiobook.controller?.audiobook;
    final AudiobookRepository repo = AudiobookRepository(appModel.database);
    // BUG-2208：导入 / 对齐对话框压着正文期间停表。
    await _studyClock.whilePaused(
      () => showAppDialog<void>(
        context: context,
        builder: (ctx) => AudiobookImportDialog(
          prefs: appModel.prefsRepo,
          bookKey: widget.bookKey,
          repo: repo,
          extractDir: _session.extractDir,
          initialAudioPaths: audiobook?.audioPaths,
          initialAlignmentPath: initialAlignmentPath,
        ),
      ),
    );
    try {
      await _resolveAudioSlot(forceReload: true);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi.openAlignmentImport', e, stack);
    }
    if (!mounted) return;
    _rebuild(() {});
    // 导入 / 对齐完成后回到有声书面板，「资源」页立刻显示新的对齐文件名。
    if (_audiobook.controller != null) {
      unawaited(_showAppearanceSheet(initialSubPage: 'audiobook'));
    }
  }

  /// 有声书面板「转录生成字幕」：对当前音频跑设备端 ASR，产物 SRT 作为对齐文件
  /// 预填进导入对话框由用户确认导入（与导入对话框里的转录入口同一条链路）。字幕书交给字幕书的
  /// 重新导入：它的正文就是字幕，换字幕要连正文一起重建。
  Future<void> _transcribeFromAudiobookPanel() async {
    final List<String>? audio = _audiobook.controller?.audiobook?.audioPaths;
    if (audio == null || audio.isEmpty) {
      FushiToast.show(
        msg: t.audiobook_transcribe_needs_audio,
        severity: ToastSeverity.warning,
      );
      return;
    }
    final String? bookLanguage = await declaredBookContentLanguage(
      appModel.database,
      widget.bookKey,
    );
    if (!mounted) return;
    final String? srtPath = await _studyClock.whilePaused(
      () => showAsrTranscribeSheet(
        tone: ImportTone.coral,
        context: context,
        audioPaths: List<String>.of(audio),
        languageHint: asrLanguageHintFromBookLanguage(bookLanguage),
      ),
    );
    if (srtPath == null || !mounted) return;
    if (_audioCues.srtBookUid != null) {
      await _openSrtBookReimport(initialTranscriptPath: srtPath);
      return;
    }
    await _openAlignmentImportDialog(initialAlignmentPath: srtPath);
  }

  /// 本书今日 / 累计：只经统一事实面 `loadStatFacts`（统计域 v92 读取纪律）。
  Future<ReaderBookStatTotals> _loadReaderBookStatTotals() async {
    // 窗口按激活配置的历法；await 之前取（侧栏关掉后 ref 不再可读）。
    final StatCalendar calendar = ref.read(activeStatCalendarProvider);
    // includeCounters：今天的查词 / 制卡数从 per-book 计数面切（`lookup_mining_counters`）。
    // 只读本书（m5：全量读在大库上每开一次侧栏都要几百毫秒）。
    final StatFacts facts = await loadRawStatFacts(
      appModel.database,
      use: StatRawUse.openedWork,
      activityLimit: 0,
      includeCounters: true,
      scope: StatFactsScope.media(
        mediaKind: kActivityMediaBook,
        mediaKey: widget.bookKey,
        title: _session.book?.title,
      ),
    );
    return summarizeReaderBookStats(
      facts.dailyBooks,
      counters: facts.counters.lookupCounters,
      bookKey: widget.bookKey,
      title: _session.book?.title,
      window: StatWindow(DateTime.now(), calendar),
    );
  }

  // ── Desktop status footer ─────────────────────────────────────────

  /// 桌面端底部状态行（ッツ Reader 风格）。左：计时器图标 + `<字/时> / h <本次时长>`；
  /// 右：`<已读> / <总字数>  <百分比>%`。常驻、挤压式（预留高见 [_statusFooterReserve]）。
  ///
  /// 绘制门控与底栏同源用 set-once `_hasEverLoaded`（不用每切章翻转的
  /// `_readerContentReady`，否则切章闪烁）；预留高**不**随它翻转，见 getter 注释。
  /// 悬浮底栏（默认形态）唤出时 `Positioned(bottom: 0)` 盖在状态行之上，与顶部进度
  /// pill 被底栏盖住是同一形态。底栏挤压模式下：宽屏读数并进底栏右端，状态行整条
  /// 让位（[_statusFooterAbsorbedByBar]，不画、不占预留，BUG-2467）；窄屏读数独立
  /// 成行时底栏坐在状态行之上（[_wrapBottomChromeBar]）。
  ///
  /// 状态行贴屏底 `bottom: 0`，整条带高 = max(行高, 系统底 inset)：iPhone 上读数落进
  /// home indicator 那 34pt 里，而不是在它上面再叠一条 28pt（BUG-2470）。
  ///
  /// 点状态行 = 点顶部进度 pill 的同义动作（悬浮态唤出 / 收起，挤压态切底栏）。
  /// 纯指针面，不进焦点遍历池（TODO-700 不变式）。
  Widget _buildStatusFooter() {
    // 读数并进底栏那块遮罩时由 [_wrapBottomChromeBar] 画（底部只有一块面、一行
    // 居中读数），这里不再单独铺一层，否则同一串读数上下两份。
    if (!_statusFooterShouldPaint || _statusFooterInBottomBar) {
      return const SizedBox.shrink();
    }
    return Positioned(
      left: MediaQuery.viewPaddingOf(context).left,
      right: MediaQuery.viewPaddingOf(context).right,
      bottom: 0,
      // BUG-1692：状态行排在 WebView **之后**绘制，必须自带 RepaintBoundary，否则并进
      // 页面级 PictureLayer 的整窗 cull rect，macOS 上整块 WebView 收不到鼠标事件。
      child: RepaintBoundary(child: _buildStatusFooterRow(centered: false)),
    );
  }

  /// 读数行本体。屏底独立成行（[_buildStatusFooter]）与并进底栏遮罩最底部
  /// （[_wrapBottomChromeBar]，[_statusFooterInBottomBar]）两处共用同一份，
  /// 差别只有贴右 / 居中。
  Widget _buildStatusFooterRow({required bool centered}) =>
      _withProgress(() => _statusFooterRowContent(centered: centered));

  Widget _statusFooterRowContent({required bool centered}) {
    final ReaderStatusBarLayout layout = _statusBarLayout;
    if (!layout.hasFooter) return _buildStatusFooterWidget(centered: centered);
    return ReaderStatusBarClock(
      tickClock: layout.shows(ReaderStatusBarItem.clock),
      watchBattery: layout.shows(ReaderStatusBarItem.battery),
      builder: (BuildContext context, DateTime now, int? battery) {
        final ReaderStatusBarData data = _statusBarData(now, battery);
        String? slot(ReaderStatusBarSlot s) =>
            _statusBarSlotText(context, layout, s, data);
        return _buildStatusFooterWidget(
          centered: centered,
          slotTexts: (
            start: slot(ReaderStatusBarSlot.footerLeft),
            center: slot(ReaderStatusBarSlot.footerCenter),
            end: slot(ReaderStatusBarSlot.footerRight),
          ),
          slotGestures: _statusBarRowGestures(ReaderStatusBarSlot.footerSlots),
        );
      },
    );
  }

  Widget _buildStatusFooterWidget({
    required bool centered,
    ({String? start, String? center, String? end})? slotTexts,
    ReaderStatusBarRowGestures slotGestures = ReaderStatusBarRowGestures.none,
  }) => ReaderStatusFooter(
    key: const ValueKey<String>('fushi_status_footer'),
    slotTexts: slotTexts,
    slotGestures: slotGestures,
    bottomInset: _viewport.bottomInset,
    centered: centered,
    sessionTotals: _studyClock.sessionTotals,
    currentChars: _progressCurrentChars,
    totalChars: _progressTotalChars,
    showTimer: ReaderFushiSource.instance.showReadingTimer,
    showProgress: ReaderFushiSource.instance.showTopProgressBar,
    showChars: ReaderFushiSource.instance.showSessionChars,
    showSpeed: ReaderFushiSource.instance.showCharsPerHour,
    textColor: _themeTextColor(),
    // 悬浮工具栏样式：读数是一枚浮在正文上的小胶囊（与悬浮工具栏同色），整条
    // 带透明，竖排 / 横排都没有实体底栏。
    backgroundColor: _floatingToolbars
        ? _floatingToolbarColors().container!
        : _chromeSurfaceColor(),
    floating: _floatingToolbars,
    resting: readerStatusFooterResting(
      floating: _bottomBarFloating,
      persistent: _statusFooterPersistent,
      transientVisible: _chromeTransientVisible,
    ),
    onTap: _toggleControlBar,
    // 计时段 = 手动暂停 / 继续；字数 / 字每时 / 进度 = 打开统计浮层。
    statsPaused: _studyClock.needsManualResume,
    onTapTracker: _studyClock.toggleManualPause,
    onTapProgress: _openReadingStatistics,
  );

  /// 手动暂停统计的常驻提示：读数行不在屏上时（悬浮态控制栏收起、四个读数全关）自己
  /// 画在读数行平时所在的屏底右角，坐在此刻画着的底部 chrome 之上。不占正文预留——暂停 /
  /// 继续不能让正文重排。点它继续计时。
  Widget _buildStatsPausedBadge() {
    if (!_statsPausedBadgeShouldPaint) return const SizedBox.shrink();
    final double chrome = popupBottomReserve;
    return Positioned(
      right: MediaQuery.viewPaddingOf(context).right + 4,
      bottom: chrome > 0 ? chrome : _viewport.bottomInset,
      // BUG-1692：与状态行同一条约束，排在 WebView 之后绘制的层自带 RepaintBoundary。
      child: RepaintBoundary(
        child: ReaderStatsPausedBadge(
          key: const ValueKey<String>('fushi_stats_paused_badge'),
          color: _themeTextColor(),
          size: kReaderStatsPausedBadgeStandaloneSize,
          iconSize: 20,
          onPressed: _studyClock.toggleManualPause,
        ),
      ),
    );
  }

  // ── 常驻页眉 / 页脚（反馈 JONk4qmF8V）──────────────────────────────

  /// 页眉：正文上方常驻一行，左 / 中 / 右三格。坐在顶栏预留与顶部进度之下
  /// （[_readerTopOffset] 的最后一段就是它的 [_statusHeaderReserve]），挤压式、
  /// 常驻，不随控制栏显隐；悬浮控制栏唤出时盖在它之上。纯指针面：点它与点状态行
  /// 同义（唤出 / 收起控制栏），不进焦点遍历池。
  Widget _buildStatusHeader() {
    final ReaderStatusBarLayout layout = _statusBarLayout;
    if (!layout.hasHeader || !_hasEverLoaded) return const SizedBox.shrink();
    final EdgeInsets padding = MediaQuery.viewPaddingOf(context);
    return Positioned(
      left: padding.left,
      right: padding.right,
      top: _readerTopOffset - _statusHeaderReserve,
      height: _statusHeaderHeight,
      child: RepaintBoundary(
        child: GestureDetector(
          key: const ValueKey<String>('fushi_status_header'),
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControlBar,
          child: ColoredBox(
            color: _floatingToolbars
                ? Colors.transparent
                : _chromeSurfaceColor(),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ReaderStatusBarClock(
                tickClock: layout.shows(ReaderStatusBarItem.clock),
                watchBattery: layout.shows(ReaderStatusBarItem.battery),
                builder: (BuildContext context, DateTime now, int? battery) {
                  final ReaderStatusBarData data = _statusBarData(now, battery);
                  String? slot(ReaderStatusBarSlot s) =>
                      _statusBarSlotText(context, layout, s, data);
                  return ReaderStatusBarRow(
                    start: slot(ReaderStatusBarSlot.headerLeft),
                    center: slot(ReaderStatusBarSlot.headerCenter),
                    end: slot(ReaderStatusBarSlot.headerRight),
                    style: readerStatusBarTextStyle(_themeTextColor()),
                    gestures: _statusBarRowGestures(
                      ReaderStatusBarSlot.headerSlots,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 一条栏三格（[slots] = 左 / 中 / 右，对应行里的 start / center / end）的分区
  /// 手势：读 [ReaderFushiSource.statusBarActions]，绑了的格子点按 / 长按走与键盘 /
  /// 手柄 / 鼠标同一个执行体 [_executeShortcutAction]；没绑的格子不接手势，点按
  /// 照旧落到整条栏的唤出 / 收起控制栏。
  ReaderStatusBarRowGestures _statusBarRowGestures(
    List<ReaderStatusBarSlot> slots,
  ) {
    final ReaderStatusBarActions actions =
        ReaderFushiSource.instance.statusBarActions;
    if (actions.isEmpty) return ReaderStatusBarRowGestures.none;
    ReaderStatusBarZoneHandlers zone(ReaderStatusBarSlot slot) {
      final ShortcutAction? tap = actions.actionFor(
        slot,
        ReaderStatusBarGesture.tap,
      );
      final ShortcutAction? longPress = actions.actionFor(
        slot,
        ReaderStatusBarGesture.longPress,
      );
      return ReaderStatusBarZoneHandlers(
        onTap: tap == null ? null : () => _executeShortcutAction(tap),
        onLongPress: longPress == null
            ? null
            : () => _executeShortcutAction(longPress),
      );
    }

    return ReaderStatusBarRowGestures(
      start: zone(slots[0]),
      center: zone(slots[1]),
      end: zone(slots[2]),
    );
  }

  String? _statusBarSlotText(
    BuildContext context,
    ReaderStatusBarLayout layout,
    ReaderStatusBarSlot slot,
    ReaderStatusBarData data,
  ) => readerStatusBarSlotText(
    layout,
    slot,
    data,
    locale: Localizations.maybeLocaleOf(context)?.toLanguageTag() ?? 'en',
    formatClock: (DateTime now) =>
        MaterialLocalizations.of(context).formatTimeOfDay(
          TimeOfDay.fromDateTime(now),
          alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
        ),
  );

  /// 页眉 / 页脚这一帧的读数原料：全部取自现有进度状态（不另起采样），页码取
  /// [ReaderProgressState.pageInfo]（只认当前章的那次回报）。
  ReaderStatusBarData _statusBarData(DateTime now, int? battery) {
    final ReaderStatusBarLayout layout = _statusBarLayout;
    final int section = _readingChapter;
    final ReaderChapterPageInfo? pageInfo = _progress.pageInfo;
    final bool pageFresh = pageInfo != null && pageInfo.section == section;
    return ReaderStatusBarData(
      now: now,
      viewMode: _settings?.viewMode ?? ReaderViewMode.paginated,
      batteryLevel: battery,
      chapterTitle: layout.shows(ReaderStatusBarItem.chapterTitle)
          ? _currentChapterLabel()
          : null,
      bookTitle: _session.book?.title,
      chapterPage: pageFresh ? pageInfo.page : null,
      chapterPageTotal: pageFresh ? pageInfo.total : null,
      chapterChars: _progress.chapterCurrent(section),
      chapterCharsTotal: _progress.chapterTotal(section),
      bookChars: _progressCurrentChars,
      bookCharsTotal: _progressTotalChars,
    );
  }

  /// 进度刷新后补采一次分页页码：只在页眉 / 页脚放了「本章页码」且当前模式有页
  /// （[ReaderViewMode.hasPages]）时才多跑这一次 `pageInfo()`（连续 / VN 的页码项
  /// 改画本章进度，见 [readerStatusBarItemText]）。
  Future<void> _refreshStatusBarPageInfo() async {
    if (!_statusBarLayout.shows(ReaderStatusBarItem.chapterPage)) return;
    if (!(_settings?.viewMode ?? ReaderViewMode.paginated).hasPages) return;
    final int section = _currentChapter;
    final (int, int)? info = await _bookmarkPageInfo();
    if (!mounted || info == null || section != _currentChapter) return;
    _progress.pageInfo = (section: section, page: info.$1, total: info.$2);
  }

  /// 悬浮态状态行收起后留在屏底的细进度线（[ReaderProgressEdgeLine]）：
  /// 贴 `bottom: 0`，不占预留、长按后可拖动预览；状态行唤出时它让位（同一真相源
  /// [readerProgressEdgeLineVisible]）。
  Widget _buildProgressEdgeLine() {
    if (!_progressEdgeLineShouldPaint) return const SizedBox.shrink();
    final double ratio = readerProgressRatio(
      current: _progressCurrentChars,
      total: _progressTotalChars,
    )!;
    final int total = _progressTotalChars!;
    final Widget track = ReaderEdgeScrubber(
      ratio: ratio,
      color: _themeTextColor(),
      pill: _floatingToolbars,
      onCommit: (double fraction) => unawaited(
        _jumpToGlobalCharOffset((fraction * total).round().clamp(0, total - 1)),
      ),
    );
    return Positioned(
      left: MediaQuery.viewPaddingOf(context).left,
      right: MediaQuery.viewPaddingOf(context).right,
      bottom: _floatingToolbars
          ? (_viewport.bottomInset > 6 ? _viewport.bottomInset : 6)
          : 0,
      child: _floatingToolbars
          ? Center(
              child: RepaintBoundary(child: SizedBox(width: 96, child: track)),
            )
          : RepaintBoundary(child: track),
    );
  }

  /// 顶栏 / 底栏 / 状态行的底色：悬浮态半透明盖在正文上，挤压态即主题背景
  /// （[readerChromeSurfaceColor]）。
  Color _chromeSurfaceColor() => readerChromeSurfaceColor(
    _themeBackgroundColor(),
    floating: _bottomBarFloating,
  );

  /// 本章总字数 / 已读字数（状态行括号段 / 预计读完）——派生量在
  /// [ReaderProgressState]，这里只是按当前章取。
  // 「本章」跟阅读位置走（歌词模式 = 当前句所在章，见 [_readingChapter]）。
  int? get _footerChapterTotalChars => _progress.chapterTotal(_readingChapter);
  int? get _footerChapterCurrentChars =>
      _progress.chapterCurrent(_readingChapter);

  /// 播放条右端的状态文字（与状态行同一套文案 / 同一读口），只在桌面端播放条可见时用。
  Widget _buildBarStatusText() => _withProgress(
    () => ReaderStatusInline(
      sessionTotals: _studyClock.sessionTotals,
      currentChars: _progressCurrentChars,
      totalChars: _progressTotalChars,
      showTimer: ReaderFushiSource.instance.showReadingTimer,
      showProgress: ReaderFushiSource.instance.showTopProgressBar,
      showChars: ReaderFushiSource.instance.showSessionChars,
      showSpeed: ReaderFushiSource.instance.showCharsPerHour,
      textColor: _themeTextColor(),
      statsPaused: _studyClock.needsManualResume,
      onToggleTimer: _studyClock.toggleManualPause,
      onOpenStats: _openReadingStatistics,
    ),
  );

  // ── Top Progress Bar ──────────────────────────────────────────────

  Widget _buildTopProgressBar() {
    // TODO-975：悬浮模式额外受 _chromeTransientVisible 门控（_topProgressShouldPaint）；
    // 挤压模式恒随 _showTopProgress（旧行为）。
    if (_lyrics.mode || !_topProgressShouldPaint) {
      return const SizedBox.shrink();
    }

    final double ratio = (_progressCurrentChars! / _progressTotalChars!).clamp(
      0.0,
      1.0,
    );
    final Color infoColor = _themeTextColor();
    final String position = ReaderFushiSource.instance.topProgressPosition;

    // TODO-1136 / BUG-frosted：进度文字直接叠在正文上，浅色书/复杂背景下看不清，
    //  在文字后面加一层毛玻璃（frosted glass）背景提升可读性——经典配方
    //  （ClipRRect > BackdropFilter(ImageFilter.blur) > 半透明 Container），背景/文字
    //  色跟随当前主题（_themeBackgroundColor / _themeTextColor），不硬编码。
    //  BUG-887：毛玻璃只在**悬浮**模式有意义——那时进度真正浮在正文之上。挤压模式
    //  下 strip 预留了自身高度、正文被推到其下方，pill 落在预留区（正文空白顶边距
    //  = 主题背景）之上，背后并无正文，毛玻璃既无意义又会显出一块贴着正文首行的模糊
    //  矩形（横线字如「一」「ー」尤为明显）。故 frostedFill 仅悬浮态使用。
    final Color frostedFill = _themeBackgroundColor().withValues(
      alpha: _isReaderThemeDark ? 0.42 : 0.55,
    );

    // TODO-728: position-aware top progress + tap-to-toggle chrome.
    //  - The Positioned strip spans the available width (16px side margins);
    //    [Align] pushes the pill to the configured side (left/center/right).
    //  - The opaque [GestureDetector] wraps ONLY the frosted pill, so its hit
    //    box is the pill's own bounds. A tap on it toggles/collapses the chrome
    //    (the pointer-only equivalent of readerToggleChrome / M / gamepad-Y); a
    //    tap anywhere ELSE in the strip is NOT inside the GestureDetector child,
    //    so it passes through to the WebView and does not swallow text selection
    //    (penetration guard).
    //  - No Focus/canRequestFocus wrapper: this stays a pure pointer surface and
    //    must never enter the focus-traversal pool (TODO-700 invariant).
    final Text label = Text(
      '$_progressCurrentChars / $_progressTotalChars'
      '  ${(ratio * 100).toStringAsFixed(2)}%',
      key: const ValueKey<String>('fushi_progress'),
      style: TextStyle(
        fontSize: _ReaderFushiPageState._infoFontSize,
        color: infoColor,
      ),
      textAlign: readerTopProgressTextAlign(position),
    );

    // BUG-887：仅悬浮态套毛玻璃；挤压态是纯文字，无背景无模糊（见上方 frostedFill
    //  注释）。两态纵向内边距同源 [kTopProgressPillVerticalPadding]，pill 实高不超
    //  预留 [_infoStripHeight]（= [kTopProgressStripHeight]，BUG-547 已把预留同步含
    //  该内边距），保证挤压态 pill 落在预留区内、绝不压住正文首行。
    // BUG-969：BackdropFilter 每个栅格化帧都重采背景+重跑高斯，与内容是否变化
    //  无关。快速设置抽屉开着时 pill 压在 modal scrim 下，blur 与纯半透明底肉眼
    //  无差，抽屉滚动的每一帧却仍付 saveLayer+回读 → 120Hz 直接掉帧。被遮挡期间
    //  保留半透明底（形状/可读性不变）、只跳过 blur（topProgressPillShowsBlur）。
    final Widget frostedInner = Container(
      color: frostedFill,
      padding: const EdgeInsets.symmetric(
        horizontal: 8,
        vertical: kTopProgressPillVerticalPadding,
      ),
      child: label,
    );
    final Widget pill =
        topProgressUsesFrostedGlass(floating: _topProgressFloating)
        ? ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child:
                topProgressPillShowsBlur(
                  floating: _topProgressFloating,
                  obscured: _panel.sessionOpen,
                )
                ? BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: frostedInner,
                  )
                : frostedInner,
          )
        : Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: kTopProgressPillVerticalPadding,
            ),
            child: label,
          );

    return Positioned(
      top: _topChromeInset,
      left: 16,
      right: 16,
      child: Align(
        alignment: readerTopProgressAlignment(position),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControlBar,
          // BUG-1692：进度 pill 排在 WebView **之后**绘制。不自带 RepaintBoundary
          // 就会并进页面级 RepaintBoundary 那张 cull rect = 整窗的 PictureLayer，
          // macOS engine 把整窗写进 FlutterMutatorView 的 _hitTestIgnoreRegion，
          // 于是整块 WebView 收不到任何鼠标事件（点击/划词/翻页全死）。包一层让
          // 它自成一张紧致 bounds 的图层，忽略区只剩 pill 自己那一小块。
          child: RepaintBoundary(child: pill),
        ),
      ),
    );
  }

  // ── Theme Colors ──────────────────────────────────────────────────

  // 手调纸色预设的单一真源在 [kReaderPaperPresets]（设置页纸色色卡共用）。
  static const Map<String, ReaderThemeColors> _themeMap = kReaderPaperPresets;

  /// 见 [readerThemeOverridesOf]。
  ReaderThemeOverrides get _customReaderThemeOverrides =>
      readerThemeOverridesOf(appModel.themeNotifier);

  /// 当前主题的阅读器角色色，见 [readerThemeColorsOf]。
  ReaderThemeColors get _readerThemeColors =>
      readerThemeColorsOf(appModel.themeNotifier);

  /// 「跟随主题」时的 M3E 阅读配色（[readerFollowThemePalette]）：注音色、原生
  /// 选区、工具栏底色这些五角色之外的槽位从这里取。预设纸色 / 自定义钉了纸色 /
  /// 墨水屏时为 null，各调用点保持旧行为。
  FushiReaderPalette? get _followThemePalette {
    if (appModel.themeNotifier.einkMode) return null;
    return readerFollowThemePalette(
      themeKey: appModel.themeNotifier.readerThemeKey,
      presetMap: _themeMap,
      scheme: appModel.themeNotifier.buildColorScheme(
        appModel.themeNotifier.isDarkMode ? Brightness.dark : Brightness.light,
      ),
      customOverrides: _customReaderThemeOverrides,
    );
  }

  /// 当前主题 key 的手调纸色预设此刻是否生效（明暗与 app 一致，见
  /// [readerPresetFor]）；墨水屏下 CSS 另走纯黑白，这里只管非墨水屏。
  bool get _readerPresetApplies =>
      readerPresetFor(
        themeKey: appModel.themeNotifier.readerThemeKey,
        presetMap: _themeMap,
        scheme: appModel.themeNotifier.buildColorScheme(
          appModel.themeNotifier.isDarkMode
              ? Brightness.dark
              : Brightness.light,
        ),
      ) !=
      null;

  /// 正文 CSS 依赖的全部配色输入的指纹（五角色 + 跟随主题的额外槽位 + 预设是否生效
  /// + 墨水屏明暗）。
  Object _readerThemeSignature() {
    final FushiReaderPalette? palette = _followThemePalette;
    return (
      _readerThemeColors,
      palette?.rubyText,
      palette?.nativeSelection,
      _readerPresetApplies,
      appModel.themeNotifier.einkMode,
      appModel.themeNotifier.isDarkMode,
    );
  }

  /// app 主题 / 明暗在阅读器外变了：配色指纹变化才重注入正文 CSS（分页 / 滚动 /
  /// VN 共用同一份 CSS），并同步词典弹窗 / 歌词 / chrome。
  void _onAppThemeMaybeChanged() {
    if (!mounted || _settings == null) return;
    if (_readerThemeSignature() == _cssThemeSignature) return;
    _chapterContent.invalidateStyle();
    unawaited(_onThemeChanged());
    unawaited(_applyStylesLive());
  }

  Color _themeBackgroundColor() => _readerThemeColors.bg;

  Color _themeTextColor() => _readerThemeColors.fg;

  Color _themeSentenceAudioHighlightColor() =>
      _readerThemeColors.sentenceAudioHighlight;

  bool get _isReaderThemeDark => _readerThemeColors.dark;

  String get _readerBackgroundHex {
    final Color bg = _themeBackgroundColor();
    return '#${(bg.value & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  String? get _customThemeTextCss {
    final Color c = _themeTextColor();
    return _ReaderFushiPageState._colorToCssRgba(c);
  }

  Future<void> _onThemeChanged() async {
    // HBK-AUDIT-117: persist the reader theme here, in the theme-change flow,
    // instead of as a hidden side effect of _applyChapterHighlights (which only
    // ran when the chapter had favorites).
    await _settings?.setTheme(appModel.themeNotifier.readerThemeKey);
    _syncDictionaryTheme();
    if (appModel.prefsRepo.showFloatingLyric) {
      // reader 主题变了：让 session 用新的 reader 样式重刷悬浮窗
      // （reader 样式已在 attach 时 install 进 session）。
      await appModel.audiobookHost.audiobookSession.applyFloatingLyricStyle();
    }
    if (_lyrics.mode) {
      await _updateLyricsStyleLive();
    }
    if (mounted) _rebuild(() {});
  }

  /// 把当前取值喂给 [resolveDictionaryPopupTheme]——弹窗覆盖主题的全部决策
  /// （含墨水屏两条不变式）都在那个纯函数里，本方法不再自己拼 ThemeData。
  ///
  /// 非墨水屏下的语义不变：app 真实 ColorScheme（主题色 / 高亮 / 描边跟用户主题）
  /// + 纸色与字色盖上去的中性角色。以前是拿纸色当 seed 重造整套 ColorScheme，
  /// 弹窗里的按钮、查到词高亮全由纸色派生，与用户设的主题色完全脱钩（改了主题色
  /// 最高频的查词面不变色）。中性梯度与编辑页预览 / ColorScheme 用同一个
  /// [deriveSurfaceRolesFrom]，所见即所得。
  void _syncDictionaryTheme() {
    // 决策全在 [resolveDictionaryPopupTheme]（纯函数、可直接断言）：它保证覆盖
    // 主题带上 FushiEinkTheme 扩展、配色取 app ColorScheme。这里只负责把
    // AppModel / 阅读器主题的当前取值喂进去。
    final DictionaryPopupTheme resolved = resolveDictionaryPopupTheme(
      eink: appModel.themeNotifier.einkMode,
      einkDark: appModel.themeNotifier.isDarkMode,
      readerDark: _isReaderThemeDark,
      buildColorScheme: appModel.themeNotifier.buildColorScheme,
      textTheme: appModel.textTheme,
      designSystemInputs:
          appModel.themeNotifier.designSystemPreference.designSystemInputs,
      shell: appModel.themeNotifier.shellTheme,
      appleAccent: appModel.themeNotifier.exactSystemAccent,
      // 歌词模式：弹窗跟歌词页同一份封面取色 scheme（MD3）；退出后这里回到 null，
      // 弹窗恢复 app ColorScheme。
      lyricsCoverScheme: _lyrics.mode ? _lyrics.themeHost?.coverScheme : null,
      // Apple：歌词页恒深色档，弹窗同一配方（见 resolveDictionaryPopupTheme）。
      lyricsMode: _lyrics.mode,
    );
    appModel.setOverrideDictionaryColor(resolved.fillColor);
    appModel.setOverrideDictionaryTheme(resolved.theme);
  }

  /// 歌词主题宿主发布了新主题（封面取色到达 / 歌词覆盖层挂上或撤下 / 根主题变）：
  /// 弹窗覆盖主题跟着重算。
  void _onLyricsThemeHostChanged() {
    if (!mounted) return;
    _syncDictionaryTheme();
  }

  // ── JS result helpers (evaluateJavascript returns dynamic) ────────

  static bool _didScroll(dynamic result) {
    if (result is String) {
      return result.trim().replaceAll('"', '') == 'scrolled';
    }
    return false;
  }

  static bool _didConsumePageTurn(dynamic result) {
    if (_didScroll(result)) return true;
    if (result is String) {
      // VN 的第一次前进可能只完成当前屏的打字渐显。它虽然没有移动屏索引，
      // 但已经完整消费了翻页意图，绝不能落进章节边界分支；同时它不算真实
      // 滚屏，调用方不会误跑 caret 的跨页重锚。
      return result.trim().replaceAll('"', '') == 'revealed';
    }
    return false;
  }

  // ── Popup Audio Controls ───────────────────────────────────────────

  /// 第 [section] 章的收藏变了，重画歌词页与正文上的标记。正文只画给 [_controller]
  /// 装着的那一章（[_currentChapter]，读完库再核对）：歌词模式下收藏的句子、查词的 cue
  /// 都可以在别的章，把那一章的收藏下发过去会清掉正文原有的高亮。
  ///
  /// [freshId]：刚收藏的那条，笔触样式下给它放一次落笔动画（只有收藏动作传）。
  Future<void> _refreshSectionHighlights(int section, {String? freshId}) async {
    if (_controller == null) return;
    if (_lyrics.mode) await _applyLyricsFavorites();
    final List<FavoriteSentence> chapterFavs = await _mining
        .favoritesForSection(section);
    if (!mounted || _controller == null || section != _currentChapter) {
      return;
    }
    await HighlightBridge.applyHighlights(
      _controller!,
      chapterFavs,
      backgroundHex: _readerBackgroundHex,
      freshIds: freshId == null ? const <String>[] : <String>[freshId],
    );
    await _controller!.evaluateJavascript(
      source:
          'if (!window.__fushiCssHighlightsSupported) { window.fushiReader && window.fushiReader.buildNodeOffsets(); }',
    );
  }

  Future<void> _annotateSelection(ReaderMenuSelection selection) async {
    final String? uid = _session.uid;
    final int? section = selection.sectionIndex;
    final int? offset = selection.offset;
    final String excerpt = selection.data.text.trim();
    if (uid == null ||
        section == null ||
        offset == null ||
        offset < 0 ||
        excerpt.isEmpty) {
      FushiToast.show(
        msg: t.no_sentence_selected,
        severity: ToastSeverity.error,
      );
      return;
    }
    final int count = _bookmarkChapterCharCount(section);
    final String? note = await showFushiTextInputDialog(
      context: context,
      title: t.reader_annotation_add,
      message: excerpt,
      maxLines: 5,
    );
    if (!mounted || uid != _session.uid || note == null) return;
    final Bookmark mark = Bookmark(
      sectionIndex: section,
      normCharOffset: count <= 0
          ? 0
          : (offset / count * 10000).round().clamp(0, 10000),
      charOffset: offset,
      label: readerAnnotationLabel(note, excerpt),
      createdAt: DateTime.now(),
      bookUid: uid,
      bookTitle: _session.book?.title,
    );
    await BookmarkRepository(appModel.database).addBookmark(uid, mark);
    if (!mounted) return;
    await _clearReaderAppSelection();
    FushiToast.show(
      msg: t.reader_bookmark_added,
      severity: ToastSeverity.success,
    );
  }

  Future<void> _toggleFavoriteSentence({ReaderMenuSelection? selection}) async {
    if (_controller == null || _session.book == null) return;
    final String sentence =
        selection?.data.text ??
        appModel.currentMediaSource?.currentSentence.text ??
        '';
    if (sentence.isEmpty) {
      FushiToast.show(
        msg: t.no_sentence_selected,
        severity: ToastSeverity.error,
      );
      return;
    }

    final int? section = selection == null
        ? _favoriteSectionIndex
        : selection.sectionIndex;
    final sentenceRange = selection != null
        ? (selection.offset != null && selection.length != null
              ? (offset: selection.offset!, length: selection.length!)
              : null)
        : _selection.studySpan;
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(
      appModel.database,
    );
    Future<void> refreshHighlights({String? freshId}) async {
      if (!mounted) return;
      if (section != null) {
        await _refreshSectionHighlights(section, freshId: freshId);
      } else if (_lyrics.mode) {
        await _applyLyricsFavorites();
      }
    }

    // Resolve identity for this action; cached lookup favorite state can belong
    // to another sentence, including when a right-click selection is used.
    final String? matchedId = await repo.matchedFavoriteId(
      text: sentence,
      bookKey: widget.bookKey,
      sectionIndex: section,
      normCharOffset: sentenceRange?.offset,
    );
    if (matchedId != null) {
      await repo.removeById(matchedId);
      _mining.invalidateFavorites();
      _rebuild(() => _mining.currentSentenceFavorited = false);
      await refreshHighlights();
      FushiToast.show(msg: t.favorite_removed, severity: ToastSeverity.success);
      return;
    }

    // 从查词弹窗顶栏 ★ 收藏（无划选）时记下当时查的那个词，收藏夹在句子旁显示、
    // 批量制卡以它为词条；划选 / 右键菜单收藏没有查词对象，不记。
    final ({String expression, String reading})? headword = selection == null
        ? leadingHeadwordOf(rootLookupResult)
        : null;
    final FavoriteSentence fav = FavoriteSentence(
      text: sentence,
      bookTitle: _session.book!.title,
      chapterLabel: section == null
          ? null
          : _currentChapterLabelFor(section, charOffset: sentenceRange?.offset),
      createdAt: DateTime.now(),
      bookKey: widget.bookKey,
      sectionIndex: section,
      normCharOffset: sentenceRange?.offset,
      normCharLength: sentenceRange?.length,
      // BUG-893：补 dateKey，否则阅读统计「收藏语句」计数恒为 0（视频收藏路径早已带
      // dateKey，唯独书内收藏漏了）。source 用默认（书籍），与统计分桶口径一致。
      dateKey: await appModel.database.resolveActiveStatDateKey(DateTime.now()),
      expression: headword?.expression,
      reading: headword?.reading,
      // 反馈 fMicnouU6V：用户在「高亮样式 → 收藏」里选的新收藏颜色。
      color: ReaderFushiSource.instance.favoriteHighlightColor,
    );
    await repo.add(fav);
    _mining.invalidateFavorites();
    _rebuild(() => _mining.currentSentenceFavorited = true);
    await refreshHighlights(freshId: fav.id);
    FushiToast.show(msg: t.favorite_added, severity: ToastSeverity.success);
  }

  /// 收藏句对应的音频 cue：按章取句级 cue，命中 `normCharOffset` 所在区间的那句。
  /// 「播放收藏」与歌词模式「跳到收藏」共用。没挂有声书 / 收藏缺偏移 → null。
  AudioCue? _favoriteAudioCue(FavoriteSentence fav) {
    final int? offset = fav.normCharOffset;
    final int? section = fav.sectionIndex;
    if (offset == null || section == null) return null;
    return _audioCueAtCharOffset(section, offset);
  }

  /// 章 [section] 内覆盖字符偏移 [offset]（`getNormalizedOffset` 口径）的句子 cue；
  /// 没挂有声书 / 对齐没覆盖到时 null。收藏句与书签（歌词模式）共用。
  AudioCue? _audioCueAtCharOffset(int section, int offset) {
    final AudiobookPlayerController? ctrl = _audiobook.controller;
    if (ctrl == null) return null;
    return audioCueNearStudyOffset(
      ctrl.sentenceAudioCuesForSection(section),
      section: section,
      studyOffset: StudyOffset(offset),
      studyRangeOf: _studyRangeForAudioFragment,
      requireCoverage: true,
    );
  }

  /// 导航抽屉「书内搜索」命中后的跳转（从 [_buildQuickSettingsSheet] 的内联闭包抽出；
  /// 歌词模式下不接线——歌词页里没有正文命中的落点，见 BUG-2596）。
  Future<void> _jumpToSearchResult(
    BookSearchResult result,
    String query,
  ) async {
    if (!mounted || _session.book == null || _controller == null) return;
    await _recordTextJumpDeparture(source: JumpSource.search);
    if (!mounted) return;
    // 搜索跳转是跳转不是阅读：字数账本（ReadUnitLedger）不需要播种——跳走前那页
    // 在落点的首个 arrive 时结算，命中处之前跳过的正文从未成为当前单元、不计。
    final String preciseLocateJs =
        ReaderPaginationScripts.scrollToSearchMatchInvocation(
          query,
          result.charOffset,
        );
    final ReaderSearchJumpAction action = decideReaderSearchJump(
      targetChapter: result.sectionIndex,
      currentChapter: _currentChapter,
      restoreInFlight: _restoreInFlight,
      readerContentReady: _readerContentReady,
    );
    switch (action) {
      case ReaderSearchJumpAction.navigate:
        // TODO-1309：跨章搜索跳转把「章内定位」排进导航的原子恢复链（settle 之后应用），
        // 不再在 restore 完成微任务里抢发被 settle-reflow / 连续重锚采样冲回章首（双跳，
        // 首跳只到章节）。去掉旧的首跳失败早退分支——旧代码首跳超时/代际 stale 时会停在
        // 章首、要点第二次才走「同章直接 restore」才生效；现在定位随恢复落定 settle
        // 之后由 _applyPendingPreciseLocate 确定性应用。文本命中无法用分数烘进 shell，故走
        // preciseLocateJs 队列（书签/收藏用 progress 烘进导航）。
        await _navigateToChapterAndWait(
          result.sectionIndex,
          manual: true,
          preciseLocateJs: preciseLocateJs,
        );
        return;
      case ReaderSearchJumpAction.replacePending:
        // _currentChapter 在 loadUrl 前就切到逻辑目标章。DOM 尚未 ready 时再次选择
        // 同章结果，必须更新本导航代际的 pending；直接 evaluate 会命中旧 DOM，
        // 且首条 pending 会在 restore settle 后反过来覆盖用户最后一次选择。
        _preciseLocateQueue.replace(
          generation: _navigateGeneration,
          js: preciseLocateJs,
        );
        return;
      case ReaderSearchJumpAction.evaluateNow:
        // 同章且 DOM 已 settle：直接定位（既有正常路径）。
        await _controller!.evaluateJavascript(source: preciseLocateJs);
        return;
    }
  }

  /// TODO-1308 问题②（BUG-696 根因①）：书内收藏面板跳转的唯一真实路径——quick
  /// settings sheet 的 onJumpToFavorite 与 debugJumpToFavorite 测试钩子都走这里。
  Future<void> _jumpToFavoriteSentence(FavoriteSentence fav) async {
    if (fav.sectionIndex == null) return;
    await _recordTextJumpDeparture(source: JumpSource.favorite);
    // BUG-2596：歌词模式下「跳到收藏」= 把音频定位到那句 cue（歌词页随 cue 推进
    // 高亮/滚过去），与跳章同一条路；正文导航会把歌词文档换成 EPUB 章。找不到
    // 对应 cue（收藏落在对齐没覆盖的正文）就什么都不做——歌词里没有它。
    if (_lyrics.mode) {
      final AudioCue? target = _favoriteAudioCue(fav);
      if (target != null) {
        await _audiobook.controller?.skipToCue(
          target,
          jumpSource: JumpSource.favorite,
        );
      }
      return;
    }
    final int? normCharOffset = fav.normCharOffset;
    // TODO-1308 问题②（BUG-696 根因①）：fav.normCharOffset 是写入端
    // （lookup.part / mining.part 的 sentenceNormalizedOffset，即 JS
    // getNormalizedOffset）产的**章内绝对学习单位索引**（0..数千），不是书签的
    // 0-10000 进度分数。旧代码把它 /10000.0 当分数还原 → 0.0x 分数恒落章节开头。
    // BUG-459 只修了收藏页冷启动入口（charAnchor 绝对锚），书内收藏面板这条
    // 从未修到；TODO-1309 重写 handler 时又原样保留了 /10000。改走与冷启动
    // 同构的绝对字符锚链：跨章把 charOffset（+句尾锚，BUG-461 整句对齐）烘进
    // 导航原子恢复；同章直接 restoreToCharOffset（与 restoreProgress 同族
    // restore 入口，notifyRestoreComplete 副作用形状一致）。书签（onJumpToBookmark）
    // 的 normCharOffset 才是真分数，/10000 保持不变。
    final int? favLen = fav.normCharLength;
    final int charOffsetEnd =
        (normCharOffset != null && favLen != null && favLen > 0)
        ? normCharOffset + favLen
        : -1;
    // BUG-876（「点收藏有时跳不过去」根因修复）：normCharOffset 可能缺失——收藏写入端
    // （`_toggleFavoriteSentence`）的 `sentenceRange?.offset` 依赖 JS getNormalizedOffset
    // 解析出章内偏移，跨 ruby / 复杂节点的选区可能返 null → 存 null。此时旧跳转：同章
    // `restoreToCharOffset` 被 `normCharOffset != null` 门吞成**静默 no-op**（什么都不动），
    // 跨章 charOffset=null → progress 0 落**章首**——正是用户报的「有时能跳、有时跳不过去」
    // （能否跳取决于该条收藏写入时有没有拿到 offset）。收藏条目**总有文本**，故缺 offset 时
    // 回退到与「搜索跳转」同一条 by-text 定位原语 `scrollToSearchMatch`（按句文本在章内命中，
    // 不依赖脆弱的持久化 offset；整句文本在章内通常唯一，hint=0 即命中）。有效 offset 仍走
    // 精确 `restoreToCharOffset` / 字符锚导航（现有正常路径逐字节不变，向后兼容既有可跳收藏）。
    final String favText = fav.text.trim();
    final bool useOffset = normCharOffset != null;
    final String? textLocateJs = useOffset || favText.isEmpty
        ? null
        : ReaderPaginationScripts.scrollToSearchMatchInvocation(favText, 0);
    if (fav.sectionIndex != _currentChapter) {
      await _navigateToChapterAndWait(
        fav.sectionIndex!,
        manual: true,
        charOffset: useOffset ? normCharOffset : null,
        charOffsetEnd: charOffsetEnd,
        preciseLocateJs: textLocateJs,
      );
      return;
    }
    if (!mounted || _controller == null) return;
    // BUG-2225：同章收藏跳转不经 _beginNavigation，离开当前页在此结算（by-text
    // 回退路径只滚动、不 notifyRestoreComplete，旧页在落点首个 arrive 时照常结算，
    // 但同样属于「跳走」，一并在此 leave 保持同一语义）。
    _readLedger.leave();
    if (useOffset) {
      await _controller!.evaluateJavascript(
        source:
            'window.fushiReader && window.fushiReader'
            '.restoreToCharOffset($normCharOffset, $charOffsetEnd);',
      );
    } else if (textLocateJs != null) {
      await _controller!.evaluateJavascript(source: textLocateJs);
    }
  }

  /// 收藏面板每行的「阅读位置」标签（如 `78.6%`）。用本次阅读会话已建好的每章字符
  /// 账本（`_chapterCumulativeChars` / `_chapterCharCounts`，与顶栏进度同源）把收藏的
  /// (章节, 章内偏移) 折算成全书进度分数（[favoriteBookProgressFraction]）。账本未就绪
  /// / 无 sectionIndex / 折算失败时返回 null（不显示，绝不显示错误位置）。
  String? _favoritePositionLabel(FavoriteSentence fav) {
    final int? section = fav.sectionIndex;
    return section == null
        ? null
        : _bookPositionLabel(section, fav.normCharOffset);
  }

  /// 章 [section] 内偏移 [charOffset] 在全书的位置（`78.6%`）；每章字符账本没就绪时
  /// 为 null。收藏句与书签两种行共用。
  String? _bookPositionLabel(int section, int? charOffset) {
    final double? fraction = favoriteBookProgressFraction(
      cumulativeChars: _chapterCumulativeChars,
      charCounts: _chapterCharCounts,
      sectionIndex: section,
      normCharOffset: charOffset,
    );
    return fraction == null ? null : '${(fraction * 100).toStringAsFixed(1)}%';
  }

  // ── 书签（小说阅读器，2026-10 恢复） ─────────────────────────────────────

  /// 本书全部书签（新的在上）；书的稳定 uid 缺失或读库失败时为空表。
  Future<List<Bookmark>> _bookmarksForBook() async {
    final String? uid = _session.uid;
    if (uid == null) return const <Bookmark>[];
    try {
      final List<Bookmark> rows = await BookmarkRepository(
        appModel.database,
      ).getBookmarks(uid);
      return readerBookmarksNewestFirst(rows);
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi._bookmarksForBook', e, stack);
      return const <Bookmark>[];
    }
  }

  /// 章 [section] 的学习单位总数（未知 0）。
  int _bookmarkChapterCharCount(int section) =>
      section >= 0 && section < _chapterCharCounts.length
      ? _chapterCharCounts[section]
      : 0;

  /// 当前页的章内字符区间 + 页首章内进度分数（加书签 / 判「当前页有没有书签」）。
  ///
  /// - 歌词模式：当前句即「当前页」（[_readingPositionFromCurrentCue]，与旧实现
  ///   `_syncPositionFromCurrentCue` 同一份映射），区间是句首单点。
  /// - 正文：现取 `fushiProgressDetails`（第三 / 四段 = 视口首 / 尾字符偏移）。重锚在飞
  ///   / 翻页动画中它返 null，退回阅读器最近回报的位置（同章才算数）。
  ///
  /// 都拿不到时 null（不加书签、也不判当前页）。
  Future<({ReaderBookmarkPageRange range, double progress})?>
  _bookmarkPagePosition() async {
    if (_lyrics.mode) {
      final ({int section, double progress, int charOffset})? cue =
          _readingPositionFromCurrentCue();
      if (cue == null || cue.charOffset < 0) return null;
      return (
        range: (
          section: cue.section,
          charStart: cue.charOffset,
          charEnd: -1,
          chapterCharCount: _bookmarkChapterCharCount(cue.section),
        ),
        progress: cue.progress,
      );
    }
    final InAppWebViewController? controller = _controller;
    if (controller == null) return null;
    final int section = _currentChapter;
    ReaderStableProgressDetails? details;
    try {
      details = parseReaderStableProgressDetails(
        await controller.evaluateJavascript(
          source: ReaderPaginationScripts.stableProgressInvocation(),
        ),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushi._bookmarkPagePosition',
        e,
        stack,
      );
    }
    if (details != null && details.charOffset >= 0) {
      return (
        range: (
          section: section,
          charStart: details.charOffset,
          charEnd: details.charOffsetEnd,
          chapterCharCount: _bookmarkChapterCharCount(section),
        ),
        progress: details.progress,
      );
    }
    final ReadingAnchor? committed = _position.state.committed;
    if (committed != null &&
        committed.section == section &&
        committed.charOffset >= 0) {
      return (
        range: (
          section: section,
          charStart: committed.charOffset,
          charEnd: -1,
          chapterCharCount: _bookmarkChapterCharCount(section),
        ),
        progress: committed.progress,
      );
    }
    return null;
  }

  /// 分页模式下当前页 / 本章总页数（`pageInfo()`，1 起）；连续 / 歌词模式或引擎
  /// 未落定时 null。
  Future<(int, int)?> _bookmarkPageInfo() async {
    final InAppWebViewController? controller = _controller;
    if (controller == null || _lyrics.mode) return null;
    try {
      final Object? raw = await controller.evaluateJavascript(
        source: ReaderPaginationScripts.pageInfoInvocation(),
      );
      if (raw is! String) return null;
      final String trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed == 'null') return null;
      final Object? decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) return null;
      final int? current = (decoded['currentPage'] as num?)?.toInt();
      final int? total = (decoded['totalPages'] as num?)?.toInt();
      if (current == null || total == null || total <= 0) return null;
      return (current, total);
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderFushi._bookmarkPageInfo', e, stack);
      return null;
    }
  }

  /// 在当前页加一条书签并落库；返回带 id 的书签（拿不到位置 / 没有 uid 时 null）。
  ///
  /// 位置以字符偏移为准（[Bookmark.charOffset] = 页首字符），`normCharOffset` 仍写
  /// 0-10000 页首分数，兼容只认分数的旧端（备份 / 同步 / 桌面 CLI）。
  Future<Bookmark?> _addBookmarkAtCurrentPosition() async {
    final String? uid = _session.uid;
    if (uid == null || _session.book == null) return null;
    final ({ReaderBookmarkPageRange range, double progress})? page =
        await _bookmarkPagePosition();
    if (page == null || !mounted) return null;
    final (int, int)? pageInfo = await _bookmarkPageInfo();
    if (!mounted) return null;
    final ReaderBookmarkPageRange range = page.range;
    final Bookmark draft = Bookmark(
      sectionIndex: range.section,
      normCharOffset: (page.progress.clamp(0.0, 1.0) * 10000).round(),
      label: _currentChapterLabelFor(
        range.section,
        charOffset: range.charStart,
      ),
      createdAt: DateTime.now(),
      bookUid: uid,
      bookTitle: _session.book?.title,
      pageInChapter: pageInfo?.$1,
      totalPagesInChapter: pageInfo?.$2,
      charOffset: range.charStart,
    );
    final int id = await BookmarkRepository(
      appModel.database,
    ).addBookmark(uid, draft);
    return Bookmark(
      id: id,
      sectionIndex: draft.sectionIndex,
      normCharOffset: draft.normCharOffset,
      label: draft.label,
      createdAt: draft.createdAt,
      bookUid: uid,
      bookTitle: draft.bookTitle,
      pageInChapter: draft.pageInChapter,
      totalPagesInChapter: draft.totalPagesInChapter,
      charOffset: draft.charOffset,
    );
  }

  /// 删除一条书签（按 id；没有 id 的书签不是从库里读出来的，不处理）。
  Future<void> _deleteBookmark(Bookmark bookmark) async {
    final int? id = bookmark.id;
    if (id == null) return;
    await BookmarkRepository(appModel.database).removeBookmarkById(id);
  }

  /// 跳到书签：有精确字符偏移走字符锚（跨章烘进导航原子恢复、同章
  /// `restoreToCharOffset`），旧书签按分数（同章 `restoreProgress`）。与
  /// [_jumpToFavoriteSentence] 同一套前置：同章不经 `_beginNavigation`，跳走前那页在
  /// 这里 `leave()` 结算（BUG-2225）。歌词模式把音频定位到书签所在句，找不到句子时
  /// 退到该章首句（与跳章同一条路）。
  Future<void> _jumpToBookmark(Bookmark bookmark) async {
    final EpubBook? book = _session.book;
    if (book == null) return;
    final ReaderBookmarkJump jump = readerBookmarkJumpFor(bookmark);
    if (jump.section < 0 || jump.section >= book.chapters.length) return;
    // 书签跳转同属「收藏」来源；歌词模式下这里不记（音频跳转由控制器漏斗报）。
    await _recordTextJumpDeparture(source: JumpSource.favorite);
    if (!mounted) return;
    if (_lyrics.mode) {
      final int? offset = readerBookmarkEffectiveOffset(
        bookmark,
        _bookmarkChapterCharCount(jump.section),
      );
      final AudioCue? cue = offset == null
          ? null
          : _audioCueAtCharOffset(jump.section, offset);
      if (cue != null) {
        await _audiobook.controller?.skipToCue(
          cue,
          jumpSource: JumpSource.favorite,
        );
      } else {
        await _jumpToChapterAnchor(
          jump.section,
          null,
          source: JumpSource.favorite,
        );
      }
      return;
    }
    final bool precise = jump.charOffset >= 0;
    if (jump.section != _currentChapter) {
      await _navigateToChapterAndWait(
        jump.section,
        manual: true,
        progress: precise ? 0.0 : jump.progress,
        charOffset: precise ? jump.charOffset : null,
      );
      return;
    }
    if (!mounted || _controller == null) return;
    _readLedger.leave();
    await _controller!.evaluateJavascript(
      source: precise
          ? 'window.fushiReader && window.fushiReader'
                '.restoreToCharOffset(${jump.charOffset}, -1);'
          : 'window.fushiReader && window.fushiReader'
                '.restoreProgress(${jump.progress});',
    );
  }
}

/// 移动端选区操作条的一项（2026-10 体验优化）。
class ReaderSelectionActionItem {
  const ReaderSelectionActionItem({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
}

/// 移动端选区操作条（2026-10 体验优化）。
///
/// 不再用 FittedBox 等比缩小，而是按可用宽度三级降级，每颗按钮的命中区都不小于
/// [kMinInteractiveDimension]（48×48）：
/// 1. 放得下「图标 + 文字」就整排带文字；
/// 2. 放不下则只显示图标，文字进 Tooltip；
/// 3. 只图标也放不下时前 [pinnedCount] 颗常驻，其余折进 ⋮ 弹出菜单。
class ReaderSelectionActionBar extends StatelessWidget {
  const ReaderSelectionActionBar({required this.items, this.color, super.key});

  final List<ReaderSelectionActionItem> items;
  final Color? color;

  /// 溢出时常驻的按钮数。
  static const int pinnedCount = 3;

  static const double _labelFontSize = 14;
  static const double _labelHorizontalPadding = 12;
  static const double _iconSize = 18;
  static const double _iconLabelGap = 8;

  double _labeledWidth(BuildContext context) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    double total = 0;
    for (final ReaderSelectionActionItem item in items) {
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: item.label,
          style: const TextStyle(fontSize: _labelFontSize),
        ),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final double w =
          painter.width +
          _iconSize +
          _iconLabelGap +
          _labelHorizontalPadding * 2;
      painter.dispose();
      total += w < kMinInteractiveDimension ? kMinInteractiveDimension : w;
    }
    return total;
  }

  Widget _labeledButton(ReaderSelectionActionItem item) {
    return InkWell(
      onTap: item.onPressed,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: kMinInteractiveDimension,
          minHeight: kMinInteractiveDimension,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _labelHorizontalPadding,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(item.icon, size: _iconSize),
              const SizedBox(width: _iconLabelGap),
              Text(
                item.label,
                maxLines: 1,
                style: const TextStyle(fontSize: _labelFontSize),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 窄条图标键：MD3 原样是 SDK [IconButton]（像素不变）；Apple 走
  /// [FushiIconButtonControl] 的 plain 形态（无底、按下变淡、桌面悬停 tertiaryFill）。
  Widget _iconButton(BuildContext context, ReaderSelectionActionItem item) {
    const BoxConstraints constraints = BoxConstraints(
      minWidth: kMinInteractiveDimension,
      minHeight: kMinInteractiveDimension,
    );
    return FushiSkinSwitch(
      material: (BuildContext context) => IconButton(
        icon: Icon(item.icon, size: 20),
        tooltip: item.label,
        constraints: constraints,
        onPressed: item.onPressed,
      ),
      apple: (BuildContext context) => FushiIconButtonControl(
        icon: Icon(item.icon, size: 20),
        tooltip: item.label,
        constraints: constraints,
        onPressed: item.onPressed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = constraints.maxWidth;
        final List<Widget> children;
        if (_labeledWidth(context) <= maxWidth) {
          children = <Widget>[
            for (final ReaderSelectionActionItem i in items) _labeledButton(i),
          ];
        } else if (items.length * kMinInteractiveDimension <= maxWidth ||
            items.length <= pinnedCount) {
          children = <Widget>[
            for (final ReaderSelectionActionItem i in items)
              _iconButton(context, i),
          ];
        } else {
          final List<ReaderSelectionActionItem> overflow = items.sublist(
            pinnedCount,
          );
          children = <Widget>[
            for (final ReaderSelectionActionItem i in items.take(pinnedCount))
              _iconButton(context, i),
            PopupMenuButton<int>(
              key: const ValueKey<String>('reader_selection_action_more'),
              icon: const Icon(FushiIcons.more),
              tooltip: MaterialLocalizations.of(context).showMenuTooltip,
              onSelected: (int index) => overflow[index].onPressed(),
              itemBuilder: (BuildContext context) => <PopupMenuEntry<int>>[
                for (int index = 0; index < overflow.length; index++)
                  PopupMenuItem<int>(
                    value: index,
                    child: Row(
                      children: <Widget>[
                        Icon(overflow[index].icon, size: 20),
                        const SizedBox(width: 12),
                        Flexible(child: Text(overflow[index].label)),
                      ],
                    ),
                  ),
              ],
            ),
          ];
        }
        return Align(
          alignment: Alignment.center,
          child: Material(
            elevation: 6,
            color:
                color ??
                theme.popupMenuTheme.color ??
                theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(8.0),
            clipBehavior: Clip.antiAlias,
            child: Row(mainAxisSize: MainAxisSize.min, children: children),
          ),
        );
      },
    );
  }
}

/// Apple（iOS 26 编辑菜单）选区操作行：与 [ReaderSelectionActionBar] 同一套三级
/// 降级（带文字 → 只图标 + Tooltip → 前 [ReaderSelectionActionBar.pinnedCount]
/// 颗常驻 + 「⋯」溢出菜单），每颗命中区不小于 [barHeight]（48dp），不再把整排
/// 按钮用 FittedBox 等比缩小。
class ReaderGlassSelectionActionRow extends StatelessWidget {
  const ReaderGlassSelectionActionRow({
    required this.items,
    required this.maxWidth,
    required this.barHeight,
    super.key,
  });

  final List<ReaderSelectionActionItem> items;

  /// 行可用的最大宽度（已扣掉容器内边距）。
  final double maxWidth;
  final double barHeight;

  static const double _labelHorizontalPadding = 12;
  static const double _iconSize = 18;
  static const double _iconLabelGap = 6;
  static const double _fontSize = 14;

  double _labeledWidth(BuildContext context) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    double total = 0;
    for (final ReaderSelectionActionItem item in items) {
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: item.label,
          style: const TextStyle(
            fontSize: _fontSize,
            fontWeight: FontWeight.w500,
          ),
        ),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final double w =
          painter.width +
          _iconSize +
          _iconLabelGap +
          _labelHorizontalPadding * 2;
      painter.dispose();
      total += w < barHeight ? barHeight : w;
    }
    return total;
  }

  Widget _button(
    BuildContext context,
    ReaderSelectionActionItem item, {
    required bool labeled,
  }) {
    // iOS 26 编辑菜单里的一格：无底、按下变淡；字形与文字同为 label 色。
    final Color fg = appleColorsOf(context).label;
    final Widget button = FushiPlainButton(
      onPressed: item.onPressed,
      semanticLabel: item.label,
      borderRadius: BorderRadius.circular(barHeight / 2),
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: barHeight, minHeight: barHeight),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: labeled ? _labelHorizontalPadding : 0,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              FushiIcon(item.icon, size: _iconSize, color: fg),
              if (labeled) ...<Widget>[
                const SizedBox(width: _iconLabelGap),
                Text(
                  item.label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: _fontSize,
                    fontWeight: FontWeight.w500,
                    color: fg,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return labeled ? button : FushiTooltip(message: item.label, child: button);
  }

  @override
  Widget build(BuildContext context) {
    const int pinned = ReaderSelectionActionBar.pinnedCount;
    final List<Widget> children;
    if (_labeledWidth(context) <= maxWidth) {
      children = <Widget>[
        for (final ReaderSelectionActionItem i in items)
          _button(context, i, labeled: true),
      ];
    } else if (items.length * barHeight <= maxWidth || items.length <= pinned) {
      children = <Widget>[
        for (final ReaderSelectionActionItem i in items)
          _button(context, i, labeled: false),
      ];
    } else {
      final List<ReaderSelectionActionItem> overflow = items.sublist(pinned);
      children = <Widget>[
        for (final ReaderSelectionActionItem i in items.take(pinned))
          _button(context, i, labeled: false),
        FushiPopupMenuButton<int>(
          key: const ValueKey<String>('reader_selection_action_more'),
          icon: FushiIcon(
            FushiIcons.more,
            size: 20,
            color: appleColorsOf(context).label,
          ),
          tooltip: MaterialLocalizations.of(context).showMenuTooltip,
          constraints: BoxConstraints(minWidth: barHeight),
          onSelected: (int index) => overflow[index].onPressed(),
          itemBuilder: (BuildContext context) => <PopupMenuEntry<int>>[
            for (int index = 0; index < overflow.length; index++)
              PopupMenuItem<int>(
                value: index,
                child: Row(
                  children: <Widget>[
                    Icon(overflow[index].icon, size: 20),
                    const SizedBox(width: 12),
                    Flexible(child: Text(overflow[index].label)),
                  ],
                ),
              ),
          ],
        ),
      ];
    }
    return Row(mainAxisSize: MainAxisSize.min, children: children);
  }
}

// 阅读器侧板的四类内容（[_openReaderPanel] / [ReaderPanelSwitcher] 的 id）。
const String _kReaderPanelNavigation = 'navigation';
const String _kReaderPanelAudiobook = 'audiobook';
const String _kReaderPanelSettings = 'settings';
const String _kReaderPanelStatistics = 'statistics';

/// 全屏歌词动画的设置，只在动画开着时有。
const String _kReaderPanelVisualizer = 'visualizer';

/// [_showAppearanceSheet] 的 initialSubPage：打开导航面板并直达「收藏」页的书签段
/// （工具栏「书签」按钮，[ReaderControlItem.bookmarks]）。
const String _kReaderNavSubPageBookmarks = 'bookmarks';

/// 导航面板打开时直达的页（[_openReaderPanel] 的 navLanding）。
enum _ReaderNavLanding {
  /// 普通打开：落目录（没有目录时落第一页）。
  contents,

  /// 「收藏」页的书签段（工具栏「书签」键）。
  bookmarks,

  /// 「按字数跳转」所在的搜索页（歌词模式「进度跳转」键）。
  positionJump,
}

/// 阅读器悬浮胶囊（迷你播放条 / 底部悬浮工具栏）在两套设计系统下的取值（O2）。
@immutable
class _ReaderFloatingChromeStyle implements FushiSkinStyle {
  const _ReaderFloatingChromeStyle({
    required this.paperTintAlpha,
    required this.paletteContainer,
  });

  static _ReaderFloatingChromeStyle of(BuildContext context) =>
      fushiStyleBySkin<_ReaderFloatingChromeStyle>(
        context,
        material: () => _ReaderFloatingChromeStyle(
          paperTintAlpha: 0.08,
          paletteContainer: (FushiReaderPalette palette) =>
              palette.chromeContainer,
        ),
        apple: () => _ReaderFloatingChromeStyle(
          paperTintAlpha: 0.05,
          paletteContainer: (FushiReaderPalette _) => null,
        ),
      );

  /// 胶囊底色 = 纸色上叠这一层正文色（M3E 8% / Apple 5%）。
  final double paperTintAlpha;

  /// 「跟随主题」阅读配色下的胶囊底色：M3E 取
  /// [FushiReaderPalette.chromeContainer]（与纸色同色相、层级分明）；Apple 不用
  /// （null = 走纸色叠正文色）。
  final Color? Function(FushiReaderPalette palette) paletteContainer;
}
