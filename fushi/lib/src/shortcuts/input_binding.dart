import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show
        kBackMouseButton,
        kForwardMouseButton,
        kMiddleMouseButton,
        kPrimaryMouseButton,
        kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:fushi/src/shortcuts/key_event_device_type.dart';

enum ModifierKey {
  ctrl,
  shift,
  alt,
  meta;

  static ModifierKey? fromKeyboardKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.control) {
      return ctrl;
    }
    if (key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.shift) {
      return shift;
    }
    if (key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.alt) {
      return alt;
    }
    if (key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight ||
        key == LogicalKeyboardKey.meta) {
      return meta;
    }
    return null;
  }

  String get label {
    switch (this) {
      case ctrl:
        return 'Ctrl';
      case shift:
        return 'Shift';
      case alt:
        return 'Alt';
      case meta:
        return 'Meta';
    }
  }

  static ModifierKey? fromLabel(String label) {
    for (final mod in values) {
      if (mod.label == label) return mod;
    }
    return null;
  }

  /// 给用户看的修饰键名（BUG-3203）。[label] 是**持久化 token**（`Ctrl` / `Meta`，
  /// 进 JSON、同步与 popup 线协议），绝不能拿来显示：macOS 上把它原样显示出来，
  /// 用户看到的就是 Windows 的 `Ctrl` / `Alt` / `Meta`，而不是键帽上印的
  /// ⌃ ⌥ ⇧ ⌘。所有显示快捷键的地方都经 [shortcutModifierDisplayLabel] 走这里。
  String displayLabelOn(TargetPlatform platform) {
    if (!shortcutUsesAppleSymbols(platform)) return label;
    switch (this) {
      case ctrl:
        return '⌃'; // ⌃ Control
      case shift:
        return '⇧'; // ⇧ Shift
      case alt:
        return '⌥'; // ⌥ Option
      case meta:
        return '⌘'; // ⌘ Command
    }
  }
}

/// 快捷键显示走 Apple 键帽符号（⌃ ⌥ ⇧ ⌘）的平台：macOS，以及接了实体键盘的
/// iPad（iPadOS 的快捷键菜单同样印这套符号）。
bool shortcutUsesAppleSymbols(TargetPlatform platform) =>
    platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;

/// 快捷键显示的平台口径：默认 [defaultTargetPlatform]（widget test 可经
/// `debugDefaultTargetPlatformOverride` 覆盖）。
TargetPlatform get shortcutDisplayPlatform => defaultTargetPlatform;

/// 修饰键按显示顺序排好、换成显示名（BUG-3203）。Apple 平台按 HIG 的
/// ⌃ ⌥ ⇧ ⌘ 排，其它平台沿用 [ModifierKey] 的声明顺序（Ctrl+Shift+Alt+Meta，
/// 与历史显示一致）。
List<String> shortcutModifierDisplayLabels(
  Iterable<ModifierKey> modifiers, {
  TargetPlatform? platform,
}) {
  final TargetPlatform p = platform ?? shortcutDisplayPlatform;
  final List<ModifierKey> order = shortcutUsesAppleSymbols(p)
      ? const <ModifierKey>[
          ModifierKey.ctrl,
          ModifierKey.alt,
          ModifierKey.shift,
          ModifierKey.meta,
        ]
      : ModifierKey.values;
  final Set<ModifierKey> present = modifiers.toSet();
  return <String>[
    for (final ModifierKey m in order)
      if (present.contains(m)) m.displayLabelOn(p),
  ];
}

/// 单个修饰键的显示名（键盘示意图的修饰键键帽等只显示一个键的地方）。
String shortcutModifierDisplayLabel(
  ModifierKey modifier, {
  TargetPlatform? platform,
}) => modifier.displayLabelOn(platform ?? shortcutDisplayPlatform);

/// 把「修饰键显示名 + 主键显示名」拼成一行文本（BUG-3203）：Apple 平台按系统
/// 菜单的写法直接相连（`⌃⌥D`），其它平台用 `+` 连接（`Ctrl+Alt+D`）。键帽式
/// 展示请直接用分段列表（[InputBinding.displayParts]），不要再把这行文本按 `+`
/// 拆回去——主键本身可能就是 `+`。
String joinShortcutDisplayParts(
  List<String> parts, {
  TargetPlatform? platform,
}) => parts.join(
  shortcutUsesAppleSymbols(platform ?? shortcutDisplayPlatform) ? '' : '+',
);

@immutable
class InputBinding {
  const InputBinding({required this.key, this.modifiers = const {}});

  final LogicalKeyboardKey key;
  final Set<ModifierKey> modifiers;

  static final Map<String, LogicalKeyboardKey> _keyByLabel = () {
    final map = <String, LogicalKeyboardKey>{};
    for (final entry in _knownKeys.entries) {
      map[entry.value] = entry.key;
    }
    return map;
  }();

  // Cannot use const here: LogicalKeyboardKey lacks primitive equality required
  // for const Map keys (dart2js / CFE restriction).
  static final Map<LogicalKeyboardKey, String> _knownKeys = {
    LogicalKeyboardKey.space: 'Space',
    LogicalKeyboardKey.escape: 'Escape',
    LogicalKeyboardKey.pageUp: 'PageUp',
    LogicalKeyboardKey.pageDown: 'PageDown',
    LogicalKeyboardKey.arrowUp: 'ArrowUp',
    LogicalKeyboardKey.arrowDown: 'ArrowDown',
    LogicalKeyboardKey.arrowLeft: 'ArrowLeft',
    LogicalKeyboardKey.arrowRight: 'ArrowRight',
    LogicalKeyboardKey.enter: 'Enter',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.backspace: 'Backspace',
    LogicalKeyboardKey.mediaPlay: 'MediaPlay',
    LogicalKeyboardKey.mediaPause: 'MediaPause',
    LogicalKeyboardKey.mediaPlayPause: 'MediaPlayPause',
    LogicalKeyboardKey.delete: 'Delete',
    LogicalKeyboardKey.home: 'Home',
    LogicalKeyboardKey.end: 'End',
    LogicalKeyboardKey.f1: 'F1',
    LogicalKeyboardKey.f2: 'F2',
    LogicalKeyboardKey.f3: 'F3',
    LogicalKeyboardKey.f4: 'F4',
    LogicalKeyboardKey.f5: 'F5',
    LogicalKeyboardKey.f6: 'F6',
    LogicalKeyboardKey.f7: 'F7',
    LogicalKeyboardKey.f8: 'F8',
    LogicalKeyboardKey.f9: 'F9',
    LogicalKeyboardKey.f10: 'F10',
    LogicalKeyboardKey.f11: 'F11',
    LogicalKeyboardKey.f12: 'F12',
    LogicalKeyboardKey.digit0: 'Digit0',
    LogicalKeyboardKey.digit1: 'Digit1',
    LogicalKeyboardKey.digit2: 'Digit2',
    LogicalKeyboardKey.digit3: 'Digit3',
    LogicalKeyboardKey.digit4: 'Digit4',
    LogicalKeyboardKey.digit5: 'Digit5',
    LogicalKeyboardKey.digit6: 'Digit6',
    LogicalKeyboardKey.digit7: 'Digit7',
    LogicalKeyboardKey.digit8: 'Digit8',
    LogicalKeyboardKey.digit9: 'Digit9',
    LogicalKeyboardKey.keyA: 'KeyA',
    LogicalKeyboardKey.keyB: 'KeyB',
    LogicalKeyboardKey.keyC: 'KeyC',
    LogicalKeyboardKey.keyD: 'KeyD',
    LogicalKeyboardKey.keyE: 'KeyE',
    LogicalKeyboardKey.keyF: 'KeyF',
    LogicalKeyboardKey.keyG: 'KeyG',
    LogicalKeyboardKey.keyH: 'KeyH',
    LogicalKeyboardKey.keyI: 'KeyI',
    LogicalKeyboardKey.keyJ: 'KeyJ',
    LogicalKeyboardKey.keyK: 'KeyK',
    LogicalKeyboardKey.keyL: 'KeyL',
    LogicalKeyboardKey.keyM: 'KeyM',
    LogicalKeyboardKey.keyN: 'KeyN',
    LogicalKeyboardKey.keyO: 'KeyO',
    LogicalKeyboardKey.keyP: 'KeyP',
    LogicalKeyboardKey.keyQ: 'KeyQ',
    LogicalKeyboardKey.keyR: 'KeyR',
    LogicalKeyboardKey.keyS: 'KeyS',
    LogicalKeyboardKey.keyT: 'KeyT',
    LogicalKeyboardKey.keyU: 'KeyU',
    LogicalKeyboardKey.keyV: 'KeyV',
    LogicalKeyboardKey.keyW: 'KeyW',
    LogicalKeyboardKey.keyX: 'KeyX',
    LogicalKeyboardKey.keyY: 'KeyY',
    LogicalKeyboardKey.keyZ: 'KeyZ',
    LogicalKeyboardKey.bracketLeft: 'BracketLeft',
    LogicalKeyboardKey.bracketRight: 'BracketRight',
    LogicalKeyboardKey.minus: 'Minus',
    LogicalKeyboardKey.equal: 'Equal',
    LogicalKeyboardKey.comma: 'Comma',
    LogicalKeyboardKey.period: 'Period',
    LogicalKeyboardKey.slash: 'Slash',
    LogicalKeyboardKey.semicolon: 'Semicolon',
    LogicalKeyboardKey.backquote: 'Backquote',
    LogicalKeyboardKey.quoteSingle: 'Quote',
    LogicalKeyboardKey.backslash: 'Backslash',
    LogicalKeyboardKey.gameButtonA: 'GameA',
    LogicalKeyboardKey.gameButtonB: 'GameB',
    LogicalKeyboardKey.gameButtonX: 'GameX',
    LogicalKeyboardKey.gameButtonY: 'GameY',
    LogicalKeyboardKey.gameButtonLeft1: 'GameLB',
    LogicalKeyboardKey.gameButtonRight1: 'GameRB',
    LogicalKeyboardKey.gameButtonLeft2: 'GameLT',
    LogicalKeyboardKey.gameButtonRight2: 'GameRT',
    LogicalKeyboardKey.gameButtonThumbLeft: 'GameL3',
    LogicalKeyboardKey.gameButtonThumbRight: 'GameR3',
    LogicalKeyboardKey.gameButtonStart: 'GameStart',
    LogicalKeyboardKey.gameButtonSelect: 'GameSelect',
    LogicalKeyboardKey.gameButtonMode: 'GameMode',
  };

  // 每个 binding 的逻辑键 → 对应物理键（USB HID）。两个消费者：全局热键
  // （hotkey_manager 按物理键注册，见 global_lookup_controller `_hotKeyFromBinding`）
  // 与反向索引 [_physicalToLogical]（[normalizeCapturedKey] 把表外逻辑键收拢回
  // 物理键所在的表内键，BUG-2948）。
  //
  // 注意：这张表**不是** IME 回退。Windows 输入法吞键时引擎一个 KeyEvent 都不发
  // （`keyboard_key_embedder_handler.cc` 对 VK_PROCESSKEY 直接 `callback(true)`），
  // 物理键也拿不到；那条症状在平台边界由 `WindowsImeGuard` 解除 IME 关联修复
  // （BUG-430/1450，2026-11-05 真机实测）。
  //
  // 覆盖与 [_knownKeys] 相同的非 game* 键集，由 input_binding_test 的 `_knownKeys⊇`
  // 守卫防漏。physical↔logical 一一对应仅在 US-QWERTY 物理布局下成立。
  //
  // 不能用 const：PhysicalKeyboardKey/LogicalKeyboardKey 缺少 const Map key 所需的
  // primitive equality（同 [_knownKeys] 的 CFE 限制）。
  static final Map<LogicalKeyboardKey, PhysicalKeyboardKey> _logicalToPhysical =
      {
        LogicalKeyboardKey.space: PhysicalKeyboardKey.space,
        LogicalKeyboardKey.escape: PhysicalKeyboardKey.escape,
        LogicalKeyboardKey.pageUp: PhysicalKeyboardKey.pageUp,
        LogicalKeyboardKey.pageDown: PhysicalKeyboardKey.pageDown,
        LogicalKeyboardKey.arrowUp: PhysicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown: PhysicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowLeft: PhysicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight: PhysicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.enter: PhysicalKeyboardKey.enter,
        LogicalKeyboardKey.tab: PhysicalKeyboardKey.tab,
        LogicalKeyboardKey.backspace: PhysicalKeyboardKey.backspace,
        LogicalKeyboardKey.mediaPlay: PhysicalKeyboardKey.mediaPlay,
        LogicalKeyboardKey.mediaPause: PhysicalKeyboardKey.mediaPause,
        LogicalKeyboardKey.mediaPlayPause: PhysicalKeyboardKey.mediaPlayPause,
        LogicalKeyboardKey.delete: PhysicalKeyboardKey.delete,
        LogicalKeyboardKey.home: PhysicalKeyboardKey.home,
        LogicalKeyboardKey.end: PhysicalKeyboardKey.end,
        LogicalKeyboardKey.f1: PhysicalKeyboardKey.f1,
        LogicalKeyboardKey.f2: PhysicalKeyboardKey.f2,
        LogicalKeyboardKey.f3: PhysicalKeyboardKey.f3,
        LogicalKeyboardKey.f4: PhysicalKeyboardKey.f4,
        LogicalKeyboardKey.f5: PhysicalKeyboardKey.f5,
        LogicalKeyboardKey.f6: PhysicalKeyboardKey.f6,
        LogicalKeyboardKey.f7: PhysicalKeyboardKey.f7,
        LogicalKeyboardKey.f8: PhysicalKeyboardKey.f8,
        LogicalKeyboardKey.f9: PhysicalKeyboardKey.f9,
        LogicalKeyboardKey.f10: PhysicalKeyboardKey.f10,
        LogicalKeyboardKey.f11: PhysicalKeyboardKey.f11,
        LogicalKeyboardKey.f12: PhysicalKeyboardKey.f12,
        LogicalKeyboardKey.digit0: PhysicalKeyboardKey.digit0,
        LogicalKeyboardKey.digit1: PhysicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2: PhysicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3: PhysicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4: PhysicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5: PhysicalKeyboardKey.digit5,
        LogicalKeyboardKey.digit6: PhysicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7: PhysicalKeyboardKey.digit7,
        LogicalKeyboardKey.digit8: PhysicalKeyboardKey.digit8,
        LogicalKeyboardKey.digit9: PhysicalKeyboardKey.digit9,
        LogicalKeyboardKey.keyA: PhysicalKeyboardKey.keyA,
        LogicalKeyboardKey.keyB: PhysicalKeyboardKey.keyB,
        LogicalKeyboardKey.keyC: PhysicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyD: PhysicalKeyboardKey.keyD,
        LogicalKeyboardKey.keyE: PhysicalKeyboardKey.keyE,
        LogicalKeyboardKey.keyF: PhysicalKeyboardKey.keyF,
        LogicalKeyboardKey.keyG: PhysicalKeyboardKey.keyG,
        LogicalKeyboardKey.keyH: PhysicalKeyboardKey.keyH,
        LogicalKeyboardKey.keyI: PhysicalKeyboardKey.keyI,
        LogicalKeyboardKey.keyJ: PhysicalKeyboardKey.keyJ,
        LogicalKeyboardKey.keyK: PhysicalKeyboardKey.keyK,
        LogicalKeyboardKey.keyL: PhysicalKeyboardKey.keyL,
        LogicalKeyboardKey.keyM: PhysicalKeyboardKey.keyM,
        LogicalKeyboardKey.keyN: PhysicalKeyboardKey.keyN,
        LogicalKeyboardKey.keyO: PhysicalKeyboardKey.keyO,
        LogicalKeyboardKey.keyP: PhysicalKeyboardKey.keyP,
        LogicalKeyboardKey.keyQ: PhysicalKeyboardKey.keyQ,
        LogicalKeyboardKey.keyR: PhysicalKeyboardKey.keyR,
        LogicalKeyboardKey.keyS: PhysicalKeyboardKey.keyS,
        LogicalKeyboardKey.keyT: PhysicalKeyboardKey.keyT,
        LogicalKeyboardKey.keyU: PhysicalKeyboardKey.keyU,
        LogicalKeyboardKey.keyV: PhysicalKeyboardKey.keyV,
        LogicalKeyboardKey.keyW: PhysicalKeyboardKey.keyW,
        LogicalKeyboardKey.keyX: PhysicalKeyboardKey.keyX,
        LogicalKeyboardKey.keyY: PhysicalKeyboardKey.keyY,
        LogicalKeyboardKey.keyZ: PhysicalKeyboardKey.keyZ,
        LogicalKeyboardKey.bracketLeft: PhysicalKeyboardKey.bracketLeft,
        LogicalKeyboardKey.bracketRight: PhysicalKeyboardKey.bracketRight,
        LogicalKeyboardKey.minus: PhysicalKeyboardKey.minus,
        LogicalKeyboardKey.equal: PhysicalKeyboardKey.equal,
        LogicalKeyboardKey.comma: PhysicalKeyboardKey.comma,
        LogicalKeyboardKey.period: PhysicalKeyboardKey.period,
        LogicalKeyboardKey.slash: PhysicalKeyboardKey.slash,
        LogicalKeyboardKey.semicolon: PhysicalKeyboardKey.semicolon,
        LogicalKeyboardKey.backquote: PhysicalKeyboardKey.backquote,
        LogicalKeyboardKey.quoteSingle: PhysicalKeyboardKey.quote,
        LogicalKeyboardKey.backslash: PhysicalKeyboardKey.backslash,
      };

  /// [_logicalToPhysical] 的反向索引（同一张真相源，不是第二份手写表）。
  ///
  /// 正向表是 1:1 的（每个物理键只被一个逻辑键映射），由
  /// `input_binding_test` 的「反向表与正向表等大」守卫锁死；一旦有人往正向表
  /// 里塞出第二个指向同一物理键的逻辑键，反向表会静默丢一条，守卫直接红。
  static final Map<PhysicalKeyboardKey, LogicalKeyboardKey> _physicalToLogical =
      <PhysicalKeyboardKey, LogicalKeyboardKey>{
        for (final MapEntry<LogicalKeyboardKey, PhysicalKeyboardKey> entry
            in _logicalToPhysical.entries)
          entry.value: entry.key,
      };

  /// 仅供守卫测试比对两表基数用；不参与运行时逻辑。
  @visibleForTesting
  static int get logicalToPhysicalLength => _logicalToPhysical.length;

  /// 同上。
  @visibleForTesting
  static int get physicalToLogicalLength => _physicalToLogical.length;

  /// 把「快捷键录入」与运行时解析拿到的按键归一化成应当比对 / 持久化的逻辑键。
  /// 捕获侧与运行时（`FushiShortcutRegistry.resolve`）共用这一条契约。
  ///
  /// （BUG-1422 曾假设 Windows IME 把字母的逻辑键改写成 Web 专有的 `process` 键
  /// 并在此按物理键还原；该值只存在于 Flutter Web，原生端不可达，见
  /// `ime_process_key_reachability_guard_test.dart`，那条分支已删。）
  ///
  /// BUG-2948：引擎给出的逻辑键**不在 [_knownKeys] 里**、而物理键在
  /// 覆盖表里时，按物理键取逻辑键。macOS 嵌入层对符号键按「当前修饰下产出的字符」
  /// 定逻辑键：Shift+/ 报 `question`、Shift+[ 报 `braceLeft`、Shift+= 报 `plus`
  /// （Mac 真机 NSEvent 实测；Windows 同一按键报 `slash` / `bracketLeft` /
  /// `equal`）。这些表外键录进去只能存成 `#<keyId>`，WebView 键盘桥按 DOM `code`
  /// 拼的 token 永远对不上，跨设备同步也换了一个键。表内键（字母、数字、
  /// AZERTY 的 A/Q 等）原样返回，所以布局的字母语义不受影响；只有表外字符被收拢
  /// 回它所在的物理键。运行时（[FushiShortcutRegistry.resolve]、
  /// [toActivator]）先按原始逻辑键精确匹配、再按本函数结果匹配，存量的 `#<keyId>`
  /// 绑定照旧生效。
  static LogicalKeyboardKey normalizeCapturedKey({
    required LogicalKeyboardKey logicalKey,
    required PhysicalKeyboardKey physicalKey,
  }) {
    if (_knownKeys.containsKey(logicalKey)) return logicalKey;
    return _physicalToLogical[physicalKey] ?? logicalKey;
  }

  /// 本 binding 逻辑键对应的物理键（USB HID 扫描码）；不在覆盖表内（如 game* 键、
  /// numpad、F13+）返回 null。供全局热键注册使用，绝不进入 [==] / [hashCode] /
  /// [serialize]（保持 Set 去重、冲突检测、JSON 兼容不变）。
  PhysicalKeyboardKey? get physicalKey => _logicalToPhysical[key];

  List<String> get _sortedModifierLabels =>
      (modifiers.toList()..sort((a, b) => a.index.compareTo(b.index)))
          .map((m) => m.label)
          .toList(growable: false);

  // Persistence token for the key part. Known keys keep their human-readable
  // label (keeps existing JSON valid and readable); any other key falls back to
  // its stable keyId behind a '#' sentinel so it survives a save/reload round
  // trip instead of being silently dropped on the next launch.
  String _keyToken(LogicalKeyboardKey k) => _knownKeys[k] ?? '#${k.keyId}';

  // Human-readable label for the key part, used only for display in the UI.
  // The persistence tokens of letter / digit keys are DOM codes (`KeyF`,
  // `Digit1`); showing them verbatim put `Ctrl+KeyF` in the reader toolbar and
  // the shortcut settings chips (BUG-3040) — the UI shows the bare character.
  String _keyLabel(LogicalKeyboardKey k) {
    final String? token = _knownKeys[k];
    if (token == null) return k.keyLabel;
    final RegExpMatch? code = _domCodeCharacter.firstMatch(token);
    return code?.group(1) ?? token;
  }

  static final RegExp _domCodeCharacter = RegExp(r'^(?:Key|Digit)(.)$');

  String serialize() =>
      <String>[..._sortedModifierLabels, _keyToken(key)].join('+');

  /// WebView 键盘桥专用的 DOM `KeyboardEvent.code` 名，只收 [_knownKeys] **刻意不收**
  /// 的小键盘键。
  ///
  /// 这些键的持久化 token 是 `#<keyId>`（[serialize]，冻结：旧快照与旧版本都按它读），
  /// 而键盘桥在页内按 DOM `key` / `code` 拼 token（`webViewKeyBridgeScript`），
  /// `#<keyId>` 永远对不上——绑在小键盘上的动作在 WebView 持焦时就收不到。桥一侧
  /// 改用 [bridgeToken] / [fromBridgeToken]，持久化格式一个字不动。
  static final Map<LogicalKeyboardKey, String> _bridgeOnlyCodes =
      <LogicalKeyboardKey, String>{
        LogicalKeyboardKey.numpad0: 'Numpad0',
        LogicalKeyboardKey.numpad1: 'Numpad1',
        LogicalKeyboardKey.numpad2: 'Numpad2',
        LogicalKeyboardKey.numpad3: 'Numpad3',
        LogicalKeyboardKey.numpad4: 'Numpad4',
        LogicalKeyboardKey.numpad5: 'Numpad5',
        LogicalKeyboardKey.numpad6: 'Numpad6',
        LogicalKeyboardKey.numpad7: 'Numpad7',
        LogicalKeyboardKey.numpad8: 'Numpad8',
        LogicalKeyboardKey.numpad9: 'Numpad9',
        LogicalKeyboardKey.numpadEnter: 'NumpadEnter',
        LogicalKeyboardKey.numpadAdd: 'NumpadAdd',
        LogicalKeyboardKey.numpadSubtract: 'NumpadSubtract',
        LogicalKeyboardKey.numpadMultiply: 'NumpadMultiply',
        LogicalKeyboardKey.numpadDivide: 'NumpadDivide',
        LogicalKeyboardKey.numpadDecimal: 'NumpadDecimal',
      };

  static final Map<String, LogicalKeyboardKey> _keyByBridgeOnlyCode =
      <String, LogicalKeyboardKey>{
        for (final MapEntry<LogicalKeyboardKey, String> e
            in _bridgeOnlyCodes.entries)
          e.value: e.key,
      };

  /// 本绑定在 WebView 键盘桥里的 token：与 [serialize] 相同，只是小键盘键用 DOM
  /// `code`（`Numpad1` / `Ctrl+NumpadAdd`）而不是 `#<keyId>`。只喂给桥，不持久化。
  String get bridgeToken => <String>[
    ..._sortedModifierLabels,
    _knownKeys[key] ?? _bridgeOnlyCodes[key] ?? '#${key.keyId}',
  ].join('+');

  /// [bridgeToken] 的反解析：键盘桥回传的 token → 绑定。认 [deserialize] 认的一切，
  /// 外加小键盘的 DOM `code`。
  static InputBinding? fromBridgeToken(String token) => _parse(
    token,
    (String keyPart) =>
        _resolveKeyToken(keyPart) ?? _keyByBridgeOnlyCode[keyPart],
  );

  /// 给用户看的分段（修饰键在前、主键在后），每段一枚键帽。显示快捷键的唯一
  /// 入口（BUG-3203）：修饰键名按平台走 [shortcutModifierDisplayLabels]，macOS
  /// 上是 ⌃ ⌥ ⇧ ⌘ 而不是持久化 token 的 Ctrl / Alt / Meta。
  List<String> displayPartsOn([TargetPlatform? platform]) => <String>[
    ...shortcutModifierDisplayLabels(modifiers, platform: platform),
    _keyLabel(key),
  ];

  /// [displayPartsOn] 的当前平台版本。
  List<String> get displayParts => displayPartsOn();

  /// 一行文本形式（tooltip / 菜单后缀 / 设置里的 chip）：见
  /// [joinShortcutDisplayParts]。
  String get displayLabel => joinShortcutDisplayParts(displayParts);

  /// Flutter [SingleActivator] for this binding, so a registry binding can be
  /// installed into widgets that take a `Map<ShortcutActivator, VoidCallback>`
  /// (e.g. media_kit's `keyboardShortcuts`). [includeRepeats] is exposed so the
  /// video player can keep its press-edge-only keys (e.g. subtitle blur toggle)
  /// non-repeating while everything else honours OS key-repeat.
  ///
  /// BUG-2948：不是裸 [SingleActivator]——macOS 上 Shift+/ 的逻辑键是 `question`，
  /// 而 [SingleActivator] 的 `triggers` 只有 `slash`（[CallbackShortcuts] 先按
  /// triggers 过滤，`accepts` 都轮不到），
  /// `SingleActivator(slash, shift: true)` 永远不认。精确匹配不中时再按
  /// [normalizeCapturedKey] 的结果比一次，与录入、[FushiShortcutRegistry.resolve]
  /// 同一条契约。
  InputBindingActivator toActivator({bool includeRepeats = true}) =>
      InputBindingActivator(this, includeRepeats: includeRepeats);

  static InputBinding? deserialize(String s) => _parse(s, _resolveKeyToken);

  static InputBinding? _parse(
    String s,
    LogicalKeyboardKey? Function(String keyPart) resolveKey,
  ) {
    if (s.isEmpty) return null;
    final parts = s.split('+');
    final mods = <ModifierKey>{};
    String? keyPart;
    for (final part in parts) {
      final mod = ModifierKey.fromLabel(part);
      if (mod != null) {
        mods.add(mod);
      } else {
        keyPart = (keyPart == null) ? part : '$keyPart+$part';
      }
    }
    if (keyPart == null) return null;
    final key = resolveKey(keyPart);
    if (key == null) return null;
    return InputBinding(key: key, modifiers: mods);
  }

  static LogicalKeyboardKey? _resolveKeyToken(String token) {
    if (token.startsWith('#')) {
      final id = int.tryParse(token.substring(1));
      return id == null ? null : LogicalKeyboardKey(id);
    }
    return _keyByLabel[token];
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InputBinding &&
          key == other.key &&
          setEquals(modifiers, other.modifiers);

  @override
  int get hashCode => Object.hash(key, Object.hashAllUnordered(modifiers));

  @override
  String toString() => 'InputBinding(${serialize()})';
}

/// [InputBinding.toActivator] 的产物：先按原始逻辑键走 [exact]（[SingleActivator]），
/// 不中再按 [InputBinding.normalizeCapturedKey] 归一后的键比一次（BUG-2948）。
class InputBindingActivator extends ShortcutActivator {
  InputBindingActivator(this.binding, {bool includeRepeats = true})
    : exact = SingleActivator(
        binding.key,
        control: binding.modifiers.contains(ModifierKey.ctrl),
        shift: binding.modifiers.contains(ModifierKey.shift),
        alt: binding.modifiers.contains(ModifierKey.alt),
        meta: binding.modifiers.contains(ModifierKey.meta),
        includeRepeats: includeRepeats,
      );

  final InputBinding binding;

  /// 按原始逻辑键匹配的那一半；也供测试按 `trigger` / `includeRepeats` 内省。
  final SingleActivator exact;

  // 不给固定的 trigger 集：同一绑定在 macOS 上的事件逻辑键可能是布局字符
  // （Shift+/ → `question`），枚举不全；null 让 [CallbackShortcuts] /
  // ShortcutManager 对每个按键都问 [accepts]，绑定表很小，代价可以忽略。
  @override
  Iterable<LogicalKeyboardKey>? get triggers => null;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) {
    if (exact.accepts(event, state)) return true;
    final bool pressEdge =
        event is KeyDownEvent ||
        (exact.includeRepeats && event is KeyRepeatEvent);
    if (!pressEdge) return false;
    final LogicalKeyboardKey normalized = InputBinding.normalizeCapturedKey(
      logicalKey: event.logicalKey,
      physicalKey: event.physicalKey,
    );
    if (normalized == event.logicalKey || normalized != binding.key) {
      return false;
    }
    final Set<ModifierKey> pressed = <ModifierKey>{
      if (state.isControlPressed) ModifierKey.ctrl,
      if (state.isShiftPressed) ModifierKey.shift,
      if (state.isAltPressed) ModifierKey.alt,
      if (state.isMetaPressed) ModifierKey.meta,
    };
    return setEquals(pressed, binding.modifiers);
  }

  @override
  String debugDescribeKeys() => exact.debugDescribeKeys();
}

enum GamepadButton {
  a('A'),
  b('B'),
  x('X'),
  y('Y'),
  lb('LB'),
  rb('RB'),
  lt('LT'),
  rt('RT'),
  dpadUp('DpadUp'),
  dpadDown('DpadDown'),
  dpadLeft('DpadLeft'),
  dpadRight('DpadRight'),
  thumbLeft('L3'),
  thumbRight('R3'),
  start('Start'),
  select('Select'),
  mode('Mode'),

  /// 右摇杆横推的虚拟键（2026-11-22 手柄查词统一）：桌面轮询器对右摇杆横轴做
  /// 带滞回的边沿检测出 press / release，Android 由 `GamepadTriggerKeySynthesizer`
  /// 合成 `KEYCODE_BUTTON_15/16`。只有查词模式（controllerLookup scope）默认绑定
  /// 它们（选区右端 −1 / +1 字）；右摇杆纵向仍是连续滚动，不是按键。
  rightStickLeft('RS←'),
  rightStickRight('RS→');

  const GamepadButton(this.label);
  final String label;

  bool get isDpad {
    switch (this) {
      case dpadUp:
      case dpadDown:
      case dpadLeft:
      case dpadRight:
        return true;
      default:
        return false;
    }
  }

  // D-Pad buttons share LogicalKeyboardKey with keyboard arrows, so raw key
  // event handling must use [fromKeyEvent] instead of this helper. This map is
  // still useful for persistence, labels, and tests that explicitly translate a
  // logical gamepad key.
  static final Map<LogicalKeyboardKey, GamepadButton> _byLogicalKey = {
    for (final b in values) b.logicalKey: b,
  };

  static GamepadButton? fromLogicalKey(LogicalKeyboardKey key) =>
      _byLogicalKey[key];

  static bool isGamepadLikeDevice(ui.KeyEventDeviceType deviceType) {
    switch (deviceType) {
      case ui.KeyEventDeviceType.directionalPad:
      case ui.KeyEventDeviceType.gamepad:
      case ui.KeyEventDeviceType.joystick:
        return true;
      case ui.KeyEventDeviceType.keyboard:
      case ui.KeyEventDeviceType.hdmi:
        return false;
    }
  }

  /// Converts a Flutter key event into a gamepad button only when the event
  /// source really is a controller-like device. The exception is Flutter's
  /// `gameButton*` logical keys: those are gamepad-only keys and older tests /
  /// engines may still label them as keyboard events.
  static GamepadButton? fromKeyEvent(KeyEvent event) {
    final GamepadButton? button = fromLogicalKey(event.logicalKey);
    if (button == null) return null;
    if (!button.isDpad) return button;
    return isGamepadLikeDevice(keyEventDeviceType(event)) ? button : null;
  }

  static GamepadButton? fromLabel(String label) {
    for (final button in values) {
      if (button.label == label) return button;
    }
    return null;
  }

  LogicalKeyboardKey get logicalKey {
    switch (this) {
      case a:
        return LogicalKeyboardKey.gameButtonA;
      case b:
        return LogicalKeyboardKey.gameButtonB;
      case x:
        return LogicalKeyboardKey.gameButtonX;
      case y:
        return LogicalKeyboardKey.gameButtonY;
      case lb:
        return LogicalKeyboardKey.gameButtonLeft1;
      case rb:
        return LogicalKeyboardKey.gameButtonRight1;
      case lt:
        return LogicalKeyboardKey.gameButtonLeft2;
      case rt:
        return LogicalKeyboardKey.gameButtonRight2;
      case dpadUp:
        return LogicalKeyboardKey.arrowUp;
      case dpadDown:
        return LogicalKeyboardKey.arrowDown;
      case dpadLeft:
        return LogicalKeyboardKey.arrowLeft;
      case dpadRight:
        return LogicalKeyboardKey.arrowRight;
      case thumbLeft:
        return LogicalKeyboardKey.gameButtonThumbLeft;
      case thumbRight:
        return LogicalKeyboardKey.gameButtonThumbRight;
      case start:
        return LogicalKeyboardKey.gameButtonStart;
      case select:
        return LogicalKeyboardKey.gameButtonSelect;
      case mode:
        return LogicalKeyboardKey.gameButtonMode;
      // Android 把右摇杆横轴合成成 KEYCODE_BUTTON_15 / 16，Flutter 映射为
      // gameButton15 / gameButton16；桌面轮询器不经逻辑键，直接出枚举值。
      case rightStickLeft:
        return LogicalKeyboardKey.gameButton15;
      case rightStickRight:
        return LogicalKeyboardKey.gameButton16;
    }
  }
}

@immutable
class GamepadBinding {
  const GamepadBinding(this.button);
  final GamepadButton button;

  String serialize() => button.label;

  static GamepadBinding? deserialize(String s) {
    final button = GamepadButton.fromLabel(s);
    return button != null ? GamepadBinding(button) : null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GamepadBinding && button == other.button;

  @override
  int get hashCode => button.hashCode;
}

@immutable
class MouseBinding {
  const MouseBinding(this.button);

  /// DOM `MouseEvent.button`: 1=middle, 2=right, 3=back, 4=forward.
  final int button;

  static const Map<int, String> _knownButtons = {
    1: 'MouseMiddle',
    2: 'MouseRight',
    3: 'MouseBack',
    4: 'MouseForward',
  };

  String serialize() => _knownButtons[button] ?? 'Mouse$button';

  static MouseBinding? deserialize(String s) {
    for (final entry in _knownButtons.entries) {
      if (entry.value == s) return MouseBinding(entry.key);
    }
    if (s.startsWith('Mouse')) {
      final n = int.tryParse(s.substring(5));
      if (n != null) return MouseBinding(n);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is MouseBinding && button == other.button;

  @override
  int get hashCode => button.hashCode;

  @override
  String toString() => 'MouseBinding(${serialize()})';
}

/// 把 Flutter 的 [PointerDownEvent.buttons] 位掩码折成 [MouseBinding] / DOM
/// `MouseEvent.button` 用的**单个**按钮号，无法绑定的按下返回 null。
///
/// 左键（[kPrimaryMouseButton]）**故意**不可绑：WebView 运行时的分发在
/// `e.button === 0` 上直接早退（左键是主交互键，绑它会吞掉正常点击 / 划词选区），
/// 所以左键绑定永远不可能触发。多键同按（chord）按 中键(1) → 右键(2) → 后退(3) →
/// 前进(4) 的优先级取第一个非左键。
///
/// 绑定捕获（设置页的按键录制）与运行时分发（查词弹窗表面的 [Listener]）必须用
/// **同一个**折叠规则，否则会出现「设置里录到侧键、运行时却按另一个号去解析」的
/// 错位。故收在这里，两侧共用（TODO-1088 originally, BUG-1269 复诉时提升为共享）。
int? domMouseButtonFromPointerButtons(int buttons) {
  if (buttons & kMiddleMouseButton != 0) return 1;
  if (buttons & kSecondaryMouseButton != 0) return 2;
  if (buttons & kBackMouseButton != 0) return 3;
  if (buttons & kForwardMouseButton != 0) return 4;
  return null; // primary (kPrimaryMouseButton) or unknown → not bindable
}

/// [domMouseButtonFromPointerButtons] 的逆映射：DOM `MouseEvent.button` 号对应的
/// Flutter `buttons` 位，用来判断「这颗键松开了没有」（鼠标按住连发靠它停）。
/// 左键与未知号返回 null，与折叠规则同一个可绑定值域。
int? pointerButtonBitForDomMouseButton(int domButton) => switch (domButton) {
  1 => kMiddleMouseButton,
  2 => kSecondaryMouseButton,
  3 => kBackMouseButton,
  4 => kForwardMouseButton,
  _ => null,
};

/// 滚轮方向。滚轮是**离散事件**（没有按下/抬起），故它自成一个绑定通道，而不是
/// 塞进 [MouseBinding] 的按钮编号：按钮绑定按 `MouseEvent.button` 分发（中键/右键/
/// 侧键），滚轮按 `WheelEvent.deltaY` 的符号分发，两者的运行时判据根本不同。
enum WheelDirection {
  /// 向上滚（`deltaY < 0`）。
  up('WheelUp'),

  /// 向下滚（`deltaY > 0`）。
  down('WheelDown');

  const WheelDirection(this.token);

  /// 持久化 / 显示用的稳定 token（与 [InputBinding] 的键名同风格）。
  final String token;

  static WheelDirection? fromToken(String token) {
    for (final WheelDirection d in values) {
      if (d.token == token) return d;
    }
    return null;
  }

  /// 一次滚轮滚动的方向，[dy] 取 `PointerScrollEvent.scrollDelta.dy`；为 0（纯横滚）
  /// 返回 null。设置页的两处滚轮录制与运行时解析（查词弹窗矩形之外的滚轮，
  /// `LookupDismissBarrier`）共用这一个折叠函数，与 popup.js 按 `deltaY` 符号取方向
  /// 同口径——录到的方向与按下时解析的方向不会各折各的。
  static WheelDirection? fromScrollDy(double dy) =>
      dy > 0 ? down : (dy < 0 ? up : null);
}

/// 「修饰键 + 滚轮方向」绑定（Yomitan 式 Alt+滚轮）。裸滚轮永远是滚动内容，故这个
/// 通道**要求至少一个修饰键**才有意义——但数据结构不强制（空修饰集合可序列化往返），
/// 强制留给 UI 的捕获入口，保持数据层纯粹。
@immutable
class WheelBinding {
  const WheelBinding(this.direction, {this.modifiers = const {}});

  final WheelDirection direction;
  final Set<ModifierKey> modifiers;

  List<String> get _sortedModifierLabels =>
      (modifiers.toList()..sort((a, b) => a.index.compareTo(b.index)))
          .map((m) => m.label)
          .toList(growable: false);

  String serialize() =>
      <String>[..._sortedModifierLabels, direction.token].join('+');

  /// 与 [InputBinding.displayLabel] 同形（`Alt+WheelDown`，macOS 上 `⌥WheelDown`）。
  /// 本地化显示名在 `shortcut_labels.dart` 的 [WheelBindingLabel] 里（那里把方向
  /// 换成人话）。
  String get displayLabel => joinShortcutDisplayParts(<String>[
    ...shortcutModifierDisplayLabels(modifiers),
    direction.token,
  ]);

  static WheelBinding? deserialize(String s) {
    if (s.isEmpty) return null;
    final List<String> parts = s.split('+');
    final Set<ModifierKey> mods = <ModifierKey>{};
    WheelDirection? direction;
    for (final String part in parts) {
      final ModifierKey? mod = ModifierKey.fromLabel(part);
      if (mod != null) {
        mods.add(mod);
        continue;
      }
      direction ??= WheelDirection.fromToken(part);
    }
    if (direction == null) return null;
    return WheelBinding(direction, modifiers: mods);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WheelBinding &&
          direction == other.direction &&
          setEquals(modifiers, other.modifiers);

  @override
  int get hashCode =>
      Object.hash(direction, Object.hashAllUnordered(modifiers));

  @override
  String toString() => 'WheelBinding(${serialize()})';
}

@immutable
class ShortcutBindingSet {
  const ShortcutBindingSet({
    this.keyboardBindings = const [],
    this.gamepadBindings = const [],
    this.mouseBindings = const [],
    this.wheelBindings = const [],
  });

  final List<InputBinding> keyboardBindings;
  final List<GamepadBinding> gamepadBindings;
  final List<MouseBinding> mouseBindings;

  /// 修饰键 + 滚轮方向（查词弹窗的「上/下一个词条」）。老快照没有这个 key，
  /// [fromJson] 缺席即空表，不影响任何既有绑定（Never break userspace）。
  final List<WheelBinding> wheelBindings;

  Map<String, dynamic> toJson() => {
    'keyboard': keyboardBindings
        .map((b) => b.serialize())
        .toList(growable: false),
    'gamepad': gamepadBindings
        .map((b) => b.serialize())
        .toList(growable: false),
    'mouse': mouseBindings.map((b) => b.serialize()).toList(growable: false),
    'wheel': wheelBindings.map((b) => b.serialize()).toList(growable: false),
  };

  factory ShortcutBindingSet.fromJson(Map<String, dynamic> json) {
    final kbRaw = json['keyboard'];
    final gpRaw = json['gamepad'];
    final msRaw = json['mouse'];
    final whRaw = json['wheel'];
    return ShortcutBindingSet(
      keyboardBindings: kbRaw is List
          ? kbRaw
                .cast<String>()
                .map(InputBinding.deserialize)
                .whereType<InputBinding>()
                .toList(growable: false)
          : const [],
      gamepadBindings: gpRaw is List
          ? gpRaw
                .cast<String>()
                .map(GamepadBinding.deserialize)
                .whereType<GamepadBinding>()
                .toList(growable: false)
          : const [],
      mouseBindings: msRaw is List
          ? msRaw
                .cast<String>()
                .map(MouseBinding.deserialize)
                .whereType<MouseBinding>()
                .toList(growable: false)
          : const [],
      wheelBindings: whRaw is List
          ? whRaw
                .cast<String>()
                .map(WheelBinding.deserialize)
                .whereType<WheelBinding>()
                .toList(growable: false)
          : const [],
    );
  }

  ShortcutBindingSet copyWith({
    List<InputBinding>? keyboardBindings,
    List<GamepadBinding>? gamepadBindings,
    List<MouseBinding>? mouseBindings,
    List<WheelBinding>? wheelBindings,
  }) => ShortcutBindingSet(
    keyboardBindings: keyboardBindings ?? this.keyboardBindings,
    gamepadBindings: gamepadBindings ?? this.gamepadBindings,
    mouseBindings: mouseBindings ?? this.mouseBindings,
    wheelBindings: wheelBindings ?? this.wheelBindings,
  );
}

/// 当前按下的修饰键集合（Ctrl / Shift / Alt / Meta）。
///
/// 所有页面解析键盘绑定前都要拼这个集合，各自重建一份只会漂——阅读器与漫画页
/// 共用本函数，新页面也应直接调它，不要再抄一遍 [HardwareKeyboard] 四连判。
Set<ModifierKey> activeModifierKeys() {
  final Set<ModifierKey> modifiers = <ModifierKey>{};
  if (HardwareKeyboard.instance.isControlPressed) {
    modifiers.add(ModifierKey.ctrl);
  }
  if (HardwareKeyboard.instance.isShiftPressed) {
    modifiers.add(ModifierKey.shift);
  }
  if (HardwareKeyboard.instance.isAltPressed) {
    modifiers.add(ModifierKey.alt);
  }
  if (HardwareKeyboard.instance.isMetaPressed) {
    modifiers.add(ModifierKey.meta);
  }
  return modifiers;
}
