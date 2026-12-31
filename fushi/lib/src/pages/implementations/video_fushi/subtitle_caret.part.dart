part of '../video_fushi_page.dart';

/// 字级选词光标：视频页的键盘查词入口（videoEnterCaret，默认 Enter），也是统一手柄
/// 查词模式（`controller_lookup.part.dart`）驱动的可见光标。
///
/// 此前视频页唯一非鼠标查词入口是「Shift + 最后指针位置」（BUG-880）。本域把阅读器的
/// 字级光标架构落到字幕 overlay 上：
///
/// * 状态机复用 [DictionaryCaretController]（TODO-387 预留的跨页面复用点）：
///   `CaretSurface.video` = 光标在字幕主面（一个 overlay 登记表下标，
///   [_VideoFushiPageState._subtitleCaretEntry]）；`CaretSurface.popup` = 光标在顶层
///   弹窗上，A 深查 / 移到 ＋ 按钮上 A 制卡 / B 逐层退回，与阅读器共用
///   [DictionaryPopupWebViewState] 的整套 caret API。键盘光标查词后自动 transfer 进
///   弹窗；手柄查词模式查词后光标留在字幕上，按「进入结果」才 transfer。
/// * 输入路由复用 [ReaderCaretRouter]：键盘（方向键=移动、Enter=查词或激活、Esc=退出、
///   Tab=跳词典段、,/.=切词条）经页面最外层 press-time 键盘通道接管；手柄只在光标
///   位于**弹窗面**时由 [_VideoFushiPageState._handleVideoGamepadButton] 顶部先于注册
///   表截获（D-pad/A/B/LT/RT）。字幕主面上的手柄输入归手柄查词模式（2026-11-22 手柄
///   查词统一删掉了手柄进光标的入口，videoEnterCaret 只剩键盘通道）。
/// * 主面几何真相源在 [VideoSubtitleOverlay] 的字符登记表（点击查词同源），经
///   [VideoSubtitleHitTester.bindCaretView] 读取；移动是纯函数
///   [moveSubtitleCaretEntry]。确认查词直接走 [_handleSubtitleLookupTap] →
///   `_lookupAt` 既有全链路，零第二条查词路径。
///
/// 暂停契约：进入光标即暂停（activeCues 随播放每帧重算，不暂停光标必失锚），
/// 与查词共用 [_VideoFushiPageState._playbackHolds] 这一份记账——浮层全关时光标
/// 仍激活则继续按着（[PlaybackHoldReason.caret]），退出光标才恢复播放。外部恢复播放（触屏点画面 / 空格 /
/// 自动连播）时光标自动退出（[_onCaretControllerTick] 看到「先暂停后再播放」的
/// 迁移即退），绝不出现「光标环钉在旧字幕上、cue 已换」的僵尸态。
extension _VideoSubtitleCaret on _VideoFushiPageState {
  bool get _videoCaretActive => _videoCaret.active;

  bool get _caretOnSubtitleSurface => _videoCaret.surface == CaretSurface.video;

  /// videoEnterCaret 动作执行体（默认 Enter，仅键盘通道，经注册表可改键）：未激活 =
  /// 进入选词光标；已激活 = 对光标字符查词（与阅读器 readerLookupAtCursor 的双语义
  /// 一致，按第二下 Enter 直接查词）。
  void _handleEnterCaretAction(VideoPlayerController controller) {
    if (_videoCaretActive) {
      unawaited(_runVideoCaretAction(CaretAction.activate));
      return;
    }
    unawaited(_enterSubtitleCaret(controller));
  }

  /// 进入字幕选词光标：暂停（若在播）并开会话 → 等字幕层按「用户在看」显形、重建
  /// 登记表 → 锚定到主字幕层首个可见字符、画光标环。返回是否进入成功；没有可选字符
  /// 时收掉会话（放手暂停）并提示。正在进入时再调返回同一次的结果。[landing] 见
  /// [_runVideoCaretAction]。
  Future<bool> _enterSubtitleCaret(
    VideoPlayerController controller, {
    PopupCaretLanding landing = PopupCaretLanding.text,
  }) {
    if (!_immersiveAllowsLookup) return Future<bool>.value(false);
    _videoCaret.landing = landing;
    final Future<bool>? entering = _subtitleCaretEntering;
    if (entering != null) return entering;
    final Future<bool> started = _openSubtitleCaretSession(controller);
    _subtitleCaretEntering = started;
    return started.whenComplete(() {
      if (identical(_subtitleCaretEntering, started)) {
        _subtitleCaretEntering = null;
      }
    });
  }

  /// 会话先于锚点：播放中的主字幕可能被遮着（模糊 / 隐藏），此刻的登记表里只有副字幕
  /// 可选，先取锚点就会把光标钉在副字幕上，随后主字幕显形也不换过去。会话一开遮蔽
  /// 就让位（layout 把 [_videoCaretActive] 传给字幕层），下一帧的登记表才是用户看到的
  /// 那份，会话期间也不再变。
  Future<bool> _openSubtitleCaretSession(
    VideoPlayerController controller,
  ) async {
    // 与查词同一份记账：仅在播时欠一次续播，fire-and-forget 暂停。不看「查词时
    // 暂停」：字幕随播放换掉，光标就失锚（见本扩展的暂停契约）。
    _playbackHolds.acquire(PlaybackHoldReason.caret, pause: true);
    // 迁移追踪的初值来自**进入时的播放态**（见 [SubtitleCaretPauseTracker]）：
    // 本来就暂停时进光标不会调 pause、播放态不翻转、播放器也不再通知，恒 false 的
    // 初值会让「外部恢复播放自动退光标」永久失效。
    final SubtitleCaretPauseTracker session = SubtitleCaretPauseTracker(
      playingAtEntry: controller.isPlaying,
    );
    _caretPauseTracker = session;
    _caretCueSignature = _caretCurrentCueSignature(controller);
    controller.addListener(_onCaretControllerTick);
    setState(() {
      _videoCaret.surface = CaretSurface.video;
      _subtitleCaretEntry = null;
    });
    // 窗口不可见时引擎不出帧，等不到新登记表，用最后一帧的那份。
    if (WidgetsBinding.instance.framesEnabled) {
      await WidgetsBinding.instance.endOfFrame;
    }
    // 等帧期间会话已被收掉（退出 / 外部恢复播放）。
    if (!mounted || !identical(_caretPauseTracker, session)) return false;
    if (!_anchorSubtitleCaret()) {
      _finishSubtitleCaretSession(resume: true);
      _showOsd(t.no_sentence_selected, severity: ToastSeverity.error);
      return false;
    }
    _pokeControlsVisible();
    return true;
  }

  /// 把光标放到当前登记表的锚点字符（主字幕优先）；没有可选字符时光标无锚。返回是否
  /// 有锚。进入、换句重锚、字幕空档后重锚共用这一处。
  bool _anchorSubtitleCaret() {
    final int anchor = _subtitleHitTester.caretAnchorEntry();
    final int? entry = anchor >= 0 ? anchor : null;
    if (entry != _subtitleCaretEntry) {
      setState(() => _subtitleCaretEntry = entry);
    }
    return entry != null;
  }

  /// 退出选词光标（B/Esc、或外部恢复播放的自动退出）。[resume] 为 true 且暂停确因
  /// 本会话（查词/进光标）持有、且没有浮层再接管时恢复播放。
  void _exitSubtitleCaret({required bool resume}) {
    if (!_videoCaretActive) return;
    _finishSubtitleCaretSession(resume: resume);
  }

  /// 光标会话收尾的**唯一出口**：摘播放器监听器、清光标环、复位 surface，并按
  /// [resume] 决定是否恢复播放。与 [_exitSubtitleCaret] 的唯一区别是不检查
  /// `active` —— 供「surface 已被 [DictionaryCaretController] 悄悄清成 none」的
  /// 路径补做收尾（见 [_runPopupSurfaceCaretAction]）。收尾三件事必须绑在一起，
  /// 少做任何一件就是僵尸态：留环 / 监听器重复注册 / 视频永远卡在暂停。
  void _finishSubtitleCaretSession({required bool resume}) {
    _controller?.removeListener(_onCaretControllerTick);
    _caretPauseTracker = null;
    _subtitleCaretEntering = null;
    setState(() {
      _videoCaret.surface = CaretSurface.none;
      _videoCaret.popupState = null;
      _subtitleCaretEntry = null;
    });
    // 页内浮层 / 副屏查词还开着时暂停归它们（它们放手时恢复）。
    _playbackHolds.release(PlaybackHoldReason.caret, resume: resume);
  }

  /// 光标会话期间监听播放器：
  /// 1. 外部恢复播放（触屏 / 空格 / 连播）→ 自动退出光标（不再抢暂停）；
  /// 2. 暂停态下 cue 集合变化（X/Y 跳句、Ctrl+←/→、拖进度条）→ 光标重锚到新字幕。
  void _onCaretControllerTick() {
    if (!mounted || !_videoCaretActive) return;
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final SubtitleCaretPauseTracker? tracker = _caretPauseTracker;
    if (tracker != null && tracker.onTick(playing: controller.isPlaying)) {
      // 暂停已生效过、现在又在播放 = 外部恢复：退出光标。播放恢复不是我们要撤销的
      // 操作（用户意图优先），只收光标、不再动播放态。
      _playbackHolds.surrender();
      _exitSubtitleCaret(resume: false);
      return;
    }
    if (!_caretOnSubtitleSurface) return;
    final String signature = _caretCurrentCueSignature(controller);
    if (signature == _caretCueSignature) return;
    _caretCueSignature = signature;
    // cue 已换（暂停下 seek/跳句）：等 overlay 按新活动集重建登记表后重锚。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_caretOnSubtitleSurface) return;
      _anchorSubtitleCaret();
    });
  }

  /// 当前活动 cue 集合的身份签名（主 + 副，startMs 足够区分）。
  String _caretCurrentCueSignature(VideoPlayerController controller) {
    final StringBuffer sb = StringBuffer();
    for (final AudioCue c in controller.activeCues) {
      sb
        ..write(c.startMs)
        ..write(',');
    }
    sb.write('|');
    for (final AudioCue c in controller.secondaryActiveCues) {
      sb
        ..write(c.startMs)
        ..write(',');
    }
    return sb.toString();
  }

  // ── 输入接管 ────────────────────────────────────────────────────────

  /// 手柄按键的光标态接管（在 [_handleVideoGamepadButton] 顶部、注册表解析之前调）。
  /// 只接管**弹窗面**上的光标（键盘光标查词后自动 transfer、或手柄查词模式「进入结果」
  /// 之后），其余返回 false 走正常解析：字幕主面上的手柄输入归手柄查词模式
  /// （它在页面派发之前消费自己的键），手柄已没有进光标的入口。
  ///
  /// 弹窗面路由：[ReaderCaretRouter.decideGamepad] 的光标键（dpad/A/B/LT/RT）走弹窗
  /// 光标动作（B 逐层关弹窗，全关后光标回落字幕主面）；其余键先给弹窗的
  /// dictionaryPopup 手柄绑定（X 制卡 / Y 发音，与手柄查词模式同键），再一律吞掉——
  /// 弹窗内选词是模态操作，快进 / 音量 / 全屏在这时触发只会把正在看的结果换掉。
  bool _handleCaretGamepadButton(GamepadButton button) {
    if (!_videoCaret.onPopup) return false;
    final CaretAction? caretAction = ReaderCaretRouter.decideGamepad(button);
    if (caretAction != null) {
      unawaited(_runVideoCaretAction(caretAction));
      return true;
    }
    // 弹窗面上的选词是模态：输入归查词弹窗界面独占（不与视频页的层比先后），经同一
    // 个分派计划入口按 [ShortcutSurface.dictionaryPopup] 解析，命中就在可见弹窗上执行。
    resolveSurfaceGamepadButton(
      appModel.shortcutRegistry,
      ShortcutSurface.dictionaryPopup,
      button,
    );
    return true;
  }

  /// 键盘光标键执行（页面最外层 Focus.onKeyEvent 调用）。返回是否已消费。
  bool _runCaretKeyboardKey(LogicalKeyboardKey key, {required bool shift}) {
    if (!_videoCaretActive) return false;
    final CaretAction? action = ReaderCaretRouter.decideKeyboard(
      key,
      shift: shift,
    );
    if (action == null) return false;
    unawaited(_runVideoCaretAction(action));
    return true;
  }

  /// 页面最外层 Focus.onKeyEvent 的光标分支：光标激活期把**所有**光标键（方向 /
  /// Enter / Esc / Tab / `[` `]` / `,` `.`）在注册表解析之前截获。
  ///
  /// 方案 D 之前这里只接「未进 activator 表」的那部分，已绑键由内层
  /// media_kit 表上的 caret 守卫接管；现在键盘只剩这一条通道，两半合并到这里。
  ///
  /// 「该不该抢在注册表解析之前」的判据是纯函数
  /// [videoCaretKeyboardTakesPrecedence]（含 Ctrl/Alt/Meta 组合键的豁免——Ctrl+←
  /// 上一句在光标激活时照常执行，跳句后 [_onCaretControllerTick] 会自动重锚）；
  /// 本方法只负责取页面态并执行。
  bool _handleCaretUnboundKey(KeyEvent event) {
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (!videoCaretKeyboardTakesPrecedence(
      event: event,
      modifiers: currentKeyboardModifiers(keyboard),
      caretActive: _videoCaretActive,
      hasEditableFocus: focusedEditableText() != null,
    )) {
      return false;
    }
    return _runCaretKeyboardKey(
      event.logicalKey,
      shift: keyboard.isShiftPressed,
    );
  }

  /// 手柄长按 A（[GamepadLongPressIntent]）：弹窗面上等价阅读器的「长按标记词典」。
  /// 主面 / 未激活返回 false 交回 [GamepadService] 全局兜底。
  bool _handleCaretGamepadLongPress(GamepadButton button) {
    if (!_videoCaret.onPopup || button != GamepadButton.a) return false;
    unawaited(_runVideoCaretAction(CaretAction.longPress));
    return true;
  }

  /// BUG-1269 输入桥（指针悬在原生弹窗上时键盘事件只到弹窗 DOM）的光标态分流：
  /// videoEnterCaret token = 对光标字符查词 / 激活；其余 video 动作在光标态一律
  /// 不再「关浮层」（那会把用户正在手柄导航的弹窗关掉），直接吞掉。
  bool _handleCaretPopupInputToken(ShortcutAction action) {
    if (!_videoCaretActive) return false;
    if (action == ShortcutAction.videoEnterCaret) {
      unawaited(_runVideoCaretAction(CaretAction.activate));
    } else if (action == ShortcutAction.globalBack) {
      unawaited(_runVideoCaretAction(CaretAction.dismissOrExit));
    }
    return true;
  }

  // ── 光标动作执行 ────────────────────────────────────────────────────

  /// 对当前表面执行一次光标动作。弹窗面的 JS 往返用 [DictionaryCaretController.busy]
  /// 串行化（D-pad 自动重复 ~9×/s，重叠调用会让光标乱跳——阅读器同款防抖）；主面
  /// 操作是同步几何运算，不占 busy。
  ///
  /// [landing]：这一步弹出查词卡时光标先停在卡里哪儿，由驱动光标的一方定——键盘 /
  /// 手柄停在正文首字（默认），手机触控板停在制卡按钮。每一步都记下，换了输入设备
  /// 就跟着换；嵌套查词与卡内原地跳转同样按它落点。
  Future<void> _runVideoCaretAction(
    CaretAction action, {
    PopupCaretLanding landing = PopupCaretLanding.text,
  }) async {
    _videoCaret.landing = landing;
    switch (_videoCaret.surface) {
      case CaretSurface.none:
      case CaretSurface.reader:
      case CaretSurface.lyrics:
        return;
      case CaretSurface.video:
        _runSubtitleSurfaceCaretAction(action);
        return;
      case CaretSurface.popup:
        await _runPopupSurfaceCaretAction(action);
        return;
    }
  }

  void _runSubtitleSurfaceCaretAction(CaretAction action) {
    final int? current = _subtitleCaretEntry;
    switch (action) {
      case CaretAction.moveUp:
      case CaretAction.moveDown:
      case CaretAction.moveLeft:
      case CaretAction.moveRight:
        if (current == null) {
          // 字幕 gap 期光标无锚（环隐藏）：方向键尝试重锚到当前字幕。
          _anchorSubtitleCaret();
          return;
        }
        final List<Rect> rects = _subtitleHitTester.caretEntryRects();
        final SubtitleCaretMove move = switch (action) {
          CaretAction.moveUp => SubtitleCaretMove.up,
          CaretAction.moveDown => SubtitleCaretMove.down,
          CaretAction.moveLeft => SubtitleCaretMove.left,
          _ => SubtitleCaretMove.right,
        };
        final int next = moveSubtitleCaretEntry(rects, current, move);
        if (next != current) setState(() => _subtitleCaretEntry = next);
        return;
      case CaretAction.stepForward:
      case CaretAction.stepBackward:
        if (current == null) return;
        final List<Rect> rects = _subtitleHitTester.caretEntryRects();
        final int step = action == CaretAction.stepForward ? 1 : -1;
        int i = current + step;
        while (i >= 0 && i < rects.length && rects[i] == Rect.zero) {
          i += step;
        }
        if (i >= 0 && i < rects.length && i != current) {
          setState(() => _subtitleCaretEntry = i);
        }
        return;
      case CaretAction.activate:
      case CaretAction.lookup:
        if (current == null) return;
        final SubtitleCharHit? hit = _subtitleHitTester.caretHitAt(current);
        if (hit == null) return;
        // 与点击查词完全同链路（含沉浸门控）：弹窗渲染完成后
        // [onNestedPopupRendered] 会把键盘光标 transfer 进弹窗（手柄查词模式持有
        // 光标时不 transfer，它也不走这里，见 controller_lookup.part.dart）。
        unawaited(
          _handleSubtitleLookupTap(
            hit.sentence,
            hit.graphemeIndex,
            hit.charRect,
            hit.cue,
          ),
        );
        return;
      case CaretAction.longPress:
      case CaretAction.jumpDictNext:
      case CaretAction.jumpDictPrev:
      case CaretAction.focusEntryNext:
      case CaretAction.focusEntryPrev:
        return; // 主面无词典段/词条语义：吞掉不下坠（LT/RT 不触发重播/全屏）。
      case CaretAction.dismissOrExit:
        _exitSubtitleCaret(resume: true);
        return;
    }
  }

  Future<void> _runPopupSurfaceCaretAction(CaretAction action) async {
    // B/Esc 永远放行（关层不该被 busy 卡住——阅读器同款：离开总是允许）。
    if (action == CaretAction.dismissOrExit) {
      _popNestedPopupAt(_topVisiblePopupIndex);
      return;
    }
    if (_videoCaret.busy) return;
    final DictionaryPopupWebViewState? popup = caretTopPopupState;
    if (popup == null || !identical(popup, _videoCaret.popupState)) {
      // 鼠标在光标会话外改了弹窗栈：按硬件导航恢复语义重校（transfer/回落）。
      _videoCaret.resumePopupCaretForHardwareNav();
      // 弹窗已整个消失时上面把 surface 直接清成 none（不经 caretSetState，那是
      // 控制器层的共享语义）。对视频页而言这就是「光标会话结束」，必须补做收尾：
      // 否则 [_exitSubtitleCaret] 首行的 `!_videoCaretActive` 早返回会让字幕上留
      // 一圈光标环、[_onCaretControllerTick] 监听器不摘（下次进光标重复注册）、
      // 光标这一份持有不放手（视频永远卡在暂停）。
      if (!_videoCaretActive) _finishSubtitleCaretSession(resume: true);
      return;
    }
    _videoCaret.busy = true;
    try {
      switch (action) {
        case CaretAction.moveUp:
          await popup.caretMove('up');
        case CaretAction.moveDown:
          await popup.caretMove('down');
        case CaretAction.moveLeft:
          await popup.caretMove('left');
        case CaretAction.moveRight:
          await popup.caretMove('right');
        case CaretAction.stepForward:
          await popup.caretMove('forward');
        case CaretAction.stepBackward:
          await popup.caretMove('backward');
        case CaretAction.activate:
          await popup.caretActivate();
        case CaretAction.lookup:
          await popup.caretLookup();
        case CaretAction.longPress:
          await popup.caretLongPress();
        case CaretAction.jumpDictNext:
          await popup.caretJumpDict(true);
        case CaretAction.jumpDictPrev:
          await popup.caretJumpDict(false);
        case CaretAction.focusEntryNext:
          await popup.focusEntryMove(true);
        case CaretAction.focusEntryPrev:
          await popup.focusEntryMove(false);
        case CaretAction.dismissOrExit:
          break; // 已在上方处理
      }
    } finally {
      _videoCaret.busy = false;
    }
  }
}
