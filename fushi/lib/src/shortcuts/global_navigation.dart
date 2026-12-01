import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:macos_window_utils/macos_window_utils.dart'
    show WindowManipulator;
import 'package:window_manager/window_manager.dart';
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
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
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
  FushiShortcutRegistry registry,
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
  FushiShortcutRegistry registry,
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
      focusedEditableText() == null) {
    final PageScrollRequest? request = _appRootActions(
      registry,
      event,
    ).map(pageScrollRequestFor).whereType<PageScrollRequest>().firstOrNull;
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
///
/// [action] 是 app 根分派计划在焦点导航层上的命中（null = 这个键没绑焦点动作）。
KeyEventResult _handleGlobalFocusNavigation(
  GlobalKey<NavigatorState> navigatorKey,
  FushiShortcutRegistry registry,
  KeyEvent event, {
  required ShortcutAction? action,
  required bool focusNavigationEnabled,
}) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return KeyEventResult.ignored;
  }
  final Set<ModifierKey> modifiers = _pressedModifiers();
  final EditableText? editable = focusedEditableText();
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

/// 一次键事件在 app 根分派计划（[ShortcutSurface.appRoot]）上的逐层命中：先按键盘
/// 绑定，再按手柄绑定补上（Android 的手柄按钮以 `gameButton*` 键事件到达这里，桌面
/// 轮询走 `GamepadService`，同一张表）。
///
/// TODO-847: IME 激活时 logicalKey 被改写成 process，传 physicalKey 让 registry
/// 走物理键回退；文本框 composing 时传 null 关闭回退。
List<ShortcutAction> _appRootActions(
  FushiShortcutRegistry registry,
  KeyEvent event,
) {
  final List<ShortcutAction> actions = registry.resolveAll(
    ShortcutSurface.appRoot,
    KeyboardShortcutInput(
      event.logicalKey,
      modifiers: _pressedModifiers(),
      physicalKey: focusedEditableText() == null ? event.physicalKey : null,
    ),
  );
  final GamepadButton? gamepad = GamepadButton.fromKeyEvent(event);
  if (gamepad == null) return actions;
  return <ShortcutAction>{
    ...actions,
    ...registry.resolveAll(
      ShortcutSurface.appRoot,
      GamepadShortcutInput(gamepad),
    ),
  }.toList(growable: false);
}

/// [event] 已由 app 根分派计划解析成 [ShortcutAction.globalBack]。
KeyEventResult _handleGlobalBack(
  GlobalKey<NavigatorState> navigatorKey,
  KeyEvent event,
) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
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

Widget wrapWithGlobalNavigation({
  required GlobalKey<NavigatorState> navigatorKey,
  required Widget child,
  bool focusNavigationEnabled = true,
  required FushiShortcutRegistry registry,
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
      // app 根兜底：按分派计划 [ShortcutSurface.appRoot] 逐层解析（返回上一级 →
      // 焦点导航 → 整页滚动 → global 命令），与桌面手柄 `GamepadService` 同一张表、
      // 同一个顺序。某层的执行体让路（ignored）就问下一层——焦点导航的裸方向键在
      // 没有移焦目标时就是这样把键让给整页滚动的。
      //   · 返回上一级（TODO-700 T1）：仅对未自解析 globalBack 的页面（设置/对话框）
      //     生效，home/reader/manga/video 已在更近的处理器消费；
      //   · 焦点导航（反馈 bjPjRHsaUy）：裸方向键仍受 [focusNavigationEnabled] 门控
      //     （既有契约），用户另加的移焦键不受（与手柄 dpad 同档）；没绑焦点动作的裸
      //     方向键在焦点导航层的位置按物理方向兜底（Never break userspace）；
      //   · 全屏（TODO-1093 / BUG-1886）、AI 助手 / 待发卡片（D4 ②）、整页滚动：
      //     **不受 [focusNavigationEnabled] 门控**（BUG-1266 同理），执行面不认领时
      //     按键继续往下走。
      bool focusTried = false;
      KeyEventResult focusWith(ShortcutAction? action) {
        focusTried = true;
        return _handleGlobalFocusNavigation(
          navigatorKey,
          registry,
          event,
          action: action,
          focusNavigationEnabled: focusNavigationEnabled,
        );
      }

      for (final ShortcutAction action in _appRootActions(registry, event)) {
        if (!focusTried && action.scope == ShortcutScope.global) {
          if (focusWith(null) == KeyEventResult.handled) {
            return KeyEventResult.handled;
          }
        }
        final KeyEventResult result = switch (action) {
          ShortcutAction.globalBack => _handleGlobalBack(navigatorKey, event),
          ShortcutAction.globalToggleFullscreen =>
            _handleGlobalToggleFullscreen(event),
          ShortcutAction.globalOpenAiAssistant ||
          ShortcutAction.globalOpenPendingCards => _handleGlobalCommand(
            event,
            action,
            openAiAssistant: openAiAssistant,
            openPendingCards: openPendingCards,
          ),
          _ when action.scope == ShortcutScope.gamepad => focusWith(action),
          _ when pageScrollRequestFor(action) != null => _handleGlobalScroll(
            navigatorKey,
            event,
            action,
          ),
          _ => KeyEventResult.ignored,
        };
        if (result == KeyEventResult.handled) return result;
      }
      if (!focusTried && focusWith(null) == KeyEventResult.handled) {
        return KeyEventResult.handled;
      }
      // BUG-1266：走到这里说明**没有任何**处理器认领这次手柄按键。带系统兜底的键
      // （B → BACK、X → DEL、Y → SPACE、Start/L3/R3 → DPAD_CENTER、Select → MENU）
      // 必须就地消费，绝不能放行——见 [gamepadSystemFallbackMustBeSwallowed]。
      if (gamepadSystemFallbackMustBeSwallowed(event)) {
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: Shortcuts(
      shortcuts: shortcuts,
      // 鼠标绑定的兜底派发层（见 [_handleGlobalPointerDown]）。
      //
      // `translucent`：本层不画任何东西，默认的 deferToChild 会让它在子树没命中时
      // 也收不到事件（例如页面空白区）。旁听式监听必须自己占住命中，但它既不进手势
      // 竞技场也不消费事件，下层照常收到同一次按下——点击 / 划词 / 拖拽零影响。
      // [ShortcutBindingScope] 把注册表递给子树里所有 [ContextMenuTrigger]
      // （二十余处右键菜单的唯一触发口）。它只在指针按下的那一瞬间被读一次
      // （`getInheritedWidgetOfExactType`，不建立依赖），故改键不会引发任何重建。
      // 注册表必传（BUG-5644）：宿主恒在，没有「缺席回落硬绑键」的第二条路径。
      child: ShortcutBindingScope(
        registry: registry,
        child: Builder(
          builder: (BuildContext context) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (PointerDownEvent event) => _handleGlobalPointerDown(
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
