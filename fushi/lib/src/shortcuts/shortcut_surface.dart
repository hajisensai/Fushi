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

  /// 界面自己的处理器解析的层（[FushiShortcutRegistry.resolve] 只走这些层）。
  surface,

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
    this.channels,
    this.dispatch = ShortcutLayerDispatch.surface,
    this.yieldsToHigherLayers = false,
    this.intentionalShadows = const <ShortcutAction, List<IntentionalShadow>>{},
  });

  final ShortcutScope scope;

  /// 非 null 时本层只认这些动作（视频页的 global 层只认全屏键，BUG-2462）。
  final Set<ShortcutAction>? only;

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
    channels: channels,
    dispatch: dispatch,
    yieldsToHigherLayers: yieldsToHigherLayers,
    intentionalShadows: intentionalShadows,
  );
}

/// global scope 里的整页滚动六件套：没有页面专属方向键语义时才轮到的通用兜底。
const Set<ShortcutAction> _globalScrollActions = <ShortcutAction>{
  ShortcutAction.globalScrollPageDown,
  ShortcutAction.globalScrollPageUp,
  ShortcutAction.globalScrollLineDown,
  ShortcutAction.globalScrollLineUp,
  ShortcutAction.globalScrollToTop,
  ShortcutAction.globalScrollToBottom,
};

/// global scope 里「直接做一件事」的动作（全屏 / AI 助手 / 待发卡片 / 右键菜单）。
/// 它们被页面专属键遮蔽时冲突检测要报：用户绑的全屏键在某页静默失效不是设计。
const Set<ShortcutAction> _globalCommandActions = <ShortcutAction>{
  ShortcutAction.globalToggleFullscreen,
  ShortcutAction.globalOpenAiAssistant,
  ShortcutAction.globalOpenPendingCards,
  ShortcutAction.globalContextMenu,
};

const ScopeLayer _globalScroll = ScopeLayer(
  ShortcutScope.global,
  only: _globalScrollActions,
  yieldsToHigherLayers: true,
);

const ScopeLayer _globalCommands = ScopeLayer(
  ShortcutScope.global,
  only: _globalCommandActions,
);

const ScopeLayer _universal = ScopeLayer(ShortcutScope.universal);

/// 一个会接收快捷键的界面。
///
/// 每个界面的 [layers] 是它**完整的有效优先级**：抢占层 → 界面自解析的层 → 冒泡到
/// app 根的兜底层。运行时各派发器只解析属于自己的那一段（见
/// [ShortcutLayerDispatch]），冲突检测看整条。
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

  /// 查词弹窗：键盘 / 滚轮绑定注入弹窗 WebView 的 JS 消费，手柄由
  /// `tryDictionaryPopupGamepadButton` 在弹窗可见时解析。
  dictionaryPopup,

  /// app 外全局查词：键盘走 OS 级热键，手柄由 `GamepadService` 在页面之前解析。
  globalExternal;

  /// 界面自己解析的层（不含抢占层与 app 根兜底层）。
  List<ScopeLayer> get _ownLayers => switch (this) {
    ShortcutSurface.appRoot => const <ScopeLayer>[
      _universal,
      ScopeLayer(ShortcutScope.gamepad, yieldsToHigherLayers: true),
      _globalScroll,
      _globalCommands,
    ],
    // 首页在页内把 global 也解析掉（整页滚动要与方向键焦点仲裁同走一条路），没接的
    // global 动作返回 ignored 冒泡给 app 根执行。
    ShortcutSurface.home => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.home),
      _universal,
      _globalScroll,
      _globalCommands,
    ],
    // 键盘 / 手柄：reader → audiobook → universal（global 冒泡给 app 根）；鼠标没有
    // 冒泡，页内把 global 也解析掉（BUG-2031：Flutter 腿与 WebView 腿共用这一条）。
    ShortcutSurface.reader => const <ScopeLayer>[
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
        only: _globalScrollActions,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
        yieldsToHigherLayers: true,
      ),
      ScopeLayer(
        ShortcutScope.global,
        only: _globalCommandActions,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
      ),
    ],
    ShortcutSurface.manga => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.manga),
      _universal,
      _globalScroll,
      _globalCommands,
    ],
    // 视频页：制卡键（查词弹窗 scope 的 popupMineEntry）最先，覆盖同键的视频动作；
    // video → universal；键盘只从 global 认领全屏键（BUG-2462：F11 接成视频自己的
    // 全屏切换，其余 global 动作留给 app 根）；鼠标页内解析整条 global。
    ShortcutSurface.video => const <ScopeLayer>[
      ScopeLayer(
        ShortcutScope.dictionaryPopup,
        only: <ShortcutAction>{ShortcutAction.popupMineEntry},
        channels: <ShortcutChannel>{ShortcutChannel.keyboard},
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
        only: _globalScrollActions,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
        yieldsToHigherLayers: true,
      ),
      ScopeLayer(
        ShortcutScope.global,
        only: _globalCommandActions,
        channels: <ShortcutChannel>{ShortcutChannel.mouse},
      ),
    ],
    ShortcutSurface.webBrowser => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.webBrowser),
    ],
    ShortcutSurface.musicLibrary => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.music),
    ],
    ShortcutSurface.musicPlayer => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.musicPlayer),
      ScopeLayer(ShortcutScope.music),
    ],
    // 复习页的 WebView 键桥已 preventDefault 掉了按键，桥那一路必须自己兜底返回，
    // 故 universal 在页内。
    ShortcutSurface.srsReview => const <ScopeLayer>[
      ScopeLayer(ShortcutScope.srsReview),
      _universal,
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
  /// 弹窗（键盘由弹窗 JS 消费，手柄是弹窗可见时的上层）与 app 外查词（OS 级）不冒泡。
  bool get _bubblesToAppRoot => switch (this) {
    ShortcutSurface.appRoot ||
    ShortcutSurface.controllerLookup ||
    ShortcutSurface.dictionaryPopup ||
    ShortcutSurface.globalExternal => false,
    _ => true,
  };

  /// 完整的有效优先级（高 → 低）：app 外查词抢占层 → 本界面自解析的层 → app 根兜底层。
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
      ...ShortcutSurface.appRoot._ownLayers.map(
        (ScopeLayer l) => l._as(ShortcutLayerDispatch.appRoot),
      ),
  ];

  /// 本界面自己的处理器解析的层（[ShortcutLayerDispatch.surface]），按优先级。
  List<ScopeLayer> get resolvedLayers => _ownLayers;

  /// 本界面自己解析的 scope（去重、按优先级）。
  List<ShortcutScope> get resolvedScopes => <ShortcutScope>{
    for (final ScopeLayer layer in _ownLayers) layer.scope,
  }.toList(growable: false);

  /// [scope] 的「主界面」：设置页可视化键盘 / 手柄图按它的解析口径展开高亮。取首个
  /// 自解析层以 [scope] 打头的界面；没有就取首个自解析 [scope] 的界面。
  static ShortcutSurface primaryFor(ShortcutScope scope) {
    for (final ShortcutSurface surface in values) {
      if (surface._ownLayers.first.scope == scope) return surface;
    }
    for (final ShortcutSurface surface in values) {
      if (surface._ownLayers.any((ScopeLayer l) => l.scope == scope)) {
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
