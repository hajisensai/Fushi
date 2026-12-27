/// 页面快捷键在自己界面上的**唯一**解析入口（键盘与手柄共用），连同查词弹窗覆盖层。
///
/// 查词弹窗的动作（上 / 下一个词条、制卡、发音、目录、内容内搜索）属于 [ShortcutScope.dictionaryPopup]，
/// 它们在每个界面的分派计划里是一层条件覆盖层（[ShortcutLayerDispatch.overlay]）：弹窗
/// 可见时才参与，位置由界面自己的层表写明（阅读器 / 视频页排在页面层之前，其余排在之后）。
///
/// 此前只有手柄走这条路（`resolveSurfaceGamepadButton`）；键盘那一侧每个页面各自
/// `registry.resolve(界面, KeyboardShortcutInput(...))`，解析不到覆盖层，于是视频页只
/// 手接了制卡一个键，「上 / 下一个词条」「发音」的键盘绑定在设置里配得上、在所有 app
/// 内宿主上按了都没反应（BUG-5968）。本文件把「带上弹窗可见性解析 + 在弹窗上执行」收成
/// 一处，键盘与手柄同一条：页面只能经这里解析，覆盖层的位置只由计划决定
/// （`shortcut_surface_plan_test` 的源码守卫按构造点守着）。
///
/// 三个入口按页面执行结构选用：
///   * [resolveSurfaceShortcut]：解析并就地在弹窗上执行弹窗动作，返回命中与是否已在
///     弹窗上执行。页面执行体是「拿到动作就执行」的直线结构时用它。
///   * [resolveSurfaceShortcutAction] + [runDictionaryPopupShortcut]：只解析（纯函数），
///     弹窗动作交给页面自己的统一执行体，执行体里调 [runDictionaryPopupShortcut]。给
///     「解析结果还要再经方向校正 / 长按判定才执行」的页面（阅读器、视频页）。
///   * [tryDictionaryPopupShortcut]：没有页面处理器的地方（app 根兜底、texthooker 的
///     硬件键处理器）只问弹窗覆盖层。
///   * [resolveDictionaryPopupWheelAction]：指针在弹窗矩形之外（落在
///     `LookupDismissBarrier` 上）的滚轮。弹窗开着时 barrier 盖住整个宿主页面，这是
///     每个宿主共用的唯一入口；按宿主界面的计划解析（没有界面就只问弹窗界面），只认
///     弹窗动作。
library;

import 'dart:async' show unawaited;

import 'package:fushi/src/models/popup_header_buttons.dart'
    show kPopupTocSearchFeatureEnabled;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

/// 一次界面解析的命中：[action] 是计划给出的动作，[ranOnPopup] 为 true 表示它是弹窗动作
/// 且已经（或按长按规则有意不重复地）在可见弹窗上处理过——页面必须把这次输入当作已消费，
/// 不能再执行或冒泡（冒泡到 app 根会被覆盖层再执行一次）。
typedef SurfaceShortcutHit = ({ShortcutAction action, bool ranOnPopup});

/// 把 [input] 在 [surface] 的分派计划上解析成动作（纯函数，不执行）。
///
/// 弹窗可见时连同该界面层表里声明的查词弹窗覆盖层一起解析（位置按层表），所以结果可能
/// 是 [ShortcutScope.dictionaryPopup] 的动作——调用方的执行体必须经
/// [runDictionaryPopupShortcut] 执行它（守卫要求调用本函数的库里出现那个调用）。
ShortcutAction? resolveSurfaceShortcutAction(
  FushiShortcutRegistry registry,
  ShortcutSurface surface,
  ShortcutInput input,
) => registry.resolveInLayers(
  surface.resolutionLayers(
    dictionaryPopupVisible: DictionaryPopupGamepadRegistry.current != null,
  ),
  input,
);

/// 解析 [input] 并在弹窗动作命中时就地在可见弹窗上执行。
///
/// [isRepeat]：按住键产生的重复沿。弹窗动作一律只认按下沿（与 popup.js 自己的键盘监听
/// 同口径：长按不连发制卡 / 发音 / 翻词条），重复沿命中弹窗动作时返回
/// `ranOnPopup: true` 但不执行——这次输入仍算已消费，不漏给下层。
SurfaceShortcutHit? resolveSurfaceShortcut(
  FushiShortcutRegistry registry,
  ShortcutSurface surface,
  ShortcutInput input, {
  bool isRepeat = false,
}) {
  final ShortcutAction? action = resolveSurfaceShortcutAction(
    registry,
    surface,
    input,
  );
  if (action == null) return null;
  if (action.scope != ShortcutScope.dictionaryPopup) {
    return (action: action, ranOnPopup: false);
  }
  if (isRepeat) {
    return (
      action: action,
      ranOnPopup: DictionaryPopupGamepadRegistry.current != null,
    );
  }
  return (action: action, ranOnPopup: runDictionaryPopupShortcut(action));
}

/// 指针在查词弹窗矩形**之外**的一次滚轮命中的弹窗动作（纯函数，不执行；执行体经
/// [runDictionaryPopupShortcut]）。没有可见弹窗、没命中、或命中的不是弹窗动作时返回 null，
/// 调用方照旧按自己的滚轮语义处理（阅读器滚动关窗、漫画关窗翻页……）。
///
/// 弹窗开着时宿主页面被 `LookupDismissBarrier` 整个盖住，页面自己的滚轮处理（视频页
/// 画面调音量、阅读器正文滚动 / 翻页）一个事件都收不到，所以 barrier 是弹窗矩形之外
/// 滚轮的唯一落点，每个宿主共用。弹窗矩形之内的滚轮先到弹窗 WebView，由 popup.js 按
/// 注入的绑定判定，两处按命中测试互斥，一次滚动只会走其中一处。
///
/// [hostSurface] 非 null 时按该界面弹窗可见时的层序解析：覆盖层在计划里的位置决定与
/// 页面绑定撞键时谁赢（阅读器 / 视频页弹窗层在前，其余界面页面层在前）。页面层的滚轮命中不归
/// 这里执行（barrier 不是页面滚轮的派发点），一律返回 null。没有界面的宿主只问
/// [ShortcutSurface.dictionaryPopup]。
ShortcutAction? resolveDictionaryPopupWheelAction(
  FushiShortcutRegistry registry,
  ShortcutSurface? hostSurface,
  WheelShortcutInput input,
) {
  if (DictionaryPopupGamepadRegistry.current == null) return null;
  final ShortcutAction? action = hostSurface == null
      ? registry.resolve(ShortcutSurface.dictionaryPopup, input)
      : resolveSurfaceShortcutAction(registry, hostSurface, input);
  if (action == null || action.scope != ShortcutScope.dictionaryPopup) {
    return null;
  }
  return action;
}

/// 只问查词弹窗覆盖层（[ShortcutSurface.dictionaryPopup]）：有可见弹窗且 [input] 命中
/// 弹窗动作时执行并返回 true。给没有页面处理器的派发点用：app 根兜底
/// （`wrapWithGlobalNavigation`，它的层表里覆盖层排在最前）与弹窗挂在根 Overlay、
/// 收不到页面焦点的宿主（texthooker 的硬件键处理器）。
bool tryDictionaryPopupShortcut(
  FushiShortcutRegistry registry,
  ShortcutInput input, {
  bool isRepeat = false,
}) {
  final DictionaryPopupGamepadHooks? hooks =
      DictionaryPopupGamepadRegistry.current;
  if (hooks == null) return false;
  final ShortcutAction? action = registry.resolve(
    ShortcutSurface.dictionaryPopup,
    input,
  );
  if (action == null) return false;
  if (isRepeat) return true;
  return runDictionaryPopupAction(hooks, action);
}

/// 在当前可见的查词弹窗上执行 [action]。[action] 不是弹窗动作、或没有可见弹窗时返回
/// false（调用方据此决定要不要继续把输入交给下层）。
bool runDictionaryPopupShortcut(ShortcutAction action) {
  if (action.scope != ShortcutScope.dictionaryPopup) return false;
  final DictionaryPopupGamepadHooks? hooks =
      DictionaryPopupGamepadRegistry.current;
  if (hooks == null) return false;
  return runDictionaryPopupAction(hooks, action);
}

/// 在 [hooks] 指向的可见弹窗上执行查词弹窗动作；[action] 不是弹窗动作返回 false。
/// 键盘 / 手柄 / 弹窗回传 token 共用这一个执行体（点弹窗里既有的按钮，不另起桥）。
bool runDictionaryPopupAction(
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
    case ShortcutAction.popupToggleToc:
      if (!kPopupTocSearchFeatureEnabled) return false;
      final Future<void> Function()? toggleToc = hooks.toggleToc;
      if (toggleToc == null) return false;
      unawaited(toggleToc());
      return true;
    case ShortcutAction.popupOpenFind:
      if (!kPopupTocSearchFeatureEnabled) return false;
      final Future<void> Function()? openFind = hooks.openFind;
      if (openFind == null) return false;
      unawaited(openFind());
      return true;
    case ShortcutAction.popupPrevDictionary:
      return _runPopupJump(hooks, DictionaryPopupJump.prevDictionary);
    case ShortcutAction.popupNextDictionary:
      return _runPopupJump(hooks, DictionaryPopupJump.nextDictionary);
    case ShortcutAction.popupScrollTop:
      return _runPopupJump(hooks, DictionaryPopupJump.top);
    case ShortcutAction.popupScrollBottom:
      return _runPopupJump(hooks, DictionaryPopupJump.bottom);
    default:
      return false;
  }
}

bool _runPopupJump(
  DictionaryPopupGamepadHooks hooks,
  DictionaryPopupJump target,
) {
  final Future<void> Function(DictionaryPopupJump target)? jump = hooks.jump;
  if (jump == null) return false;
  unawaited(jump(target));
  return true;
}
