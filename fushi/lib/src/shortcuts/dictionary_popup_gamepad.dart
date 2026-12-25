/// dictionaryPopup scope 的手柄执行钩子与进程级登记处（手柄重设计 P2）。
///
/// 为什么在 shortcuts 层放一个纯回调对象、而不是直接引用
/// `DictionaryPopupController` / `DictionaryPopupWebViewState`：
/// GamepadService（shortcuts 层）是消费方，弹窗栈与 WebView 状态在 pages 层——
/// 依赖必须单向（pages → shortcuts）。controller 在自己那侧构造好钩子注册进来，
/// 服务侧只见函数，不见弹窗类型。
///
/// 分发次序由分派计划（`ShortcutSurface` 各界面层表里的查词弹窗覆盖层）决定：
/// 阅读器 / 视频页把覆盖层排在页面层之前（页面手柄键位占满了 dpad 上下 / X / Y，
/// 不先给弹窗就不可达），其余界面排在页面层之后。页面手柄处理器一律经
/// `resolveSurfaceGamepadButton` 按层表解析；页面执行体让路的按钮由
/// `GamepadService._dispatchButton` / `wrapWithGlobalNavigation` 经
/// `tryDictionaryPopupGamepadButton` 再问一次覆盖层。
library;

import 'package:flutter/foundation.dart'
    show
        Listenable,
        ValueListenable,
        ValueNotifier,
        VoidCallback,
        visibleForTesting;

/// 弹窗内跳转的落点；[actionId] 是 popup.js `fushiPopupRunAction` 的动作 id，与
/// `popupScopeJsActionIds` 里同名动作的取值相同。
enum DictionaryPopupJump {
  prevDictionary('dictprev'),
  nextDictionary('dictnext'),
  top('top'),
  bottom('bottom');

  const DictionaryPopupJump(this.actionId);

  final String actionId;
}

/// 一组由弹窗宿主（`DictionaryPopupController`）提供的执行回调。全部指向
/// **栈顶可见**弹窗；无可见弹窗时 [hasVisiblePopup] 为 false，登记处直接跳过。
class DictionaryPopupGamepadHooks {
  const DictionaryPopupGamepadHooks({
    required this.hasVisiblePopup,
    required this.entryMove,
    required this.mineFirstEntry,
    required this.playFirstAudio,
    required this.scrollBy,
    this.toggleToc,
    this.openFind,
    this.jump,
    this.visibilityChanges,
  });

  /// 当前栈里是否有可见弹窗（常驻隐藏热槽不算）。
  final bool Function() hasVisiblePopup;

  /// 词条焦点移到下/上一个词条并滚进视口（popup.js
  /// `fushiFocusDictionaryEntryMove`，与 Alt+滚轮同一执行体）。
  final Future<void> Function(bool forward) entryMove;

  /// 制卡：点第一个可见词条的加号（`fushiPopupMineFirstEntry`，单一制卡桥）。
  final Future<void> Function() mineFirstEntry;

  /// 发音：点第一个可见词条的发音按钮（`fushiPopupPlayFirstAudio`）。
  final Future<void> Function() playFirstAudio;

  /// 右摇杆连续滚动弹窗内容 [dy] CSS 像素（正=内容向下滚）。
  final Future<void> Function(double dy) scrollBy;

  /// 开关总目录（popup.js `fushiPopupToggleToc`）。null = 该弹窗表面没有目录入口，
  /// 动作不认领（输入交还下层）。
  final Future<void> Function()? toggleToc;

  /// 打开内容内搜索并把键盘焦点交进弹窗（popup.js `fushiPopupOpenFind`）。null = 该
  /// 表面收不到键盘（游戏内查词卡片永不得焦），动作不认领。
  final Future<void> Function()? openFind;

  /// 上 / 下一个词典、到结果顶 / 底（popup.js `fushiPopupJump`）。null = 该表面没接，
  /// 动作不认领。
  final Future<void> Function(DictionaryPopupJump target)? jump;

  /// [hasVisiblePopup] 可能变化时通知（弹窗栈 controller 自己；独立弹窗 WebView 的
  /// 「在不在台上」）。登记处据此维护 [DictionaryPopupGamepadRegistry.visible]，不轮询。
  /// null = 可见性只随 push / pop 变化（测试里的常量钩子）。
  final Listenable? visibilityChanges;
}

/// 进程级登记栈（与 `PageScrollRegistry` 同构）：每个弹窗栈 controller 构造时 push、
/// dispose 时 pop；不归 controller 管的独立弹窗 WebView 挂载时 push、卸载时 pop
/// （`DictionaryPopupShortcutRouting`）。[current] 取**最近一次变为可见**的一组钩子：
/// 钩子的可见性由 false 变 true 时移到栈顶，所以同时有两处弹窗在屏上时（根 Overlay
/// 的共享查词浮层盖在页面弹窗上），后弹出的那个——也就是画在上面的那个——接动作；
/// 「首页 controller 常驻但视频页在顶」的歧义由可见性过滤消掉。
///
/// [visible] 是 `current != null` 的可监听版本（BUG-5968）：网页键桥只在有可见弹窗时
/// 才截获弹窗动作的键，第三方网站平时照常收到这些组合键（`webViewKeyBridgeScript` 的
/// `popupKeys`），翻转由各钩子的 [DictionaryPopupGamepadHooks.visibilityChanges] 驱动。
class DictionaryPopupGamepadRegistry {
  DictionaryPopupGamepadRegistry._();

  static final List<DictionaryPopupGamepadHooks> _stack =
      <DictionaryPopupGamepadHooks>[];

  /// 每组钩子的可见性监听与上次观察到的可见性（判上升沿用）。
  static final Map<DictionaryPopupGamepadHooks, _HooksWatch> _watches =
      <DictionaryPopupGamepadHooks, _HooksWatch>{};

  static final ValueNotifier<bool> _visible = ValueNotifier<bool>(false);

  /// 当前是否有可见的 app 内查词弹窗（= [current] 非 null）。只在真正翻转时通知。
  static ValueListenable<bool> get visible => _visible;

  static void push(DictionaryPopupGamepadHooks hooks) {
    if (_watches.containsKey(hooks)) return;
    _stack.add(hooks);
    final _HooksWatch watch = _HooksWatch(
      shown: hooks.hasVisiblePopup(),
      listener: () => _onVisibilityChanged(hooks),
    );
    _watches[hooks] = watch;
    hooks.visibilityChanges?.addListener(watch.listener);
    _syncVisible();
  }

  static void pop(DictionaryPopupGamepadHooks hooks) {
    final _HooksWatch? watch = _watches.remove(hooks);
    if (watch != null) hooks.visibilityChanges?.removeListener(watch.listener);
    _stack.remove(hooks);
    _syncVisible();
  }

  static DictionaryPopupGamepadHooks? get current {
    for (int i = _stack.length - 1; i >= 0; i--) {
      if (_stack[i].hasVisiblePopup()) return _stack[i];
    }
    return null;
  }

  static void _onVisibilityChanged(DictionaryPopupGamepadHooks hooks) {
    final _HooksWatch? watch = _watches[hooks];
    if (watch == null) return;
    final bool shown = hooks.hasVisiblePopup();
    if (shown && !watch.shown) {
      // 上升沿：这组钩子的弹窗刚弹出，移到栈顶（见类注释）。
      _stack
        ..remove(hooks)
        ..add(hooks);
    }
    watch.shown = shown;
    _syncVisible();
  }

  static void _syncVisible() => _visible.value = current != null;

  @visibleForTesting
  static void debugClear() {
    for (final MapEntry<DictionaryPopupGamepadHooks, _HooksWatch> e
        in _watches.entries) {
      e.key.visibilityChanges?.removeListener(e.value.listener);
    }
    _watches.clear();
    _stack.clear();
    _visible.value = false;
  }

  @visibleForTesting
  static int get debugDepth => _stack.length;
}

class _HooksWatch {
  _HooksWatch({required this.shown, required this.listener});

  bool shown;
  final VoidCallback listener;
}

/// 手柄重设计 P5：游戏内查词卡片的**独占**手柄路由（仅 Windows galgame 链路）。
///
/// 与 [DictionaryPopupGamepadRegistry]（app 内弹窗的兜底路由）语义相反：游戏在
/// 前台、卡片可见时，手柄绝不能驱动后台 app 的页面 Actions / 焦点移动 / 返回
/// ——按到 B 把后台 app 退了一页是灾难。所以 GamepadService 在分发**最前端**
/// 检查本路由：命中弹窗动作（词条导航/制卡/发音）就经钩子转发进卡片 WebView2，
/// 未命中的按钮也一律吞掉（卡片可见期间手柄专属卡片；游戏自己经原生输入照常
/// 收到手柄，本路由只管 app 进程这一份轮询）。
///
/// 由 gal 游戏内查词 controller 在卡片显示时设置、隐藏/会话结束时清除。
class GalIngameLookupGamepadRoute {
  GalIngameLookupGamepadRoute._();

  static DictionaryPopupGamepadHooks? _current;

  /// 当前独占钩子；卡片不可见（或未设置）返回 null，分发照常走 app 路径。
  static DictionaryPopupGamepadHooks? get current {
    final DictionaryPopupGamepadHooks? hooks = _current;
    if (hooks == null || !hooks.hasVisiblePopup()) return null;
    return hooks;
  }

  static void set(DictionaryPopupGamepadHooks? hooks) => _current = hooks;

  @visibleForTesting
  static void debugClear() => _current = null;
}
