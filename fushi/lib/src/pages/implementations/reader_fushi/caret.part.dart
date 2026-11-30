// GENERATED-NOTE: extracted from reader_fushi_page.dart (TODO-589 batch6).
part of '../reader_fushi_page.dart';

/// caret domain (keyboard / gamepad / shortcut key navigation + char-level
/// reading cursor: enter / exit / move / scroll-page / activate / lookup /
/// long-press / jump-dict / reanchor / refresh / chrome+header promotion)
/// extracted via part-of (TODO-589 batch6); shared private scope.
/// Behaviour-preserving: bodies are byte-for-byte verbatim except the three
/// `setState(` calls (in `_enterCaret` x2 and `_exitCaret`) forwarded through
/// the main shell `_rebuild(` helper (extensions cannot call the @protected
/// `State.setState` directly), plus the @protected popup-stack members
/// `topPopupState` / `topVisiblePopupIndex` / `dismissTopPopup` (same
/// invalid_use_of_protected_member restriction) routed through the shell
/// forwarders `_caretTopPopupState` / `_caretTopVisiblePopupIndex` /
/// `_caretDismissTopPopup`. The two class statics moved with this domain
/// (`_isReaderDirectCaretShortcut` / `_isRepeatableCaretMove`) and all of
/// their call sites live entirely inside this extension, so they are declared
/// as extension statics and referenced by bare name (no qualification needed).
///
/// The `@override` host-interface members (`onDictionaryStackChanged` /
/// `onDictionaryPopupRendered` and the `DictionaryCaretHost` getters/setters
/// `caretHostMounted` / `caretTopPopupState` / `caretTopVisiblePopupIndex` /
/// `caretSetState` / `caretExitPrimaryRing`) cannot live on an extension and
/// stay in the shell, reachable via the shared private class scope, as does
/// the audiobook middle-click helper `_seekToClickedSentence`.
extension _ReaderCaret on _ReaderFushiPageState {
  /// 当前按下的修饰键集合（Ctrl/Shift/Alt/Meta）。键盘快捷解析与底栏焦点的
  /// Space 覆写共用，避免两处各自重建一份。
  /// 实现已抽到 [activeModifierKeys]（漫画页也要同一份，各自重建必漂）；
  /// 这里保留同名转发，避免改动本 part 里十余处调用点。
  Set<ModifierKey> _activeModifiers() => activeModifierKeys();

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    // BUG-2508（对齐视频页 BUG-880）：Shift 按下瞬间在最后指针位置直接查词，根治
    // 「光标停在词上不动、按 Shift 却不出词」——两条悬停腿都只在指针移动时派发。
    // 不消费按键：Shift 组合快捷键等行为不变。平台门（只在宿主腿平台）与光标模式门
    // （Shift+方向是键盘扩选，不能被查词抹掉）都在 [_triggerShiftLookupAtLastPointer]
    // 里，这里只认「是 Shift 的按下沿」。macOS 上 WKWebView 持有 first responder 时
    // Flutter 收不到 flagsChanged，下一次鼠标事件由嵌入层同步修饰键、合成同款
    // KeyDownEvent 送到这里，仍能触发。文本框聚焦时放行
    // （focusedEditableText != null）：在弹窗搜索框里打大写字母按的 Shift 不是查词。
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.shiftLeft ||
            event.logicalKey == LogicalKeyboardKey.shiftRight) &&
        focusedEditableText() == null) {
      _triggerShiftLookupAtLastPointer();
    }
    // The popup header toolbar (sibling of the popup content). Down returns to
    // the content caret; B/Escape dismiss the popup (ascend out of it). Left/
    // Right/Enter fall through to the framework so the buttons traverse and
    // activate natively (the global FushiFocusRing rings the focused one).
    if (_popupHeaderScope.hasFocus) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        _returnToPopupContent();
        return KeyEventResult.handled;
      }
      // The header is the TOP of the popup — nothing is above it. Consume Up so
      // focus stays on the header instead of the directional fallback wrapping
      // to another button (or, in any scope edge case, escaping and stranding
      // the hidden caret). Mirrors the bottom bar handling its Up explicitly.
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.gameButtonB ||
          event.logicalKey == LogicalKeyboardKey.escape) {
        unawaited(_caretDismissOrExit()); // popup surface → dismissTopPopup()
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // TODO-700 T8: the bottom chrome bar is excluded from focus traversal
    // (ExcludeFocus in [_buildAudiobookBar]/[_buildSettingsBar]), so
    // `_chromeFocusScope.hasFocus` is permanently false and the old
    // chrome-focus key branch is unreachable. Focus stays on the reading
    // content, so Up/B/Escape and the BUG-204 bare-Space audiobook override are
    // all handled below by the normal content path (see [resolveReaderSpaceOverride]).

    final KeyEventResult? gamepadAResult = _focusNavEnabled
        ? _handleGamepadAKeyEvent(event)
        : null;
    if (gamepadAResult != null) return gamepadAResult;

    // Holding an arrow (or Tab) while the char cursor is active steps the cursor
    // continuously: the OS auto-repeat (KeyRepeatEvent) drives the SAME caret
    // MOVE action as the press edge does below, so the cursor advances per
    // repeat instead of one char per discrete press. Consuming it here also
    // stops the repeat from bubbling to the app-wide wrapper, which would
    // otherwise move FOCUS off the reading content ([_focusNode]) instead of
    // moving the cursor. ONLY movement actions repeat — activate (Enter/A look-
    // up) and dismissOrExit (Esc/B) must fire once per press, never on auto-
    // repeat, or a held Enter/Esc would re-look-up / re-exit every frame.
    if (_focusNavEnabled && _caretActive && event is KeyRepeatEvent) {
      final CaretAction? repeatCaret = ReaderCaretRouter.decideKeyboard(
        event.logicalKey,
        shift: HardwareKeyboard.instance.isShiftPressed,
      );
      if (repeatCaret != null && _isRepeatableCaretMove(repeatCaret)) {
        unawaited(_runCaretAction(repeatCaret));
        return KeyEventResult.handled;
      }
    }

    // TODO-1370：长按方向键连续切句。按住一个绑定到「可重复」阅读器/有声书动作
    // （翻页 或 有声书上一句/下一句）的键时，OS 自动重复的 [KeyRepeatEvent] 继续
    // 触发同一动作，使长按连续前进/切句，而不是一次按下只走一步——与视频播放器
    // （`SingleActivator(includeRepeats: true)`）、上面的字符光标重复、手柄 D-pad
    // 长按（[GamepadFrameProcessor] 自动重复）对齐。只放行移动类动作
    // （[isRepeatableReaderKeyboardShortcut]）；离散动作（查词/书签/关词典/播放暂停）
    // 仍一次一按。仅键盘：原生手柄键（含 Android D-pad 的 KeyRepeat）保持按下沿路由
    // （KeyDown 走 [_handleGamepadButton]）；字符光标激活时它自己的重复已在上面处理。
    // 必须落在 KeyDown-only 闸门之前，否则闸门会先把 KeyRepeat 拦掉。
    if (event is KeyRepeatEvent) {
      if (_focusNavEnabled && _caretActive) return KeyEventResult.ignored;
      if (GamepadButton.fromKeyEvent(event) != null) {
        return KeyEventResult.ignored;
      }
      final Set<ModifierKey> repeatModifiers = _activeModifiers();
      final PhysicalKeyboardKey? repeatImePhysicalKey =
          focusedEditableText() == null ? event.physicalKey : null;
      final ShortcutAction? repeatDirectReaderAction = appModel.shortcutRegistry
          .resolveKeyboard(
            event.logicalKey,
            modifiers: repeatModifiers,
            scope: ShortcutScope.reader,
            physicalKey: repeatImePhysicalKey,
          );
      final ShortcutAction? repeatAction = _resolveReaderKeyboardShortcut(
        event,
        modifiers: repeatModifiers,
        directReaderAction: repeatDirectReaderAction,
        imeFallbackPhysicalKey: repeatImePhysicalKey,
      );
      if (repeatAction != null &&
          isRepeatableReaderKeyboardShortcut(repeatAction)) {
        return _executeShortcutAction(
          repeatAction,
          keyboardTriggerKey: event.logicalKey,
        );
      }
      return KeyEventResult.ignored;
    }

    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final Set<ModifierKey> modifiers = _activeModifiers();

    // BUG-402 / BUG-4204：桌面阅读器复制兼容层。Windows WebView2 合成模式下 fork 只
    // 转发鼠标不转发键盘，Ctrl+C 到不了 WebView2；macOS 上点正文后 first responder
    // 通常仍是 FlutterView（BUG-2948 真机取证；DOM 获焦时例外，那时 ⌘C 不进 Flutter、
    // 原生 copy 自己可用），菜单 Edit > Copy 的 `copy:` 到不了 WKWebView。
    // 两端都在应用层接管：取浏览器原生选区文本写系统剪贴板。仅 Windows 纯 Ctrl+C /
    // macOS 纯 ⌘C 命中（谓词 desktopShouldHandleCopyGesture），其余键/平台一律不进，
    // default 行为不变。放在快捷键解析之前：两张默认表都没有 Ctrl+C / ⌘C 绑定。
    //
    // 这里不只管正文：macOS 上 Flutter 焦点从不跟随点击进入平台视图（BUG-3131），
    // 在词典弹窗 / 歌词覆盖层里拖选后按 ⌘C，按键同样落在本节点。取哪一面的选区由
    // _copyNativeSelectionToClipboard 按可见层叠顺序决定（BUG-4204）。
    if (desktopShouldHandleCopyGesture(
      key: event.logicalKey,
      modifiers: modifiers,
      isWindows: isWindowsPlatform,
      isMacOS: isMacOSPlatform,
    )) {
      // 已确认是本平台的纯复制手势，且有 WebView：接管这条复制路径并吞键。全部可见面
      // 都没有选区时静默跳过（不覆盖剪贴板），但仍吞键——阅读器的复制键没有其它合法
      // 语义。无 WebView 时不吞键，交回默认解析。
      if (_controller != null || _lyricsController != null) {
        unawaited(_copyNativeSelectionToClipboard());
        return KeyEventResult.handled;
      }
    }

    // Android/native controller events can surface as KeyEvents. D-pad arrows
    // share logical keys with keyboard arrows, so controller-like sources must
    // enter the gamepad registry before keyboard arrow reversal runs.
    final GamepadButton? nativeGamepadButton = GamepadButton.fromKeyEvent(
      event,
    );
    if (nativeGamepadButton != null) {
      return _handleGamepadButton(nativeGamepadButton)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }

    // TODO-847: IME 激活时 logicalKey 被改写成 process，传 physicalKey 让 registry
    // 走物理键回退；文本框 composing 时（focusedEditableText != null）传 null 关闭
    // 回退，避免 IME 打字误触快捷键。
    final PhysicalKeyboardKey? imeFallbackPhysicalKey =
        focusedEditableText() == null ? event.physicalKey : null;
    final ShortcutAction? directReaderAction = appModel.shortcutRegistry
        .resolveKeyboard(
          event.logicalKey,
          modifiers: modifiers,
          scope: ShortcutScope.reader,
          physicalKey: imeFallbackPhysicalKey,
        );

    // Char-level reading cursor (book has focus; chrome already returned above).
    // While active, the cursor owns Tab / arrows / A(Enter) / B(Esc) before the
    // registry is consulted. While inactive, A / Enter ENTER the cursor.
    if (_focusNavEnabled && _caretActive) {
      if (_isReaderDirectCaretShortcut(directReaderAction)) {
        return _executeShortcutAction(
          directReaderAction!,
          keyboardTriggerKey: event.logicalKey,
        );
      }
      final CaretAction? caretAction = ReaderCaretRouter.decideKeyboard(
        event.logicalKey,
        shift: HardwareKeyboard.instance.isShiftPressed,
      );
      if (caretAction != null) {
        unawaited(_runCaretAction(caretAction));
        return KeyEventResult.handled;
      }
    } else if (_isReaderDirectCaretShortcut(directReaderAction)) {
      return _executeShortcutAction(
        directReaderAction!,
        keyboardTriggerKey: event.logicalKey,
      );
    }

    // TODO-700 T8: the bottom bar is excluded from focus traversal, so arrow
    // Down no longer routes focus into the chrome (the old BUG-020 keyboard
    // chrome route is gone). Down falls through to normal shortcut resolution
    // below; the bar is reached by touch/mouse, never by directional keys.

    final ShortcutAction? action = _resolveReaderKeyboardShortcut(
      event,
      modifiers: modifiers,
      directReaderAction: directReaderAction,
      imeFallbackPhysicalKey: imeFallbackPhysicalKey,
    );
    if (action == null) return KeyEventResult.ignored;
    return _executeShortcutAction(action, keyboardTriggerKey: event.logicalKey);
  }

  /// 把键盘 [event] 解析成它触发的阅读器/有声书 [ShortcutAction]，套用有声书裸
  /// Space 覆写、RTL/reverse 方向键翻页覆写，以及 reader→audiobook 作用域回退。由
  /// 按下沿（[KeyDownEvent]）与长按（[KeyRepeatEvent]，TODO-1370）两条路径共用，
  /// 保证长按解析出的动作与按下沿完全一致。键未绑定任何 reader/audiobook 动作时返回
  /// null。[directReaderAction] 由调用方预解析（reader scope）后传入，避免重复解析。
  ///
  /// 有声书激活时无修饰 Space 改作播放/暂停（媒体播放器惯例），先于 reader scope 的
  /// 「翻页」解析（否则 Space 被抢成翻页）；BUG-099/TODO-992 裸左右键按阅读方向翻页
  /// 且尊重用户改键。TODO-847：IME 把 logicalKey 改写成 process 时用 physicalKey 回退，
  /// 文本框 composing 时调用方传 null 关闭回退。
  ShortcutAction? _resolveReaderKeyboardShortcut(
    KeyEvent event, {
    required Set<ModifierKey> modifiers,
    required ShortcutAction? directReaderAction,
    required PhysicalKeyboardKey? imeFallbackPhysicalKey,
  }) {
    final ShortcutAction? spaceOverride = resolveReaderSpaceOverride(
      key: event.logicalKey,
      modifiers: modifiers,
      hasActiveAudiobook: _hasActiveAudiobook,
    );
    final ShortcutAction? bareArrowBinding =
        appModel.shortcutRegistry.resolveKeyboard(
          event.logicalKey,
          modifiers: modifiers,
          scope: ShortcutScope.reader,
          physicalKey: imeFallbackPhysicalKey,
        ) ??
        appModel.shortcutRegistry.resolveKeyboard(
          event.logicalKey,
          modifiers: modifiers,
          scope: ShortcutScope.audiobook,
          physicalKey: imeFallbackPhysicalKey,
        );
    final ShortcutAction? arrowOverride = _resolveReaderArrowKey(
      event.logicalKey,
      modifiers: modifiers,
      boundAction: bareArrowBinding,
    );
    return spaceOverride ??
        arrowOverride ??
        directReaderAction ??
        appModel.shortcutRegistry.resolveKeyboard(
          event.logicalKey,
          modifiers: modifiers,
          scope: ShortcutScope.reader,
          physicalKey: imeFallbackPhysicalKey,
        ) ??
        appModel.shortcutRegistry.resolveKeyboard(
          event.logicalKey,
          modifiers: modifiers,
          scope: ShortcutScope.audiobook,
          physicalKey: imeFallbackPhysicalKey,
        ) ??
        // 最后兜底：universal 的「返回上一级」（默认 Esc / Alt+← / 手柄 B）。
        // 必须排在 reader+audiobook **之后**：页面专属键永远优先，故书内手柄 B
        // 仍是 audiobookPrevSentence（上一句），不被返回夺舍（TODO-700 约束2/4）。
        appModel.shortcutRegistry.resolveKeyboard(
          event.logicalKey,
          modifiers: modifiers,
          scope: ShortcutScope.universal,
          physicalKey: imeFallbackPhysicalKey,
        );
  }

  /// 裸 ← / → 的阅读器语义，键盘焦点路径与 spread 文档键桥、查词弹窗回传共用一份：
  ///
  ///  1. [resolveReaderArrowPageTurn] 按阅读方向（竖排下一页在左）与「反转方向键翻页」
  ///     开关把出厂翻页绑定校正成页序动作；用户改绑 / 解绑过就返回 null 让路；
  ///  2. 有声书在场且查词弹窗不可见时，校正后的「下一页 / 上一页」改作「下一句 /
  ///     上一句」（[resolveAudioArrowTakeover]，反馈 uz_2m0E_Eu ①，与漫画同一判据）。
  ///     PageUp / PageDown / ↑ / ↓ 不受影响，照旧翻页。
  ///
  /// [boundAction] = 该键在 reader → audiobook co-active 组里解析出的真实绑定。
  /// 非裸 ← / → 一律返回 null。
  ShortcutAction? _resolveReaderArrowKey(
    LogicalKeyboardKey key, {
    required Set<ModifierKey> modifiers,
    required ShortcutAction? boundAction,
  }) {
    final ShortcutAction? pageTurn = resolveReaderArrowPageTurn(
      key: key,
      modifiers: modifiers,
      rtl: _isRtlReading,
      boundAction: boundAction,
      reverse: ReaderFushiSource.instance.reverseArrowPageTurn,
    );
    return resolveAudioArrowTakeover(
          key: key,
          modifiers: modifiers,
          pageAction: pageTurn,
          pageForward: ShortcutAction.readerPageForward,
          pageBackward: ShortcutAction.readerPageBackward,
          nextLine: ShortcutAction.audiobookNextSentence,
          previousLine: ShortcutAction.audiobookPrevSentence,
          audioActive: _hasActiveAudiobook,
          dictionaryShown: isDictionaryShown,
        ) ??
        pageTurn;
  }

  /// TODO-1078：WebView 内容层捕获的裸 Space（Windows WebView2 抢走 OS 键盘焦点后
  /// _focusNode.onKeyEvent 收不到键，见 [webview.part] 的 `onSpaceKey` 桥）解析成
  /// 阅读器动作。与 [_handleKeyEvent] 的 Space 解析同款语义：有声书激活 →
  /// [ShortcutAction.audiobookPlayPause]（[resolveReaderSpaceOverride]）；否则回落
  /// 到 reader scope 注册表里裸 Space 的真实绑定（默认 [ShortcutAction.readerPageForward]，
  /// 用户改键后跟随其绑定）。返回 null 表示裸 Space 当前无绑定，调用方不执行。
  ShortcutAction? _resolveWebViewSpaceAction() {
    final ShortcutAction? override = resolveReaderSpaceOverride(
      key: LogicalKeyboardKey.space,
      modifiers: const <ModifierKey>{},
      hasActiveAudiobook: _hasActiveAudiobook,
    );
    if (override != null) return override;
    return appModel.shortcutRegistry.resolveKeyboard(
      LogicalKeyboardKey.space,
      modifiers: const <ModifierKey>{},
      scope: ShortcutScope.reader,
    );
  }

  static bool _isReaderDirectCaretShortcut(ShortcutAction? action) {
    switch (action) {
      case ShortcutAction.readerLookupAtCursor:
      case ShortcutAction.readerShiftLookup:
      case ShortcutAction.readerCreateCardFromPopup:
        return true;
      default:
        return false;
    }
  }

  /// Android delivers controller A as key events: while the caret is active
  /// (on the popup after the controller lookup mode's "enter result", or a
  /// keyboard caret) a short A activates at the caret and holding it 500 ms
  /// long-presses (the desktop poller sends the long press as its own intent,
  /// [_handleGamepadLongPress]). With no caret A is not consumed here and
  /// resolves like any other button.
  KeyEventResult? _handleGamepadAKeyEvent(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.gameButtonA) return null;
    // Only a press that went down here is finished here (timer running / long
    // press fired), even when the caret left meanwhile; a new press needs the
    // caret, and a stray repeat / release (its press went elsewhere) is not
    // ours.
    final bool pressInFlight = _gamepadAHoldTimer != null || _gamepadALongFired;
    if (event is KeyDownEvent) {
      if (!_caretActive) return null;
    } else if (!pressInFlight) {
      return null;
    }
    if (event is KeyDownEvent) {
      if (_gamepadAHoldTimer != null) return KeyEventResult.handled;
      _gamepadALongFired = false;
      _gamepadAHoldTimer = Timer(const Duration(milliseconds: 500), () {
        _gamepadAHoldTimer = null;
        _gamepadALongFired = true;
        if (!mounted || !_focusNavEnabled || !_caretActive) return;
        unawaited(_runCaretAction(CaretAction.longPress));
      });
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    if (event is KeyUpEvent) {
      final bool longFired = _gamepadALongFired;
      _clearGamepadAHold();
      if (longFired || !_caretActive) return KeyEventResult.handled;
      unawaited(_runCaretAction(CaretAction.activate));
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  /// BUG-402 / BUG-4204：桌面复制键落地——按**可见层叠顺序**找第一个有原生选区的
  /// WebView，把它的选区写系统剪贴板（[copyFromTopmostSurfaceWithSelection]）。
  ///
  /// 候选自顶向下：可见词典弹窗各层（最上层在前，弹窗自己负责穿透 iframe 取选区与
  /// 复制提示）→ 阅读面。阅读面在歌词覆盖层显示时是歌词 WebView（[_lyricsController]，
  /// 正文被盖住，它残留的原生选区不是用户看得见的那份，不进候选），否则是正文
  /// [_controller]——与光标 / 查词按 `_caretOnLyrics` 在两个 controller 间切换同一事实，
  /// 只是这里看的是「哪一面在屏上」而不是光标在哪。
  /// 全部为空不写（不覆盖剪贴板已有内容）。
  Future<void> _copyNativeSelectionToClipboard() async {
    final InAppWebViewController? readingSurface = _lyricsOverlayShown
        ? _lyricsController
        : _controller;
    await copyFromTopmostSurfaceWithSelection(<Future<bool> Function()>[
      for (final DictionaryPopupWebViewState popup
          in _caretVisiblePopupStatesTopDown)
        popup.copyNativeSelectionForHost,
      if (readingSurface != null)
        () => _copyWebViewNativeSelection(readingSurface),
    ]);
  }

  /// 取 [controller] 文档的浏览器原生选区（[ReaderSelectionScripts.nativeSelectionTextInvocation]）
  /// 写入系统剪贴板，返回是否写了。空选区返回 false。WebView 半销毁时
  /// evaluateJavascript 会抛 PlatformException，按「这一面没有可复制的选区」处理
  /// （复制是尽力而为，WebView 正在拆不是需要上报的错误）。
  Future<bool> _copyWebViewNativeSelection(
    InAppWebViewController controller,
  ) async {
    Object? raw;
    try {
      raw = await controller.evaluateJavascript(
        source: ReaderSelectionScripts.nativeSelectionTextInvocation(),
      );
    } catch (_) {
      return false;
    }
    final String text = ReaderSelectionScripts.nativeSelectionTextFromResult(
      raw,
    );
    if (text.isEmpty) return false;
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  }

  void _clearGamepadAHold() {
    _gamepadAHoldTimer?.cancel();
    _gamepadAHoldTimer = null;
    _gamepadALongFired = false;
  }

  /// Handles a gamepad button delivered via [GamepadButtonIntent] (desktop
  /// polled path). Mirrors the gamepad branch of [_handleKeyEvent] so polled
  /// input behaves identically to Android's native gameButton key events.
  /// Returns true when consumed; false lets the GamepadService apply its
  /// directional-focus / activate / global-back fallback.
  bool _handleGamepadButton(GamepadButton button) {
    // Popup header toolbar (sibling of the popup content). Down → content caret;
    // B → dismiss the popup. Left/Right/A fall through (return false) so the
    // GamepadService traverses the buttons and activates the focused one.
    if (_popupHeaderScope.hasFocus) {
      if (button == GamepadButton.dpadDown) {
        _returnToPopupContent();
        return true;
      }
      // Header is the top of the popup — consume Up so focus stays here (don't
      // let the directional fallback in gamepadMoveFocusInDirection wrap to
      // another button or escape the scope and strand the hidden caret).
      if (button == GamepadButton.dpadUp) {
        return true;
      }
      if (button == GamepadButton.b) {
        unawaited(_caretDismissOrExit());
        return true;
      }
      return false;
    }
    // TODO-700 T8: the bottom chrome bar is excluded from focus traversal, so
    // `_chromeFocusScope.hasFocus` is permanently false here too. The old
    // gamepad chrome-focus branch (dpad Up → content, B → exit) is unreachable
    // and removed; focus stays on the reading content.

    // Char-level reading cursor — same contextual routing as the keyboard path.
    if (_focusNavEnabled && _caretActive) {
      // LB/RB flip a whole page on the cursor surface (popup scrolls, paged
      // reader turns) before the directional caret map — the shoulders are not
      // caret-directional, so they would otherwise fall through to the reader
      // scope and never reach the popup WebView.
      if (button == GamepadButton.rb) {
        unawaited(_caretScrollPage(true));
        return true;
      }
      if (button == GamepadButton.lb) {
        unawaited(_caretScrollPage(false));
        return true;
      }
      final CaretAction? caretAction = ReaderCaretRouter.decideGamepad(button);
      if (caretAction != null) {
        unawaited(_runCaretAction(caretAction));
        return true;
      }
    }
    // 手柄不再有「进光标」入口（2026-11-22 手柄查词统一：手柄查词只走查词模式，
    // 光标只在查词模式按「进入结果」后落在弹窗上时由上面的分支驱动）；键盘进光标不变。
    // 手柄重设计 P2：排在 caret 路由**之后**、reader/audiobook 解析**之前**。
    // caret 保留 dpad 四向（方向键移动字级光标去选词，是查词的操作方式本身，不能
    // 让给词条翻页）；但 X / Y 在 reader+audiobook scope 都有绑定
    // （audiobookNextSentence / readerToggleChrome），不在这里拦一次，P2 的制卡 /
    // 发音两个默认绑定在阅读器里永远不可达——GamepadService 的弹窗兜底排在页面
    // Actions 之后，页面已经消费掉了就永远轮不到。弹窗不可见时
    // DictionaryPopupGamepadRegistry.current 为 null，直接返回 false，对非查词
    // 场景零影响。
    if (tryDictionaryPopupGamepadButton(appModel.shortcutRegistry, button)) {
      return true;
    }
    // TODO-700 T8: the bottom bar is excluded from focus traversal, so D-pad
    // Down no longer routes focus into the chrome. It falls through to normal
    // gamepad shortcut resolution below; the bar is operated by touch/mouse.
    final ShortcutAction? bound =
        appModel.shortcutRegistry.resolveGamepad(
          button,
          scope: ShortcutScope.reader,
        ) ??
        appModel.shortcutRegistry.resolveGamepad(
          button,
          scope: ShortcutScope.audiobook,
        );
    // D-pad 左 / 右跟随阅读方向（竖排 vertical-rl 下一页在左），与键盘方向键、漫画
    // D-pad 同一原语；只接管出厂绑定（反馈 uz_2m0E_Eu）。
    final ShortcutAction? action =
        resolveReaderDpadPageTurn(
          button: button,
          rtl: _isRtlReading,
          boundAction: bound,
        ) ??
        bound ??
        // 兜底「返回上一级」（universal，默认手柄 B）。排在 reader+audiobook 之后
        // ⇒ 书内 B 仍先命中 audiobookPrevSentence（上一句），不退书；只有用户把
        // B 从上一句上解绑、或把返回改绑到别的键时，这条才会真的接管。
        appModel.shortcutRegistry.resolveGamepad(
          button,
          scope: ShortcutScope.universal,
        );
    if (action == null) return false;
    return _executeShortcutAction(action, gamepadTriggerButton: button) ==
        KeyEventResult.handled;
  }

  bool _handleGamepadLongPress(GamepadButton button) {
    if (!_focusNavEnabled || button != GamepadButton.a || !_caretActive) {
      return false;
    }
    unawaited(_runCaretAction(CaretAction.longPress));
    return true;
  }

  bool _isCaretEntryTrigger({
    LogicalKeyboardKey? keyboardTriggerKey,
    GamepadButton? gamepadTriggerButton,
  }) {
    if (keyboardTriggerKey != null) {
      return ReaderCaretRouter.isEnterTriggerKeyboard(
        keyboardTriggerKey,
        focusNavEnabled: _focusNavEnabled,
        enterKeys: _readerEnterCaretKeys(),
      );
    }
    // A gamepad never enters the caret (the controller lookup mode is the
    // gamepad's lookup path).
    if (gamepadTriggerButton != null) return false;
    return _focusNavEnabled;
  }

  /// TODO-700 T7: the live keyboard keys bound to [ShortcutAction.readerEnterCaret]
  /// (default Enter, remappable in shortcut settings). The reader's "enter the
  /// char cursor" trigger reads these instead of the old hard-coded Enter/A, so
  /// "进入选字查词" is a configurable key while staying Enter by default.
  Set<LogicalKeyboardKey> _readerEnterCaretKeys() {
    return appModel.shortcutRegistry
        .bindingsFor(ShortcutAction.readerEnterCaret)
        .keyboardBindings
        .map((b) => b.key)
        .toSet();
  }

  /// 阅读器 Flutter 侧的鼠标绑定入口（挂在 build 的页面根 [Listener] 上）。
  ///
  /// **位置型动作在这里被有意跳过**：「seek 到点击句」要知道点在哪一句上，只有页内
  /// JS 拿得到坐标，故它恒由 `onPointerSeek` 承担（判据 [isSeekToClickedSentenceButton]
  /// 两侧共用，不会各判各的）。
  void _handleReaderPointerDown(PointerDownEvent event) {
    // BUG-2031 审查②：两条腿的互斥必须是**构造性**的，不能只门控一侧。
    //
    // 原先只有 JS 那条腿带 [hostOwnsWebViewPointerInput] 门控，本 Flutter 腿是**无条件
    // 挂载**的，注释却写着「两条路按平台互斥」。那个判据是从查词弹窗那边提上来的——
    // 弹窗在 Android 上是独立 Activity，确实在 Flutter 命中树之外；但本页正文的 WebView
    // 是**树内 platform view**，祖先 [Listener] 照样收得到指针（同一条「opaque 只排除
    // 兄弟、不排除祖先」的事实）。于是非 Windows 上同一次按下可能被 Flutter 腿与 JS 腿
    // 各执行一次，而 JS 腿没有 pointer id、无法参与认领协议。
    //
    // 补上这道门后，任一平台恒只有一条腿活着。代价是非 Windows 上**页面外壳**（正文
    // WebView 之外）的鼠标绑定不生效——那恰是本轮之前的行为（本页当时根本没有 Flutter
    // 侧鼠标腿），故不是回归；正文区照常由 JS 腿覆盖完整阶梯。
    if (!hostOwnsWebViewPointerInput) return;
    final int? button = domMouseButtonFromPointerButtons(event.buttons);
    if (button == null) return;
    final FushiShortcutRegistry registry = appModel.shortcutRegistry;
    if (isSeekToClickedSentenceButton(registry, button)) return;
    final ShortcutAction? action = resolveMouseBindingActionForButton(
      registry: registry,
      button: button,
      ladder: kReaderMouseLadder,
    );
    if (action == null) return;
    // 执行体返回 ignored（例如无弹窗时的 readerDismissDict）说明本页没消费，等价于
    // 键盘的 ignored 冒泡：**不认领**，让 app 根兜底照常解析 universal / global。
    dispatchClaimedMouseAction(
      event,
      () => _executeShortcutAction(action) == KeyEventResult.handled,
      // 按住连发（翻页 / 上一句下一句）：与键盘长按同一份白名单、同一个执行体。
      onHeldRepeat: mouseBindingRepeatsWhileHeld(action)
          ? () =>
                mounted &&
                _executeShortcutAction(action) == KeyEventResult.handled
          : null,
    );
  }

  /// 页内鼠标桥按住连发（[webViewMouseHoldRepeatScript]）的一跳：正文与歌词模式两份
  /// 文档共用。与 [_handleReaderPointerDown] 的 `onHeldRepeat` 同一份白名单
  /// （[mouseBindingRepeatsWhileHeld]）、同一个执行体；返回 false 让页内停掉连发。
  bool _handleReaderWebViewMouseHoldRepeat(int button) {
    if (!mounted || button <= 0) return false;
    // 宿主拥有指针的平台上连发由页面根 [Listener] 那条腿负责，这里再跳一次就是双倍。
    if (hostOwnsWebViewPointerInput) return false;
    final FushiShortcutRegistry registry = appModel.shortcutRegistry;
    // 「seek 到点击句」是位置型的一次性动作，不连发。
    if (isSeekToClickedSentenceButton(registry, button)) return false;
    final ShortcutAction? action = resolveMouseBindingActionForButton(
      registry: registry,
      button: button,
      ladder: kReaderMouseLadder,
    );
    if (action == null || !mouseBindingRepeatsWhileHeld(action)) return false;
    return _executeShortcutAction(action) == KeyEventResult.handled;
  }

  /// 查词弹窗开着时按 ← / → 翻页：先关整条弹窗栈再翻（反馈 uz_2m0E_Eu ③，与漫画
  /// 「左右键关弹窗并翻页」一致）。只认 ← / → 触发的翻页——PageUp / PageDown /
  /// ↑ / ↓ / 空格 / 手柄 / 鼠标的翻页语义不在本次统一范围内，保持原样。
  void _dismissDictionaryForArrowPageTurn(LogicalKeyboardKey? trigger) {
    if (trigger == null || directionalPageTurnSideForKey(trigger) == null) {
      return;
    }
    if (isDictionaryShown) clearDictionaryResult();
  }

  KeyEventResult _executeShortcutAction(
    ShortcutAction action, {
    LogicalKeyboardKey? keyboardTriggerKey,
    GamepadButton? gamepadTriggerButton,
  }) {
    switch (action) {
      case ShortcutAction.readerPageForward:
        _dismissDictionaryForArrowPageTurn(keyboardTriggerKey);
        _paginate(ReaderNavigationDirection.forward);
        return KeyEventResult.handled;
      case ShortcutAction.readerPageBackward:
        _dismissDictionaryForArrowPageTurn(keyboardTriggerKey);
        _paginate(ReaderNavigationDirection.backward);
        return KeyEventResult.handled;
      case ShortcutAction.readerDismissDict:
        // 「只关词典、绝不退出」的专用动作（默认无键盘绑定，典型用法是绑鼠标侧键）。
        // 无弹窗时不消费（ignored 让事件继续冒泡），**绝不退书**——退出是
        // globalBack 的职责。
        if (isDictionaryShown) {
          clearDictionaryResult();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      case ShortcutAction.globalBack:
        // 「返回上一级」在阅读器的阶梯（用户拍板：Esc 一键包办）：
        //   ① 词典弹窗可见 → 只关弹窗，留在书里；
        //   ② 否则退出书籍 —— 必须走 maybePop 触发 PopScope→onWillPop 闸门
        //      （flush 阅读位置 / closeMedia / 关书自动同步，BUG-782 同径），与底栏
        //      退出按钮同一条路。
        // 两级都在**本页**消费，不再依赖「返回 ignored → 冒泡到最外层硬编码 Esc」
        // 那条隐形链路：那条链路让退书行为与设置页显示的键位对不上（设置页写
        // Ctrl+W，实际 Esc 也能退），也让改键改不动真正生效的那个键。
        //   歌词模式下也一样直接退书回书架（BUG-4026：原先 Esc 先掀开歌词层回正文、
        //   再按一次才退，与系统返回 / 歌词层 × 不一致）；退书不关歌词层，这本书仍
        //   记着歌词模式。阶梯单点在 [resolveReaderBackStep]。
        switch (resolveReaderBackStep(dictionaryShown: isDictionaryShown)) {
          case ReaderBackStep.closeDictionary:
            clearDictionaryResult();
          case ReaderBackStep.exitBook:
            // ③ 窗口全屏中 → 先退全屏、留在书里；不在全屏才真的退书。用户裁定「Esc
            //    也可以退出全屏」，次序见 [_exitWindowFullscreenOrPopReader]。非全屏时
            //    它只多读一次窗口状态就落回原来的 maybePop，退书路径本身没变。
            unawaited(_exitWindowFullscreenOrPopReader());
        }
        return KeyEventResult.handled;
      case ShortcutAction.readerToggleChrome:
        if (isDictionaryShown) {
          clearDictionaryResult();
          return KeyEventResult.handled;
        }
        // TODO-700 T8: showing the bar no longer moves focus into it — the bar
        // is excluded from focus traversal; focus stays on the reading content.
        // BUG-1423: route through the mode-aware helper so a floating bottom bar
        // uses the same transient-visibility + auto-hide state machine as a
        // blank-content tap instead of flipping the invisible `_showChrome` gate.
        _toggleChromeFromShortcut();
        return KeyEventResult.handled;
      case ShortcutAction.readerOpenMenu:
        // TODO-728：一键打开阅读器设置菜单（外观/进度/目录快速设置面板），免去先
        // 开底栏再把焦点移到齿轮按钮。_showAppearanceSheet 自带重入守卫。
        if (isDictionaryShown) {
          clearDictionaryResult();
          return KeyEventResult.handled;
        }
        unawaited(_showAppearanceSheet());
        return KeyEventResult.handled;
      case ShortcutAction.readerOpenNavigation:
        // TODO-1309①：Ctrl+F 直接打开阅读器导航界面（直达 location 子页：书内搜索/
        // 字符跳转/目录/书签/收藏）。与 readerOpenMenu 一样先关词典弹窗再开面板，
        // 复用 _showAppearanceSheet 的重入守卫。
        if (isDictionaryShown) {
          clearDictionaryResult();
          return KeyEventResult.handled;
        }
        unawaited(_showAppearanceSheet(initialSubPage: 'location'));
        return KeyEventResult.handled;
      case ShortcutAction.readerOpenGallery:
        // 一键打开插图画廊（默认 G）；先关词典弹窗，与 readerOpenMenu 同一范式。
        if (isDictionaryShown) {
          clearDictionaryResult();
          return KeyEventResult.handled;
        }
        _openGallery();
        return KeyEventResult.handled;
      case ShortcutAction.readerOpenStatistics:
        // 一键打开阅读统计浮层（默认 I）。
        if (isDictionaryShown) {
          clearDictionaryResult();
          return KeyEventResult.handled;
        }
        _openReadingStatistics();
        return KeyEventResult.handled;
      case ShortcutAction.readerOpenAudiobook:
        // 一键打开有声书面板（默认 B）；没挂有声书时弹听书入口（朗读 / 导入）。
        // 「听书」模块关掉时本键**不消费**（ignored 而非 handled）：吃掉按键会让
        // 同一个键上可能存在的通用动作也跟着失效，而模块关掉只该关自己的入口。
        if (!_moduleVisibility.isEnabled(ModuleId.listening)) {
          return KeyEventResult.ignored;
        }
        if (isDictionaryShown) {
          clearDictionaryResult();
          return KeyEventResult.handled;
        }
        if (_audiobookController != null) {
          unawaited(_showAppearanceSheet(initialSubPage: 'audiobook'));
        } else {
          unawaited(_openListenEntry());
        }
        return KeyEventResult.handled;
      case ShortcutAction.readerToggleStudyClock:
        // 一键停 / 续阅读统计计时（默认 P），与状态行 / 播放条内联读数里那颗
        // [ReaderStudyClockButton] 同一入口。纯状态切换、不动任何界面，故不像开面板
        // 的动作那样先关词典弹窗——查着词也能停表。
        _toggleStudyClockManualPause();
        return KeyEventResult.handled;
      case ShortcutAction.readerToggleFurigana:
        // 振假名 toggle 态的整页揭示 / 收回（CSS `body.show-all-rt`）：键盘 / 手柄
        // (R3) 没有「点一个揭示一个」的指针，这颗键一次揭示全页；dimmed 态同一颗键
        // 是「临时恢复全亮」（opacity 拉回 1）；off / hidden 态没有对应 CSS，按下是
        // no-op。
        _controller?.evaluateJavascript(
          source: "document.body.classList.toggle('show-all-rt');",
        );
        return KeyEventResult.handled;
      case ShortcutAction.readerLookupAtCursor:
        if (_focusNavEnabled && _caretActive) {
          unawaited(_runCaretAction(CaretAction.activate));
        } else if (_isCaretEntryTrigger(
          keyboardTriggerKey: keyboardTriggerKey,
          gamepadTriggerButton: gamepadTriggerButton,
        )) {
          unawaited(_enterCaret());
        }
        return KeyEventResult.handled;
      case ShortcutAction.readerShiftLookup:
        if (_focusNavEnabled && _caretActive) {
          unawaited(_runCaretAction(CaretAction.lookup));
        } else if (_focusNavEnabled) {
          unawaited(_enterCaret());
        }
        return KeyEventResult.handled;
      case ShortcutAction.readerCreateCardFromPopup:
        // 「制卡」模块关掉时不消费（同 readerOpenAudiobook 的 ignored 理由）。
        if (!_moduleVisibility.isEnabled(ModuleId.cardCreation)) {
          return KeyEventResult.ignored;
        }
        final Future<void>? mining = _caretTopPopupState
            ?.mineFirstVisibleEntry();
        if (mining != null) {
          unawaited(mining);
        }
        return KeyEventResult.handled;
      // 三个有声书传输键同属 [ShortcutScope.audiobook]，「听书」模块关掉时统一
      // 不消费（ignored），让键继续冒泡给可能绑同一键的通用动作。
      case ShortcutAction.audiobookPlayPause:
        if (!_moduleVisibility.isEnabled(ModuleId.listening)) {
          return KeyEventResult.ignored;
        }
        _audiobookController?.togglePlayPause();
        return KeyEventResult.handled;
      case ShortcutAction.audiobookNextSentence:
        if (!_moduleVisibility.isEnabled(ModuleId.listening)) {
          return KeyEventResult.ignored;
        }
        _audiobookController?.skipToNextCue();
        return KeyEventResult.handled;
      case ShortcutAction.audiobookPrevSentence:
        if (!_moduleVisibility.isEnabled(ModuleId.listening)) {
          return KeyEventResult.ignored;
        }
        _audiobookController?.skipToPrevCue();
        return KeyEventResult.handled;
      // 歌词模式按钮的快捷键（默认不绑，用户自绑）：与歌词页按钮同一执行体，正文态
      // 同样生效。没有有声书 / 「听书」模块关掉时不消费，让键冒泡给别的动作。
      case ShortcutAction.audiobookReplaySentence:
      case ShortcutAction.audiobookSeekBackward:
      case ShortcutAction.audiobookSeekForward:
      case ShortcutAction.audiobookSpeedUp:
      case ShortcutAction.audiobookSpeedDown:
      case ShortcutAction.audiobookToggleLyricsMode:
      case ShortcutAction.audiobookToggleLyricsMask:
        final AudiobookPlayerController? ctrl = _audiobookController;
        if (ctrl == null || !_moduleVisibility.isEnabled(ModuleId.listening)) {
          return KeyEventResult.ignored;
        }
        _runLyricsShortcut(action, ctrl);
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  /// rgba() for the cursor focus ring — the theme primary for the reader's
  /// current brightness (dark paper used to hard-code the highlight yellow, so
  /// the ring ignored the user's accent; now both follow the theme).
  String _caretRingColorCss() {
    final Color accent = appModel
        .buildColorScheme(
          _isReaderThemeDark ? Brightness.dark : Brightness.light,
        )
        .primary;
    return readerColorToCssRgba(accent, alphaOverride: 0.98);
  }

  /// Enter the cursor on the READER content (A/Enter in the book with no cursor,
  /// or returning from a dismissed popup). The reader's own fushiCaret restores
  /// its remembered position, so this re-shows the ring where the user left it.
  Future<void> _enterCaret() async {
    // 歌词覆盖层在场时焦点环进歌词 WebView（[_surfaceController]），否则进正文。
    final InAppWebViewController? surface = _surfaceController;
    if (surface == null || !_readerContentReady || _caretBusy) return;
    if (_lyricsMode && !_lyricsPageReady) return;
    _caretBusy = true;
    try {
      final Object? raw = await surface.evaluateJavascript(
        source: _lyricsMode
            ? ReaderLyricsCaretScripts.enterInvocation()
            : ReaderCaretScripts.enterInvocation(),
      );
      if (!mounted) return;
      // enter() returns {ok:false} on an empty page (no visible character).
      if (ReaderCaretScripts.moveStatus(raw) != 'moved') return;
      if (_lyricsMode) {
        // 激活后暂停播放跟随滚动：setCue 只换高亮，不抢滚动。
        await surface.evaluateJavascript(
          source: 'window.__lyricsCaretActive = true;',
        );
        _rebuild(() => _caretSurface = CaretSurface.lyrics);
      } else {
        _rebuild(() => _caretSurface = CaretSurface.reader);
      }
    } finally {
      _caretBusy = false;
    }
  }

  /// Fully leave cursor mode — hide the ring on whichever surface holds it.
  void _exitCaret() {
    final bool leftLyrics = _caretSurface == CaretSurface.lyrics;
    switch (_caretSurface) {
      case CaretSurface.none:
        return;
      case CaretSurface.reader:
        _controller?.evaluateJavascript(
          source: ReaderCaretScripts.exitInvocation(),
        );
        break;
      case CaretSurface.lyrics:
        _lyricsController?.evaluateJavascript(
          source: ReaderLyricsCaretScripts.exitInvocation(),
        );
        // 退出焦点：恢复播放跟随并立即把当前播放行重新居中。
        _lyricsController?.evaluateJavascript(
          source:
              'window.__lyricsCaretActive = false;'
              'if(window.__lyricsScrollToCue&&window.__lyricsGetCurrentIndex)'
              'window.__lyricsScrollToCue(window.__lyricsGetCurrentIndex());',
        );
        break;
      case CaretSurface.popup:
        _caretTopPopupState?.caretExit();
        break;
      case CaretSurface.video:
        // 阅读器页面不可能持有 video 面（它属于视频页），防御性 no-op。
        break;
    }
    _rebuild(() {
      _caretSurface = CaretSurface.none;
      _caret.popupState = null;
    });
    // 焦点环在歌词上时滑动窗口锚在焦点环的视口；退出 = 回到跟随，按播放句重推一次
    // （播放句已不在窗口里时以它为锚重开窗口）。
    if (leftLyrics) _resyncLyricsOverlayToAudio();
  }

  /// Whether [action] is a cursor MOVEMENT that may fire on keyboard auto-repeat
  /// (holding the key steps the cursor continuously). Activation / dismissal /
  /// lookup must stay one-per-press, so only the directional + step actions
  /// repeat.
  static bool _isRepeatableCaretMove(CaretAction action) {
    switch (action) {
      case CaretAction.stepForward:
      case CaretAction.stepBackward:
      case CaretAction.moveUp:
      case CaretAction.moveDown:
      case CaretAction.moveLeft:
      case CaretAction.moveRight:
        return true;
      case CaretAction.activate:
      case CaretAction.lookup:
      case CaretAction.longPress:
      // 跳转词典是离散跳整段，每次按一下跳一本，绝不随长按连发（否则一口气
      // 冲过所有词典段）。词条级跳转（TODO-1325 #5）同理，一按跳一条，不连发。
      case CaretAction.jumpDictNext:
      case CaretAction.jumpDictPrev:
      case CaretAction.focusEntryNext:
      case CaretAction.focusEntryPrev:
      case CaretAction.dismissOrExit:
        return false;
    }
  }

  Future<void> _runCaretAction(CaretAction action) async {
    // Leaving is always allowed, even mid-operation — it must never be dropped
    // by the in-flight guard, or the user could get stuck unable to back out.
    if (action == CaretAction.dismissOrExit) {
      await _caretDismissOrExit();
      return;
    }
    if (_caretBusy) return;
    _caretBusy = true;
    try {
      switch (action) {
        case CaretAction.stepForward:
          await _caretMove('forward');
          break;
        case CaretAction.stepBackward:
          await _caretMove('backward');
          break;
        case CaretAction.moveUp:
          await _caretMove('up');
          break;
        case CaretAction.moveDown:
          await _caretMove('down');
          break;
        case CaretAction.moveLeft:
          await _caretMove('left');
          break;
        case CaretAction.moveRight:
          await _caretMove('right');
          break;
        case CaretAction.activate:
          await _caretActivate();
          break;
        case CaretAction.lookup:
          await _caretLookup();
          break;
        case CaretAction.longPress:
          await _caretLongPress();
          break;
        case CaretAction.jumpDictNext:
          await _caretJumpDict(true);
          break;
        case CaretAction.jumpDictPrev:
          await _caretJumpDict(false);
          break;
        case CaretAction.focusEntryNext:
          await _caretFocusEntry(true);
          break;
        case CaretAction.focusEntryPrev:
          await _caretFocusEntry(false);
          break;
        case CaretAction.dismissOrExit:
          break; // handled above
      }
    } finally {
      _caretBusy = false;
    }
  }

  /// B/Esc while the cursor is active. On the popup it walks one layer back; the
  /// cursor then follows to the parent popup ([onDictionaryStackChanged]) or back
  /// to the reader ([onAllPopupsDismissed]) — the same hooks that fire on a swipe
  /// dismissal, so every back path is handled in one place. On the reader it
  /// dismisses a touch-opened popup or, with none, leaves cursor mode.
  Future<void> _caretDismissOrExit() async {
    if (_caretSurface == CaretSurface.popup) {
      _caretDismissTopPopup();
      return;
    }
    if (isDictionaryShown) {
      clearDictionaryResult();
    } else {
      _exitCaret();
    }
  }

  /// Move focus from the popup content caret UP to the Flutter header toolbar
  /// (sibling layer). Called when the caret is at the top of the popup content
  /// and Up is pressed. Hides the popup caret ring so the header's standard
  /// FushiFocusRing is the single indicator. No-op (focus stays on content) if
  /// the header has no focusable button.
  void _focusPopupHeader() {
    if (!mounted || _caretSurface != CaretSurface.popup) return;
    // The header toolbar exists only on the bottom popup (index 0, see
    // base_source_page._buildPopupLayer). When the caret is on a deeper
    // sub-lookup popup there is no header for it — don't grab the (occluded)
    // bottom popup's toolbar; Up at the top simply blocks.
    if (_caretTopVisiblePopupIndex != 0) return;
    _popupHeaderScope.requestFocus();
    if (_popupHeaderScope.nextFocus()) {
      _caretTopPopupState
          ?.caretExit(); // header owns focus → hide the popup caret ring
    } else {
      _focusNode.requestFocus(); // nothing focusable in the header — undo
    }
  }

  /// Move focus from the header toolbar back DOWN to the popup content caret
  /// (sibling layer). Re-shows the popup caret ring at its remembered position.
  void _returnToPopupContent() {
    if (!mounted || _caretSurface != CaretSurface.popup) return;
    _focusNode.requestFocus(); // take Flutter focus off the header buttons
    unawaited(
      _caretTopPopupState?.caretEnter(),
    ); // re-show + re-place the popup caret
  }

  /// Drive one cursor move on the active surface. On the reader, a paged
  /// page-edge ('pageForward'/'pageBackward') asks Dart to turn the page (which
  /// re-anchors the cursor). The popup has no fushiReader, so its cursor scrolls
  /// internally and only ever returns 'moved'/'blocked'.
  Future<void> _caretMove(String physicalDir) async {
    if (_caretSurface == CaretSurface.popup) {
      final String status =
          await _caretTopPopupState?.caretMove(physicalDir) ?? 'blocked';
      if (!mounted) return;
      // At the top edge of the popup content, an upward move is blocked. Treat
      // that as crossing into the sibling header layer (like reader content →
      // bottom bar, but upward). Only 'up' promotes; left/right/down that block
      // simply stay put.
      if (status == 'blocked' && physicalDir == 'up') {
        _focusPopupHeader();
      }
      return;
    }
    final InAppWebViewController? caretWeb = _caretOnLyrics
        ? _lyricsController
        : _controller;
    if (caretWeb == null) return;
    final Object? raw = await caretWeb.evaluateJavascript(
      source: _caretOnLyrics
          ? ReaderLyricsCaretScripts.moveInvocation(physicalDir)
          : ReaderCaretScripts.moveInvocation(physicalDir),
    );
    if (!mounted || _controller == null) return;
    // lyrics caret 只返回 moved/blocked，永不 pageForward/Backward，故下面分支天然跳过。
    final String status = ReaderCaretScripts.moveStatus(raw);
    switch (readerCaretMoveOutcome(physicalDir, status)) {
      case ReaderCaretMoveOutcome.paginateForward:
        await _paginate(ReaderNavigationDirection.forward);
        break;
      case ReaderCaretMoveOutcome.paginateBackward:
        await _paginate(ReaderNavigationDirection.backward);
        break;
      case ReaderCaretMoveOutcome.none:
        break;
    }
  }

  /// LB/RB whole-page flip on the active cursor surface. On the popup it scrolls
  /// the content one page and the ring follows; on the paged reader a returned
  /// 'pageForward'/'pageBackward' turns the page (re-anchoring the cursor), the
  /// same edge handling as a line move in [_caretMove]. Shares the [_caretBusy]
  /// guard so a mashed shoulder cannot race an in-flight move.
  Future<void> _caretScrollPage(bool forward) async {
    if (_caretBusy) return;
    _caretBusy = true;
    try {
      if (_caretSurface == CaretSurface.popup) {
        await _caretTopPopupState?.caretScrollPage(forward);
        return;
      }
      final InAppWebViewController? caretWeb = _caretOnLyrics
          ? _lyricsController
          : _controller;
      if (caretWeb == null) return;
      final Object? raw = await caretWeb.evaluateJavascript(
        source: _caretOnLyrics
            ? ReaderLyricsCaretScripts.scrollPageInvocation(forward)
            : ReaderCaretScripts.scrollPageInvocation(forward),
      );
      if (!mounted || _controller == null) return;
      final String status = ReaderCaretScripts.moveStatus(raw);
      if (status == 'pageForward') {
        await _paginate(ReaderNavigationDirection.forward);
      } else if (status == 'pageBackward') {
        await _paginate(ReaderNavigationDirection.backward);
      }
    } finally {
      _caretBusy = false;
    }
  }

  /// Look up the word at the cursor. On the reader it fires onTextSelected → a
  /// popup; on the popup it fires the popup's textSelected → a deeper popup.
  /// Either way the new popup's onRendered hands the cursor to it.
  Future<void> _caretLookup() async {
    if (_caretSurface == CaretSurface.popup) {
      await _caretTopPopupState?.caretLookup();
      return;
    }
    final InAppWebViewController? caretWeb = _caretOnLyrics
        ? _lyricsController
        : _controller;
    if (caretWeb == null) return;
    await caretWeb.evaluateJavascript(
      source: _caretOnLyrics
          ? ReaderLyricsCaretScripts.lookupInvocation()
          : ReaderCaretScripts.lookupInvocation(),
    );
  }

  /// A / Enter "context click" at the cursor: follow a hyperlink, click an
  /// interactive control, or look up plain text — [ReaderCaretScripts.activate]
  /// decides. In the reader body a link at the caret is followed in Dart
  /// ([ReaderCaretScripts.linkHrefInvocation], BUG-5635);
  /// a lookup fires the existing onTextSelected pipeline. Fire-and-forget either
  /// way, like [_caretLookup].
  Future<void> _caretActivate() async {
    if (_caretSurface == CaretSurface.popup) {
      await _caretTopPopupState?.caretActivate();
      return;
    }
    final InAppWebViewController? caretWeb = _caretOnLyrics
        ? _lyricsController
        : _controller;
    if (caretWeb == null) return;
    if (!_caretOnLyrics) {
      // BUG-5635：正文的链接拦截只把 trusted 点击交宿主，activate() 的 link.click()
      // 是合成点击、会被拦下不转发。这次激活本来就是宿主收到的真实按键 / 手柄输入，
      // 所以光标停在链接上时直接在 Dart 里跟随，不经页面。
      final Object? href = await caretWeb.evaluateJavascript(
        source: ReaderCaretScripts.linkHrefInvocation(),
      );
      if (href is String && href.isNotEmpty) {
        await _handleInternalLinkUrl(href, mayOpenExternal: true);
        return;
      }
    }
    await caretWeb.evaluateJavascript(
      source: _caretOnLyrics
          ? ReaderLyricsCaretScripts.activateInvocation()
          : ReaderCaretScripts.activateInvocation(),
    );
  }

  Future<void> _caretLongPress() async {
    if (_caretSurface == CaretSurface.popup) {
      await _caretTopPopupState?.caretLongPress();
      return;
    }
    final InAppWebViewController? caretWeb = _caretOnLyrics
        ? _lyricsController
        : _controller;
    if (caretWeb == null) return;
    await caretWeb.evaluateJavascript(
      source: _caretOnLyrics
          ? ReaderLyricsCaretScripts.longPressInvocation()
          : ReaderCaretScripts.longPressInvocation(),
    );
  }

  /// Jump the cursor to the next/previous dictionary section header in a
  /// multi-dictionary popup (Yomitan-style "go to dictionary"). Popup-only — the
  /// reader and lyrics surfaces have no dictionary sections, so the keys/triggers
  /// no-op there (the JS returns 'blocked'). [forward] true → next dictionary
  /// below the cursor, false → previous above.
  Future<void> _caretJumpDict(bool forward) async {
    if (_caretSurface != CaretSurface.popup) return;
    await _caretTopPopupState?.caretJumpDict(forward);
  }

  /// TODO-1325 #5 part1: move the popup's ENTRY-level focus (the blue-triangle
  /// `.entry-current` indicator) to the next/previous word entry in a
  /// multi-entry result, and scroll it into view. Popup-only — the reader and
  /// lyrics surfaces have no word entries, so this no-ops there. Distinct from
  /// [_caretJumpDict] (dictionary sections within one entry); orthogonal to the
  /// char caret ring (moves only the entry indicator + viewport).
  Future<void> _caretFocusEntry(bool forward) async {
    if (_caretSurface != CaretSurface.popup) return;
    await _caretTopPopupState?.focusEntryMove(forward);
  }

  /// Place the reader cursor at the entering edge of the freshly paginated page.
  /// Reader-only — the popup never paginates.
  Future<void> _caretReanchor(ReaderNavigationDirection direction) async {
    if (!_caretOnReader || _controller == null) return;
    final String edge = direction == ReaderNavigationDirection.forward
        ? 'forward'
        : 'backward';
    // 翻页动画：新位置在 View Transition 的 update 回调里才写进 DOM（旧页快照之后），
    // 光标必须落在新页上——经 whenPageTurnApplied 排到落位之后（无在途翻页时立即执行）。
    final String reanchor = ReaderCaretScripts.reanchorInvocation(edge);
    await _controller!.evaluateJavascript(
      source:
          '(window.fushiReader && typeof window.fushiReader.whenPageTurnApplied '
          '=== "function") ? window.fushiReader.whenPageTurnApplied(function() '
          '{ $reanchor; }) : ($reanchor);',
    );
  }

  /// Re-measure the reader ring after a relayout (chrome toggle, font/size). If
  /// the cursor's node detached, JS re-anchors to the first visible character.
  /// Reader-only.
  Future<void> _caretRefresh() async {
    if (!_caretOnReader && !_caretOnLyrics) return;
    final InAppWebViewController? caretWeb = _caretOnLyrics
        ? _lyricsController
        : _controller;
    if (caretWeb == null) return;
    await caretWeb.evaluateJavascript(
      source: _caretOnLyrics
          ? ReaderLyricsCaretScripts.refreshInvocation()
          : ReaderCaretScripts.refreshInvocation(),
    );
  }
}
