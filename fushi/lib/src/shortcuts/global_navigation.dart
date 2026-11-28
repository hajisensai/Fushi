import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:macos_ui/macos_ui.dart' show WindowManipulator;
import 'package:window_manager/window_manager.dart';
import 'package:fushi/src/diagnostics/jank_black_box.dart'
    show markJankFromUser;
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';

import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/focus_navigation_shortcuts.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart';
import 'package:fushi/src/shortcuts/page_scroll_shortcuts.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/text_field_key_ownership.dart'
    show keyTypesIntoFocusedTextField;
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/window_fullscreen_hosts.dart';
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show
        arrowKeyClaimedByFocus,
        arrowTraversalDirection,
        directionalFocusOrigin,
        dispatchNativeGamepadButtonIntent,
        focusedEditableText,
        gamepadMoveFocusInDirection,
        tryDictionaryPopupGamepadButton;

/// 顶层路由是不是一个**弹层**（对话框 / 下拉 / bottom sheet）。
///
/// The focused widget lives in the top-most route; resolve its route so we can
/// tell a full page apart from a popup. The focus root's active target and the
/// raw primary focus are BOTH candidates: the controller's [activeContext] is
/// only authoritative while a managed target is live — on a page with zero
/// managed targets it falls back to the FushiFocusRoot's own fallback node,
/// which sits ABOVE the [Navigator] and therefore resolves NO route at all
/// (BUG-1349: Escape went dead on the collection detail page whenever focus
/// navigation was enabled). Take the first candidate that resolves to a real
/// route instead of letting an unrooted fallback shadow a perfectly good
/// primary focus.
///
/// Unresolvable (focus parked above the Navigator on the focus root's fallback
/// node) is NOT a popup: when a dialog owns focus the framework consumes Escape
/// before it ever bubbles here, so the top route in the unresolvable case is a
/// full page.
bool _topRouteIsPopup(GlobalKey<NavigatorState> navigatorKey) {
  final BuildContext? navigationContext = navigatorKey.currentContext;
  final FushiFocusController? controller = navigationContext == null
      ? null
      : FushiFocusRoot.maybeControllerOf(navigationContext, listen: false);
  ModalRoute<dynamic>? route;
  for (final BuildContext? candidate in <BuildContext?>[
    controller?.activeContext,
    FocusManager.instance.primaryFocus?.context,
  ]) {
    if (candidate == null || !candidate.mounted) continue;
    route = ModalRoute.of(candidate);
    if (route != null) break;
  }
  return route is PopupRoute;
}

/// App-wide arrow-key focus handling, in two parts (both reached BEFORE
/// WidgetsApp's [DefaultTextEditingShortcuts]/[DirectionalFocusAction] because
/// key events bubble up from the focused node and this wrapper is nearer the
/// focus than WidgetsApp's shortcuts):
///
/// 1. ESCAPE a focused single-line text field — the one directional-navigation
///    case the framework traps (bug "管理音频来源里按方向键上下动不了"): with the
///    URL field focused, up/down do nothing because the framework maps every
///    arrow to a caret intent and the [EditableText] consumes it even up/down on
///    a single-line field where the caret cannot move. This fires ONLY on the
///    press edge ([KeyDownEvent]) and ONLY when a single-line field is focused —
///    one Up/Down leaves the field; repeats would be meaningless since focus is
///    no longer on the field. left/right and multi-line up/down stay with the
///    caret.
///
/// 2. OWN directional focus movement for BOTH the press edge ([KeyDownEvent])
///    AND OS auto-repeat ([KeyRepeatEvent]) when NO text field is focused and
///    focus rests on a navigable control (BUG-263) — a registered target OR a
///    native leaf focusable of the current focus scope; the same candidate set
///    the D-pad uses (手柄焦点重写 2026-09-28). This is the single
///    arbiter for "arrow = focus traversal": press and repeat now go through the
///    SAME [gamepadMoveFocusInDirection] (panel-aware geometry + reading-order +
///    scroll-edge fallback) — the gamepad D-pad and the keyboard arrow reach the
///    exact same focus engine. Previously the press edge was deliberately left to
///    WidgetsApp's framework [DirectionalFocusAction] (a plain focusInDirection
///    with none of Fushi's fallbacks) while only the repeat was taken here, so
///    holding an arrow switched focus engines mid-hold: the press could dead-end
///    at a row/panel/scroll edge that the very next repeat then escaped, and at a
///    managed control the framework press and the Fushi repeat resolved to
///    DIFFERENT targets. That split is the "focus steals shortcut / left-right
///    always conflicts" the user hit. Claiming the press here consumes the arrow
///    before it can reach the framework's [DirectionalFocusAction], so exactly
///    one focus engine runs.
///
///    The navigable-target gate is what keeps this from hijacking an arrow on a
///    surface that owns it for itself — the reader's reading content / page-turn
///    and char cursor (its FocusNode is not a managed target), the video player,
///    the WebView. Those surfaces also consume the arrow in their OWN nearer
///    [Focus.onKeyEvent] before it ever bubbles here, so this never competes with
///    a bound page-turn / seek shortcut. The home page handles its own arrows and
///    consumes them before they reach here; this catches every other managed
///    page (settings, dialogs, reader chrome) uniformly. Disabled entirely when
///    [focusNavigationEnabled] is off, so the default build is unchanged.
///    BUG-1266：门控范围已收窄到**只剩方向键移焦这一件事**——同一个 `if` 里原本还
///    压着手柄按钮分发与注册表 globalBack，它们与「实验性焦点导航」无关，现已移到
///    门控之外常驻生效。
///
///    2026-11（反馈 bjPjRHsaUy）：「往哪个方向」改由注册表的焦点导航动作决定
///    （[_handleGlobalFocusNavigation] 解析后传入 [dir]），本函数只保留裸方向键的
///    既有判据，不再自己读硬编码的方向表。
KeyEventResult _handleGlobalArrowFocus(
  GlobalKey<NavigatorState> navigatorKey,
  FushiShortcutRegistry? registry,
  KeyEvent event,
  TraversalDirection dir,
) {
  final EditableText? editable = focusedEditableText();

  if (editable == null) {
    // Part 2: no field focused — move focus on the press edge AND every repeat,
    // but ONLY while focus rests on a navigable control (registered target or a
    // native leaf of the current focus scope — the D-pad's candidate set). The
    // gate keeps this from hijacking an arrow on a surface that owns it (reader
    // page-turn / char cursor, video seek, raw page sink); those surfaces
    // consume the arrow in their own nearer handler first, and a container sink
    // that wraps other focusables is never a candidate.
    // [_handleGlobalFocusNavigation] only calls in for a KeyDown or KeyRepeat
    // (never a KeyUp), so both edges flow through the single shared move
    // below — press and repeat can never diverge.
    //
    // Resolve the controller from the FOCUSED context (the FushiFocusRoot sits
    // below the Navigator, so navigatorKey.currentContext is ABOVE the scope and
    // cannot see it; the primary focus is inside the root). No focus / no root →
    // leave the arrow to the framework (unchanged behaviour).
    final BuildContext? focusContext =
        FocusManager.instance.primaryFocus?.context;
    final FushiFocusController? controller = focusContext == null
        ? null
        : FushiFocusRoot.maybeControllerOf(focusContext, listen: false);
    if (controller == null || !controller.primaryFocusIsNavigable) {
      return KeyEventResult.ignored;
    }
    return _moveFocusForArrow(navigatorKey, registry, event, dir);
  }

  // Part 1: single-line field escape, press edge only.
  if (event is! KeyDownEvent || _caretKeepsArrow(editable, dir)) {
    return KeyEventResult.ignored;
  }
  return _moveFocusForArrow(navigatorKey, registry, event, dir);
}

/// Moves directional focus one step in [dir] from whichever route is on top,
/// then ALWAYS consumes the arrow: at a scroll/list edge the move is a no-op but
/// the arrow has still been "spent" (so it never falls back to the caret or to
/// the framework's fallback that lacks Fushi's reading-order step).
///
/// 到了焦点目标的尽头（该方向再无受管控件、也没触发手柄式边缘接管）时，把这次
/// 按键交给页面滚动：按注册表解析 [event]（默认 ↑/↓ = 单步滚动），命中就经
/// [executePageScroll] 滚当前页。这样受管控件列表的末尾之后还有非聚焦内容
/// （长说明文字 / 纯展示区）时，↓ 仍能把它们滚出来，而不是死在最后一个控件上。
/// 无论滚没滚成都保持 handled（见上）。单行文本框逃逸那条路（Part 1）到这里时
/// 文本框仍持焦，此时不滚：文本框聚焦下六个滚动键一律不接管。
KeyEventResult _moveFocusForArrow(
  GlobalKey<NavigatorState> navigatorKey,
  FushiShortcutRegistry? registry,
  KeyEvent event,
  TraversalDirection dir,
) {
  // Mirror the gamepad service's dispatch context: the focused widget's context
  // when one exists, else the navigator, so directional resolution starts from
  // the right scope inside whichever route is on top.
  final BuildContext? context =
      FocusManager.instance.primaryFocus?.context ??
      navigatorKey.currentContext;
  if (context == null) return KeyEventResult.ignored;
  if (!gamepadMoveFocusInDirection(context, dir) &&
      registry != null &&
      focusedEditableText() == null) {
    final PageScrollRequest? request = pageScrollRequestFor(
      _resolveGlobalKeyboardAction(registry, event),
    );
    if (request != null) {
      executePageScroll(
        request,
        focusContext: FocusManager.instance.primaryFocus?.context,
        navigator: navigatorKey.currentState,
      );
    }
  }
  return KeyEventResult.handled;
}

/// Whether [editable]'s caret should keep [dir] instead of yielding it to focus
/// navigation. Horizontal arrows always drive the caret; vertical arrows drive
/// the caret only in a multi-line field (a single-line field has no line to move
/// to, so up/down are free to move focus out).
bool _caretKeepsArrow(EditableText editable, TraversalDirection dir) {
  if (dir == TraversalDirection.left || dir == TraversalDirection.right) {
    return true;
  }
  final int? maxLines = editable.maxLines;
  return maxLines == null || maxLines > 1; // null = unbounded = multi-line
}

/// 焦点导航（[ShortcutScope.gamepad]：上 / 下 / 左 / 右移焦 + 确认）的键盘派发，
/// 反馈 bjPjRHsaUy。
///
/// **优先级**：本处理器挂在 app 根，键事件从焦点节点向上冒泡，页面自己的处理器
/// （阅读器 / 有声书 / 视频 / 漫画按各自 scope 解析）先拿到——页面 scope 绑了这个键
/// 就是页面动作（翻页 / seek / 上一句下一句），页面没占用的键才落到这里。所以默认
/// 的裸 ←/→ 在媒体页仍是句子导航 / seek（行为不变），用户给焦点导航加一枚页面没
/// 占用的备选键（Shift+←/→、A/D …）后，在这些页面里也能左右移焦到两侧按钮。
/// 「返回上一级」（universal）也排在它前面（见 wrapper 的调用顺序）。
///
/// 三类键，三条路径：
///   1. **裸方向键**（[isBareArrowKey]）——内建契约原样保留：实验性焦点导航关闭时
///      交给框架 `DirectionalFocusIntent`（ignored）；开启时走既有的
///      [_handleGlobalArrowFocus]（受管控件门 + 单行框逃逸 + 尽头滚页）。注册表只
///      决定方向；裸方向键没绑到任何焦点动作时按物理方向（与手柄 dpad 未绑定时的
///      回退同口径），保证「改键改坏了」也不会让方向键整个失灵。
///   2. **用户另加的移焦键**（WASD / Shift+方向键 / 任意组合）——文本框持焦时一律
///      放行（WASD 要能打字、Shift+方向键要能扩选）；否则用与手柄 dpad 同一个引擎
///      [gamepadMoveFocusInDirection] 移焦并消费。不受实验开关门控：这是用户显式绑
///      的键，与手柄 dpad 移焦同档。
///   3. **确认**（[ShortcutAction.focusActivate]）——只接管用户另加的确认键：框架
///      本来就会把裸 Enter / 手柄 A 映射成 `ActivateIntent`（[isFrameworkActivateKey]），
///      这里再激活一次就是双重确认。文本框持焦时放行。
KeyEventResult _handleGlobalFocusNavigation(
  GlobalKey<NavigatorState> navigatorKey,
  FushiShortcutRegistry? registry,
  KeyEvent event, {
  required bool focusNavigationEnabled,
}) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return KeyEventResult.ignored;
  }
  final Set<ModifierKey> modifiers = _pressedModifiers();
  final EditableText? editable = focusedEditableText();
  final ShortcutAction? action = _resolveFocusNavigationAction(
    registry,
    event,
    modifiers,
    imeFallbackPhysicalKey: editable == null ? event.physicalKey : null,
  );
  final bool bareArrow = isBareArrowKey(event.logicalKey, modifiers);
  TraversalDirection? dir = focusNavigationDirectionOf(action);
  if (bareArrow && action == null) {
    dir = arrowTraversalDirection(event.logicalKey);
  }

  if (dir == null) {
    if (action != ShortcutAction.focusActivate) return KeyEventResult.ignored;
    if (event is! KeyDownEvent ||
        editable != null ||
        isFrameworkActivateKey(event.logicalKey, modifiers)) {
      return KeyEventResult.ignored;
    }
    return _activatePrimaryFocus();
  }

  if (bareArrow) {
    if (!focusNavigationEnabled) return KeyEventResult.ignored;
    return _handleGlobalArrowFocus(navigatorKey, registry, event, dir);
  }

  if (editable != null) return KeyEventResult.ignored;
  final BuildContext? context =
      FocusManager.instance.primaryFocus?.context ??
      navigatorKey.currentContext;
  if (context == null) return KeyEventResult.ignored;
  // 焦点环跟随「硬件导航」点亮：GamepadService 的键盘监听只认方向键 / Tab
  // （`gamepadKeyDrivesFocusRing`，字母键不该点亮，BUG-398），而这枚键恰恰是被
  // 绑成了移焦——只有这里知道，所以由这里点亮，与手柄 dpad 移焦同一策略。
  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;
  gamepadMoveFocusInDirection(context, dir);
  return KeyEventResult.handled;
}

/// 按焦点导航 scope 解析一次键事件：先按键盘绑定，再按手柄键（Android 的手柄按钮
/// 以 `gameButton*` 键事件到达这里，桌面轮询走 `GamepadService`）。dpad 在 Android
/// 上是方向键事件，已由键盘那一侧覆盖，故手柄侧只看非 dpad 按钮。
ShortcutAction? _resolveFocusNavigationAction(
  FushiShortcutRegistry? registry,
  KeyEvent event,
  Set<ModifierKey> modifiers, {
  required PhysicalKeyboardKey? imeFallbackPhysicalKey,
}) {
  if (registry == null) return null;
  final ShortcutAction? keyboard = registry.resolveKeyboard(
    event.logicalKey,
    modifiers: modifiers,
    scope: ShortcutScope.gamepad,
    physicalKey: imeFallbackPhysicalKey,
  );
  if (keyboard != null) return keyboard;
  final GamepadButton? button = GamepadButton.fromKeyEvent(event);
  if (button == null || button.isDpad) return null;
  return registry.resolveGamepad(button, scope: ShortcutScope.gamepad);
}

/// 对当前主焦点调用 `ActivateIntent`（与框架 Enter / 手柄 A 同一个 intent，同一套
/// 「找最近的 Action、启用才执行」语义）。焦点上没有启用的激活动作时返回 ignored，
/// 键继续冒泡，不做「绑了键却吞掉」的黑洞。
KeyEventResult _activatePrimaryFocus() {
  final BuildContext? context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return KeyEventResult.ignored;
  const ActivateIntent intent = ActivateIntent();
  final Action<ActivateIntent>? action = Actions.maybeFind<ActivateIntent>(
    context,
    intent: intent,
  );
  if (action == null) return KeyEventResult.ignored;
  final (bool enabled, Object? _) = Actions.of(
    context,
  ).invokeActionIfEnabled(action, intent, context);
  return enabled ? KeyEventResult.handled : KeyEventResult.ignored;
}

/// Outermost fallback for the remappable [ShortcutAction.globalBack] key
/// (TODO-700 T1). A page that owns its own global resolution (home / reader /
/// manga / video) consumes the key in a nearer handler first; this only fires
/// for pages that do NOT self-resolve globalBack (settings pages, dialogs),
/// preserving "B / the bound back key pops a level" on every surface on both
/// Android (native gameButton key events) and desktop (the polled gamepad
/// reaches here as a synthesized key event), while letting the user rebind
/// which key is "back". Returns handled only when the event is actually bound
/// to globalBack.
///
/// 「返回上一级」统一之后，本处理器同时接管了从前那条**硬编码 Escape** 兜底
/// （旧 `_handleGlobalEscape`：Esc → pop 当前整页路由）。它们本来就是同一件事，
/// 只是一条可改键、一条改不动——两套并存的结果就是设置页写着「退出书籍 = Ctrl+W」
/// 而实际退书靠硬编码 Esc。现在 Esc 只是 [ShortcutAction.globalBack] 的默认键之一，
/// 改键真的能改。The framework only wires Escape to a dismiss action for
/// `barrierDismissible` modal routes; full-page routes (`PageRoute`, e.g. pushed
/// settings pages) have `barrierDismissible == false`, so without this the user
/// could not back out a level with the keyboard at all.
///
/// **两条既有语义原样保留、不合并**（合并任何一边都是回归）：
///   · 触发键是 Escape 且顶层是弹层 ⇒ 不介入，让框架自己的 `barrierDismissible`
///     契约（含**故意**不可关闭的对话框）说了算 —— 旧 `_handleGlobalEscape` 行为；
///   · 其余触发键（Alt+← / 手柄 B / 用户自绑键）⇒ 一律 [Navigator.maybePop]，弹层
///     上也照 pop —— 旧 `_handleGlobalBack` 行为（手柄用户靠它关对话框）。
/// [Navigator.maybePop] 保证页面自己的 [PopScope] 闸门仍然先跑。
/// 此刻按住的修饰键集合（Ctrl / Shift / Alt / Meta），供本文件各注册表解析共用。
Set<ModifierKey> _pressedModifiers() {
  final Set<ModifierKey> modifiers = <ModifierKey>{};
  final HardwareKeyboard hw = HardwareKeyboard.instance;
  if (hw.isControlPressed) modifiers.add(ModifierKey.ctrl);
  if (hw.isShiftPressed) modifiers.add(ModifierKey.shift);
  if (hw.isAltPressed) modifiers.add(ModifierKey.alt);
  if (hw.isMetaPressed) modifiers.add(ModifierKey.meta);
  return modifiers;
}

/// 按 [ShortcutScope.global] 解析一次键盘事件。
///
/// TODO-847: IME 激活时 logicalKey 被改写成 process，传 physicalKey 让 registry
/// 走物理键回退；文本框 composing 时传 null 关闭回退。
ShortcutAction? _resolveGlobalKeyboardAction(
  FushiShortcutRegistry registry,
  KeyEvent event,
) {
  return registry.resolveKeyboard(
    event.logicalKey,
    modifiers: _pressedModifiers(),
    scope: ShortcutScope.global,
    physicalKey: focusedEditableText() == null ? event.physicalKey : null,
  );
}

KeyEventResult _handleGlobalBack(
  GlobalKey<NavigatorState> navigatorKey,
  FushiShortcutRegistry registry,
  KeyEvent event,
) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  final Set<ModifierKey> modifiers = _pressedModifiers();
  // TODO-847: IME 激活时 logicalKey 被改写成 process，传 physicalKey 让 registry
  // 走物理键回退还原 globalBack（默认 Esc）；文本框 composing 时传 null 关闭回退。
  final PhysicalKeyboardKey? imeFallbackPhysicalKey =
      focusedEditableText() == null ? event.physicalKey : null;
  ShortcutAction? action = registry.resolveKeyboard(
    event.logicalKey,
    modifiers: modifiers,
    scope: ShortcutScope.universal,
    physicalKey: imeFallbackPhysicalKey,
  );
  if (action == null) {
    final GamepadButton? gamepad = GamepadButton.fromKeyEvent(event);
    if (gamepad != null) {
      action = registry.resolveGamepad(gamepad, scope: ShortcutScope.universal);
    }
  }
  if (action != ShortcutAction.globalBack) return KeyEventResult.ignored;
  // BUG-2953：查词浮层自带导航层里开着菜单时，「返回」只关这一层菜单——它在根
  // Navigator 之外，根 maybePop 会落到页面 PopScope、把浮层连同菜单一起关掉。
  if (LookupOverlayNavigator.popActiveMenu()) return KeyEventResult.handled;
  final NavigatorState? nav = navigatorKey.currentState;
  if (nav == null) return KeyEventResult.ignored;
  if (!nav.canPop()) return _backOnRootRoute(nav);
  // Escape 落在弹层上：让给框架（见上方文档的两条既有语义）。
  if (event.logicalKey == LogicalKeyboardKey.escape &&
      _topRouteIsPopup(navigatorKey)) {
    return KeyEventResult.ignored;
  }
  nav.maybePop();
  return KeyEventResult.handled;
}

/// 根路由（首页）上按返回：没有可弹出的路由，但页内状态可能用 [PopScope]
/// 拦截返回——例如书架 / 视频库的批量选择模式（BUG-250），返回应先退出选择。
/// `canPop()` 为 false 时以前直接忽略，Esc 永远到不了这些 PopScope；这里只在
/// 根路由当前声明「不弹出」（[RoutePopDisposition.doNotPop]，即有 PopScope
/// 拦着）时调 [NavigatorState.maybePop] 把返回交给它，其余情况照旧忽略。
KeyEventResult _backOnRootRoute(NavigatorState nav) {
  Route<dynamic>? top;
  nav.popUntil((Route<dynamic> route) {
    top = route;
    return true;
  });
  final Route<dynamic>? route = top;
  if (route == null || route.popDisposition != RoutePopDisposition.doNotPop) {
    return KeyEventResult.ignored;
  }
  nav.maybePop();
  return KeyEventResult.handled;
}

/// 注册表缺席时的键盘退出降级：裸 Escape 退一层整页路由，弹层仍让给框架。
///
/// 只在 [wrapWithGlobalNavigation] 拿不到 [FushiShortcutRegistry] 时使用（widget
/// 测试直接调 wrapper）。生产路径一律走可改键的 [_handleGlobalBack]，故这不是
/// 「第二条硬编码 Escape」——它与注册表路径互斥，永远不会两条同时活着。
KeyEventResult _handleEscapeWithoutRegistry(
  GlobalKey<NavigatorState> navigatorKey,
  KeyEvent event,
) {
  if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) {
    return KeyEventResult.ignored;
  }
  // BUG-2953：查词浮层菜单先关（同 [_handleGlobalBack]）。
  if (LookupOverlayNavigator.popActiveMenu()) return KeyEventResult.handled;
  final NavigatorState? nav = navigatorKey.currentState;
  if (nav == null) return KeyEventResult.ignored;
  if (!nav.canPop()) return _backOnRootRoute(nav);
  if (_topRouteIsPopup(navigatorKey)) return KeyEventResult.ignored;
  nav.maybePop();
  return KeyEventResult.handled;
}

/// BUG-1266：吞掉**没有任何处理器认领**且带系统兜底的手柄键，阻断 Android 的
/// `Generic.kcm` fallback 合成第二个键。
///
/// Android 的 `Generic.kcm` 为游戏手柄的 `BUTTON_B` 定义了 `fallback BACK`：当 app
/// 的 view 层不消费 `KEYCODE_BUTTON_B` 时，系统会**另外合成一个 `KEYCODE_BACK`** 派发
/// 下来。那条兜底路径完全绕过 Fushi 的快捷键注册表，于是：
///   * 用户把「返回」改绑到 RB 后，B 仍然退出页面（改键在 B 上根本是假的）；
///   * 页面尚未拿到键盘焦点时（如视频页首帧未就绪），B 连页面自己的绑定都还没轮到，
///     就被系统直接判成返回——用户「进视频想回退两句，结果一路退回桌面」正是它。
/// 把 B 在最外层就地消费，等于把「B 是不是返回键」的决定权完整交回注册表：绑了
/// globalBack 就在上面的 [_handleGlobalBack] 里 pop（默认绑定，行为不变），改绑走了
/// 就静默无操作，绝不再有第二条隐形返回路径。
///
/// B 不是唯一有系统兜底的键。AOSP `Generic.kcm`（2026-09 对照原文核对）给每个手柄
/// 键都定义了 fallback，之前「X/Y/Start/Select 没有 fallback」的说法是错的：
///   * `BUTTON_B` → BACK；
///   * `BUTTON_X` → **DEL**、`BUTTON_Y` → **SPACE**：没人认领的 X/Y 会在聚焦的文本框里
///     退格删字 / 打出空格（搜索框里按 Y 多一个空格、按 X 少一个字）；
///   * `BUTTON_START` / `BUTTON_THUMBL` / `BUTTON_THUMBR` → DPAD_CENTER：没绑定的
///     Start / L3 / R3 会「确认」当前焦点控件；`BUTTON_SELECT` → MENU；
///   * `BUTTON_A` → DPAD_CENTER（= 确认焦点控件），是有益能力，**保留**；
///   * `BUTTON_MODE`（Xbox 键）→ HOME：与系统「Guide 键回桌面」惯例一致，**放行**；
///   * LB / RB / LT / RT 与 D-pad 没有 fallback：肩键扳机吞不吞等价，D-pad 仍需放行
///     给方向焦点移动，绝不能在此吞掉。
/// 于是策略统一为：**没绑定的手柄键 = 无操作**，只保留 A 的确认与 Mode 的回桌面。
///
/// DOWN / UP / REPEAT 三个边沿都要消费：Android 的兜底动作（BACK 等）实际发生在
/// **ACTION_UP**，只吞按下边沿会让抬起边沿照样合成出兜底键，等于没修。
///
/// 判据独立成可单测的纯函数，让「吞哪些键」这条边界有直接断言，而不是只能从
/// widget 行为反推。
@visibleForTesting
bool gamepadSystemFallbackMustBeSwallowed(KeyEvent event) {
  switch (GamepadButton.fromKeyEvent(event)) {
    case GamepadButton.b:
    case GamepadButton.x:
    case GamepadButton.y:
    case GamepadButton.start:
    case GamepadButton.select:
    case GamepadButton.thumbLeft:
    case GamepadButton.thumbRight:
      return true;
    default:
      return false;
  }
}

/// Desktop window-level fullscreen toggle for the remappable
/// [ShortcutAction.globalToggleFullscreen] key (TODO-1093). Distinct from the
/// video player's own [ShortcutAction.videoToggleFullscreen] (which only toggles
/// the video surface): this flips the whole app window between fullscreen and
/// windowed via [WindowManager.setFullScreen], reading the current state the same
/// way [DesktopWindowPlacement.saveCurrentBoundsNow] does
/// ([WindowManager.isFullScreen]). Only meaningful on desktop (Windows / macOS /
/// Linux) where a native window exists; on mobile there is no such window, so the
/// binding resolves but the toggle is a no-op (guarded by
/// [desktopWindowFullscreenSupported]).
///
/// Resolution is synchronous so [Focus.onKeyEvent] can return a [KeyEventResult]
/// immediately; the actual (async) [WindowManager] round-trip is fired
/// unawaited only after the key is confirmed bound to globalToggleFullscreen.
KeyEventResult _handleGlobalToggleFullscreen(
  FushiShortcutRegistry registry,
  KeyEvent event,
) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  ShortcutAction? action = _resolveGlobalKeyboardAction(registry, event);
  if (action == null) {
    final GamepadButton? gamepad = GamepadButton.fromKeyEvent(event);
    if (gamepad != null) {
      action = registry.resolveGamepad(gamepad, scope: ShortcutScope.global);
    }
  }
  if (action != ShortcutAction.globalToggleFullscreen) {
    return KeyEventResult.ignored;
  }
  // Bound but no desktop window (mobile): consume the key (it is intentionally
  // assigned) but do nothing — there is no window to toggle.
  if (desktopWindowFullscreenSupported) {
    unawaited(_toggleWindowFullscreen());
  }
  return KeyEventResult.handled;
}

/// 「呼出 AI 助手」（[ShortcutAction.globalOpenAiAssistant]，spec D4 ②）的执行面：
/// 打开 AI 浮层并返回「这次按键是否被认领」。AI 模块关着 / 导航还没起来时返回
/// false，按键照常冒泡（不做「绑了键却吞掉」的黑洞）。装配在 `main.dart`
/// （`openAiAgentFromShortcut`）；测试直接注入。
typedef GlobalOpenAiAssistant = bool Function();

/// 「打开待发卡片」（[ShortcutAction.globalOpenPendingCards]，应用内反馈 OElRvCndxk）的
/// 执行面：在主导航器上推待发卡片列表，返回「这次按键是否被认领」（导航还没起来时
/// false，按键照常冒泡）。装配在 `main.dart`，与「已加入待发队列」提示上的「查看队列」
/// 同一个落点；测试直接注入。
typedef GlobalOpenPendingCards = bool Function();

/// app 根「直接做一件事」的 global 动作（窗口全屏、呼出 AI 助手、打开待发卡片、标记刚才卡了）的唯一
/// 执行体，键盘 / Android 手柄键事件（[_handleGlobalCommand]）、鼠标
/// （[_executeGlobalMouseAction]）、桌面手柄（`GamepadService.runGlobalCommand`，main.dart
/// 装上）三条入口共用。返回是否认领：执行面没装 / 不认领（AI 模块关着）时 false，调用方
/// 让按键照常往下走；不是这类动作也 false。全屏在没有桌面窗口的平台照样认领、只是不做事
/// （键是用户有意分配的，与 [_handleGlobalToggleFullscreen] 同口径）。
bool runGlobalCommandAction(
  ShortcutAction? action, {
  GlobalOpenAiAssistant? openAiAssistant,
  GlobalOpenPendingCards? openPendingCards,
}) {
  switch (action) {
    case ShortcutAction.globalToggleFullscreen:
      if (desktopWindowFullscreenSupported) {
        unawaited(_toggleWindowFullscreen());
      }
      return true;
    case ShortcutAction.globalOpenAiAssistant:
      return openAiAssistant?.call() ?? false;
    case ShortcutAction.globalOpenPendingCards:
      return openPendingCards?.call() ?? false;
    case ShortcutAction.globalMarkJank:
      unawaited(markJankFromUser());
      return true;
    default:
      return false;
  }
}

/// 键盘 / 手柄键事件解析到「呼出 AI 助手」/「打开待发卡片」时交给对应执行面
/// （[runGlobalCommandAction]）。只认按下沿（重复沿不重开）；解析不到或执行面不认领时
/// ignored。
KeyEventResult _handleGlobalCommand(
  FushiShortcutRegistry registry,
  KeyEvent event, {
  GlobalOpenAiAssistant? openAiAssistant,
  GlobalOpenPendingCards? openPendingCards,
}) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  // 改绑成裸字母时，在输入框里打这个字母是打字，不是呼出 AI / 打开列表。
  if (keyTypesIntoFocusedTextField(event)) return KeyEventResult.ignored;
  ShortcutAction? action = _resolveGlobalKeyboardAction(registry, event);
  if (action == null) {
    final GamepadButton? gamepad = GamepadButton.fromKeyEvent(event);
    if (gamepad != null) {
      action = registry.resolveGamepad(gamepad, scope: ShortcutScope.global);
    }
  }
  if (action != ShortcutAction.globalOpenAiAssistant &&
      action != ShortcutAction.globalOpenPendingCards &&
      action != ShortcutAction.globalMarkJank) {
    return KeyEventResult.ignored;
  }
  return runGlobalCommandAction(
        action,
        openAiAssistant: openAiAssistant,
        openPendingCards: openPendingCards,
      )
      ? KeyEventResult.handled
      : KeyEventResult.ignored;
}

/// Whether the running platform has a desktop window whose fullscreen state can
/// be toggled via [WindowManager] (mirrors [DesktopWindowPlacement] desktop gate).
bool get desktopWindowFullscreenSupported =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// 键盘的页面滚动兜底（global scope 六件套：默认 PageUp/PageDown 整屏、↑/↓ 单步、
/// Home/End 到顶到底）。服务所有自己没有键盘滚动语义的表面——库页 / 设置 / 统计 /
/// 详情 / 对话框……阅读器 / 漫画 / 视频三页在更近的处理器里先消费了自己绑定的键
/// （翻页 / 音量 / 章节），到不了这里；它们没绑的键（如视频页的 Home/End）落到这里
/// 也只会滚它们路由里真实可见的纵向列表，没有就放行。
///
/// 按下沿与 OS 自动重复都接：按住 ↓ 要连续滚，与「按住方向键连续移焦」同款
/// （[arrowFocusMoveDirection] 的理由）。
///
/// 三条**让位**规则，缺一条就是回归：
///   1. 文本框聚焦 → 一律放行（↑/↓ 归光标 / 逃出单行框，Home/End 归行首行尾）；
///   2. 触发键是方向键 → 先问焦点引擎（[arrowKeyClaimedByFocus]）：焦点在真实控件
///      上且该方向有目标就移焦不滚；只有没目标（列表边缘 / 纯展示页 / 焦点停在
///      兜底节点）才滚。实验性焦点导航开启且焦点已在受管控件上的情形根本到不了
///      这里——[_handleGlobalArrowFocus] 在前面已经 handled（它的尽头同样落到滚动）；
///   3. 弹层（对话框 / bottom sheet）里焦点还停在路由 FocusScope 上时，方向键
///      **先让框架 bootstrap 焦点**（ignored → WidgetsApp 的 DirectionalFocusAction
///      把焦点送进第一个按钮），而不是先滚内容：否则同一个对话框内容溢出时 ↓ 永远
///      在滚、焦点进不了按钮，不溢出时才 bootstrap——语义随窗口高度漂移。焦点一旦
///      落到按钮上，再按 ↓ 走规则 2，无目标时照常滚对话框内容；
///   4. 解析到了但当前页没有任何能朝该方向滚的 Scrollable → 返回 ignored 而不是
///      handled：纯展示页到底之后方向键也不变成黑洞。
KeyEventResult _handleGlobalScroll(
  GlobalKey<NavigatorState> navigatorKey,
  FushiShortcutRegistry registry,
  KeyEvent event,
) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return KeyEventResult.ignored;
  }
  if (focusedEditableText() != null) return KeyEventResult.ignored;
  ShortcutAction? action = _resolveGlobalKeyboardAction(registry, event);
  if (action == null) {
    // 手柄键事件链（Android：引擎把手柄按钮送成 gameButton* KeyEvent）。桌面轮询
    // 路径的同一兜底在 GamepadService._tryScrollPage；这里补齐 Android 那半边，
    // 否则默认绑在 LB/RB 上的整屏滚动在 Android 上根本没有执行体——首页 / 设置 /
    // 统计页按 LB/RB 一律无反应。同一个 [executePageScroll]，同一份目标解析。
    final GamepadButton? gamepad = GamepadButton.fromKeyEvent(event);
    if (gamepad != null) {
      action = registry.resolveGamepad(gamepad, scope: ShortcutScope.global);
    }
  }
  final PageScrollRequest? request = pageScrollRequestFor(action);
  if (request == null) return KeyEventResult.ignored;
  final BuildContext? focusContext =
      FocusManager.instance.primaryFocus?.context;
  final TraversalDirection? arrow = arrowTraversalDirection(event.logicalKey);
  if (arrow != null) {
    final BuildContext? arbiter = focusContext ?? navigatorKey.currentContext;
    if (arbiter != null && arrowKeyClaimedByFocus(arbiter, arrow)) {
      return KeyEventResult.handled;
    }
    if (directionalFocusOrigin() == null && _topRouteIsPopup(navigatorKey)) {
      return KeyEventResult.ignored;
    }
  }
  final bool scrolled = executePageScroll(
    request,
    focusContext: focusContext,
    navigator: navigatorKey.currentState,
  );
  return scrolled ? KeyEventResult.handled : KeyEventResult.ignored;
}

/// app 根的**鼠标绑定兜底派发**：服务那些自己没有鼠标派发入口的表面（设置页 / 书架 /
/// 统计页 / 对话框……）。
///
/// 它与键盘那条链的分工逐字对应：键盘走到最外层这个 `Focus`，说明更近的页面处理器
/// 全都返回了 ignored；鼠标没有 ignored 可回，那个「更近的处理器已经接管」的事实由
/// [MouseBindingDispatch] 表达——页面真派发出去时会认领这次按下，本层看到已被认领
/// 就让路，否则同一次按下会被页面与根各派发一次（详见该类文档）。
///
/// 阶梯是 universal → global：与阅读器 / 漫画 / 视频三页键盘阶梯的尾段一致
/// （页面 scope → universal → global）。两者值域不相交时先后无差别，相交（用户把同
/// 一个键既绑「返回上一级」又绑某个 global 动作）时按与键盘相同的一侧赢。
void _handleGlobalPointerDown(
  BuildContext context,
  GlobalKey<NavigatorState> navigatorKey,
  FushiShortcutRegistry registry,
  PointerDownEvent event,
  GlobalOpenAiAssistant? openAiAssistant,
  GlobalOpenPendingCards? openPendingCards,
) {
  final ShortcutAction? action = resolveMouseBindingAction(
    registry: registry,
    buttons: event.buttons,
    ladder: const <ShortcutScope>[
      ShortcutScope.universal,
      ShortcutScope.global,
    ],
  );
  if (action == null) return;
  bool run() => _executeGlobalMouseAction(
    context,
    navigatorKey,
    action,
    openAiAssistant,
    openPendingCards,
  );
  dispatchClaimedMouseAction(
    event,
    run,
    // 按住连发：只有逐行 / 整屏滚动（[mouseBindingRepeatsWhileHeld]），与键盘长按
    // 方向键 / PageDown 连续滚动对齐。
    onHeldRepeat: mouseBindingRepeatsWhileHeld(action)
        ? () => context.mounted && run()
        : null,
  );
}

/// [ShortcutScope.global] / [ShortcutScope.universal] 三个 + 一个动作的鼠标执行体。
///
/// 每个分支都复用该动作**键盘/手柄通道已有的**落地方式，不新造第二套语义：
///   · [ShortcutAction.globalBack] → [Navigator.maybePop]（与 [_handleGlobalBack] 同）；
///   · [ShortcutAction.globalToggleFullscreen] → [_toggleWindowFullscreen]（与
///     [_handleGlobalToggleFullscreen] 同，移动端无窗口时有意 no-op）；
///   · [ShortcutAction.globalOpenAiAssistant] / [ShortcutAction.globalOpenPendingCards]
///     → 注入的执行面（与 [_handleGlobalCommand] 同一个 [runGlobalCommandAction]）；
///   · 页面滚动六件套（[ShortcutAction.globalScrollPageUp] 等）→ 与键盘 / 手柄
///     LB/RB 完全同一个执行体 [executePageScroll]（目标解析在
///     `FushiFocusScroll.resolveActivePageScrollable`）。
///
/// global scope 里只有 [ShortcutAction.globalContextMenu] 有意落在 `default` 上并返回
/// **false**：它是「哪个鼠标键唤出右键菜单」的按钮归属声明，执行体分散在各表面自己的
/// [ContextMenuTrigger]（那一层是更内层的 Listener，先于本兜底认领）。这里返回 false 而
/// 不是 true 是关键——解析到却没执行的层若也认领，就会把同一按钮上其它层的合法绑定白白
/// 挡掉。除它以外的四个动作都在上面有真执行体，故不存在「绑了没反应」的死项。
///
/// 返回**本次是否真的执行了**：false 时调用方不得认领这次按下（见
/// [MouseBindingDispatch] 的两步用法），否则「解析到但没执行」会把同一按钮上其它层
/// 的合法绑定白白挡掉。
bool _executeGlobalMouseAction(
  BuildContext context,
  GlobalKey<NavigatorState> navigatorKey,
  ShortcutAction action,
  GlobalOpenAiAssistant? openAiAssistant,
  GlobalOpenPendingCards? openPendingCards,
) {
  switch (action) {
    case ShortcutAction.globalBack:
      // BUG-2953：查词浮层菜单先关（同 [_handleGlobalBack]）。
      if (LookupOverlayNavigator.popActiveMenu()) return true;
      final NavigatorState? nav = navigatorKey.currentState;
      if (nav == null || !nav.canPop()) return false;
      // 键盘那条路对 Escape + 弹层有一条「让给框架」的例外（barrierDismissible
      // 契约）。鼠标键不是 Escape，触发不了那条例外，故这里无对应分支。
      nav.maybePop();
      return true;
    case ShortcutAction.globalToggleFullscreen:
      // 移动端没有可切换的窗口：键盘那条路在这种情况下仍然 handled（键是用户有意
      // 分配的，不该再冒泡去干别的），鼠标同口径——认领掉，只是不做事。
      if (desktopWindowFullscreenSupported) {
        unawaited(_toggleWindowFullscreen());
      }
      return true;
    case ShortcutAction.globalOpenAiAssistant:
    case ShortcutAction.globalOpenPendingCards:
    case ShortcutAction.globalMarkJank:
      // 与键盘同一个执行面；不认领（AI 模块关着 / 导航还没起来）时同一按钮上其它层的
      // 绑定照常。
      return runGlobalCommandAction(
        action,
        openAiAssistant: openAiAssistant,
        openPendingCards: openPendingCards,
      );
    case ShortcutAction.globalScrollPageUp:
    case ShortcutAction.globalScrollPageDown:
    case ShortcutAction.globalScrollLineUp:
    case ShortcutAction.globalScrollLineDown:
    case ShortcutAction.globalScrollToTop:
    case ShortcutAction.globalScrollToBottom:
      // 鼠标没有「焦点在哪」的语义，前三级按 [context]（app 根，Navigator 之上，
      // 查不到任何 Scrollable / PrimaryScrollController）自然落空，实际靠已登记的
      // PageScrollRegistry 与当前路由子树兜底——与改造前的可达面只增不减。
      return executePageScroll(
        pageScrollRequestFor(action)!,
        focusContext: FocusManager.instance.primaryFocus?.context ?? context,
        navigator: navigatorKey.currentState,
      );
    default:
      return false;
  }
}

/// 裸空格中和：焦点确认永不走空格（确认键统一 Enter / 手柄 A，由框架默认提供），故在
/// 无文本输入时吞掉裸空格的按下沿，阻断 [WidgetsApp] 默认的 space→ActivateIntent。
///
/// **但仅在没有文本框聚焦时中和**。以前把 `space → DoNothingIntent` 挂进 [Shortcuts]，
/// 而 [DoNothingAction.consumesKey] 恒为 true——它无条件吞空格，包括文本框聚焦时
/// （BUG-962）。文本框里裸空格没有任何 text-editing 动作，不会在近处被消费，会一路冒泡
/// 到全局被吞掉；物理键盘走 KeyEvent 管线故被吞，屏幕键盘走 IME text-input 通道绕过快捷
/// 键层故能打——「重命名对话框只有屏幕键盘能打空格」正是这个漏判。现改为：仅按下沿且
/// [focusedEditableText] 为空时才消费——文本框聚焦时放行，空格落到 text-input 正常插入。
///
/// 只吞按下沿（[KeyDownEvent]），与原 [SingleActivator] 一致（激活是按下沿动作）；
/// repeat/up 放行无害。阅读器翻页 / 视频·有声书播放暂停在更近作用域先消费空格，根本到
/// 不了这里，故不受影响。始终生效，不受实验性焦点导航开关影响。
KeyEventResult _neutralizeBareSpace(KeyEvent event) {
  if (event is! KeyDownEvent ||
      event.logicalKey != LogicalKeyboardKey.space ||
      focusedEditableText() != null) {
    return KeyEventResult.ignored;
  }
  return KeyEventResult.handled;
}

/// Flips the main window between fullscreen and windowed.
///
/// TODO-1375：全屏切换必须由 NSWindow 的**唯一所有者**执行。macOS 壳用
/// macos_window_utils（[WindowManipulator]）持有 NSWindow.delegate（透明标题栏 /
/// sidebar vibrancy / 全屏 presentation options 都挂它），而 window_manager 想把
/// 自己设成 delegate 却在初始化时被 macos_window_utils 覆盖——两者各持一份 NSWindow
/// 引用与各自的全屏认知。若 macOS 仍走 [WindowManager.setFullScreen]（内部
/// `toggleFullScreen(nil)`），进出全屏时 delegate 通知全被 macos_window_utils 截获、
/// window_manager 的 WindowListener 收不到，状态机在双栈间走岔（TODO-1375 症状①：
/// 全屏退出后 sidebar 卡死）。故 macOS 全屏统一改走 [WindowManipulator]
/// （enter/exit/isWindowFullscreened，底层同样是 `toggleFullScreen`，但由 delegate
/// 所有者自洽驱动）。Windows / Linux 无此双栈问题，保持 window_manager。
///
/// 任何 platform-channel 失败都以 debug 日志吞掉，杂散按键永不崩应用。
Future<void> _toggleWindowFullscreen() async {
  try {
    // 用户裁定：全屏是**内容模块**（小说 / 漫画 / 视频）的能力，首页 / 书架 / 设置页
    // 按全屏键不该把整个窗口变成无边框全屏。判据不写成「路由名 == …」的 if 阶梯
    // （那是把页面清单硬编码进快捷键层，新增内容页必漏改），而是问一个由内容页自己
    // 声明的布尔量——见 [WindowFullscreenHosts]。
    //
    // 门是**非对称**的，这不是疏漏而是必须：只门住「进入」，「退出」永远放行。若两边
    // 都门住，用户在内容页进全屏、退回首页之后，就再没有任何键能退出全屏——桌面全屏
    // 是 runner 自绘的保边框巨窗（BUG-1933），系统并不提供第二个出口，那等于把人锁死
    // 在全屏里。宿主可见时布尔量直接短路，不会多花一次 platform channel 往返；只有
    // 「非宿主页面按了全屏键」这一种情况才需要读一次真值来判断是不是退出。
    if (!WindowFullscreenHosts.hasVisibleHost &&
        (await readDesktopWindowFullscreen()) != true) {
      return;
    }
    await toggleDesktopWindowFullscreen();
  } catch (e) {
    debugPrint('[Fushi] window fullscreen toggle skipped: $e');
  }
}

/// 当前若处于窗口全屏就退出它，并返回「确实退了」。
///
/// 两个调用场景共用这一个原语：
///   · 内容页「返回上一级」阶梯里的**先退全屏**那一级（用户裁定：Esc 也能退全屏）。
///     返回 true 表示这次返回已被全屏消费，调用方**不该**再退页。
///   · 最后一个 [WindowFullscreenHost] 离场时的归还（见该类文档）。
///
/// 判据只认 native 真值，不认「这次全屏是不是我进的」：用户按 F11 进的全屏和按页面
/// 全屏按钮进的全屏，在他眼里是同一个全屏，Esc 都该先把它退掉。先读后写而不是无条件
/// 写 false，是为了不在「本来就不是全屏」的常态路径上白打一次 platform channel。
Future<bool> exitWindowFullscreenIfActive() async {
  if (!desktopWindowFullscreenSupported) return false;
  if ((await readDesktopWindowFullscreen()) != true) return false;
  await setDesktopWindowFullscreen(false);
  return true;
}

/// Reads the desktop window fullscreen state from its single native owner.
/// Mobile returns null.
Future<bool?> readDesktopWindowFullscreen() async {
  try {
    // `return await`, never a bare `return <future>`: in an async function the
    // bare form hands the future to the caller and the enclosing try/catch is
    // already gone when it rejects. Every branch here exists to *swallow*
    // platform-channel failures (the callers `unawaited()` them), so a branch
    // that lets its error escape turns a benign unavailable-window read into an
    // unhandled zone error -- and in widget tests, into a failing test whose
    // only message is "Test failed. See exception logs above.".
    if (Platform.isMacOS) {
      return await WindowManipulator.isWindowFullscreened();
    }
    if (Platform.isWindows) {
      // BUG-1933：Windows 全屏由 runner 自有实现拥有（保边框巨窗，见
      // WindowCaptionChannel.setFullscreen 的文档）；window_manager 在 Windows
      // 上不再进入全屏、其 isFullScreen 恒 false，状态只能问 runner。
      final bool fullscreen = await WindowCaptionChannel.isFullscreen();
      FushiDesktopTitleBar.setWindowManagerFullscreen(fullscreen);
      return fullscreen;
    }
    if (Platform.isLinux) {
      return await windowManager.isFullScreen();
    }
  } catch (e) {
    debugPrint('[Fushi] window fullscreen state unavailable: $e');
  }
  return null;
}

/// Applies [fullscreen] to the native Windows window and returns the state that
/// is actually in effect.
///
/// BUG-1933：变更与读取都走 runner 自有实现（`app.fushi/window` channel）。
/// window_manager 的 `setFullScreen` 剥 `WS_CAPTION|WS_THICKFRAME` 触发 DWM
/// 重建窗口 visual，进出全屏各露一帧表面色（浅色主题=白帧）；runner 改为保留
/// 边框、把窗口放大到客户区盖满显示器（边框悬屏外）+ TOPMOST，与最大化同合成
/// 路径，实测零露出。runner 是唯一真相源；channel 自身吞平台异常（widget 测试
/// / 旧宿主下退化为 no-op + false），故此处不再需要 window_manager 式的双重
/// 读回退，读到什么就是什么。
Future<bool?> _resolveWindowsFullscreen(bool fullscreen) async {
  await WindowCaptionChannel.setFullscreen(fullscreen);
  return WindowCaptionChannel.isFullscreen();
}

/// Sets the desktop window fullscreen state through the platform's single
/// native-window owner and returns the resulting state. Mobile returns null.
Future<bool?> setDesktopWindowFullscreen(bool fullscreen) async {
  try {
    if (Platform.isMacOS) {
      final bool current = await WindowManipulator.isWindowFullscreened();
      if (current != fullscreen) {
        if (fullscreen) {
          await WindowManipulator.enterFullscreen();
        } else {
          await WindowManipulator.exitFullscreen();
        }
      }
      return fullscreen;
    }
    if (Platform.isWindows) {
      // Update the app frame explicitly. window_manager's Windows plugin does
      // not emit leave-full-screen when a fullscreen window returns to its
      // previous maximized state, so WindowListener alone can remain stuck.
      final bool previousChromeState =
          FushiDesktopTitleBar.isWindowManagerFullscreen;
      // Claim the hidden-caption state before the native flip so the app frame
      // never paints over the fullscreen surface for a frame.
      if (fullscreen) {
        FushiDesktopTitleBar.setWindowManagerFullscreen(true);
      }
      // One resolve, one write: the chrome owner is derived from the single
      // authoritative value below instead of being poked at every step.
      final bool? applied = await _resolveWindowsFullscreen(fullscreen);
      FushiDesktopTitleBar.setWindowManagerFullscreen(
        applied ?? previousChromeState,
      );
      return applied;
    }
    if (Platform.isLinux) {
      await windowManager.setFullScreen(fullscreen);
      return await windowManager.isFullScreen();
    }
  } catch (e) {
    debugPrint('[Fushi] window fullscreen change skipped: $e');
  }
  return null;
}

/// Flips the main desktop window between fullscreen and windowed.
Future<bool?> toggleDesktopWindowFullscreen() async {
  final bool? current = await readDesktopWindowFullscreen();
  if (current == null) return null;
  return setDesktopWindowFullscreen(!current);
}

/// Wrap [child] (typically MaterialApp's builder child) with app-wide keyboard /
/// gamepad navigation:

///
/// * Escape pops the current full-page route ("退出层级") — desktop is where
///   hardware Escape matters, and it is harmless elsewhere. Popups keep the
///   framework's own Escape handling.
/// * The gamepad B button triggers a global back/dismiss.
/// * [focusNavigationEnabled] 为实验性「键盘/手柄焦点导航」总开关（默认关闭，见
///   AppModel.experimentalFocusNavigationEnabled）。它只控制**方向键/摇杆移焦**这
///   套实验性焦点导航；**手柄按钮分发与注册表 globalBack 不再受它门控**（BUG-1266）：
///   手柄改键是正式功能（快捷键设置里有完整 UI 与默认绑定表），把它挂在一个默认关闭
///   的实验开关上，等于在默认安装上「配了手柄绑定却永不解析」。**关闭时还把
///   Tab / Shift+Tab 中和成
///   [DoNothingIntent]**，停掉 Flutter [WidgetsApp] 内建的 Tab 焦点遍历——用户裁定
///   没开焦点导航时按 Tab 不该有动作（TODO-112）。开启时不中和，原生 Tab 遍历照常。
///   与焦点导航无关、始终生效的两件事不受其影响：
///     * Escape 退出整页层级（桌面键盘惯例）；
///     * 裸空格中和（[_neutralizeBareSpace]），使焦点确认永不走空格（确认键统一
///       Enter / 手柄 A，由框架默认提供）。**仅在没有文本框聚焦时中和**——文本框输入
///       空格必须放行，否则重命名等输入框打不出空格（BUG-962）。空格被更近作用域消费
///       （阅读器翻页 / 视频·有声书播放暂停）时根本到不了这里，故不受影响。
Widget wrapWithGlobalNavigation({
  required GlobalKey<NavigatorState> navigatorKey,
  required Widget child,
  bool focusNavigationEnabled = true,
  FushiShortcutRegistry? registry,
  GlobalOpenAiAssistant? openAiAssistant,
  GlobalOpenPendingCards? openPendingCards,
}) {
  final Map<ShortcutActivator, Intent> shortcuts = <ShortcutActivator, Intent>{
    // 焦点导航总开关关闭时，把 Tab / Shift+Tab 中和成 DoNothingIntent，使 Flutter
    // [WidgetsApp] 内建的 NextFocusIntent/PreviousFocusIntent 遍历不再生效——本
    // Shortcuts 比 WidgetsApp 默认 shortcuts 更靠近焦点节点，故先匹配并阻断冒泡。
    // 用户裁定：没开「键盘/手柄焦点导航」时按 Tab 不该有动作（与裸空格中和同范式）。
    // 开启时不加这两条，Flutter 原生 Tab 遍历照常工作。文本框输入不受影响：Tab 在
    // 文本框内本就是焦点遍历键（不插入制表符），中和它只停遍历，不改文本编辑。
    if (!focusNavigationEnabled) ...<ShortcutActivator, Intent>{
      const SingleActivator(LogicalKeyboardKey.tab): const DoNothingIntent(),
      const SingleActivator(LogicalKeyboardKey.tab, shift: true):
          const DoNothingIntent(),
    },
    // TODO-700 T1：手柄 B 不再硬绑全局 Pop。B 现经 GamepadService /
    // dispatchNativeGamepadButtonIntent 进各页 Actions，按注册表 globalBack 解析，
    // 故「返回」可改键（约束3/5），且阅读器内 B 先被 audiobookPrevSentence 消费、
    // 不再被全局返回夺舍退书（约束2/4）。FushiPopIntent/FushiPopAction 仍保留，
    // 由 globalBack 的执行体复用（见下 Actions 注册）。
  };

  // Outermost: observes Escape that bubbled past every deeper handler. It never
  // takes focus or a tab stop — it only listens.
  return Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (FocusNode node, KeyEvent event) {
      // 裸空格中和（始终生效，不受焦点导航开关影响）；仅非文本输入时消费，见
      // [_neutralizeBareSpace]（BUG-962）。放在最前，先于框架 space→ActivateIntent。
      if (_neutralizeBareSpace(event) == KeyEventResult.handled) {
        return KeyEventResult.handled;
      }
      // BUG-1266：手柄按钮分发**不受** [focusNavigationEnabled] 门控。该开关默认
      // 关闭，此前把整块手柄逻辑一起关掉，导致默认安装上「注册表 globalBack」根本
      // 不参与解析——Android 上按 B 之所以还能返回，靠的是系统兜底（见下），于是
      // 用户把「返回」改绑到 RB 后 B 依旧退出页面。
      final KeyEventResult gamepadResult = dispatchNativeGamepadButtonIntent(
        event,
      );
      if (gamepadResult == KeyEventResult.handled) return gamepadResult;
      // 手柄重设计 P2（Android 键事件链）：页面 Actions 没消费的手柄按钮，弹窗
      // 可见时按 dictionaryPopup scope 解析（词条导航/制卡/发音）——与桌面轮询
      // 路径 GamepadService._dispatchButton 的弹窗兜底同一入口、同一次序。
      if (event is KeyDownEvent) {
        final GamepadButton? nativeButton = GamepadButton.fromKeyEvent(event);
        if (nativeButton != null &&
            tryDictionaryPopupGamepadButton(registry, nativeButton)) {
          return KeyEventResult.handled;
        }
      }
      // TODO-700 T1：注册表驱动的全局返回回退（Esc / Alt+← / B，或用户改键后的
      // 「返回」键）。仅对未自解析 globalBack 的页面（设置/对话框）生效；
      // home/reader/manga/video 已在更近的处理器消费。
      if (registry != null) {
        final KeyEventResult backResult = _handleGlobalBack(
          navigatorKey,
          registry,
          event,
        );
        if (backResult == KeyEventResult.handled) return backResult;
      }
      // 焦点导航（反馈 bjPjRHsaUy）：注册表驱动的上 / 下 / 左 / 右移焦 + 确认。排在
      // 「返回上一级」之后——媒体页在自己的处理器里也是先页面 scope、再 universal，
      // 焦点导航作为最后一层兜底，同序。裸方向键仍受 [focusNavigationEnabled] 门控
      // （既有契约），用户另加的移焦键不受（与手柄 dpad 同档），见该函数文档。
      final KeyEventResult focusResult = _handleGlobalFocusNavigation(
        navigatorKey,
        registry,
        event,
        focusNavigationEnabled: focusNavigationEnabled,
      );
      if (focusResult == KeyEventResult.handled) return focusResult;
      if (registry != null) {
        // TODO-1093 / BUG-1886：注册表驱动的窗口级全屏切换（默认 F11）。放在 globalBack
        // 之后、Escape 之前；仅桌面有窗口时真正 toggle，移动端 no-op（见下）。
        // **不受 [focusNavigationEnabled] 门控**——理由同 globalBack 与手柄分发
        // （BUG-1266）：全屏改键是正式功能（快捷键设置里有完整 UI 与默认绑定 F11），把它
        // 挂在一个默认关闭的实验开关上，等于在默认安装上「配了 F11 却永不解析」。
        final KeyEventResult fullscreenResult = _handleGlobalToggleFullscreen(
          registry,
          event,
        );
        if (fullscreenResult == KeyEventResult.handled) {
          return fullscreenResult;
        }
        // 呼出 AI 助手（默认 Ctrl+J / ⌘J，D4 ②）与打开待发卡片（默认不绑）。同样不受
        // 焦点导航开关门控；执行面不认领（AI 模块关着）时按键继续往下走。
        final KeyEventResult commandResult = _handleGlobalCommand(
          registry,
          event,
          openAiAssistant: openAiAssistant,
          openPendingCards: openPendingCards,
        );
        if (commandResult == KeyEventResult.handled) return commandResult;
        // 页面滚动六件套（默认 PageUp/PageDown、↑/↓、Home/End）。同样**不受**
        // [focusNavigationEnabled] 门控——「用键盘滚页面」与实验性焦点导航无关，
        // 默认安装就得能用；方向键与焦点导航的让位规则见 [_handleGlobalScroll]。
        final KeyEventResult scrollResult = _handleGlobalScroll(
          navigatorKey,
          registry,
          event,
        );
        if (scrollResult == KeyEventResult.handled) return scrollResult;
      }
      // BUG-1266：走到这里说明**没有任何**处理器认领这次手柄按键。带系统兜底的键
      // （B → BACK、X → DEL、Y → SPACE、Start/L3/R3 → DPAD_CENTER、Select → MENU）
      // 必须就地消费，绝不能放行——见 [gamepadSystemFallbackMustBeSwallowed]。
      if (gamepadSystemFallbackMustBeSwallowed(event)) {
        return KeyEventResult.handled;
      }
      // 注册表未注入（widget 测试直接调本 wrapper，不带 registry）时的降级：按裸
      // Escape 退一层。生产路径永远带 registry，走上面那条可改键的 globalBack；
      // 这里只是让「不关心快捷键」的测试宿主仍有键盘退出能力，不是第二条产品路径。
      if (registry == null) {
        return _handleEscapeWithoutRegistry(navigatorKey, event);
      }
      return KeyEventResult.ignored;
    },
    child: Shortcuts(
      shortcuts: shortcuts,
      // 鼠标绑定的兜底派发层（见 [_handleGlobalPointerDown]）。注册表缺席时（widget
      // 测试直接调本 wrapper）整层不挂，与键盘侧「无 registry 只留裸 Escape 降级」
      // 同口径：没有绑定表就没有可派发的动作，挂个空监听只会白白进命中路径。
      //
      // `translucent`：本层不画任何东西，默认的 deferToChild 会让它在子树没命中时
      // 也收不到事件（例如页面空白区）。旁听式监听必须自己占住命中，但它既不进手势
      // 竞技场也不消费事件，下层照常收到同一次按下——点击 / 划词 / 拖拽零影响。
      // [ShortcutBindingScope] 把注册表递给子树里所有 [ContextMenuTrigger]
      // （二十余处右键菜单的唯一触发口）。它只在指针按下的那一瞬间被读一次
      // （`getInheritedWidgetOfExactType`，不建立依赖），故改键不会引发任何重建。
      // 与下面的 Listener 同一个 `registry == null` 门：没有绑定表就回退到硬绑
      // 右键的历史行为（见 kContextMenuFallbackButton），测试宿主无需搭注册表。
      child: registry == null
          ? child
          : ShortcutBindingScope(
              registry: registry,
              child: Builder(
                builder: (BuildContext context) => Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (PointerDownEvent event) =>
                      _handleGlobalPointerDown(
                        context,
                        navigatorKey,
                        registry,
                        event,
                        openAiAssistant,
                        openPendingCards,
                      ),
                  child: child,
                ),
              ),
            ),
    ),
  );
}
