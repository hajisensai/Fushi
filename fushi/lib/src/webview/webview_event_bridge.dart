import 'dart:convert';

/// 页面 → 宿主事件的**唯一**发送口：`window.fushiBridge.emit(name, ...args)`。
///
/// 阅读器正文 / 双页 spread / 歌词三种文档，以及装了共享选词脚本（`selection.js`）的
/// 其它宿主（漫画、复习卡面、浏览器），页面里的 JS 一律经它把事件交回 Dart，不再直接写
/// `window.flutter_inappwebview.callHandler`（守卫 `reader_js_bridge_guard_test.dart`）。
///
/// 两种安装形态，共用同一个 `emit` 实现：
///
/// * [envelope] 给出（阅读器的三种文档，由 [ReaderJsRouter] 铸 doc id）：每条事件的参数
///   **末尾追加**信封 `{doc, gen}`，前面的位置参数与改动前逐字一致（wire 只增不改）。
///   `doc` 是这份文档装载时铸的 id，router 据此丢弃已被替换的文档晚到的事件；`gen` 是
///   文档当前的导航代次（同一文档内导航会变，见 `bindGeneration`）。无条件安装：覆盖同一
///   文档里先装的不带信封那份。
/// * [envelope] 为 null（没有 router 的宿主）：不加信封，wire 与改动前完全相同；文档里
///   已有**本发送口装的** `fushiBridge`（带 `hostEventBridge` 标记）时不装，绝不覆盖阅读器
///   装的那份。
///
/// 发送口挂在 `window` 上但**不可写**、对象本身冻结：共享选词脚本会注入任意网页（浏览器
/// 标签页），防的是页面**无意**撞名——普通赋值（`window.fushiBridge = …`）、改 `emit`、
/// `var fushiBridge` 声明都换不掉它；已有不带标记的同名全局也挡不住它安装（不看「有没有
/// fushiBridge」，只认自己的 `hostEventBridge` 标记）。**防不住有意篡改**：页面赶在安装前
/// 伪造带标记的对象（无信封形态就不装）、装好后 `delete` 再赋值（为了下一条要可配置）、
/// 或 `Object.defineProperty` 重定义，都能截走事件。这不是信任边界——页面本来就能直接调
/// `flutter_inappwebview.callHandler`，宿主对页面来的事件一律按不可信输入处理。可配置：
/// 同一文档里带信封的那份要能覆盖先装的不带信封那份。
///
/// `emit` 永不同步抛错，总返回 Promise：宿主通道不在（半销毁 / 文档早于通道就绪）时兑现
/// 为 null（要等通道的发送方先看 `available()`）；`callHandler` 同步抛错或宿主回执拒绝时
/// 以该异常拒绝，要知道失败的调用方照常 `.then(null, …)` 拿到（悬停查词背压、鼠标按住
/// 连发、歌词补装请求都靠这个回执）。发出即忘的调用方不挂处理：发送口自己先挂一个只记
/// `console.warn` 的处理，宿主通道的失败不会变成页面里未处理的拒绝，也不被静默吞掉。
///
/// [gatedEvents] / [gateGlobal]（BUG-5635）：这些事件不直调 `callHandler`，而是交文档起始能力
/// 闭包的网关入口 `window.<gateGlobal>(名字, 位置参数表)`（`WebViewBridgeCapability`），由它核
/// 真实用户输入后按秘密名字转发——宿主只以秘密名字注册它们，页面脚本直调公开名什么也不发生。
/// 网关入口不在（闭包没在这份文档里装：书外页面 / 单测夹具）时照旧直调公开名：宿主不注册
/// 公开名，失败即关。网关拒绝时兑现为 null。
String webViewEventBridgeScript({
  ({int doc, int gen})? envelope,
  Iterable<String> gatedEvents = const <String>[],
  String gateGlobal = '',
}) {
  if (gatedEvents.isNotEmpty && gateGlobal.isEmpty) {
    throw ArgumentError.value(
      gateGlobal,
      'gateGlobal',
      'required with gated events',
    );
  }
  final String gatedTable = jsonEncode(<String, bool>{
    for (final String name in gatedEvents) name: true,
  });
  final bool withEnvelope = envelope != null;
  final String doc = withEnvelope ? '${envelope.doc}' : 'null';
  final String gen = withEnvelope ? '${envelope.gen}' : 'null';
  return '''
;(function() {
  var ENVELOPE = $withEnvelope;
  var current = window.fushiBridge;
  if (!ENVELOPE && current && current.hostEventBridge === true) return;
  var doc = $doc, gen = $gen, genSource = null;
  var GATED = $gatedTable, GATE = ${jsonEncode(gateGlobal)};
  function host() {
    var h = window.flutter_inappwebview;
    return h && typeof h.callHandler === 'function' ? h : null;
  }
  function emit(name) {
    var h = host();
    if (!h) return Promise.resolve(null);
    var args = [name];
    for (var i = 1; i < arguments.length; i++) args.push(arguments[i]);
    if (ENVELOPE) args.push({doc: doc, gen: genSource ? genSource() : gen});
    var sent;
    var gate = GATED[name] === true ? window[GATE] : null;
    try {
      if (typeof gate === 'function') {
        var receipt = null;
        var passed = gate(name, args.slice(1), function(r) { receipt = r; });
        sent = Promise.resolve(passed === true ? receipt : null);
      } else {
        sent = Promise.resolve(h.callHandler.apply(h, args));
      }
    } catch (e) {
      sent = Promise.reject(e);
    }
    sent.then(null, function(e) {
      if (window.console) window.console.warn('[fushiBridge] ' + name + ': ' + e);
    });
    return sent;
  }
  var bridge = Object.freeze({
    hostEventBridge: true,
    doc: doc,
    emit: emit,
    // 文档内导航（无缝换章）会换代次：正文引擎把代次的真值（C.navigationGeneration）
    // 绑进来，信封每次现读，不另存一份。
    bindGeneration: function(fn) { genSource = typeof fn === 'function' ? fn : null; },
    available: function() { return host() !== null; },
  });
  try {
    Object.defineProperty(window, 'fushiBridge', {
      value: bridge, writable: false, enumerable: false, configurable: true,
    });
  } catch (e) {
    // 页面先把同名属性定义成不可配置：装不上，选词脚本找不到发送口。照实记下，不静默。
    if (window.console) window.console.warn('[fushiBridge] install failed: ' + e);
  }
})();
''';
}
