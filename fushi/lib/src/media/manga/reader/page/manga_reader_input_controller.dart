import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart'
    show PointerDownEvent, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:fushi/src/focus/webview_key_bridge.dart'
    show hostOwnsWebViewPointerInput;
import 'package:fushi/src/lookup/hover_lookup_modifier.dart'
    show HoverLookupModifier;
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/reader/manga_held_turn_gate.dart';
import 'package:fushi/src/media/manga/reader/manga_volume_key_paging_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show focusedEditableText, resolveSurfaceGamepadButton;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show
        GamepadButton,
        InputBinding,
        ModifierKey,
        MouseBinding,
        activeModifierKeys,
        domMouseButtonFromPointerButtons;
import 'package:fushi/src/shortcuts/manga_arrow_override.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show dispatchClaimedMouseAction, resolveMouseBindingActionForButton;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show resolveSurfaceShortcutAction, runDictionaryPopupShortcut;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:material_ui/material_ui.dart'
    show FocusNode, KeyEventResult, Offset;

/// 一次输入从哪条通道来。跨源去抖只压「同一次按下被两条通道各报一次」（Flutter
/// 持焦路径与 WebView 键桥），同一通道的连按不压。
enum MangaReaderInputSource {
  flutter,
  nativeWebView,
  volumeKey,
  gamepad,
  mouse,
  floatingBall,

  /// 桌面控制通道（`fushi_cli reader next/prev`）。
  remote,
}

/// 长按自动重复的处理结论（[MangaReaderInputController] 的长按判据）。
enum _MangaHeldInputVerdict { accept, throttled, notRepeatable }

/// 漫画页交给 [MangaReaderInputController] 的最小视图：解析输入要读的上下文
/// （注册表、阅读模式、跨页方向、词典弹窗、有声在场、翻页是否在飞），以及
/// 解析出的动作落到页面上的各个执行体。
abstract interface class MangaReaderInputHost {
  /// 页面还挂着。
  bool get inputHostAlive;

  FushiShortcutRegistry get inputHostRegistry;

  /// 「反转方向键翻页」偏好（[resolveMangaArrowPageTurn] 的 `reverse`）。
  bool get inputHostReverseArrowPageTurn;

  /// 当前跨页方向是否从右往左（日漫默认）。
  bool get inputHostRtl;

  MangaReadingMode get inputHostMode;

  bool get inputHostDictionaryShown;

  /// 关掉整条查词弹窗栈（[BaseSourcePageState.clearDictionaryResult]，翻页 / 退出逐格读用）。
  void inputHostClearDictionary();

  /// 逐层关闭最上层查词弹窗（[BaseSourcePageState.dismissTopPopup]，Esc / 关词典快捷键用）。
  void inputHostDismissTopDictionary();

  /// 朗读 / 漫画有声在场（裸空格 / 左右键改作播放控制的判据）。
  bool get inputHostReadAloudActive;

  /// 有翻页 / 换窗 / 换章在飞：长按连发此时不放行。
  bool get inputHostTurnInFlight;

  /// 一步翻页动画的时长（长按连发等它落定）。
  Duration get inputHostTurnAnimation;

  /// 卡片来源回看会话：统计 / 计时快捷键不响应。
  bool get inputHostSourceReviewActive;

  /// 在正文 WebView 上执行一段脚本；WebView 还没建好时返回 null。
  Future<Object?>? inputHostEvaluateJavascript(String source);

  /// 逐格读状态变了，要重建（气泡聚焦条）。
  void inputHostChanged();

  /// 记一次阅读活动（平移不翻页，但算在读）。
  void inputHostTouchStudy();

  void inputHostToggleFullscreen();

  void inputHostToggleChrome();

  void inputHostOpenStatistics();

  void inputHostToggleStudyClock();

  void inputHostToggleBookmark();

  /// 朗读 / 漫画有声的播放暂停、上一句、下一句。
  void inputHostReadAloudShortcut(MangaReaderInputAction action);

  /// 退出漫画（走 maybePop，页面自己的 PopScope 闸门照跑）。
  void inputHostExit();

  /// 翻一页：长条模式跳页锚点，分页模式走翻页队列。
  void inputHostTurn({required bool forward});

  /// 当前配置的悬停查词修饰键（Shift / Ctrl / Alt）。
  HoverLookupModifier get inputHostHoverLookupModifier;

  /// Issue #6274：静止光标上按下查词修饰键时，宿主侧触发就地查词（macOS / barrier 走
  /// 宿主缓存坐标，其余平台调页内 `window.__mangaTriggerHoverLookup()`）。
  void inputHostTriggerHoverLookup();
}

/// 漫画阅读器的输入解析与分派：键盘、手柄、鼠标（Flutter 指针腿与 WebView 鼠标桥）、
/// WebView 键桥、音量键、查词弹窗 barrier 滚轮，全部在这里经同一条
/// 「注册表解析 → 跨页方向校正 → 上下文门控（[mangaInputActionForShortcut]）」
/// 落成 [MangaReaderInputAction]，再由 [execute] 统一执行。长按节流、跨源去抖、
/// 气泡放大浮层与逐格读（气泡聚焦）的 Dart 侧状态都归它。与设计系统无关（纯逻辑）。
final class MangaReaderInputController {
  MangaReaderInputController({required MangaReaderInputHost host})
    : _host = host {
    _volumeKeys = MangaVolumeKeyPagingController(
      onPrevious: () => execute(
        MangaReaderInputAction.previous,
        source: MangaReaderInputSource.volumeKey,
      ),
      onNext: () => execute(
        MangaReaderInputAction.next,
        source: MangaReaderInputSource.volumeKey,
      ),
    );
  }

  final MangaReaderInputHost _host;

  /// 长按 ← / → 连发翻页的节流（反馈 uz_2m0E_Eu ②）：等上一页翻页动画落定才放行
  /// 下一次自动重复。
  final MangaHeldTurnGate _heldTurnGate = MangaHeldTurnGate();

  /// 是否已接管音量键。
  ///
  /// [VolumeKeyChannel] 是**进程级单例**，EPUB 阅读器也会往同一个 handler 槽里写
  /// （`audiobook.part.dart` 的 `_setupVolumeKeyHandlers` 无条件覆盖）。漫画页接管后
  /// 必须在 dispose 里交还——清 handler 并关掉原生拦截，否则退出漫画后音量键继续被
  /// `MainActivity.dispatchKeyEvent` 吞掉，用户调不动系统音量（BUG-196 的老坑）。
  late final MangaVolumeKeyPagingController _volumeKeys;

  MangaReaderInputAction? _lastAction;
  MangaReaderInputSource? _lastSource;
  DateTime? _lastAt;
  Timer? _dictionaryTurnDismissTimer;

  /// 页内气泡放大浮层是否开着（JS `onMangaBubbleZoom` 回报；换文档时清零）。
  bool _bubbleZoomOpen = false;

  /// 逐格读（气泡聚焦）是否开着、当前气泡序号与本屏总数（JS `onMangaBubbleFocus`
  /// 回报；换文档时按 [bubbleFocusResume] 决定是否接着聚焦）。
  bool _bubbleFocusActive = false;
  int _bubbleFocusIndex = -1;
  int _bubbleFocusTotal = 0;

  /// 逐格读走到跨页尽头、交给翻页时脚本记下的落点（'first' / 'last'）。翻页若是
  /// 换窗重建文档，新文档靠它接着聚焦；同窗翻页由脚本自己接，回报后清掉。
  String? _bubbleFocusResume;

  bool get bubbleFocusActive => _bubbleFocusActive;
  int get bubbleFocusIndex => _bubbleFocusIndex;
  int get bubbleFocusTotal => _bubbleFocusTotal;

  /// 交给新窗口文档的逐格读落点；没有时为空串。
  String get bubbleFocusResume => _bubbleFocusResume ?? '';

  /// 交还音量键所有权（必须早于页面其它拆栈）并停掉弹窗延迟关闭。
  void dispose() {
    _volumeKeys.dispose();
    _dictionaryTurnDismissTimer?.cancel();
  }

  // ── 音量键 ───────────────────────────────────────────────────────────

  void applyVolumeKeyPaging(bool enabled, {bool invertDirection = false}) {
    // 只有 Android 侧 dispatchKeyEvent 会转发音量键；其它平台连通道都没有。
    _volumeKeys.apply(
      enabled: enabled,
      platformSupported: Platform.isAndroid,
      invertDirection: invertDirection,
    );
  }

  // ── 长按节流 ─────────────────────────────────────────────────────────

  /// 一步翻页开始执行：记下这一步的动画落定时刻，长按连发据此节流。
  void noteTurnStarted() {
    _heldTurnGate.noteTurnStarted(
      now: DateTime.now(),
      animation: _host.inputHostTurnAnimation,
    );
  }

  /// 换章：上一章的动画落定时刻作废。
  void resetHeldTurn() => _heldTurnGate.reset();

  /// 平移动作 → 传给 `window.__mangaPanBy` 的**视口比例**步长；非平移动作返回 null。
  ///
  /// 符号按「视野怎么动」给（与滚动条直觉一致，JS 侧再翻成内容位移）：
  /// dx>0 视野右移，dy>0 视野下移。
  static Offset? _panStepFor(MangaReaderInputAction action) {
    const double s = kMangaPanStepFraction;
    return switch (action) {
      MangaReaderInputAction.panLeft => const Offset(-s, 0),
      MangaReaderInputAction.panRight => const Offset(s, 0),
      MangaReaderInputAction.panUp => const Offset(0, -s),
      MangaReaderInputAction.panDown => const Offset(0, s),
      _ => null,
    };
  }

  /// 长按（OS 自动重复）的这一次 [action] 怎么处理（反馈 uz_2m0E_Eu ②，与小说
  /// `isRepeatableReaderKeyboardShortcut` 同一份白名单语义）：
  ///  * 平移、有声上一句 / 下一句 → 照常连发；
  ///  * 翻页（上一页 / 下一页）→ 连发，但只在没有翻页在飞、上一页翻页动画已落定时
  ///    放行（[MangaHeldTurnGate]），否则丢掉这一次——不进翻页队列攒步数；
  ///  * 其余（关词典 / 返回 / 书签 / 全屏 …）→ 一次一按，不连发。
  _MangaHeldInputVerdict _heldInputVerdict(MangaReaderInputAction action) {
    if (_panStepFor(action) != null) return _MangaHeldInputVerdict.accept;
    switch (action) {
      case MangaReaderInputAction.readAloudNext:
      case MangaReaderInputAction.readAloudPrevious:
        return _MangaHeldInputVerdict.accept;
      case MangaReaderInputAction.next:
      case MangaReaderInputAction.previous:
        return _heldTurnGate.acceptsHeldTurn(
              now: DateTime.now(),
              turnInFlight: _host.inputHostTurnInFlight,
            )
            ? _MangaHeldInputVerdict.accept
            : _MangaHeldInputVerdict.throttled;
      default:
        return _MangaHeldInputVerdict.notRepeatable;
    }
  }

  // ── 键盘（Flutter 持焦） ─────────────────────────────────────────────

  /// 桌面键盘翻页（webtoon 交 WebView 原生竖滚，方向键一律 ignored）。
  ///
  /// - KeyRepeatEvent（按住）只放给可连发的动作（[_heldInputVerdict]）：翻页连发但
  ///   等上一页动画落定（反馈 uz_2m0E_Eu ②），平移 / 切句照常连发，其余丢弃。
  /// - 查词弹窗显示时，左右键关闭弹窗并翻页，Escape 只关闭弹窗；避免原生词典
  ///   WebView 持焦后把翻页键吞掉或让 Escape 落到外层退书。
  KeyEventResult handleKey(FocusNode node, KeyEvent event) {
    // Issue #6274（对齐小说与视频页 BUG-880）：按下查词修饰键瞬间在最后指针位置就地
    // 查词，不消费按键，避免影响任何修饰键组合快捷键；输入框聚焦时放行。
    if (_host.inputHostHoverLookupModifier.isPurePressEvent(event) &&
        focusedEditableText() == null) {
      _host.inputHostTriggerHoverLookup();
    }
    // 长按连发的放行判据与 WebView 持焦那条键桥（mangaNavigationKeyBridgeScript
    // 回传 e.repeat）共用 [_heldInputVerdict]，两条输入路径手感一致。
    final bool repeat = event is KeyRepeatEvent;
    if (event is! KeyDownEvent && !repeat) {
      return KeyEventResult.ignored;
    }
    // 逐格读的 Tab / Shift+Tab：翻页后焦点被收回 Flutter（onMangaTurn 的 reclaim），
    // 这里不接，Tab 会落到焦点遍历把焦点挪到顶栏按钮上。
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final int? tabStep = mangaBubbleFocusTabStep(
      event.logicalKey,
      focusActive: _bubbleFocusActive,
      shift: keyboard.isShiftPressed,
      control: keyboard.isControlPressed,
      alt: keyboard.isAltPressed,
      meta: keyboard.isMetaPressed,
    );
    if (tabStep != null) {
      _stepBubbleFocusClosingDictionary(tabStep);
      return KeyEventResult.handled;
    }
    final MangaReaderInputAction? action = _resolveKeyAction(
      event.logicalKey,
      activeModifierKeys(),
      physicalKey: event.physicalKey,
    );
    if (action == null) return KeyEventResult.ignored;
    if (repeat) {
      switch (_heldInputVerdict(action)) {
        case _MangaHeldInputVerdict.notRepeatable:
          return KeyEventResult.ignored;
        case _MangaHeldInputVerdict.throttled:
          // 吞掉而不是 ignored：冒泡上去会被全局方向键焦点导航当成移焦。
          return KeyEventResult.handled;
        case _MangaHeldInputVerdict.accept:
          break;
      }
    }
    execute(action, source: MangaReaderInputSource.flutter);
    return KeyEventResult.handled;
  }

  /// 注册表解析 → 跨页方向校正 → 上下文门控。键盘路径与 WebView 桥回传路径共用，
  /// 保证「改键」对两条路径同时生效（否则改了键，WebView 持焦时又变回默认键位）。
  ///
  /// [physicalKey] 只由 Flutter 键盘路径传入（BUG-2948：macOS 上 Shift+/ 的逻辑键是
  /// `question`，由注册表按物理键收拢）；WebView 桥回传的是按 DOM `code` 拼的注册表
  /// token，本就是表内键名，不需要。
  MangaReaderInputAction? _resolveKeyAction(
    LogicalKeyboardKey key,
    Set<ModifierKey> modifiers, {
    PhysicalKeyboardKey? physicalKey,
  }) {
    final FushiShortcutRegistry registry = _host.inputHostRegistry;
    // 分派计划 [ShortcutSurface.manga]：manga → 「返回上一级」（universal，默认
    // Esc）→ global。本页专属键永远优先；跨页方向校正只作用于翻页动作，globalBack
    // 原样穿过。
    // 查词弹窗可见时其覆盖层排在页面层之后参与（BUG-5968）。
    final ShortcutAction? bound = resolveSurfaceShortcutAction(
      registry,
      ShortcutSurface.manga,
      KeyboardShortcutInput(
        key,
        modifiers: modifiers,
        physicalKey: physicalKey,
      ),
    );
    final bool dictionaryShown = _host.inputHostDictionaryShown;
    final ShortcutAction? corrected =
        resolveMangaArrowPageTurn(
          key: key,
          modifiers: modifiers,
          rtl: _host.inputHostRtl,
          boundAction: bound,
          reverse: _host.inputHostReverseArrowPageTurn,
        ) ??
        bound;
    // 有声在场：裸空格 / 左右键默认改作播放暂停 / 上下句（与有声书同一惯例）。
    final ShortcutAction? audio = resolveMangaAudioKeyTakeover(
      key: key,
      modifiers: modifiers,
      pageAction: corrected,
      audioActive: _host.inputHostReadAloudActive,
      dictionaryShown: dictionaryShown,
    );
    return mangaInputActionForShortcut(
      action: audio ?? corrected,
      crossPageStep:
          key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight,
      dictionaryShown: dictionaryShown,
      mode: _host.inputHostMode,
    );
  }

  // ── 手柄 ─────────────────────────────────────────────────────────────

  /// 手柄按钮 → 本页输入动作（桌面轮询 `GamepadButtonIntent` 与 Android 原生
  /// gameButton* 键事件汇合到同一入口，与阅读器 `_handleGamepadButton` 同构）。
  ///
  /// 解析阶梯与键盘路径一致：manga scope 优先，未命中兜底 universal（「返回上一
  /// 级」，默认手柄 B）——所以手柄 B 走的是与 Esc 相同的两级阶梯（弹窗可见先关
  /// 弹窗、没弹窗才退出漫画），而不是 GamepadService 的全局 maybePop 兜底直接退页。
  /// D-pad 左/右经 [resolveMangaDpadPageTurn] 按跨页方向（日漫默认 rtl）校正。
  ///
  /// 手柄翻页键一律**跨页步进**语义（crossPageStep: true）：手柄没有原生滚动路径，
  /// webtoon 模式下也该用锚点跳页；弹窗可见时关弹窗并翻页。
  ///
  /// 解析经 [resolveSurfaceGamepadButton] 按分派计划（[ShortcutSurface.manga]）走：
  /// 查词弹窗可见时覆盖层在层表里的位置由计划决定，命中弹窗动作就地在弹窗上执行完，
  /// `ranOnPopup` 为 true（页面不再执行）。
  ({MangaReaderInputAction? action, bool ranOnPopup}) _resolveGamepadAction(
    GamepadButton button,
  ) {
    final ({ShortcutAction action, bool ranOnPopup})? hit =
        resolveSurfaceGamepadButton(
          _host.inputHostRegistry,
          ShortcutSurface.manga,
          button,
        );
    if (hit != null && hit.ranOnPopup) {
      return (action: null, ranOnPopup: true);
    }
    final ShortcutAction? bound = hit?.action;
    final ShortcutAction? corrected =
        resolveMangaDpadPageTurn(
          button: button,
          rtl: _host.inputHostRtl,
          boundAction: bound,
        ) ??
        bound;
    return (
      action: mangaInputActionForShortcut(
        action: corrected,
        crossPageStep: true,
        dictionaryShown: _host.inputHostDictionaryShown,
        mode: _host.inputHostMode,
      ),
      ranOnPopup: false,
    );
  }

  /// 消费一枚手柄按钮；false 交回 GamepadService 的兜底（A=激活、dpad=移焦）。
  bool handleGamepadButton(GamepadButton button) {
    final ({MangaReaderInputAction? action, bool ranOnPopup}) resolved =
        _resolveGamepadAction(button);
    if (resolved.ranOnPopup) return true;
    final MangaReaderInputAction? action = resolved.action;
    if (action == null) return false;
    execute(action, source: MangaReaderInputSource.gamepad);
    return true;
  }

  // ── 鼠标 ─────────────────────────────────────────────────────────────

  /// 鼠标按钮 → 本页动作。与 [_resolveKeyAction] 共用同一个上下文门控
  /// [mangaInputActionForShortcut]，所以「弹窗可见时让位 / webtoon 纵向让位
  /// 原生滚动」两条既有语义对鼠标一并成立。
  ///
  /// `crossPageStep: false`：跨页步进语义是**方向键专属**（左右方向键要按 rtl 校正
  /// 朝向），鼠标按钮没有方向可言，与空格/PageDown 这类前进键同类。
  MangaReaderInputAction? _resolveMouseAction(int button) {
    final ShortcutAction? bound = resolveMouseBindingActionForButton(
      registry: _host.inputHostRegistry,
      button: button,
      surface: ShortcutSurface.manga,
    );
    return mangaInputActionForShortcut(
      action: bound,
      crossPageStep: false,
      dictionaryShown: _host.inputHostDictionaryShown,
      mode: _host.inputHostMode,
    );
  }

  /// 漫画页 Flutter 侧的鼠标绑定入口（挂在 build 的页面根 `Listener` 上）。
  void handlePointerDown(PointerDownEvent event) {
    // BUG-2031 审查②：两条腿的互斥必须是**构造性**的，不能只门控一侧。
    //
    // 原先只有 JS 那条腿带 [hostOwnsWebViewPointerInput] 门控，本 Flutter 腿是**无条件
    // 挂载**的，注释却写着「两条路按平台互斥」。那个判据是从查词弹窗那边提上来的——
    // 弹窗在 Android 上是独立 Activity，确实在 Flutter 命中树之外；但本页正文的 WebView
    // 是**树内 platform view**，祖先 `Listener` 照样收得到指针（同一条「opaque 只排除
    // 兄弟、不排除祖先」的事实）。于是非 Windows 上同一次按下可能被 Flutter 腿与 JS 腿
    // 各执行一次，而 JS 腿没有 pointer id、无法参与认领协议。
    //
    // 补上这道门后，任一平台恒只有一条腿活着。代价是非 Windows 上**页面外壳**（正文
    // WebView 之外）的鼠标绑定不生效——那恰是本轮之前的行为（本页当时根本没有 Flutter
    // 侧鼠标腿），故不是回归；正文区照常由 JS 腿覆盖完整阶梯。
    if (!hostOwnsWebViewPointerInput) return;
    final int? button = domMouseButtonFromPointerButtons(event.buttons);
    if (button == null) return;
    final MangaReaderInputAction? action = _resolveMouseAction(button);
    if (action == null) return;
    dispatchClaimedMouseAction(
      event,
      () {
        execute(action, source: MangaReaderInputSource.mouse);
        return true;
      },
      onHeldRepeat: () =>
          _host.inputHostAlive &&
          _runHeldMouseRepeat(action, source: MangaReaderInputSource.mouse),
    );
  }

  /// 鼠标键按住的一次连发（Flutter 指针腿与 WebView 鼠标桥共用）：与键盘长按同一个
  /// [_heldInputVerdict]——平移 / 上一句下一句照常连发，翻页等上一页动画落定才放行，
  /// 其余动作一次一按。返回 false = 这个动作不连发，调用方据此停掉连发。
  bool _runHeldMouseRepeat(
    MangaReaderInputAction action, {
    required MangaReaderInputSource source,
  }) {
    switch (_heldInputVerdict(action)) {
      case _MangaHeldInputVerdict.notRepeatable:
        return false;
      case _MangaHeldInputVerdict.throttled:
        return true;
      case _MangaHeldInputVerdict.accept:
        execute(action, source: source);
        return true;
    }
  }

  // ── WebView 键桥 / 鼠标桥 / 查词弹窗回传 ─────────────────────────────

  /// 正文 WebView 的四座输入桥（翻页 / 平移 / 命令键 / 鼠标）与查词弹窗桥回传的
  /// token。返回**本次是否真的执行了**动作。BUG-2031：查词弹窗 barrier 那条路要靠
  /// 这个回答决定要不要向 `MouseBindingDispatch` 认领这次鼠标按下。
  ///
  /// [repeat] = 翻页键桥回传的 `e.repeat`（长按的自动重复），按 [_heldInputVerdict]
  /// 与 Flutter 持焦路径同一判据放行 / 节流 / 丢弃。
  bool handleBridgeToken(String key, {bool repeat = false}) {
    // 鼠标桥回传的是 `Mouse<n>`（与键盘 token 取值域天然不相交：
    // `InputBinding.deserialize('Mouse3')` 与 `MouseBinding.deserialize('Escape')`
    // 都是 null），故先试鼠标、再试键盘，不需要额外的类型标记位。与查词弹窗桥
    // `resolveDictionaryPopupInputToken` 同一范式。
    final MouseBinding? mouse = MouseBinding.deserialize(key);
    if (mouse != null) {
      final MangaReaderInputAction? mouseAction = _resolveMouseAction(
        mouse.button,
      );
      if (mouseAction == null) return false;
      // 鼠标桥的按住连发（`webViewMouseHoldRepeatScript`）：返回 false 让页内停掉连发。
      if (repeat) {
        return _runHeldMouseRepeat(
          mouseAction,
          source: MangaReaderInputSource.nativeWebView,
        );
      }
      execute(mouseAction, source: MangaReaderInputSource.nativeWebView);
      return true;
    }
    // token 按 [InputBinding.serialize] 解析：正文 WebView 的桥发裸 `event.key`
    // （`ArrowLeft`），弹窗桥发注册表 token（可能是任意键名、可能带修饰键前缀），
    // 两者都能被同一个 deserialize 吃下——旧的三分支 switch 只认硬编码的方向键与
    // Escape，用户把翻页/关词典改绑到别的键后，WebView 持焦的这条路径就整个失效。
    // 用 [InputBinding.fromBridgeToken]（deserialize 的超集）：命令键桥按
    // [InputBinding.bridgeToken] 生成键表，小键盘键回传的是 DOM code（`Numpad1`）
    // 而不是持久化 token `#<keyId>`。
    // `Esc` 是旧浏览器对 Escape 的别名，不在注册表键名表里，单独归一。
    final InputBinding? binding = key == 'Esc'
        ? const InputBinding(key: LogicalKeyboardKey.escape)
        : InputBinding.fromBridgeToken(key);
    if (binding == null) return false;
    final MangaReaderInputAction? action = _resolveKeyAction(
      binding.key,
      binding.modifiers,
    );
    if (action == null) return false;
    if (repeat) {
      switch (_heldInputVerdict(action)) {
        case _MangaHeldInputVerdict.notRepeatable:
          return false;
        case _MangaHeldInputVerdict.throttled:
          return true;
        case _MangaHeldInputVerdict.accept:
          break;
      }
    }
    execute(action, source: MangaReaderInputSource.nativeWebView);
    return true;
  }

  /// 查词弹窗 barrier 上的滚轮：关弹窗并按滚动方向翻一页。
  void handleBarrierPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final MangaReaderInputAction? action = mangaWheelInputAction(
      event.scrollDelta,
    );
    if (action == null) return;
    _host.inputHostClearDictionary();
    _host.inputHostTurn(forward: action == MangaReaderInputAction.next);
  }

  // ── 统一执行体 ───────────────────────────────────────────────────────

  /// 所有输入通道（键盘 / WebView 桥 / 音量键 / 手柄 / 鼠标 / 悬浮球 / 桌面控制
  /// 通道）解析出的动作都从这里执行。
  void execute(
    MangaReaderInputAction action, {
    required MangaReaderInputSource source,
  }) {
    if (action == MangaReaderInputAction.toggleFullscreen) {
      _host.inputHostToggleFullscreen();
      return;
    }
    // 查词弹窗动作：在可见弹窗上执行，不关词典、不进翻页去抖（BUG-5968）。
    for (final MapEntry<ShortcutAction, MangaReaderInputAction> popup
        in kMangaPopupInputActions.entries) {
      if (popup.value == action) {
        runDictionaryPopupShortcut(popup.key);
        return;
      }
    }
    // 平移在这里就地返回：它不翻页、不关词典、也不该被翻页的跨源去抖吃掉（按住
    // 方向键连续挪画面是正常操作，而翻页去抖正是为了压掉连发）。
    final Offset? panStep = _panStepFor(action);
    if (panStep != null) {
      _host.inputHostTouchStudy();
      unawaited(
        _host.inputHostEvaluateJavascript(
              'window.__mangaPanBy && '
              'window.__mangaPanBy(${panStep.dx}, ${panStep.dy});',
            ) ??
            Future<void>.value(),
      );
      return;
    }
    // BUG-1888：切换界面与平移同理就地返回——它不翻页、不关词典，也不该被翻页的
    // 跨源去抖吃掉（那道去抖压的是「同一次翻页被 Flutter 与 WebView 桥各报一次」，
    // 与本动作无关）。
    if (action == MangaReaderInputAction.toggleChrome) {
      _host.inputHostToggleChrome();
      return;
    }
    // 统计 / 计时与控制条按钮同一入口；回看态（卡片来源隔离会话）不建时钟，按钮
    // 本就不渲染，快捷键同样不响应。
    if (action == MangaReaderInputAction.openStatistics) {
      if (!_host.inputHostSourceReviewActive) _host.inputHostOpenStatistics();
      return;
    }
    if (action == MangaReaderInputAction.toggleStudyClock) {
      if (!_host.inputHostSourceReviewActive) _host.inputHostToggleStudyClock();
      return;
    }
    // 书签与书签面板「当前页」一行同一入口：屏上已有书签就删、没有就加。没有书架身份
    // 时顶栏书签键本就不渲染，页面的书签执行体同样直接返回。
    if (action == MangaReaderInputAction.toggleBookmark) {
      _host.inputHostToggleBookmark();
      return;
    }
    if (action == MangaReaderInputAction.toggleBubbleFocus) {
      _runBubbleFocusJs(
        'window.__mangaFocusToggle && window.__mangaFocusToggle();',
      );
      return;
    }
    if (action == MangaReaderInputAction.readAloudPlayPause ||
        action == MangaReaderInputAction.readAloudPrevious ||
        action == MangaReaderInputAction.readAloudNext) {
      _host.inputHostReadAloudShortcut(action);
      return;
    }
    final DateTime now = DateTime.now();
    if (_lastAction == action &&
        _lastSource != source &&
        _lastAt != null &&
        now.difference(_lastAt!) < const Duration(milliseconds: 60)) {
      return;
    }
    _lastAction = action;
    _lastSource = source;
    _lastAt = now;
    final bool dictionaryShown = _host.inputHostDictionaryShown;
    // 气泡放大浮层开着：关词典 / 返回键（默认都是 Esc）先逐层关查词弹窗，再收浮层，
    // 不退书。
    if (_bubbleZoomOpen &&
        (action == MangaReaderInputAction.dismissDictionary ||
            action == MangaReaderInputAction.backOrExit)) {
      _dictionaryTurnDismissTimer?.cancel();
      if (dictionaryShown) {
        _host.inputHostDismissTopDictionary();
      } else {
        _closeBubbleZoom();
      }
      return;
    }
    // 逐格读中：← → 换气泡（到头自动翻页），返回键（Esc）退出逐格读而不退书。
    // 关词典那一级（弹窗开着时的 Esc）照常先关弹窗。
    if (_bubbleFocusActive) {
      final int? step = switch (action) {
        MangaReaderInputAction.next => 1,
        MangaReaderInputAction.previous => -1,
        _ => null,
      };
      if (step != null) {
        _stepBubbleFocusClosingDictionary(step);
        return;
      }
      if (action == MangaReaderInputAction.backOrExit) {
        exitBubbleFocus();
        return;
      }
    }
    if (action == MangaReaderInputAction.dismissDictionary) {
      _dictionaryTurnDismissTimer?.cancel();
      _host.inputHostDismissTopDictionary();
      return;
    }
    if (action == MangaReaderInputAction.backOrExit) {
      // 退出漫画：走 maybePop 让本页 PopScope 闸门照常跑（落库 / 收尾），与顶栏
      // 返回按钮同一条路，不直接 pop。
      _host.inputHostExit();
      return;
    }
    if (dictionaryShown) {
      // Keep the native dictionary WebView focused through a key burst. Removing
      // it on the first arrow creates a short HWND focus hand-off in which the
      // immediately following real key can be lost. The page turn is queued
      // now; only the visual popup dismissal waits for the burst to settle.
      _dictionaryTurnDismissTimer?.cancel();
      _dictionaryTurnDismissTimer = Timer(
        const Duration(milliseconds: 180),
        () {
          if (_host.inputHostAlive) _host.inputHostClearDictionary();
        },
      );
    }
    _host.inputHostTurn(forward: action == MangaReaderInputAction.next);
  }

  // ── 气泡放大浮层 / 逐格读（气泡聚焦） ───────────────────────────────

  /// 收起气泡放大浮层（Esc）。先在 Dart 侧置否：JS 的 close 回报是异步的，
  /// 紧跟着的第二下 Esc 不能再被当成「收浮层」吞掉。
  void _closeBubbleZoom() {
    _bubbleZoomOpen = false;
    unawaited(
      _host
              .inputHostEvaluateJavascript(
                'window.__mangaBubbleZoomClose && '
                'window.__mangaBubbleZoomClose();',
              )
              ?.catchError((Object e, StackTrace stack) {
                ErrorLogService.instance.log(
                  'MangaFushiPage.bubbleZoomClose',
                  e,
                  stack,
                );
                return null;
              }) ??
          Future<void>.value(),
    );
  }

  /// JS `onMangaBubbleZoom(state, retract)`：记下浮层开合；`retract` = 双击气泡时
  /// 第一击已经发起的查词要撤回（关查词推进查词代号，在途结果作废）。
  void onBubbleZoom(List<dynamic> args) {
    if (args.isEmpty) return;
    _bubbleZoomOpen = args[0] == 'open';
    final bool retract = args.length > 1 && args[1] == true;
    if (retract && _host.inputHostAlive) _host.inputHostClearDictionary();
  }

  void _runBubbleFocusJs(String source) {
    unawaited(
      _host.inputHostEvaluateJavascript(source)?.catchError((
            Object e,
            StackTrace stack,
          ) {
            ErrorLogService.instance.log(
              'MangaFushiPage.bubbleFocus',
              e,
              stack,
            );
            return null;
          }) ??
          Future<void>.value(),
    );
  }

  /// 气泡聚焦条的上一个 / 下一个。
  void stepBubbleFocus(int step) {
    _runBubbleFocusJs(
      'window.__mangaFocusStep && window.__mangaFocusStep($step);',
    );
  }

  /// 键盘跳气泡（← → / Tab）：查词弹窗开着时先关掉，再换气泡。
  void _stepBubbleFocusClosingDictionary(int step) {
    if (_host.inputHostDictionaryShown) _host.inputHostClearDictionary();
    stepBubbleFocus(step);
  }

  /// 换文档时收尾气泡浮层与逐格读的 Dart 侧状态（只在真正装载新文档时调，
  /// 窗口文档构建保持纯函数）：新文档里没有放大浮层；逐格读只在
  /// 「跨页尽头交给翻页」留下落点 [focusResume] 时由新文档接着聚焦，否则退出。
  void resetBubbleStateForNewDocument(String focusResume) {
    _bubbleZoomOpen = false;
    _bubbleFocusResume = null;
    if (focusResume.isEmpty && _bubbleFocusActive) {
      _bubbleFocusActive = false;
      if (_host.inputHostAlive) _host.inputHostChanged();
    }
  }

  /// 退出逐格读（聚焦条的关闭键 / 逐格读中的返回键）。
  void exitBubbleFocus() {
    if (_host.inputHostDictionaryShown) _host.inputHostClearDictionary();
    _runBubbleFocusJs('window.__mangaFocusExit && window.__mangaFocusExit();');
  }

  /// JS `onMangaBubbleFocus(state, index, total, pendingEdge)`：state 为
  /// enter / state / turn / exit。
  void onBubbleFocus(List<dynamic> args) {
    if (args.isEmpty || !_host.inputHostAlive) return;
    final String state = '${args[0]}';
    final int index = args.length > 1 && args[1] is num
        ? (args[1] as num).toInt()
        : -1;
    final int total = args.length > 2 && args[2] is num
        ? (args[2] as num).toInt()
        : 0;
    final String edge = args.length > 3 ? '${args[3]}' : '';
    _bubbleFocusActive = state != 'exit';
    _bubbleFocusResume = state == 'turn' && edge.isNotEmpty ? edge : null;
    if (state != 'turn') {
      _bubbleFocusIndex = index;
      _bubbleFocusTotal = total;
    }
    _host.inputHostChanged();
  }
}
