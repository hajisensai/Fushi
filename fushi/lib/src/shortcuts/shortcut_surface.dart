/// 快捷键**分派计划**的唯一登记处：每个界面（[ShortcutSurface]）按什么顺序解析哪些
/// scope、谁兜底、谁抢占。
///
/// 运行时解析（[FushiShortcutRegistry.resolve] / [FushiShortcutRegistry.resolveAll]）
/// 与冲突检测（[FushiShortcutRegistry.findConflict]）**都只读这一张表**。此前两边各有
/// 一份手写真相：页面用 `resolveKeyboard(scope: A) ?? resolveKeyboard(scope: B)` 的
/// `??` 链决定优先级，冲突检测读另一张 `coactiveScopes` 表，再在检测侧补两份「抢占
/// 名单」、在解析侧补「只认全屏键」之类的特例函数——每出现一种新的遮蔽关系两边就漂一
/// 次（漫画页按 manga → universal → global 解析，冲突检测却以为 manga 自成一组，于是
/// 用户给 global 动作绑了与 manga 相同的键，设置页不报、漫画页里静默失效）。
///
/// 新增页面或新增一层优先级，**只改 [ShortcutSurface.layers] 一处**；按 scope 解析的
/// 入口在注册表里是私有的，页面没有绕开本表的途径。持久化的 scope / action 名不变。
library;

import 'dart:collection' show UnmodifiableListView;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';

/// 一次待解析的物理输入。键盘 / 手柄 / 鼠标共用同一个解析实现，差别只在
/// [channel] 与要依次比对的绑定探针 [probes]。
@immutable
sealed class ShortcutInput {
  const ShortcutInput();

  ShortcutChannel get channel;

  /// 依次比对的绑定值（与 [ShortcutBindingSet] 里该通道的元素同型）。键盘有两枚：
  /// 精确的逻辑键 + 物理键回退（见 [KeyboardShortcutInput]）；其余通道只有一枚。
  List<Object> get probes;
}

/// 键盘输入。
///
/// [physicalKey] 非 null 时，精确匹配落空后按 [InputBinding.normalizeCapturedKey]
/// 把表外逻辑键收拢回表内键再比一次（BUG-2948：macOS 上 Shift+/ 报 `question`；
/// TODO-847：IME 把 logicalKey 改写成 process）。文本框 composing 时调用方传 null
/// 关闭回退。物理回退仅对 US-QWERTY 物理布局正确。
final class KeyboardShortcutInput extends ShortcutInput {
  const KeyboardShortcutInput(
    this.key, {
    required this.modifiers,
    this.physicalKey,
  });

  /// WebView 键桥 / 查词弹窗回传的 token 已是表内键名，不需要物理回退。
  KeyboardShortcutInput.binding(InputBinding binding)
    : this(binding.key, modifiers: binding.modifiers);

  final LogicalKeyboardKey key;
  final Set<ModifierKey> modifiers;
  final PhysicalKeyboardKey? physicalKey;

  @override
  ShortcutChannel get channel => ShortcutChannel.keyboard;

  @override
  List<Object> get probes {
    final InputBinding exact = InputBinding(key: key, modifiers: modifiers);
    final PhysicalKeyboardKey? physical = physicalKey;
    if (physical == null) return <Object>[exact];
    final LogicalKeyboardKey normalized = InputBinding.normalizeCapturedKey(
      logicalKey: key,
      physicalKey: physical,
    );
    if (normalized == key) return <Object>[exact];
    return <Object>[exact, InputBinding(key: normalized, modifiers: modifiers)];
  }
}

/// 手柄按钮输入。
final class GamepadShortcutInput extends ShortcutInput {
  const GamepadShortcutInput(this.button);

  final GamepadButton button;

  @override
  ShortcutChannel get channel => ShortcutChannel.gamepad;

  @override
  List<Object> get probes => <Object>[GamepadBinding(button)];
}

/// 鼠标按钮输入（DOM `MouseEvent.button` 口径：1=中键 / 2=右键 / 3=后退 / 4=前进）。
final class MouseShortcutInput extends ShortcutInput {
  const MouseShortcutInput(this.button);

  final int button;

  @override
  ShortcutChannel get channel => ShortcutChannel.mouse;

  @override
  List<Object> get probes => <Object>[MouseBinding(button)];
}

/// 滚轮输入：一次滚动的方向 + 此刻按住的修饰键（与 [WheelBinding] 同形）。
///
/// 滚轮没有按下 / 抬起，一次 `PointerScrollEvent` 就是一次输入；方向一律经
/// [WheelDirection.fromScrollDy] 折叠（设置页录制同一个函数）。目前只有查词弹窗矩形
/// 之外的滚轮（`LookupDismissBarrier`）在 Dart 侧解析它：弹窗矩形之内的滚轮先到弹窗
/// WebView，由 popup.js 按注入的绑定自己判定。
final class WheelShortcutInput extends ShortcutInput {
  const WheelShortcutInput(this.direction, {required this.modifiers});

  final WheelDirection direction;
  final Set<ModifierKey> modifiers;

  @override
  ShortcutChannel get channel => ShortcutChannel.wheel;

  @override
  List<Object> get probes => <Object>[
    WheelBinding(direction, modifiers: modifiers),
  ];
}

/// 一条绑定（[InputBinding] / [GamepadBinding] / [MouseBinding] / [WheelBinding]）
/// 落在哪条通道；不是绑定值时抛 [ArgumentError]。设置页、操作目录与注册表共用这一份。
ShortcutChannel shortcutBindingChannel(Object binding) => switch (binding) {
  InputBinding() => ShortcutChannel.keyboard,
  GamepadBinding() => ShortcutChannel.gamepad,
  MouseBinding() => ShortcutChannel.mouse,
  WheelBinding() => ShortcutChannel.wheel,
  _ => throw ArgumentError.value(binding, 'binding', 'unknown binding'),
};

/// [set] 在 [channel] 上的绑定（类型擦成 Object 的只读视图，与
/// [ShortcutInput.probes] 同型，便于通道无关的比对与增删）。
List<Object> shortcutBindingsInChannel(
  ShortcutBindingSet set,
  ShortcutChannel channel,
) => UnmodifiableListView<Object>(switch (channel) {
  ShortcutChannel.keyboard => set.keyboardBindings,
  ShortcutChannel.gamepad => set.gamepadBindings,
  ShortcutChannel.mouse => set.mouseBindings,
  ShortcutChannel.wheel => set.wheelBindings,
});

/// 把 [set] 的 [channel] 通道整体换成 [bindings]，其余通道原样保留。
ShortcutBindingSet shortcutBindingSetWithChannel(
  ShortcutBindingSet set,
  ShortcutChannel channel,
  List<Object> bindings,
) => switch (channel) {
  ShortcutChannel.keyboard => set.copyWith(
    keyboardBindings: List<InputBinding>.unmodifiable(
      bindings.whereType<InputBinding>(),
    ),
  ),
  ShortcutChannel.gamepad => set.copyWith(
    gamepadBindings: List<GamepadBinding>.unmodifiable(
      bindings.whereType<GamepadBinding>(),
    ),
  ),
  ShortcutChannel.mouse => set.copyWith(
    mouseBindings: List<MouseBinding>.unmodifiable(
      bindings.whereType<MouseBinding>(),
    ),
  ),
  ShortcutChannel.wheel => set.copyWith(
    wheelBindings: List<WheelBinding>.unmodifiable(
      bindings.whereType<WheelBinding>(),
    ),
  ),
};

/// 一层由谁派发。
enum ShortcutLayerDispatch {
  /// 先于界面自身的焦点树就把键拿走的层：`globalExternal` 的键盘绑定是 win32
  /// `RegisterHotKey`（全系统吞键），手柄绑定由 `GamepadService` 排在页面 Actions
  /// 之前派发。它们由各自的派发器经 [ShortcutSurface.globalExternal] 解析，这里
  /// 登记进各界面只为让冲突检测看见「它会抢走这个界面的键」。
  preempt,

  /// 界面自己的处理器无条件解析的层（[FushiShortcutRegistry.resolve] 走这些层，外加
  /// 调用方声明弹窗可见时的 [overlay] 层）。
  surface,

  /// 条件覆盖层：只在某个浮层可见时生效的层。目前只有查词弹窗层（弹窗可见时按
  /// dictionaryPopup scope 解析词条导航 / 制卡 / 发音，覆盖该 scope 开放的全部通道：
  /// 键盘、手柄，以及指针在弹窗矩形之外时的滚轮——`LookupDismissBarrier` 经
  /// `resolveDictionaryPopupWheelAction` 按本计划解析；弹窗矩形之内的滚轮先到弹窗
  /// WebView，由 popup.js 自己判定）。它在计划里的**位置**
  /// 由每个界面在自己的层表里写明（阅读器 / 视频页排在页面层**之前**：页面手柄键位
  /// 已占满 dpad 上下 / X / Y，弹窗不先拿键，P2 的默认绑定就结构性不可达；其余界面
  /// 排在页面层**之后**）。运行时不论位置、不论键盘还是手柄都同一条派发：页面处理器
  /// 一律经 `surface_shortcut_dispatch.dart` 的共享入口一次解析
  /// （[ShortcutSurface.resolutionLayers] 的 `dictionaryPopupVisible`），覆盖层按层表
  /// 位置参与，命中就在弹窗上执行；页面层命中但执行体让路（返回未消费）、或界面没有
  /// 页面处理器（[ShortcutSurface.appRoot]）时，由 `GamepadService` /
  /// `wrapWithGlobalNavigation` 经 `tryDictionaryPopupShortcut` 问覆盖层，再落 app 根。
  /// 弹窗自己持焦时按键经弹窗回传 token 交回宿主，宿主按同一张计划解析（BUG-5968）。哪些地方必须走共享
  /// 入口由计划推导（`shortcut_surface_plan_test` 的源码守卫），不按页面名单。
  overlay,

  /// 界面没消费、冒泡到 app 根 `wrapWithGlobalNavigation` / `GamepadService` 兜底的
  /// 层。由 app 根经 [ShortcutSurface.appRoot] 解析，这里登记进各界面同样只为冲突
  /// 检测。
  appRoot,
}

/// 一条登记在案的**有意遮蔽**：在同一界面上 [upper] 先于 [lower] 命中 [binding]
/// 是设计如此，冲突检测不报。
@immutable
class IntentionalShadow {
  const IntentionalShadow(this.lower, this.binding, {required this.reason});

  /// 被遮蔽的动作。
  final ShortcutAction lower;

  /// 共享的那个绑定值（[InputBinding] / [GamepadBinding] / [MouseBinding]）。
  final Object binding;

  /// 为什么这是有意的（写给下一个想删它的人）。
  final String reason;
}

/// 分派计划的一层：一个 scope，可按动作 / 通道收窄。
@immutable
class ScopeLayer {
  const ScopeLayer(
    this.scope, {
    this.only,
    this.pageScroll,
    this.channels,
    this.dispatch = ShortcutLayerDispatch.surface,
    this.yieldsToHigherLayers = false,
    this.intentionalShadows = const <ShortcutAction, List<IntentionalShadow>>{},
  });

  final ShortcutScope scope;

  /// 非 null 时本层只认这些动作（视频页的 global 层只认全屏键，BUG-2462）。
  final Set<ShortcutAction>? only;

  /// 非 null 时本层只认 [ShortcutAction.isPageScroll] 等于它的动作：global scope 按
  /// 这条把「整页滚动」（通用兜底）与「直接做一件事」的命令（全屏 / AI 助手……）
  /// 分到两层。由动作自身的属性推导、不手列名单，新增的 global 动作必落进其中一层，
  /// 不会因为忘了登记而在所有界面上既解析不到、也做不了冲突检测。
  final bool? pageScroll;

  /// 非 null 时本层只在这些通道上生效（阅读器只在鼠标通道上自解析 global）。
  final Set<ShortcutChannel>? channels;

  final ShortcutLayerDispatch dispatch;

  /// 本层是**通用兜底**：被更高层同键遮蔽是设计如此（页面专属键优先），冲突检测
  /// 不报。只给「没有页面专属语义时才轮到」的层开：焦点导航、整页滚动。
  /// 「返回上一级」刻意**不开**——页面把返回键占了，那个页面就退不出去。
  final bool yieldsToHigherLayers;

  /// 本层某个动作对更低层动作的有意遮蔽（键 = 本层的上位动作）。
  final Map<ShortcutAction, List<IntentionalShadow>> intentionalShadows;

  /// [action] 在 [channel] 上是否由本层解析。
  bool covers(ShortcutAction action, ShortcutChannel channel) {
    if (action.scope != scope) return false;
    final Set<ShortcutAction>? onlyActions = only;
    if (onlyActions != null && !onlyActions.contains(action)) return false;
    final bool? onlyPageScroll = pageScroll;
    if (onlyPageScroll != null && action.isPageScroll != onlyPageScroll) {
      return false;
    }
    final Set<ShortcutChannel>? onlyChannels = channels;
    if (onlyChannels != null && !onlyChannels.contains(channel)) return false;
    return action.channels.contains(channel);
  }

  /// 本层在 [channel] 上按声明序参与解析的动作。
  Iterable<ShortcutAction> actionsOn(ShortcutChannel channel) =>
      ShortcutAction.actionsForScope(
        scope,
      ).where((ShortcutAction a) => covers(a, channel));

  ScopeLayer _as(ShortcutLayerDispatch dispatch) => ScopeLayer(
    scope,
    only: only,
    pageScroll: pageScroll,
    channels: channels,
    dispatch: dispatch,
    yieldsToHigherLayers: yieldsToHigherLayers,
    intentionalShadows: intentionalShadows,
  );
}

/// global scope 里的整页滚动（[ShortcutAction.isPageScroll]）：没有页面专属方向键
/// 语义时才轮到的通用兜底。
const ScopeLayer _globalScroll = ScopeLayer(
  ShortcutScope.global,
  pageScroll: true,
  yieldsToHigherLayers: true,
);

/// global scope 里其余「直接做一件事」的动作（全屏 / AI 助手 / 待发卡片 / 右键菜单
/// ……，按构造 = global 里不是整页滚动的全部动作）。它们被页面专属键遮蔽时冲突检测
/// 要报：用户绑的全屏键在某页静默失效不是设计。
const ScopeLayer _globalCommands = ScopeLayer(
  ShortcutScope.global,
  pageScroll: false,
);

/// 首页 / 漫画在页内只按键盘 / 鼠标通道解析的 global 层。手柄通道上这两页的处理器
/// 不执行 global 动作（解析到也返回未消费、冒泡），手柄的 global 归 app 根段——排在
/// 查词弹窗覆盖层之后，与运行时 `GamepadService._dispatchButton` 的「页面 Actions →
/// `tryDictionaryPopupGamepadButton` → app 根」一致。键盘 / 鼠标通道上首页在页内把
/// 整页滚动与方向键焦点仲裁走同一条路、右键菜单由页内 `ContextMenuTrigger` 执行。
const ScopeLayer _pageGlobalScroll = ScopeLayer(
  ShortcutScope.global,
  pageScroll: true,
  channels: <ShortcutChannel>{ShortcutChannel.keyboard, ShortcutChannel.mouse},
  yieldsToHigherLayers: true,
);

/// 见 [_pageGlobalScroll]。
const ScopeLayer _pageGlobalCommands = ScopeLayer(
  ShortcutScope.global,
  pageScroll: false,
  channels: <ShortcutChannel>{ShortcutChannel.keyboard, ShortcutChannel.mouse},
);

/// 页面手柄键压过查词弹窗手柄动作的统一理由（首页 / 漫画：覆盖层排在页面层之后）：
/// 弹窗开着时页面已占用的键仍归页面，页面没占的键（漫画 / 首页词典的 X）直达弹窗。
const String _pageOverPopupGamepad = '手柄重设计 P2：弹窗层排在页面之后，页面专属键优先';

/// 查词弹窗手柄动作压过页面手柄键的统一理由（阅读器 / 视频页：覆盖层排在页面层之前）：
/// 这两个页面把 dpad 上下 / X / Y 全占了，弹窗不先拿键，词条导航 / 制卡 / 发音的
/// 默认绑定在弹窗开着时永远触发不到；弹窗关着时覆盖层不生效，键照旧归页面。
const String _popupOverPageGamepad = '手柄重设计 P2 可达性：弹窗可见时弹窗绑定优先';

/// 查词弹窗「目录 / 内容内搜索」（T / Ctrl+F）压过页面同键的统一理由（阅读器 / 视频页：
/// 覆盖层排在页面层之前）。弹窗关着时覆盖层不生效，键照旧归页面。
const String _popupOverPageFindKeys =
    '弹窗可见时 T / Ctrl+F 归弹窗的目录 / 内容内搜索，弹窗关着时归页面';

/// 首页库搜索 / 浏览器页内查找的 Ctrl+F 压过弹窗内容内搜索（覆盖层排在页面层之后，与这两
/// 个界面的手柄键同一位置）。弹窗自己持焦时按键经回传 token 只问弹窗，搜索仍可达。
const String _pageOverPopupFindKey =
    '覆盖层排在页面之后：Flutter 持焦时 Ctrl+F 归页面搜索，弹窗持焦时归弹窗';

/// 查词弹窗可见时的条件覆盖层（见 [ShortcutLayerDispatch.overlay]），排在页面层
/// 之后的界面共用这一份；排在页面层之前的界面（阅读器 / 视频页）各自带遮蔽登记。
///
/// 覆盖层**不收窄通道**：它覆盖 dictionaryPopup scope 开放的每一条通道
/// （`ShortcutScope.channels`），scope 开一条通道就自动进覆盖层，不再另列一份通道表。
/// 此前另列过一份：键盘曾经不在表里，于是除视频页手接的制卡外，弹窗的键盘绑定在每个
/// app 内宿主上都按了没反应（BUG-5968）；滚轮不在表里，弹窗开着时指针在字幕 / 正文上
/// 的 Alt+滚轮解析不到弹窗动作。scope 开放的通道在每个宿主上都必须真有派发点
/// （`shortcut_channel_wiring_guard_test` 与 `popup_wheel_over_page_test` 守着）。
const ScopeLayer _dictionaryPopupOverlay = ScopeLayer(
  ShortcutScope.dictionaryPopup,
  dispatch: ShortcutLayerDispatch.overlay,
);

const ScopeLayer _universal = ScopeLayer(ShortcutScope.universal);

/// 一个会接收快捷键的界面。
///
/// 每个界面的 [layers] 是它**完整的有效优先级**：抢占层 → 界面自己的层表（其中写明
/// 查词弹窗覆盖层插在哪里）→ 冒泡到 app 根的兜底层。运行时各派发器只解析属于
/// 自己的那一段（见 [ShortcutLayerDispatch]），冲突检测看整条。
enum ShortcutSurface {
  /// app 根（`wrapWithGlobalNavigation` 的键盘 / 鼠标兜底 + `GamepadService` 的手柄
  /// 兜底）：服务没有自己派发入口的表面（设置 / 书架 / 统计 / 对话框……），也是所有
  /// 页面没消费的输入最后落到的地方。顺序：返回上一级 → 焦点导航 → global。
  appRoot,

  /// 首页（含各 tab）。
  home,

  /// 小说阅读器（含有声书）。
  reader,

  /// 漫画阅读器。
  manga,

  /// 视频播放页。
  video,

  /// app 内浏览器。
  webBrowser,

  /// 音乐曲库页（裸方向键是网格焦点移动，只解析 music）。
  musicLibrary,

  /// 音乐全屏播放页 / 歌词页：先解析播放页独有的 musicPlayer，再解析 music。
  musicPlayer,

  /// SRS 复习页。
  srsReview,

  /// 手柄查词模式（`ControllerLookupMode` 在页面派发之前截键，模式期间独占）。
  controllerLookup,

  /// 查词弹窗：app 外的裸弹窗表面上键盘 / 滚轮绑定注入弹窗 WebView 的 JS 消费；app 内
  /// 指针在弹窗矩形之内的滚轮同样由 JS 消费。app 内的其余输入（键盘、手柄、指针在弹窗
  /// 矩形之外的滚轮）不是独立界面的输入：弹窗作为条件覆盖层
  /// （[ShortcutLayerDispatch.overlay]）写进每个冒泡到 app 根的界面的层表，位置由各界面
  /// 自己声明；没声明界面的宿主只问本界面（`resolveDictionaryPopupWheelAction`）。
  dictionaryPopup,

  /// app 外全局查词：键盘走 OS 级热键，手柄由 `GamepadService` 在页面之前解析。
  globalExternal;

  /// 界面自己的层表（不含抢占层与 app 根兜底层），含查词弹窗覆盖层的位置：
  /// 冒泡到 app 根的界面必须恰好写一处（`shortcut_surface_plan_test` 守着）。
  List<ScopeLayer> get _ownLayers => switch (this) {
    // 设置 / 书架……没有页面 Actions：弹窗覆盖层排在 app 根兜底之前。其余界面在自己
    // 的层表里声明覆盖层的位置，拼接 app 根兜底时不再带这一层（见 [layers]）。
    ShortcutSurface.appRoot => const <ScopeLayer>[
      _dictionaryPopupOverlay,
      _universal,
      ScopeLayer(ShortcutScope.gamepad, yieldsToHigherLayers: true),
      _globalScroll,
      _globalCommands,
    ],
    // 首页在页内按键盘 / 鼠标把 global 也解析掉（整页滚动要与方向键焦点仲裁同走一条
    // 路、右键菜单页内执行），没接的 global 动作返回 ignored 冒泡给 app 根执行；手柄
    // 只自解析 home → universal，弹窗覆盖层紧随其后，global 全归 app 根段。
    ShortcutSurface.home => const <ScopeLayer>[
      ScopeLayer(
        ShortcutScope.home,
        intentionalShadows: <ShortcutAction, List<IntentionalShadow>>{
          ShortcutAction.librarySearch: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.popupOpenFind,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.ctrl},
              ),
              reason: _pageOverPopupFindKey,
            ),
            IntentionalShadow(
              ShortcutAction.popupOpenFind,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.meta},
              ),
              reason: _pageOverPopupFindKey,
            ),
          ],
          ShortcutAction.homeFocusSearch: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.popupPlayAudio,
              GamepadBinding(GamepadButton.y),
              reason: _pageOverPopupGamepad,
            ),
          ],
        },
      ),
      _universal,
      _pageGlobalScroll,
      _pageGlobalCommands,
      _dictionaryPopupOverlay,
    ],
    // 弹窗覆盖层排在最前（抢占层之后）：阅读器把 X / Y 绑给了有声书下一句 / 开关界面，
    // 弹窗开着时不先拿键，制卡 / 发音的默认绑定永远不可达（P2）。dpad 四向在这之前
    // 由页面的字级光标路由按上下文截获（不在分派计划里：那是查词的操作方式本身）。
    // 键盘 / 手柄：reader → audiobook → universal（global 冒泡给 app 根）；鼠标没有
    // 冒泡，页内把 global 也解析掉（BUG-2031：Flutter 腿与 WebView 腿共用这一条）。
    ShortcutSurface.reader => const <ScopeLayer>[
      ScopeLayer(
        ShortcutScope.dictionaryPopup,
        dispatch: ShortcutLayerDispatch.overlay,
        intentionalShadows: <ShortcutAction, List<IntentionalShadow>>{
          ShortcutAction.popupToggleToc: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.readerOpenMenu,
              InputBinding(key: LogicalKeyboardKey.keyT),
              reason: _popupOverPageFindKeys,
            ),
          ],
          ShortcutAction.popupOpenFind: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.readerOpenNavigation,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.ctrl},
              ),
              reason: _popupOverPageFindKeys,
            ),
            IntentionalShadow(
              ShortcutAction.readerOpenNavigation,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.meta},
              ),
              reason: _popupOverPageFindKeys,
            ),
          ],
          ShortcutAction.popupPlayAudio: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.readerToggleChrome,
              GamepadBinding(GamepadButton.y),
              reason: _popupOverPageGamepad,
            ),
          ],
          ShortcutAction.popupMineEntry: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.audiobookNextSentence,
              GamepadBinding(GamepadButton.x),
              reason: _popupOverPageGamepad,
            ),
            IntentionalShadow(
              ShortcutAction.readerCreateCardFromPopup,
              InputBinding(
                key: LogicalKeyboardKey.enter,
                modifiers: <ModifierKey>{ModifierKey.ctrl},
              ),
              reason:
                  '同一件事（点弹窗的＋）的两条入口，默认同键：弹窗可见时由覆盖层执行，'
                  '弹窗不可见时阅读器那条本来也无卡可制',
            ),
            // macOS 出厂表把 Ctrl 换成 ⌘（ShortcutDefaults._macOS），两条入口同样同键。
            IntentionalShadow(
              ShortcutAction.readerCreateCardFromPopup,
              InputBinding(
                key: LogicalKeyboardKey.enter,
                modifiers: <ModifierKey>{ModifierKey.meta},
              ),
              reason: '同上（macOS 的 ⌘Enter）：同一件事的两条入口，弹窗可见时由覆盖层执行',
            ),
          ],
        },
      ),
      ScopeLayer(
        ShortcutScope.reader,
        intentionalShadows: <ShortcutAction, List<IntentionalShadow>>{
          // 同 scope 的别名对：A / Enter 既是「查光标处的词」也是「进入光标模式」，
          // 解析按声明序让 readerLookupAtCursor 胜出，进入光标模式经
          // `bindingsFor(readerEnterCaret)` 谓词另走（shortcut_defaults.dart）。
          ShortcutAction.readerLookupAtCursor: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.readerEnterCaret,
              InputBinding(key: LogicalKeyboardKey.enter),
              reason: '查词与进入光标模式共用 Enter，进入光标模式走谓词查询',
            ),
          ],
        },
      ),
      ScopeLayer(
        ShortcutScope.audiobook,
        intentionalShadows: <ShortcutAction, List<IntentionalShadow>>{
          // TODO-700 约束2/4：书内手柄 B 是有声书「上一句」，吃掉返回键是要的效果。
          ShortcutAction.audiobookPrevSentence: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.globalBack,
              GamepadBinding(GamepadButton.b),
              reason: 'TODO-700：书内手柄 B 归有声书上一句，不被返回夺舍',
            ),
          ],
        },
      ),
      _universal,
      ScopeLayer(
        ShortcutScope.global,
        pageScroll: true,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
        yieldsToHigherLayers: true,
      ),
      ScopeLayer(
        ShortcutScope.global,
        pageScroll: false,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
      ),
    ],
    ShortcutSurface.manga => const <ScopeLayer>[
      ScopeLayer(
        ShortcutScope.manga,
        intentionalShadows: <ShortcutAction, List<IntentionalShadow>>{
          ShortcutAction.mangaToggleChrome: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.popupPlayAudio,
              GamepadBinding(GamepadButton.y),
              reason: _pageOverPopupGamepad,
            ),
          ],
        },
      ),
      _universal,
      // 手柄通道上漫画页处理器只执行全屏切换（`mangaInputActionForShortcut`），
      // 其余 global 动作冒泡，排在弹窗覆盖层之后的 app 根段。
      ScopeLayer(
        ShortcutScope.global,
        only: <ShortcutAction>{ShortcutAction.globalToggleFullscreen},
        channels: <ShortcutChannel>{ShortcutChannel.gamepad},
      ),
      _pageGlobalScroll,
      _pageGlobalCommands,
      _dictionaryPopupOverlay,
    ],
    // 视频页：弹窗覆盖层排在最前（抢占层之后）——视频页把 dpad 上下 / X / Y 绑给了
    // 音量 / 上下条字幕，弹窗开着时不先拿键，词条导航 / 制卡 / 发音的默认绑定永远
    // 不可达（P2）；弹窗不吃的已绑键由页面处理器一律用来关浮层（BUG-924）。键盘与手柄同一
    // 层：弹窗可见时弹窗的四个动作（含键盘制卡键）先于同键的视频动作；video → universal；
    // 键盘只从 global 认领全屏键（BUG-2462：F11 接成视频自己的全屏切换，其余 global
    // 动作留给 app 根）；鼠标页内解析整条 global。
    ShortcutSurface.video => const <ScopeLayer>[
      ScopeLayer(
        ShortcutScope.dictionaryPopup,
        dispatch: ShortcutLayerDispatch.overlay,
        intentionalShadows: <ShortcutAction, List<IntentionalShadow>>{
          ShortcutAction.popupOpenFind: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.videoSearchSubtitleList,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.ctrl},
              ),
              reason: _popupOverPageFindKeys,
            ),
            IntentionalShadow(
              ShortcutAction.videoSearchSubtitleList,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.meta},
              ),
              reason: _popupOverPageFindKeys,
            ),
          ],
          ShortcutAction.popupMineEntry: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.videoPreviousSubtitle,
              GamepadBinding(GamepadButton.x),
              reason: _popupOverPageGamepad,
            ),
          ],
          ShortcutAction.popupPlayAudio: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.videoNextSubtitle,
              GamepadBinding(GamepadButton.y),
              reason: _popupOverPageGamepad,
            ),
          ],
          ShortcutAction.popupPrevEntry: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.videoVolumeUp,
              GamepadBinding(GamepadButton.dpadUp),
              reason: _popupOverPageGamepad,
            ),
          ],
          ShortcutAction.popupNextEntry: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.videoVolumeDown,
              GamepadBinding(GamepadButton.dpadDown),
              reason: _popupOverPageGamepad,
            ),
          ],
        },
      ),
      ScopeLayer(ShortcutScope.video),
      _universal,
      ScopeLayer(
        ShortcutScope.global,
        only: <ShortcutAction>{ShortcutAction.globalToggleFullscreen},
        channels: <ShortcutChannel>{ShortcutChannel.keyboard},
      ),
      ScopeLayer(
        ShortcutScope.global,
        pageScroll: true,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
        yieldsToHigherLayers: true,
      ),
      ScopeLayer(
        ShortcutScope.global,
        pageScroll: false,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
      ),
    ],
    ShortcutSurface.webBrowser => const <ScopeLayer>[
      ScopeLayer(
        ShortcutScope.webBrowser,
        intentionalShadows: <ShortcutAction, List<IntentionalShadow>>{
          ShortcutAction.webBrowserFindInPage: <IntentionalShadow>[
            IntentionalShadow(
              ShortcutAction.popupOpenFind,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.ctrl},
              ),
              reason: _pageOverPopupFindKey,
            ),
            IntentionalShadow(
              ShortcutAction.popupOpenFind,
              InputBinding(
                key: LogicalKeyboardKey.keyF,
                modifiers: <ModifierKey>{ModifierKey.meta},
              ),
              reason: _pageOverPopupFindKey,
            ),
          ],
        },
      ),
      _dictionaryPopupOverlay,
    ],
    ShortcutSurface.musicLibrary => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.music),
      _dictionaryPopupOverlay,
    ],
    ShortcutSurface.musicPlayer => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.musicPlayer),
      ScopeLayer(ShortcutScope.music),
      _dictionaryPopupOverlay,
    ],
    // 复习页的 WebView 键桥已 preventDefault 掉了按键，桥那一路必须自己兜底返回，
    // 故 universal 在页内。
    ShortcutSurface.srsReview => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.srsReview),
      _universal,
      // 复习媒体菜单由卡面自身按指针位置触发，不能等事件冒泡到 app 根。
      // ContextMenuTrigger 只查本页的 resolvedLayers，键盘和手柄仍按原来的顺序分派。
      ScopeLayer(
        ShortcutScope.global,
        only: <ShortcutAction>{ShortcutAction.globalContextMenu},
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
      ),
      _dictionaryPopupOverlay,
    ],
    ShortcutSurface.controllerLookup => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.controllerLookup),
    ],
    ShortcutSurface.dictionaryPopup => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.dictionaryPopup),
    ],
    ShortcutSurface.globalExternal => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.globalExternal),
    ],
  };

  /// 本界面没消费的输入是否冒泡到 app 根兜底。手柄查词模式（模式期间独占）、查词
  /// 弹窗（键盘 / 滚轮由弹窗 JS 消费；手柄不是独立界面的输入，而是宿主界面上的条件
  /// 覆盖层）与 app 外查词（OS 级）不冒泡。
  bool get _bubblesToAppRoot => switch (this) {
    ShortcutSurface.appRoot ||
    ShortcutSurface.controllerLookup ||
    ShortcutSurface.dictionaryPopup ||
    ShortcutSurface.globalExternal => false,
    _ => true,
  };

  /// 完整的有效优先级（高 → 低）：app 外查词抢占层 → 本界面的层表（含它声明的查词
  /// 弹窗覆盖层位置）→ app 根兜底层。与运行时顺序逐一对应：
  /// `GamepadService._dispatchButton` / `wrapWithGlobalNavigation` 依次是 app 外查词 →
  /// 页面 Actions（页内经 `resolveSurfaceGamepadButton` 按本层表连同弹窗覆盖层一次
  /// 解析）→ 弹窗可见时的 `tryDictionaryPopupGamepadButton`（页面执行体让路后的下一层）
  /// → app 根 `resolveAll(appRoot)`。
  List<ScopeLayer> get layers => <ScopeLayer>[
    // 只有键盘（win32 RegisterHotKey 全系统吞键）与手柄（GamepadService 排在页面
    // 之前）真的抢键；鼠标侧键走 RawInput 只监听不拦截，页面照常收到同一次按下。
    if (this != ShortcutSurface.globalExternal)
      const ScopeLayer(
        ShortcutScope.globalExternal,
        channels: <ShortcutChannel>{
          ShortcutChannel.keyboard,
          ShortcutChannel.gamepad,
        },
        dispatch: ShortcutLayerDispatch.preempt,
      ),
    ..._ownLayers,
    if (_bubblesToAppRoot)
      for (final ScopeLayer l in ShortcutSurface.appRoot._ownLayers)
        if (l.dispatch != ShortcutLayerDispatch.overlay)
          l._as(ShortcutLayerDispatch.appRoot),
  ];

  /// 本界面自己的处理器**无条件**解析的层（[ShortcutLayerDispatch.surface]），按优先级。
  List<ScopeLayer> get resolvedLayers => _ownLayers
      .where((ScopeLayer l) => l.dispatch == ShortcutLayerDispatch.surface)
      .toList(growable: false);

  /// 本界面的手柄处理器在当前浮层状态下要逐层比对的层（`resolveSurfaceGamepadButton`
  /// 经 [FushiShortcutRegistry.resolveInLayers] 走这里）：自解析层 + 查词弹窗可见时它在层表里声明的覆盖层，保持层表顺序。
  List<ScopeLayer> resolutionLayers({required bool dictionaryPopupVisible}) =>
      _ownLayers
          .where(
            (ScopeLayer l) =>
                l.dispatch == ShortcutLayerDispatch.surface ||
                (dictionaryPopupVisible &&
                    l.dispatch == ShortcutLayerDispatch.overlay),
          )
          .toList(growable: false);

  /// 本界面自己解析的 scope（去重、按优先级，不含条件覆盖层）。
  List<ShortcutScope> get resolvedScopes => <ShortcutScope>{
    for (final ScopeLayer layer in resolvedLayers) layer.scope,
  }.toList(growable: false);

  /// [scope] 的「主界面」：设置页可视化键盘 / 手柄图按它的解析口径展开高亮。取首个
  /// 自解析层以 [scope] 打头的界面；没有就取首个自解析 [scope] 的界面。
  static ShortcutSurface primaryFor(ShortcutScope scope) {
    for (final ShortcutSurface surface in values) {
      if (surface.resolvedLayers.first.scope == scope) return surface;
    }
    for (final ShortcutSurface surface in values) {
      if (surface.resolvedLayers.any((ScopeLayer l) => l.scope == scope)) {
        return surface;
      }
    }
    throw StateError('$scope 没有登记进任何 ShortcutSurface');
  }
}

/// 在任一界面上，[a] 与 [b] 共享 [binding] 是否构成冲突（对称）。
///
/// 判据见 [FushiShortcutRegistry.findConflict]：同层或异层共享同一绑定都算冲突，
/// 除非被遮蔽的那层是通用兜底（[ScopeLayer.yieldsToHigherLayers]），或这一对登记为
/// 有意遮蔽（[ScopeLayer.intentionalShadows]）。
bool shortcutBindingsConflict(
  ShortcutAction a,
  ShortcutAction b,
  Object binding,
) {
  if (a == b) return false;
  final ShortcutChannel channel = shortcutBindingChannel(binding);
  for (final ShortcutSurface surface in ShortcutSurface.values) {
    final List<ScopeLayer> layers = surface.layers;
    final int ia = layers.indexWhere((ScopeLayer l) => l.covers(a, channel));
    if (ia < 0) continue;
    final int ib = layers.indexWhere((ScopeLayer l) => l.covers(b, channel));
    if (ib < 0) continue;
    if (ia == ib) {
      if (_isIntentional(layers[ia], a, b, binding) ||
          _isIntentional(layers[ia], b, a, binding)) {
        continue;
      }
      return true;
    }
    final bool aUpper = ia < ib;
    final ScopeLayer upperLayer = layers[aUpper ? ia : ib];
    final ScopeLayer lowerLayer = layers[aUpper ? ib : ia];
    if (lowerLayer.yieldsToHigherLayers) continue;
    if (_isIntentional(upperLayer, aUpper ? a : b, aUpper ? b : a, binding)) {
      continue;
    }
    return true;
  }
  return false;
}

bool _isIntentional(
  ScopeLayer upperLayer,
  ShortcutAction upper,
  ShortcutAction lower,
  Object binding,
) =>
    upperLayer.intentionalShadows[upper]?.any(
      (IntentionalShadow s) => s.lower == lower && s.binding == binding,
    ) ??
    false;
