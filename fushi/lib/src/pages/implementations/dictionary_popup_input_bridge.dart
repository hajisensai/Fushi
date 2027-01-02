import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, PhysicalKeyboardKey;

import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart';

// [resolveDictionaryPopupInputToken] 的返回类型，宿主直接用。
export 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show SurfaceShortcutHit;

/// 查词弹窗（纯原生 WebView）要交回宿主页面的输入集合。
///
/// 为什么需要它（BUG-1071 复诉的根因）：弹窗是原生平台视图，指针一旦落在它上面
/// （点词后弹窗就贴在光标旁，这是**常态**而非例外），键盘与鼠标事件全部只存在于
/// 弹窗的 DOM 里——宿主页面的 Flutter `Focus` / `Listener` 都收不到。于是：
/// * 「关闭词典」的**鼠标键**：宿主唯一的鼠标消费者是正文 WebView 的
///   `onPointerSeek`，只覆盖「点在弹窗矩形**之外**的正文区」。指针在弹窗上按侧键
///   ⇒ 事件被弹窗吃掉 ⇒ 完全无反应。
/// * 「关闭词典」的**键盘键**：BUG-1071 只在弹窗渲染那一刻把 Flutter 焦点抢回正文。
///   用户与弹窗交互一次（滚动看释义 / 点释义 / 点发音）OS 焦点就回到弹窗 ⇒ 之后
///   按键必然失效，表现为「时灵时不灵」。
///
/// 原有的转发桥（`onHostNavigationKey`）被 `capturesDictionaryPopupNavigationKeys`
/// 门控成**漫画页专属**，且键表硬编码 `ArrowLeft/ArrowRight/Escape` 三个值、不跟随
/// 用户改键。本 spec 把它一般化：宿主声明「哪些动作要在弹窗内也生效」，token 表由
/// 注册表**当前**绑定实时导出，键盘与鼠标同一条通道。
@immutable
class DictionaryPopupInputSpec {
  const DictionaryPopupInputSpec({
    this.keyTokens = const <String>[],
    this.mouseButtons = const <int>[],
  });

  /// 键盘 token（[InputBinding.serialize] 原样），如 `Escape` / `Ctrl+KeyD`。
  final List<String> keyTokens;

  /// `MouseEvent.button`（1=中键 / 2=右键 / 3=后退 / 4=前进）。
  final List<int> mouseButtons;

  /// 空 spec = 宿主不要求弹窗交回任何输入（基类默认）。仍会注入脚本以**清空**
  /// 热槽 WebView 上残留的旧 token 表，故不能拿它当「跳过注入」的信号。
  bool get isEmpty => keyTokens.isEmpty && mouseButtons.isEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DictionaryPopupInputSpec &&
          listEquals(keyTokens, other.keyTokens) &&
          listEquals(mouseButtons, other.mouseButtons);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(keyTokens), Object.hashAll(mouseButtons));

  @override
  String toString() =>
      'DictionaryPopupInputSpec(keys: $keyTokens, mouse: $mouseButtons)';
}

/// 把 [actions] 的**当前**键盘/鼠标绑定导出成弹窗 token 表，并恒带上查词弹窗自己四个
/// 动作（[ShortcutScope.dictionaryPopup]）的键盘绑定。
///
/// 顺序：弹窗动作在前，其后按 [actions] 的迭代序 + 各自绑定序，稳定可比较（widget 的
/// `didUpdateWidget` 靠 spec 相等性决定要不要重新注入，顺序抖动会造成无谓的重复注入）。
/// 同一 token 在多个 action 上重复绑定时只保留一次。
///
/// **弹窗动作的键必须交回宿主**（BUG-5968）：app 内宿主给 popup.js 注入的键盘绑定是
/// `null`（同一次按键不能让 JS 与 Flutter 各制一张卡，Dart 是唯一消费者），所以弹窗持焦
/// 时它的键只能经这座桥回到宿主，再按宿主界面的分派计划解析——计划里弹窗是一层条件
/// 覆盖层，命中就在弹窗上执行（[resolveDictionaryPopupInputToken]）。此前这里反而把弹窗
/// 的键从转发表里**减掉**，指望 JS 自己处理，于是弹窗一持焦，词条导航 / 制卡 / 发音的
/// 键盘绑定就全部失效。与宿主动作撞键时谁赢由计划里覆盖层的位置决定，这里不判。
DictionaryPopupInputSpec dictionaryPopupInputSpecFor({
  required FushiShortcutRegistry registry,
  required Iterable<ShortcutAction> actions,
}) {
  final List<String> keys = <String>[];
  final List<int> buttons = <int>[];
  for (final ShortcutAction action in <ShortcutAction>[
    ...ShortcutAction.actionsForScope(ShortcutScope.dictionaryPopup),
    ...actions,
  ]) {
    final ShortcutBindingSet bindings = registry.bindingsFor(action);
    for (final InputBinding kb in bindings.keyboardBindings) {
      final String token = kb.bridgeToken;
      if (!keys.contains(token)) keys.add(token);
    }
    for (final MouseBinding mb in bindings.mouseBindings) {
      if (!buttons.contains(mb.button)) buttons.add(mb.button);
    }
  }
  return DictionaryPopupInputSpec(
    keyTokens: List<String>.unmodifiable(keys),
    mouseButtons: List<int>.unmodifiable(buttons),
  );
}

/// 在 [base] 末尾追加「弹窗可见时也要关弹窗并翻页」的裸 ← / → token（反馈
/// uz_2m0E_Eu ③：小说跟漫画走，查词弹窗开着时左右键关弹窗并翻页）。
///
/// 为什么不直接把翻页动作放进宿主的 `dictionaryPopupForwardedActions`：那会把翻页
/// 动作的**全部**键位（PageDown / ↓ / 空格 …）都从弹窗里截走，弹窗就没法用这些键
/// 滚动释义。本统一只针对左右键，所以只追加 ← / →，且只在该键此刻在宿主 [surface]
/// 上仍解析成 [pageTurnActions] 之一时追加——用户把左右键改绑到别处，弹窗里的左右键
/// 原样留给弹窗。判定按弹窗**可见**时的计划（含查词弹窗覆盖层）：用户把 ← / → 绑给了
/// 弹窗动作、且该界面的覆盖层排在页面层之前时，它此刻解析成弹窗动作而不是翻页，不追加
/// （它已作为弹窗动作的键在表里）。
DictionaryPopupInputSpec withPopupArrowPageTurnKeys(
  DictionaryPopupInputSpec base, {
  required FushiShortcutRegistry registry,
  required ShortcutSurface surface,
  required Set<ShortcutAction> pageTurnActions,
}) {
  final List<String> keys = List<String>.of(base.keyTokens);
  for (final LogicalKeyboardKey arrow in const <LogicalKeyboardKey>[
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  ]) {
    // 本表只在弹窗可见时生效，故显式按「弹窗可见」的层序问（不读运行时可见性：spec
    // 在弹窗显示之前就要算好注入）。
    final ShortcutAction? bound = registry.resolveInLayers(
      surface.resolutionLayers(dictionaryPopupVisible: true),
      KeyboardShortcutInput(arrow, modifiers: const <ModifierKey>{}),
    );
    if (!pageTurnActions.contains(bound)) continue;
    final String token = InputBinding(key: arrow).bridgeToken;
    if (keys.contains(token)) continue;
    keys.add(token);
  }
  if (keys.length == base.keyTokens.length) return base;
  return DictionaryPopupInputSpec(
    keyTokens: List<String>.unmodifiable(keys),
    mouseButtons: base.mouseButtons,
  );
}

/// 宿主转发集合里**含**翻页动作时的弹窗输入表（漫画，BUG-5364）：鼠标键按
/// [forwardedActions] 全量交回（侧键关弹窗的落地判据不变），键盘只交回非翻页动作的
/// 键位，翻页动作只经 [withPopupArrowPageTurnKeys] 追加裸 ← / →——翻页的其余键位
/// （PageDown / ↓ / ↑ / 空格）留给弹窗滚动释义，与小说同一条规则。
DictionaryPopupInputSpec dictionaryPopupInputSpecArrowPageTurn({
  required FushiShortcutRegistry registry,
  required ShortcutSurface surface,
  required Set<ShortcutAction> forwardedActions,
  required Set<ShortcutAction> pageTurnActions,
}) {
  final DictionaryPopupInputSpec full = dictionaryPopupInputSpecFor(
    registry: registry,
    actions: forwardedActions,
  );
  final DictionaryPopupInputSpec nonTurn = dictionaryPopupInputSpecFor(
    registry: registry,
    actions: forwardedActions.difference(pageTurnActions),
  );
  return withPopupArrowPageTurnKeys(
    DictionaryPopupInputSpec(
      keyTokens: nonTurn.keyTokens,
      mouseButtons: full.mouseButtons,
    ),
    registry: registry,
    surface: surface,
    pageTurnActions: pageTurnActions,
  );
}

/// 弹窗回传的 token 还原成一次输入（`Mouse<n>` → 鼠标，其余 → 键盘），不认识返回
/// null。键盘与鼠标 token 的取值域天然不相交（`MouseBinding.deserialize('Escape')` 与
/// `InputBinding.deserialize('Mouse3')` 都是 null），故先试哪个都一样，不需要额外的
/// 类型标记位。[resolveDictionaryPopupInputToken] 与 [routeDictionaryPopupInputToken]
/// 共用这一份还原，两条落地不会对同一个 token 各认各的。
ShortcutInput? dictionaryPopupTokenInput(String token) {
  final MouseBinding? mouse = MouseBinding.deserialize(token);
  if (mouse != null) return MouseShortcutInput(mouse.button);
  final InputBinding? keyboard = InputBinding.fromBridgeToken(token);
  if (keyboard != null) return KeyboardShortcutInput.binding(keyboard);
  return null;
}

/// 弹窗回传的 token → 命中（token 经 [dictionaryPopupTokenInput] 还原）。
///
/// 解析走的是与键盘路径**同一个** `resolve*`，所以改键对两条路径同时生效——旧桥
/// 把键名硬编码在 JS 里，改键后 WebView 持焦时仍按老键位响应。
///
/// 按宿主 [surface] 的分派计划解析，与页面派发路径同一张表（页面专属键优先，其后
/// 才是「返回上一级」）。每个宿主界面都含 universal 层：默认的 Esc 关词典在**弹窗
/// 持焦时**也走得到 globalBack——BUG-1071 修好的正是这条弹窗持焦路径，不能重开。
///
/// 键盘与鼠标 token 都经共享入口 [resolveSurfaceShortcut] 解析：计划里的查词弹窗
/// 覆盖层参与，命中弹窗动作（词条导航 / 制卡 / 发音）就地在弹窗上执行并返回
/// `ranOnPopup: true`，宿主据此直接认领、不再按自己的动作处理（键盘 BUG-5968；鼠标在
/// 弹窗 scope 开鼠标通道后同一条路）。与页面撞键时谁赢由覆盖层在计划里的位置决定。
SurfaceShortcutHit? resolveDictionaryPopupInputToken({
  required FushiShortcutRegistry registry,
  required String token,
  required ShortcutSurface surface,
}) {
  final ShortcutInput? input = dictionaryPopupTokenInput(token);
  if (input == null) return null;
  return resolveSurfaceShortcut(registry, surface, input);
}

/// 弹窗回传 token 在宿主侧的统一落地点（[DictionaryPopupInputSpec] 的另一端）。
///
/// 每个 app 内宿主都要接这座桥，不论它有没有声明自己的界面：弹窗自己的四个动作（词条
/// 导航 / 制卡 / 发音）在弹窗持焦时只能经这里回到 Dart（app 内 popup.js 的键盘判定是
/// 关的）。声明了界面的宿主（[hostSurface] 非 null）交给它自己的 [onHostToken]——那里
/// 经 [resolveDictionaryPopupInputToken] 按界面计划解析，弹窗动作同样落在覆盖层上；没
/// 声明界面的宿主（首页各 tab、texthooker……）只问弹窗覆盖层（BUG-5968），键盘与鼠标
/// token 一样。
///
/// 「弹窗设置」面板开着时，焦点常还在弹窗里：弹窗自己的动作照常，其余（关弹窗、翻页、返回）一律
/// 先关面板，不碰弹窗与页面。
///
/// 弹窗可见时鼠标按下的两个落点都经这里：弹窗表面回传的 token，与 barrier 上的非主键
/// （宿主 `onDismissBarrierNonPrimaryButton`）。后者此前直接调 [onHostToken]，没声明
/// 界面的宿主那里恒 false——弹窗动作的鼠标键在弹窗上按得动、移开一点就失效。
bool routeDictionaryPopupInputToken({
  required FushiShortcutRegistry registry,
  required String token,
  required ShortcutSurface? hostSurface,
  required bool Function(String token) onHostToken,
}) {
  final ShortcutInput? input = dictionaryPopupTokenInput(token);
  if (LookupOverlayNavigator.hasActivePanel) {
    return (input != null && tryDictionaryPopupShortcut(registry, input)) ||
        LookupOverlayNavigator.popActivePanel();
  }
  if (hostSurface != null) return onHostToken(token);
  return input != null && tryDictionaryPopupShortcut(registry, input);
}

/// 弹窗表面的**指针**由谁第一手拥有：Flutter 宿主，还是原生 WebView。
///
/// BUG-1269 复诉的根因就在这条分界上，两侧的输入模型是真实不同的：
/// * **Windows**：fork 的 `flutter_inappwebview_windows` 用 WebView2 的
///   composition controller（无窗口 visual hosting），WebView **没有自己的输入
///   窗口**——指针先到 Flutter 的 [Listener]，再由 fork 逐个转发给 WebView2。而它
///   的 `PointerButton` 枚举只有 `{none, primary, secondary, tertiary}`：鼠标**侧键**
///   （后退/前进）在 `_getButton` 里折成 `none`，native 侧落到 default，于是侧键在
///   到达 WebView2 之前就被整条丢弃。JS 桥再正确也收不到一个 `Mouse3`/`Mouse4`
///   ——绑到侧键的「关闭词典」在弹窗表面**永远**无反应。既然指针本来就先经过
///   Flutter，正确的做法不是让 native 把它送进 WebView 再绕回来（那还会顺带打开
///   Chromium 的「侧键=历史后退」默认行为，阅读器正文换章有历史，会乱跳），而是
///   让宿主在 Flutter 侧就地消费。
/// * **Android / iOS / macOS / Linux**：WebView 是真正的原生视图，指针被它直接吃掉，
///   Flutter 的 [Listener] 根本收不到 —— 只能靠弹窗内的 JS 桥回传。
///
/// 所以这不是「平台特例分支」，而是指针所有权的事实：谁先拿到事件，谁负责分发。
/// 两条路**互斥**，故 [dictionaryPopupInputBridgeScript] 在宿主拥有指针时不装鼠标
/// 监听——否则中键/右键会被两条路各触发一次（关词典幂等看不出来，漫画翻页会翻两页）。
/// 判据已提升为共享的 [hostOwnsWebViewPointerInput]（漫画正文 WebView 也要按同一条
/// 事实决定装不装 JS 鼠标监听）。此处保留同名薄封装，调用点与既有测试不变。
bool get hostOwnsDictionaryPopupPointerInput => hostOwnsWebViewPointerInput;

/// Flutter 焦点落在弹窗子树里时，把命中 [spec] 的按键折成与 JS 桥**完全同形**的
/// token（`Escape` / `Ctrl+KeyD`），未命中返回 null。
///
/// BUG-1347 键盘那一半：JS 桥只在「弹窗 DOM 真能收到 keydown」的平台生效，Windows 的
/// 无窗口 WebView2 收不到（fork 不转发键盘）。但那里的按键**一定**会到 Flutter，问题
/// 只是**到不了宿主页面的 `Focus`**：视频/首页查词把整棵浮层挂在**根 Overlay**
/// （为了盖过 media_kit 全屏路由），焦点一旦进入浮层子树，`KeyEvent` 的冒泡链是
/// 根 Overlay → Navigator → App，**永远不经过宿主页面那个 `Focus(onKeyEvent:)`**。
/// 用户点了弹窗里的词（唤出嵌套层）之后焦点正好就在那里——这就是「第一层有效、
/// 嵌套无效」：第一层是从页面里点出来的、焦点还在页面上。
///
/// 所以在弹窗层自己挂一个 `Focus` 接住它，折成同一个 token 交回宿主。与 JS 桥天然
/// **互斥**：按键只会到达其中一个（DOM 收得到键的平台，Flutter 焦点就不在浏览器外面），
/// 故不需要平台判据——谁收到谁转发。
///
/// 用的是与 [dictionaryPopupInputSpecFor] 生成键表**同一个** [InputBinding.serialize]，
/// 所以两边的字符串必然对齐，不存在「表里写 A、运行时折出 B」的漂移。
String? dictionaryPopupKeyToken({
  required LogicalKeyboardKey key,
  required Set<ModifierKey> modifiers,
  required DictionaryPopupInputSpec spec,
  PhysicalKeyboardKey? physicalKey,
}) {
  if (spec.keyTokens.isEmpty) return null;
  final String raw = InputBinding(key: key, modifiers: modifiers).bridgeToken;
  if (spec.keyTokens.contains(raw)) return raw;
  if (physicalKey != null) {
    final LogicalKeyboardKey normalized = InputBinding.normalizeCapturedKey(
      logicalKey: key,
      physicalKey: physicalKey,
    );
    if (normalized != key) {
      final String norm = InputBinding(
        key: normalized,
        modifiers: modifiers,
      ).bridgeToken;
      if (spec.keyTokens.contains(norm)) return norm;
    }
  }
  return null;
}

/// 查词弹窗**顶栏里的 Flutter 控件**（阅读器有声控制、视频收藏星标等按钮）持键盘焦点时
/// 归控件自己的键：方向键做按钮间焦点遍历，Enter / 空格激活。此时宿主键盘通道
/// （`DictionaryPopupLayer` 的 `onHostInputToken`）不截走这些键——否则宿主把 ← / →
/// 转发成「关弹窗并翻页」（反馈 uz_2m0E_Eu ③）后，键盘光标从弹窗正文顶端上移进顶栏、
/// 再按左右切按钮，会变成关掉弹窗翻页。弹窗正文（WebView）持焦时不受影响。
bool dictionaryPopupTopBarOwnsKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.arrowLeft ||
    key == LogicalKeyboardKey.arrowRight ||
    key == LogicalKeyboardKey.arrowUp ||
    key == LogicalKeyboardKey.arrowDown ||
    key == LogicalKeyboardKey.enter ||
    key == LogicalKeyboardKey.numpadEnter ||
    key == LogicalKeyboardKey.space;

/// 指针落在弹窗表面时，把命中 [spec] 的鼠标按下折成与 JS 桥**完全同形**的 token
/// （`Mouse1`/`Mouse2`/`Mouse3`/`Mouse4`），未命中返回 null。
///
/// 复用同一套 token 而不是另开一条「宿主鼠标」通道，是为了让两条路径最终汇进同一个
/// [resolveDictionaryPopupInputToken] → 同一个宿主落地入口：改键、scope 减法、动作
/// 分发全都只有一份实现。纯函数，供守卫直接断言。
String? dictionaryPopupPointerToken({
  required int buttons,
  required DictionaryPopupInputSpec spec,
}) {
  final int? domButton = domMouseButtonFromPointerButtons(buttons);
  if (domButton == null) return null;
  if (!spec.mouseButtons.contains(domButton)) return null;
  return 'Mouse$domButton';
}

/// 生成注入弹窗 WebView 的桥脚本。
///
/// 长按不转发（`forwardRepeats: false`）：关词典是一次性动作，按住 Esc 不该关掉
/// 整条弹窗栈里的每一层。`stopPropagation` 打开：这些键既然已经交给宿主，就不能
/// 再让 popup.js 自己的监听（词条导航 / 制卡）二次响应同一次按下。
///
/// [hostOwnsPointer] 为 true（Windows，见 [hostOwnsDictionaryPopupPointerInput]）时
/// **不装**鼠标监听：那里的指针由宿主的 [Listener] 第一手拥有并分发，弹窗内再装一份
/// 就是同一次按下走两条路。默认按运行平台取值，测试可显式传入。
String dictionaryPopupInputBridgeScript(
  DictionaryPopupInputSpec spec, {
  bool? hostOwnsPointer,
}) {
  final bool byHost = hostOwnsPointer ?? hostOwnsDictionaryPopupPointerInput;
  return webViewKeyBridgeScript(
    handlerName: PopupBridge.hostInputToken.wireName,
    keys: spec.keyTokens,
    // 宿主拥有指针时连**表**也下发空的，不只是不装 listener：热槽 WebView 跨查词
    // 长期存活，万一某次注入曾装过鼠标监听，空表让它永远不命中（表每次注入都覆盖）。
    mouseButtons: byHost ? const <int>[] : spec.mouseButtons,
    installMouseListeners: !byHost,
    deferToPopupModal: true,
    forwardRepeats: false,
    stopPropagation: true,
  );
}
