import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
// Cross-platform controller plugin: GameInput on Windows, GameController on
// iOS/macOS, evdev/SDL on Linux. Aliased because it also exports a
// `GamepadButton` enum that would clash with Fushi's.
import 'package:gamepads/gamepads.dart' as gp;

import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_badge.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_mode.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/focus_navigation_shortcuts.dart';
import 'package:fushi/src/shortcuts/global_external_lookup_route.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/key_event_device_type.dart';
import 'package:fushi/src/shortcuts/page_scroll_shortcuts.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

/// dictionaryPopup scope 的手柄兜底（手柄重设计 P2）：页面 Actions **未消费**的
/// 按钮，在有可见查词弹窗时按弹窗绑定解析并执行（词条导航/制卡/发音）。桌面轮询
/// （[GamepadService._dispatchButton]）与 Android 键事件链
/// （`wrapWithGlobalNavigation`）共用这一个入口：页面执行体让路之后、app 根之前的
/// 查词弹窗覆盖层（[ShortcutLayerDispatch.overlay]），也是没有页面处理器的界面
/// （[ShortcutSurface.appRoot]）的覆盖层。
///
/// 只给这两个 app 根派发器用：页面的手柄处理器一律经 [resolveSurfaceGamepadButton]
/// 按分派计划解析（覆盖层位置由层表决定），页面里不手写「先问弹窗再问页面」
/// （`shortcut_surface_plan_test` 的源码守卫）。
bool tryDictionaryPopupGamepadButton(
  FushiShortcutRegistry registry,
  GamepadButton button,
) {
  final DictionaryPopupGamepadHooks? hooks =
      DictionaryPopupGamepadRegistry.current;
  if (hooks == null) return false;
  return dispatchDictionaryPopupGamepadButton(hooks, registry, button);
}

/// TODO-1066 — globalExternal scope 的手柄触发：把 app 外全局查词（默认键盘
/// Ctrl+Alt+D）也开放给手柄按钮。命中并成功派发返回 true。
///
/// **不经 Flutter 焦点树**是本函数存在的全部理由：Windows 上主窗一失焦，
/// `MainWindowFocusGate` 就把整棵子树设成 `descendantsAreFocusable: false`，
/// `Actions.maybeInvoke<GamepadButtonIntent>` 那条主派发路径必然落空——而"用户
/// 正在别的程序里看文本"恰恰是本功能唯一的使用场景。底层 GameInput 是进程级
/// 轮询（每手柄一条 native 线程），按钮读得到，断的只是派发链。
///
/// 未注册触发入口（非桌面平台 / controller 未 start）时返回 false **不吞按钮**：
/// 功能不可用时把键吃掉会让用户以为手柄坏了，比没有这个功能更糟。
bool tryGlobalExternalLookupGamepadButton(
  FushiShortcutRegistry registry,
  GamepadButton button,
) {
  if (registry.resolve(
        ShortcutSurface.globalExternal,
        GamepadShortcutInput(button),
      ) !=
      ShortcutAction.globalExternalLookup) {
    return false;
  }
  final Future<void> Function()? trigger = GlobalExternalLookupRoute.current;
  if (trigger == null) return false;
  unawaited(trigger());
  return true;
}

/// 页面手柄处理器在 [surface] 上的统一解析入口：按分派计划逐层比对，查词弹窗可见时
/// 连同该界面层表里声明的弹窗覆盖层一起（位置由计划决定，不由页面手写）。命中覆盖层
/// 的弹窗动作就地在可见弹窗上执行，返回 `ranOnPopup: true`；命中页面层返回该动作交
/// 页面执行；都没命中返回 null（交回 [GamepadService] 的 app 根兜底）。
({ShortcutAction action, bool ranOnPopup})? resolveSurfaceGamepadButton(
  FushiShortcutRegistry registry,
  ShortcutSurface surface,
  GamepadButton button,
) {
  final DictionaryPopupGamepadHooks? popup =
      DictionaryPopupGamepadRegistry.current;
  final ShortcutAction? action = registry.resolveInLayers(
    surface.resolutionLayers(dictionaryPopupVisible: popup != null),
    GamepadShortcutInput(button),
  );
  if (action == null) return null;
  final bool ranOnPopup =
      popup != null && runDictionaryPopupGamepadAction(popup, action);
  return (action: action, ranOnPopup: ranOnPopup);
}

/// 按 dictionaryPopup scope 解析 [button] 并在 [hooks] 上执行。只给 app 根一侧的
/// 派发器用：[tryDictionaryPopupGamepadButton]（app 内弹窗兜底）与 P5 的游戏内卡片
/// 独占路由（[GalIngameLookupGamepadRoute]）。页面（含视频页弹窗面上的模态选词光标）
/// 一律经 [resolveSurfaceGamepadButton] 解析，不自己取 `DictionaryPopupGamepadRegistry`
/// 再派发（`shortcut_surface_plan_test` 守着）。
bool dispatchDictionaryPopupGamepadButton(
  DictionaryPopupGamepadHooks hooks,
  FushiShortcutRegistry registry,
  GamepadButton button,
) {
  final ShortcutAction? action = registry.resolve(
    ShortcutSurface.dictionaryPopup,
    GamepadShortcutInput(button),
  );
  return action != null && runDictionaryPopupGamepadAction(hooks, action);
}

/// 在 [hooks] 指向的可见弹窗上执行查词弹窗的手柄动作；[action] 不是弹窗动作返回 false。
bool runDictionaryPopupGamepadAction(
  DictionaryPopupGamepadHooks hooks,
  ShortcutAction action,
) {
  switch (action) {
    case ShortcutAction.popupNextEntry:
      unawaited(hooks.entryMove(true));
      return true;
    case ShortcutAction.popupPrevEntry:
      unawaited(hooks.entryMove(false));
      return true;
    case ShortcutAction.popupMineEntry:
      unawaited(hooks.mineFirstEntry());
      return true;
    case ShortcutAction.popupPlayAudio:
      unawaited(hooks.playFirstAudio());
      return true;
    default:
      return false;
  }
}

/// Intent dispatched for a physical gamepad button on platforms where Flutter
/// does NOT deliver `gameButton*` key events (desktop / Apple). The active page
/// (reader/home) registers an [Actions] handler that resolves it against the
/// shortcut registry for its own scope — so polled controller input ends at the
/// exact same actions as Android's native key-event path.
///
/// The handler must return `true` when it consumed the button (so the service
/// knows not to apply the global navigation fallback) and `false`/null
/// otherwise.
@immutable
class GamepadButtonIntent extends Intent {
  const GamepadButtonIntent(this.button);

  final GamepadButton button;
}

/// Intent dispatched when a polled controller [button] goes back UP (BUG-3330).
///
/// Most pages only care about the press edge ([GamepadButtonIntent]); a page with a
/// HOLD action (the video page's 按住临时倍速) also needs the release edge, which the
/// desktop poller otherwise never surfaced — Android gets it for free as a
/// `KeyUpEvent` on the native key path. Unhandled releases are simply dropped: no
/// global fallback acts on a release.
@immutable
class GamepadButtonReleaseIntent extends Intent {
  const GamepadButtonReleaseIntent(this.button);

  final GamepadButton button;
}

/// Intent dispatched when [button] (currently only A) is HELD past the
/// long-press threshold — the gamepad equivalent of a mouse long-press. A
/// focused widget that supports long-press maps this to the SAME callback its
/// `onLongPress` uses (see GamepadLongPressActions), so holding A does exactly
/// what long-pressing with a mouse would.
@immutable
class GamepadLongPressIntent extends Intent {
  const GamepadLongPressIntent(this.button);

  final GamepadButton button;
}

/// Dispatches a normalized gamepad [button] to the [GamepadButtonIntent]
/// handler nearest [context]. Returns true only when a focused page/widget
/// explicitly consumes the button.
bool dispatchGamepadButtonIntent(BuildContext context, GamepadButton button) {
  return Actions.maybeInvoke<GamepadButtonIntent>(
        context,
        GamepadButtonIntent(button),
      ) ==
      true;
}

/// Converts Android/native controller key events into the same focused
/// [GamepadButtonIntent] path used by the desktop poller. TODO-700 T1: B is no
/// longer special-cased — it dispatches like every other button so the focused
/// page (reader → audiobookPrevSentence, etc.) gets first dibs, and the
/// outermost [wrapWithGlobalNavigation] resolves it against the registry's
/// globalBack only when no nearer handler consumed it.
KeyEventResult dispatchNativeGamepadButtonIntent(KeyEvent event) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  final GamepadButton? button = GamepadButton.fromKeyEvent(event);
  if (button == null) {
    return KeyEventResult.ignored;
  }

  final BuildContext? context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return KeyEventResult.ignored;
  return dispatchGamepadButtonIntent(context, button)
      ? KeyEventResult.handled
      : KeyEventResult.ignored;
}

/// Wraps a focusable widget so a gamepad long-press (hold A) invokes the SAME
/// [onLongPress] callback a mouse long-press would. Place it ABOVE the widget
/// that takes focus (e.g. around a focusable list tile) so the
/// [GamepadLongPressIntent] dispatched to the focused node bubbles here. A null
/// [onLongPress] is a transparent pass-through.
class GamepadLongPressActions extends StatefulWidget {
  const GamepadLongPressActions({
    required this.onLongPress,
    required this.child,
    super.key,
  });

  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<GamepadLongPressActions> createState() =>
      _GamepadLongPressActionsState();
}

class _GamepadLongPressActionsState extends State<GamepadLongPressActions> {
  Timer? _aHoldTimer;
  bool _aLongFired = false;

  @override
  void dispose() {
    _clearAHold();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onLongPress == null) return widget.child;
    return Actions(
      actions: <Type, Action<Intent>>{
        GamepadLongPressIntent: CallbackAction<GamepadLongPressIntent>(
          onInvoke: (GamepadLongPressIntent intent) {
            if (intent.button != GamepadButton.a) return false;
            widget.onLongPress!();
            return true; // handled → GamepadService skips its activate fallback
          },
        ),
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleNativeGamepadKey,
        child: widget.child,
      ),
    );
  }

  KeyEventResult _handleNativeGamepadKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.gameButtonA) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      if (_aHoldTimer != null) return KeyEventResult.handled;
      _aLongFired = false;
      _aHoldTimer = Timer(
        const Duration(milliseconds: GamepadFrameProcessor.longPressMs),
        () {
          _aHoldTimer = null;
          _aLongFired = true;
          if (mounted) widget.onLongPress?.call();
        },
      );
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) {
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      final bool longFired = _aLongFired;
      _clearAHold();
      if (!longFired) {
        final BuildContext targetContext =
            FocusManager.instance.primaryFocus?.context ?? context;
        Actions.maybeInvoke<ActivateIntent>(
          targetContext,
          const ActivateIntent(),
        );
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _clearAHold() {
    _aHoldTimer?.cancel();
    _aHoldTimer = null;
    _aLongFired = false;
  }
}

/// Internal controller "frame" bit layout (mirrors the classic XInput wButtons
/// layout). The plugin poller encodes each `gamepads` event into this bitmask so
/// [GamepadFrameProcessor] can stay a single, platform-free normalizer.
class GamepadFrameBits {
  GamepadFrameBits._();

  static const int dpadUp = 0x0001;
  static const int dpadDown = 0x0002;
  static const int dpadLeft = 0x0004;
  static const int dpadRight = 0x0008;
  static const int start = 0x0010;
  static const int back = 0x0020;
  static const int leftThumb = 0x0040;
  static const int rightThumb = 0x0080;
  static const int leftShoulder = 0x0100;
  static const int rightShoulder = 0x0200;
  static const int a = 0x1000;
  static const int b = 0x2000;
  static const int x = 0x4000;
  static const int y = 0x8000;

  /// Analog trigger range is 0..[triggerMax]; a value above this counts as a
  /// digital press.
  static const int triggerMax = 255;
  static const int triggerThreshold = 30;

  /// Stick axis magnitude range is -[axisMax]..[axisMax].
  static const int axisMax = 32767;
}

/// Bridges physical game controllers into Fushi's input pipeline on platforms
/// where the Flutter engine does NOT surface controller buttons as
/// `LogicalKeyboardKey.gameButton*` key events.
///
/// - **Android**: the engine already delivers gamepad buttons / D-pad as key
///   events, which the reader/home `Focus.onKeyEvent` handlers resolve, so the
///   `gamepads` POLLER is not started (it would double-deliver). TODO-939: the
///   highlight-strategy tracking (pointer route + key handler + startup seed)
///   STILL runs here, so a focus ring lit by a controller/D-pad key event drops
///   back to touch on the next tap/swipe instead of staying stuck.
/// - **Windows / iOS / macOS / Linux**: uses the `gamepads` plugin (GameInput /
///   GameController / evdev), normalized through one [GamepadFrameProcessor] so
///   every platform shares the SAME normalization + dispatch path.
///
/// Every source ends at the SAME action set. Dispatch order for one button
/// mirrors the key-event path:
///   1. [GamepadButtonIntent] → the active page's registry-resolved action;
///   2. else A → [ActivateIntent], B → global back (maybePop),
///      D-pad → directional focus (same as arrow keys).
/// 手柄导航活动计数：手柄按键 / 摇杆 / 长按派发进 app 时 +1（键盘不计）。
/// 桌面手柄走 [GamepadService] 轮询直接 `Actions.maybeInvoke`，**不产生
/// KeyEvent**，只听 `HardwareKeyboard` 的「有人在操作」判断（如歌词底栏自动
/// 隐藏）会漏掉手柄——订阅这个。
final ValueNotifier<int> gamepadInputActivity = ValueNotifier<int>(0);

class GamepadService {
  GamepadService({
    required this.navigatorKey,
    required this.registry,
    this.focusNavigationEnabled,
  });

  final GlobalKey<NavigatorState> navigatorKey;

  /// TODO-1113 P3: reads whether the experimental focus-navigation layer is
  /// currently enabled (the [FushiFocusRoot] is mounted). When it is, a mouse
  /// DOWN on a focus target carries directional focus there, so [_onPointerGlobal]
  /// must NOT immediately drop the ring back to touch on that press — otherwise
  /// the focus a click just placed would be invisible. Hover/move still hide the
  /// ring (a mouse merely passing over must not light it — 保守方案 b). Null in
  /// tests / when focus navigation is not wired: pointer events keep the old
  /// unconditional touch behaviour.
  final bool Function()? focusNavigationEnabled;

  /// Resolves which action a controller button is bound to, used by the global
  /// LB/RB scroll-page fallback so a user-rebound key still works. 必传（BUG-5644）：
  /// 没有「注册表缺席就不解析」的第二条路径，测试也传一份装好默认键的注册表。
  final FushiShortcutRegistry registry;

  /// app 根「直接做一件事」的 global 动作（窗口全屏、呼出 AI 助手、打开待发卡片）的执行面，
  /// 返回是否认领。桌面轮询的手柄按钮只经页面 Actions（[GamepadButtonIntent]）派发，
  /// 不是 Flutter 键事件，到不了 app 根 `wrapWithGlobalNavigation` 的键事件处理器——
  /// 没有这一层，这些动作绑在手柄上在桌面按了没反应（Android 的手柄是键事件，走根处理器）。
  /// main.dart 装上 `runGlobalCommandAction`；null（测试、没装）时跳过。
  bool Function(ShortcutAction action)? runGlobalCommand;

  _PluginGamepadPoller? _poller;

  // Whether the global pointer route + key handler were installed by [start]
  // (only on supported platforms). Guards [dispose] from removing routes that
  // were never added — removeGlobalRoute asserts on an unknown route, which
  // would otherwise crash on Android (start() early-returns there) and in tests
  // that build AppModel without starting the service.
  bool _inputRoutesInstalled = false;

  /// Whether the platform needs the `gamepads` plugin POLLER. Android delivers
  /// controllers as engine `gameButton*` key events (so it needs NO poller —
  /// polling would double-deliver); every other non-web platform polls the
  /// plugin.
  ///
  /// NOTE: this gates ONLY the poller, NOT the highlight-strategy tracking.
  /// TODO-939: the input-device → [FocusHighlightStrategy] management (pointer
  /// route + key handler + startup seed) is installed on EVERY platform,
  /// including Android, so a focus ring lit by gamepad/keyboard navigation drops
  /// back to touch on the next pointer event. Before TODO-939 Android early-
  /// returned out of [start] entirely, leaving Flutter's `automatic` strategy in
  /// charge — and `automatic` never flips back to touch on a PointerMove
  /// (swipe), so a ring lit by a controller key event stayed stuck.
  static bool get needsGamepadPoller =>
      Platform.isWindows ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isLinux;

  /// TODO-1223: the raw platform channel the vendored Windows `gamepads` plugin
  /// exposes (`packages/gamepads_windows`). Used ONLY to query
  /// [gameInputBackendAvailable]; normalized controller input still flows
  /// through the `gamepads` package abstraction (`_PluginGamepadPoller`).
  static const MethodChannel _windowsGamepadChannel = MethodChannel(
    'xyz.luan/gamepads',
  );

  /// TODO-1223: whether the platform's controller backend is actually usable.
  ///
  /// On Windows the native plugin delay-loads `GameInput.dll` so a machine
  /// without it (no Gaming Services / older Windows 10) no longer crashes at
  /// launch — it silently degrades to no gamepad support (+488). That silent
  /// degrade left the user with a dead controller and no explanation, so the
  /// native `init()` probe records whether the DLL was found and reports it here
  /// over the `gameInputAvailable` channel method. A `false` result is the
  /// signal the caller uses to surface an in-app hint ("install Gaming
  /// Services") on a gamepad-related surface.
  ///
  /// Since OnotMzNmJ- the plugin reads every Xbox-compatible controller
  /// through XInput (no GameInput needed), so a missing GameInput only costs
  /// the controllers XInput cannot see — the hint says exactly that.
  ///
  /// Non-Windows platforms have no such optional DLL, so this returns `true`.
  /// Any query failure also returns `true` — the hint is only shown on a
  /// definitive `false`, so a transient channel error never nags the user.
  static Future<bool> gameInputBackendAvailable() async {
    if (!Platform.isWindows) return true;
    try {
      final bool? available = await _windowsGamepadChannel.invokeMethod<bool>(
        'gameInputAvailable',
      );
      return available ?? true;
    } on MissingPluginException {
      // Plugin not registered (should not happen on Windows) — do not nag.
      return true;
    } catch (e) {
      debugPrint('[gamepad] gameInputAvailable query failed: $e');
      return true;
    }
  }

  ControllerLookupBadgeHost? _lookupBadge;

  void start() {
    if (_inputRoutesInstalled) return; // already started (idempotent)
    // Controller lookup mode (hold L1 / Select) and R1 panel drive of the
    // second-screen companion sit in front of page dispatch; a tapped L1 / R1
    // is replayed through the normal path on release.
    ControllerLookupMode.instance
      ..redispatch = _dispatchButtonCore
      // The mode resolves its buttons against the controllerLookup scope of
      // the same registry the pages use (remappable in shortcut settings).
      ..shortcutRegistry = registry;
    _lookupBadge = ControllerLookupBadgeHost(navigatorKey: navigatorKey)
      ..install();
    // TODO-939: the input-device → highlight-strategy tracking runs on EVERY
    // platform (Android included). Only the gamepads POLLER is platform-gated.
    _installHighlightTracking();
    if (!needsGamepadPoller) return; // Android: engine key events, no poller
    _startGamepadPoller();
  }

  /// TODO-939: seeds the explicit [FocusHighlightStrategy] management and the
  /// input-device routes that drive it. Platform-independent so Android also
  /// gets a touch-resetting pointer route (the fix for "滑动/手柄点亮焦点框消
  /// 不掉"): without it Android stays on Flutter's `automatic` strategy, which a
  /// gamepad key event pushes to traditional but a PointerMove (swipe) never
  /// pulls back to touch.
  void _installHighlightTracking() {
    // Start with the ring HIDDEN: it must only appear AFTER the user actually
    // drives with a controller or physical keyboard ("焦点应该在使用手柄或者键盘
    // 以后才会出来"). Desktop's default `automatic` strategy treats a mouse as
    // "traditional" and shows the ring from launch / during mouse use, which is
    // exactly what we don't want — so we own the strategy explicitly here and in
    // the pointer/key handlers below. On Android the same explicit ownership
    // makes the ring (lit by a controller/D-pad key event) drop back on any
    // touch/swipe, which Flutter's `automatic` strategy would not do for a move.
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTouch;
    // Track the active input device so the focus ring follows it (pointer →
    // hidden, hardware nav → shown). Installed on all platforms (TODO-939).
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointerGlobal);
    HardwareKeyboard.instance.addHandler(_onKey);
    FocusManager.instance.addEarlyKeyEventHandler(_onEarlyKey);
    // Before the first key: [GamepadButton.fromKeyEvent] needs the Android
    // source of each key to tell a controller D-pad from keyboard arrows.
    AndroidKeyEventSource.install();
    _inputRoutesInstalled = true;
  }

  /// Desktop/Apple only: spins up the `gamepads` plugin poller that translates
  /// physical controller frames into the same dispatch path Android's engine
  /// key events use. Android does NOT call this (engine delivers the keys).
  void _startGamepadPoller() {
    if (_poller != null) return;
    _poller = _PluginGamepadPoller(
      processor: GamepadFrameProcessor(
        onButton: _dispatchButton,
        onButtonRelease: _dispatchButtonRelease,
        onLongPress: _dispatchLongPress,
        onStickMove: _dispatchStickMove,
        onStickRelease: _dispatchStickRelease,
        onRightStickScroll: _dispatchRightStickScroll,
      ),
    )..start();
  }

  void dispose() {
    _lookupBadge?.dispose();
    _lookupBadge = null;
    if (ControllerLookupMode.instance.redispatch == _dispatchButtonCore) {
      ControllerLookupMode.instance.redispatch = null;
    }
    if (identical(ControllerLookupMode.instance.shortcutRegistry, registry)) {
      ControllerLookupMode.instance.shortcutRegistry = null;
    }
    _poller?.dispose();
    _poller = null;
    if (_inputRoutesInstalled) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointerGlobal);
      HardwareKeyboard.instance.removeHandler(_onKey);
      FocusManager.instance.removeEarlyKeyEventHandler(_onEarlyKey);
      _inputRoutesInstalled = false;
    }
  }

  BuildContext? get _dispatchContext =>
      FocusManager.instance.primaryFocus?.context ??
      navigatorKey.currentContext;

  /// Routes a discrete button press. D-pad buttons are routed here too so the
  /// reader's registry page-turn bindings (e.g. D-pad-right → page forward)
  /// fire; when unbound in the active scope they fall back to directional focus.
  void _dispatchButton(GamepadButton button) {
    // 手柄重设计 P5：游戏内查词卡片可见时**独占**手柄——命中弹窗动作转发进
    // 卡片 WebView2，未命中也一律吞掉，绝不驱动后台 app 的页面/焦点/返回
    // （游戏本身经原生输入照常收到手柄；这里只管 app 进程的这份轮询）。
    // 不碰焦点高亮策略：app 在后台，别为游戏里的按键点亮 app 的焦点环。
    final DictionaryPopupGamepadHooks? galHooks =
        GalIngameLookupGamepadRoute.current;
    if (galHooks != null) {
      dispatchDictionaryPopupGamepadButton(galHooks, registry, button);
      return;
    }
    // Controller lookup mode / companion panel drive come before any page
    // binding (they hand a tapped L1 / R1 back through [_dispatchButtonCore]).
    if (ControllerLookupMode.instance.onPress(button)) {
      _onGamepadNav();
      return;
    }
    _dispatchButtonCore(button);
  }

  /// 测试入口：把 [button] 当成桌面轮询器的一次按下派发（与 `onButton` 同一条路）。
  @visibleForTesting
  void debugDispatchButton(GamepadButton button) => _dispatchButton(button);

  /// The normal (non-lookup-mode) press path; also replays a tapped L1 / R1.
  void _dispatchButtonCore(GamepadButton button) {
    // TODO-1066：app 外全局查词的手柄触发。
    //
    // 位置刻意在取 `_dispatchContext` **之前**，两个理由缺一不可：
    //   ① 后台可用性——本功能唯一的使用场景就是"用户正在别的程序里看文本"，
    //      那时主窗失焦、`MainWindowFocusGate` 已把整棵焦点树设成不可聚焦，
    //      下面 `Actions.maybeInvoke` 那条路必然落空。这里不碰焦点树。
    //   ② 与键盘同构——键盘那条是 win32 `RegisterHotKey`（OS 级），在 app 内按
    //      也照样抢在页面之前触发。手柄要和它同一语义，就必须同样排在页面
    //      Actions 之前，否则同一个动作在两个通道上行为不一致。
    //
    // 正因为它优先于页面，`globalExternalLookup` 的手柄默认绑定**必须留空**
    // （见 shortcut_defaults）：给任何默认值都等于从页面手里抢走一个按钮。
    if (tryGlobalExternalLookupGamepadButton(registry, button)) return;
    final BuildContext? ctx = _dispatchContext;
    if (ctx == null) return;
    _onGamepadNav();

    final bool handled =
        Actions.maybeInvoke<GamepadButtonIntent>(
          ctx,
          GamepadButtonIntent(button),
        ) ==
        true;
    if (handled) return;

    // 手柄重设计 P2：页面没消费的按钮，弹窗可见时先按 dictionaryPopup scope 解析
    // （词条导航/制卡/发音）。排在页面之后 = 页面专属键永远优先；排在滚动/焦点
    // 兜底之前 = 弹窗可见时 dpad 上下先导航词条，而不是把焦点从弹窗底下移走。
    if (tryDictionaryPopupGamepadButton(registry, button)) return;

    // 页面没消费的按钮交给 app 根兜底，按分派计划 [ShortcutSurface.appRoot] 逐层
    // 解析（返回上一级 → 焦点导航 → 整页滚动 → global 命令），与键盘 wrapper 同一张
    // 表、同一个顺序。某层的执行体让路（没滚动目标、执行面没认领）就问下一层。
    for (final ShortcutAction action in registry.resolveAll(
      ShortcutSurface.appRoot,
      GamepadShortcutInput(button),
    )) {
      if (_runAppRootAction(ctx, action)) return;
    }

    // 未绑定到任何焦点动作时的内建回退（Never break userspace）：A 仍确认、dpad 仍
    // 按物理方向移焦——用户把 dpad 改绑走 / 清空也不会让手柄整个失去导航能力。
    switch (button) {
      case GamepadButton.a:
        Actions.maybeInvoke<ActivateIntent>(ctx, const ActivateIntent());
        return;
      case GamepadButton.dpadUp:
      case GamepadButton.dpadDown:
      case GamepadButton.dpadLeft:
      case GamepadButton.dpadRight:
        gamepadMoveFocusInDirection(ctx, _dpadDirectionOf(button)!);
        return;
      default:
        return;
    }
  }

  /// BUG-3330: a polled button went back up. Only the focused page's
  /// [GamepadButtonReleaseIntent] handler sees it (hold actions); there is no
  /// global fallback for a release. While the in-game lookup card owns the pad,
  /// releases are swallowed like presses.
  void _dispatchButtonRelease(GamepadButton button) {
    if (GalIngameLookupGamepadRoute.current != null) return;
    if (ControllerLookupMode.instance.onRelease(button)) return;
    final BuildContext? ctx = _dispatchContext;
    if (ctx == null) return;
    Actions.maybeInvoke<GamepadButtonReleaseIntent>(
      ctx,
      GamepadButtonReleaseIntent(button),
    );
  }

  /// TODO-700 T6: the LEFT STICK channel. Fixed, generic directional FOCUS
  /// movement only — it NEVER enters the dictionary cursor, looks a word up, or
  /// consults the registry (用户否决「动摇杆自动查词」). The stick just moves the
  /// focus ring like an arrow key; whatever is focused is then activated by a
  /// SEPARATE explicit press (A / the rebindable enter-caret key).
  void _dispatchStickMove(TraversalDirection dir) {
    // P5：游戏内卡片独占期间左摇杆也吞掉——后台 app 的焦点不能被游戏里的
    // 摇杆悄悄挪走。
    if (GalIngameLookupGamepadRoute.current != null) return;
    if (ControllerLookupMode.instance.onStickMove(dir)) {
      _onGamepadNav();
      return;
    }
    final BuildContext? ctx = _dispatchContext;
    if (ctx == null) return;
    _onGamepadNav();
    gamepadMoveFocusInDirection(ctx, dir);
  }

  /// The left stick's held direction ended: controller lookup mode looks up
  /// once after a held push. Focus navigation needs no release.
  void _dispatchStickRelease() {
    if (GalIngameLookupGamepadRoute.current != null) return;
    ControllerLookupMode.instance.onStickRelease();
  }

  /// 每 tick 满偏时滚动的 CSS 像素（60ms 一 tick ≈ 满偏 400px/s，半偏减半）。
  static const double _kRightStickScrollPxPerTick = 24;

  /// 手柄重设计 P2：右摇杆连续滚动**可见查词弹窗**的内容。无弹窗时不做事——
  /// 页面滚动已有 LB/RB 整页滚（globalScrollPage*）与左摇杆焦点滚动兜底，右摇杆
  /// 现阶段专职弹窗，避免同一根摇杆在不同页面语义漂移。
  void _dispatchRightStickScroll(double dyNorm) {
    if (ControllerLookupMode.instance.onRightStick(
      dyNorm * _kRightStickScrollPxPerTick,
    )) {
      return;
    }
    // P5：游戏内卡片可见时右摇杆滚动卡片内容（独占路由优先）。
    final DictionaryPopupGamepadHooks? hooks =
        GalIngameLookupGamepadRoute.current ??
        DictionaryPopupGamepadRegistry.current;
    if (hooks == null) return;
    unawaited(hooks.scrollBy(dyNorm * _kRightStickScrollPxPerTick));
  }

  /// app 根兜底层的一个动作在手柄通道上的执行体；返回是否真的执行了（false = 让
  /// 下一层接着解析）。
  ///
  ///   · 返回上一级（TODO-700 T1：不裸判 B，用户改绑后照样生效）→ 先关查词浮层的
  ///     菜单（BUG-2953），否则 [NavigatorState.maybePop]；
  ///   · 焦点导航（TODO-700 T6 + 反馈 bjPjRHsaUy，**任何**按钮都能绑）→ 移焦 /
  ///     ActivateIntent；
  ///   · 整页滚动（默认 LB/RB）→ 三通道共用的 [executePageScroll]。目标解析在
  ///     [FushiFocusScroll.resolveActivePageScrollable]：纯展示页（统计 / 日志）的焦点
  ///     停在页面 scaffold 的 PrimaryScrollController **之上**，那里兜底找当前路由
  ///     子树的第一个纵向 Scrollable；
  ///   · 其余 global 命令（全屏 / AI 助手 / 待发卡片）→ app 根注入的
  ///     [runGlobalCommand]，与键盘 / Android 手柄键事件同一个执行面。
  bool _runAppRootAction(BuildContext context, ShortcutAction action) {
    if (action == ShortcutAction.globalBack) {
      if (LookupOverlayNavigator.popActiveMenu()) return true;
      navigatorKey.currentState?.maybePop();
      return true;
    }
    final TraversalDirection? focusDirection = focusNavigationDirectionOf(
      action,
    );
    if (focusDirection != null) {
      gamepadMoveFocusInDirection(context, focusDirection);
      return true;
    }
    if (action == ShortcutAction.focusActivate) {
      Actions.maybeInvoke<ActivateIntent>(context, const ActivateIntent());
      return true;
    }
    final PageScrollRequest? request = pageScrollRequestFor(action);
    if (request != null) {
      return executePageScroll(
        request,
        focusContext: context,
        navigator: navigatorKey.currentState,
      );
    }
    return runGlobalCommand?.call(action) ?? false;
  }

  /// Routes a long-press (A held past the threshold) to the focused widget as a
  /// [GamepadLongPressIntent] — the gamepad equivalent of a mouse long-press.
  /// A widget that supports long-press maps the intent to the same callback its
  /// `onLongPress` uses; if nothing handles it, the long-press is a no-op.
  void _dispatchLongPress(GamepadButton button) {
    // P5：游戏内卡片独占期间长按也吞掉（后台 app 的长按语义不该被游戏触发）。
    if (GalIngameLookupGamepadRoute.current != null) return;
    // A held past the long-press threshold is still "A" for lookup mode /
    // panel drive (the press edge already went there).
    if (ControllerLookupMode.instance.swallowsRepeat(button)) return;
    final BuildContext? ctx = _dispatchContext;
    if (ctx == null) return;
    _onGamepadNav();
    final bool handled =
        Actions.maybeInvoke<GamepadLongPressIntent>(
          ctx,
          GamepadLongPressIntent(button),
        ) ==
        true;
    // The focused widget has no long-press: a hold should still do what a tap
    // does (otherwise holding A too long silently does nothing). Fall back to
    // activate so e.g. a dropdown entry is still selected on a long hold.
    if (!handled && button == GamepadButton.a) {
      Actions.maybeInvoke<ActivateIntent>(ctx, const ActivateIntent());
    }
  }

  // The focus ring follows the ACTIVE input device: hardware navigation
  // (gamepad / physical keyboard) shows it (alwaysTraditional); a pointer
  // (mouse / touch / trackpad) hides it (alwaysTouch). A polled gamepad emits no
  // FocusManager events, so the `automatic` strategy can't react to it — hence
  // we drive the strategy explicitly from each source. This is why a global
  // pointer route + a key handler are installed (on ALL platforms incl. Android,
  // TODO-939): clicking/tapping/swiping should NOT leave a focus ring behind
  // ("点击正常使用不需要焦点"), while keyboard / gamepad navigation should.
  void _setHighlightForHardwareNav() {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  }

  /// 手柄按键 / 摇杆 / 长按进入 app 派发：点亮焦点环并发出 [gamepadInputActivity]。
  void _onGamepadNav() {
    _setHighlightForHardwareNav();
    gamepadInputActivity.value++;
  }

  void _onPointerGlobal(PointerEvent event) {
    // Any pointer (mouse/touch/trackpad) is a "pointing" device — no focus ring.
    // Hover/move included so a mouse move after gamepad nav hides the ring.
    if (event is PointerDownEvent ||
        event is PointerHoverEvent ||
        event is PointerMoveEvent ||
        event is PointerPanZoomStartEvent) {
      // TODO-1113 P3: when focus navigation is enabled, a mouse DOWN carries
      // directional focus to the clicked target (FushiFocusTarget), so the ring
      // must stay lit on that press to show where focus landed. Hover/move/pan
      // still hide it (a mouse merely passing over must not keep a ring — 保守
      // 方案 b: no ring flicker for pure-mouse users). Everything else, and when
      // focus navigation is off, keeps the old unconditional touch behaviour.
      if (event is PointerDownEvent &&
          (focusNavigationEnabled?.call() ?? false)) {
        return;
      }
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTouch;
    }
  }

  /// Runs before the focus tree. A `HardwareKeyboard` handler cannot stop the
  /// focus tree (Flutter still dispatches the key to it), so controller lookup
  /// mode / companion panel drive intercept Android's controller keys here,
  /// exactly like the desktop poller path in [_dispatchButton].
  KeyEventResult _onEarlyKey(KeyEvent event) =>
      interceptNativeControllerLookupKey(
        event,
        ControllerLookupMode.instance,
        onConsumed: _onGamepadNav,
      )
      ? KeyEventResult.handled
      : KeyEventResult.ignored;

  bool _onKey(KeyEvent event) {
    // Only ACTUAL focus navigation (arrow keys / Tab) should light the ring.
    // Typing a letter, Esc, a shortcut, or any release edge previously flipped
    // the strategy to alwaysTraditional, leaving a residual ring on the default
    // build (BUG-398). Never consume the event either way.
    if (!gamepadKeyDrivesFocusRing(event)) return false;
    // An arrow the focused text field consumes for its caret is editing, not
    // focus traversal — keep touch mode so the caret edit does not light a ring.
    if (_arrowEditsTextCaret(event)) return false;
    _setHighlightForHardwareNav();
    return false;
  }

  /// Drops the focus ring back to touch mode. Called when the screen changes
  /// (route push/pop or home-tab switch) so a ring lit by keyboard/gamepad
  /// navigation on one surface is not carried onto the next one (BUG-398). Safe
  /// to call unconditionally: [start] also seeds [FocusHighlightStrategy.alwaysTouch]
  /// on every platform (TODO-939), so this just re-asserts it. On Android, with
  /// the explicit strategy now owned by this service, the reset is no longer
  /// immediately clobbered by `automatic` on the next input — it actually holds.
  void resetHighlightForScreenSwitch() {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTouch;
  }

  static TraversalDirection? _dpadDirectionOf(GamepadButton button) {
    switch (button) {
      case GamepadButton.dpadUp:
        return TraversalDirection.up;
      case GamepadButton.dpadDown:
        return TraversalDirection.down;
      case GamepadButton.dpadLeft:
        return TraversalDirection.left;
      case GamepadButton.dpadRight:
        return TraversalDirection.right;
      default:
        return null;
    }
  }
}

/// Whether [event] is a keyboard event that should ARM the visible focus ring
/// (switch the highlight strategy to traditional). Only true focus navigation
/// qualifies: an arrow key on its move edge ([KeyDownEvent]/[KeyRepeatEvent]) or
/// Tab on its press edge. A plain letter, Escape, a shortcut combo, or any
/// release edge ([KeyUpEvent]) returns false — those are not focus traversal and
/// must not light the ring (BUG-398: the ring previously appeared on the first
/// keystroke and lingered).
///
/// This is the single arbiter so the gamepad service and its tests agree on
/// exactly which keys reveal the ring; the text-field caret carve-out is applied
/// by the caller (an arrow the caret consumes is editing, not navigation).
@visibleForTesting
bool gamepadKeyDrivesFocusRing(KeyEvent event) {
  if (arrowFocusMoveDirection(event) != null) return true;
  return event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.tab;
}

/// Whether [event] is an arrow key the currently-focused text field consumes for
/// its caret rather than focus traversal. Mirrors global_navigation's caret rule:
/// horizontal arrows always drive the caret; vertical arrows drive it only in a
/// multi-line field. No focused field → false (the arrow is pure navigation).
bool _arrowEditsTextCaret(KeyEvent event) {
  final TraversalDirection? dir = arrowFocusMoveDirection(event);
  if (dir == null) return false; // Tab / non-arrow: never a caret edit.
  final EditableText? editable = focusedEditableText();
  if (editable == null) return false;
  if (dir == TraversalDirection.left || dir == TraversalDirection.right) {
    return true;
  }
  final int? maxLines = editable.maxLines;
  return maxLines == null || maxLines > 1; // null = unbounded = multi-line
}

/// A [NavigatorObserver] that resets the focus highlight to touch mode on every
/// route push/pop/replace. Wired into [MaterialApp.navigatorObservers] so a
/// focus ring lit by keyboard/gamepad navigation on one page does not get
/// carried onto a freshly-entered page (BUG-398). The reset is a plain callback
/// (typically `GamepadService.resetHighlightForScreenSwitch`) so the observer
/// stays decoupled from the service and is unit-testable on its own.
class HighlightResetNavigatorObserver extends NavigatorObserver {
  HighlightResetNavigatorObserver(this._onScreenSwitch);

  final VoidCallback _onScreenSwitch;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _onScreenSwitch();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _onScreenSwitch();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _onScreenSwitch();
  }
}

/// Maps a [TraversalDirection] to the [AxisDirection] of the scroll it would
/// drive, so edge-takeover scrolling only fires on the matching axis (a
/// left/right press never scrolls a vertical list, and vice versa).
AxisDirection axisDirectionFromTraversal(TraversalDirection direction) {
  switch (direction) {
    case TraversalDirection.up:
      return AxisDirection.up;
    case TraversalDirection.down:
      return AxisDirection.down;
    case TraversalDirection.left:
      return AxisDirection.left;
    case TraversalDirection.right:
      return AxisDirection.right;
  }
}

/// Maps a keyboard arrow key to the [TraversalDirection] it drives for focus
/// navigation; any non-arrow key returns null. Shared by the home page handler
/// and the app-wide [wrapWithGlobalNavigation] handler so both read arrows the
/// same way.
TraversalDirection? arrowTraversalDirection(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.arrowUp) return TraversalDirection.up;
  if (key == LogicalKeyboardKey.arrowDown) return TraversalDirection.down;
  if (key == LogicalKeyboardKey.arrowLeft) return TraversalDirection.left;
  if (key == LogicalKeyboardKey.arrowRight) return TraversalDirection.right;
  return null;
}

/// Whether [event] is a keyboard event that should drive a single step of
/// directional FOCUS movement — i.e. an arrow key on its press edge
/// ([KeyDownEvent]) OR an OS auto-repeat ([KeyRepeatEvent]).
///
/// Holding an arrow key makes the OS emit one [KeyDownEvent] followed by a
/// stream of [KeyRepeatEvent]s until release; treating BOTH as a move keeps
/// focus advancing continuously while held instead of one step per discrete
/// press (“一个字一个字按过去还是太吃手指”). [KeyUpEvent] is excluded so release
/// does not move. Returns the [TraversalDirection] for the key, or null when the
/// event/key should not move focus (non-arrow key, or a [KeyUpEvent]).
///
/// Both [event] type and the arrow→direction mapping are centralized here so the
/// home page handler and the app-wide wrapper agree on exactly which keyboard
/// events continuously move focus — the move itself stays the caller's
/// [gamepadMoveFocusInDirection], so KeyDown and KeyRepeat share one geometry/
/// reading-order path (the framework's bare DirectionalFocusAction does NOT
/// carry Fushi's reading-order fallback, so relying on it for repeats would
/// dead-end at row/panel edges where the press edge advanced fine).
TraversalDirection? arrowFocusMoveDirection(KeyEvent event) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) return null;
  return arrowTraversalDirection(event.logicalKey);
}

/// The [EditableText] that currently holds focus, or null when no text field is
/// focused. Lets callers decide per-direction whether an arrow key should drive
/// the text caret or move focus (single-line fields don't use up/down).
///
/// [EditableText] owns its focus through an inner `Focus(debugLabel:
/// 'EditableText')`, so the primary focus node's own `context.widget` is that
/// `Focus`, NOT the [EditableText] — a bare `is EditableText` check would always
/// miss. The [EditableText] is that Focus's ancestor element, so we look it up.
EditableText? focusedEditableText() {
  final BuildContext? c = FocusManager.instance.primaryFocus?.context;
  if (c == null) return null;
  if (c.widget is EditableText) return c.widget as EditableText;
  return c.findAncestorWidgetOfExactType<EditableText>();
}

/// Moves keyboard/gamepad focus one step in [direction] from the focus tree
/// rooted at [context]. Used by the gamepad service (and unit-tested directly).
///
/// Strategy — predictable, never a random jump:
///  * Nothing usefully focused → bootstrap onto the first focusable in the
///    scope, so the first directional press lands somewhere visible.
///  * A control is focused → move geometrically in [direction]; if there is no
///    focusable that way (e.g. moving down off an app-bar with no control
///    directly beneath it) fall back to reading-order traversal so the user can
///    still progress: down/right = next, up/left = previous.
///
///
/// With a Fushi focus root the controller is the ONLY engine: its candidate
/// set covers registered targets and native focusables of the current focus
/// scope alike, so when it finds nothing in [direction] the press only gets the
/// edge-scroll takeover below and otherwise stops at the edge. There is no
/// reading-order slide, so a shelf edge can escape to the side rail or top bar
/// without sliding sideways through shelf items.
///
/// Returns whether focus actually changed.
bool gamepadMoveFocusInDirection(
  BuildContext context,
  TraversalDirection direction,
) {
  final FushiFocusController? controller = FushiFocusRoot.maybeControllerOf(
    context,
  );
  if (controller != null) {
    if (controller.move(fushiFocusDirectionFromTraversal(direction))) {
      return true;
    }
    // No target in this direction: take over and scroll the focused control's
    // nearest scrollable by a screen-fraction, so a long list/page does not
    // dead-end at its last focusable. Axis-matched so a left/right press never
    // scrolls a vertical list. At the scroll extent this returns false — i.e.
    // it simply stops at the edge.
    final BuildContext? focusContext =
        controller.activeContext ?? FocusManager.instance.primaryFocus?.context;
    if (controller.activeIsOnlyFocusableInNearestScrollable &&
        focusContext != null &&
        FushiFocusScroll.scrollByViewportFraction(
          focusContext,
          axisDirectionFromTraversal(direction),
          FushiFocusScroll.signedFractionFor(direction, 0.8),
        )) {
      return true;
    }
    // 手柄焦点重写：控制器的候选集已经包含当前作用域里的原生控件，它说「该方向
    // 没有目标」就是没有。旧实现在这里再跑一遍框架 focusInDirection——第二套
    // 引擎会落到控制器刻意排除的节点上（整页 key sink、受管复合控件的内部节点），
    // 同一次按键两套引擎结论不一致正是「焦点乱跳」的来源。
    return false;
  }

  return _movePrimaryFocusInDirection(
    context,
    direction,
    allowReadingOrderFallback: true,
  );
}

/// 键盘 ↑/↓ 的「先移焦、无目标才让给滚动」仲裁——与 D-pad 边缘接管同一套判据，
/// 返回 true = 焦点引擎接管了这次按键（焦点已移动 / 已 bootstrap 到首个目标），
/// 调用方不得再滚动；false = 该方向没有焦点目标，按键归页面滚动。
///
///   · 焦点导航开启（有 [FushiFocusRoot] 控制器）且本页登记了受管目标：走与 D-pad
///     完全相同的 [gamepadMoveFocusInDirection]（几何目标 → 阅读顺序 → 「列表内
///     只有自己可聚焦」时的边缘接管）。零受管目标时**不能**调 `move()`：它会经
///     ensureFocus 把持焦的页面 sink 踢到 app 级兜底节点（见
///     [FushiFocusController.hasFocusableTargets]），而焦点仍可能停在一个未登记的
///     原生控件上（可滚对话框里的 RadioListTile），那要落到下面的原生判据去移焦。
///   · 焦点导航关闭（默认安装）或本页零受管目标：没有引擎做 bootstrap，也**不该**有——用户裁定
///     关闭时 Tab 不遍历焦点，方向键同理不该从空焦点凭空跳到首个控件（那会把
///     「按 ↓ 想滚页」变成「焦点跳走 + 页面被 ensureVisible 甩到别处」）。只有焦点
///     已经停在一个真实控件上（非 scope / 非 skipTraversal / 可聚焦）且该方向真有
///     几何目标时，才由框架同款的 [FocusNode.focusInDirection] 移焦。
///
/// 文本框聚焦的情形由调用方先用 [focusedEditableText] 排除，这里不重复判。
bool arrowKeyClaimedByFocus(
  BuildContext context,
  TraversalDirection direction,
) {
  final FushiFocusController? controller = FushiFocusRoot.maybeControllerOf(
    context,
    listen: false,
  );
  if (controller != null && controller.hasFocusableTargets) {
    return gamepadMoveFocusInDirection(context, direction);
  }
  final FocusNode? origin = directionalFocusOrigin();
  return origin != null && origin.focusInDirection(direction);
}

/// 当前主焦点若是一个能作为方向移焦起点的真实控件就返回它；null、scope、不可
/// 聚焦、skip-traversal 的整页键事件 sink（从它的全屏矩形出发「往某个方向」没有
/// 意义）都返回 null。[_movePrimaryFocusInDirection] 的 bootstrap 判据与此同一份。
FocusNode? directionalFocusOrigin() {
  final FocusNode? primary = FocusManager.instance.primaryFocus;
  if (primary == null ||
      primary is FocusScopeNode ||
      !primary.canRequestFocus ||
      primary.skipTraversal) {
    return null;
  }
  return primary;
}

bool _movePrimaryFocusInDirection(
  BuildContext context,
  TraversalDirection direction, {
  required bool allowReadingOrderFallback,
}) {
  // Bootstrap when nothing is usefully focused: null, a scope, a non-focusable
  // node, or a skip-traversal wrapper (e.g. a full-page key-event sink — moving
  // "in a direction" from its whole-screen rect is meaningless, so jump to the
  // first real control instead).
  final FocusNode? primary = directionalFocusOrigin();
  if (primary == null) {
    return allowReadingOrderFallback && FocusScope.of(context).nextFocus();
  }
  if (primary.focusInDirection(direction)) return true;
  if (!allowReadingOrderFallback) return false;
  switch (direction) {
    case TraversalDirection.down:
    case TraversalDirection.right:
      return primary.nextFocus();
    case TraversalDirection.up:
    case TraversalDirection.left:
      return primary.previousFocus();
  }
}

/// Pure, platform-free normalization of controller frames into Fushi
/// [GamepadButton] presses and a single repeating directional signal.
///
/// Frames use the [GamepadFrameBits] bitmask layout. Separated from the I/O so
/// the edge-detection, analog-stick dead-zone/hysteresis and auto-repeat logic
/// can be unit-tested by feeding synthetic frames with controlled timestamps.
class GamepadFrameProcessor {
  GamepadFrameProcessor({
    required this.onButton,
    this.onButtonRelease,
    this.onLongPress,
    this.onStickMove,
    this.onStickRelease,
    this.onRightStickScroll,
  });

  /// The left stick's held direction ended (back to centre, or switched to
  /// another direction — the new direction then arrives on [onStickMove]).
  /// Controller lookup mode looks up once here after a held push ("look up
  /// when the cursor stops"). Null = not reported.
  final VoidCallback? onStickRelease;

  /// 手柄重设计 P2：右摇杆的**连续滚动**通道。每个采样 tick（60ms）在死区外都
  /// 发一次归一化纵向偏移（-1..1，**向下为正**——插件轴 +Y=上，滚动语义相反，
  /// 这里翻好号），消费方按偏移量滚动查词弹窗内容。与左摇杆（焦点导航）刻意
  /// 分开：左手移焦点、右手滚内容，互不抢通道。Null（未接线/单元测试）= no-op。
  final void Function(double dyNorm)? onRightStickScroll;

  /// 右摇杆滚动死区（约 24% 满偏）：比左摇杆的方向滞回门槛（stickEnter）低——
  /// 滚动是连续量不怕抖动误触发，门槛太高反而丢慢速微调。
  static const int rightStickDeadZone = 8000;

  /// Emits a discrete [GamepadButton] press. TODO-700 T6: the D-pad emits here
  /// (dpad* buttons, routed through the shortcut registry as bindable triggers);
  /// the LEFT STICK no longer feeds this channel — it goes to [onStickMove]
  /// instead, so a controller has TWO independent directional channels (stick =
  /// focus-only navigation, d-pad = bindable).
  final void Function(GamepadButton button) onButton;

  /// BUG-3330: emits the RELEASE edge of a discrete button, a trigger, or the
  /// held D-pad direction, so a page can implement hold-to-act (the video page's
  /// 按住临时倍速). Always follows the matching [onButton] press. For A in
  /// long-press mode the tap is itself decided on release, so its release edge is
  /// emitted right after that tap (a hold-to-act on A therefore cannot hold on
  /// desktop — A's hold is the long-press). D-pad auto-repeat presses in between
  /// are ordinary [onButton] presses. Null = releases are not reported.
  final void Function(GamepadButton button)? onButtonRelease;

  /// TODO-700 T6: the LEFT STICK's directional channel — fixed, generic FOCUS
  /// movement only (never the dictionary lookup / caret entry / registry). Null
  /// (e.g. in pure frame-processor unit tests) makes the stick a no-op rather
  /// than falling back to [onButton]. Carries the SAME dead-zone hysteresis +
  /// held-direction auto-repeat as the d-pad (TODO-699 feel preserved), just on
  /// its own held state and emitting a [TraversalDirection] instead of a button.
  final void Function(TraversalDirection dir)? onStickMove;

  /// Emits a long-press of [button] (currently only A). To mirror a mouse's
  /// tap-vs-long-press, A is decided on RELEASE: a release before [longPressMs]
  /// emits [onButton] (activate); holding past [longPressMs] emits [onLongPress]
  /// once and suppresses the activate. Null = long-press unsupported.
  final void Function(GamepadButton button)? onLongPress;

  static const int repeatDelayMs = 450;
  static const int repeatIntervalMs = 110;

  /// Hold threshold that turns A into a long-press (matches mouse long-press).
  static const int longPressMs = 500;

  // Left-stick activation uses hysteresis to avoid jitter at the boundary.
  static const int stickEnter = 18000;
  static const int stickExit = 12000;

  // Discrete (edge-detected) buttons, keyed by their frame bitmask. D-pad is
  // intentionally excluded — it drives the repeating directional channel.
  static const Map<int, GamepadButton> buttonBits = <int, GamepadButton>{
    GamepadFrameBits.a: GamepadButton.a,
    GamepadFrameBits.b: GamepadButton.b,
    GamepadFrameBits.x: GamepadButton.x,
    GamepadFrameBits.y: GamepadButton.y,
    GamepadFrameBits.leftShoulder: GamepadButton.lb,
    GamepadFrameBits.rightShoulder: GamepadButton.rb,
    GamepadFrameBits.start: GamepadButton.start,
    GamepadFrameBits.back: GamepadButton.select,
    GamepadFrameBits.leftThumb: GamepadButton.thumbLeft,
    GamepadFrameBits.rightThumb: GamepadButton.thumbRight,
  };

  int _prevButtons = 0;
  bool _prevLeftTrigger = false;
  bool _prevRightTrigger = false;

  // A-button hold state (only used when [onLongPress] is set). _aDownMs is the
  // frame timestamp A went down (0 = up); _aLongFired guards one long-press per
  // hold and suppresses the release-activate.
  int _aDownMs = 0;
  bool _aLongFired = false;

  // Hysteretic stick direction (null = stick centred).
  TraversalDirection? _stickDir;

  // Right-stick horizontal virtual key currently held (null = none).
  GamepadButton? _rightStickKey;

  // Repeating directional channel state — D-pad.
  TraversalDirection? _heldDir;
  int _heldSinceMs = 0;
  int _lastRepeatMs = 0;

  // Repeating directional channel state — LEFT STICK (independent of the D-pad
  // so each has its own auto-repeat clock; TODO-700 T6 channel split).
  TraversalDirection? _heldStickDir;
  int _heldStickSinceMs = 0;
  int _lastStickRepeatMs = 0;

  /// Clears all transient state — call when the controller disconnects or the
  /// active controller changes, so a stale bitmask can't fire spurious edges.
  void reset() {
    // BUG-3330: a controller that vanishes mid-hold never sends its up edges;
    // release whatever was held so a hold-to-act cannot get stuck engaged.
    final void Function(GamepadButton button)? release = onButtonRelease;
    if (release != null) {
      for (final MapEntry<int, GamepadButton> entry in buttonBits.entries) {
        if ((_prevButtons & entry.key) != 0) release(entry.value);
      }
      if (_prevLeftTrigger) release(GamepadButton.lt);
      if (_prevRightTrigger) release(GamepadButton.rt);
      final TraversalDirection? held = _heldDir;
      if (held != null) release(dpadButtonFor(held));
      final GamepadButton? rsKey = _rightStickKey;
      if (rsKey != null) release(rsKey);
    }
    if (_heldStickDir != null) onStickRelease?.call();
    _prevButtons = 0;
    _prevLeftTrigger = false;
    _prevRightTrigger = false;
    _aDownMs = 0;
    _aLongFired = false;
    _stickDir = null;
    _rightStickKey = null;
    _heldDir = null;
    _heldStickDir = null;
  }

  void processFrame({
    required int buttons,
    required int leftTrigger,
    required int rightTrigger,
    required int stickX,
    required int stickY,
    required int nowMs,
    int rightStickX = 0,
    int rightStickY = 0,
  }) {
    // Edge-detected discrete buttons. A is handled separately below when
    // long-press is supported (decided on release), so skip it here to avoid a
    // double-fire.
    for (final MapEntry<int, GamepadButton> entry in buttonBits.entries) {
      if (onLongPress != null && entry.value == GamepadButton.a) continue;
      final int mask = entry.key;
      final bool down = (buttons & mask) != 0;
      final bool wasDown = (_prevButtons & mask) != 0;
      if (down && !wasDown) onButton(entry.value);
      if (!down && wasDown) onButtonRelease?.call(entry.value);
    }

    // A: mirror a mouse's tap-vs-long-press. Decide on RELEASE — a release
    // before [longPressMs] is an activate (onButton A); holding past it emits
    // one long-press (onLongPress A) and suppresses the activate. Skipped
    // entirely when long-press is unsupported (A then fired on the press edge
    // by the loop above).
    if (onLongPress != null) {
      final bool aDown = (buttons & GamepadFrameBits.a) != 0;
      final bool aWas = (_prevButtons & GamepadFrameBits.a) != 0;
      if (aDown && !aWas) {
        _aDownMs = nowMs;
        _aLongFired = false;
      } else if (aDown && aWas) {
        if (!_aLongFired && nowMs - _aDownMs >= longPressMs) {
          _aLongFired = true;
          onLongPress!(GamepadButton.a);
        }
      } else if (!aDown && aWas) {
        if (!_aLongFired) onButton(GamepadButton.a);
        onButtonRelease?.call(GamepadButton.a);
        _aDownMs = 0;
      }
    }

    // Triggers behave as digital buttons past the standard threshold.
    final bool lt = leftTrigger > GamepadFrameBits.triggerThreshold;
    if (lt && !_prevLeftTrigger) onButton(GamepadButton.lt);
    if (!lt && _prevLeftTrigger) onButtonRelease?.call(GamepadButton.lt);
    _prevLeftTrigger = lt;
    final bool rt = rightTrigger > GamepadFrameBits.triggerThreshold;
    if (rt && !_prevRightTrigger) onButton(GamepadButton.rt);
    if (!rt && _prevRightTrigger) onButtonRelease?.call(GamepadButton.rt);
    _prevRightTrigger = rt;

    _prevButtons = buttons;

    // TODO-700 T6: TWO independent directional channels.
    //  * D-pad → onButton(dpad*) (bindable triggers via the registry).
    //  * Left stick → onStickMove(dir) (fixed focus navigation; never the
    //    registry / lookup). The D-pad still wins over the stick for the D-pad
    //    channel; the stick channel reads independently so pushing the stick
    //    keeps moving focus even while no D-pad is held. Both carry the SAME
    //    hysteresis + held-direction auto-repeat (TODO-699 feel preserved).
    final TraversalDirection? dpadDir = _dpadDirection(buttons);
    final TraversalDirection? previousDpadDir = _heldDir;
    if (previousDpadDir != null && previousDpadDir != dpadDir) {
      // The held direction ended (released, or switched to another direction):
      // report its release before the new direction's press.
      onButtonRelease?.call(dpadButtonFor(previousDpadDir));
    }
    if (dpadDir != null) {
      _updateHeldDirection(dpadDir, nowMs: nowMs);
    } else {
      _heldDir = null;
    }

    final TraversalDirection? stickDir = _readStickDirection(stickX, stickY);
    final TraversalDirection? previousStickDir = _heldStickDir;
    if (previousStickDir != null && previousStickDir != stickDir) {
      // The held stick direction ended (centred, or switched): report it
      // before the new direction's first step.
      _heldStickDir = null;
      onStickRelease?.call();
    }
    if (stickDir != null) {
      _updateHeldStickDirection(stickDir, nowMs: nowMs);
    } else {
      _heldStickDir = null;
    }

    // 右摇杆横轴 → 虚拟键 RS← / RS→（2026-11-22 手柄查词统一）：带滞回的边沿
    // 检测，只出 press / release，不自动重复（按住的连发由消费方——查词模式——
    // 自己跑）。纵轴照旧是下面的连续滚动。
    _updateRightStickKey(rightStickX, rightStickY);

    // 右摇杆连续滚动（P2）：无边沿检测、无自动重复——它是速度量，每 tick 在死区
    // 外都发（只采纵轴；横轴走上面的虚拟键）。
    final void Function(double dyNorm)? scrollEmit = onRightStickScroll;
    if (scrollEmit != null && rightStickY.abs() > rightStickDeadZone) {
      scrollEmit(-rightStickY / GamepadFrameBits.axisMax);
    }
  }

  /// Right-stick horizontal → [GamepadButton.rightStickLeft] /
  /// [GamepadButton.rightStickRight] press / release edges, with the same
  /// [stickEnter] / [stickExit] hysteresis as the left stick. Enters only when
  /// the horizontal component dominates (a mostly-vertical push is the scroll
  /// channel, not a key); once held, only dropping below [stickExit] or
  /// flipping sides releases it.
  void _updateRightStickKey(int rx, int ry) {
    final GamepadButton? held = _rightStickKey;
    GamepadButton? next = held;
    if (held == null) {
      if (rx.abs() >= stickEnter && rx.abs() > ry.abs()) {
        next = rx > 0
            ? GamepadButton.rightStickRight
            : GamepadButton.rightStickLeft;
      }
    } else {
      final bool heldRight = held == GamepadButton.rightStickRight;
      final int along = heldRight ? rx : -rx;
      if (along < stickExit) {
        next = null;
        if (rx.abs() >= stickEnter && rx.abs() > ry.abs()) {
          next = rx > 0
              ? GamepadButton.rightStickRight
              : GamepadButton.rightStickLeft;
        }
      }
    }
    if (next == held) return;
    if (held != null) onButtonRelease?.call(held);
    _rightStickKey = next;
    if (next != null) onButton(next);
  }

  TraversalDirection? _dpadDirection(int buttons) {
    if ((buttons & GamepadFrameBits.dpadUp) != 0) return TraversalDirection.up;
    if ((buttons & GamepadFrameBits.dpadDown) != 0) {
      return TraversalDirection.down;
    }
    if ((buttons & GamepadFrameBits.dpadLeft) != 0) {
      return TraversalDirection.left;
    }
    if ((buttons & GamepadFrameBits.dpadRight) != 0) {
      return TraversalDirection.right;
    }
    return null;
  }

  /// Hysteretic left-stick → direction. Up is +Y.
  TraversalDirection? _readStickDirection(int lx, int ly) {
    final int ax = lx.abs();
    final int ay = ly.abs();
    final int mag = ax > ay ? ax : ay;
    if (_stickDir == null) {
      if (mag < stickEnter) return null;
    } else {
      if (mag < stickExit) {
        _stickDir = null;
        return null;
      }
    }
    if (ax > ay) {
      _stickDir = lx > 0 ? TraversalDirection.right : TraversalDirection.left;
    } else {
      _stickDir = ly > 0 ? TraversalDirection.up : TraversalDirection.down;
    }
    return _stickDir;
  }

  void _updateHeldDirection(TraversalDirection dir, {required int nowMs}) {
    if (_heldDir != dir) {
      _heldDir = dir;
      _heldSinceMs = nowMs;
      _lastRepeatMs = nowMs;
      onButton(dpadButtonFor(dir));
      return;
    }
    if (nowMs - _heldSinceMs >= repeatDelayMs &&
        nowMs - _lastRepeatMs >= repeatIntervalMs) {
      _lastRepeatMs = nowMs;
      onButton(dpadButtonFor(dir));
    }
  }

  /// Left-stick held-direction auto-repeat — same timing as [_updateHeldDirection]
  /// but on its own clock and emitting a [TraversalDirection] to [onStickMove]
  /// (focus-only) instead of a d-pad button. Null [onStickMove] makes it a no-op
  /// (the stick channel is unwired, e.g. in frame-processor unit tests).
  void _updateHeldStickDirection(TraversalDirection dir, {required int nowMs}) {
    final void Function(TraversalDirection dir)? emit = onStickMove;
    if (emit == null) return;
    if (_heldStickDir != dir) {
      _heldStickDir = dir;
      _heldStickSinceMs = nowMs;
      _lastStickRepeatMs = nowMs;
      emit(dir);
      return;
    }
    if (nowMs - _heldStickSinceMs >= repeatDelayMs &&
        nowMs - _lastStickRepeatMs >= repeatIntervalMs) {
      _lastStickRepeatMs = nowMs;
      emit(dir);
    }
  }

  static GamepadButton dpadButtonFor(TraversalDirection dir) {
    switch (dir) {
      case TraversalDirection.up:
        return GamepadButton.dpadUp;
      case TraversalDirection.down:
        return GamepadButton.dpadDown;
      case TraversalDirection.left:
        return GamepadButton.dpadLeft;
      case TraversalDirection.right:
        return GamepadButton.dpadRight;
    }
  }
}

/// Mutable controller "frame" state, folded from `gamepads` normalized events.
///
/// Pure + unit-testable (no plugin/stream/timer): maps the plugin's normalized
/// buttons/axes into the [GamepadFrameBits] bitmask + stick/trigger values that
/// [GamepadFrameProcessor] consumes. Buttons set/clear a bit on press/release;
/// the stick and triggers are scaled into the frame's integer ranges.
class GamepadFrameState {
  int buttons = 0; // frame bitmask, rebuilt from button down/up events
  int leftTrigger = 0; // 0..GamepadFrameBits.triggerMax
  int rightTrigger = 0;
  int stickX = 0; // -axisMax..axisMax
  int stickY = 0;
  int rightStickX = 0; // -axisMax..axisMax（P2：右摇杆滚动通道）
  int rightStickY = 0;

  // Normalized gamepads button -> frame bitmask (only the directional/face/
  // shoulder/thumb/menu buttons the processor understands; home/touchpad are
  // ignored, triggers are handled as analog axes below).
  static const Map<gp.GamepadButton, int> _bitFor = <gp.GamepadButton, int>{
    gp.GamepadButton.a: GamepadFrameBits.a,
    gp.GamepadButton.b: GamepadFrameBits.b,
    gp.GamepadButton.x: GamepadFrameBits.x,
    gp.GamepadButton.y: GamepadFrameBits.y,
    gp.GamepadButton.leftBumper: GamepadFrameBits.leftShoulder,
    gp.GamepadButton.rightBumper: GamepadFrameBits.rightShoulder,
    gp.GamepadButton.back: GamepadFrameBits.back,
    gp.GamepadButton.start: GamepadFrameBits.start,
    gp.GamepadButton.leftStick: GamepadFrameBits.leftThumb,
    gp.GamepadButton.rightStick: GamepadFrameBits.rightThumb,
    gp.GamepadButton.dpadUp: GamepadFrameBits.dpadUp,
    gp.GamepadButton.dpadDown: GamepadFrameBits.dpadDown,
    gp.GamepadButton.dpadLeft: GamepadFrameBits.dpadLeft,
    gp.GamepadButton.dpadRight: GamepadFrameBits.dpadRight,
  };

  void applyButton(gp.GamepadButton button, double value) {
    final int? bit = _bitFor[button];
    if (bit != null) {
      if (value >= 0.5) {
        buttons |= bit;
      } else {
        buttons &= ~bit;
      }
    } else if (button == gp.GamepadButton.leftTrigger) {
      leftTrigger = value >= 0.5 ? GamepadFrameBits.triggerMax : 0;
    } else if (button == gp.GamepadButton.rightTrigger) {
      rightTrigger = value >= 0.5 ? GamepadFrameBits.triggerMax : 0;
    }
  }

  void applyAxis(gp.GamepadAxis axis, double value) {
    if (axis == gp.GamepadAxis.leftStickX) {
      stickX = (value * GamepadFrameBits.axisMax).round();
    } else if (axis == gp.GamepadAxis.leftStickY) {
      stickY = (value * GamepadFrameBits.axisMax).round();
    } else if (axis == gp.GamepadAxis.rightStickX) {
      rightStickX = (value * GamepadFrameBits.axisMax).round();
    } else if (axis == gp.GamepadAxis.rightStickY) {
      rightStickY = (value * GamepadFrameBits.axisMax).round();
    } else if (axis == gp.GamepadAxis.leftTrigger) {
      leftTrigger = (value * GamepadFrameBits.triggerMax).round();
    } else if (axis == gp.GamepadAxis.rightTrigger) {
      rightTrigger = (value * GamepadFrameBits.triggerMax).round();
    }
  }
}

/// Subscribes to the `gamepads` plugin's normalized event stream and folds it
/// into a [GamepadFrameState], then feeds [GamepadFrameProcessor] on a fixed
/// tick — so edge detection, stick dead-zone/hysteresis and auto-repeat behave
/// identically on every polled platform.
class _PluginGamepadPoller {
  _PluginGamepadPoller({required this.processor});

  final GamepadFrameProcessor processor;

  static const Duration _pollInterval = Duration(milliseconds: 60);

  StreamSubscription<gp.NormalizedGamepadEvent>? _sub;
  Timer? _timer;
  // Monotonic clock for auto-repeat timing — immune to wall-clock/NTP/DST jumps.
  final Stopwatch _clock = Stopwatch()..start();
  final GamepadFrameState _state = GamepadFrameState();

  void start() {
    try {
      _sub ??= gp.Gamepads.normalizedEvents.listen(
        _onEvent,
        // Stream errors arrive asynchronously (a backend faulting at runtime);
        // log rather than letting them surface as unhandled.
        onError: (Object e) =>
            debugPrint('[gamepad] gamepads stream error: $e'),
      );
    } catch (e) {
      debugPrint('[gamepad] gamepads plugin unavailable: $e');
      return;
    }
    _timer ??= Timer.periodic(_pollInterval, (_) {
      processor.processFrame(
        buttons: _state.buttons,
        leftTrigger: _state.leftTrigger,
        rightTrigger: _state.rightTrigger,
        stickX: _state.stickX,
        stickY: _state.stickY,
        rightStickX: _state.rightStickX,
        rightStickY: _state.rightStickY,
        nowMs: _clock.elapsedMilliseconds,
      );
    });
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
    _timer?.cancel();
    _timer = null;
  }

  void _onEvent(gp.NormalizedGamepadEvent e) {
    final gp.GamepadButton? button = e.button;
    if (button != null) {
      _state.applyButton(button, e.value);
      return;
    }
    final gp.GamepadAxis? axis = e.axis;
    if (axis != null) _state.applyAxis(axis, e.value);
  }
}

/// Android: controller buttons arrive as key events (also the ones the
/// second-screen panel forwards to the main Activity). Feeds them to
/// [mode] ([ControllerLookupMode.onPress] / [ControllerLookupMode.onRelease],
/// OS key repeats swallowed while the mode owns the button). True = the
/// focus tree must not see the event. Desktop has no controller key events
/// (the poller dispatches), so this is a no-op there.
@visibleForTesting
bool interceptNativeControllerLookupKey(
  KeyEvent event,
  ControllerLookupMode mode, {
  VoidCallback? onConsumed,
  bool? isAndroid,
}) {
  if (!(isAndroid ?? Platform.isAndroid)) return false;
  final GamepadButton? button = GamepadButton.fromKeyEvent(event);
  if (button == null) return false;
  if (event is KeyDownEvent) {
    if (!mode.onPress(button)) return false;
    onConsumed?.call();
    return true;
  }
  if (event is KeyRepeatEvent) return mode.swallowsRepeat(button);
  if (event is KeyUpEvent) return mode.onRelease(button);
  return false;
}
