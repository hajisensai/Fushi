/// 在 WebView **内容层**捕获按键并交回 Dart 的 JS 桥。
///
/// 为什么需要它（TODO-1078 / BUG-136 / BUG-402 同源）：桌面 Windows 上 fork 的
/// `flutter_inappwebview_windows` 只把鼠标转给 WebView2、**不转键盘**，且任一指针
/// 手势后 WebView2 就抢走 OS 键盘焦点。此后 Flutter 侧 `Focus.onKeyEvent` 收不到
/// 按键，页面的快捷键整体失效；而浏览器自己还会对这些键跑默认行为（裸 Space =
/// `scrollByPage` 向下翻屏），于是表现为「按了没反应 / 按了乱跳」。
///
/// 焦点侧的修复（把焦点抢回来）由 `PageFocusOwnership` 负责；但焦点归 WebView2
/// 期间按下的键仍然只存在于 DOM 里，只能在内容层截获后 `callHandler` 交回 Dart。
/// 两者互补：OS 焦点归 Flutter 时 DOM 收不到 `keydown`，故本桥与页面的
/// `onKeyEvent` 天然互斥、不会双触发。
library;

import 'dart:async' show unawaited;

import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show kMouseHoldRepeatDelay, kMouseHoldRepeatInterval;
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 一次鼠标按下**先到谁手里**：宿主 Flutter，还是原生 WebView。
///
/// 这不是平台特例分支，而是指针所有权的事实，两侧的输入模型真实不同：
/// * **Windows**：fork 的 `flutter_inappwebview_windows` 用 WebView2 的 composition
///   controller（无窗口 visual hosting），WebView **没有自己的输入窗口**——指针先到
///   Flutter 的 [Listener]，再由 fork 逐个转发给 WebView2。而它的 `PointerButton`
///   枚举只有 `{none, primary, secondary, tertiary}`：鼠标**侧键**（后退/前进）在
///   转发前就被折成 `none` 整条丢弃，页内 JS 永远收不到 `Mouse3`/`Mouse4`。
/// * **Android / iOS / macOS / Linux**：WebView 是真正的原生视图，指针被它直接吃掉，
///   Flutter 的 [Listener] 在那片区域一个事件都收不到——只能靠页内 JS 桥回传。
///
/// 所以谁先拿到事件，谁负责分发；两条路**互斥**，宿主拥有指针时就不该再装 JS 鼠标
/// 监听（否则中键/右键会被两条路各触发一次：关词典幂等看不出来，漫画翻页会翻两页）。
bool get hostOwnsWebViewPointerInput => isWindowsPlatform;

/// 阅读器 Shift-悬停 / 纯悬停查词由**宿主 Flutter** 而非页内 JS `mousemove` 腿驱动
/// （BUG-2508）。
///
/// 只有 **macOS** 为 true。这不是 [hostOwnsWebViewPointerInput] 的反面：那条讲的是
/// 鼠标**按下**先到谁手里，这条讲的是**悬停**——两者机制不同：
/// * macOS：WebKit 的 `WKMouseTrackingObserver.mouseMoved:` 先对窗口 contentView 做
///   AppKit 命中测试，只有命中视图是 WKWebView 后代才把 mouseMoved 交给页面；而
///   Flutter 嵌入层把平台视图之上的任何 Flutter 绘制写进 `_hitTestIgnoreRegion`
///   （BUG-1692 同机制）——页面 DOM 收不到 `mousemove`，JS 腿是死的。宿主的
///   `NSTrackingArea` 不经这道门，[PointerHoverEvent] 照常到达，且嵌入层在每个鼠标
///   事件上同步修饰键，`HardwareKeyboard.isShiftPressed` 在 hover 时可靠。
/// * Windows：WebView2 是 Flutter 纹理，hover 由 fork 逐个转发进文档，JS 腿已验证可用。
/// * Android / iOS / Linux：JS 腿一直在用（外接鼠标 / DeX），宿主腿在 hybrid
///   composition 下能否收到 hover 未验证——**不借 `!hostOwnsWebViewPointerInput`
///   反推**把它们的唯一一条腿关掉。
///
/// 两条腿互斥（BUG-2031 纪律：一平台一条腿）：本 getter 为 true 时 JS 腿由
/// `window.__fushiHostHoverLookup` 关掉。
bool get hostOwnsWebViewHoverLookup => isMacOSPlatform;

/// 生成拦截 [keys] / [mouseButtons] 并回传 Dart 的输入监听脚本。
///
/// - [handlerName]：`callHandler` 的 handler 名，Dart 侧须 `addJavaScriptHandler`
///   注册同名 handler。回调收到的首个参数是命中的 **token** 字符串。
/// - [keys]：要拦截的键盘 token。token 形如 `[Ctrl+][Shift+][Alt+][Meta+]<键名>`，
///   键名可以是 `KeyboardEvent.key`（`' '` / `'ArrowLeft'`）**或** `KeyboardEvent.code`
///   （`'Space'` / `'KeyD'` / `'Escape'`）——后者与 `InputBinding.serialize()` 的键名
///   逐字同名（`_knownKeys` 的标签就是按 DOM `code` 取的），所以注册表里的绑定可以
///   **原样**当 token 用，不需要中间映射表。修饰键前缀顺序固定 Ctrl→Shift→Alt→Meta，
///   与 [ModifierKey] 的 `index` 序、[InputBinding.serialize] 完全一致。
/// - [mouseButtons]：要拦截的 `MouseEvent.button`（1=中键 / 2=右键 / 3=后退 /
///   4=前进）。命中回传 `'Mouse<n>'`，与 `MouseBinding.deserialize` 直接对接。
///
/// 行为（对所有宿主一致，勿在调用侧另写一份）：
/// * 裸键与组合键统一按 token 匹配——表里只有裸 token 时，带修饰键的按下天然算不
///   命中而放行（等价于旧版「带 Ctrl/Shift/Alt/Meta 一律放行」），但表里写了
///   `'Ctrl+KeyD'` 就能真正拦到组合键。旧版把「放行组合键」写成独立分支，于是绑成
///   组合键的动作在 WebView 持焦时永远收不到——这条特殊情况现在消失了。
/// * 只认**可信**事件（`isTrusted`，浏览器自己因真实输入派发的）：页面脚本 `dispatchEvent`
///   合成的按键 / 鼠标事件不回传、不 `preventDefault`，照常交给页面。桥回传的是宿主动作
///   （评分、撤销、翻页、关窗），WebView 里跑的又常是不可信内容（导入牌组的卡片模板、EPUB、
///   网页），不能让它合成一个按键就替用户点了「重来」（BUG-5952）。焦点在 WebView 里时
///   真实按键照样是可信事件，不受影响。
/// * IME 组字中（`isComposing`）放行，否则破坏日文输入。
/// * 焦点在 `<input>` / `<textarea>` / `contenteditable` 里时放行，否则打字打不出
///   空格。
/// * 命中才 `preventDefault()`，掐掉 Chromium 默认滚屏 / 中键自动滚动 / 侧键历史
///   导航 / 右键菜单；未命中不干预页面。
///
/// 生成结果整体裹在 IIFE 里：同一 document 里可能注入**多份**桥（阅读器一份、漫画
/// 页规划中再一份），键表若留在脚本作用域就是全局 `var`，后注入的一份会把先注入的
/// 键表整个覆盖掉，而两个 listener 都还在——表现为「某一页的键突然全不响应了」，
/// 且极难定位。裹进 IIFE 后每份桥各自闭包持有自己的键表，多份共存互不相干。
/// 前导 `;` 是拼接安全惯例：本脚本被插进一大段 setup 脚本中间，前一条语句若少了
/// 分号，裸 `(function…` 会被解析成对它的调用。
/// [forwardRepeats] 为 false 时丢弃长按产生的 `KeyRepeatEvent`（`e.repeat`）：一次性
/// 动作（关词典、书签）按住不该反复触发。
///
/// [reportRepeats] 为 true 时（要求 [forwardRepeats] 也为 true）回传第二个参数
/// `e.repeat`（布尔），让 Dart 侧把长按的自动重复与新的一次按下分开处理——漫画翻页
/// 桥靠它对长按连发做「等上一页动画落定」节流，而新按下照常排队（反馈 uz_2m0E_Eu ②）。
/// 默认 false：生成的 `callHandler` 只带 token，与既有宿主逐字一致。
///
/// [stopPropagation] 为 true 时额外 `stopImmediatePropagation()`，用于宿主文档里
/// 还有别的 keydown 监听、且这些键必须**独占**给 Dart 的场合。
///
/// 生成的脚本自带按 [handlerName] 派生的幂等安装守卫：宿主可能对同一 document
/// 反复注入（漫画每次换加载窗口都重新 evaluate 一次），没有守卫就会叠加多个
/// listener → 一次按键回传多次 → 翻页翻两页。
///
/// **键表可热更新**：token 表存在 `window` 上按 [handlerName] 派生的槽里，每次
/// 注入都覆盖该槽，但 listener 只装一次。查词弹窗这类「热槽 WebView 跨查词长期
/// 存活、用户随时可能在设置里改键」的宿主，必须靠这条才能让改键立即生效——旧版
/// 键表闭包在首次注入时冻结，改键后 WebView 持焦期间仍按老键位响应。
///
/// [listenOnWindow] 为 true 时键盘监听挂在 `window` 捕获阶段（DOM 派发的第一站）而不是
/// `document`：页面里有不受宿主控制的脚本（复习卡面的模板脚本）也挂了 keydown 并
/// stopPropagation 时，挂在 document 上的桥会被它截走。配合「桥在页面脚本之前注册」才
/// 完整（复习卡面把桥写进外壳 `<head>`）。
///
/// [yieldActivationToKeyboardFocus] 为 true 时，Enter / 空格按在**键盘焦点**（`:focus-visible`）
/// 所在的页内控件（`button` / `summary` / `a[href]` / `[role=button]`）上放行，由控件自己
/// 激活：复习卡面里的「展开全文」、词典折叠头等用 Tab / 手柄移过去后要能按 Enter 触发，
/// 不能被翻面 / 评分键截走。只认 `:focus-visible`——鼠标点过控件留下的焦点不算，点过
/// 之后照样按空格 / Enter 翻面、评分。
///
/// [installMouseListeners] 为 true 时额外装 `mousedown`/`auxclick`/`contextmenu`
/// 监听。默认 false：只用键盘的宿主生成的脚本里完全不含鼠标块（零行为变化）。
///
/// [viaEventBridge] 为 true 时命中经 `window.fushiBridge.emit` 发回（阅读器的三种文档：
/// 事件带文档信封，由 `ReaderJsRouter` 丢弃过期文档的按键，见
/// `webViewEventBridgeScript`）；默认 false：直接 `callHandler`，与既有宿主逐字一致。
/// 注意它与 [mouseButtons] 是否为空**无关**——弹窗要在「用户当前没绑鼠标键、之后
/// 才绑上」时也能生效，listener 必须恒装、只让表变。
///
/// [deferToPopupModal] 为 true 时，`window.__fushiPopupModalDepth > 0`（popup.js 里
/// 有模态面板开着，如「已制卡动作」面板）期间整座桥让位。**查词弹窗必须打开它**：
/// 桥是 capture 阶段且在 `onLoadStop` 就注册，比模态自己的 capture 监听早得多，不
/// 让位就会抢走模态的 Escape——用户想关面板，结果整个查词窗被关掉（popup.js 那处
/// 监听的注释正是「面板自己吃掉 Esc，否则会把整个查词窗一起关了」）。与放行输入框 /
/// IME 同一类守卫：弹窗内有更高优先级的消费者时，宿主不抢。
///
/// [popupKeys]：查词弹窗动作（上 / 下一个词条、制卡、发音）的键，**只在有可见查词弹窗
/// 时**截获（BUG-5968）。这些键只对弹窗有意义，平时截走就是从文档手里抢键：第三方网站
/// 收不到 Ctrl+Enter（默认制卡键），漫画 webtoon 绑在弹窗动作上的 ↑ / ↓ 不再原生滚动，
/// 复习卡面模板脚本收不到自己的键。开关是文档级的
/// `window.__fushiDictionaryPopupVisible`（[kWebViewDictionaryPopupVisibleFlag]，同一
/// 文档里的几座桥共用），默认关；宿主用 [DictionaryPopupKeyBridgeSync] 跟随
/// [DictionaryPopupGamepadRegistry.visible] 推送。与 [keys] 一样存在按 [handlerName]
/// 派生的 window 槽里、每次注入覆盖（改键即生效）。
String webViewKeyBridgeScript({
  required String handlerName,
  List<String> keys = const <String>[],
  List<String> popupKeys = const <String>[],
  List<int> mouseButtons = const <int>[],
  bool installMouseListeners = false,
  bool repeatMouseHold = false,
  bool deferToPopupModal = false,
  bool forwardRepeats = true,
  bool reportRepeats = false,
  bool stopPropagation = false,
  bool listenOnWindow = false,
  bool yieldActivationToKeyboardFocus = false,
  bool viaEventBridge = false,
}) {
  // 空键表 + 不装鼠标监听**是合法的**：脚本每次注入都覆盖 window 上的 token 表，
  // 宿主靠「注入空 spec」来清掉热槽 WebView 上残留的旧表（弹窗跨查词长期存活）。
  // 此前这里断言「没键又没鼠标就是死代码」，那在指针归宿主的平台上会直接把清表
  // 注入打成断言失败（BUG-1269 复诉）。真正的死代码是**一次都没装过 listener 又
  // 永远没有表**，那不是本函数能判定的。
  assert(
    keys.isNotEmpty || installMouseListeners || mouseButtons.isEmpty,
    'a bridge with mouse tokens but no mouse listeners can never fire them',
  );
  assert(
    forwardRepeats || !reportRepeats,
    'reportRepeats needs forwardRepeats: dropped repeats can never be reported',
  );
  final String keyList = keys.map(_jsStringLiteral).join(', ');
  final String popupKeyList = popupKeys.map(_jsStringLiteral).join(', ');
  final String buttonList = mouseButtons.join(', ');
  final String installFlag = _jsStringLiteral(
    '__fushiKeyBridgeInstalled_$handlerName',
  );
  final String keysVar = _jsStringLiteral('__fushiKeyBridgeKeys_$handlerName');
  final String popupKeysVar = _jsStringLiteral(
    '__fushiKeyBridgePopupKeys_$handlerName',
  );
  final String buttonsVar = _jsStringLiteral(
    '__fushiKeyBridgeButtons_$handlerName',
  );
  final String repeatArg = reportRepeats ? ', !!e.repeat' : '';
  // 发送：经事件发送口（自带宿主可用性判断、永不同步抛错）或直接 callHandler。
  String send(String args) => viaEventBridge
      ? 'window.fushiBridge.emit($args)'
      : 'window.flutter_inappwebview.callHandler($args)';
  // [tail] 紧跟在发送语句之后、与它同一个可用性分支里（鼠标按住连发的启动）。
  String guardedSend(String args, {String tail = ''}) => viaEventBridge
      ? '    ${send(args)};$tail'
      : '    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {\n'
            '      ${send(args)};$tail\n'
            '    }';
  final String repeatGuard = forwardRepeats
      ? ''
      : '\n    if (e.repeat) return;';
  // 模态让位对键盘与鼠标同时成立：面板开着时点它上面的按钮，侧键也不该把整个查词窗
  // 关掉。故各监听体内统一先判这一条。
  const String modalGuard =
      '\n    if ((window.__fushiPopupModalDepth || 0) > 0) return;';
  final String popupModalGuard = deferToPopupModal ? modalGuard : '';
  // window 捕获阶段是 DOM 派发的第一站：先于文档里任何（含页面自己挂在 window 捕获阶段、
  // 注册得比桥晚的）监听拿到按键，页面脚本的 stopPropagation 拦不住它。
  final String keyTarget = listenOnWindow ? 'window' : 'document';
  final String propagationGuard = stopPropagation
      ? '\n    e.stopImmediatePropagation();'
      : '';
  final String activationGuard = yieldActivationToKeyboardFocus
      ? '''
    if (t && (e.code === 'Enter' || e.code === 'NumpadEnter' || e.code === 'Space') &&
        _fushiKeyboardFocusedControl(t)) return;'''
      : '';
  final String activationHelper = yieldActivationToKeyboardFocus
      ? '''
  function _fushiKeyboardFocusedControl(t) {
    try {
      return !!(t.matches && t.matches('button, summary, a[href], [role="button"]') &&
        t.matches(':focus-visible'));
    } catch (err) { return false; }
  }'''
      : '';
  assert(
    installMouseListeners || !repeatMouseHold,
    'repeatMouseHold needs installMouseListeners',
  );
  // 按住连发：首次按下照常回传，之后按键盘自动重复的节奏带 `true` 再回传同一个
  // token，handler 回 false（这个动作不连发）或松开即停。
  final String mouseHoldStart = repeatMouseHold
      ? '''
      var _b = e.button;
      window.__fushiMouseHold.start(_b, function() {
        return ${send("'$handlerName', 'Mouse' + _b, true")};
      });'''
      : '';
  final String mouseHoldInstall = repeatMouseHold
      ? webViewMouseHoldRepeatScript
      : '';
  final String mouseListeners = installMouseListeners
      ? '''$mouseHoldInstall
  document.addEventListener('mousedown', function(e) {
    if (!e || e.isTrusted !== true || e.button === 0) return;$popupModalGuard
    if ((window[$buttonsVar] || []).indexOf(e.button) === -1) return;
    e.preventDefault();$propagationGuard
${guardedSend("'$handlerName', 'Mouse' + e.button", tail: mouseHoldStart)}
  }, {capture: true});
  document.addEventListener('auxclick', function(e) {
    if (!e) return;$popupModalGuard
    if ((window[$buttonsVar] || []).indexOf(e.button) === -1) return;
    e.preventDefault();$propagationGuard
  }, {capture: true});
  document.addEventListener('contextmenu', function(e) {
    if (!e) return;$popupModalGuard
    if ((window[$buttonsVar] || []).indexOf(2) === -1) return;
    e.preventDefault();$propagationGuard
  }, {capture: true});
'''
      : '';
  return '''
  ;(function () {
  window[$keysVar] = [$keyList];
  window[$popupKeysVar] = [$popupKeyList];
  window[$buttonsVar] = [$buttonList];
  if (window[$installFlag]) return;
  window[$installFlag] = true;
  function _fushiBridgeTokens(e) {
    var mods = '';
    if (e.ctrlKey) mods += 'Ctrl+';
    if (e.shiftKey) mods += 'Shift+';
    if (e.altKey) mods += 'Alt+';
    if (e.metaKey) mods += 'Meta+';
    var out = [];
    if (e.key) out.push(mods + e.key);
    if (e.code && e.code !== e.key) out.push(mods + e.code);
    return out;
  }$activationHelper
  $keyTarget.addEventListener('keydown', function(e) {
    if (!e || e.isTrusted !== true) return;
    if (e.isComposing) return;$repeatGuard$popupModalGuard
    var t = e.target;
    if (t) {
      var tag = t.tagName ? t.tagName.toUpperCase() : '';
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || t.isContentEditable) return;
    }$activationGuard
    var _keys = window[$keysVar] || [];
    var _popupKeys = window.$kWebViewDictionaryPopupVisibleFlag === true
        ? (window[$popupKeysVar] || []) : [];
    var _cand = _fushiBridgeTokens(e);
    var _hit = null;
    for (var i = 0; i < _cand.length; i++) {
      if (_keys.indexOf(_cand[i]) !== -1 ||
          _popupKeys.indexOf(_cand[i]) !== -1) { _hit = _cand[i]; break; }
    }
    if (_hit === null) return;
    e.preventDefault();$propagationGuard
${guardedSend("'$handlerName', _hit$repeatArg")}
  }, {capture: true});
$mouseListeners  })();''';
}

/// 文档级开关：有可见的查词弹窗时为 `true`，键桥才截获 `popupKeys`（见
/// [webViewKeyBridgeScript]）。document-start 注入的脚本随每次导航重置 window，未定义
/// 即关。
const String kWebViewDictionaryPopupVisibleFlag =
    '__fushiDictionaryPopupVisible';

/// 把开关设成 [visible] 的脚本。
String webViewDictionaryPopupVisibleScript(bool visible) =>
    'window.$kWebViewDictionaryPopupVisibleFlag = $visible;';

/// 把「有没有可见的查词弹窗」（[DictionaryPopupGamepadRegistry.visible]）推进一个挂着
/// 键桥的 WebView，让桥里的 `popupKeys` 只在弹窗可见时截获（BUG-5968）。
///
/// 每个挂了带 `popupKeys` 键桥的 WebView 一份：翻转时自动推送（不轮询）；宿主在每个
/// 新文档的键桥装好之后调 [documentReady] 补推当前值（新文档的 window 是空的）；WebView
/// 销毁时 [dispose]。[evaluate] 在当前文档里执行脚本，没有活 WebView 时直接返回。
///
/// 弹窗开 / 关与推送之间隔着一次异步求值：弹窗刚关、开关还没落下时按下的弹窗键仍会被
/// 截获并交回 Dart，Dart 按**当时**的登记处解析——弹窗已不可见，覆盖层不参与，这次按键
/// 要么落到页面动作、要么不执行（文档少收这一次按键）；弹窗刚开、开关还没打开时按下的
/// 键照旧留给文档。两边都只差这一次求值的时间，不会执行到已关的弹窗上。
class DictionaryPopupKeyBridgeSync {
  DictionaryPopupKeyBridgeSync({
    required Future<Object?> Function(String source) evaluate,
  }) : _evaluate = evaluate {
    DictionaryPopupGamepadRegistry.visible.addListener(_push);
  }

  final Future<Object?> Function(String source) _evaluate;
  bool _disposed = false;

  /// 新文档的键桥装好之后调用：补推当前可见性。
  void documentReady() => _push();

  void _push() {
    if (_disposed) return;
    final String source = webViewDictionaryPopupVisibleScript(
      DictionaryPopupGamepadRegistry.visible.value,
    );
    try {
      unawaited(
        _evaluate(source).then<void>(
          (Object? _) {},
          // 同下：失败的文档已经不在了。
          onError: (Object _) {},
        ),
      );
    } on Object catch (_) {
      // WebView 正在销毁 / 进程刚死时求值会失败：开关属于那个文档，文档没了也就无所谓
      // （新文档就绪时宿主会 [documentReady] 补推）。
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    DictionaryPopupGamepadRegistry.visible.removeListener(_push);
  }
}

/// 页内**鼠标按住连发**的公共 JS（装一次，`window.__fushiMouseHold`）。
///
/// 指针归 WebView 的平台（[hostOwnsWebViewPointerInput] 为 false）上，宿主
/// `dispatchClaimedMouseAction` 的按住连发收不到这片区域的指针，只能在页内补同一份
/// 语义：`start(button, send)` 在 [kMouseHoldRepeatDelay] 后按
/// [kMouseHoldRepeatInterval] 反复调 `send()`。每一次都等上一次 `callHandler` 的
/// 回包才排下一次（Dart 慢时自动降速、不积压），回包是 `false`（这个动作不连发 /
/// 页面不再接）就停；这颗键 `mouseup`、窗口失焦、页面隐藏也停。
///
/// 阅读器正文、歌词模式、漫画鼠标桥三处共用：同一时刻文档里只有一颗键在连发。
final String webViewMouseHoldRepeatScript =
    '''
  if (!window.__fushiMouseHold) {
    window.__fushiMouseHold = (function() {
      var timer = null, button = -1, gen = 0;
      function stop() {
        if (timer !== null) clearTimeout(timer);
        timer = null;
        button = -1;
        gen++;
      }
      function start(b, send) {
        stop();
        button = b;
        var my = gen;
        function tick() {
          timer = null;
          Promise.resolve(send()).then(function(ok) {
            if (my !== gen) return;
            if (ok === false) { stop(); return; }
            timer = setTimeout(tick, ${kMouseHoldRepeatInterval.inMilliseconds});
          }, function() { if (my === gen) stop(); });
        }
        timer = setTimeout(tick, ${kMouseHoldRepeatDelay.inMilliseconds});
      }
      document.addEventListener('mouseup', function(e) {
        if (e && e.button === button) stop();
      }, {capture: true});
      window.addEventListener('blur', stop);
      document.addEventListener('visibilitychange', function() {
        if (document.hidden) stop();
      });
      return {start: start, stop: stop};
    })();
  }
''';

/// 把 Dart 字符串转成安全的 JS 单引号字面量（键名可能含引号 / 反斜杠）。
String _jsStringLiteral(String value) {
  final String escaped = value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
  return "'$escaped'";
}
