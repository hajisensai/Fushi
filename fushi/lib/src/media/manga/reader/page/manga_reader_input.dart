import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/media/audiobook/pointer_seek.dart'
    show isSeekToClickedSentenceButton;
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/shortcuts/input_binding.dart'
    show InputBinding, MouseBinding;
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show resolveMouseBindingActionForButton;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:material_ui/material_ui.dart' show Offset;

// 漫画阅读器输入解析的纯函数层：输入动作枚举、注册表动作 → 本页动作的上下文门控、
// 滚轮 / barrier 判据，以及正文 WebView 的四座输入桥脚本与键表。不持状态、不碰
// Widget；有状态的分派（长按节流、跨源去抖、逐格读、音量键）在
// [MangaReaderInputController]。与设计系统无关（纯逻辑）。

/// 漫画阅读器的输入动作：各输入通道解析出的 [ShortcutAction] 经
/// [mangaInputActionForShortcut] 门控后落成它，再由输入 controller 统一执行。
enum MangaReaderInputAction {
  previous,
  next,
  dismissDictionary,

  /// 「返回上一级」在本页没有更内层可退时的落点：退出漫画（走 maybePop，页面自己的
  /// [PopScope] 闸门照跑）。与 [dismissDictionary] 是同一个键（默认 Esc）的两级——
  /// 弹窗可见先关弹窗，没弹窗才退出，判据在 [mangaInputActionForShortcut]。
  backOrExit,

  /// 键盘平移（默认 Ctrl+方向键）：在放大后的页面上把**视野**朝该方向挪一步。
  ///
  /// 与 [previous]/[next] 是不同语义——翻页换的是 spread，平移只动当前页的视野，
  /// 所以不吃「webtoon 让位原生滚动」「弹窗可见让位」那两道翻页门控（见
  /// [mangaInputActionForShortcut]）：webtoon 的上下平移本来就等于滚文档。
  panUp,
  panDown,
  panLeft,
  panRight,

  /// BUG-1888：切换界面（顶栏页码/工具按钮 + 左上返回键）。漫画此前**没有任何**
  /// 隐藏界面的方式，这两块恒挂在画面上遮住页图；移动端还联动系统栏沉浸，隐藏
  /// 界面即真全屏。
  toggleChrome,

  /// Toggle the desktop window's fullscreen presentation without rebuilding
  /// the manga WebView or losing its current OCR/selection state.
  toggleFullscreen,

  /// 打开统计侧栏（快捷键 [ShortcutAction.mangaOpenStatistics]，与控制条统计键同一
  /// 执行体）。
  openStatistics,

  /// 停 / 续学习计时（快捷键 [ShortcutAction.mangaToggleStudyClock]，与控制条计时键、
  /// 统计侧栏暂停键同一执行体）。
  toggleStudyClock,

  /// 当前页书签加 / 删（快捷键 [ShortcutAction.mangaToggleBookmark]，反馈
  /// FhspOXxPl_）。与书签面板「当前页」那一行同一执行体
  /// `MangaBookmarksController.toggle`。
  toggleBookmark,

  /// 逐格读（气泡聚焦）进 / 出（快捷键 [ShortcutAction.mangaToggleBubbleFocus]，
  /// 与气泡放大浮层右上角的「⤢」同一执行体）。
  toggleBubbleFocus,

  /// 朗读 / 漫画有声的播放暂停、上一句、下一句（快捷键
  /// [ShortcutAction.mangaAudioPlayPause] 等，只开键盘通道）。
  readAloudPlayPause,
  readAloudPrevious,
  readAloudNext,

  /// 查词弹窗自己的动作（[ShortcutScope.dictionaryPopup]：下 / 上一个词条、制卡、
  /// 发音、目录、内容内搜索、上 / 下一个词典、到顶 / 到底）。漫画计划里弹窗覆盖层排在页面层之后，只有本页没占的键才落到这里；由输入
  /// controller 在可见弹窗上执行（BUG-5968，与手柄同一个执行体）。
  popupNextEntry,
  popupPrevEntry,
  popupMineEntry,
  popupPlayAudio,
  popupToggleToc,
  popupOpenFind,
  popupPrevDictionary,
  popupNextDictionary,
  popupScrollTop,
  popupScrollBottom,
}

/// [MangaReaderInputAction] 里查词弹窗动作 ↔ [ShortcutAction] 的一一对应（两个方向都从
/// 这一张表派生，新增弹窗动作只改这里）。
const Map<ShortcutAction, MangaReaderInputAction> kMangaPopupInputActions =
    <ShortcutAction, MangaReaderInputAction>{
      ShortcutAction.popupNextEntry: MangaReaderInputAction.popupNextEntry,
      ShortcutAction.popupPrevEntry: MangaReaderInputAction.popupPrevEntry,
      ShortcutAction.popupMineEntry: MangaReaderInputAction.popupMineEntry,
      ShortcutAction.popupPlayAudio: MangaReaderInputAction.popupPlayAudio,
      ShortcutAction.popupToggleToc: MangaReaderInputAction.popupToggleToc,
      ShortcutAction.popupOpenFind: MangaReaderInputAction.popupOpenFind,
      ShortcutAction.popupPrevDictionary:
          MangaReaderInputAction.popupPrevDictionary,
      ShortcutAction.popupNextDictionary:
          MangaReaderInputAction.popupNextDictionary,
      ShortcutAction.popupScrollTop: MangaReaderInputAction.popupScrollTop,
      ShortcutAction.popupScrollBottom:
          MangaReaderInputAction.popupScrollBottom,
    };

/// 一次键盘平移移动的视口比例。按比例而非像素，1080p 与 4K 手感一致。
const double kMangaPanStepFraction = 0.15;

/// 翻页桥（`onMangaNavigationKey`）的固定键表。抽成常量是为了让命令键桥
/// （[mangaCommandKeyBridgeTokens]）能剔除与之重叠的 token。
const List<String> _kNavigationBridgeKeys = <String>[
  'ArrowLeft',
  'ArrowRight',
  'Escape',
  'Esc',
  'F11',
];

/// 平移桥（`onMangaPanKey`）的固定键表，用途同 [_kNavigationBridgeKeys]。
const List<String> _kPanBridgeKeys = <String>[
  'Ctrl+ArrowUp',
  'Ctrl+ArrowDown',
  'Ctrl+ArrowLeft',
  'Ctrl+ArrowRight',
];

String mangaHorizontalKeyTurn({
  required String direction,
  required bool rightKey,
}) {
  final bool rtl = direction == 'rtl';
  return rightKey == rtl ? 'prev' : 'next';
}

/// 逐格读里 Flutter 持焦时的 Tab / Shift+Tab：返回跳气泡的步长（+1 / -1），
/// 不归逐格读时返回 null（Tab 照常交给焦点遍历）。与 WebView 持焦那条
/// （`manga_bubble_focus_js.dart` 的 keydown 监听）同口径：固定键、只在逐格读
/// 开着时拦、带 Ctrl / Alt / Meta 的组合不拦。
int? mangaBubbleFocusTabStep(
  LogicalKeyboardKey key, {
  required bool focusActive,
  required bool shift,
  required bool control,
  required bool alt,
  required bool meta,
}) {
  if (!focusActive || key != LogicalKeyboardKey.tab) return null;
  if (control || alt || meta) return null;
  return shift ? -1 : 1;
}

/// 把注册表解析出的 [ShortcutAction] 落成本页的输入动作。
///
/// 键位本身由 [FushiShortcutRegistry]（`ShortcutScope.manga`）解析，左右方向键的朝向
/// 再由 [resolveMangaArrowPageTurn] 按跨页方向校正——两步都在调用侧完成，本函数
/// 只负责「拿到动作之后，当前上下文该不该执行它」这层门控。
///
/// [crossPageStep] = 触发键是否为**跨页步进**语义（左/右方向键、D-pad 左右与
/// 手柄翻页键 RB/LB），两道门控都不适用：webtoon 的纵向滚动不影响跨页步进
/// （手柄没有原生滚动路径，webtoon 也用锚点跳页）；词典弹窗可见时也要「关弹窗
/// 并翻页」（本页与阅读器的关键差异）。其余前进/后退键则要让位——弹窗可见时空格
/// 归词典自己，webtoon 模式下纵向键归 WebView 原生滚动。
MangaReaderInputAction? mangaInputActionForShortcut({
  required ShortcutAction? action,
  required bool crossPageStep,
  required bool dictionaryShown,
  required MangaReadingMode mode,
}) {
  if (action == null) return null;
  // 查词弹窗动作只在弹窗可见时由覆盖层解析出来，不受下面任何翻页 / 视野门控。
  final MangaReaderInputAction? popupAction = kMangaPopupInputActions[action];
  if (popupAction != null) return popupAction;
  if (action == ShortcutAction.globalToggleFullscreen) {
    return MangaReaderInputAction.toggleFullscreen;
  }
  if (action == ShortcutAction.mangaDismissDict) {
    return dictionaryShown ? MangaReaderInputAction.dismissDictionary : null;
  }
  // 「返回上一级」（universal，默认 Esc / 手柄 B）的两级阶梯：弹窗可见先关弹窗，
  // 没弹窗才退出漫画。此前本页**根本没有退出动作**——Esc 只绑 mangaDismissDict，
  // 无弹窗时解析成 null 就地丢弃；而正文是原生 WebView，键经 JS 桥
  // （`stopPropagation: true`）转进 Dart，丢弃后也不会再冒泡到全局 Esc 兜底，
  // 于是漫画里按 Esc 是**死键**、退不出去。这一支就是那个 bug 的根因修复。
  if (action == ShortcutAction.globalBack) {
    return dictionaryShown
        ? MangaReaderInputAction.dismissDictionary
        : MangaReaderInputAction.backOrExit;
  }
  // BUG-1888：切换界面。与平移同理排在两道翻页门控**之前**——它既不翻页也不动
  // 视野，「webtoon 让位原生滚动」与「弹窗可见让位」对它都不适用：正在查词时
  // 想把顶栏收掉看清页图，是完全合理的操作。
  if (action == ShortcutAction.mangaToggleChrome) {
    return MangaReaderInputAction.toggleChrome;
  }
  // 统计侧栏 / 停续计时同理排在翻页门控之前：都不翻页，查词弹窗开着、webtoon
  // 模式下照样该能用。
  if (action == ShortcutAction.mangaOpenStatistics) {
    return MangaReaderInputAction.openStatistics;
  }
  if (action == ShortcutAction.mangaToggleStudyClock) {
    return MangaReaderInputAction.toggleStudyClock;
  }
  // 书签同理：不翻页、不动视野，查词弹窗开着 / webtoon 模式下照样能给当前页
  // 加书签。
  if (action == ShortcutAction.mangaToggleBookmark) {
    return MangaReaderInputAction.toggleBookmark;
  }
  // 逐格读同理：不翻页，弹窗开着 / webtoon 模式下照样能进出。
  if (action == ShortcutAction.mangaToggleBubbleFocus) {
    return MangaReaderInputAction.toggleBubbleFocus;
  }
  // 朗读 / 漫画有声的播放控制同理：不翻页、不动视野，任何模式下都执行。
  final MangaReaderInputAction? readAloud = switch (action) {
    ShortcutAction.mangaAudioPlayPause =>
      MangaReaderInputAction.readAloudPlayPause,
    ShortcutAction.mangaAudioPreviousLine =>
      MangaReaderInputAction.readAloudPrevious,
    ShortcutAction.mangaAudioNextLine => MangaReaderInputAction.readAloudNext,
    _ => null,
  };
  if (readAloud != null) return readAloud;
  // 平移排在两道翻页门控**之前**：它动的是当前页的视野、不是 spread，所以
  // 「webtoon 让位原生滚动」与「弹窗可见让位」都不适用——webtoon 的上下平移本身
  // 就是滚文档，弹窗开着时也该能挪画面去看被挡住的部分。
  final MangaReaderInputAction? pan = switch (action) {
    ShortcutAction.mangaPanUp => MangaReaderInputAction.panUp,
    ShortcutAction.mangaPanDown => MangaReaderInputAction.panDown,
    ShortcutAction.mangaPanLeft => MangaReaderInputAction.panLeft,
    ShortcutAction.mangaPanRight => MangaReaderInputAction.panRight,
    _ => null,
  };
  if (pan != null) return pan;
  if (!crossPageStep) {
    if (dictionaryShown) return null;
    if (mode.isContinuous) return null;
  }
  return switch (action) {
    ShortcutAction.mangaPageForward => MangaReaderInputAction.next,
    ShortcutAction.mangaPageBackward => MangaReaderInputAction.previous,
    _ => null,
  };
}

MangaReaderInputAction? mangaWheelInputAction(Offset delta) {
  final double dominant = delta.dy.abs() >= delta.dx.abs()
      ? delta.dy
      : delta.dx;
  if (dominant.abs() < 2) return null;
  return dominant > 0
      ? MangaReaderInputAction.next
      : MangaReaderInputAction.previous;
}

/// BUG-2553：barrier 点击转发到覆盖层 `__mangaBarrierTapAt` 后的三态结果 →
/// 要不要关弹窗栈。只有命中**新字**（'hit'，onTextSelected 会接着换词）才保留
/// 弹窗；'same'（再点同一个字）、'miss'（点空白）、eval 失败 / 返回不认识的值
/// 一律关栈——宁可多关一次，也不能让弹窗卡住关不掉。各平台 evaluateJavascript
/// 对字符串返回值有的裸给、有的带 JSON 引号，两种都认。
bool mangaBarrierTapClosesPopup(Object? raw) {
  if (raw is! String) return true;
  final String verdict = raw.trim().replaceAll('"', '');
  return verdict != 'hit';
}

/// Native WebView2 owns keyboard focus while the user is reading. Forward
/// navigation keys from the manga document to Dart so page turns do not
/// depend on the platform view bubbling key events through Flutter.
/// 走共享生成器而非自写一份：手写版少了「放行修饰键组合 / IME 组字 / 输入框」
/// 三条放行判据，会吞掉 Ctrl+方向键，以及词典搜索框里的方向键。
///
/// 长按转发且回传 `e.repeat`（`reportRepeats`）：长按 ← / → 连发翻页，但由 Dart 侧
/// [MangaReaderInputController] 的长按判据 等上一页动画落定才放行（反馈 uz_2m0E_Eu ②），Esc / F11 的
/// 自动重复在那里按「不可连发」丢掉——与 Flutter 持焦路径同一判据；
/// `stopPropagation: true` 保留独占（这些键必须只给 Dart）。`'Esc'` 与
/// `'Escape'` 都列进键表，旧浏览器归一由 [MangaReaderInputController.handleBridgeToken] 完成。
final String mangaNavigationKeyBridgeScript = webViewKeyBridgeScript(
  handlerName: 'onMangaNavigationKey',
  keys: _kNavigationBridgeKeys,
  forwardRepeats: true,
  reportRepeats: true,
  stopPropagation: true,
);

/// 键盘平移专用的第二座桥。
///
/// 单独一座而不是往 [mangaNavigationKeyBridgeScript] 的键表里加：翻页那座是
/// `forwardRepeats: false`（本页有意「按住方向键不堆翻页风暴」），而平移恰恰要连发
/// ——按住 Ctrl+↓ 应该持续挪画面。生成器按 handlerName 派生独立闭包与安装守卫，
/// 同一 document 里多座桥共存互不干扰（见 webViewKeyBridgeScript 文档）。
///
/// 键表是**默认键位**的 token。回传后仍走 [MangaReaderInputController.handleBridgeToken] →
/// 注册表解析，所以改键在 Flutter 持焦路径立即生效；但 WebView2 持焦时只有列在
/// 这张表里的键会被截获——这是翻页桥既有的同款限制（它的表同样是硬编码的
/// ArrowLeft/ArrowRight），不是本次新引入的，要根治得让两座桥的 token 表都从
/// 注册表实时生成，单独立项。
final String mangaPanKeyBridgeScript = webViewKeyBridgeScript(
  handlerName: 'onMangaPanKey',
  keys: _kPanBridgeKeys,
  forwardRepeats: true,
  stopPropagation: true,
);

/// 第三座桥：**鼠标按钮**。
///
/// 与前两座（键盘）分开的两个理由，都不是风格问题：
///   · 按钮表必须**按当前绑定实时生成**——桥只回传列在表里的按钮号，硬编码就等于
///     「改了绑定，WebView 持有指针时还按老按钮响应」；
///   · 复用键盘那两座的 handlerName 会连带把它们的**键表覆盖成空**（脚本每次注入
///     都重写 `window[keysVar]`），翻页键当场失效。
///
/// 只在**指针归 WebView** 的平台安装（[hostOwnsWebViewPointerInput] 为 false）。
/// Windows 上指针先到 Flutter，页面根 [Listener] 已经接住，再装一份 JS 监听会让
/// 中键/右键各触发两次（翻页会翻两页）。
String mangaMouseBridgeScript(List<int> buttons) => webViewKeyBridgeScript(
  handlerName: 'onMangaMouseButton',
  mouseButtons: buttons,
  installMouseListeners: true,
  repeatMouseHold: true,
  stopPropagation: true,
);

/// 第四座桥：**命令键**（不翻页、不动视野的单发动作）。
///
/// 前两座键盘桥的键表是硬编码的默认 token，只覆盖翻页 / 平移；切换界面（M）、
/// 统计（I）、计时（P）、书签（B，反馈 FhspOXxPl_）这类动作在 WebView2 持有
/// 键盘焦点时按下去只存在于 DOM 里、到不了 Dart——Windows 上点过一下页面后快捷键
/// 就「按了没反应」，改键更是无从生效。这些动作在 [mangaInputActionForShortcut] 里都
/// 排在两道翻页门控**之前**、任何模式下都执行，所以截获它们的键不会抢走 webtoon
/// 原生滚动或词典弹窗的按键——这正是它们能安全地按**当前绑定**实时生成键表、
/// 而翻页桥不能的理由（翻页桥若按绑定生成，会把 webtoon 让给原生滚动的
/// ↑/↓/Space 也截走）。
///
/// 与 [mangaMouseBridgeScript] 同一范式：键表随每次换窗注入时按注册表重算，生成器把
/// 表存在 window 槽里、listener 只装一次，改键后下一次注入即生效。
const List<ShortcutAction> kMangaCommandKeyActions = <ShortcutAction>[
  ShortcutAction.mangaToggleChrome,
  ShortcutAction.mangaOpenStatistics,
  ShortcutAction.mangaToggleStudyClock,
  ShortcutAction.mangaToggleBookmark,
  ShortcutAction.mangaToggleBubbleFocus,
  ShortcutAction.mangaAudioPlayPause,
  ShortcutAction.mangaAudioPreviousLine,
  ShortcutAction.mangaAudioNextLine,
];

/// [kMangaCommandKeyActions] 当前键盘绑定的桥 token（[InputBinding.bridgeToken]）。
///
/// 已在翻页桥 / 平移桥键表里的 token 剔除：同一次按键被两座桥各回传一次就会
/// 执行两遍（切换类动作连按两次 = 没按）。
List<String> mangaCommandKeyBridgeTokens(FushiShortcutRegistry registry) {
  final List<String> tokens = <String>[];
  for (final ShortcutAction action in kMangaCommandKeyActions) {
    for (final InputBinding binding
        in registry.bindingsFor(action).keyboardBindings) {
      final String token = binding.bridgeToken;
      if (_kNavigationBridgeKeys.contains(token) ||
          _kPanBridgeKeys.contains(token) ||
          tokens.contains(token)) {
        continue;
      }
      tokens.add(token);
    }
  }
  return tokens;
}

/// 查词弹窗自己四个动作（[kMangaPopupInputActions] 的键）当前键盘绑定的桥 token：正文
/// WebView 持焦时弹窗的键也要回到 Dart（BUG-5968）。走命令键桥的 `popupKeys`，**只在
/// 有可见弹窗时**截获——不然绑在弹窗动作上的 ↑ / ↓ 平时也被截走，webtoon 就失去原生
/// 滚动，与 [kMangaCommandKeyActions]「不抢原生滚动」的前提相悖。剔除规则与
/// [mangaCommandKeyBridgeTokens] 相同，且不与它重复。
List<String> mangaPopupKeyBridgeTokens(FushiShortcutRegistry registry) {
  final List<String> command = mangaCommandKeyBridgeTokens(registry);
  final List<String> tokens = <String>[];
  for (final ShortcutAction action in kMangaPopupInputActions.keys) {
    for (final InputBinding binding
        in registry.bindingsFor(action).keyboardBindings) {
      final String token = binding.bridgeToken;
      if (_kNavigationBridgeKeys.contains(token) ||
          _kPanBridgeKeys.contains(token) ||
          command.contains(token) ||
          tokens.contains(token)) {
        continue;
      }
      tokens.add(token);
    }
  }
  return tokens;
}

/// 命令键桥脚本。`forwardRepeats: false`：按住 B 不该来回加删书签；
/// `stopPropagation: true`：与翻页桥同样独占给 Dart。[popupKeys] 见
/// [mangaPopupKeyBridgeTokens]。
String mangaCommandKeyBridgeScript(
  List<String> tokens, {
  List<String> popupKeys = const <String>[],
}) => webViewKeyBridgeScript(
  handlerName: 'onMangaCommandKey',
  keys: tokens,
  popupKeys: popupKeys,
  forwardRepeats: false,
  stopPropagation: true,
);

/// [button] 这次按下归不归「跳到点击句」：绑定解析到它，且漫画页自己的分派计划
/// （[ShortcutSurface.manga]）没把这个键派给别的动作。
bool mangaSeekToClickedLineClaimsButton(
  FushiShortcutRegistry registry,
  int button,
) =>
    isSeekToClickedSentenceButton(registry, button) &&
    resolveMouseBindingActionForButton(
          registry: registry,
          button: button,
          surface: ShortcutSurface.manga,
        ) ==
        null;

/// 本页鼠标桥要拦截的按钮号：漫画页分派计划（[ShortcutSurface.manga]）自解析各层
/// 上**所有**已绑按钮的并集。
///
/// 取并集而不是只取 manga：桥不做解析，它只决定「哪些按钮值得回传」，解析仍由
/// Dart 侧的 [MangaReaderInputController.handleBridgeToken] 按完整阶梯做。漏一个按钮号，那个绑定在
/// WebView 持有指针时就是死的。
List<int> mangaMouseBridgeButtons(FushiShortcutRegistry registry) {
  final List<int> buttons = <int>[];
  for (final ScopeLayer layer in ShortcutSurface.manga.resolvedLayers) {
    for (final ShortcutAction action in layer.actionsOn(
      ShortcutChannel.mouse,
    )) {
      for (final MouseBinding binding
          in registry.bindingsFor(action).mouseBindings) {
        if (!buttons.contains(binding.button)) buttons.add(binding.button);
      }
    }
  }
  return buttons;
}
