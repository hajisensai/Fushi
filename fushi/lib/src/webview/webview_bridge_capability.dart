/// 不可信页面脚本拿不到的 JS handler 能力（BUG-5962）。
///
/// 背景：卡面（导入的 Anki 模板脚本）这类 WebView 里，宿主脚本与不可信脚本同处一个 realm，
/// `window.flutter_inappwebview.callHandler` 对谁都开放。页内脚本先判 `isTrusted` / 用户激活再
/// `callHandler`，不可信脚本却可以跳过判断直接 `callHandler('onSrsCardLink', ...)`——页内门控
/// 形同虚设（BUG-5952 / BUG-5953 的残留）。
///
/// 做法（能力模型）：
/// * 敏感 handler 只以**每个 WebView 各自的秘密名字**注册（[handlerName]：基名 + 128 位随机
///   token）。公开基名不再注册，直接调它什么也不发生。
/// * 秘密只在 [script] 生成的文档起始用户脚本（`UserScriptInjectionTime.AT_DOCUMENT_START`）的
///   strict 闭包里：不在 DOM 里（不是 `<script>` 元素，`document.scripts` / `outerHTML` /
///   `fetch(location.href)` 都读不到），不挂在任何全局上，闭包函数 strict（`.caller` 拿不到）。
///   闭包在任何页面脚本之前抓好 `callHandler`（插件桥已闭包安全，BUG-5959）、事件 getter、
///   `addEventListener` 等原语，之后的页面 hook 影响不到它。
/// * 闭包对外只给两个不可写、不可重配置的入口：
///   - `window.<gate>(基名, 参数)`：按 [WebViewBridgeGate] 判这次调用有没有真实用户输入撑腰
///     （闭包自己在 window 捕获阶段最先听到的 trusted 事件），通过才用秘密名字转发。参数先经
///     `JSON` 往返拷成纯数据，之后不再读页面对象。放行返回 true、不放行返回 false；可选的
///     第三个参数 `receipt(回执)` 在放行时收到 `callHandler` 的回执（Promise），要宿主回包的
///     发送方（如阅读器的鼠标按住连发背压）照常等它。参数是位置参数表（数组）时，
///     [WebViewBridgeGate.activationIfExternal] 看第一项的 `kind`（阅读器经
///     `fushiBridge.emit` 转来的事件就是这个形状）。
///   - `window.<setKeys>(键表, 弹窗键表)`：键盘桥的两张 token 表（宿主热更新用；页面改它只影响
///     「哪些键交给宿主」，宿主按自己的快捷键表解释）。弹窗键表只在文档级开关
///     `window.__fushiDictionaryPopupVisible`（[kWebViewDictionaryPopupVisibleFlag]）为 true 时
///     生效（BUG-5968）；开关由闭包以访问器属性持有，keydown 时读闭包变量、不调页面代码。
///   键盘桥本身在闭包里：只认 trusted `keydown`，键值用抓好的原生 getter 读，页面改
///   `KeyboardEvent.prototype` 也改不了交给宿主的 token。
/// * 只在 [script] 的 `documentUrl`（去掉 fragment 比较）的主框架里装：脚本导航到别的页面时那页
///   拿不到秘密。一个 WebView 依次装载多份宿主文档时（阅读器的各章），另给
///   `documentUrlPrefixes`：href（去掉 fragment）以其中任一前缀开头的主框架文档也装。前缀必须写到
///   路径（`scheme://host/…/`，以 `/` 结尾），不能只写 origin，免得 `https://a.local` 把
///   `https://a.local.evil/` 也算进来。顺带关掉 Service Worker 注册（卡面文档有真实 origin 后，SW
///   能截获之后的请求）。
///
/// 剩余边界（写在这里，不是遗漏）：真实用户输入期间，页面仍可借这次输入调入口、换掉参数（与
/// 浏览器允许点击处理器里 `window.open` 同一语义）；`activation` 门每次激活只放行一次。回包
/// 路径（`window.flutter_inappwebview[id]`）页面可伪造，敏感 handler 不依赖回包。
library;

import 'dart:convert';
import 'dart:math';

import 'package:fushi/src/focus/webview_key_bridge.dart'
    show kWebViewDictionaryPopupVisibleFlag;

/// 网关对一次调用要求的用户输入。
enum WebViewBridgeGate {
  /// 一次用户激活（trusted 点击 / 按键 / 触摸抬起，或 `navigator.userActivation.isActive`），
  /// 且每次激活只放行一次（外部打开链接这类）。
  activation,

  /// 最近 1 秒内有 trusted 指针 / 按键 / 滚轮输入，或指针正按着（手势回报、选区、点图、滚轮翻页）。
  recentInput,

  /// 参数（或位置参数表的第一项）是 `{kind: 'external', ...}` 时按 [activation]，否则按
  /// [recentInput]（卡面链接：外部打开与查词共用一个 handler）。
  activationIfExternal,
}

/// 键盘桥的配置（见 [WebViewBridgeCapability.script]）。
class WebViewBridgeKeys {
  const WebViewBridgeKeys({
    required this.handler,
    this.keys = const <String>[],
    this.popupKeys = const <String>[],
    this.yieldActivationToKeyboardFocus = true,
    this.forwardRepeats = false,
  });

  /// 键盘桥 handler 的基名（按秘密名字注册）。
  final String handler;

  /// 初始 token 表（`[Ctrl+][Shift+][Alt+][Meta+]<key 或 code>`，与 webViewKeyBridgeScript 同格式）。
  final List<String> keys;

  /// 初始的查词弹窗动作 token 表：只在有可见查词弹窗时截获（BUG-5968，与
  /// `webViewKeyBridgeScript` 的 `popupKeys` 同义）。开关是文档级的
  /// [kWebViewDictionaryPopupVisibleFlag]，宿主用 `DictionaryPopupKeyBridgeSync` 推送。
  final List<String> popupKeys;

  /// 焦点在页内按钮 / 链接 / summary 上（`:focus-visible`）时 Enter / 空格归控件自己。
  final bool yieldActivationToKeyboardFocus;

  /// 长按产生的自动重复（`e.repeat`）也交宿主（与 webViewKeyBridgeScript 的同名参数同义）。
  /// 默认 false：只交新的一次按下。
  final bool forwardRepeats;
}

/// 一个 WebView 的秘密 handler 能力：[secret] 每个实例各自随机。
class WebViewBridgeCapability {
  WebViewBridgeCapability({Random? random})
    : secret = _newSecret(random ?? Random.secure());

  /// 128 位随机 token（32 位十六进制）。
  final String secret;

  static String _newSecret(Random random) {
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < 16; i++) {
      out.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

  /// 敏感 handler 在 Dart 侧注册用的名字。
  String handlerName(String base) => '${base}__$secret';

  /// 文档起始用户脚本的源码（只给 `initialUserScripts`，不要写进 HTML：HTML 能被页面读回）。
  ///
  /// [documentUrl]：只在这个文档（主框架、去掉 fragment 后相等）里装。
  /// [documentUrlPrefixes]：另外在 href（去掉 fragment）以其中任一前缀开头的主框架文档里也装；
  /// 每个前缀都要形如 `scheme://host/…/`（以 `/` 结尾、不带 `?` / `#`），否则抛 [ArgumentError]。
  /// 默认空 = 只认 [documentUrl]（与加这个参数之前逐字相同）。
  /// [gates]：经网关可调的基名及其门。[keys]：闭包内键盘桥，null = 不装。
  /// [gateGlobal] / [keysGlobal]：两个入口在 window 上的名字。
  String script({
    required String documentUrl,
    Iterable<String> documentUrlPrefixes = const <String>[],
    required Map<String, WebViewBridgeGate> gates,
    WebViewBridgeKeys? keys,
    String gateGlobal = '__fushiGated',
    String keysGlobal = '__fushiSetBridgeKeys',
    String armedGlobal = '__fushiCapabilityArmed',
    bool blockServiceWorkers = true,
  }) {
    final String gateTable = jsonEncode(<String, int>{
      for (final MapEntry<String, WebViewBridgeGate> e in gates.entries)
        e.key: e.value.index,
    });
    final String keyHandler = keys == null ? 'null' : _js(keys.handler);
    final String initialKeys = keys == null ? '[]' : jsonEncode(keys.keys);
    final String initialPopupKeys = keys == null
        ? '[]'
        : jsonEncode(keys.popupKeys);
    final bool yieldFocus = keys?.yieldActivationToKeyboardFocus ?? false;
    final bool forwardRepeats = keys?.forwardRepeats ?? false;
    final String doc = _js(_stripFragment(documentUrl));
    final List<String> prefixes = <String>[
      for (final String prefix in documentUrlPrefixes) _checkPrefix(prefix),
    ];
    final String armCheck = prefixes.isEmpty
        ? 'if (href !== $doc || W.top !== W) return;'
        : '''var PREFIXES = ${_jsList(prefixes)};
var armed = href === $doc;
for (var pi = 0; !armed && pi < PREFIXES.length; pi++) {
  var pre = PREFIXES[pi];
  armed = href.length >= pre.length && href.substring(0, pre.length) === pre;
}
if (!armed || W.top !== W) return;''';
    return '''
(function(){
'use strict';
var W = window;
var href = String(W.location.href);
var cut = href.indexOf('#');
if (cut >= 0) href = href.substring(0, cut);
$armCheck
var SECRET = ${_js(secret)};
var FP = Function.prototype, call = FP.call, bind = FP.bind;
function uncurry(f){ return bind.call(call, f); }
var gopd = Object.getOwnPropertyDescriptor, defProp = Object.defineProperty;
var create = Object.create;
var hasOwn = uncurry(Object.prototype.hasOwnProperty);
function getter(proto, name){
  var d = proto ? gopd(proto, name) : null;
  return d && typeof d.get === 'function' ? uncurry(d.get) : null;
}
function read(get, obj, fallback){
  if (get === null) return fallback;
  try { return get(obj); } catch (err) { return fallback; }
}
var jsonParse = JSON.parse, jsonStringify = JSON.stringify, isArray = Array.isArray;
var now = bind.call(Date.now, Date);
var later = bind.call(W.setTimeout, W);
var cancel = bind.call(W.clearTimeout, W);
var listen = uncurry(EventTarget.prototype.addEventListener);
var preventDefault = uncurry(Event.prototype.preventDefault);
var stopImmediate = uncurry(Event.prototype.stopImmediatePropagation);
var KP = W.KeyboardEvent ? W.KeyboardEvent.prototype : null;
var evTarget = getter(Event.prototype, 'target');
var kKey = getter(KP, 'key'), kCode = getter(KP, 'code'), kRepeat = getter(KP, 'repeat');
var kComposing = getter(KP, 'isComposing');
var kCtrl = getter(KP, 'ctrlKey'), kShift = getter(KP, 'shiftKey');
var kAlt = getter(KP, 'altKey'), kMeta = getter(KP, 'metaKey');
var EP = W.Element ? W.Element.prototype : null;
var elTag = getter(EP, 'tagName');
var elEditable = getter(W.HTMLElement ? W.HTMLElement.prototype : null, 'isContentEditable');
var elMatches = EP && typeof EP.matches === 'function' ? uncurry(EP.matches) : null;
var toUpper = uncurry(String.prototype.toUpperCase);
var bridge = W.flutter_inappwebview;
var callHandler = bridge && typeof bridge.callHandler === 'function'
  ? bind.call(bridge.callHandler, bridge) : null;
if (callHandler === null) return;
function send(base, data){
  try { return callHandler(base + '__' + SECRET, data); } catch (err) { return null; }
}

var isActive = null;
try {
  var uaGet = getter(W.Navigator ? W.Navigator.prototype : null, 'userActivation');
  var ua = uaGet ? uaGet(W.navigator) : null;
  var activeGet = ua ? getter(Object.getPrototypeOf(ua), 'isActive') : null;
  if (activeGet) isActive = function(){ return activeGet(ua) === true; };
} catch (err) { isActive = null; }
var inGesture = false, gestureTimer = null, seq = 0, consumed = -1;
var lastInput = -1e12, pointerDown = false;
var ACTIVATING = create(null);
ACTIVATING.pointerdown = 1; ACTIVATING.pointerup = 1; ACTIVATING.mousedown = 1;
ACTIVATING.click = 1; ACTIVATING.touchend = 1; ACTIVATING.keydown = 1;
var DOWN = create(null);
DOWN.pointerdown = 1; DOWN.touchstart = 1; DOWN.mousedown = 1;
var UP = create(null);
UP.pointerup = 1; UP.pointercancel = 1; UP.touchend = 1; UP.touchcancel = 1; UP.mouseup = 1;
function onInput(type){
  return function(e){
    if (!e || e.isTrusted !== true) return;
    lastInput = now();
    if (DOWN[type] === 1) pointerDown = true;
    if (UP[type] === 1) pointerDown = false;
    if (ACTIVATING[type] === 1) {
      seq++;
      inGesture = true;
      if (gestureTimer !== null) cancel(gestureTimer);
      gestureTimer = later(function(){ inGesture = false; gestureTimer = null; }, 0);
    }
  };
}
var INPUT_TYPES = ['pointerdown', 'pointerup', 'pointercancel', 'pointermove',
  'mousedown', 'mouseup', 'click', 'dblclick', 'auxclick', 'touchstart', 'touchmove',
  'touchend', 'touchcancel', 'keydown', 'keyup', 'wheel'];
for (var i = 0; i < INPUT_TYPES.length; i++) {
  var opts = create(null);
  opts.capture = true;
  opts.passive = true;
  listen(W, INPUT_TYPES[i], onInput(INPUT_TYPES[i]), opts);
}
function activated(){
  if (consumed === seq) return false;
  if (inGesture) return true;
  if (isActive === null) return false;
  try { return isActive(); } catch (err) { return false; }
}
function recentInput(){
  return pointerDown || now() - lastInput <= 1000;
}

var GATES = create(null);
var table = $gateTable;
for (var name in table) { if (hasOwn(table, name)) GATES[name] = table[name]; }
function gated(base, arg, receipt){
  if (typeof base !== 'string' || !hasOwn(GATES, base)) return false;
  var data = null;
  if (arg !== undefined) {
    try { data = jsonParse(jsonStringify(arg)); } catch (err) { return false; }
  }
  var gate = GATES[base];
  if (gate === 2) {
    var head = isArray(data) ? (data.length > 0 ? data[0] : null) : data;
    gate = head !== null && typeof head === 'object' && hasOwn(head, 'kind') &&
      head.kind === 'external' ? 0 : 1;
  }
  if (gate === 0) {
    if (!activated()) return false;
    consumed = seq;
  } else if (!recentInput()) {
    return false;
  }
  var sent = send(base, data);
  if (typeof receipt === 'function') {
    try { receipt(sent); } catch (err) {}
  }
  return true;
}
defProp(W, ${_js(gateGlobal)}, {value: gated, writable: false, configurable: false, enumerable: false});

var KEY_HANDLER = $keyHandler;
var KEYS = create(null), POPUP_KEYS = create(null);
function tokenSet(list){
  var next = create(null);
  try {
    var n = list ? list.length : 0;
    for (var j = 0; j < n; j++) {
      var k = list[j];
      if (typeof k === 'string') next[k] = true;
    }
  } catch (err) {}
  return next;
}
function setKeys(list, popupList){
  KEYS = tokenSet(list);
  POPUP_KEYS = tokenSet(popupList);
}
setKeys($initialKeys, $initialPopupKeys);
defProp(W, ${_js(keysGlobal)}, {value: setKeys, writable: false, configurable: false, enumerable: false});
if (KEY_HANDLER !== null) {
  // 查词弹窗可见开关（BUG-5968）：宿主照常写 `window.<flag> = true/false`，落进闭包变量；
  // keydown 只读闭包变量，不经页面可替换的 getter。
  var POPUP_VISIBLE = false;
  try {
    defProp(W, ${_js(kWebViewDictionaryPopupVisibleFlag)}, {
      get: function(){ return POPUP_VISIBLE; },
      set: function(v){ POPUP_VISIBLE = v === true; },
      configurable: false, enumerable: false
    });
  } catch (err) {}
  function bound(token){
    return KEYS[token] === true || (POPUP_VISIBLE && POPUP_KEYS[token] === true);
  }
  var YIELD_FOCUS = $yieldFocus;
  var FORWARD_REPEATS = $forwardRepeats;
  function focusedControl(t){
    if (elMatches === null) return false;
    try {
      return elMatches(t, 'button, summary, a[href], [role="button"]') === true &&
        elMatches(t, ':focus-visible') === true;
    } catch (err) { return false; }
  }
  var keyOpts = create(null);
  keyOpts.capture = true;
  listen(W, 'keydown', function(e){
    if (!e || e.isTrusted !== true) return;
    if (read(kComposing, e, false) === true) return;
    if (!FORWARD_REPEATS && read(kRepeat, e, false) === true) return;
    var t = read(evTarget, e, null);
    var code = read(kCode, e, '');
    var key = read(kKey, e, '');
    if (typeof code !== 'string') code = '';
    if (typeof key !== 'string') key = '';
    if (t && typeof t === 'object') {
      var tag = read(elTag, t, '');
      tag = typeof tag === 'string' ? toUpper(tag) : '';
      if (tag === 'INPUT' || tag === 'TEXTAREA' || read(elEditable, t, false) === true) return;
      if (YIELD_FOCUS && (code === 'Enter' || code === 'NumpadEnter' || code === 'Space') &&
          focusedControl(t)) return;
    }
    var mods = '';
    if (read(kCtrl, e, false) === true) mods += 'Ctrl+';
    if (read(kShift, e, false) === true) mods += 'Shift+';
    if (read(kAlt, e, false) === true) mods += 'Alt+';
    if (read(kMeta, e, false) === true) mods += 'Meta+';
    var hit = null;
    if (key !== '' && bound(mods + key)) hit = mods + key;
    else if (code !== '' && code !== key && bound(mods + code)) hit = mods + code;
    if (hit === null) return;
    preventDefault(e);
    stopImmediate(e);
    send(KEY_HANDLER, hit);
  }, keyOpts);
}
${blockServiceWorkers ? _serviceWorkerBlock : ''}
defProp(W, ${_js(armedGlobal)}, {value: true, writable: false, configurable: false, enumerable: false});
})();
''';
  }
}

const String _serviceWorkerBlock = r'''
try {
  var SWC = W.ServiceWorkerContainer;
  if (SWC && SWC.prototype) {
    defProp(SWC.prototype, 'register', {
      value: function(){ return Promise.reject(new TypeError('service workers are disabled here')); },
      writable: false, configurable: false
    });
  }
} catch (err) {}
''';

/// 前缀要写到路径：`scheme://host[:port]/…/`，以 `/` 结尾、不含 `?` / `#`。
final RegExp _prefixShape = RegExp(r'^[a-z][a-z0-9+.-]*://[^/?#]+/[^?#]*$');

String _checkPrefix(String prefix) {
  if (!_prefixShape.hasMatch(prefix) || !prefix.endsWith('/')) {
    throw ArgumentError.value(
      prefix,
      'documentUrlPrefixes',
      'must look like scheme://host/path/ (ending in "/", no query or fragment)',
    );
  }
  return prefix;
}

String _jsList(List<String> items) => '[${items.map(_js).join(', ')}]';

String _stripFragment(String url) {
  final int cut = url.indexOf('#');
  return cut < 0 ? url : url.substring(0, cut);
}

/// Dart 字符串 → JS 字符串字面量（JSON 子集，U+2028 / U+2029 也转义）。
String _js(String s) =>
    jsonEncode(s).replaceAll(' ', r'\u2028').replaceAll(' ', r'\u2029');
