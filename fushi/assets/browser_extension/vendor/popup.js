/* BUG-688: Shadow-DOM isolation. content.js renders this popup inside a shadow
   root (window.__fushiRoot) so host-page CSS can't pierce it. Route every DOM
   lookup / overlay append / selection / height read through these helpers so they
   resolve inside the shadow (fall back to document before the shadow exists). */
function __fushiRootNode(){ return window.__fushiRoot || document; }
/* 渲染热路径上的诊断日志门控（默认关）。
   每条 console.log 都是一次跨进程消息：宿主 in-app 表面在 onConsoleMessage 里
   debugPrint 之，并把带调试前缀的那几类**写进 ErrorLogService**（落盘 + 通知监听
   者）。而 [RICHTEXT_HTML] 是**每行释义**打一条、[IMG_CREATE] 是**每张词典图**打
   一条——一次多词条查词就是成百上千条，全部压在 UI isolate 与落盘串行链上，直接
   偷走下一次（含嵌套）查词的时间。
   这里不删日志（排障时它们有价值），改为默认关闭：需要取证时在弹窗 WebView 控制台
   里 `window.__fushiPopupDebug = true` 即可实时打开，无需重新构建。错误路径
   （[IMG_ERROR] 之类）不受门控，照常无条件输出。
   门控一律写成 `if (window.__fushiPopupDebug)` 包住**整条语句**，而不是包一个
   打日志的 helper：参数里的 substring / 字符串拼接 / toFixed 在传给 helper 之前
   就已经求值了，只挡输出等于没挡住热路径上的那部分开销。 */
function __fushiContainer(){ var r = window.__fushiRoot; return r ? r.querySelector('#entries-container') : document.getElementById('entries-container'); }
function __fushiViewportWidth(){ var w = Number(window.__fushiPopupViewportWidth); return (isFinite(w) && w > 0) ? w : (window.innerWidth || document.documentElement.clientWidth || document.body.clientWidth || 0); }
function __fushiOverlayParent(){ return window.__fushiRoot || document.body; }
/* 需要继承弹窗主题变量的模态浮层（「卡片已在 Anki 中」面板）的挂载点。app 内 = body：
   主题变量在 <html> 上，天然继承。浏览器扩展里弹窗活在 shadow root，主题变量（--md-* /
   --background-color / --text-color，content.js setProperty）与 data-theme 都落在
   #entries-container 上（content.css 把 html / body 重根到它）；直接挂在 shadow root 下的
   浮层继承不到任何一个，面板 background 的 var() 全部落空成透明，下面词条的字透上来与
   面板上的字叠在一起（反馈 _3tWQR6J2G）。挂进容器 = app 内挂 body 的同一语义；容器的
   overflow / zoom 已被 content.js 中和，fixed 定位的包含块不变。 */
function __fushiThemedOverlayParent(){
    var root = window.__fushiRoot;
    var themed = root && typeof root.getElementById === 'function'
        ? root.getElementById('entries-container') : null;
    return themed || __fushiOverlayParent();
}
/* BUG-2734：app 内查词框（视频 / 首页 / texthooker）让 WebView 按外壳**最大**高度布局、
   外壳只做裁剪（内容增减不再改原生表面尺寸，免得 Windows 上旧帧被拉伸），于是
   window.innerHeight 大于用户实际看得见的高度。宿主经 __fushiSetVisibleViewportHeight
   注入可见高度（视觉 px，与 innerHeight 同单位）；所有「下方放不放得下」的浮层定位都走
   本函数，否则会落进被裁掉、也滚不到的区域。未注入（浏览器扩展 / 其它宿主）= innerHeight。
   注入值存在 window.__fushiVisibleViewportHeightPx，**绝不能与本函数同名**：顶层函数声明
   本身就是 window 的属性，同名赋值会把函数覆盖成数字 / null，之后按钮提示、灯箱、grammar
   tooltip 一调用就抛 "is not a function"。 */
function __fushiVisibleViewportHeight(){
    var h = window.innerHeight || document.documentElement.clientHeight || 0;
    var v = Number(window.__fushiVisibleViewportHeightPx);
    var visible = (isFinite(v) && v > 0 && (h <= 0 || v < h)) ? v : h;
    // 宿主自己的悬浮控件压住的底部一截（手机查词页的悬浮底栏，__fushiSetBottomCover）也不可见。
    var cover = Number(window.__fushiBottomCoverPx);
    return (isFinite(cover) && cover > 0) ? Math.max(0, visible - cover) : visible;
}
/* 词典改名（v95）：把**真名**翻成用户起的显示名，只用于渲染给人看的文本。
   宿主在 popup_settings_injection 注入 window.dictionaryDisplayNames = {真名: 显示名}，
   只含真正改过名的条目；没改过 / 表不存在 → 原样返回真名。

   ⚠️ 绝不能拿它去替换 dictName 变量本身。同一个真名在本文件里还承担 6 种非显示
   职责：`data-dictionary` CSS 作用域属性、window.dictionaryStyles 查表、隐藏/折叠
   过滤、释义语言查表、词典媒体 URL 的 dictionary= 参数（要对上磁盘目录名）、
   glossaries 分组 key（Anki `{single-glossary-<名>}` token 靠它对齐）。翻译了那些
   就是：用户样式静默失效、词典图/音 404、已配置的制卡字段对不上。
   只在 textContent 处调用本函数。 */
function __fushiDictDisplayName(name){
    var map = window.dictionaryDisplayNames;
    if (!map || typeof name !== 'string') return name;
    var shown = map[name];
    return (typeof shown === 'string' && shown.length > 0) ? shown : name;
}
// 注意：scrollHeight 是**未乘 CSS zoom 的 layout px**。要和宿主几何（host CSS px）同单位，
// 用下面的 __fushiReportedContentHeight()（BUG-1651 ②）。
// 文档自有模式（!window.__fushiRoot，app 内 / app 外独立窗）读 body：#entries-container
// 之前的兄弟条（.fushi-find-bar / #fushi-source-strip）与 body 上下内边距一并算进自适应
// 高度。不读 documentElement.scrollHeight——根元素是视口滚动框，那个值已经乘过 zoom，与
// body 的 layout px 不是一个单位。扩展 shadow root 里 body 是宿主页，仍读容器。
function __fushiScrollHeight(){
    if (!window.__fushiRoot) {
        var body = document.body;
        return body ? Math.max(body.scrollHeight || 0, body.offsetHeight || 0) : 0;
    }
    var c = __fushiContainer();
    return c ? c.scrollHeight : (document.body ? document.body.scrollHeight : 0);
}
function __fushiSel(){ var r = window.__fushiRoot; try { return (r && r.getSelection) ? r.getSelection() : window.getSelection(); } catch(_){ return window.getSelection(); } }
// 拖选松手时浏览器会在按下 / 抬起的共同祖先上补发一次 click。点击即查词的元素（词头、
// 汉字卡大字、结构化链接）若把它当成「点了我」，就会原地重查 → renderPopup 重建 DOM →
// 用户刚拖出的原生选区丢失，Ctrl+C / 右键复制读到空串。真点击在 mousedown 时浏览器已
// 把旧选区收成折叠态，所以「click 时仍有非折叠选区」只可能是拖选的收尾。
// 这次 click 是不是一次拖选的收尾（BUG-3889）：只有指针点击（detail >= 1；键盘 / 焦点导航激活
// 是 detail 0）且非折叠选区碰到被点的元素时才是——别处残留的选区不能吞掉对这个元素的点击。
function __fushiClickEndsTextSelection(e) {
    if (e?.detail === 0) return false;
    const sel = __fushiSel();
    if (!sel || sel.isCollapsed || String(sel).length === 0) return false;
    const target = e?.currentTarget;
    if (target && typeof sel.containsNode === 'function' && !sel.containsNode(target, true)) return false;
    return true;
}
/* BUG-1078: composedPath() allocates a fresh array on every call and the wheel
   handler used to call it at least twice per event (__fushiEventTarget +
   __fushiWheelScroller). Cache the path on the event object for the duration of
   its dispatch so every helper shares ONE composedPath() result. */
function __fushiComposedPath(e){ if (e.__fushiPathCache !== undefined) return e.__fushiPathCache; var p = null; try { p = (e.composedPath && e.composedPath()) || null; } catch(_){ p = null; } try { e.__fushiPathCache = p; } catch(_){} return p; }
function __fushiEventTarget(e){ var p = __fushiComposedPath(e); if (p && p.length) return p[0]; return e.target; }
// 浏览器扩展把 popup.js 与宿主页面/原生 Side Panel 运行在同一 document。共享的
// document 级鼠标监听必须只消费词典 Shadow DOM 内的事件；否则 click 会清掉字幕区的
// 原生双击选区，mousemove 也会在宿主文本上启动词典取词。app 内没有 __fushiRoot，
// 整份 document 就是词典，保持原行为。
function __fushiEventInsidePopup(e){
    var root = window.__fushiRoot;
    if (!root) {
        var extensionPage = typeof chrome !== 'undefined' && !!(chrome.runtime && chrome.runtime.id);
        return !extensionPage;
    }
    var host = root.host;
    if (!host) return false;
    try {
        var path = __fushiComposedPath(e);
        return !!(path && path.indexOf(host) !== -1);
    } catch (_) {
        return false;
    }
}
/* BUG-688: the extension floating popup scrolls on the SHADOW HOST
   (#fushi-popup-host has overflow-y:auto + max-height; #entries-container is
   neutralized to overflow:visible inside the shadow), while the in-app popup
   scrolls the document itself. These two resolve the wheel-scroll surface:
   - __fushiShadowHost(): the shadow host element, or null in-app / pre-shadow.
   - __fushiWheelScroller(e): the host ONLY when the wheel event originated
     inside the popup shadow (composedPath crosses it); null means "scroll the
     window" (in-app popup document, or the host page outside the popup). */
function __fushiShadowHost(){ var r = window.__fushiRoot; return (r && r.host) ? r.host : null; }
function __fushiWheelScroller(e){
    var host = __fushiShadowHost();
    if (!host) return null;
    try { var p = __fushiComposedPath(e); if (p && p.indexOf(host) !== -1) return host; } catch(_){}
    return null;
}

// 宿主按处理器名声明能力。旧宿主完全没有清单，保留原调用路径；有清单时只认
// 显式的 true。复用同一 WebView 时回调可能变化，建按钮和真正派发时都读当前清单。
// 不改写平台桥本身（原生桥锁、扩展的来源校验都挂在平台桥上），而是让弹窗 realm 里的
// 每个业务调用都走 window.__fushiPopupBridge：本文件、dict-media.js、selection.js 与
// 桌面浮窗宿主 global_lookup_host.js（代 iframe 发 textSelected）都只经它发起，
// 唯一例外是 _fushiLockBridge 握手。tools/browser-extension/scripts/popup-bridge.mjs
// 的 verifyBridges 拒绝其它写法，宿主声明 false 的方法就不会再从旁路被调用。
function fushiHasBridge(name) {
    const caps = window.__fushiBridgeCaps;
    return caps === undefined || (caps !== null &&
        Object.prototype.hasOwnProperty.call(caps, name) && caps[name] === true);
}

const __fushiPopupBridge = Object.freeze({
    callHandler(name, ...args) {
        if (!fushiHasBridge(name)) return Promise.resolve(null);
        return window.flutter_inappwebview.callHandler(name, ...args);
    },
});
window.__fushiPopupBridge = __fushiPopupBridge;

/* TODO-1392 观测性根治：查词弹窗 JS 渲染路径（renderPopup / __fushiContainer 等）抛异常，
   此前 caught 的只 console.error → onConsoleMessage → debugPrint（不进错误日志），uncaught
   更彻底静默（本文件此前无 window.onerror）。BUG-706 那类 __fushiRoot 命名冲突致 renderPopup
   TypeError 中止时，用户看到「弹窗空白 + 错误日志为空」无从排查。这里在最顶层装全局错误上报：
   uncaught error / 未处理 Promise rejection 经已有 flutter_inappwebview 桥把 {source,message,
   stack} 回传到 Dart 的 reportJsError handler，落 ErrorLogService（错误日志页可见）。
   window.__fushiReportJsError 也暴露给渲染路径的 deliberate catch 显式上报（见 renderPopup）。
   浏览器扩展镜像里 window.flutter_inappwebview 不存在，callHandler 缺失时静默 no-op（三镜像
   逐字节一致，扩展侧安全）；上报本身失败绝不再抛，杜绝二次错误递归。 */
window.__fushiReportJsError = function(source, message, stack) {
    try {
        var bridge = window.flutter_inappwebview;
        if (bridge && typeof bridge.callHandler === 'function') {
            __fushiPopupBridge.callHandler('reportJsError', {
                source: String(source == null ? 'unknown' : source),
                message: String(message == null ? '' : message),
                stack: String(stack == null ? '' : stack)
            });
        }
    } catch (_) { /* 上报失败静默，避免二次错误 */ }
};
// catch 到的错误值（Error、被 reject 的任意值，含 null / undefined）一律经这里拆出
// message + stack 再上报：取值规则只写这一处，各 catch 与 unhandledrejection 不各拼一份。
window.__fushiReportCaughtError = function(source, error) {
    window.__fushiReportJsError(source, error?.message || String(error), error?.stack || '');
};
// 只在真浏览器 / WebView（window.addEventListener 存在）注册全局监听。Node 行为测试
// harness（vm.runInContext + stub window，无 addEventListener）与任何非浏览器宿主下跳过——
// __fushiReportJsError 仍已定义（渲染 catch 直接调），只是这里不挂 window 事件，故 popup.js
// 在 node 单测里照常加载执行，不因顶层 addEventListener 抛错而整体加载失败。
(function installPopupGlobalErrorListeners() {
    if (typeof window === 'undefined'
        || typeof window.addEventListener !== 'function') {
        return;
    }
    window.addEventListener('error', function(e) {
        /* 只报脚本运行时错误：资源加载错误（img/script 404）的 error 事件不冒泡到 window，
           故 bubbling 阶段这里收到的都是 uncaught 脚本异常。有 error.stack 用它，否则退到
           file:line:col。 */
        var err = e && e.error;
        var message = (e && e.message) ? e.message : (err ? String(err) : 'unknown error');
        var stack = (err && err.stack) ? err.stack
            : ((e && e.filename ? e.filename : '') + ':' + ((e && e.lineno) || 0) + ':' + ((e && e.colno) || 0));
        window.__fushiReportJsError('window.onerror', message, stack);
    });
    window.addEventListener('unhandledrejection', function(e) {
        window.__fushiReportCaughtError('unhandledrejection', e?.reason);
    });
})();

//
//  popup.js
//  Fushi (adapted from Hoshi Reader for Android InAppWebView)
//
//  Copyright © 2026 Manhhao.
//  Copyright © 2023-2025 Yomitan Authors.
//  Copyright © 2021-2022 Yomichan Authors.
//  SPDX-License-Identifier: GPL-3.0-or-later
//

const KANJI_RANGE = '\u4E00-\u9FFF\u3400-\u4DBF\uF900-\uFAFF\u3005';
const KANJI_PATTERN = new RegExp(`[${KANJI_RANGE}]`);
const KANJI_SEGMENT_PATTERN = new RegExp(`[${KANJI_RANGE}]+|[^${KANJI_RANGE}]+`, 'g');
const KANA_PATTERN = /[\u3040-\u30FF\uFF66-\uFF9F]/;
const CJK_PATTERN = new RegExp(`[${KANJI_RANGE}]`);
const DEFAULT_HARMONIC_RANK = '9999999';
const SMALL_KANA_SET = new Set('ぁぃぅぇぉゃゅょゎァィゥェォャュョヮ');
const NUMERIC_TAG = /^\d+$/;
// this might not cover every tag
const POS_TAGS = new Set(['n', 'adj-i', 'adj-na', 'adj-no', 'v1', 'vk', 'vs', 'vs-i', 'vs-s', 'vz', 'vi', 'vt']);
const audioUrls = {};

// 单词音频请求（BUG-5946）：「这段音频是给哪个词条的」。每一个单词音频桥调用
// （resolveWordAudio / listWordAudioSources / openAdvancedMining，以及浏览器扩展
// auto-read.js 的自动朗读）的 payload 都只由这里从词条构造，宿主一律由 Dart 的
// WordAudioRequest.fromJson 一处解析——以前 expression / reading / matched 在各个调用点
// 手拼，漏一个字段就静默退化（词典名就是全漏了：系统语音只能按文字猜语言）。
//   expression：词头；reading：读音，缺省回落词头（♪ 一直如此）；
//   matched：查词命中的原文，词头带替换写法时 TTS 兜底念它（反馈 WJFhjUGaTn）；
//   dictionary：词条第一条释义所属的词典，系统语音兜底按它声明的词头语言念。关掉的词典的
//   释义在宿主组弹窗 JSON 时已经摘掉（LookupDocument.withoutDictionaries，词典可见性的唯一
//   实现），这里不再按隐藏名单过滤。
// 音频源只按 expression / reading 查；不认新键的旧宿主原样忽略。
function wordAudioRequestOf(entry) {
    const source = entry || {};
    const expression = String(source.expression || '');
    let dictionary = '';
    for (const g of (Array.isArray(source.glossaries) ? source.glossaries : [])) {
        const name = g?.dictionary;
        if (typeof name === 'string' && name) {
            dictionary = name;
            break;
        }
    }
    return {
        expression,
        reading: String(source.reading || '') || expression,
        matched: String(source.matched || ''),
        dictionary,
    };
}
// 扩展的 auto-read.js（与本文件同 realm、在其后加载）经它构造自动朗读的请求。
window.fushiWordAudioRequestOf = wordAudioRequestOf;

// 播放缓存键覆盖请求的全部字段：任何一个变了解析结果都可能不同（matched 决定 TTS 念
// 什么，dictionary 决定用什么语言念），同一下标换了词条上下文不能复用上一条。
function audioCacheKey(request) {
    return [request.expression, request.reading, request.matched, request.dictionary]
        .map((part) => part || '').join('\u0000');
}

// 播放缓存只属于**当前这一轮**查词结果（下标 = 本轮词条下标）。热槽 WebView 跨查词
// 不重载，不清的话同一个词再查仍按旧下标、旧键命中上一轮解析出的 URL：用户在
// 「管理音频来源」/ 本地库「来源顺序」里改了顺序或开关，同一个词永远播改之前的
// 那条（BUG-6162）。每轮 renderPopup 换代时清空，本轮内的重播与制卡回落照旧复用。
function resetAudioUrlCache() {
    for (const key of Object.keys(audioUrls)) delete audioUrls[key];
}

async function resolveCachedAudioUrl(request, entryIndex) {
    const key = audioCacheKey(request);
    const cached = audioUrls[entryIndex];
    if (cached?.key === key) {
        return cached.url;
    }
    const url = await fetchAudioUrl(request);
    if (url) {
        audioUrls[entryIndex] = { key, url };
    } else {
        delete audioUrls[entryIndex];
    }
    return url;
}

// 本轮查词里用户在「选择音频源」菜单明确点过的发音（反馈 JIzK04ifXB）：制卡优先用它。
// 键 = audioCacheKey(请求)（与下标无关，别的词条取不到），值 = 列表里的那一项。换词时
// 整个 Map 换新（resetSelectedWordAudio）：菜单闭包持有的是它打开那一轮的 Map，旧菜单
// 迟到的点击只写进已作废的那个，进不了新词。
let selectedWordAudio = new Map();

function resetSelectedWordAudio() {
    selectedWordAudio = new Map();
}

// 带上选过的那条发音的身份，宿主据此只重新解析那一个源。没选过 / 这一条不对应已配置源
// （TTS 兜底、别的设备给的默认一条，下标 -1）时就是原请求。
function wordAudioRequestWithChoice(request, choice) {
    if (!choice || !(Number.parseInt(choice.sourceIndex, 10) >= 0)) return request;
    return {
        ...request,
        audioChoice: {
            sourceIndex: String(choice.sourceIndex),
            variant: String(choice.variant || ''),
            variantIndex: String(choice.variantIndex || '0'),
        },
    };
}

// 制卡用的选中发音：data: 自带字节，直接用；其余按身份现解析（令牌会过期，TODO-766），
// 解析不出退回点选时的那条 URL，不悄悄换成别的源。旧宿主的列表不带身份，也用原 URL。
async function resolveSelectedAudioUrl(request, choice) {
    if (/^data:/i.test(choice.url) ||
        !Number.isInteger(Number.parseInt(choice.sourceIndex, 10))) return choice.url;
    const audioRequest = wordAudioRequestWithChoice(request, choice);
    return await fetchAudioUrl(audioRequest) || choice.url;
}

let currentAudio = null;
let lastSelection = '';
let currentDictionaryMedia = null;
// 制卡导出用的图片真实像素尺寸（key 见 exportImageSizeKey）。与 currentDictionaryMedia
// 同款：由 buildMinePayload 开启和关闭，不跨制卡存活。
let currentExportImageSizes = null;
const selectedDictionaries = {};

// TODO-270 D: tri-state mine button — "overwrite the latest mined card".
//
// After a successful mine that returned a backend note id (AnkiConnect only),
// remember WHICH word was the latest card so its ✓ becomes a green
// "editable" ✓⤺: clicking it again UPDATES that same note (repo.updateMinedNote)
// instead of deleting+re-creating. Mining a different word, or re-querying,
// supersedes the previous latest — only the single most-recently-mined word in
// this popup session stays editable; older ones fall back to an ordinary ✓.
//
// `lastMinedNote` is the note HANDLE to overwrite — `{noteId, noteCollection}`
// (decision pr5240a: a note id only means something inside the collection that
// issued it; after the user switches Anki app / profile the same id names a
// different card, so the host checks the collection and refuses a stale handle).
// The handle is kept and sent back whole, never as a bare id. `lastMinedEntryKey`
// identifies which expression / reading owns it. No handle → the latest state is
// never entered → graceful degrade to the existing two-state behaviour.
let lastMinedNote = null;
let lastMinedEntryKey = null;

// A host-issued note handle `{noteId, noteCollection}` read from any reply / row;
// null when there is no usable id. A missing collection stays missing (the host
// treats such a handle as "collection unknown" and refuses id operations).
function noteHandleOf(raw) {
    if (!raw || typeof raw !== 'object') return null;
    const id = raw.noteId;
    if (typeof id !== 'number' || !Number.isFinite(id) || id <= 0) return null;
    const collection = raw.noteCollection;
    return {
        noteId: id,
        noteCollection: (typeof collection === 'string' && collection) ? collection : null,
    };
}

// Stable identity for a popup entry (expression + reading): the same key the
// Dart side and the lookup-time duplicateCheck use.
// [slot]（可选）：词条头的制卡按钮槽位（拍板台 b1JDe8McbS）。一键「+」（省略 / 'mine'）与
// 以前同一个键；制卡方案按钮各自一个键——「最新可改」、查重探测去重都按「哪颗按钮的卡」分。
function mineEntryKey(expression, reading, slot) {
    const key = `${expression || ''}\u0000${reading || ''}`;
    return slot && slot !== 'mine' ? `${key}\u0000${slot}` : key;
}

// 宿主回头刷新**已经画好**的「已制卡 ✓ / 可制卡 +」。
//
// 为什么非得由宿主来推：lookup-time 探测（createEntryHeader 末尾那条
// scheduleEntryStateCheck）问的是「此刻 Anki 里有没有这张卡」，画完就不再动，除非
// 用户点按钮或重新查一次这个词。AnkiMobile 后端上「卡真的进库了」比 mineEntry 返回
// 晚好几秒——它只能确认「AnkiMobile 被拉起来了」，落账要等 x-callback 的 x-success
// 回跳（Dart: AnkiMobileMinedLedger），那时用户才刚从 AnkiMobile 切回来。所以制卡
// 成功后紧跟着那次 refreshFromAnki **必然**问在落账之前、拿到 false，✓ 不亮（用户报
// 「iOS 添加完卡片并没有出现打勾，要重新点一次词才出现」）。这是时序错配，不能靠
// 延迟重试蒙对；由落账那一侧（Dart: MinedStateSignal）拿到真值后调本函数。
//
// target = {expression, reading?}：只刷这个词（省略 reading 就只比 expression——
// x-success 只带回 expression）。target 省略/null = 「范围未知」（例如从后台切回
// 前台，期间用户可能在 Anki 里删了卡）：此时**只刷已经探测过的按钮**，否则一次刷新
// 会把 BUG-1833 好不容易改成懒探测的整屏词条重新变成几十次桥调用。
//
// 返回真的重问了几个按钮（诊断与测试用）。
// 词条头上全部制卡按钮：一键「+」与制卡方案按钮（拍板台 b1JDe8McbS）。宿主推来的刷新 /
// 后台写卡结局要发给每一颗（各按自己的方案重问）；只认一键「+」的入口（快捷键、高级制卡
// 回点、payload 预填）仍用 '.mine-button'。
const FUSHI_MINE_CONTROL_SELECTOR = '.mine-button, .mine-scheme-button';

async function refreshRenderedMineStates(target) {
    const wantedExpression = target && typeof target.expression === 'string'
        ? target.expression.trim()
        : '';
    const wantedReading = target && typeof target.reading === 'string'
        ? target.reading.trim()
        : '';
    const pending = [];
    // 走 __fushiRootNode()（BUG-688）：扩展车道里弹窗活在 shadow root 里，裸 document
    // 一个按钮都找不到。与同族的 fushiPopupMineFirstEntry / 上下文选择器刷新同一口径。
    for (const button of __fushiRootNode().querySelectorAll(FUSHI_MINE_CONTROL_SELECTOR)) {
        const refresh = button.__fushiRefreshMineState;
        if (typeof refresh !== 'function') continue;
        if (wantedExpression) {
            if ((button.__fushiMineExpression || '').trim() !== wantedExpression) {
                continue;
            }
            if (wantedReading &&
                (button.__fushiMineReading || '').trim() !== wantedReading) {
                continue;
            }
        } else if (button.__fushiMineStateKnown !== true) {
            continue;
        }
        pending.push(refresh());
    }
    if (pending.length === 0) return 0;
    await Promise.all(pending);
    return pending.length;
}
window.fushiRefreshMineStates = refreshRenderedMineStates;

// review-gal-overlay-mine-fail —— 宿主推来的「后台写卡结局」。
//
// gal 查词制卡（反馈 y90oiVojic / BUG-5386）采样完就回 queued，按钮画成「已加入」的
// ✓ 并解锁，写卡在宿主后台完成。以前结局只走主窗 toast：游戏全屏时主窗在后台，写卡
// 失败（Anki 没开等）用户一个字也看不到，等于回退了 BUG-1908「失败要在弹窗就地说」；
// 「已加入」也永远撤不掉——再点 ✓ 只会一直说「还在写入」。现在宿主在落地时推来
// settlement = {expression, reading, outcome: 'landed'|'failed'|'duplicate',
// noteId?, message?}，交给每颗同词按钮挂着的 __fushiSettleQueuedMine 闭包：只有本弹窗
// 排过队的那颗才撤「已加入」、才就地说原因（同词的别的按钮只在落地时跟着重问一次）。
//
// 认领凭 settlement.token（宿主随 queued 回包发的 queuedToken，一次后台写卡一个）对号，
// 不凭「同词 + 本按钮排过队」猜：同一个词先后排了两次队，旧那次的结局不能撤掉新那次的
// 「已加入」。结局与 queued 回包走的是两条各自异步的宿主出口，写卡失败得够快时结局可能
// **先于** queued 回包到达——那一刻还没有按钮认领它，先按 token 暂存进
// __fushiEarlyQueuedSettlements，queued 回包一到就由排队的那颗按钮当场取走兑现
// （takeEarlyQueuedSettlement），否则这颗按钮会永远挂着「已加入」。
//
// 返回认领了这次结局的按钮数（诊断与测试用；暂存不算认领）。
const __fushiEarlyQueuedSettlements = new Map();
const FUSHI_EARLY_QUEUED_SETTLEMENT_CAP = 32;

function takeEarlyQueuedSettlement(token) {
    if (typeof token !== 'number') return null;
    const early = __fushiEarlyQueuedSettlements.get(token);
    if (early === undefined) return null;
    __fushiEarlyQueuedSettlements.delete(token);
    return early;
}

async function settleQueuedMine(settlement) {
    if (!settlement || typeof settlement.expression !== 'string') return 0;
    const wantedExpression = settlement.expression.trim();
    if (!wantedExpression) return 0;
    const wantedReading = typeof settlement.reading === 'string'
        ? settlement.reading.trim()
        : '';
    const pending = [];
    for (const button of __fushiRootNode().querySelectorAll(FUSHI_MINE_CONTROL_SELECTOR)) {
        const settle = button.__fushiSettleQueuedMine;
        if (typeof settle !== 'function') continue;
        if ((button.__fushiMineExpression || '').trim() !== wantedExpression) continue;
        if (wantedReading &&
            (button.__fushiMineReading || '').trim() !== wantedReading) {
            continue;
        }
        pending.push(settle(settlement));
    }
    const claimed = (await Promise.all(pending))
        .filter((value) => value === true).length;
    if (claimed === 0 && typeof settlement.token === 'number') {
        // 没有按钮认领：要么排队的那颗还没收到 queued 回包（见上），要么它已经不在了
        // （换词 / 关卡，主窗 toast 已说过）。前者等回包来取；后者留着也只占一格，满了丢最早的。
        __fushiEarlyQueuedSettlements.set(settlement.token, settlement);
        while (__fushiEarlyQueuedSettlements.size > FUSHI_EARLY_QUEUED_SETTLEMENT_CAP) {
            __fushiEarlyQueuedSettlements.delete(
                __fushiEarlyQueuedSettlements.keys().next().value);
        }
    }
    return claimed;
}
window.fushiSettleQueuedMine = settleQueuedMine;

// Fushi 复习（SRS）词状态小标记（「复习中 · 3天后」/「新卡」/「已暂停」）。
//
// 与「已制卡 ✓ / 可制卡 +」是两件独立的事：✓ 问的是 Anki（duplicateCheck，bool
// 契约不变），这里问的是 Fushi 自己的复习库（srsTermStatus，回 null 或
// {queue, dueLabel, suspended, cardId, noteId, cardCount, tooltip}）。两边都有这个
// 词时两个标记同时出现。
//
// 开关：app 内宿主注入 window.__fushiSrsEnabled（复习模块开 = true / 关 = false）。
// **false 时既不渲染也不发任何桥调用**（模块关着 = 零开销）。浏览器扩展没有注入
// 通道 → undefined → 照常问桥；扩展 shim 在服务端回 404（模块关）后会记住一段时间
// 不再转发。文案（dueLabel / tooltip）由宿主本地化好再下发，本文件不带任何语言串。
function applySrsStatusBadge(badge, status) {
    const ok = status && typeof status === 'object' &&
        typeof status.cardId === 'string' && status.cardId !== '';
    badge.__fushiSrsStatus = ok ? status : null;
    badge.classList.toggle('srs-status-hidden', !ok);
    __fushiScheduleHeadLayout(badge);
    for (const kind of ['new', 'learning', 'review', 'suspended']) {
        badge.classList.remove(`srs-status-${kind}`);
    }
    if (!ok) {
        delete badge.dataset.srsLabel;
        setInlineButtonTip(badge, '');
        return;
    }
    const kind = status.suspended === true
        ? 'suspended'
        : status.queue === 'new'
            ? 'new'
            : status.queue === 'review' ? 'review' : 'learning';
    badge.classList.add(`srs-status-${kind}`);
    // 用户 10-28：按钮上只画 ↗ 图标（与制卡目标 = Anki 时的「在 Anki 中打开」同一颗
    // 图标），不写「新卡」之类的文字；状态只靠队列配色 + 提示 / 无障碍标签表达。
    // data-srs-label 是当前状态文案的可观测标记（测试断言用）。
    const label = String(status.dueLabel || '');
    badge.dataset.srsLabel = label;
    const tooltip = String(status.tooltip || '');
    // 不用原生 title（离屏 WebView2 上会飞，BUG-842），走 DOM 自绘提示。
    setInlineButtonTip(badge, label && tooltip ? `${label} · ${tooltip}` : (label || tooltip));
}

// 复习词状态的小批合并（srs_followup K）：一轮 IntersectionObserver 回调里进入可见 /
// 预取范围的词条是同步逐个 start 的，它们的 fetchState 在同一个微任务前排进队列，
// 微任务里合成一次 `srsTermStatusBatch`（{terms:[{expression,reading}]} →
// {statuses:[null|{...}]}，等长同序）。只合并「已经被调度起跑」的词条：没进可见范围
// 的隐藏词条根本没有 fetchState 调用，延迟加载不变；去重 / epoch / 元素版本检查仍由
// scheduleEntryStateCheck 负责（同 key 在途请求共用一个 promise，不会重复入队）。
// 只有一个词时直接走单条 `srsTermStatus`（同样一次往返）。批量回包不是等长数组
// （老宿主没有这根桥 / 宿主出错）→ 本批退回逐条，本次渲染内不再试批量。
const SRS_STATUS_BATCH_MAX = 32;
let srsStatusBatchQueue = [];
let srsStatusBatchScheduled = false;
let srsStatusBatchUnsupported = false;

function fetchSrsTermStatusSingle(term) {
    return __fushiPopupBridge.callHandler('srsTermStatus', term);
}

function fetchSrsTermStatusBatched(expression, reading) {
    const term = { expression: expression || '', reading: reading || '' };
    if (srsStatusBatchUnsupported || !fushiHasBridge('srsTermStatusBatch')) {
        return fetchSrsTermStatusSingle(term);
    }
    return new Promise((resolve, reject) => {
        srsStatusBatchQueue.push({ term, resolve, reject });
        if (srsStatusBatchScheduled) return;
        srsStatusBatchScheduled = true;
        Promise.resolve().then(flushSrsStatusBatchQueue);
    });
}

function flushSrsStatusBatchQueue() {
    srsStatusBatchScheduled = false;
    const queue = srsStatusBatchQueue;
    srsStatusBatchQueue = [];
    for (let i = 0; i < queue.length; i += SRS_STATUS_BATCH_MAX) {
        runSrsStatusBatch(queue.slice(i, i + SRS_STATUS_BATCH_MAX));
    }
}

function settleSrsStatusSingles(items) {
    for (const item of items) {
        let pending;
        try {
            pending = Promise.resolve(fetchSrsTermStatusSingle(item.term));
        } catch (error) {
            pending = Promise.reject(error);
        }
        pending.then(item.resolve, item.reject);
    }
}

async function runSrsStatusBatch(items) {
    if ((items.length === 1 && fushiHasBridge('srsTermStatus')) || srsStatusBatchUnsupported) {
        settleSrsStatusSingles(items);
        return;
    }
    let reply = null;
    try {
        reply = await __fushiPopupBridge.callHandler('srsTermStatusBatch', {
            terms: items.map((item) => item.term),
        });
    } catch (_) {
        reply = null;
    }
    const statuses = reply && typeof reply === 'object' && Array.isArray(reply.statuses) &&
        reply.statuses.length === items.length ? reply.statuses : null;
    if (!statuses) {
        srsStatusBatchUnsupported = fushiHasBridge('srsTermStatus');
        settleSrsStatusSingles(items);
        return;
    }
    items.forEach((item, index) => item.resolve(statuses[index] ?? null));
}

// 制卡目标 = Fushi 复习（宿主注入 __fushiSrsMiningTarget）时，「在 Anki 中打开」↗ 经
// SrsMiningAnkiRepository.openWordInAnki 打开的就是这个词的复习笔记——徽标与 ↗ 是同一个
// 入口（徽标可见时 CSS 藏掉 ↗，见 popup.css `.open-anki-srs-owned`）。
function srsBadgeOwnsOpenWord() {
    return window.__fushiSrsMiningTarget === true && fushiHasBridge('openInAnki');
}

function createSrsStatusBadge(expression, reading) {
    if (window.__fushiSrsEnabled === false) return null;
    if (!fushiHasBridge('srsTermStatus') && !fushiHasBridge('srsTermStatusBatch')) return null;
    if (!srsBadgeOwnsOpenWord() && !fushiHasBridge('srsOpenCard')) return null;
    if (typeof window.flutter_inappwebview?.callHandler !== 'function') return null;
    const badge = el('button', {
        className: 'inline-action-button srs-status-badge srs-status-hidden',
        type: 'button',
        onclick: async (event) => {
            event.stopPropagation();
            const status = badge.__fushiSrsStatus;
            if (!status || !status.cardId) return;
            if (badge.dataset.busy === '1') return;
            badge.dataset.busy = '1';
            try {
                // BUG-4720：徽标接管 ↗ 时必须与 ↗ 走同一根桥、同一条判据（按词在点击那一刻
                // 反查这个词最新的笔记）。状态回包里的 noteId 是「最需要复习那张卡」的笔记、
                // 而且是取状态那一刻的快照，拿它打开会和 ↗ 跳到不同的笔记；哪颗可见又取决于
                // 状态取回没有，于是制完卡当下与重开弹窗跳到不同地方。
                if (srsBadgeOwnsOpenWord()) {
                    await openWordInAnki(badge, expression || '', reading || '');
                    return;
                }
                // 制卡目标 = Anki：↗ 去 Anki，徽标是唯一去复习的入口，按状态那张卡打开。
                await __fushiPopupBridge.callHandler('srsOpenCard', {
                    cardId: status.cardId,
                    noteId: typeof status.noteId === 'string' ? status.noteId : '',
                });
            } catch (e) {
                console.error('srsOpenCard failed', e);
            } finally {
                badge.dataset.busy = '';
            }
        },
    });
    setButtonIcon(badge, 'openInAnki');
    // 单条刷新（制卡 / 改卡后）优先走单条桥；只实现批量桥的宿主仍能刷新。
    const fetchStatus = () => fushiHasBridge('srsTermStatus')
        ? fetchSrsTermStatusSingle({ expression: expression || '', reading: reading || '' })
        : fetchSrsTermStatusBatched(expression, reading);
    badge.__fushiRefreshSrsStatus = async () => {
        try {
            invalidateEntryStateCheck(badge);
            applySrsStatusBadge(badge, await fetchStatus());
        } catch (e) {
            // 纯装饰：失败保持现状。
            console.error('refreshSrsStatus failed', e);
        }
    };
    scheduleEntryStateCheck(
        badge,
        `srs\u0000${mineEntryKey(expression, reading)}`,
        () => fetchSrsTermStatusBatched(expression, reading),
        (status) => applySrsStatusBadge(badge, status),
    );
    return badge;
}

// BUG-1833 follow-up: favorite/Anki state is decoration for each result header,
// not a prerequisite for revealing the dictionary card. A large lookup can
// contain dozens of entry headers; firing both bridges while synchronously
// building every header floods Dart/Anki for seconds after the popup is gone and
// steals time from the next (including nested) lookup. Observe each button and
// start its checks only when it reaches the viewport prefetch margin. Repeated
// expression/reading pairs entering together share the same in-flight promise;
// settled answers are not cached because Anki/favorite state can change live.
//
// A full render resets the epoch, disconnecting work which never became visible
// and preventing already-started checks from painting a newer DOM. Environments
// without IntersectionObserver keep the old eager, fail-soft behaviour.
let entryStateCheckEpoch = 0;
let entryStateCheckObserver = null;
let entryStateCheckJobs = new WeakMap();
let entryStateCheckRuns = new WeakMap();
const entryStateCheckPromises = new Map();

function resetEntryStateChecks() {
    entryStateCheckEpoch += 1;
    entryStateCheckObserver?.disconnect();
    entryStateCheckObserver = null;
    entryStateCheckJobs = new WeakMap();
    entryStateCheckRuns = new WeakMap();
    entryStateCheckPromises.clear();
    // 新一轮渲染重新试批量（上一轮宿主出错不该让整个 WebView 生命期都退回逐条）。
    srsStatusBatchUnsupported = false;
}

function invalidateEntryStateCheck(anchor) {
    entryStateCheckObserver?.unobserve(anchor);
    entryStateCheckJobs.delete(anchor);
    entryStateCheckRuns.delete(anchor);
    anchor.__fushiEntryStateVersion =
        (anchor.__fushiEntryStateVersion || 0) + 1;
}

// A user can click a just-rendered header before IntersectionObserver delivers
// its first callback. Let correctness-sensitive actions (the mine button reads
// data-mined to choose create vs. existing-card handling) join or start that
// same lazy probe instead of treating the temporary "+" placeholder as truth.
async function runEntryStateCheckNow(anchor) {
    const job = entryStateCheckJobs.get(anchor);
    if (job) {
        entryStateCheckObserver?.unobserve(anchor);
        entryStateCheckJobs.delete(anchor);
        await job();
        return;
    }
    const run = entryStateCheckRuns.get(anchor);
    if (run) await run;
}

function scheduleEntryStateCheck(anchor, key, fetchState, applyState) {
    const epoch = entryStateCheckEpoch;
    anchor.__fushiEntryStateVersion = anchor.__fushiEntryStateVersion || 0;
    const version = anchor.__fushiEntryStateVersion;
    const applyIfCurrent = (value) => {
        if (epoch !== entryStateCheckEpoch) return;
        if (anchor.__fushiEntryStateVersion !== version) return;
        if (anchor.isConnected === false) return;
        return applyState(value);
    };

    const start = () => {
        if (epoch !== entryStateCheckEpoch) return;
        const existingRun = entryStateCheckRuns.get(anchor);
        if (existingRun) return existingRun;
        let pending = entryStateCheckPromises.get(key);
        if (!pending) {
            try {
                pending = Promise.resolve(fetchState());
            } catch (error) {
                pending = Promise.reject(error);
            }
            entryStateCheckPromises.set(key, pending);
            pending.then(
                () => {
                    if (entryStateCheckPromises.get(key) === pending) {
                        entryStateCheckPromises.delete(key);
                    }
                },
                () => {
                    if (entryStateCheckPromises.get(key) === pending) {
                        entryStateCheckPromises.delete(key);
                    }
                },
            );
        }
        // Resolve the joinable run after the backend answer and synchronous
        // state paint. An optional secondary probe (for example overwrite note
        // id) may continue without delaying a click that only needs ✓/+ truth.
        const run = pending.then((value) => {
            const applied = applyIfCurrent(value);
            Promise.resolve(applied).catch(() => {});
        }).catch(() => {});
        entryStateCheckRuns.set(anchor, run);
        return run;
    };

    entryStateCheckJobs.set(anchor, start);

    // Old WebViews and the lightweight JS behaviour harness do not expose an
    // observer. Preserve their eager semantics rather than dropping status.
    if (typeof IntersectionObserver !== 'function') {
        start();
        return;
    }

    if (!entryStateCheckObserver) {
        entryStateCheckObserver = new IntersectionObserver((entries) => {
            for (const entry of entries) {
                if (!entry.isIntersecting) continue;
                const job = entryStateCheckJobs.get(entry.target);
                entryStateCheckObserver?.unobserve(entry.target);
                entryStateCheckJobs.delete(entry.target);
                job?.();
            }
        }, { root: null, rootMargin: '240px 0px', threshold: 0 });
    }
    entryStateCheckObserver.observe(anchor);
}

// Normalize the mineEntry/updateEntry handler reply into {ankiConnect, note}.
// The Dart handler now returns the structured MinePopupResult JSON; older/edge
// returns (a bare boolean, or null) are tolerated so a handler that has not been
// wired for updates still drives the ✓ refresh exactly as before.
function parseMineResult(reply) {
    if (reply && typeof reply === 'object') {
        const note = noteHandleOf(reply);
        // BUG-1908：把失败原因一起带出来。此前这里只取两个字段，宿主即便算出了
        // 「没选卡组 / 字段映射对不上 / Anki 没开」也没地方放，浮窗里就成了静默失败。
        const message = typeof reply.message === 'string' ? reply.message : '';
        // BUG-1908：`duplicate` = 「这次失败是因为 Anki 里已经有这张卡」。它不是
        // 「宿主猜的按钮态」，是宿主手里 MineResult.duplicate 这个**确定**结果——
        // 唯一能让浮窗在不回查 Anki（TODO-448）的前提下知道卡确实存在的通道。
        return {
            ankiConnect: reply.ankiConnect === true,
            note,
            message,
            duplicate: reply.duplicate === true,
            queued: reply.queued === true,
            // review-gal-overlay-mine-fail：这次后台写卡的凭据，宿主落地推结局时带同一个
            // token（fushiSettleQueuedMine 凭它对号认领）。不是后台写卡的 queued 没有。
            queuedToken: typeof reply.queuedToken === 'number' ? reply.queuedToken : null,
            // 拍板 EuOLprw_dV：用户在截屏识字的框选页点了「×」，自己放弃了这张卡。
            cancelled: reply.cancelled === true,
            // BUG-3652 续：宿主发现发起制卡的弹窗已不在屏上，已自己 toast 过这次失败
            // （MineFailureNotice.settle）。这里就不能再说第二遍。
            hostReported: reply.hostReported === true,
            staleConfirmation: reply.staleConfirmation === true,
        };
    }
    return { ankiConnect: reply === true, note: null, message: '', duplicate: false };
}

// BUG-3652 续：制卡失败的原因**恰好说一次**。
//
// 宿主把原因随回包带来（MinePopupResult.message），失败时不另弹 toast——否则同一次失败
// 报两遍。但回包到达时，发起制卡的那颗按钮可能已经不在页面上了：同一个弹窗里换了词、
// 原地跳转、热槽复用重渲染（renderPopup 清空 #entries-container）。这时把提示锚到一颗
// 脱离文档的按钮上，要么画在错的地方、要么根本看不见，用户就什么都没收到。
//
//   * hostReported —— 宿主已经判定弹窗不在并 toast 过了，什么都不做；
//   * 按钮还在页面上 —— 就地说（showInlineHint）；
//   * 按钮已被摘掉 —— 不画，交回宿主（mineFailureUnseen）由它 toast 一次。
function reportMineFailure(button, result) {
    if (result && result.hostReported) return;
    const message = (result && result.message) || window.i18nMineFailed || '制卡失败';
    // 没有 isConnected 的老引擎按「还在页面上」处理（与改动前同样就地说）。
    if (button.isConnected !== false) {
        showInlineHint(button, message);
        return;
    }
    try {
        const pending = __fushiPopupBridge.callHandler('mineFailureUnseen', {
            message,
            duplicate: !!(result && result.duplicate === true),
        });
        if (pending && typeof pending.catch === 'function') pending.catch(() => {});
    } catch (e) {
        console.error('mine failure: mineFailureUnseen failed', e);
    }
}

// Records the just-mined word as the editable "latest" card when the backend
// returned a note handle; clears it otherwise (failure / no handle) so the button
// never shows a green ✓⤺ it cannot honour.
function rememberLatestMined(expression, reading, note, slot) {
    const handle = noteHandleOf(note);
    if (handle) {
        lastMinedNote = handle;
        lastMinedEntryKey = mineEntryKey(expression, reading, slot);
    } else {
        lastMinedNote = null;
        lastMinedEntryKey = null;
    }
}

// True when [expression]/[reading] is the single most-recently-mined word whose
// card can still be overwritten in place (a real note id is held for it).
function isLatestEditable(expression, reading, slot) {
    return fushiHasBridge('updateEntry') && lastMinedNote !== null &&
        lastMinedEntryKey === mineEntryKey(expression, reading, slot);
}

// TODO-393/405「查词窗口句子上下文制卡」(取代 TODO-382 单按钮逐句追加)：弹窗里用「➕➖
// 递增递减步进器」把当前正查句之前/之后的 N 句作上下文纳入这张制卡的 sentence 字段。
//
// 数据流：草稿（句子文本、音频区间、上 / 下各几句）只在宿主 Dart 的 MiningSentenceDraft 里，
// 同一次查词的各层弹窗、「高级制卡」对话框和制卡读写的都是它。这里的两个标量只是它的显示值：
//   - 只由 window.setSentenceContextMirror 写：宿主在草稿变化时、以及每次全量重推时把
//     实际句数推过来（制卡成功、换词、清空、别的弹窗层改了草稿都走这一条）；
//   - 点➕ / 点➖ 只向宿主**请求**该方向 ±1 句（callHandler('setSentenceContext', {prev, next})，
//     整体替换草稿），自己不改显示值；到了段落 / 字幕边界宿主加不上，数字就不动。
// 页面自己把它归零或加减，都会让显示与真正写进卡片的句子对不上。
let sentenceCtxPrev = 0;
let sentenceCtxNext = 0;

// 刷新「⋯」菜单里句子上下文选择器的视觉态（菜单没开就没有选择器）。
function refreshAllSentenceContextPickers() {
    // 步进器只画在「⋯」菜单里；扩展的菜单挂在弹窗之外的 shadow 宿主，按菜单节点找。
    const menu = __fushiMoreMenu && __fushiMoreMenu.menu;
    if (!menu) return;
    menu.querySelectorAll('.sentence-context-picker').forEach(refreshSentenceContextPicker);
    menu.querySelectorAll('.clear-draft-button').forEach(refreshClearDraftButton);
}

// 把一个上下文步进器里两个方向的计数显示同步到镜像标量：更新计数文本、n>0 时给计数加
// .selected（绿色高亮），并在 n<=0 时禁用对应方向的➖（不能再减到负）。
function refreshSentenceContextPicker(picker) {
    if (!picker || typeof picker.querySelectorAll !== 'function') return;
    picker.querySelectorAll('.context-count').forEach(function(count) {
        const dir = count.dataset.dir;
        const n = dir === 'prev' ? sentenceCtxPrev : sentenceCtxNext;
        count.textContent = String(n);
        count.classList.toggle('selected', n > 0);
    });
    picker.querySelectorAll('.context-stepper-btn.minus').forEach(function(btn) {
        const dir = btn.dataset.dir;
        const n = dir === 'prev' ? sentenceCtxPrev : sentenceCtxNext;
        btn.disabled = n <= 0;
    });
}

// TODO-382/393 可撤销：刷新「清空已加句子」按钮可见性。仅在已选上下文（总数>0）时显示，
// 给用户一个明确、可见的「回到只制当前句」入口。
function refreshClearDraftButton(button) {
    if (!button) return;
    // BUG-842：改用 DOM 提示，去掉会在离屏 WebView2 飞走的原生 title（幂等，只挂一次监听）。
    setInlineButtonTip(button, window.i18nClearSentenceDraftTooltip || '清空已加句子');
    button.hidden = (sentenceCtxPrev + sentenceCtxNext) <= 0;
}

// 请求宿主把上下文整体换成「上 prev 句 / 下 next 句」。结果由宿主经
// setSentenceContextMirror 推回来；出错时草稿没变，显示也就不变。
async function setSentenceContextOnHost(prev, next) {
    try {
        await __fushiPopupBridge.callHandler(
            'setSentenceContext', { prev: prev, next: next });
    } catch (e) {
        console.error('setSentenceContext failed', e);
    }
}

// 请求宿主清空草稿（回到只制当前句）。
async function clearSentenceDraftOnHost() {
    try {
        await __fushiPopupBridge.callHandler('clearSentenceDraft');
    } catch (e) {
        console.error('clearSentenceDraft failed', e);
    }
}

// 宿主把草稿此刻的「上 prev 句 / 下 next 句」推过来，两个标量的唯一写入口。草稿一变就推，
// 每次全量重推也带上：WebView 是常驻复用的（BUG-297），而重推未必是换词——原地跳转、能力
// 变化、同一次查词的嵌套层都会重画，那时草稿还在，归零会让卡片静默带上看不见的句子。
window.setSentenceContextMirror = function(prev, next) {
    const count = (n) => Math.max(0, Math.floor(Number(n)) || 0);
    sentenceCtxPrev = count(prev);
    sentenceCtxNext = count(next);
    refreshAllSentenceContextPickers();
};

// 上下文锁（宿主 MiningSentenceDraft.lock）：锁着时后面查的词都用锁住的那一段制卡。锁在「高级
// 制卡」对话框里开关，这里只负责让人看得见：那颗按钮换成锁形并高亮。唯一写入口是宿主的推送。
let sentenceContextLocked = false;
const advancedMiningAvailable = () =>
    window.advancedMiningEnabled === true && fushiHasBridge('openAdvancedMining');
function paintAdvancedMiningButton(button) {
    setButtonIcon(button, sentenceContextLocked ? 'lock' : 'tune');
    button.classList.toggle('is-on', sentenceContextLocked);
    const labels = window.i18nCtx || {};
    setInlineButtonTip(button, (advancedMiningAvailable()
        ? (sentenceContextLocked && labels.advancedMiningLocked) || labels.advancedMining
        : labels.adjust) || '');
}
window.setSentenceContextLocked = function(locked) {
    if (sentenceContextLocked === !!locked) return;
    sentenceContextLocked = !!locked;
    const root = window.__fushiRoot || document;
    root.querySelectorAll('.ctx-adjust-button[data-advanced-mining]').forEach(paintAdvancedMiningButton);
};

// TODO-645 / BUG-358: the popup mining dictionary selection (selectedDictionaries[idx],
// which fills the Anki {selected-glossary} field recording which dictionary an entry chose
// as its preferred gloss) must be one-shot: cleared for THIS entry after a successful mine, and cleared for ALL entries on a
// word change / re-render. Otherwise, reusing the warm-slot WebView for the next lookup at
// the same entryIdx leaves the stale pick in place and the next mined card silently carries
// the previously selected dictionary.
//
// Two entry points: the mine-success branch calls resetSelectedDictionariesForEntry(idx) to
// clear only the mined entry (per-entry selections are independent — mining one card must not
// wipe a sibling card pick); the host word-change inject calls resetSelectedDictionaries() to
// zero everything (renderPopup rebuilds the DOM, so the stored summary label refs go stale —
// the whole map must reset back to the no-selection state). Clearing also strips the stored
// summary .selected class so state and UI stay consistent while the DOM still exists.
function clearSelectedDictionaryEntry(idx) {
    const selected = selectedDictionaries[idx];
    if (!selected) return;
    selected.label?.classList?.remove('selected');
    delete selectedDictionaries[idx];
}

window.resetSelectedDictionariesForEntry = function(idx) {
    clearSelectedDictionaryEntry(idx || 0);
};

window.resetSelectedDictionaries = function() {
    for (const idx of Object.keys(selectedDictionaries)) {
        clearSelectedDictionaryEntry(idx);
    }
};

// 这张卡用哪本词典作主释义（payload.selectedDictionary → Dart 渲染器的
// {glossary-first} 选中优先 / {selected-glossary}，BUG-1035）。
//   1. 长按词典标题的显式选择优先；
//   2. 没长按时，用户在某本词典的释义里选中了文本（制卡前的选区快照
//      lastSelectionSpans，义项下标 → entry.glossaries[gloss].dictionary）→ 选区所在
//      的那本当主词典。否则选中段只在 {glossary} 里有 <mark>，主释义却仍是第一本，
//      卡片上看不到用户选的那段。跨多本拖选取文档序第一段所在词典。
// 只作用于本次制卡：选区快照随换词渲染清掉、每次制卡前重新快照，不改全局词典顺序。
function miningSourceLanguage(selected, glossaries) {
    const declared = window.__fushiSourceLanguages;
    if (!declared) return '';
    const languages = new Set();
    for (const name of selected ? [selected] : Object.keys(glossaries)) {
        const value = declared[name];
        if (typeof value !== 'string') continue;
        const code = value.trim().toLowerCase().split(/[-_]/)[0];
        if (/^[a-z]{2,3}$/.test(code) && code !== 'und') languages.add(code);
    }
    return languages.size === 1 ? [...languages][0] : '';
}

function miningDictionaryFor(idx) {
    const explicit = selectedDictionaries[idx]?.name;
    if (explicit) return explicit;
    const entry = window.lookupEntries?.[idx];
    const glossaries = entry && Array.isArray(entry.glossaries) ? entry.glossaries : null;
    if (!glossaries) return '';
    for (const span of lastSelectionSpans) {
        if (span.entry !== idx) continue;
        const dictName = glossaries[span.gloss]?.dictionary;
        if (typeof dictName === 'string' && dictName) {
            return dictName;
        }
    }
    return '';
}

// 构造一个句子上下文步进器：两行「上 [➖][N][➕]」+「下 [➖][N][➕]」。点➕该方向 n+=1、点
// ➖该方向 max(0, n-1)，把该方向的上下文句数整组重发宿主。无 JS 硬上限——由宿主的段落/
// cue 边界封顶，显示的始终是宿主推回来的实际句数。
function buildSentenceContextPicker() {
    const picker = el('div', { className: 'sentence-context-picker' });
    const setDirCount = async function(dir, n) {
        if (picker.dataset.busy === '1') return;
        picker.dataset.busy = '1';
        try {
            await setSentenceContextOnHost(
                dir === 'prev' ? n : sentenceCtxPrev, dir === 'next' ? n : sentenceCtxNext);
        } finally {
            picker.dataset.busy = '';
        }
    };
    const makeStepperBtn = function(dir, sign) {
        const btn = el('button', {
            className: 'inline-action-button context-stepper-btn ' + sign,
        });
        setButtonIcon(btn, sign === 'plus' ? 'add' : 'remove');
        btn.dataset.dir = dir;
        btn.onclick = function() {
            const cur = dir === 'prev' ? sentenceCtxPrev : sentenceCtxNext;
            const next = sign === 'plus' ? cur + 1 : Math.max(0, cur - 1);
            // 已到 0 再点➖是空操作（避免无谓重发宿主）。
            if (next === cur) return;
            setDirCount(dir, next);
        };
        return btn;
    };
    const makeRow = function(dir, label) {
        const row = el('div', { className: 'context-row' });
        row.appendChild(el('span', { className: 'context-label', textContent: label }));
        row.appendChild(makeStepperBtn(dir, 'minus'));
        const count = el('span', { className: 'context-count', textContent: '0' });
        count.dataset.dir = dir;
        row.appendChild(count);
        row.appendChild(makeStepperBtn(dir, 'plus'));
        return row;
    };
    picker.appendChild(makeRow('prev', window.i18nContextPrevLabel || '上'));
    picker.appendChild(makeRow('next', window.i18nContextNextLabel || '下'));
    return picker;
}

// BUG-763/766：「制卡前调整」对话框是 app 原生顶层 Flutter 对话框（现为「高级制卡」，
// 宿主经 openAdvancedMining 桥接弹出），不画在查词弹窗 WebView 内（那受弹窗表面
// 尺寸/半透明限制，句子框重叠、显示不全）。这里只保留词条上的入口按钮 →
// callHandler('openAdvancedMining', {entryIndex, matched, expression, reading})，与确认制卡回点用的
// fushiPopupMineEntryByIndex（见文件末尾）。


// 界面文案（app 的 i18n 串，不是词典内容）挂**界面语言**的 lang。弹窗根节点不设 lang
// （见 dictionary_language_css.dart），兜底字体链按「默认内容语言」建，学日语的用户就是
// 日文链：中文界面串里日文字体没有的简体字（「音调」的「调」）掉到别的字体，同一枚药丸
// 里两种字形（反馈 9GSrEkVLai）。标上界面语言后由 :lang(zh) / :lang(ja) 规则接管。
// 浏览器扩展没有注入 __fushiUiLanguage → 不标，维持原样。
//
// 同时打 data-fushi-ui：Dart 侧（dictionaryUiFontCss）按它把「软件界面字体」链接到这些
// 节点——界面串走 UI 字体，不吃词典字体（反馈 0UA6WZpiYn：「未找到搜索结果」用了词典
// 字体）。凡是弹窗里渲染 app i18n 串的节点（空态、提示条、菜单、面板）都必须经此函数
// （innerHTML 拼串的走 uiTextAttrs）；全树守卫 tools/browser-extension/popup-ui-text-lang.test.js。
function uiText(element) {
    element.setAttribute('data-fushi-ui', '');
    const lang = window.__fushiUiLanguage;
    if (typeof lang === 'string' && lang) element.setAttribute('lang', lang);
    return element;
}

// uiText 的 innerHTML 版：返回可直接拼进开标签的属性串。lang 只放行 BCP-47 字符。
function uiTextAttrs() {
    const lang = window.__fushiUiLanguage;
    const safe = (typeof lang === 'string' && /^[A-Za-z0-9-]+$/.test(lang)) ? lang : '';
    return ' data-fushi-ui' + (safe ? ' lang="' + safe + '"' : '');
}

function el(tag, props = {}, children = []) {
    const element = document.createElement(tag);
    for (const [key, value] of Object.entries(props)) {
        if (key in element) {
            element[key] = value;
        } else {
            element.setAttribute(key, value);
        }
    }
    
    if (children.length) {
        element.append(...children);
    }
    
    return element;
}

// TODO-1325 #4: 顶部动作按钮从纯文字字形（♪ ☆ ★ ✓ ✓↩ + × ➖ ➕）升级为内联
// Material Symbols SVG 矢量图标（Niratan 同款观感，但走 fill:currentColor 而非
// macOS-only 的 -webkit-mask 分支，Android WebView / Windows WebView2 一致渲染）。
// 图标随按钮 color / opacity / 主题走；尺寸由 .inline-action-button > svg 的 CSS
// （width/height:1em）跟随各按钮 font-size 自适应。每个按钮额外记 data-icon 作为
// 当前图标名的可观测状态标记——弹窗跑在 WebView 里没有 headless，测试用 data-icon
// 断言图标切换，不再依赖字形 textContent。
const ICON_PATHS = {
    // volume_up
    audio: 'M3 9v6h4l5 5V4L7 9H3zm13.5 3c0-1.77-1.02-3.29-2.5-4.03v8.05c1.48-.73 2.5-2.25 2.5-4.02zM14 3.23v2.06c2.89.86 5 3.54 5 6.71s-2.11 5.85-5 6.71v2.06c4.01-.91 7-4.49 7-8.77s-2.99-7.86-7-8.77z',
    // volume_off（无音频 / 播放失败）
    audioOff: 'M16.5 12c0-1.77-1.02-3.29-2.5-4.03v2.21l2.45 2.45c.03-.2.05-.41.05-.63zm2.5 0c0 .94-.2 1.82-.54 2.64l1.51 1.51C20.63 14.91 21 13.5 21 12c0-4.28-2.99-7.86-7-8.77v2.06c2.89.86 5 3.54 5 6.71zM4.27 3L3 4.27 7.73 9H3v6h4l5 5v-6.73l4.25 4.25c-.67.52-1.42.93-2.25 1.18v2.06c1.38-.31 2.63-.95 3.69-1.81L19.73 21 21 19.73l-9-9L4.27 3zM12 4L9.91 6.09 12 8.18V4z',
    // star_border（未收藏）
    favorite: 'M22 9.24l-7.19-.62L12 2 9.19 8.63 2 9.24l5.46 4.73L5.82 21 12 17.27 18.18 21l-1.63-7.03L22 9.24zM12 15.4l-3.76 2.27 1-4.28-3.32-2.88 4.38-.38L12 6.1l1.71 4.04 4.38.38-3.32 2.88 1 4.28L12 15.4z',
    // star（已收藏）
    favorited: 'M12 17.27L18.18 21l-1.64-7.03L22 9.24l-7.19-.61L12 2 9.19 8.63 2 9.24l5.46 4.73L5.82 21z',
    // graphic_eq（跨应用语音缓存「调整句子音频」：试听 + 调起止面板入口）
    graphicEq: 'M7 18h2V6H7v12zm4 4h2V2h-2v20zm-8-8h2v-4H3v4zm12 4h2V6h-2v12zm4-8v4h2v-4h-2z',
    // add（制卡按钮已回到 ✓✓↩ 文本标记；add 仅供句子上下文步进器的 + 按钮）
    add: 'M19 13h-6v6h-2v-6H5v-2h6V5h2v6h6v2z',
    // remove（步进器 ➖）
    remove: 'M19 13H5v-2h14v2z',
    // close（清空草稿 / 标签说明遮罩关闭 ×）
    close: 'M19 6.41L17.59 5 12 10.59 6.41 5 5 6.41 10.59 12 5 17.59 6.41 19 12 13.41 17.59 19 19 17.59 13.41 12z',
    // tune（Niratan「调整上下文」按钮：打开制卡前句子上下文调整模态）
    tune: 'M3 17v2h6v-2H3zM3 5v2h10V5H3zm10 16v-2h8v-2h-8v-2h-2v6h2zM7 9v2H3v2h4v2h2V9H7zm14 4v-2H11v2h10zm-6-4h2V7h4V5h-4V3h-2v6z',
    // lock（上下文已锁定：「高级制卡」按钮换成它）
    lock: 'M18 8h-1V6c0-2.76-2.24-5-5-5S7 3.24 7 6v2H6c-1.1 0-2 .9-2 2v10c0 1.1.9 2 2 2h12c1.1 0 2-.9 2-2V10c0-1.1-.9-2-2-2zm-6 9c-1.1 0-2-.9-2-2s.9-2 2-2 2 .9 2 2-.9 2-2 2zm3.1-9H8.9V6c0-1.71 1.39-3.1 3.1-3.1 1.71 0 3.1 1.39 3.1 3.1v2z',
    // Material Symbols「edit_note」：制卡前编辑例句（反馈 uEnwXmBIR0）。
    editNote: 'M3 10h11v2H3v-2zm0-2h11V6H3v2zm0 8h7v-2H3v2zm15.01-3.13.71-.71c.39-.39 1.02-.39 1.41 0l.71.71c.39.39.39 1.02 0 1.41l-.71.71-2.12-2.12zm-.71.71-5.3 5.3V21h2.12l5.3-5.3-2.12-2.12z',
    // content_copy（「复制当前句」词条头按钮，默认不显示，设置 → 制卡 → 查词弹窗按钮里打开）
    copy: 'M16 1H4c-1.1 0-2 .9-2 2v14h2V3h12V1zm3 4H8c-1.1 0-2 .9-2 2v14c0 1.1.9 2 2 2h11c1.1 0 2-.9 2-2V7c0-1.1-.9-2-2-2zm0 16H8V7h11v14z',
    // open_in_new（TODO-1360：已制卡的词旁「在 Anki 中打开卡片」按钮，直接跳去
    // Anki 定位该词的已存在卡；仅 data-mined 时显示）
    openInAnki: 'M19 19H5V5h7V3H5c-1.11 0-2 .9-2 2v14c0 1.1.89 2 2 2h14c1.1 0 2-.9 2-2v-7h-2v7zM14 3v2h3.59l-9.83 9.83 1.41 1.41L19 6.41V10h2V3h-7z',
    // toc（词条头「目录」：打开总目录，见文件末「查词弹窗目录 + 内容内搜索」）
    toc: 'M3 9h14V7H3v2zm0 4h14v-2H3v2zm0 4h14v-2H3v2zm16 0h2v-2h-2v2zm0-10v2h2V7h-2zm0 6h2v-2h-2v2z',
    // search（目录菜单「在内容中搜索」、搜索条输入框前的放大镜）
    search: 'M15.5 14h-.79l-.28-.27C15.41 12.59 16 11.11 16 9.5 16 5.91 13.09 3 9.5 3S3 5.91 3 9.5 5.91 16 9.5 16c1.61 0 3.09-.59 4.23-1.57l.27.28v.79l5 4.99L20.49 19l-4.99-5zm-6 0C7.01 14 5 11.99 5 9.5S7.01 5 9.5 5 14 7.01 14 9.5 11.99 14 9.5 14z',
    // expand_less / expand_more（搜索条的上一处 / 下一处）
    chevronUp: 'M12 8l-6 6 1.41 1.41L12 10.83l4.59 4.58L18 14z',
    chevronDown: 'M16.59 8.59L12 13.17 7.41 8.59 6 10l6 6 6-6z',
    // keyboard_double_arrow_up / keyboard_double_arrow_down（上 / 下一个词条）
    navEntryPrev: 'M6 17.59L7.41 19 12 14.42 16.59 19 18 17.59l-6-6zM6 11l1.41 1.41L12 7.83l4.59 4.58L18 11l-6-6z',
    navEntryNext: 'M18 6.41L16.59 5 12 9.58 7.41 5 6 6.41l6 6zM18 13l-1.41-1.41L12 16.17l-4.59-4.58L6 13l6 6z',
    // vertical_align_top / vertical_align_bottom（到顶 / 到底）
    navTop: 'M8 11h3v10h2V11h3l-4-4-4 4zM4 3v2h16V3H4z',
    navBottom: 'M16 13h-3V3h-2v10H8l4 4 4-4zM4 19v2h16v-2H4z',
    // more_horiz（放不下时收进菜单）
    navMore: 'M6 10c-1.1 0-2 .9-2 2s.9 2 2 2 2-.9 2-2-.9-2-2-2zm12 0c-1.1 0-2 .9-2 2s.9 2 2 2 2-.9 2-2-.9-2-2-2zm-6 0c-1.1 0-2 .9-2 2s.9 2 2 2 2-.9 2-2-.9-2-2-2z',
    // unfold_more（矮视口里展开整排）
    navExpand: 'M12 5.83L15.17 9l1.41-1.41L12 3 7.41 7.59 8.83 9 12 5.83zm0 12.34L8.83 15l-1.41 1.41L12 21l4.59-4.59L15.17 15 12 18.17z',
    // replay（重播这一句）
    replay: 'M12 5V1L7 6l5 5V7c3.31 0 6 2.69 6 6s-2.69 6-6 6-6-2.69-6-6H4c0 4.42 3.58 8 8 8s8-3.58 8-8-3.58-8-8-8z',
    // play_arrow / pause
    play: 'M8 5v14l11-7z',
    pause: 'M6 19h4V5H6v14zm8-14v14h4V5h-4z',
    // play_circle（从这句播放）
    playFrom: 'M10 16.5l6-4.5-6-4.5v9zM12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm0 18c-4.41 0-8-3.59-8-8s3.59-8 8-8 8 3.59 8 8-3.59 8-8 8z',
    // arrow_back / chevron_right（查词历史后退、前进）
    back: 'M20 11H7.83l5.59-5.59L12 4l-8 8 8 8 1.41-1.41L7.83 13H20v-2z',
    forward: 'M8.59 16.59L13.17 12 8.59 7.41 10 6l6 6-6 6z',
    // bookmark_border / bookmark（收藏句子）
    sentFav: 'M17 3H7c-1.1 0-2 .9-2 2v16l7-3 7 3V5c0-1.1-.9-2-2-2zm0 15l-5-2.18L7 18V5h10v13z',
    sentFaved: 'M17 3H7c-1.1 0-2 .9-2 2v16l7-3 7 3V5c0-1.1-.9-2-2-2z',
    // filter_none（切换牌组）
    deck: 'M4 6H2v14c0 1.1.9 2 2 2h14v-2H4V6zm16-4H8c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h12c1.1 0 2-.9 2-2V4c0-1.1-.9-2-2-2zm0 14H8V4h12v12z',
    // check（「更多」网格里已制卡的制卡方案）
    mined: 'M9 16.17L4.83 12l-1.42 1.41L9 19 21 7l-1.41-1.41z',
    // search_off（查完为空的 M3E 空态色块图标；取代旧的彩色 emoji 放大镜）
    searchOff: 'M15.5 14h-.79l-.28-.27C15.41 12.59 16 11.11 16 9.5 16 5.91 13.09 3 9.5 3 6.08 3 3.28 5.64 3.03 9h2.02C5.3 6.75 7.18 5 9.5 5 11.99 5 14 7.01 14 9.5S11.99 14 9.5 14c-.17 0-.33-.03-.5-.05v2.02c.17.02.33.03.5.03 1.61 0 3.09-.59 4.23-1.57l.27.28v.79l5 4.99L20.49 19l-4.99-5zM6.47 10.82L4 13.29 1.53 10.82l-.71.71L3.29 14 .82 16.47l.71.71L4 14.71l2.47 2.47.71-.71L4.71 14l2.47-2.47z',
};

// Apple 设计系统（用户 2026-11-26「按钮都切换 SF」）：同一组语义名换成 SF 风格字形——取自
// CupertinoIcons（MIT，Flutter 侧 Apple 设计系统 FushiIcon 用的同一套字体），fontTools 把字形
// 轮廓导成 path（y 轴已翻转、按字形包围盒居中，四周留 28 单位余量，视觉大小与同排一致）。
// 弹窗根挂 fushi-apple（app 内弹窗 / 桌面全局查词窗 = html.fushi-apple，扩展 = #entries-container.
// fushi-apple，Cupertino 风格）时 iconSvg 出这一套；Material / 墨水屏照旧 ICON_PATHS。
// 新增语义名时两张表都要补（缺了 Apple 回落 Material 路径，不会空白）。
const APPLE_ICON_PATHS = {
    // lock.fill（上下文已锁定）
    lock: { viewBox: '-135 -28 568 568', d: 'M263 169V220Q298 225 298 265V428Q298 473 255 473H43Q0 473 0 428V265Q0 225 34 221V169Q34 106 68 72Q101 39 149 39Q197 39 230 72Q263 106 263 169ZM69 164V220H229V164Q229 121 206 96Q184 72 149 72Q114 72 92 96Q69 121 69 164Z' },
    // speaker.2
    audio: { viewBox: '-34.5 -22 568 568', d: 'M244 459Q232 459 215 445L114 354Q113 353 109 353H45Q0 353 0 305V220Q0 172 45 172H109Q112 172 114 170L215 81Q234 65 244 65Q255 65 262.5 73.0Q270 81 270 92V434Q270 445 262.5 452.0Q255 459 244 459ZM430 415Q417 405 427 390Q465 336 465 263Q465 192 427 136Q417 121 430.0 111.0Q443 101 454 116Q499 179 499.0 263.0Q499 347 454 410Q444 425 430 415ZM232 413Q235 413 235 410V114Q235 111 232 111Q230 111 228 113L134 199Q129 204 118 204H47Q34 204 34 217V308Q34 320 47 320H118Q128 320 134 326L228 411Q230 413 232 413ZM344 357Q329 347 340 331Q360 303 360.0 263.0Q360 223 340 195Q328 180 344 169Q358 160 368 174Q395 211 395.0 263.0Q395 315 368 352Q357 366 344 357Z' },
    // speaker.slash
    audioOff: { viewBox: '-84 -22.2 568 568', d: 'M307 313 273 278V103Q273 100 270 100Q268 100 266 102L178 182L154 158L253 70Q271 55 282.0 55.0Q293 55 300.0 62.5Q307 70 307 81ZM372 463 5 96Q-6 84 5.0 73.0Q16 62 28 73L395 440Q406 450 395 463Q384 474 372 463ZM282 448Q270 448 253 434L152 344Q150 342 147 342H84Q38 342 38 293V210Q38 188 46 176L72 203V296Q72 309 86 309H157Q164 309 170 314L279 408L305 433Q298 448 282 448Z' },
    // star
    favorite: { viewBox: '-46.2 -23.3 568 568', d: 'M91 484Q79 474 86 451L131 318L16 235Q-5 221 1 205Q6 190 31 190L171 191L214 57Q222 33 238.0 33.0Q254 33 262 57L305 191L445 190Q470 190 475 205Q480 222 460 235L345 318L390 451Q397 474 385 484Q371 495 351 479L238 396L125 479Q105 495 91 484ZM122 442Q123 442 124 441L227 363Q238 355 249 363L352 441Q354 443 354 442V440L311 317Q306 304 317 297L424 223L425 222Q425 221 423 221L294 223Q280 223 276 211L239 87Q239 85 238 85Q237 86 237 87L200 211Q196 223 182 223L53 221Q51 221 51 222L52 223L159 297Q170 304 165 317L122 440Z' },
    // star.fill
    favorited: { viewBox: '-46.2 -23.3 568 568', d: 'M91 484Q79 474 86 451L131 318L16 235Q-5 221 1 205Q6 190 31 190L171 191L214 57Q222 33 238.0 33.0Q254 33 262 57L305 191L445 190Q470 190 475 205Q480 222 460 235L345 318L390 451Q397 474 385 484Q371 495 351 479L238 396L125 479Q105 495 91 484Z' },
    // waveform
    graphicEq: { viewBox: '-113 -22 568 568', d: 'M125 444V80Q125 65 140.0 65.0Q155 65 155 80V444Q155 459 140.0 459.0Q125 459 125 444ZM249 401V123Q249 108 264.0 108.0Q279 108 279 123V401Q279 416 264.0 416.0Q249 416 249 401ZM78 382Q71 382 66.5 377.5Q62 373 62 367V157Q62 151 66.5 146.5Q71 142 78 142Q93 142 93 157V367Q93 382 78 382ZM187 344V180Q187 165 202.0 165.0Q217 165 217 180V344Q217 359 202.0 359.0Q187 359 187 344ZM312 305V219Q312 204 327.0 204.0Q342 204 342 219V305Q342 320 327.0 320.0Q312 320 312 305ZM0 288V236Q0 221 15.0 221.0Q30 221 30 236V288Q30 303 15.0 303.0Q0 303 0 288Z' },
    // plus
    add: { viewBox: '-107 -22 568 568', d: 'M158 424V281H19Q12 281 6.0 275.5Q0 270 0.0 262.0Q0 254 6.0 248.5Q12 243 19 243H158V100Q158 93 163.5 87.5Q169 82 177.0 82.0Q185 82 190.5 87.5Q196 93 196 100V243H334Q342 243 348.0 249.0Q354 255 354.0 262.0Q354 269 348.0 275.0Q342 281 334 281H196V424Q196 431 190.5 436.5Q185 442 177.0 442.0Q169 442 163.5 436.5Q158 431 158 424Z' },
    // minus
    remove: { viewBox: '-107 -22 568 568', d: 'M19 281Q12 281 6.0 275.5Q0 270 0.0 262.0Q0 254 6.0 248.5Q12 243 19 243H334Q342 243 348.0 249.0Q354 255 354.0 262.0Q354 269 348.0 275.0Q342 281 334 281Z' },
    // xmark
    close: { viewBox: '-114 -22 568 568', d: 'M6 399 143 262 6 125Q-7 112 6.0 98.0Q19 84 33 98L170 235L307 98Q320 84 334 98Q348 111 334 125L197 262L334 399Q347 412 334 426Q320 440 307 426L170 289L33 426Q20 438 6 426Q-8 413 6 399Z' },
    // slider.horizontal.3
    tune: { viewBox: '-68 -22 568 568', d: 'M293 183Q256 183 244 149H17Q0 149 0 131Q0 114 17 114H244Q256 80 293 80Q329 80 341 114H415Q422 114 427.0 119.0Q432 124 432.0 131.0Q432 138 427.0 143.5Q422 149 415 149H341Q329 183 293 183ZM275.0 149.0Q282 156 293.0 156.0Q304 156 311.0 149.0Q318 142 318.0 131.0Q318 120 311.0 113.0Q304 106 293.0 106.0Q282 106 275.0 113.0Q268 120 268.0 131.0Q268 142 275.0 149.0ZM16 245H93Q105 211 141 211Q178 211 190 245H414Q432 245 432.0 262.0Q432 279 414 279H190Q178 314 141 314Q125 314 111.5 304.0Q98 294 93 279H16Q0 279 0.0 262.0Q0 245 16 245ZM123.0 279.5Q130 287 141.0 287.0Q152 287 159.0 279.5Q166 272 166.0 262.0Q166 252 159.0 244.5Q152 237 141.0 237.0Q130 237 123.0 244.5Q116 252 116.0 262.0Q116 272 123.0 279.5ZM293 444Q256 444 244 410H17Q0 410 0.0 393.0Q0 376 17 376H244Q256 342 293 342Q329 342 341 376H415Q422 376 427.0 381.0Q432 386 432.0 393.0Q432 400 427.0 405.0Q422 410 415 410H341Q329 444 293 444ZM275.0 411.0Q282 418 293.0 418.0Q304 418 311.0 411.0Q318 404 318.0 393.0Q318 382 311.0 375.0Q304 368 293.0 368.0Q282 368 275.0 375.0Q268 382 268.0 393.0Q268 404 275.0 411.0Z' },
    // square.and.pencil
    editNote: { viewBox: '-72 -21.4 568 568', d: 'M403 97 374 68 389 52Q402 39 414 51L418 56Q430 68 418 81ZM156 320Q153 321 150.5 318.5Q148 316 150 313L169 273L358 84L387 113L198 302ZM67 480Q0 480 0 413V166Q0 100 67 100H288L253 134H68Q34 134 34 168V411Q34 445 68 445H318Q330 445 337.5 436.0Q345 427 345 411V209L380 175V413Q380 480 319 480Z' },
    // doc.on.doc（复制当前句；与 Material 同一语义，自绘轮廓）
    copy: { viewBox: '0 0 24 24', d: 'M9 8h9a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2v-9a2 2 0 0 1 2-2zM9 9.2c-.44 0-.8.36-.8.8v9c0 .44.36.8.8.8h9c.44 0 .8-.36.8-.8v-9c0-.44-.36-.8-.8-.8H9zM5 3h8a2 2 0 0 1 2 2v1h-1.2V5c0-.44-.36-.8-.8-.8H5c-.44 0-.8.36-.8.8v9c0 .44.36.8.8.8h1V16H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z' },
    // arrow.up.right.square
    openInAnki: { viewBox: '-86.5 -22 568 568', d: 'M67 459Q0 459 0 393V131Q0 65 67 65H327Q395 65 395 131V393Q395 459 327 459ZM68 425H327Q360 425 360 391V133Q360 99 327 99H68Q35 99 35 133V391Q35 425 68 425ZM265 315Q249 315 249 298V261L252 228L221 261L143 339Q138 344 130 344Q114 344 114 329Q114 323 120 317L199 238L232 207L200 210H161Q144 210 144 195Q144 179 161 179H262Q280 179 280 197V298Q280 315 265 315Z' },
    // list.bullet（词条头「目录」）
    toc: { viewBox: '-68 -22 568 568', d: 'M46 151Q38 159 27 159Q16 159 8 151Q0 143 0 132Q0 121 8 113Q16 105 27 105Q38 105 46 113Q54 121 54 132Q54 143 46 151ZM122 150Q105 150 105 132Q105 115 122 115H414Q432 115 432 132Q432 140 427 145Q422 150 414 150ZM46 281Q38 289 27 289Q16 289 8 281Q0 273 0 262Q0 251 8 243Q16 235 27 235Q38 235 46 243Q54 251 54 262Q54 273 46 281ZM122 279Q105 279 105 262Q105 245 122 245H414Q432 245 432 262Q432 279 414 279ZM46 411Q38 419 27 419Q16 419 8 411Q0 403 0 392Q0 381 8 373Q16 365 27 365Q38 365 46 373Q54 381 54 392Q54 403 46 411ZM122 409Q105 409 105 392Q105 374 122 374H414Q422 374 427 379Q432 384 432 392Q432 409 414 409Z' },
    // magnifyingglass（目录菜单「在内容中搜索」、搜索条输入框前）
    search: { viewBox: '-82 -22 568 568', d: 'M165 388Q97 388 48.5 339.5Q0 291 0 223Q0 155 48.5 106.5Q97 58 165 58Q233 58 281.5 106.5Q330 155 330 223Q330 278 296 323L397 424Q404 431 404 441Q404 452 397 459Q390 466 380 466Q369 466 362 459L261 357Q217 388 165 388ZM74 314Q112 352 165 352Q218 352 256 314Q294 276 294 223Q294 170 256 132Q218 94 165 94Q112 94 74 132Q36 170 36 223Q36 276 74 314Z' },
    // chevron.up（搜索条的上一处）
    chevronUp: { viewBox: '-98 -22 568 568', d: 'M6 333 172 164Q179 157 186 157Q194 157 201 164L367 333Q372 337 372 347Q372 355 366.5 361Q361 367 353 367Q344 367 339 361L186 205L34 361Q29 367 20 367Q12 367 6 361Q0 355 0 347Q0 338 6 333Z' },
    // chevron.down（搜索条的下一处）
    chevronDown: { viewBox: '-98 -22 568 568', d: 'M186 367Q178 367 172 361L6 191Q0 185 0 177Q0 169 6 163Q12 157 20 157Q26 157 34 163L186 319L339 163Q347 157 353 157Q361 157 366.5 163Q372 169 372 177Q372 186 367 191L201 361Q195 367 186 367Z' },
    // 跳转按钮排：chevron.up / chevron.down 叠两层 = 上 / 下一个词条，加杆与横线 = 到顶 / 到底。
    navEntryPrev: { viewBox: '-98 -22 568 568', d: 'M6 333 172 164Q179 157 186 157Q194 157 201 164L367 333Q372 337 372 347Q372 355 366.5 361Q361 367 353 367Q344 367 339 361L186 205L34 361Q29 367 20 367Q12 367 6 361Q0 355 0 347Q0 338 6 333Z', transform: 'translate(0 -95)', badge: { transform: 'translate(0 95)', d: 'M6 333 172 164Q179 157 186 157Q194 157 201 164L367 333Q372 337 372 347Q372 355 366.5 361Q361 367 353 367Q344 367 339 361L186 205L34 361Q29 367 20 367Q12 367 6 361Q0 355 0 347Q0 338 6 333Z' } },
    navEntryNext: { viewBox: '-98 -22 568 568', d: 'M186 367Q178 367 172 361L6 191Q0 185 0 177Q0 169 6 163Q12 157 20 157Q26 157 34 163L186 319L339 163Q347 157 353 157Q361 157 366.5 163Q372 169 372 177Q372 186 367 191L201 361Q195 367 186 367Z', transform: 'translate(0 -95)', badge: { transform: 'translate(0 95)', d: 'M186 367Q178 367 172 361L6 191Q0 185 0 177Q0 169 6 163Q12 157 20 157Q26 157 34 163L186 319L339 163Q347 157 353 157Q361 157 366.5 163Q372 169 372 177Q372 186 367 191L201 361Q195 367 186 367Z' } },
    navTop: { viewBox: '-98 -4 568 568', d: 'M6 333 172 164Q179 157 186 157Q194 157 201 164L367 333Q372 337 372 347Q372 355 366.5 361Q361 367 353 367Q344 367 339 361L186 205L34 361Q29 367 20 367Q12 367 6 361Q0 355 0 347Q0 338 6 333Z', badge: { transform: 'translate(0 0)', d: 'M37 88H335Q352 88 352 105Q352 122 335 122H37Q20 122 20 105Q20 88 37 88ZM169 200H203V455Q203 472 186 472Q169 472 169 455Z' } },
    navBottom: { viewBox: '-98 -40 568 568', d: 'M186 367Q178 367 172 361L6 191Q0 185 0 177Q0 169 6 163Q12 157 20 157Q26 157 34 163L186 319L339 163Q347 157 353 157Q361 157 366.5 163Q372 169 372 177Q372 186 367 191L201 361Q195 367 186 367Z', badge: { transform: 'translate(0 0)', d: 'M37 402H335Q352 402 352 419Q352 436 335 436H37Q20 436 20 419Q20 402 37 402ZM169 324V69Q169 52 186 52Q203 52 203 69V324Z' } },
    navMore: { viewBox: '-98 -22 568 568', d: 'M18 262a34 34 0 1 0 68 0a34 34 0 1 0-68 0zM152 262a34 34 0 1 0 68 0a34 34 0 1 0-68 0zM286 262a34 34 0 1 0 68 0a34 34 0 1 0-68 0z' },
    navExpand: { viewBox: '-98 -22 568 568', d: 'M6 333 172 164Q179 157 186 157Q194 157 201 164L367 333Q372 337 372 347Q372 355 366.5 361Q361 367 353 367Q344 367 339 361L186 205L34 361Q29 367 20 367Q12 367 6 361Q0 355 0 347Q0 338 6 333Z', transform: 'translate(0 -110)', badge: { transform: 'translate(0 110)', d: 'M186 367Q178 367 172 361L6 191Q0 185 0 177Q0 169 6 163Q12 157 20 157Q26 157 34 163L186 319L339 163Q347 157 353 157Q361 157 366.5 163Q372 169 372 177Q372 186 367 191L201 361Q195 367 186 367Z' } },
    // gobackward（重播这一句）
    replay: { viewBox: '-65.5 38 568 568', d: 'M219 561Q129 561 64.5 497Q0 433 0 343Q0 290 24.5 243.5Q49 197 91 166Q98 161 106 162Q114 163 118 170Q127 184 112 196Q36 251 36 343Q36 419 89.5 472Q143 525 219 525Q295 525 347.5 472Q400 419 400 343Q400 278 360.5 228.5Q321 179 260 165V196Q260 207 253 210.5Q246 214 237 207L169 159Q152 147 169 135L238 87Q247 81 253.5 84Q260 87 260 98V128Q336 143 386.5 204Q437 265 437 343Q437 433 372.5 497Q308 561 219 561Z' },
    // play
    play: { viewBox: '-122 36 568 568', d: 'M26 501Q0 501 0 471V169Q0 139 26 139Q36 139 50 147L300 291Q324 304 324 320Q324 336 300 349L50 493Q36 501 26 501ZM37 460H39L276 322Q278 322 278 320L276 318L39 180Q38 179 37 179Q34 179 34 182V458Q34 460 37 460Z' },
    // pause
    pause: { viewBox: '-195 36 568 568', d: 'M0 479V161Q0 154 5 148.5Q10 143 18 143Q26 143 31.5 148.5Q37 154 37 161V479Q37 486 31.5 491.5Q26 497 18 497Q10 497 5 491.5Q0 486 0 479ZM142 479V161Q142 154 147 148.5Q152 143 160 143Q168 143 173 148.5Q178 154 178 161V479Q178 486 173 491.5Q168 497 160 497Q152 497 147 491.5Q142 486 142 479Z' },
    // play.circle（从这句播放）
    playFrom: { viewBox: '-65.5 36 568 568', d: 'M219 539Q129 539 64.5 474.5Q0 410 0 320Q0 230 64 165.5Q128 101 218 101Q307 101 372 166Q437 231 437 320Q437 410 372.5 474.5Q308 539 219 539ZM90 449Q143 502 219 502Q295 502 348 449Q401 396 401 320Q401 244 347.5 191Q294 138 218 138Q142 138 89.5 191Q37 244 37 320Q37 396 90 449ZM181 399Q174 404 167 400.5Q160 397 160 390V250Q160 243 167 240Q174 237 181 241L296 310Q302 314 302 320.5Q302 327 296 331Z' },
    // chevron.left
    back: { viewBox: '-188 36 568 568', d: 'M152 166Q158 160 171 160Q180 160 186 166Q192 172 192 182Q192 190 186 196L64 318L186 442Q192 448 192 458Q192 468 186 474Q180 480 171 480Q158 480 152 474L5 330Q0 325 0 319Q0 315 5 310Z' },
    // chevron.right
    forward: { viewBox: '-188 36 568 568', d: 'M40 166 187 310Q192 315 192 319Q192 325 187 330L40 474Q34 480 21 480Q12 480 6 474Q0 468 0 458Q0 448 6 442L128 318L6 196Q0 190 0 182Q0 172 6 166Q12 160 21 160Q34 160 40 166Z' },
    // bookmark（收藏句子）
    sentFav: { viewBox: '-114 36 568 568', d: 'M24 550Q0 550 0 522V157Q0 90 66 90H273Q340 90 340 157V522Q340 550 316 550Q304 550 277 523L173 419Q171 417 170 417Q169 417 167 419L63 523Q36 550 24 550ZM40 498 159 380Q164 375 170 375Q176 375 181 380L300 498Q305 503 305 496V158Q305 124 272 124H68Q34 124 34 158V496Q34 504 40 498Z' },
    // bookmark.fill
    sentFaved: { viewBox: '-114 36 568 568', d: 'M24 550Q0 550 0 522V157Q0 90 66 90H273Q340 90 340 157V522Q340 550 316 550Q306 550 290 536L180 430Q174 424 170 424Q166 424 159 430L63 523Q35 550 24 550Z' },
    // rectangle.stack（切换牌组）
    deck: { viewBox: '-54.5 36 568 568', d: 'M90 107Q92 79 121 79H339Q368 79 370 107ZM48 166Q52 136 82 136H378Q408 136 412 166ZM67 561Q0 561 0 495V267Q0 201 67 201H392Q459 201 459 267V495Q459 561 392 561ZM68 527H392Q425 527 425 493V269Q425 235 392 235H68Q34 235 34 269V493Q34 527 68 527Z' },
    // clock（复习状态）
    srs: { viewBox: '-65.5 36 568 568', d: 'M219 539Q129 539 64.5 474.5Q0 410 0 320Q0 230 64 165.5Q128 101 218 101Q307 101 372 166Q437 231 437 320Q437 410 372.5 474.5Q308 539 219 539ZM90 449Q143 502 219 502Q295 502 348 449Q401 396 401 320Q401 244 347.5 191Q294 138 218 138Q142 138 89.5 191Q37 244 37 320Q37 396 90 449ZM106 343Q91 343 91 328Q91 322 95.5 317.5Q100 313 106 313H204V184Q204 169 218 169Q224 169 228.5 173.5Q233 178 233 184V328Q233 343 218 343Z' },
    // gear
    settings: { viewBox: '-70.5 36.5 568 568', d: 'M280 499Q283 498 288 495.5Q293 493 295 492Q295 454 321.5 428Q348 402 385 402Q386 399 388.5 394Q391 389 392 387Q364 360 364.5 322Q365 284 393 258Q392 255 390.5 251Q389 247 388 244Q348 246 320.5 218Q293 190 295 150L296 148Q294 147 290 145.5Q286 144 284 143L283 145Q256 175 216.5 175Q177 175 150 145L147 141Q145 141 141.5 142.5Q138 144 137 145V150Q139 191 111.5 218.5Q84 246 43 244H38Q38 246 36 249Q34 252 34 253L38 257Q68 284 68 323.5Q68 363 38 390L36 391Q37 393 38.5 396.5Q40 400 41 402H43Q83 400 111 427.5Q139 455 137 495Q140 496 144 497.5Q148 499 151 500Q177 472 215 471.5Q253 471 280 499ZM166 534Q131 526 103 510L104 487Q106 464 90 449Q74 434 52 435L27 437Q10 410 1 377L21 360Q38 345 38 323Q38 301 21 286L0 268Q8 236 24 209L52 211Q74 212 90 197Q106 182 104 159L102 131Q129 115 161 107L180 127Q195 144 216.5 144Q238 144 253 127L270 108Q303 117 330 134L329 159Q328 182 343 197Q358 212 381 211L403 209Q419 237 427 272L412 286Q396 301 396 323Q396 345 412 360L426 373Q417 408 399 436L381 435Q358 434 343 449Q328 464 329 487L330 506Q302 524 266 533L253 519Q238 502 216.5 502Q195 502 180 519ZM174 358.5Q190 375 213 375Q236 375 252 358.5Q268 342 268 320Q268 298 252 281.5Q236 265 213 265Q190 265 174 281.5Q158 298 158 320Q158 342 174 358.5ZM271 378Q247 402 213 402Q179 402 155 378Q131 354 131 320Q131 286 155 262Q179 238 213 238Q247 238 271 262Q295 286 295 320Q295 354 271 378Z' },
    // search
    searchOff: { viewBox: '-82 -22 568 568', d: 'M165 388Q97 388 48.5 339.5Q0 291 0.0 223.0Q0 155 48.5 106.5Q97 58 165.0 58.0Q233 58 281.5 106.5Q330 155 330 223Q330 278 296 323L397 424Q404 431 404 441Q404 452 397.0 459.0Q390 466 380 466Q369 466 362 459L261 357Q217 388 165 388ZM74.0 314.0Q112 352 165.0 352.0Q218 352 256.0 314.0Q294 276 294.0 223.0Q294 170 256.0 132.0Q218 94 165.0 94.0Q112 94 74.0 132.0Q36 170 36.0 223.0Q36 276 74.0 314.0Z' },
    // checkmark
    mined: { viewBox: '-99.5 -22 568 568', d: 'M140 445Q127 445 117 433L6 291Q0 284 0 275Q0 255 21 255Q32 255 39 266L139 396L331 90Q338 79 350 79Q369 79 369 98Q369 106 364 114L161 433Q154 445 140 445Z' },
    // cloud
    remote: { viewBox: '-39.5 -22 568 568', d: 'M101 424Q54 424 27.0 398.0Q0 372 0 333Q0 300 19.0 275.0Q38 250 68 242Q73 182 117.0 141.0Q161 100 222 100Q268 100 304.0 123.5Q340 147 361 187Q416 187 452.5 220.5Q489 254 489 305Q489 355 454.0 389.5Q419 424 367 424ZM100 390H369Q406 390 430.5 365.5Q455 341 455 306Q455 270 428.5 246.0Q402 222 356 222Q339 222 332 208Q297 134 222 134Q175 134 141.0 168.0Q107 202 103 254Q102 271 86 275Q34 289 34 334Q34 359 51.0 374.5Q68 390 100 390Z' },
    // checkmark + arrow.uturn.left 角标（文本版的「✓↩」：已制卡、点一下覆盖更新最近这张）
    latest: { viewBox: '-99.5 -22 600 600', d: 'M140 445Q127 445 117 433L6 291Q0 284 0 275Q0 255 21 255Q32 255 39 266L139 396L331 90Q338 79 350 79Q369 79 369 98Q369 106 364 114L161 433Q154 445 140 445Z', transform: 'translate(-4.3 11.2) scale(0.8)', badge: { d: 'M255 462H206Q197 462 191.5 456.5Q186 451 186.0 443.0Q186 435 191.5 429.5Q197 424 206 424H255Q308 424 337.5 396.0Q367 368 367.0 323.0Q367 278 338.0 251.5Q309 225 255 225H108L58 223L98 258L160 318Q165 323 165 331Q165 350 146 350Q138 350 132 344L6 220Q0 214 0.0 206.0Q0 198 6 192L132 68Q138 62 146 62Q165 62 165 81Q165 89 160 94L98 154L58 189L108 187H252Q324 187 364.5 224.5Q405 262 405.0 325.0Q405 388 365.5 425.0Q326 462 255 462Z', transform: 'translate(214.5 292) scale(0.56) translate(53.5 -6)' } },
};

// 当前弹窗是不是 Apple 设计系统：app 内弹窗与桌面全局查词窗是 html.fushi-apple（宿主主题注入段，
// 只看设计系统、不看宿主是否透明），浏览器扩展（Cupertino 风格）是弹窗容器 #entries-container.fushi-apple
// （theme.js applyPopupStyle；content script / 侧栏 / 嵌套弹窗三处，前者的 documentElement 是
// 宿主网页，不能看它）。
function __fushiAppleIcons() {
    const has = (node) => !!(node && node.classList && typeof node.classList.contains === 'function'
        && node.classList.contains('fushi-apple'));
    const doc = document.documentElement;
    if (has(doc)) return true;
    // 图标路径绝不能抛（无 DOM 查询能力的宿主 / 测试桩按 Material 画）。
    let container = null;
    try { container = __fushiContainer(); } catch (_) { container = null; }
    return has(container);
}

function iconSvg(name) {
    const apple = __fushiAppleIcons() ? APPLE_ICON_PATHS[name] : null;
    if (apple) {
        const badge = apple.badge
            ? '<path transform="' + apple.badge.transform + '" d="' + apple.badge.d + '"></path>'
            : '';
        return '<svg class="inline-action-icon fushi-sf-icon" viewBox="' + apple.viewBox
            + '" fill="currentColor" aria-hidden="true"><path'
            + (apple.transform ? ' transform="' + apple.transform + '"' : '')
            + ' d="' + apple.d + '"></path>' + badge + '</svg>';
    }
    const d = ICON_PATHS[name] || '';
    return '<svg class="inline-action-icon" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="' + d + '"></path></svg>';
}

// 给一个动作按钮设置图标：记 data-icon（状态可观测），并把内容换成对应内联 SVG。
function setButtonIcon(button, name) {
    if (!button) return;
    button.dataset.icon = name;
    button.innerHTML = iconSvg(name);
}

// 设计系统切换后重盖已渲染按钮的字形（app 热槽 WebView 跨渲染常驻，宿主改设计系统后
// 主题注入段 / 扩展 applyPopupStyle 调它；下次查词整页重渲染本来也会换）。
window.__fushiRefreshIcons = function () {
    const root = __fushiContainer() || document;
    if (!root || typeof root.querySelectorAll !== 'function') return;
    // 制卡按钮按 data-mine-glyph 认：Material 下 __fushiPaintMineGlyph 会删掉它的
    // data-icon（画文本标记），只按 [data-icon] 找，Material → Apple 翻转时它会漏掉、
    // 停在文本 '+' / '✓'。
    root.querySelectorAll('[data-icon], [data-mine-glyph]').forEach(button => {
        if (button.dataset.mineGlyph !== undefined) {
            __fushiPaintMineGlyph(button);
        } else {
            button.innerHTML = iconSvg(button.dataset.icon);
        }
    });
    // app 内的底部跳转按钮排挂在词条容器之外，单独重盖。
    if (typeof window.__fushiNavRefreshIcons === 'function') window.__fushiNavRefreshIcons();
    // 远端词典角标（__fushiRemoteDictGlyph）没有 data-icon，同样按当前设计系统重建。
    root.querySelectorAll('.dict-remote-glyph').forEach(glyph => {
        glyph.replaceWith(__fushiRemoteDictGlyph());
    });
};

// app 内：设计系统 class 由宿主主题注入段 toggle 在 documentElement 上（热槽 WebView 跨渲染
// 常驻），这里自己盯 class 变化，Apple ↔ Material 翻转时重盖字形，不必改宿主注入段。
// 扩展里弹窗容器的 class 由 theme.js applyPopupStyle 改，它翻转后直接调 __fushiRefreshIcons。
(function watchAppleIconsFlip() {
    if (typeof MutationObserver !== 'function' || !document.documentElement) return;
    let last = null;
    const check = () => {
        const now = __fushiAppleIcons();
        if (last !== null && now !== last) window.__fushiRefreshIcons();
        last = now;
    };
    try {
        new MutationObserver(check).observe(document.documentElement, { attributes: true, attributeFilter: ['class'] });
        check();
    } catch (_) {}
})();

// 制卡按钮的字形。Material / 墨水屏：文本标记 + / ✓ / ✓↩（TODO-1325 应用户要求，静息 '+'
// 由 popup.css 用两条矩形画十字）；Apple：SF 字形 plus / checkmark / checkmark + arrow.uturn.left
// 角标（用户 2026-11-26「按钮都切换 SF」只针对 Apple 设计系统）。state 由 setMineState 写进
// data-mine-glyph（'add' | 'mined' | 'latest'），这里只负责画。
//
// 制卡方案按钮（拍板台 b1JDe8McbS，带 data-mine-scheme-label）也由这里画：「+」与方案按钮
// 是同一个画法入口，setMineState 与设计系统翻转后的 __fushiRefreshIcons 走的都是它。
// BUG-6360：曾经方案按钮另有一个画法函数、只由 setMineState 调，__fushiRefreshIcons 按
// data-mine-glyph 认出它后调的却是本函数——Material ↔ Apple 一翻转「+名字」就只剩「+」
// （Apple 下变成 SF plus 图标），名字丢了。按钮自己带着名字，谁来重画都画得对。
function __fushiPaintMineGlyph(button) {
    const glyph = button.dataset.mineGlyph || 'add';
    if (button.dataset.mineSchemeLabel !== undefined) {
        __fushiPaintSchemeGlyph(button, glyph, button.dataset.mineSchemeLabel);
        return;
    }
    if (__fushiAppleIcons()) {
        button.dataset.icon = glyph;
        button.innerHTML = iconSvg(glyph);
        return;
    }
    delete button.dataset.icon;
    button.textContent = glyph === 'latest' ? '✓↩︎' : (glyph === 'mined' ? '✓' : '+');
}

// 制卡方案按钮（拍板台 b1JDe8McbS）的字形：与「+」同一套三态（+ / ✓ / ✓↩），后面跟方案名。
// 文字按钮（两套设计系统都是），不换 SVG：方案名本身就是按钮的主体。
// 名字放进自己的 .mine-scheme-label 块：按钮仍是 inline-flex 居中盒，省略号由名字块收
// （弹性盒的匿名文字项不吃 text-overflow，见 popup.css BUG-6356 段）。
function __fushiPaintSchemeGlyph(button, glyph, label) {
    const mark = glyph === 'latest' ? '✓↩︎' : (glyph === 'mined' ? '✓' : '+');
    delete button.dataset.icon;
    button.textContent = mark;
    const name = document.createElement('span');
    name.className = 'mine-scheme-label';
    name.textContent = label || '';
    button.appendChild(name);
    button.setAttribute('aria-label', label || '');
}

function toHiragana(text) {
    return text.replace(/[\u30A1-\u30F6]/g, ch => String.fromCharCode(ch.charCodeAt(0) - 0x60));
}

function toKebabCase(str) {
    return str.replace(/([A-Z])/g, (_, c, i) => (i ? '-' : '') + c.toLowerCase());
}

// https://github.com/yomidevs/yomitan/blob/c0abb9e98a15aeb6b6f8f6e2d91fe5e54240b54a/ext/js/language/ja/japanese.js#L332
function isStringPartiallyJapanese(text) {
    if (!text) {
        return false;
    }
    return KANA_PATTERN.test(text) || CJK_PATTERN.test(text);
}

// https://github.com/yomidevs/yomitan/blob/c0abb9e98a15aeb6b6f8f6e2d91fe5e54240b54a/ext/js/language/zh/chinese.js#L54
function isStringPartiallyChinese(text) {
    if (!text) {
        return false;
    }
    return CJK_PATTERN.test(text) || /[\u3100-\u312F\u31A0-\u31BF]/.test(text);
}

// https://github.com/yomidevs/yomitan/blob/c0abb9e98a15aeb6b6f8f6e2d91fe5e54240b54a/ext/js/language/text-utilities.js#L28
// 词典名 -> 该词典的内容语言（BCP-47）。映射由 Dart 注入
// （popup_settings_injection 写 window.__fushiDictionaryLanguages，值取自 yomitan
// index.json 的 sourceLanguage/targetLanguage，或用户在词典设置里手动指定）。
// 浏览器扩展没有 Dart 注入 -> 返回 null -> 退回纯字符检测（旧行为）。
//
// 为什么必须传：getLanguageFromText 的 isStringPartiallyJapanese 把**汉字**也算
// 日文（KANA_PATTERN || CJK_PATTERN），所以纯汉字的中文释义会被判成 'ja'。上游
// 本来留了闸门（language 是 zh/yue 时跳过检测），但所有调用处一直传 null，闸门
// 从未生效。传上词典自己声明的语言，中文词典的释义才不会被贴上 lang="ja" 再被
// :lang(ja) 的日文字体链接管。
function dictionaryLanguageOf(dictName) {
    const map = window.__fushiDictionaryLanguages;
    if (!map || !dictName) return null;
    const language = map[dictName];
    return typeof language === 'string' && language ? language : null;
}

function getLanguageFromText(text, language) {
    const partiallyJapanese = isStringPartiallyJapanese(text);
    const partiallyChinese = isStringPartiallyChinese(text);
    if (!['zh', 'yue'].includes(language ?? '')) {
        if (partiallyJapanese) {
            return 'ja';
        }
        if (partiallyChinese) {
            return 'zh';
        }
    }
    return language ?? null;
}

function openExternalLink(url) {
    __fushiPopupBridge.callHandler('openLink', url);
}

/* 词形变化标签的语法说明浮层。**WebView 弹窗只有这一套呈现**：
   hover 是预览（不钉住，移开即收），click 是钉住（可选中复制，带标题与关闭按钮）。

   BUG-2041 之前是两套皮：click 走 popup.html 里的静态 `.overlay` 全屏卡片
   （showDescription / closeOverlay），hover 走这个浮层——同一段 data-description
   披着两套 DOM、两套定位、两套关闭、两套配色字号。`.overlay` 还是顶层节点、不在
   .entry 内，于是点它的正文会一路落到本文件末尾 document click 的 dismiss 分支，
   把整个查词窗关掉。收成一套后那个缺陷一并消失（新浮层在同一处显式豁免）。
   原 `.overlay` 存在的理由是「窄屏放不下浮层」——现在由 showGrammarTooltip 里按
   视口收窄 max-width 承担，窄屏时浮层自己收成贴边卡片，不必另开一套 DOM。

   浮层懒创建，挂在 __fushiOverlayParent()（shadow root 或 document.body）下，
   这样扩展注入到宿主页面时也不会跑到词典的 Shadow DOM 外面去。 */

/** 当前钉住的那枚 .deinflection-tag；null = 未钉住（hover 预览态或已收起）。 */
let _grammarPinnedAnchor = null;

// BUG-3667：浏览器扩展把弹窗画在网页的 shadow root 里，浮层挂在 shadow root 顶层
// （__fushiOverlayParent），**不是** #entries-container 的后代；而主题变量（--surface-
// container-high / --outline-variant / --text-color …）只落在 #entries-container 上。
// 语法说明浮层于是拿不到底色和描边：点「被动形」这类变形标签，说明文字直接叠在词典
// 正文上读不了。与「选择音频源」菜单（applyAudioMenuTheme）同一修法：每次显示前从弹窗
// 容器把浮层用到的变量与明暗抄过来。app 内 / app 外整窗 WebView 浮层挂在 <body> 下、
// 本来就继承 <html> 上的变量，这里不动它们。
const GRAMMAR_TOOLTIP_THEME_VARS = [
    '--text-color', '--surface-container-high', '--outline-variant',
    '--on-surface-variant',
];
function applyGrammarTooltipTheme(tooltip) {
    const container = __fushiContainer();
    if (!window.__fushiRoot || !container || !tooltip || !tooltip.style) return;
    try {
        const cs = getComputedStyle(container);
        for (const name of GRAMMAR_TOOLTIP_THEME_VARS) {
            const v = cs.getPropertyValue(name);
            if (v && v.trim()) tooltip.style.setProperty(name, v.trim());
        }
        if (cs.fontFamily) tooltip.style.fontFamily = cs.fontFamily;
    } catch (_) { /* 无样式信息：保持现状 */ }
    const theme = container.getAttribute && container.getAttribute('data-theme');
    if (theme) tooltip.setAttribute('data-theme', theme);
}

/** 语法说明是否处于钉住（点击）态。可观测状态，供 dismiss 分支与测试使用。 */
function isGrammarTooltipPinned() {
    return _grammarPinnedAnchor != null;
}

function ensureGrammarTooltip() {
    const root = __fushiRootNode();
    let tooltip = root.querySelector('.grammar-tooltip');
    if (tooltip) return tooltip;

    // 关闭按钮的 × 复用 ICON_PATHS.close（注释里就写着「标签说明遮罩关闭 ×」），
    // 与原 `.overlay-close` 同一份路径数据，不再手抄第二份 SVG。
    const close = el('div', { className: 'grammar-tooltip-close' });
    close.innerHTML = iconSvg('close');
    close.addEventListener('click', (e) => {
        e.stopPropagation();
        hideGrammarTooltip();
    });
    const title = el('div', { className: 'grammar-tooltip-title' });
    const body = el('div', { className: 'grammar-tooltip-body' });
    tooltip = el('div', { className: 'grammar-tooltip' }, [close, title, body]);
    __fushiOverlayParent().appendChild(tooltip);

    /* 浮层是 position:fixed 且挂在词条容器之外，唯一的隐藏入口原本只有标签自己的
       mouseleave。于是：悬停着滚动列表，标签跟着滚走而浮层钉在旧坐标不动；新一次
       查词把 #entries-container 整个重渲染掉时，被移除节点的 mouseleave 在各引擎
       行为不一致，浮层可能一直挂着。捕获阶段监听覆盖嵌套滚动容器，只装一次。
       钉住态在**锚点**滚走时同样收起：坐标是按锚点算的，锚点走了还钉在原地更怪。
       但浮层自己的滚动必须豁免（见 onGrammarTooltipScroll）——它带
       overflow-y:auto，长说明就是要在它内部滚着读的。 */
    document.addEventListener('scroll', onGrammarTooltipScroll, true);
    document.addEventListener('pointerdown', onGrammarTooltipPointerDown, true);
    return tooltip;
}

/* 捕获阶段的「锚点滚走就收起」。必须看事件目标：钉住态自己带 overflow-y:auto
   和现算 maxHeight（见 showGrammarTooltip 里的定位），也就是说它**本身就是一个
   滚动容器**——长说明（transforms 里最长 471 字符 / 7 个硬换行）在默认弹窗高度下
   必然溢出。裸把 hideGrammarTooltip 当监听器注册，用户往下读一行浮层就自杀了，
   等于把「读不到折线以下」换掉了旧 .overlay 的毛病。豁免与上面 pointerdown 同形。 */
function onGrammarTooltipScroll(e) {
    const raw = __fushiEventTarget(e);
    const target = raw?.nodeType === Node.TEXT_NODE ? raw.parentElement : raw;
    if (target?.closest?.('.grammar-tooltip')) return;
    hideGrammarTooltip();
}

/* 捕获阶段的「点别处收起」。两个豁免缺一不可：
   ① 点浮层自身——钉住态要能选中复制文字、要能点关闭按钮，一按下就收全废了；
   ② 点当前钉住的那枚标签——它自己的 click 要做 toggle，这里先收掉的话
      _grammarPinnedAnchor 已成 null，toggle 永远判成「没钉住」→ 再点一次收不起来。 */
function onGrammarTooltipPointerDown(e) {
    const raw = __fushiEventTarget(e);
    const target = raw?.nodeType === Node.TEXT_NODE ? raw.parentElement : raw;
    if (target?.closest?.('.grammar-tooltip')) return;
    if (_grammarPinnedAnchor &&
        target?.closest?.('.deinflection-tag') === _grammarPinnedAnchor) {
        return;
    }
    hideGrammarTooltip();
}

/** 显示语法说明。[pinned] 为真 = 点击钉住（可交互、带标题与关闭按钮）。 */
function showGrammarTooltip(element, pinned) {
    /* hover 预览只给能 hover 的指针设备：触屏浏览器会在 tap 时补发一次 mouseenter，
       那样浮层会一直粘在屏幕上没人收（没有后续的 mouseleave）。
       **钉住态不受此限**——触屏本来就是靠点击看说明，那正是原 `.overlay` 的职责。 */
    if (!pinned) {
        try {
            if (window.matchMedia && !window.matchMedia('(hover: hover)').matches) return;
        } catch (_) { /* matchMedia 不可用时按可 hover 处理 */ }
    }

    const description = element.getAttribute('data-description');
    if (!description) return;

    const tooltip = ensureGrammarTooltip();
    applyGrammarTooltipTheme(tooltip);
    const root = __fushiRootNode();
    const bodyEl = root.querySelector('.grammar-tooltip-body');
    const titleEl = root.querySelector('.grammar-tooltip-title');
    if (bodyEl) bodyEl.textContent = description;
    // 标题只在钉住态显示（原 `.overlay-title` 的职责）：预览态多一行大字反而碍事。
    if (titleEl) titleEl.textContent = pinned ? (element.textContent || '') : '';
    tooltip.classList.toggle('is-pinned', !!pinned);
    _grammarPinnedAnchor = pinned ? element : null;

    tooltip.style.display = 'block';

    /* 单位（BUG-2042）：getBoundingClientRect() / __fushiViewportWidth() /
       window.innerHeight 都是**视觉 px**（已乘内容 zoom），而写进 style 的
       left/top/max-* 是 **layout px**，渲染时还会再乘一次 zoom。所以全程按视觉 px
       算，最后一步统一 `/ z` 折回 layout px——少这一步就是双重缩放，zoom != 1 时
       整块浮层按 z 倍偏移。与 dictionary_popup_webview.dart 的
       __fushiApplyPopupViewport（layoutWidth = width / z）是同一套换算。 */
    const z = __fushiPopupContentZoom();
    const margin = 8;
    const viewportWidth = __fushiViewportWidth();
    const viewportHeight = __fushiVisibleViewportHeight();

    /* 先按视口收窄再量：窄屏（原 `.overlay` 铺满弹窗的唯一理由）由这条自适应承担。 */
    const maxWidth = Math.max(160, Math.min(460, viewportWidth - 2 * margin));
    tooltip.style.maxWidth = (maxWidth / z) + 'px';
    tooltip.style.maxHeight = (Math.max(80, viewportHeight - 2 * margin) / z) + 'px';
    /* 先落地再量：宽度受 max-width 约束，量完才知道该往哪边收。 */
    tooltip.style.left = '0px';
    tooltip.style.top = '0px';

    /* 旧 WebKit（macOS / iOS 26.3 及更早）的元素框是除过 zoom 的单位，先换回视觉 px
       （BUG-4753，判据只在 selection.js 一处）。 */
    const anchor = __fushiClientRect(element);
    const box = __fushiClientRect(tooltip);

    let left = anchor.left;
    const maxLeft = viewportWidth - box.width - margin;
    if (left > maxLeft) left = maxLeft;
    if (left < margin) left = margin;

    let top = anchor.bottom + 6;
    if (top + box.height > viewportHeight - margin) {
        const above = anchor.top - box.height - 6;
        /* 上方也放不下就维持在下方：宁可截断底部，也不要顶出视口外够不着。 */
        if (above >= margin) top = above;
    }
    /* 「截断底部」必须真的只截底部：不 clamp 的话上下都放不下时 top 停在
       anchor.bottom + 6，整块浮层落到视口外，用户悬停后什么也看不到——那不是截断，
       是消失。先按底边收，再保证不越过上边（浮层比视口还高时贴顶、底部截断）。 */
    top = Math.min(top, viewportHeight - margin - box.height);
    if (top < margin) top = margin;

    tooltip.style.left = (left / z) + 'px';
    tooltip.style.top = (top / z) + 'px';
}

function hideGrammarTooltip() {
    _grammarPinnedAnchor = null;
    const root = __fushiRootNode();
    const tooltip = root.querySelector('.grammar-tooltip');
    if (!tooltip) return;
    tooltip.style.display = 'none';
    tooltip.classList.remove('is-pinned');
    // 说明属于某一轮查词结果，收起时一并清空（原 closeOverlay 的语义）。
    const bodyEl = root.querySelector('.grammar-tooltip-body');
    if (bodyEl) bodyEl.textContent = '';
    const titleEl = root.querySelector('.grammar-tooltip-title');
    if (titleEl) titleEl.textContent = '';
}

// https://github.com/yomidevs/yomitan/blob/c24d4c9b39ceec1b5fd133df774c41972e9ebbdc/ext/js/language/ja/japanese.js#L171
function createFuriganaSegment(text, reading) {
    return {text, reading};
}

// https://github.com/yomidevs/yomitan/blob/c24d4c9b39ceec1b5fd133df774c41972e9ebbdc/ext/js/language/ja/japanese.js#L242
function getFuriganaKanaSegments(text, reading) {
    const textLength = text.length;
    const newSegments = [];
    let start = 0;
    let state = (reading[0] === text[0]);
    for (let i = 1; i < textLength; ++i) {
        const newState = (reading[i] === text[i]);
        if (state === newState) { continue; }
        newSegments.push(createFuriganaSegment(text.substring(start, i), state ? '' : reading.substring(start, i)));
        state = newState;
        start = i;
    }
    newSegments.push(createFuriganaSegment(text.substring(start, textLength), state ? '' : reading.substring(start, textLength)));
    return newSegments;
}

// https://github.com/yomidevs/yomitan/blob/c24d4c9b39ceec1b5fd133df774c41972e9ebbdc/ext/js/language/ja/japanese.js#L182
function segmentizeFurigana(reading, readingNormalized, groups, groupsStart) {
    const groupCount = groups.length - groupsStart;
    if (groupCount <= 0) {
        return reading.length === 0 ? [] : null;
    }
    
    const group = groups[groupsStart];
    const {isKana, text} = group;
    const textLength = text.length;
    if (isKana) {
        const {textNormalized} = group;
        if (textNormalized !== null && readingNormalized.startsWith(textNormalized)) {
            const segments = segmentizeFurigana(
                                                reading.substring(textLength),
                                                readingNormalized.substring(textLength),
                                                groups,
                                                groupsStart + 1,
                                                );
            if (segments !== null) {
                if (reading.startsWith(text)) {
                    segments.unshift(createFuriganaSegment(text, ''));
                } else {
                    segments.unshift(...getFuriganaKanaSegments(text, reading));
                }
                return segments;
            }
        }
        return null;
    } else {
        let result = null;
        for (let i = reading.length; i >= textLength; --i) {
            const segments = segmentizeFurigana(
                                                reading.substring(i),
                                                readingNormalized.substring(i),
                                                groups,
                                                groupsStart + 1,
                                                );
            if (segments !== null) {
                if (result !== null) {
                    // More than one way to segmentize the tail; mark as ambiguous
                    return null;
                }
                const segmentReading = reading.substring(0, i);
                segments.unshift(createFuriganaSegment(text, segmentReading));
                result = segments;
            }
            // There is only one way to segmentize the last non-kana group
            if (groupCount === 1) {
                break;
            }
        }
        return result;
    }
}

function segmentFurigana(expression, reading) {
    if (!reading || reading === expression) {
        return [[expression, '']];
    }
    
    const groups = [];
    const segmentMatches = expression.match(KANJI_SEGMENT_PATTERN) || [];
    for (const text of segmentMatches) {
        const isKana = !KANJI_PATTERN.test(text[0]);
        const textNormalized = isKana ? toHiragana(text) : null;
        groups.push({isKana, text, textNormalized});
    }
    
    const readingNormalized = toHiragana(reading);
    const segments = segmentizeFurigana(reading, readingNormalized, groups, 0);
    
    if (segments !== null) {
        return segments.map(seg => [seg.text, seg.reading]);
    }
    
    return [[expression, reading]];
}

function constructFuriganaPlain(expression, reading) {
    let result = '';
    for (const [text, furigana] of segmentFurigana(expression, reading)) {
        if (furigana) {
            result += `${text}[${furigana}]`;
        } else {
            // space to separate from next furigana segment, not sure if this is the correct solution
            result += `${text} `;
        }
    }
    return result;
}


function applyTableStyles(html) {
    const tableStyle = 'table-layout:auto;border-collapse:collapse;';
    const cellStyle = 'border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;';
    const thStyle = 'font-weight:bold;' + cellStyle;
    
    return html
    .replace(/<table(?=[>\s])/g, `<table style="${tableStyle}"`)
    .replace(/<th(?=[>\s])/g, `<th style="${thStyle}"`)
    .replace(/<td(?=[>\s])/g, `<td style="${cellStyle}"`);
}

// BUG-2825：Yomitan 导出到 Anki 时（anki-template-renderer.js `_getStructuredContentHtml`
// → `_normalizeHtml`）把 structured-content 生成器的 class 按 ext/data/structured-content-style.json
// 换成内联样式再去掉 class（css-style-applier.js `applyClassStyles`），并删掉除 `data-sc*` 以外的
// 全部 data-* 属性。卡片上于是只剩内联样式：
//   * 词典自带 CSS（随卡以 <style> 下发，作用域 `.yomitan-glossary [data-dictionary=…]`）里写给
//     弹窗的 `.gloss-sc-span` / `.gloss-image-container` 之类选择器在卡片上**命中不到**——
//     旺文社把「類語」表头改成绝对定位竖排、明鏡把外字压成 1em 的规则都只在弹窗里生效；
//   * 属性驱动的样式（`[data-vertical-align=middle]` 等）在导出时就落成 `vertical-align:middle`。
// 下表逐条照抄上游该 JSON（yomidevs/yomitan@67db60ddc2，ext/data/structured-content-style.json），
// 不增不删：带伪元素 / `:root[…]` / `:hover` 的条目在导出树上本就命中不到（上游同样靠 try/catch
// 跳过），保留它们是为了让这份表与上游逐字可比对。
const STRUCTURED_CONTENT_EXPORT_STYLE = [
    [['.gloss-image-container'], [['display', 'inline-block'], ['white-space', 'nowrap'], ['max-width', '100%'], ['max-height', '100vh'], ['position', 'relative'], ['vertical-align', 'top'], ['line-height', '0'], ['overflow', 'hidden'], ['font-size', '1px']]],
    [['.gloss-image-link'], [['cursor', 'inherit'], ['display', 'inline-block'], ['position', 'relative'], ['line-height', '1'], ['max-width', '100%'], ['color', 'inherit']]],
    [['.gloss-image-container-overlay'], [['position', 'absolute'], ['left', '0'], ['top', '0'], ['width', '100%'], ['height', '100%'], ['font-size', 'calc(1em * var(--font-size-no-units))'], ['line-height', 'var(--line-height)'], ['display', 'table'], ['table-layout', 'fixed'], ['white-space', 'normal'], ['color', 'var(--text-color-light3)']]],
    [['.gloss-image-link[data-has-image=true][data-image-load-state=load-error] .gloss-image-container-overlay::after'], [['content', "'Image failed to load'"], ['display', 'table-cell'], ['width', '100%'], ['height', '100%'], ['vertical-align', 'middle'], ['text-align', 'center'], ['padding', '0.25em']]],
    [['.gloss-image-background'], [['--image', 'none'], ['position', 'absolute'], ['left', '0'], ['top', '0'], ['width', '100%'], ['height', '100%'], ['-webkit-mask-repeat', 'no-repeat'], ['-webkit-mask-position', 'center center'], ['-webkit-mask-mode', 'alpha'], ['-webkit-mask-size', 'contain'], ['-webkit-mask-image', 'var(--image)'], ['mask-repeat', 'no-repeat'], ['mask-position', 'center center'], ['mask-mode', 'alpha'], ['mask-size', 'contain'], ['mask-image', 'var(--image)'], ['background-color', 'currentColor']]],
    [['.gloss-image'], [['display', 'inline-block'], ['vertical-align', 'top'], ['object-fit', 'contain'], ['border', 'none'], ['outline', 'none']]],
    [['.gloss-image-link[data-has-aspect-ratio=true] .gloss-image'], [['position', 'absolute'], ['left', '0'], ['top', '0'], ['width', '100%'], ['height', '100%']]],
    [['.gloss-image-link[data-image-rendering=pixelated] .gloss-image', '.gloss-image-link[data-image-rendering=pixelated] .gloss-image-background'], [['image-rendering', 'auto'], ['image-rendering', '-moz-crisp-edges'], ['image-rendering', '-webkit-optimize-contrast'], ['image-rendering', 'pixelated'], ['image-rendering', 'crisp-edges']]],
    [['.gloss-image-link[data-image-rendering=crisp-edges] .gloss-image', '.gloss-image-link[data-image-rendering=crisp-edges] .gloss-image-background'], [['image-rendering', 'auto'], ['image-rendering', '-moz-crisp-edges'], ['image-rendering', '-webkit-optimize-contrast'], ['image-rendering', 'crisp-edges']]],
    [[':root[data-browser=firefox] .gloss-image-link[data-image-rendering=crisp-edges] .gloss-image', ':root[data-browser=firefox] .gloss-image-link[data-image-rendering=crisp-edges] .gloss-image-background', ':root[data-browser=firefox-mobile] .gloss-image-link[data-image-rendering=crisp-edges] .gloss-image', ':root[data-browser=firefox-mobile] .gloss-image-link[data-image-rendering=crisp-edges] .gloss-image-background'], [['image-rendering', 'auto']]],
    [['.gloss-image-link[data-has-aspect-ratio=true] .gloss-image-sizer'], [['display', 'inline-block'], ['width', '0'], ['vertical-align', 'top'], ['font-size', '0']]],
    [['.gloss-image-link-text'], [['display', 'none'], ['line-height', 'var(--line-height)']]],
    [['.gloss-image-link-text::before'], [['content', "'['"]]],
    [['.gloss-image-link-text::after'], [['content', "']'"]]],
    [['.gloss-image-description'], [['display', 'block'], ['white-space', 'pre-line']]],
    [['.gloss-image-link[data-appearance=monochrome] .gloss-image'], [['--shadow-settings', '0 0 0.01px var(--text-color)'], ['filter', 'grayscale(1) opacity(0.5) drop-shadow(var(--shadow-settings)) drop-shadow(var(--shadow-settings)) saturate(1000%) brightness(1000%)'], ['opacity', '0']]],
    [['.gloss-image-link[data-size-units=em] .gloss-image-container'], [['font-size', '1em']]],
    [['.gloss-image-link[data-vertical-align=baseline]'], [['vertical-align', 'baseline']]],
    [['.gloss-image-link[data-vertical-align=sub]'], [['vertical-align', 'sub']]],
    [['.gloss-image-link[data-vertical-align=super]'], [['vertical-align', 'super']]],
    [['.gloss-image-link[data-vertical-align=text-top]'], [['vertical-align', 'top']]],
    [['.gloss-image-link[data-vertical-align=text-bottom]'], [['vertical-align', 'bottom']]],
    [['.gloss-image-link[data-vertical-align=middle]'], [['vertical-align', 'middle']]],
    [['.gloss-image-link[data-vertical-align=top]'], [['vertical-align', 'top']]],
    [['.gloss-image-link[data-vertical-align=bottom]'], [['vertical-align', 'bottom']]],
    [['.gloss-image-link[data-collapsed=true]', ':root[data-glossary-layout-mode^=compact] .gloss-image-link[data-collapsible=true]'], [['vertical-align', 'baseline']]],
    [['.gloss-image-link[data-collapsed=true] .gloss-image-container', ':root[data-glossary-layout-mode^=compact] .gloss-image-link[data-collapsible=true] .gloss-image-container'], [['display', 'none'], ['position', 'absolute'], ['left', '0'], ['top', '100%'], ['z-index', '1']]],
    [['.entry:nth-last-of-type(1):not(:nth-of-type(1)) .gloss-image-link[data-collapsed=true] .gloss-image-container', ':root[data-glossary-layout-mode^=compact] .entry:nth-last-of-type(1):not(:nth-of-type(1)) .gloss-image-link[data-collapsible=true] .gloss-image-container', ':root[data-glossary-layout-mode^=compact] .definition-item:nth-last-of-type(1) .gloss-image-link[data-collapsible=true] .gloss-image-container'], [['bottom', '100%'], ['top', 'auto']]],
    [['.gloss-image-link[data-collapsed=true]:hover .gloss-image-container', '.gloss-image-link[data-collapsed=true]:focus .gloss-image-container', ':root[data-glossary-layout-mode^=compact] .gloss-image-link[data-collapsible=true]:hover .gloss-image-container', ':root[data-glossary-layout-mode^=compact] .gloss-image-link[data-collapsible=true]:focus .gloss-image-container'], [['display', 'block']]],
    [['.gloss-image-link[data-collapsed=true] .gloss-image-link-text', ':root[data-glossary-layout-mode^=compact] .gloss-image-link[data-collapsible=true] .gloss-image-link-text'], [['display', 'inline']]],
    [['.gloss-image-link[data-collapsed=true]~.gloss-image-description', ':root[data-glossary-layout-mode^=compact] .gloss-image-description'], [['display', 'inline']]],
    [['.gloss-link-external-icon'], [['display', 'none']]],
    [['.gloss-sc-table-container'], [['display', 'block']]],
    [['.gloss-sc-table'], [['table-layout', 'auto'], ['border-collapse', 'collapse']]],
    [['.gloss-sc-thead', '.gloss-sc-tfoot', '.gloss-sc-th'], [['font-weight', 'bold']]],
    [['.gloss-sc-th', '.gloss-sc-td'], [['border-style', 'solid'], ['padding', '0.25em'], ['vertical-align', 'top'], ['border-width', '1px'], ['border-color', 'currentColor']]],
    [['.gloss-image-link:not([data-appearance=monochrome]) .gloss-image-background'], [['display', 'none']]],
].map(([selectors, styles]) => ({
    selectors: selectors.join(','),
    cssText: styles.map(([property, value]) => `${property}:${value};`).join(''),
}));

// 生成器自己的 class：`structured-content` 与 `gloss-*`。只有它们是上游会内联后剥掉的那一类；
// 本仓自加的 class（`fushi-selection` 高亮、`glossary-list` 等）不属于 structured-content-style.json，
// 原样保留。
function isStructuredContentGeneratorClass(token) {
    return token === 'structured-content' || token.startsWith('gloss-');
}

// 上游 `_structuredContentDatasetKeyIgnorePattern = /^sc([^a-z]|$)/` 的属性名形式：
// dataset 键 `scFoo` / `sc縦中横` 对应属性 `data-sc-foo` / `data-sc縦中横`，留下；其余 data-* 删掉。
const STRUCTURED_CONTENT_KEPT_DATA_ATTRIBUTE = /^data-sc(?:[^a-z]|$)/;

// 按 Yomitan `applyClassStyles` + `_normalizeHtml` 的语义规范化一棵导出的 structured-content 树。
// 两趟：先在 class 还在时算出每个元素命中的规则（`.gloss-image-link[…] .gloss-image` 这类后代
// 选择器要靠祖先的 class 命中），再统一写回内联样式、剥 class、删 data-*。规则样式写在元素已有
// 内联样式**之前**（同上游），所以生成器显式写的内联值照样生效。
function inlineStructuredContentExportStyles(root) {
    const elements = Array.from(root.querySelectorAll('*'));
    const styled = elements.map((element) => {
        const tokens = Array.from(element.classList || []);
        if (!tokens.some(isStructuredContentGeneratorClass)) {
            return null;
        }
        let cssText = '';
        for (const rule of STRUCTURED_CONTENT_EXPORT_STYLE) {
            try {
                if (element.matches(rule.selectors)) {
                    cssText += rule.cssText;
                }
            } catch {
                // 伪元素等选择器在 matches() 上抛 SyntaxError；上游同样跳过。
            }
        }
        return { element, tokens, cssText: cssText + (element.style?.cssText || '') };
    });
    for (const entry of styled) {
        if (!entry) continue;
        const { element, tokens, cssText } = entry;
        const kept = tokens.filter((token) => !isStructuredContentGeneratorClass(token));
        if (kept.length > 0) {
            element.setAttribute('class', kept.join(' '));
        } else {
            element.removeAttribute('class');
        }
        if (cssText.length > 0) {
            element.setAttribute('style', cssText);
        } else {
            element.removeAttribute('style');
        }
    }
    for (const element of elements) {
        for (const attribute of Array.from(element.attributes || [])) {
            if (attribute.name.startsWith('data-') && !STRUCTURED_CONTENT_KEPT_DATA_ATTRIBUTE.test(attribute.name)) {
                element.removeAttribute(attribute.name);
            }
        }
    }
}

// 一条义项导出树的最终序列化。structured-content 走 Yomitan 的规范化（表格样式也在那张表里，
// 再跑 applyTableStyles 会给已带 style 的 <td> 塞第二个 style 属性，浏览器只认第一个，
// 词典自己的单元格样式就丢了）；HTML 型词典（sanitizeHtml 那条路）不是 structured-content，
// 它的 class 是词典 CSS 的命中目标，保持原样。
function serializeExportedGlossary(root, structured) {
    if (!structured) {
        return applyTableStyles(root.innerHTML);
    }
    inlineStructuredContentExportStyles(root);
    return root.innerHTML;
}

// containerFontSize 决定容器 `${usedWidth}em` 的 1em 有多大。Yomitan 导出到 Anki 时把
// ext/data/structured-content-style.json 内联进卡片：`.gloss-image-container{font-size:1px}`，
// 只有 `.gloss-image-link[data-size-units=em] .gloss-image-container` 再覆盖成 `1em`——
// 即非 em 图是 usedWidth 个 px，em 图才是 usedWidth 个卡片字号（用户库里 Yomitan 真卡
// 逐条核对过：明鏡 `font-size:1px;width:150em`，語彙力 `font-size:1px;font-size:1em;
// width:8.57143em`）。
function applyImageStyles(node, imageContainer, aspectRatioSizer, imageBackground, image, filename, appearance, containerFontSize, naturalSized = false) {
    // .gloss-image-link
    node.style.cssText += 'display:inline-block;position:relative;line-height:1;max-width:100%;';
    // .gloss-image-container
    imageContainer.style.cssText += `display:inline-block;white-space:nowrap;max-width:100%;max-height:100vh;position:relative;vertical-align:top;line-height:0;overflow:hidden;font-size:${containerFontSize};`;
    if (naturalSized) {
        // BUG-1676：词典没声明尺寸时，<img> 自己就是布局盒（容器 width:auto）。此时
        // 绝对定位的 img 会把容器塌成 0×0（sizer 也已关掉），整张图消失，所以这两条
        // 必须成对切换，不能只改容器宽度。
        aspectRatioSizer.style.cssText += 'display:none;';
        image.style.cssText += 'display:inline-block;vertical-align:top;object-fit:contain;border:none;outline:none;position:static;width:auto;height:auto;max-width:100%;';
    } else {
        // .gloss-image-link[data-has-aspect-ratio=true] .gloss-image-sizer
        aspectRatioSizer.style.cssText += 'display:inline-block;width:0;vertical-align:top;font-size:0;';
        // .gloss-image-link[data-has-aspect-ratio=true] .gloss-image
        image.style.cssText += 'display:inline-block;vertical-align:top;object-fit:contain;border:none;outline:none;position:absolute;left:0;top:0;width:100%;height:100%;';
    }
    // .gloss-image-background, set image url directly
    if (appearance === 'monochrome') {
        imageBackground.style.cssText += `--image:url("${filename}");position:absolute;left:0;top:0;width:100%;height:100%;-webkit-mask-repeat:no-repeat;-webkit-mask-position:center center;-webkit-mask-mode:alpha;-webkit-mask-size:contain;-webkit-mask-image:var(--image);mask-repeat:no-repeat;mask-position:center center;mask-mode:alpha;mask-size:contain;mask-image:var(--image);background-color:currentColor;`;
        image.style.opacity = '0';
    }
}

function getMediaFilename(dictionary, path) {
    // BUG-902：制卡登记的 path 必须与显示路径一样先归一化（trim / \\→/ / 去开头
    // ./ 或 /）。否则 writeDictionaryMediaCache 用生 path 引 FushiDicts.getMediaFile
    // 会 miss（path 带开头 ./ 或 / 的词典），字节不落盘 → 两个 Anki repo 读不到缓存
    // → 卡片里 <img src="fushi_dict_N.ext"> 占位符不被替换成真实文件名，留成坏图。
    // 显示路径（rewriteDictionaryMediaPath）早已归一化，故弹窗里图仍看得见，只有制卡
    // 掉图——这正是 BUG-902 的病症（外字/内容图混排时，脏 path 的词典排在后面就末尾掉图）。
    // 归一化后 payload.path 干净，writer 与三个 Anki repo（AnkiConnect/AnkiDroid/
    // AnkiMobile）都按同一干净 path 的 sha1 命名缓存文件，契约天然一致。
    const normalizedPath = normalizeDictMediaPath(path);
    const key = `${dictionary}\n${normalizedPath}`;
    if (!currentDictionaryMedia.has(key)) {
        const extension = normalizedPath.split('.').pop();
        currentDictionaryMedia.set(key, {
            dictionary,
            path: normalizedPath,
            filename: `fushi_dict_${currentDictionaryMedia.size}.${extension}`,
        });
    }
    return currentDictionaryMedia.get(key).filename;
}

// BUG-435 / BUG-478 / BUG-520 家族根因：词典 structured-content 节点自带的
// inline float / position:absolute|fixed|sticky 会把文本节点推出行内流（明鏡
// 补足◆行开引号被推到行右上角）。上游 Yomitan 按 schema 白名单下发样式，这
// 两族属性从不落地；这里在源头丢弃，而不是事后用一刀切 CSS 兜底——BUG-520
// 就是那种兜底的代价：display:inline 打断了所有词典靠 div block 布局做的分行。
// position:relative（及其 top/left 偏移）不脱离文档流，词典靠它做合法的字形
// 微调，保留。
function isFlowEscapingStructuredContentStyle(property, value) {
    if (property === 'float' || property === 'cssFloat') {
        return true;
    }
    if (property === 'position') {
        return /^(absolute|fixed|sticky)$/i.test(String(value).trim());
    }
    return false;
}

// 词典给行内节点加 white-space:nowrap，本意是「这组词别拆开」（日本語シソーラス 的
// `肝所　0412.05 ≪勘所（意味）≫` 一整组就是一个 nowrap span）。但 nowrap 让
// `.glossary-group` 的 overflow-wrap:anywhere（BUG-1827）失效，组宽超过卡片时整组
// 画到卡外。改写成原子 inline-block + max-width:100%：放得下的整组换到下一行（与
// nowrap 同效），比一整行还宽时才在组内按父级的 white-space 折行。只动行内节点；
// 词典显式给了 display 的、块级标签的 nowrap 照原样。
function isInlineStructuredContentElement(element) {
    const tag = element.tagName;
    return tag === 'SPAN' || tag === 'A';
}

const SC_TABLE_CELL_TAGS = new Set([
    'TABLE', 'THEAD', 'TBODY', 'TFOOT', 'TR', 'TD', 'TH', 'COL', 'COLGROUP', 'CAPTION',
]);
const SC_BLOCK_CONTAINER_TAGS = new Set([
    'DIV', 'P', 'UL', 'OL', 'LI', 'BLOCKQUOTE', 'SECTION', 'ARTICLE', 'HEADER', 'FOOTER',
    'MAIN', 'ASIDE', 'DETAILS', 'SUMMARY', 'DL', 'DT', 'DD', 'FIGURE', 'FIGCAPTION',
]);

function setStructuredContentElementStyle(element, style) {
    for (const [property, value] of Object.entries(style)) {
        if (isFlowEscapingStructuredContentStyle(property, value)) {
            continue;
        }
        // BUG-3765：background-image 之类的 url() 会让每次查词都请求外部地址。
        if (!isSafeStructuredContentStyleValue(value)) {
            continue;
        }
        if ((property === 'marginTop' || property === 'marginLeft' || property === 'marginRight' || property === 'marginBottom') && typeof value === 'number') {
            element.style[property] = `${value}em`;
        } else {
            element.style[property] = value;
        }
    }
    if (style.whiteSpace === 'nowrap' && style.display === undefined && isInlineStructuredContentElement(element)) {
        element.style.whiteSpace = '';
        element.style.display = 'inline-block';
        element.style.maxWidth = '100%';
    }
    const tag = element.tagName;
    if (!SC_TABLE_CELL_TAGS.has(tag) && SC_BLOCK_CONTAINER_TAGS.has(tag)) {
        if (style.width !== undefined && style.maxWidth === undefined) {
            element.style.maxWidth = '100%';
            if (style.boxSizing === undefined) element.style.boxSizing = 'border-box';
        }
        if (style.minWidth !== undefined) {
            const rawMinW = String(style.minWidth).trim();
            if (rawMinW && rawMinW !== '0' && rawMinW !== 'auto' && rawMinW !== 'none' && !/^min\(/i.test(rawMinW)) {
                element.style.minWidth = `min(100%, ${rawMinW})`;
            }
            if (style.maxWidth === undefined) element.style.maxWidth = '100%';
        }
        if (style.whiteSpace === 'nowrap' &&
            style.overflowX !== 'auto' && style.overflowX !== 'scroll' &&
            style.overflow !== 'auto' && style.overflow !== 'scroll') {
            if (style.maxWidth === undefined) element.style.maxWidth = '100%';
            element.style.overflowX = 'auto';
        }
    }
}

function hasMismatchedNaturalAspectRatio(img, invAspectRatio) {
    if (img.naturalWidth <= 0 || img.naturalHeight <= 0 || invAspectRatio <= 0) {
        return false;
    }
    const naturalInvAspectRatio = img.naturalHeight / img.naturalWidth;
    return Math.abs(Math.log(naturalInvAspectRatio / invAspectRatio)) > Math.log(1.5);
}

function closeImageLightbox() {
    __fushiRootNode().querySelector('.dict-image-lightbox')?.remove();
}

function openImageLightbox(imageUrl, alt) {
    closeImageLightbox();
    const overlay = document.createElement('div');
    overlay.className = 'dict-image-lightbox';
    overlay.setAttribute('role', 'button');
    overlay.setAttribute('aria-label', 'Close image preview');

    const image = document.createElement('img');
    image.className = 'dict-image-lightbox-image';
    image.src = imageUrl;
    image.alt = alt || '';
    overlay.appendChild(image);

    // 点灯箱任何位置（含图片本身）都关闭：放大图 max-width/height:100% 几乎铺满
    // 视口，用户必然点图片关闭。早先给图片 stopPropagation 拦掉了遮罩的关闭，导致
    // 只有四周 16px 边距能关＝「关不掉」（BUG-107）。预览无任何图内交互，故让整个
    // 灯箱统一 tap-to-close。
    overlay.addEventListener('click', () => closeImageLightbox());

    // BUG-2734：灯箱是 fixed inset:0，铺的是整个布局视口；外壳被收矮时视口下半截被裁掉，
    // 居中的图只露上半截。收到可见高度内（style 是 layout px，要除以内容 zoom）。
    const visibleHeight = __fushiVisibleViewportHeight();
    if (visibleHeight > 0 && visibleHeight < (window.innerHeight || 0)) {
        overlay.style.bottom = 'auto';
        overlay.style.height = (visibleHeight / __fushiPopupContentZoom()) + 'px';
    }

    __fushiOverlayParent().appendChild(overlay);
}

// TODO-859 症状B：图片预览的 click 监听挂在外层 .gloss-image-link 容器上，但
// .gloss-image-container 被 popup.css 的 `min-width:min(100%,200px)` 撑到 >=200px，
// 横向溢出盖住相邻正文。点正文却命中这个隐形大盒 → 触发全屏黑色灯箱遮罩（误触）。
// 修法：保留外层 click 监听（不动 CSS 布局，避免 TODO-350 Sanseido em-accent 回归），
// 但用 getBoundingClientRect 把命中收敛到真正渲染的图片像素（img.gloss-image 或
// canvas）。点击点不在图片像素矩形内 = 落在容器留白上 = 不开灯箱（让事件继续冒泡，由
// 上面的 tapOutside 正文判定接手）。命中图片像素才 preventDefault + 开灯箱。
function pointHitsRenderedImagePixels(node, clientX, clientY) {
    // 真正画出像素的元素：渲染到 canvas 的走 canvas，否则是 <img class="gloss-image">。
    const pixelEl = (typeof node.querySelector === 'function')
        ? (node.querySelector('img.gloss-image') || node.querySelector('canvas'))
        : null;
    if (!pixelEl || typeof pixelEl.getBoundingClientRect !== 'function') {
        // 无法测量真实像素矩形时退回旧行为（整盒可点），不让预览功能失效。
        return true;
    }
    const rect = pixelEl.getBoundingClientRect();
    if (!rect || (rect.width <= 0 && rect.height <= 0)) {
        return true;
    }
    return clientX >= rect.left && clientX <= rect.right
        && clientY >= rect.top && clientY <= rect.bottom;
}

function enableDefinitionImagePreview(node, imageUrl, alt) {
    node.addEventListener('click', (event) => {
        if (!pointHitsRenderedImagePixels(node, event.clientX, event.clientY)) {
            // 点在容器留白（被 min-width 撑出的横向溢出区）上：不拦截，让外层 click
            // 处理器按正文/背景判定决定选词还是关后代，避免误触全屏黑遮罩。
            return;
        }
        event.preventDefault();
        event.stopPropagation();
        openImageLightbox(imageUrl, alt);
    });
}

// BUG-1666: exported glossary HTML used to keep the dictionary's raw
// cross-reference anchors (`entry://词` / relative hrefs). Anki desktop and
// AnkiDroid render cards in a WebView whose base URL is their local media
// server (http://127.0.0.1:<random port>), so tapping such a link on a card
// navigated to a dead localhost page. Inside the popup these clicks are
// intercepted and re-looked-up (handleGlossaryAnchorClick, BUG-767: by the
// entry:// key, BUG-6136, else by the visible headword); a card has no
// interceptor, so bake the same semantic into the exported bytes: internal
// cross references become fushi://lookup?word=<key or visible text> deep links (Android :popup dict window /
// Windows single-instance handoff open them as a lookup), real external
// http(s) links are kept, `#` fragments stay (they never leave the card), and
// dictionary media anchors (sound:// etc., whose bytes are not exported) lose
// their href instead of pointing nowhere.
function rewriteExportedGlossaryAnchors(root) {
    root.querySelectorAll('a[href]').forEach((anchor) => {
        // BUG-2825：词典图片的外层 <a> 的 href 是随卡导出的媒体文件名（Yomitan 同形），
        // 不是词条交叉引用，不能改写成 fushi://lookup，更不能因「没有可见文本」被删掉。
        if (anchor.classList?.contains('gloss-image-link')) {
            return;
        }
        const href = (anchor.getAttribute('href') || '').trim();
        if (/^https?:\/\//i.test(href) || href.startsWith('#')) {
            return;
        }
        // entry://<键> / bword://<键> 按键深链（BUG-6136，与 handleGlossaryAnchorClick 同一口径）；
        // 其余内部链接的词头只取基字：textContent 会把 <rt> 振假名拼进去（「歯が立たない」→
        // 「歯はが立たたない」，BUG-2456）。
        const target = dictEntryLinkTarget(href);
        const word = /^(?:sound|image|dictmedia):/i.test(href)
            ? ''
            : target ? target.key : linkVisibleBaseText(anchor);
        if (!word) {
            anchor.removeAttribute('href');
            return;
        }
        anchor.setAttribute('href', `fushi://lookup?word=${encodeURIComponent(word)}`);
    });
}

// ---------------------------------------------------------------------------
// 选中制卡高亮（选中的释义段落在导出的卡片释义里被 <mark> 标出）
//
// 数据结构是这件事的全部难点。制卡导出的释义 HTML **不是**屏幕上那棵 DOM 的克隆：
// constructGlossaryHtml / constructSingleGlossaryHtml 从 entry.glossaries 的原始
// content 重新渲染到临时 div（exporting=true）。所以「用户选中了屏幕上这一段」这个
// 事实，必须表达成一个能在两棵树之间通用的坐标，才可能落到卡片上。
//
// 选的坐标是 `(glossaryIndex, start, end)`——原始 entry.glossaries 下标 + 该义项
// **文本流**内的字符区间：
//   * glossaryIndex 是原始下标而非分组序号，因为分组 / 隐藏词典过滤 / 重定向过滤
//     都会打乱顺序并留下空洞（createGlossarySectionWrapper）。
//   * 字符区间而非节点路径，因为两棵树的**结构**并不保证同构（exporting 分支换
//     元素、HTML 型词典内容屏幕走 rewriteDictLinks 而导出走 sanitizeHtml），但
//     两边跑的是同一个 renderStructuredContent，**文本流是一致的**：exporting 只
//     影响图片，language 只影响 lang 属性。
//
// 唯一的文本流缺口是图片：导出端在不嵌媒体时会把 alt 写成可见文本
// （createDefinitionImage 的 `image.textContent = alt`），屏幕端只有 <img>/<canvas>
// 不产文本。故两侧一律跳过 .gloss-image-link 子树，让文本流严格对齐——这是谓词
// 层面的统一，不是给导出端打的补丁。
//
// 即便如此仍留一道校验：落 mark 之前比对导出树上该区间的文本是否与选中文本逐字
// 相等，不等就整段放弃高亮。宁可不标，绝不标错位置。
const GLOSSARY_SELECTION_MARK_CLASS = 'fushi-selection';
// 出厂默认色写成 inline style 是**有意的**：卡片可能是任意笔记类型，不能依赖 Lapis
// 的 CSS 存在。半透明琥珀在明/暗两种卡背景上都保持文字对比度；color: inherit 必须
// 显式写，否则 <mark> 的浏览器默认前景色在暗色卡上是黑字。用户想改颜色走 Lapis 可视化
// 样式编辑器，那套声明全部带 !important（lapis_styling.dart），天然压过 inline style。
const GLOSSARY_SELECTION_MARK_STYLE =
    'background-color: rgba(255, 213, 79, 0.35); color: inherit; border-radius: 2px;';

let lastSelectionSpans = [];

// 选区快照：文本与位置必须在**同一时刻**取，否则两者可能描述不同的选区。
// 时机与原来一致（pointerdown / touchstart，document 的 click 处理器清掉选区之前）。
function snapshotSelection() {
    const sel = __fushiSel();
    lastSelection = sel?.toString() || '';
    lastSelectionSpans = lastSelection ? collectGlossarySelectionSpans() : [];
    lastSelectionHtml = lastSelection ? snapshotSelectionHtml(sel) : '';
}

function clearSelectionSnapshot() {
    lastSelection = '';
    lastSelectionSpans = [];
    lastSelectionHtml = '';
}

// ---------------------------------------------------------------------------
// {popup-selection-html}（反馈 aBgKMjhfut / BUG-4049 方案 B）
//
// {popup-selection-text} 是 Selection.toString() 的纯文本，与 Yomitan 同名占位符同义，
// 不动。这里是它的「保留样式」版：同一时刻、同一个 Selection 的 Range.cloneContents()，
// 即屏幕上那棵 DOM 的选中片段——词典 structured-content 的 inline style、class、
// data-sc-* 都在，再配上所属词典的 scoped CSS（与 {glossary} 同一个 constructDictCss
// 作用域 `.yomitan-glossary [data-dictionary=…]`），卡片上就是弹窗里看到的样子。
//
// 屏幕 DOM 不是导出 DOM：它带弹窗自己的交互件（按钮、音频、本地图片地址、
// fushi:// 查词链接、坐标锚点 data-fushi-*），这些进卡要么失效要么是垃圾，
// 所以序列化前过一遍专用净化（sanitizeSelectionHtmlTree），而不是原样塞进字段。
// 图片整段去掉：屏幕上的 <img> 指向弹窗本地资源，Anki 里解析不到；要带图的释义
// 走 {glossary} / {selected-glossary}（导出管线会把媒体随卡下发）。
let lastSelectionHtml = '';

// 屏幕选区里不该进卡的元素：能执行 / 嵌入 / 发请求的（同 DICT_HTML_BLOCKED_SELECTOR），
// 弹窗样式表（屏幕上每本词典一份 <style>，进卡后由下面重新生成作用域版），
// 表单与媒体控件，以及引用弹窗本地资源的图片。
const SELECTION_HTML_DROPPED_SELECTOR = [
    'style', 'link', 'img', 'picture', 'source', 'video', 'audio', 'canvas', 'track',
    'button', 'input', 'select', 'option', 'textarea', 'label', 'dialog',
    '.gloss-image-link', '[hidden]',
    // 内容内搜索开着时插进正文的折叠提示行（只看命中模式），不是词典内容。
    '.fushi-find-fold',
].join(',');

// 屏幕 DOM 上的属性：只留描述外观的（class / style / lang / dir / data-sc-* 等词典
// CSS 选择器要用的），去掉交互与弹窗内部状态。href 一律去：屏幕链接是 fushi://
// 查词或宿主拦截的 openLink，在 Anki 里点了要么无效要么跳出卡片。
function sanitizeSelectionElementAttributes(element) {
    for (const attr of [...element.attributes]) {
        const name = attr.name.toLowerCase();
        if (name.startsWith('on') || name.startsWith('data-fushi') ||
            name === 'id' || name === 'href' || name === 'xlink:href' || name === 'srcdoc' ||
            name === 'tabindex' || name === 'contenteditable' || name === 'draggable' ||
            name === 'formaction' || name === 'action' || name === 'http-equiv' ||
            name === 'target' || name === 'rel' || DICT_AUTO_FETCH_ATTRS.has(name)) {
            element.removeAttribute(attr.name);
            continue;
        }
        // 与 sanitizeDictElementAttributes 同一判据：外链 url() 置空，能执行的写法整条去掉，
        // 其余（字号、颜色、边距这些就是要保留的样式）原样留下。
        if (name === 'style') {
            const stripped = stripDictCssRemoteRefs(attr.value);
            if (/expression\s*\(|javascript:/i.test(stripped)) {
                element.removeAttribute(attr.name);
            } else if (stripped !== attr.value) {
                element.setAttribute(attr.name, stripped);
            }
        }
    }
}

function sanitizeSelectionHtmlTree(root) {
    root.querySelectorAll(`${DICT_HTML_BLOCKED_SELECTOR},${SELECTION_HTML_DROPPED_SELECTOR}`)
        .forEach(node => node.remove());
    // 内容内搜索在 user-select:none 文字上的高亮退路（<mark class="fushi-find-mark">）：
    // 拆回纯文字，搜索高亮不跟着选区进卡片。
    root.querySelectorAll('.fushi-find-mark').forEach(node => {
        const parent = node.parentNode;
        if (!parent) return;
        while (node.firstChild) parent.insertBefore(node.firstChild, node);
        node.remove();
    });
    root.querySelectorAll('*').forEach(sanitizeSelectionElementAttributes);
}

// 一个 Range 的选中片段所属的词典：公共祖先最近的 [data-dictionary] 容器。
// 选区跨多本词典时公共祖先在词典容器之上，片段里自带各自的 [data-dictionary] 子树，
// 这里返回空串、不再外包一层。
function selectionRangeDictionary(range) {
    let anchor = range.commonAncestorContainer;
    if (anchor && anchor.nodeType !== 1) anchor = anchor.parentElement || anchor.parentNode;
    const host = anchor && typeof anchor.closest === 'function'
        ? anchor.closest('[data-dictionary]')
        : null;
    return host ? (host.getAttribute('data-dictionary') || '') : '';
}

function snapshotSelectionHtml(sel) {
    if (!sel || !sel.rangeCount || sel.isCollapsed) return '';
    const parts = [];
    for (let i = 0; i < sel.rangeCount; i++) {
        const range = sel.getRangeAt(i);
        if (!range || range.collapsed) continue;
        parts.push({ fragment: range.cloneContents(), dictName: selectionRangeDictionary(range) });
    }
    return serializeSelectionHtml(parts);
}

// parts: [{ fragment: DocumentFragment, dictName: string }]
function serializeSelectionHtml(parts) {
    if (!parts || !parts.length) return '';
    const body = document.createElement('div');
    for (const part of parts) {
        const wrapper = document.createElement('div');
        if (part.dictName) wrapper.setAttribute('data-dictionary', part.dictName);
        wrapper.appendChild(part.fragment);
        body.appendChild(wrapper);
    }
    sanitizeSelectionHtmlTree(body);
    if (!(body.textContent || '').trim()) return '';

    const dictNames = [];
    body.querySelectorAll('[data-dictionary]').forEach(node => {
        const name = node.getAttribute('data-dictionary');
        if (name && !dictNames.includes(name)) dictNames.push(name);
    });
    let styles = '';
    for (const dictName of dictNames) {
        styles += exportedDictStyleTag(dictName, window.dictionaryStyles?.[dictName]);
    }
    return `<div style="text-align: left;" class="yomitan-glossary fushi-popup-selection">${body.innerHTML}${styles}</div>`;
}

// 屏幕侧释义容器的坐标锚点。两侧共享 entry.glossaries 原始下标。
function tagGlossaryContent(element, entryIdx, glossaryIndex) {
    if (!element || typeof glossaryIndex !== 'number') return;
    element.dataset.fushiEntry = String(entryIdx);
    element.dataset.fushiGloss = String(glossaryIndex);
}

function createGlossaryTextWalker(root) {
    return document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
        acceptNode(node) {
            return node.parentElement?.closest('.gloss-image-link')
                ? NodeFilter.FILTER_REJECT
                : NodeFilter.FILTER_ACCEPT;
        }
    });
}

function glossaryTextFlow(root) {
    const walker = createGlossaryTextWalker(root);
    let text = '';
    let node;
    while ((node = walker.nextNode())) {
        text += node.nodeValue;
    }
    return text;
}

// (node, nodeOffset) 这个 DOM 点在 root 文本流中的字符偏移。落在被跳过的子树里
// （只可能是图片 alt）时返回该子树之前的偏移，不会错位到别处。
function glossaryTextOffsetAt(root, node, nodeOffset) {
    const probe = document.createRange();
    try {
        probe.setStart(node, nodeOffset);
        probe.setEnd(node, nodeOffset);
    } catch {
        return 0;
    }
    const walker = createGlossaryTextWalker(root);
    let count = 0;
    let cur;
    while ((cur = walker.nextNode())) {
        const len = cur.nodeValue.length;
        let cmp;
        try {
            cmp = probe.comparePoint(cur, len);
        } catch {
            return count;
        }
        if (cmp === -1) {
            // 该文本节点整体排在探针之前。
            count += len;
            continue;
        }
        if (cur === node) return count + nodeOffset;
        // 探针停在这个文本节点之前的某个元素边界上。
        return count;
    }
    return count;
}

// 把当前选区切成「每个释义容器一段」的字符区间。跨义项拖选自然产出多段，
// 落在释义外（词头 / 标签 / 例句以外的装饰）的部分不产出任何段。
function collectGlossarySelectionSpans() {
    const sel = __fushiSel();
    if (!sel || !sel.rangeCount || sel.isCollapsed) return [];
    const scope = window.__fushiRoot || document;
    const hosts = [...scope.querySelectorAll('[data-fushi-gloss]')];
    if (!hosts.length) return [];

    const spans = [];
    for (let i = 0; i < sel.rangeCount; i++) {
        const range = sel.getRangeAt(i);
        if (range.collapsed) continue;
        for (const host of hosts) {
            let intersects;
            try {
                intersects = range.intersectsNode(host);
            } catch {
                intersects = false;
            }
            if (!intersects) continue;

            const hostRange = document.createRange();
            hostRange.selectNodeContents(host);
            const flow = glossaryTextFlow(host);
            let start;
            let end;
            try {
                start = range.compareBoundaryPoints(Range.START_TO_START, hostRange) <= 0
                    ? 0
                    : glossaryTextOffsetAt(host, range.startContainer, range.startOffset);
                end = range.compareBoundaryPoints(Range.END_TO_END, hostRange) >= 0
                    ? flow.length
                    : glossaryTextOffsetAt(host, range.endContainer, range.endOffset);
            } catch {
                continue;
            }
            start = Math.max(0, Math.min(start, flow.length));
            end = Math.max(0, Math.min(end, flow.length));
            if (end <= start) continue;
            if (!flow.slice(start, end).trim()) continue;

            spans.push({
                entry: Number.parseInt(host.dataset.fushiEntry, 10) || 0,
                gloss: Number.parseInt(host.dataset.fushiGloss, 10),
                start,
                end,
                text: flow.slice(start, end)
            });
        }
    }
    return spans;
}

// 在多个文本节点上按字符区间包成 <mark>（制卡选区高亮与内容内搜索回退共用）。
// 节点表先按文本节点归组，同一文本节点内的多个片段按 start 升序排序后**从后往前**
// splitText——每次 splitText 都会截短当前节点，先切后面的片段绝不会让前面片段的
// 偏移越界（BUG-6257）。
// piecesByNode: Map<Text, Array<{ start: number, end: number, onWrap?: (mark: Element) => void }>>
function __fushiWrapTextNodePieces(piecesByNode, makeMark) {
    let wrapped = 0;
    for (const [node, list] of piecesByNode) {
        if (!node || typeof node.splitText !== 'function' || !node.parentNode) continue;
        const sorted = list
            .filter((p) => p && p.end > p.start)
            .sort((a, b) => a.start - b.start || a.end - b.end);
        for (let i = sorted.length - 1; i >= 0; i--) {
            const piece = sorted[i];
            let target = node;
            const len = target.nodeValue ? target.nodeValue.length : 0;
            const from = Math.max(0, Math.min(piece.start, len));
            const to = Math.max(from, Math.min(piece.end, len));
            if (to <= from || !target.parentNode) continue;
            if (to < len) target.splitText(to);
            if (from > 0) target = target.splitText(from);
            const parent = target.parentNode;
            if (!parent) continue;
            const mark = makeMark(piece);
            parent.insertBefore(mark, target);
            mark.appendChild(target);
            if (typeof piece.onWrap === 'function') piece.onWrap(mark);
            wrapped++;
        }
    }
    return wrapped;
}

// 在导出树上按字符区间落 <mark>。校验不过就整棵树放弃高亮（返回 false），
// 绝不落在错误的位置上。
function applyGlossarySelectionHighlight(root, spans) {
    if (!spans.length) return false;
    const nodes = [];
    const walker = createGlossaryTextWalker(root);
    let offset = 0;
    let cur;
    while ((cur = walker.nextNode())) {
        const len = cur.nodeValue.length;
        nodes.push({ node: cur, start: offset, end: offset + len });
        offset += len;
    }
    if (!nodes.length) return false;

    const flow = nodes.map(n => n.node.nodeValue).join('');
    const usable = spans.filter(span => flow.slice(span.start, span.end) === span.text);
    if (!usable.length) return false;

    const piecesByNode = new Map();
    for (let i = nodes.length - 1; i >= 0; i--) {
        const entry = nodes[i];
        const pieces = [];
        for (const span of usable) {
            const from = Math.max(span.start, entry.start);
            const to = Math.min(span.end, entry.end);
            if (to > from) pieces.push({ start: from - entry.start, end: to - entry.start });
        }
        if (pieces.length) piecesByNode.set(entry.node, pieces);
    }
    return __fushiWrapTextNodePieces(piecesByNode, () => {
        const mark = document.createElement('mark');
        mark.className = GLOSSARY_SELECTION_MARK_CLASS;
        mark.setAttribute('style', GLOSSARY_SELECTION_MARK_STYLE);
        return mark;
    }) > 0;
}

// 制卡时取用：只认属于当前词条、且落在这一条义项里的选区段。
function selectionSpansFor(spans, entryIndex, glossaryIndex) {
    return spans.filter(
        span => span.entry === entryIndex && span.gloss === glossaryIndex);
}

// 本轮 buildMinePayload 期间实际落下的高亮数（与 currentDictionaryMedia 同款：
// 由 buildMinePayload 开启和关闭，不跨制卡存活）。
let currentSelectionHighlights = 0;

function highlightExportedGlossary(root, selectionSpans, entryIndex, glossaryIndex) {
    const spans = selectionSpansFor(selectionSpans, entryIndex, glossaryIndex);
    if (!spans.length) return;
    if (applyGlossarySelectionHighlight(root, spans)) {
        currentSelectionHighlights++;
    }
}

// the following two should roughly match the glossary format of yomitan and keep compatibility with notetypes like lapis
// 23.01.2026: this still has some differences
// 24.01.2026: should be a bit closer now
// 25.01.2026: fixed jmdict
// 19.02.2026: fixed jmdict legacy
// 24.03.2026: fixed compact glossaries for jmdict legacy
function constructSingleGlossaryHtml(entryIndex) {
    return constructGlossaryFields(entryIndex).singleGlossaries;
}

function constructGlossaryHtml(entryIndex) {
    return constructGlossaryFields(entryIndex).glossary;
}

// Serialize each definition once. Keep the old per-field POS label boundaries.
// [frozen]（freezeMineInputs）：制卡组包用点「+」那一刻的词条与选区，不按下标回读页面——
// 组包途中换了词，同一个下标已经是别的词。
function constructGlossaryFields(entryIndex, frozen) {
    const entry = frozen ? frozen.entry : window.lookupEntries?.[entryIndex];
    if (!entry) {
        return {glossary: null, singleGlossaries: {}};
    }
    const selectionSpans = frozen ? frozen.selectionSpans : lastSelectionSpans;
    const glossaries = {};
    
    let glossaryItems = '';
    const styles = Object.create(null);
    let combinedPrevTags = null;
    let lastDict = null;
    let currentGlossary = '';
    let prevTags = null;
    const flush = () => {
        if (!lastDict) {
            return;
        }
        
        let html = `<div style="text-align: left;" class="yomitan-glossary"><ol>${currentGlossary}</ol>`;
        const css = window.dictionaryStyles?.[lastDict];
        if (css) html += (styles[lastDict] ??= exportedDictStyleTag(lastDict, css));
        html += `</div>`;
        
        glossaries[lastDict] = html;
        currentGlossary = '';
    };
    
    // 词典可见性不在这里过滤：window.lookupEntries 进 JS 之前，宿主已经按当前词典
    // 选择把关掉的词典摘掉了（Dart 侧唯一的执行点），这里拿到的就是该显示 / 该制卡的。
    entry.glossaries.forEach((g, glossaryIndex) => {
        if (isRedirectGlossary(g)) return;
        const dictName = g.dictionary;
        const dictChanged = lastDict !== dictName;
        if (dictChanged) {
            flush();
            lastDict = dictName;
            prevTags = null;
        }

        const tempDiv = document.createElement('div');
        let structured = true;
        if (typeof g.content === 'string') {
            try {
                renderStructuredContent(tempDiv, JSON.parse(g.content), dictionaryLanguageOf(dictName), dictName, true);
            } catch {
                if (/<[a-z][\s\S]*>/i.test(g.content)) {
                    tempDiv.replaceChildren(sanitizeHtmlFragment(g.content));
                    structured = false;
                } else {
                    renderStructuredContent(tempDiv, g.content, dictionaryLanguageOf(dictName), dictName, true);
                }
            }
        } else {
            renderStructuredContent(tempDiv, g.content, dictionaryLanguageOf(dictName), dictName, true);
        }

        const parsedTags = parseTags(g.definitionTags).filter(tag => !NUMERIC_TAG.test(tag));
        const posTags = [...new Set(parsedTags.filter(isPartOfSpeech))].sort();
        const currentTags = JSON.stringify(posTags);
        const filteredTags = parsedTags.filter(tag => !isPartOfSpeech(tag) || !(prevTags !== null && prevTags === currentTags));
        const tags = filteredTags.length > 0 ? filteredTags.join(', ') : '';
        rewriteExportedGlossaryAnchors(tempDiv);
        highlightExportedGlossary(tempDiv, selectionSpans, entryIndex, glossaryIndex);
        const content = serializeExportedGlossary(tempDiv, structured);
        let label = '';
        /* 词典改名（v95）刻意**不**翻这里：本行进的是导出到 Anki 的卡片正文。
           卡片是历史存档，改名不回溯——翻了之后同一个牌组里旧卡显示真名、新卡
           显示新名，比统一显示真名更难认。同一段 HTML 里的 data-dictionary
           属性也必须是真名（Lapis 模板 CSS 靠它命中），文本与属性不一致会让
           排查变难。
           上游 Yomitan 同位置放的是 dictionaryAlias，所以「跟着改名走」是个
           合理的反向选择；要改就只翻这一行的 label 文本，别碰下面的属性。 */
        if (dictChanged) {
            label = tags ? `(${tags}, ${dictName})` : `(${dictName})`;
        } else {
            label = tags ? `(${tags})` : '';
        }
        currentGlossary += `<li data-dictionary="${dictName}"><i>${label}</i> <span>${content}</span></li>`
        // Combined output suppresses repeated POS even across dictionary boundaries.
        if (dictChanged && combinedPrevTags === currentTags) {
            const other = parsedTags.filter(tag => !isPartOfSpeech(tag)).join(', ');
            label = other ? `(${other}, ${dictName})` : `(${dictName})`;
        }
        glossaryItems += `<li data-dictionary="${dictName}"><i>${label}</i> <span>${content}</span></li>`;
        combinedPrevTags = currentTags;
        prevTags = currentTags;
    });
    
    flush();
    let result = '<div style="text-align: left;" class="yomitan-glossary"><ol>';
    result += glossaryItems;
    result += '</ol>';
    
    for (const css of Object.values(styles)) {
        result += css;
    }
    result += '</div>';
    return {glossary: result, singleGlossaries: glossaries};
}

// 导出卡片里一本词典的 <style>：词典 CSS 去外链后收进 `.yomitan-glossary [data-dictionary=…]`
// 作用域。{glossary} / {single-glossary-*} / {popup-selection-html} 三处共用，保证同一本词典
// 在不同字段里是同一份样式。没有 CSS 时返回空串。
function exportedDictStyleTag(dictName, css) {
    if (!css) return '';
    const scopedCss = constructDictCss(stripDictCssRemoteRefs(css), dictName, `.yomitan-glossary [data-dictionary="${dictName}"]`);
    // BUG-3762：拼进卡片 HTML 的是字符串，词典 CSS 里的 `</style>` 会闭合标签、
    // 把后面的内容当 HTML（含脚本）写进用户的 Anki 卡片。
    const formatted = scopedCss
    .replace(/<\/style/gi, '<\\/style')
    .replace(/\s+/g, ' ')
    .replace(/\s*\{\s*/g, ' { ')
    .replace(/\s*\}\s*/g, ' }\n')
    .replace(/;\s*/g, '; ')
    .trim();
    return `<style>${formatted}</style>`;
}

function constructFrequencyHtml(frequencies) {
    if (!frequencies || frequencies.length === 0) {
        return '';
    }
    
    let result = '<ul style="text-align: left;">';
    frequencies.forEach(freqGroup => {
        if (!freqGroup?.frequencies?.length) {
            return;
        }
        const dictName = freqGroup.dictionary || '';
        freqGroup.frequencies.forEach(freq => {
            result += `<li>${dictName}: ${freq.displayValue || freq.value}</li>`;
        });
    });
    result += '</ul>';
    return result;
}

function escapePitchText(text) {
    return String(text).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

// TODO-688 mining side: Yomitan `ipa`-mode dicts (e.g. English) ship phonetic
// transcriptions in the pitch group instead of pitch positions. They are the
// same nature as pitch (phonetic notation), so {pitch-accent-positions} carries
// them too — that is what makes English cards get their transcription with the
// default field mappings, no remap needed. Plain pitch-accent dicts (Japanese)
// have an empty transcriptions array and render byte-identically to before.
//
// BUG-2151: the list tag MUST stay `<ul>` (frequency does the same; only the
// glossary is a genuinely ORDERED list of senses). Lapis normalises the pitch
// box with `#pitch-tags ul` / `#pitch-tags ol` — but every OTHER note type out
// there only ever normalises `ul`, because that is what Lapis' own
// `handlePitches` builds. And `handlePitches` rebuilds the box only when it can
// parse a pitch NUMBER or kana out of the field: English IPA has neither, so it
// returns early and whatever we wrote here is what the user sees. Emitting
// `<ol>` therefore meant the tag box rendered with the browser's default list
// styling — 40px of dead space on the left, 1em of margin above and below, and
// no `・` between two transcriptions.
function constructPitchPositionHtml(pitches) {
    const items = pitchPositionEntries(pitches).map(entry => `<li>${entry}</li>`).join('');
    // No positions AND no patterns AND no transcriptions: return '' instead of
    // an empty <ul> shell, so the field is treated as empty and skipped.
    return items ? `<ul>${items}</ul>` : '';
}

// 反馈 iTMx1pCb2V：{pitch-accent-positions-inline} 是同一组条目的单行变体——不包
// <ul>，条目之间用「・」连起来，多音调的词在非 Lapis 模板里只占一行。默认的
// {pitch-accent-positions} 仍是 <ul>（BUG-2151，Lapis 靠 `#pitch-tags ul` 归一样式），
// 两者只差外层结构，条目内容与顺序同源（pitchPositionEntries）。
function constructPitchPositionInlineHtml(pitches) {
    return pitchPositionEntries(pitches).join('・');
}

// {pitch-accent-positions} 与 {pitch-accent-positions-inline} 共用的条目：每组的数字位、
// pattern 式 accent（79c55c2 二期）、IPA 音标（TODO-688）依次排开，每条是一个
// `[x]` span。pattern / IPA 来自词典数据，进 HTML 前必须转义。
function pitchPositionEntries(pitches) {
    if (!pitches?.length) {
        return [];
    }

    // 各词典的音调集合常常只是部分重叠（一本标 [2][0]、另一本只标 [2]），整组比对合不掉，
    // 所以按条目去重：同一个音调只列一次，顺序取首次出现（反馈 g6FChvnRaz）。
    const entries = new Set();
    const entry = text => `<span style="display:inline;"><span>[</span><span>${text}</span><span>]</span></span>`;
    pitches.forEach(pitchGroup => {
        pitchGroup.pitchPositions.forEach(pos => {
            entries.add(entry(pos));
        });
        (pitchGroup.patterns || []).forEach(pattern => {
            entries.add(entry(escapePitchText(pattern)));
        });
        (pitchGroup.transcriptions || []).forEach(ipa => {
            entries.add(entry(escapePitchText(ipa)));
        });
    });
    return [...entries];
}

// Yomitan-named {phonetic-transcriptions}: ONLY the IPA transcriptions, for
// users who map them to a dedicated note field. '' when no dict provides any.
function constructPhoneticTranscriptionsHtml(pitches) {
    if (!pitches?.length) {
        return '';
    }

    let items = '';
    pitches.forEach(pitchGroup => {
        (pitchGroup.transcriptions || []).forEach(ipa => {
            items += `<li><span style="display:inline;"><span>[</span><span>${escapePitchText(ipa)}</span><span>]</span></span></li>`;
        });
    });
    return items ? `<ul>${items}</ul>` : '';
}

function constructPitchCategories(pitches, reading, rules) {
    if (!pitches?.length) {
        return '';
    }
    
    const verbOrAdj = isVerbOrAdjective(rules);
    const categories = [];
    pitches.forEach(pitchGroup => {
        pitchGroup.pitchPositions.forEach(pos => {
            const category = getPitchCategory(reading, pos, verbOrAdj);
            if (category && !categories.includes(category)) {
                categories.push(category);
            }
        });
    });
    return categories.join(',');
}

// 词典原始 JSON 声明的图片尺寸。Yomitan 导入时把这两个数存成 preferredWidth /
// preferredHeight，另把 width/height 换成媒体文件的真实像素尺寸
// （dictionary-importer.js `_createImageData`）；本仓直接吃原始 JSON，所以这里的
// width/height 就是 Yomitan 的 preferred*，真实尺寸要另外探（probeExportImageSizes）。
function declaredImageSize(data) {
    return {
        width: typeof data.width === 'number' ? data.width : null,
        height: typeof data.height === 'number' ? data.height : null,
    };
}

// 两维都声明了就用不上真实尺寸；无尺寸 SVG 走外字分支（1.2em 行内框），也用不上。
function exportImageNeedsNaturalSize(data) {
    const declared = declaredImageSize(data);
    if (declared.width !== null && declared.height !== null) return false;
    return !(declared.width === null && declared.height === null && /\.svg$/i.test(data.path));
}

// 逐行对齐 Yomitan structured-content-generator.js `createDefinitionImage` 的尺寸算法
// （preferred* = 词典声明值，width/height = 真实像素尺寸）。返回 null 表示算不出：
// 只声明了一维（或都没声明）而真实尺寸没探到，宽高比无从得知。
//
// 用户报的「语彙力」插图就栽在这里：词典只写 `height: 10, sizeUnits: 'em'`。以前缺的
// 宽度回落到 `width = 100`，宽高比成了 10/100，导出一个 100em × 10em 的扁盒子；被
// max-width:100% 压到卡片宽后 object-fit:contain 把图缩成一小块、居中、各占一行。
// Yomitan 用图的真实 180×210 算出 `width: 8.57143em`（高 10em），图按原比例并排左对齐。
function resolveExportImageGeometry(data, naturalSize) {
    const {width: preferredWidth, height: preferredHeight} = declaredImageSize(data);
    const hasPreferredWidth = preferredWidth !== null;
    const hasPreferredHeight = preferredHeight !== null;
    if (!(hasPreferredWidth && hasPreferredHeight) && !naturalSize) {
        return null;
    }
    const invAspectRatio = (
                            hasPreferredWidth && hasPreferredHeight ?
                            preferredHeight / preferredWidth :
                            naturalSize.height / naturalSize.width
                            );
    const usedWidth = (
                       hasPreferredWidth ?
                       preferredWidth :
                       (hasPreferredHeight ? preferredHeight / invAspectRatio : naturalSize.width)
                       );
    // sizeUnits 只在词典声明了尺寸时生效（Yomitan 同条件）。
    const useEmUnits = data.sizeUnits === 'em' && (hasPreferredWidth || hasPreferredHeight);
    return { invAspectRatio, usedWidth, useEmUnits };
}

// 与 getMediaFilename 同一个 key：词典名 + 归一化 path。
function exportImageSizeKey(dictionary, path) {
    return `${dictionary}\n${normalizeDictMediaPath(path)}`;
}

// 与 renderStructuredContent 的图片判据同一条（`tag === 'img' || type === 'image'`）。
function collectDefinitionImageNodes(node, out) {
    if (Array.isArray(node)) {
        node.forEach(child => collectDefinitionImageNodes(child, out));
    } else if (node && typeof node === 'object') {
        if (node.tag === 'img' || node.type === 'image') {
            out.push(node);
        } else {
            collectDefinitionImageNodes(node.content, out);
        }
    }
}

// 探不到（缺图 / 宿主太慢）就放弃这一张，导出退回让 <img> 自己定宽高比，
// 不让一张图卡住整次制卡。
const EXPORT_IMAGE_PROBE_TIMEOUT_MS = 3000;

function probeImageNaturalSize(url) {
    return new Promise(resolve => {
        const img = new Image();
        let timer = null;
        const finish = (size) => {
            clearTimeout(timer);
            img.onload = null;
            img.onerror = null;
            resolve(size);
        };
        timer = setTimeout(() => finish(null), EXPORT_IMAGE_PROBE_TIMEOUT_MS);
        img.onload = () => finish(img.naturalWidth > 0 && img.naturalHeight > 0 ?
                                  { width: img.naturalWidth, height: img.naturalHeight } :
                                  null);
        img.onerror = () => finish(null);
        img.src = url;
    });
}

// Yomitan 在导入时就把每张图的真实尺寸存进库；本仓的库里没有，只能在制卡前从同一个
// 媒体 URL 量（弹窗刚显示过这些图，基本命中缓存）。只量真正需要的图。
async function probeExportImageSizes(entry) {
    const sizes = new Map();
    if (!entry || typeof Image !== 'function') {
        return sizes;
    }
    const seen = new Set();
    const probes = [];
    entry.glossaries.forEach(g => {
        let content = g.content;
        if (typeof content === 'string') {
            try {
                content = JSON.parse(content);
            } catch {
                return;
            }
        }
        const images = [];
        collectDefinitionImageNodes(content, images);
        images.forEach(image => {
            if (typeof image.path !== 'string' || !exportImageNeedsNaturalSize(image)) return;
            const key = exportImageSizeKey(g.dictionary, image.path);
            if (seen.has(key)) return;
            seen.add(key);
            const url = rewriteDictionaryMediaPath(image.path, g.dictionary);
            if (url === null) return;
            probes.push(probeImageNaturalSize(url).then(size => {
                if (size) sizes.set(key, size);
            }));
        });
    });
    await Promise.all(probes);
    return sizes;
}

// https://github.com/yomidevs/yomitan/blob/d810b2f0842536d24ab82b6cd75d00841710e57b/ext/js/display/structured-content-generator.js#L64
function createDefinitionImage(data, dictionary, exporting = false) {
    const {
        path,
        width = 100,
        height = 100,
        preferredWidth,
        preferredHeight,
        title,
        pixelated,
        imageRendering,
        appearance,
        background,
        collapsed,
        collapsible,
        verticalAlign,
        border,
        borderRadius,
        sizeUnits,
        data: nodeData,
    } = data;
    
    const hasPreferredWidth = (typeof preferredWidth === 'number');
    const hasPreferredHeight = (typeof preferredHeight === 'number');
    const hasDimensions = (hasPreferredWidth || hasPreferredHeight || typeof data.width === 'number' || typeof data.height === 'number');
    const effectiveSizeUnits = typeof sizeUnits === 'string' ? sizeUnits : null;
    const isSvg = /\.svg$/i.test(path);
    const svgWithoutDimensions = !hasDimensions && isSvg;
    // 制卡导出按 Yomitan 的尺寸算法定盒子（resolveExportImageGeometry，真实尺寸由
    // buildMinePayload 事先量好）；弹窗仍走下面的原算法，缺的真实尺寸由 img.onload 用
    // naturalWidth/naturalHeight 纠正。
    const exportGeometry = exporting && !svgWithoutDimensions ?
        resolveExportImageGeometry(data, currentExportImageSizes?.get(exportImageSizeKey(dictionary, path)) || null) :
        null;
    const invAspectRatio = exportGeometry ? exportGeometry.invAspectRatio : (
                            hasPreferredWidth && hasPreferredHeight ?
                            preferredHeight / preferredWidth :
                            height / width
                            );
    const usedWidth = exportGeometry ? exportGeometry.usedWidth : (
                       hasPreferredWidth ?
                       preferredWidth :
                       (hasPreferredHeight ? preferredHeight / invAspectRatio : width)
                       );
    const useEmUnits = exportGeometry ? exportGeometry.useEmUnits : effectiveSizeUnits === 'em';
    // BUG-1676：真实尺寸没量到时，上面的 `width = 100, height = 100` 只是兜底值，
    // 既不是这张图的真实尺寸也不是它的宽高比。弹窗端能在 img.onload 里用
    // naturalWidth/naturalHeight 纠正（见下面的 load 分支），导出端没有加载事件，
    // 只能把布局交给 <img> 自己 —— 这两条路径拿到的信息量不同，分流是本质不是特例。
    const naturalSizedExport = exporting && !exportGeometry && !svgWithoutDimensions;

    // BUG-2825：弹窗与导出都是 `<a target="_blank" rel="noreferrer noopener">`，与上游
    // structured-content-generator.js 同形；导出时 href 是媒体文件名（见下面的导出分支）。
    // 以前导出写成 <span>，Lapis 这类按 Yomitan 卡写的模板里 `.definition a span`（插图宽度
    // 上限）与 `.definition a:has(img)`（点击放大）全部落空。
    const node = document.createElement('a');
    node.classList.add('gloss-image-link');
    node.target = '_blank';
    node.rel = 'noreferrer noopener';

    const imageContainer = document.createElement('span');
    imageContainer.classList.add('gloss-image-container');
    node.appendChild(imageContainer);
    
    const aspectRatioSizer = document.createElement('span');
    aspectRatioSizer.classList.add('gloss-image-sizer');
    imageContainer.appendChild(aspectRatioSizer);
    
    const imageBackground = document.createElement('span');
    imageBackground.classList.add('gloss-image-background');
    imageContainer.appendChild(imageBackground);
    
    const overlay = document.createElement('span');
    overlay.classList.add('gloss-image-container-overlay');
    imageContainer.appendChild(overlay);
    
    node.dataset.path = path;
    node.dataset.dictionary = dictionary;
    node.dataset.hasAspectRatio = 'true';
    node.dataset.imageRendering = typeof imageRendering === 'string' ? imageRendering : (pixelated ? 'pixelated' : 'auto');
    node.dataset.appearance = typeof appearance === 'string' ? appearance : 'auto';
    node.dataset.background = typeof background === 'boolean' ? `${background}` : 'true';
    node.dataset.collapsed = typeof collapsed === 'boolean' ? `${collapsed}` : 'false';
    node.dataset.collapsible = typeof collapsible === 'boolean' ? `${collapsible}` : 'true';
    if (typeof verticalAlign === 'string') {
        node.dataset.verticalAlign = verticalAlign;
    }
    if (useEmUnits) {
        node.dataset.sizeUnits = effectiveSizeUnits;
    }
    
    aspectRatioSizer.style.paddingTop = `${invAspectRatio * 100}%`;
    
    if (typeof border === 'string') { imageContainer.style.border = border; }
    if (typeof borderRadius === 'string') { imageContainer.style.borderRadius = borderRadius; }
    if (window.__fushiPopupDebug) {
        console.log('[IMG_CREATE]', path, 'dims=' + hasDimensions, 'svg=' + isSvg, usedWidth + 'x' + (usedWidth * invAspectRatio) + (useEmUnits ? 'em' : 'px'));
    }
    if (exportGeometry) {
        // Yomitan 导出时容器宽恒为 `${usedWidth}em`，1em 多大由容器字号决定（见 applyImageStyles）。
        imageContainer.style.width = `${usedWidth}em`;
    } else if (naturalSizedExport) {
        // 凭空写 `100em`（= 100 × 卡片正文字号 ≈ 2000px）会把 400×300 的插图放成
        // 2000×2000 并按 1:1 摆位；再加上 structured-content 的 `table-layout:auto`
        // 表格不理会百分比 max-width，整张卡就被撑到屏幕右外（BUG-1676）。
        // 交给浏览器：容器 width:auto、关掉 aspect-ratio sizer，<img> 按真实自然尺寸和
        // 真实宽高比布局，`max-width:100%` 负责不超出卡片。
        node.dataset.hasAspectRatio = 'false';
        imageContainer.style.width = 'auto';
        aspectRatioSizer.style.display = 'none';
    } else if (useEmUnits) {
        imageContainer.style.width = `${usedWidth}em`;
    } else if (svgWithoutDimensions) {
        node.dataset.hasAspectRatio = 'false';
        imageContainer.style.width = 'auto';
        const isGaiji = nodeData?.class === 'gaiji' || Object.prototype.hasOwnProperty.call(nodeData || {}, 'gaiji');
        if (isGaiji) {
            imageContainer.style.setProperty('width', 'auto', 'important');
            imageContainer.style.setProperty('margin-inline-end', '0', 'important');
        }
        imageContainer.style.minWidth = '1.2em';
        imageContainer.style.height = '1.2em';
        imageContainer.style.fontSize = 'inherit';
        imageContainer.style.lineHeight = '0';
        imageContainer.style.overflow = 'visible';
        aspectRatioSizer.style.display = 'none';
    } else {
        // 只剩弹窗：它自带把 1em 压成 1px 的 CSS
        // (.gloss-image-container{font-size:calc(1em/var(--font-size-no-units))})，px 在这里才对。
        imageContainer.style.width = `${usedWidth}px`;
    }
    if (typeof title === 'string') {
        imageContainer.title = title;
    }

    if (!exporting) {
        const imageUrl = rewriteDictionaryMediaPath(path, dictionary);
        if (imageUrl === null) return node;
        enableDefinitionImagePreview(node, imageUrl, nodeData?.alt || title || '');
        const inlineSvg = !hasDimensions && isSvg;
        // 颜色只听词典声明的 appearance（Yomitan 契约）：auto 原样显示，monochrome 走下面的
        // canvas 着色。曾经按「图标尺寸」把 SVG 的 <img> 设透明、改用 CSS mask-image 以
        // currentColor 重涂——mask-image 是 CORS 模式取图，而 image:// 与弹窗文档不同源、
        // 响应不带 Access-Control-Allow-Origin，遮罩被浏览器拦下，整类 SVG 小图一张都不显示；
        // 就算取到，单色遮罩也会把多色徽标（三省堂「由来」红底白字）压成一块实心色块。
        if (!inlineSvg && shouldRenderDefinitionImageToCanvas(path, appearance, usedWidth, invAspectRatio)) {
            imageContainer.appendChild(createDefinitionImageCanvas(imageUrl, nodeData?.alt || title || '', (canvas, sourceImage) => {
                renderDefinitionImageToCanvas(canvas, sourceImage, usedWidth, invAspectRatio, appearance);
            }));
        } else {
            const img = document.createElement('img');
            img.classList.add('gloss-image');
            img.alt = nodeData?.alt || title || '';
            if (inlineSvg) {
                img.style.height = '1.2em';
                img.style.width = 'auto';
                img.style.position = 'static';
                img.style.display = 'inline-block';
            }
            img.addEventListener('load', () => {
                const shouldUseNaturalPixels = !isSvg && img.naturalWidth > 0 && img.naturalHeight > 0 && (!useEmUnits || hasMismatchedNaturalAspectRatio(img, invAspectRatio));
                if (shouldUseNaturalPixels) {
                    if (!hasDimensions) {
                        imageContainer.style.width = `${Math.min(img.naturalWidth, __fushiViewportWidth() - 20)}px`;
                    } else if (hasMismatchedNaturalAspectRatio(img, invAspectRatio)) {
                        imageContainer.style.width = `${Math.min(img.naturalWidth, __fushiViewportWidth() - 20)}px`;
                    } else if (useEmUnits) {
                        imageContainer.style.width = `${usedWidth}px`;
                    }
                    aspectRatioSizer.style.paddingTop = `${(img.naturalHeight / img.naturalWidth) * 100}%`;
                    if (useEmUnits) {
                        delete node.dataset.sizeUnits;
                        node.style.maxWidth = '100%';
                        imageContainer.style.maxWidth = '100%';
                    }
                } else if (!hasDimensions && !isSvg) {
                    imageContainer.style.width = `${Math.min(img.naturalWidth, __fushiViewportWidth() - 20)}px`;
                    aspectRatioSizer.style.paddingTop = `${(img.naturalHeight / img.naturalWidth) * 100}%`;
                }
            }, {once: true});
            img.addEventListener('error', (e) => {
                console.log('[IMG_ERROR]', path, imageUrl);
                imageContainer.style.display = 'none';
            }, {once: true});
            img.src = imageUrl;
            imageContainer.appendChild(img);
        }
    } else {
        const alt = nodeData?.alt || title || '';
        const filename = (window.useAnkiConnect || window.embedMedia) ? getMediaFilename(dictionary, path) : null;
        if (!filename) {
            // BUG-2190：没有媒体文件可嵌（宿主没开 embedMedia）时，外字退化成 alt 文本
            // （［参考］［参照］、义项序号等）。以前把这段**文本**塞进上面为 <img> 量身
            // 定做的图片盒（gaiji 分支 width:auto!important / height:1.2em / line-height:0，
            // 再叠 Anki 侧 _ankiGaijiImageStyle 的 width:1em!important）——文本没有图片的
            // 固有尺寸，80px 宽的墨迹挤在 24px 宽、0 行高的行内块里溢出，直接压住后面
            // 的正文（用户截图「参考两字和其他文字重叠」）。文本就该按文本流：
            // 直接一个行内 span，不套任何图片几何。
            const altNode = document.createElement('span');
            altNode.classList.add('gloss-image-alt');
            altNode.textContent = alt;
            return altNode;
        }
        // 上游 `_setImageData`：`node.href = url`（url 即媒体文件名）。占位符 fushi_dict_N.ext
        // 由 buildMinedFields 的 replaceAll 连同 <img src> 一起换成真实文件名。
        node.setAttribute('href', filename);
        const image = document.createElement('img');
        image.classList.add('gloss-image');
        {
            image.alt = alt;
            image.src = filename;
            if (naturalSizedExport) {
                // 不写 width/height 属性：兜底的 100×100 会被浏览器当成真实像素尺寸用来
                // 定预留宽高比，正好是 BUG-1676 里那圈上下留白的来源。
            } else if (useEmUnits) {
                const emSize = 14;
                const scaleFactor = 2 * window.devicePixelRatio;
                image.width = usedWidth * emSize * scaleFactor;
                image.height = image.width * invAspectRatio;
            } else {
                image.width = usedWidth;
                image.height = image.width * invAspectRatio;
            }
            // 无尺寸 SVG 外字的 1.2em 行内框要跟正文字号走，1px 会把它压成 1.2px。
            const containerFontSize = useEmUnits || svgWithoutDimensions ? '1em' : '1px';
            applyImageStyles(node, imageContainer, aspectRatioSizer, imageBackground, image, filename, appearance, containerFontSize, naturalSizedExport);
            if (naturalSizedExport) {
                // 真实尺寸没量到：只把词典声明的那一维落到 <img> 上（em 按容器字号解析），
                // 另一维交给图片自己的宽高比。
                const declared = declaredImageSize(data);
                if (declared.width !== null) {
                    image.style.width = `${declared.width}em`;
                } else if (declared.height !== null) {
                    image.style.height = `${declared.height}em`;
                }
            }
        }
        imageContainer.appendChild(image);
    }
    if (useEmUnits && !exporting) {
        node.style.maxWidth = 'none';
        imageContainer.style.maxWidth = 'none';
        const scrollWrapper = document.createElement('div');
        scrollWrapper.className = 'gloss-image-scroll';
        scrollWrapper.appendChild(node);
        return scrollWrapper;
    }
    return node;
}

// ai slop
function shouldRenderDefinitionImageToCanvas(path, appearance, usedWidth, invAspectRatio) {
    return /\.svg$/i.test(path) && appearance === 'monochrome' && usedWidth <= 4 && (usedWidth * invAspectRatio) <= 4;
}

function createDefinitionImageCanvas(imageUrl, alt, onLoad) {
    const canvas = document.createElement('canvas');
    canvas.classList.add('gloss-image');
    canvas.setAttribute('role', 'img');
    canvas.setAttribute('aria-label', alt);
    
    const sourceImage = new Image();
    sourceImage.addEventListener('load', () => {
        onLoad(canvas, sourceImage);
    }, {once: true});
    sourceImage.src = imageUrl;
    
    return canvas;
}

function renderDefinitionImageToCanvas(canvas, image, usedWidth, invAspectRatio, appearance) {
    const emSize = Number.parseFloat(getComputedStyle(__fushiContainer() || document.documentElement).fontSize);
    const scaleFactor = Math.ceil(window.devicePixelRatio * 2);
    const pixelWidth = Math.round(usedWidth * emSize * scaleFactor);
    const pixelHeight = Math.round(usedWidth * emSize * invAspectRatio * scaleFactor);
    const maxCanvasSize = 128;
    const scale = Math.min(
                           1,
                           maxCanvasSize / Math.max(pixelWidth, pixelHeight),
                           Math.sqrt((maxCanvasSize * maxCanvasSize) / (pixelWidth * pixelHeight))
                           );
    
    canvas.style.width = '100%';
    canvas.style.height = '100%';
    canvas.width = Math.round(pixelWidth * scale);
    canvas.height = Math.round(pixelHeight * scale);
    
    const context = canvas.getContext('2d');
    if (!context) {
        return;
    }
    
    context.clearRect(0, 0, canvas.width, canvas.height);
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    
    if (appearance === 'monochrome') {
        context.globalCompositeOperation = 'source-in';
        // 与宿主重涂单色 SVG 同一个色值（dict-media.js fushiDictMediaInk = 词条容器的文字色）；
        // 取不到时退回按主题黑 / 白。
        const ink = typeof fushiDictMediaInk === 'function' ? fushiDictMediaInk() : '';
        context.fillStyle = ink ? `#${ink}` :
            ((__fushiContainer() || document.documentElement).getAttribute('data-theme') === 'dark' ? '#ffffff' : '#000000');
        context.fillRect(0, 0, canvas.width, canvas.height);
        context.globalCompositeOperation = 'source-over';
    }
}

// https://github.com/yomidevs/yomitan/blob/c0abb9e98a15aeb6b6f8f6e2d91fe5e54240b54a/ext/js/data/anki-note-data-creator.js#L177-L221
//
// One number per dictionary, in display order: the first frequency of the first
// group of each dictionary (later groups of the same dictionary are ignored), its
// displayValue's leading digits when they parse to > 0, else its numeric value
// when > 0, else the dictionary contributes nothing. This is the single source for
// BOTH the harmonic rank ({frequency-harmonic-rank}) and Yomitan's per-dictionary
// {single-frequency-number-<dict>} (BUG-4272: per-dict frequency could not
// be mapped), so the two can never disagree about which number a dictionary gave.
function collectFrequencyNumbers(frequencies) {
    const numbers = [];
    if (!frequencies || frequencies.length === 0) {
        return numbers;
    }

    const seenDictionaries = new Set();
    frequencies.forEach(freqGroup => {
        const dictionary = freqGroup?.dictionary;
        if (dictionary && seenDictionaries.has(dictionary)) {
            return;
        }
        if (dictionary) {
            seenDictionaries.add(dictionary);
        }

        const firstFreq = freqGroup?.frequencies?.[0];
        if (!firstFreq) {
            return;
        }

        const displayValue = firstFreq.displayValue;
        if (displayValue != null) {
            const match = String(displayValue).match(/^\d+/);
            if (match) {
                const parsed = Number.parseInt(match[0], 10);
                if (parsed > 0) {
                    numbers.push({ dictionary, value: parsed });
                    return;
                }
            }
        }

        const val = firstFreq.value;
        if (val && val > 0) {
            numbers.push({ dictionary, value: val });
        }
    });
    return numbers;
}

function getFrequencyHarmonicRank(frequencies) {
    const values = collectFrequencyNumbers(frequencies).map(n => n.value);

    if (values.length === 0) {
        return DEFAULT_HARMONIC_RANK;
    }

    const sumOfReciprocals = values.reduce((sum, val) => sum + (1 / val), 0);
    return String(Math.floor(values.length / sumOfReciprocals));
}

// Yomitan {single-frequency-number-<dict>}: dictionary name -> that dictionary's
// number (as a string, like freqHarmonicRank). Dictionaries without a usable
// number are absent, so the Dart renderer yields '' for them (same as Yomitan,
// whose partial renders nothing when the dictionary has no frequency).
function constructSingleFrequencyNumbers(frequencies) {
    const result = {};
    collectFrequencyNumbers(frequencies).forEach(({ dictionary, value }) => {
        if (dictionary) {
            result[dictionary] = String(value);
        }
    });
    return result;
}

// Yomitan {single-frequency-<dict>}: the {frequencies} list restricted to one
// dictionary, rendered by the same constructFrequencyHtml so the markup matches.
function constructSingleFrequenciesHtml(frequencies) {
    const result = {};
    if (!frequencies || frequencies.length === 0) {
        return result;
    }
    frequencies.forEach(freqGroup => {
        const dictionary = freqGroup?.dictionary;
        if (!dictionary || dictionary in result || !freqGroup?.frequencies?.length) {
            return;
        }
        result[dictionary] = constructFrequencyHtml(
            frequencies.filter(group => group?.dictionary === dictionary));
    });
    return result;
}

// Builds the Anki field payload for a popup entry. Shared by mineEntry (create)
// and updateEntry (overwrite the latest card) so both carry identical fields,
// media, and audio — no second render path to drift (TODO-270 D).
// [miningOverrides]：这一笔制卡请求自己的覆盖项（「调整句子音频」面板确认的起止偏移，见
// openCrossAppAudioPanel），由发起请求的调用方一路显式传下来；不传 / null = 一键「+」。
// HBK-AUDIT-211：以前这里读一份页面全局的「待用覆盖项」，裁剪制卡还在 await 时
// 别的词条的普通「+」组包也会读到同一份偏移，两张卡都带了裁剪。
//
// [entryIndex]：词条下标，或点「+」那一刻冻结的输入（freezeMineInputs）。给下标就在这里当场冻结。
async function buildMinePayload(expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, miningOverrides) {
    const frozen = entryIndex && typeof entryIndex === 'object'
        ? entryIndex
        : freezeMineInputs(expression, reading, matched, entryIndex || 0, popupSelectionText);
    const { idx, audioRequest, audioKey, selectedAudio, selectedDictionary } = frozen;
    const furiganaPlain = constructFuriganaPlain(expression, reading);
    currentExportImageSizes = await probeExportImageSizes(frozen.entry);
    currentDictionaryMedia = new Map();
    currentSelectionHighlights = 0;
    const {glossary, singleGlossaries} = constructGlossaryFields(idx, frozen);
    const freqHarmonicRank = getFrequencyHarmonicRank(frequencies);
    const frequenciesHtml = constructFrequencyHtml(frequencies);
    const singleFrequencyNumbers = constructSingleFrequencyNumbers(frequencies);
    const singleFrequenciesHtml = constructSingleFrequenciesHtml(frequencies);
    const dictionaryMedia = currentDictionaryMedia;
    currentDictionaryMedia = null;
    currentExportImageSizes = null;
    // 只如实上报「选中段是否真的作为 <mark> 落进了导出的释义树」。popupSelectionText
    // 无论如何原样上报，Dart 侧总是把它填进 {popup-selection-text}（BUG-4756）。
    // 高亮**没**落地时（选中落在例句 / 词头 / 标签这些释义之外，或导出树文本流
    // 校验没过）这个标志是 false。
    const glossarySelectionHighlighted = currentSelectionHighlights > 0;
    currentSelectionHighlights = 0;
    const popupSelectionHtml = frozen.selectionHtml;
    const sourceLanguage = miningSourceLanguage(selectedDictionary, singleGlossaries);
    const glossaryFirst = Object.values(singleGlossaries)[0] || '';
    // BUG-2152 第二条路径：跨词典的同一份发音。展示侧在 createPitchSection 里先跑
    // mergeIdenticalPitchGroups 才渲染，制卡侧以前直接吃原始 pitches —— 于是两本词典
    // 把 spoke 都标成 /spəʊk/ 时，弹窗里合成一行、卡片上却是 [/spəʊk/][/spəʊk/]。
    // 同一份归一化喂给两边，两处显示就不会再分叉。（词典内部的重复由原生
    // enrich_pitch 去掉，那一层这里看不见。）
    // BUG-5054：H/L 模式串先换算成数字位（与弹窗同一份归一化），字段写 [0] 而不是
    // [LHHHH]，与数字位词典的同型条目也能合并。
    const patternNormalizedPitches = normalizePitchPatterns(pitches || [], reading);
    const normalizedPitches = mergeIdenticalPitchGroups(patternNormalizedPitches);
    const pitchPositions = constructPitchPositionHtml(normalizedPitches);
    const pitchPositionsInline = constructPitchPositionInlineHtml(normalizedPitches);
    // categories 自己按值去重（`!categories.includes(category)`），且要的是原始分组，
    // 不受合并影响，喂未合并的分组；但要换算后的数字位，H/L 串词典才有分类。
    const pitchCategories = constructPitchCategories(patternNormalizedPitches, reading, rules);
    const phoneticTranscriptions =
        constructPhoneticTranscriptionsHtml(normalizedPitches);

    let audio = '';
    if (selectedAudio) {
        // 不写进播放缓存：单击 ♪ 仍播默认源。
        audio = window.needsAudio
            ? await resolveSelectedAudioUrl(audioRequest, selectedAudio) : selectedAudio.url;
    } else if (window.audioSources?.length && window.needsAudio) {
        // TODO-766: mining must NOT reuse the playback cache. A remote host signs
        // the audio file URL with a short-lived token (5 min). Playback resolves
        // and plays it immediately so the token is still fresh, but mining can
        // happen long after — reusing the cached URL hands Anki an expired token
        // that 404s, and the card lands with an empty [sound:]. Force a fresh
        // resolve here (re-signing a new token) and decouple it from the playback
        // cache. If the fresh resolve fails (host has no audio for this word),
        // fall back to whatever the cache holds rather than regressing to empty.
        const fresh = await fetchAudioUrl(audioRequest);
        if (fresh) {
            audio = fresh;
            audioUrls[idx] = { key: audioKey, url: fresh };
        } else {
            const cached = audioUrls[idx];
            if (cached?.key === audioKey) {
                audio = cached.url;
            }
        }
    } else {
        const cached = audioUrls[idx];
        if (cached?.key === audioKey) {
            audio = cached.url;
        }
    }

    const payload = {
        expression,
        reading,
        matched,
        furiganaPlain,
        frequenciesHtml,
        freqHarmonicRank,
        singleFrequencyNumbers: JSON.stringify(singleFrequencyNumbers),
        singleFrequenciesHtml: JSON.stringify(singleFrequenciesHtml),
        glossary,
        glossaryFirst,
        singleGlossaries: JSON.stringify(singleGlossaries),
        pitchPositions,
        pitchPositionsInline,
        pitchCategories,
        phoneticTranscriptions,
        popupSelectionText,
        popupSelectionHtml,
        glossarySelectionHighlighted,
        audio,
        selectedDictionary,
        ...(sourceLanguage ? {sourceLanguage} : {}),
        dictionaryMedia: JSON.stringify([...dictionaryMedia.values()])
    };
    // 「调整句子音频」面板确认后回点「+」时带上用户拖出的起止（见 openCrossAppAudioPanel）。
    if (miningOverrides && miningOverrides.__fushiConfirmId != null) {
        // 只在回到 app 的桥上携带，不写进制卡方案或 Anki 字段。
        const { __fushiConfirmId, ...choices } = miningOverrides;
        payload.__fushiConfirmId = __fushiConfirmId;
        if (Object.keys(choices).length) payload.miningOverrides = JSON.stringify(choices);
    } else if (miningOverrides) payload.miningOverrides = JSON.stringify(miningOverrides);
    if (frozen.submissionId) payload.__fushiConfirmId = frozen.submissionId;
    return payload;
}

// 点「+」那一刻把这张卡要用的页面状态取齐（同步，在第一个 await 之前）：词条本身、选区、主释义
// 词典、发音请求与用户选过的那条发音。查重、量图、取音都要等，其间用户可能已经查了下一个词——
// lookupEntries / 选区 / 词典选择都换成那个词的了，再按下标回读就是把后来那个词的释义写进这张卡。
//
// {popup-selection-html} 与 {popup-selection-text} 必须描述同一个选区：只有调用方传进来的纯文本
// 正是这次快照的文本时才带上快照的 HTML，否则（调用方显式传空 / 别的文本）HTML 跟着为空，不会
// 出现两个字段一新一旧。
function freezeMineInputs(expression, reading, matched, idx, popupSelectionText) {
    const entry = window.lookupEntries?.[idx];
    // 与 ♪ 同一个请求（同一词条、同一缓存键）。下标对应的不是这个词条时（宿主直接调制卡、
    // 已换词）用参数凑一个，仍经同一个构造点。
    const entryMatches = !!entry && entry.expression === expression &&
        (entry.reading || '') === (reading || '');
    const audioRequest = wordAudioRequestOf(
        entryMatches ? entry : { expression, reading, matched });
    const audioKey = audioCacheKey(audioRequest);
    return {
        idx,
        entry,
        selectionSpans: lastSelectionSpans,
        selectionHtml: popupSelectionText && popupSelectionText === lastSelection
            ? lastSelectionHtml
            : '',
        selectedDictionary: miningDictionaryFor(idx),
        audioRequest,
        audioKey,
        selectedAudio: selectedWordAudio.get(audioKey),
        // 宿主那头这一笔的标识（beginMineSubmission），随 payload 送回去认领。
        submissionId: null,
    };
}

// 一次点「+」在宿主那头的提交（mineSubmission 桥）。宿主收到 begin 就同步冻结自己的制卡输入
// （句子、卡图、音频区间……），之后弹窗关掉、换词、停驻都不影响这一笔；payload 带着同一个标识
// 回去认领。没接这根桥的宿主（浏览器扩展）返回 null，行为不变。
//   commit(overwrite)：查重已有结果、确定直接制卡（不用再问用户）——宿主按「制卡后行为」可以先关弹窗。
//   end(failure)：流程走完。failure 非空 = 没能把内容交给宿主；shown = 原因已画在还在页面上的按钮旁。
function beginMineSubmission(expression, reading, miningOverrides) {
    if (!fushiHasBridge('mineSubmission')) return null;
    // 随机数而不是自增号：页面文档可能比宿主那头的登记活得久，号码重来会认领到别的请求。
    const id = Array.from(window.crypto.getRandomValues(new Uint8Array(16)),
        (byte) => byte.toString(16).padStart(2, '0')).join('');
    const post = (phase, extra) => {
        try {
            const sent = __fushiPopupBridge.callHandler(
                'mineSubmission', Object.assign({ phase, id }, extra));
            if (sent && typeof sent.catch === 'function') sent.catch(() => {});
        } catch (e) {
            console.error('mineSubmission failed', e);
        }
    };
    post('begin', {
        expression: expression || '',
        reading: reading || '',
        miningOverrides: miningOverrides ? JSON.stringify(miningOverrides) : '',
    });
    return {
        id,
        commit: (overwrite) => post('commit', overwrite ? { overwrite: true } : undefined),
        end: (failure) => post('end', failure),
    };
}

// [allowDuplicate]：用户已被告知「卡已在 Anki」并明确选了「新增为重复卡」。与 app 内原生
// 对话框的 AnkiMiningPayload.withAllowDuplicate（BUG-2605）同一 wire 键 / 同一字符串值：
// 三个后端的 addNote 以 `settings.allowDupes || payload.allowDuplicate` 放行，单次裁决、
// 不改全局偏好。不带这个键时 payload 与旧版逐字节一致。
async function mineEntry(expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, allowDuplicate, miningOverrides) {
    const payload = await buildMinePayload(
        expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, miningOverrides);
    if (allowDuplicate === true) payload.allowDuplicate = 'true';
    return await __fushiPopupBridge.callHandler('mineEntry', payload);
}

// TODO-270 D: overwrite an EXISTING card ([note], a host handle) in place with freshly-built
// fields (same payload as mineEntry). Used by the green ✓⤺ "latest editable"
// state so "I mined the wrong content, fix the last card" truly updates that
// note instead of creating a second one.
async function updateEntry(note, expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, miningOverrides) {
    const fields = await buildMinePayload(
        expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, miningOverrides);
    // The whole handle goes back (decision pr5240a): the host refuses it when the
    // collection it came from is no longer the one Anki is using.
    return await __fushiPopupBridge.callHandler('updateEntry', {
        noteId: note.noteId,
        noteCollection: note.noteCollection,
        fields,
    });
}

// TODO-1007/1008: clicking ✓ (the card already exists) hands the FULL mine
// payload to the host, which finds every matching note in Anki and shows an
// action sheet (overwrite which card / add a new duplicate / view & open in
// Anki). The host returns the post-action {ankiConnect, note} so the button
// can refresh. This replaces the old silent "re-verify then return with no
// feedback" path (TODO-1007 root cause: clicking ✓ did nothing).
//
// [openChooser]（反馈 E0sdqm4h-F / PR #2980 审查）：true = 用户用的是「管理」手势（右键 / 长按 /
// 菜单键 ✓），宿主必须弹选择单；false = 单击，「允许重复」开着时宿主直接再制一张。意图走
// 第二个桥参数，不混进制卡 payload。
// [buttonLabel]：点的是哪颗制卡方案按钮（操作单顶上写它的名字与牌组，拍板台 pr5389b）。
async function minedCardAction(expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, openChooser, miningOverrides, buttonLabel) {
    const fields = await buildMinePayload(
        expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, miningOverrides);
    const intent = { openChooser: openChooser === true };
    if (buttonLabel) intent.buttonLabel = buttonLabel;
    return await __fushiPopupBridge.callHandler('minedCardAction', fields, intent);
}

// BUG-3492：卡还在后台写入 Anki（按钮显示「已加入」）时的覆盖请求。宿主收下后排到那次
// 写入之后、落地自动覆盖，回 {accepted, message}；没接这根桥的宿主回 null / accepted:false。
async function queueOverwrite(expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, miningOverrides) {
    const fields = await buildMinePayload(
        expression, reading, frequencies, pitches, rules, matched, entryIndex, popupSelectionText, miningOverrides);
    return await __fushiPopupBridge.callHandler('queueOverwrite', fields);
}

// BUG-1064 —— app 外表面的「卡片已在 Anki 中」操作面板（IN-PAGE 版）。
//
// 宿主分两类：
//   * 有原生对话框（window.__fushiMinedCardActionNative）：app 内的三个
//     dictionary_popup_webview 表面。点 ✓ 照旧交给 `minedCardAction` 宿主 handler，
//     由 Flutter 弹居中对话框（BUG-1040），本段代码完全不参与。
//   * 没有原生对话框：Windows app 外的裸 WebView2 表面（剪贴板面板 / 瞬态查词窗）与
//     浏览器扩展。它们的 `minedCardAction` 只会立刻拿到 null——主窗在别的程序后面，
//     Flutter 对话框呈现不出来。旧代码把这个 null 当作「宿主已处理」，于是点已制卡的
//     ✓ 什么都不发生（用户报「app 外重复制卡点击没反应」）。改为在弹窗自己的 WebView
//     里画同一套选择：覆写哪张 / 在 Anki 中打开 / 新增为重复卡 / 取消。
//
// 数据与副作用仍然全部在宿主：命中列表走 `findMinedMatches`（repo.findMatchingNotes）、
// 打开卡片走 `openMinedNote`（repo.openNoteInAnki），覆写与新增复用既有的
// `updateEntry` / `mineEntry` 两根桥——本面板不新增任何写路径。

const MINED_ACTION_OPEN_CLASS = 'mined-action-open';

// ── 弹窗内联按钮的「次级动作」手势：唯一的绑定口 ─────────────────────────────────
// 已制卡 ✓ 的管理选择单、♪ 的选源菜单都是「单击做主动作、长按 / 右键 / 菜单键打开次级
// 菜单」。这套手势以前在两处各抄一份，而且长按只认 touch / pen：桌面鼠标按住不放什么都
// 不发生，可两处的提示（「右键或长按」）对所有平台都这么写（反馈 3UHYaFPP8g）。现在
// 只在这里定义一次，三种输入同一语义：
//   - 长按：触屏 / 触控笔 / **鼠标主键**按住 ≥ POPUP_LONG_PRESS_MS 且未移出容差 → 打开；
//     随后内核补发的那次 click 由按钮自己的 onclick 按 data-fushi-suppress-click 吞掉；
//   - 右键：contextmenu（Android 长按也会派发它：长按计时已打开过时只吞原生菜单）；
//   - 键盘：按钮聚焦时 ContextMenu 键 / Shift+F10（打开后焦点进菜单首项）。
// [isActive]：此刻是否提供次级菜单（未制卡的「+」不提供，原生菜单与单击照常）。
// [isOpen]：菜单已开着时右键只吞原生菜单、不重复打开。
// [isActive](e)：这一下按压归不归次级动作（e = 触发它的 pointer / contextmenu / 键盘事件）。
// [open]({focusFirst})：打开次级菜单；可以是 async——返回的 Promise 由这里统一接住，失败经
//   __fushiReportJsError 按「secondaryAction」上报，调用方不必各自处理（也不许丢掉返回值）。
// 新增「长按 / 右键」次级动作的弹窗按钮一律走这里，不再自己挂 pointerdown 计时。
const POPUP_LONG_PRESS_MS = 450;
const POPUP_LONG_PRESS_MOVE_TOLERANCE_PX = 10;
function isPopupLongPressPointer(e) {
    if (e.pointerType === 'touch' || e.pointerType === 'pen') return true;
    // 鼠标只认主键（button 0）；右键走 contextmenu，中键 / 侧键不归这里。
    return e.pointerType === 'mouse' && e.button === 0;
}
function bindPopupSecondaryActionTriggers(button, { isActive, isOpen, open }) {
    // 长按打开菜单后，内核随抬手补发的那次 click 不算点按。只认指针点出来的 click 事件
    // （detail ≥ 1）：程序回点（fushiPopupMineEntryByIndex 直接调 onclick、菜单里的 node.click()）
    // 和键盘激活不是那次抬手，照常执行。触屏长按后有的内核根本不补发 click，标记会一直留到下次按下。
    const activate = button.onclick;
    button.onclick = function (e) {
        if (e && e.detail !== 0 && button.dataset.fushiSuppressClick === '1') {
            delete button.dataset.fushiSuppressClick;
            return undefined;
        }
        return activate.call(button, e);
    };
    const active = typeof isActive === 'function' ? isActive : () => true;
    const alreadyOpen = typeof isOpen === 'function' ? isOpen : () => false;
    const invokeOpen = async (options) => {
        try {
            await open(options);
        } catch (e) {
            window.__fushiReportCaughtError('secondaryAction', e);
        }
    };
    let pressTimer = 0;
    let pressStart = null;
    const cancelPress = () => {
        if (pressTimer) clearTimeout(pressTimer);
        pressTimer = 0;
        pressStart = null;
    };
    button.addEventListener('pointerdown', (e) => {
        // 长按后有的内核不再派发 click：残留的吞点击标记在下一次按下时作废。
        delete button.dataset.fushiSuppressClick;
        cancelPress();
        if (!isPopupLongPressPointer(e) || !active(e)) return;
        pressStart = { x: e.clientX, y: e.clientY };
        pressTimer = setTimeout(() => {
            pressTimer = 0;
            pressStart = null;
            if (!active(e)) return;
            button.dataset.fushiSuppressClick = '1';
            void invokeOpen({ focusFirst: false });
        }, POPUP_LONG_PRESS_MS);
    });
    button.addEventListener('pointermove', (e) => {
        if (!pressStart) return;
        if (Math.abs(e.clientX - pressStart.x) > POPUP_LONG_PRESS_MOVE_TOLERANCE_PX ||
            Math.abs(e.clientY - pressStart.y) > POPUP_LONG_PRESS_MOVE_TOLERANCE_PX) {
            cancelPress();
        }
    });
    button.addEventListener('pointerup', cancelPress);
    button.addEventListener('pointercancel', cancelPress);
    button.addEventListener('pointerleave', cancelPress);
    button.addEventListener('contextmenu', (e) => {
        if (!active(e)) return;
        e.preventDefault();
        e.stopPropagation();
        // 长按计时已经打开过 / 菜单正开着：只吞掉原生菜单，不重复打开。
        if (button.dataset.fushiSuppressClick === '1' || alreadyOpen()) return;
        cancelPress();
        if (e.pointerType === 'touch' || e.pointerType === 'pen') {
            button.dataset.fushiSuppressClick = '1';
        }
        void invokeOpen({ focusFirst: false });
    });
    button.addEventListener('keydown', (e) => {
        const isMenuKey = e.key === 'ContextMenu' || (e.key === 'F10' && e.shiftKey);
        if (!isMenuKey || !active(e)) return;
        e.preventDefault();
        e.stopPropagation();
        void invokeOpen({ focusFirst: true });
    });
}

// 反馈 E0sdqm4h-F / PR #2980 审查：已制卡 ✓ 的「管理」手势（右键 / 长按 / 菜单键，手势本身
// 见 bindPopupSecondaryActionTriggers）永远弹覆写 / 新增 / 查看的选择单。单击在「允许重复」
// 开着时直接新增，覆写指定旧卡 / 查看就只剩这条入口，所以它对所有宿主、不论设置都在。
// 未制卡时：一键「+」打开制卡菜单（牌组 / 制卡方案 / 高级制卡，85-mine-menu.js）；带详情的方案
// 按钮的**触屏**长按（拍板台 pr5389b）把「这颗按钮做什么」的提示钉住——触屏没有悬停——松手不制卡，
// 再点一下才制。都给不出时不拦，原生菜单照常。
function bindMinedCardManageTriggers(button, openManage) {
    const touch = (e) => !!e && (e.pointerType === 'touch' || e.pointerType === 'pen');
    const mined = () => button.dataset.mined === '1';
    const hasMenu = () => button.classList.contains('mine-button') && __fushiMineMenuAvailable(button);
    bindPopupSecondaryActionTriggers(button, {
        isActive: (e) => button.dataset.mining !== '1' &&
            (mined() || hasMenu() || (touch(e) && __fushiTipDetailsOf(button) !== null)),
        isOpen: () => __fushiMineMenuIsOpen(button),
        open: () => {
            if (mined()) return openManage();
            return hasMenu() ? __fushiOpenMineMenu(button) : __fushiShowButtonTip(button, { pinned: true });
        },
    });
}

// 这个宿主能不能覆写 / 查看已有的卡。浏览器扩展随查重回包现答（取决于连着的 app 版本与制卡
// 后端）；其余宿主只回布尔，一直都能。
let minedCardsManageable = true;

// 查重（画 ✓/+ 的唯一判据）：回布尔，顺带记下宿主说的 manageable。
async function checkMinedCard(args) {
    const reply = await __fushiPopupBridge.callHandler('duplicateCheck', args);
    if (!reply || typeof reply !== 'object') return reply;
    minedCardsManageable = reply.manageable === true;
    return reply.duplicate === true;
}

// ✓ 上的提示只写这个宿主真的做得到的事（反馈 NRFGJuBBVY：扩展此前照抄「覆写 / 查看」，点开
// 却只有「新增为重复卡 / 取消」）。
function minedManageHint() {
    return minedCardsManageable
        ? (window.i18nMinedManageHint || '右键或长按：覆写 / 查看已有卡片')
        : (window.i18nMinedDuplicateHint || '右键或长按：新增为重复卡');
}

// 宿主是否自带原生（Flutter）动作对话框。未注入 = 没有（扩展、以及任何还没接线的
// 表面）→ 走页内面板，绝不静默。
function hasNativeMinedCardAction() {
    return window.__fushiMinedCardActionNative === true && fushiHasBridge('minedCardAction');
}

// 反查 Anki 里这个词的全部命中卡。永不抛：桥抛了就当没有命中，调用方按「卡已不在」
// 走重新制卡（与 app 内 runAnkiMinedCardAction 的 matches.isEmpty 分支同语义）。
// 宿主回的不是数组（null）= 这个宿主**列不出**命中卡（浏览器扩展连着旧版 app / 服务端，或
// 制卡后端做不到）→ 返回 null，与「查了，确实没有」的 [] 区分开（反馈 _3tWQR6J2G）。
//
// 反馈 E0sdqm4h-F：宿主回 {mineNew:true} = 单击（[openChooser] 不为 true）且「允许重复」
// 开着——与 app 内 runAnkiMinedCardAction 同一判据（Dart 侧 ankiMinedTapMinesNewDirectly，
// 扩展经 /api/duplicate 的 allowDuplicates 位），返回 MINED_TAP_MINE_NEW，调用方不弹面板、
// 直接再制一张。
const MINED_TAP_MINE_NEW = 'mineNew';
async function findMinedMatches(expression, reading, openChooser, overrides) {
    try {
        const args = { expression, reading, openChooser: openChooser === true };
        // 制卡方案按钮（拍板台 b1JDe8McbS）：按方案的卡组 / 笔记类型 / 第一字段反查。
        if (overrides && typeof overrides === 'object') args.overrides = overrides;
        const reply = await __fushiPopupBridge.callHandler('findMinedMatches', args);
        if (reply && !Array.isArray(reply) && reply.mineNew === true) return MINED_TAP_MINE_NEW;
        if (!Array.isArray(reply)) return null;
        return reply
            .map((row) => ({
                note: noteHandleOf(row),
                preview: (row && typeof row.preview === 'string') ? row.preview : '',
                canSwapMainDefinition: !!row && row.canSwapMainDefinition === true,
                canUndoMainDefinition: !!row && row.canUndoMainDefinition === true,
                canUndoOverwrite: !!row && row.canUndoOverwrite === true,
            }))
            .filter((row) => row.note !== null);
    } catch (_) {
        return [];
    }
}

// 在 Anki 中打开一张卡（AnkiConnect guiBrowse / AnkiDroid ACTION_VIEW）。返回是否成功，
// 失败时面板就地显示提示而不是假装成功。
async function openMinedNoteInAnki(note) {
    try {
        return await __fushiPopupBridge.callHandler('openMinedNote', {
            noteId: note.noteId,
            noteCollection: note.noteCollection,
        }) === true;
    } catch (_) {
        return false;
    }
}

// 本词条里有释义的词典，按弹窗顺序（与制卡导出的逐词典释义 constructGlossaryFields 同一来源）。
function mainDefinitionDictionariesFor(entry) {
    const glossaries = entry && Array.isArray(entry.glossaries) ? entry.glossaries : [];
    return [...new Set(glossaries
        .filter((g) => !isRedirectGlossary(g))
        .map((g) => g.dictionary)
        .filter((name) => typeof name === 'string' && name))];
}

// 已有卡一行里的「换主释义」（拍板 b3m0LAqu-p）：按钮展开词典列表，点哪本就把卡上的主释义
// 换成哪本；换过之后出「撤销」。写卡与撤销都在宿主（桥 swapMainDefinition，与 app 内对话框
// 同一处），这里只画。词典列表画成页内按钮而不是 <select>：覆盖窗平时不激活，系统下拉框是
// 另一个窗口，点它会被当成点卡外。
function createMainDefinitionSwap(note, swap, { buttons, isBusy, setBusy }) {
    const status = el('div', { className: 'mined-action-subtitle mined-definition-status' });
    status.style.display = 'none';
    const list = el('div', { className: 'mined-definition-list' });
    if (__fushiPopupReducedMotion()) list.classList.add('no-motion');
    list.style.display = 'none';
    const undoBtn = el('button', {
        className: 'mined-action-btn ghost mined-definition-undo',
        textContent: window.i18nMainDefinitionUndo || '撤销',
        onclick: () => run({ undo: true }),
    });
    undoBtn.style.display = note.canUndoMainDefinition ? '' : 'none';
    const toggleBtn = el('button', {
        className: 'mined-action-btn ghost mined-definition-toggle',
        textContent: window.i18nMainDefinitionChange || '换主释义',
        onclick: () => {
            if (isBusy()) return;
            setOpen(list.style.display === 'none');
        },
    });
    const setOpen = (open) => {
        list.style.display = open ? '' : 'none';
        toggleBtn.setAttribute('aria-expanded', open ? 'true' : 'false');
    };
    setOpen(false);
    const run = async (request) => {
        if (isBusy()) return;
        setBusy(true);
        let reply = null;
        try {
            reply = await swap.run(note.note, request);
        } catch (e) {
            window.__fushiReportCaughtError('swapMainDefinition', e);
        }
        setBusy(false);
        const ok = !!reply && reply.ok === true;
        status.textContent = (reply && typeof reply.message === 'string' && reply.message)
            || window.i18nMinedActionFailed || '操作失败';
        status.classList.toggle('failed', !ok);
        status.style.display = '';
        if (reply) undoBtn.style.display = reply.canUndo === true ? '' : 'none';
        if (ok) setOpen(false);
    };
    swap.dictionaries.forEach((dictionary) => {
        const btn = el('button', {
            className: 'mined-action-btn ghost mined-definition-choice',
            textContent: dictionary,
            onclick: () => run({ dictionary }),
        });
        buttons.push(btn);
        list.appendChild(btn);
    });
    buttons.push(toggleBtn, undoBtn);
    return { toggleBtn, undoBtn, list, status };
}

// 已有卡一行里的「撤销上次覆写」（反馈 NRFGJuBBVY）：宿主还留着覆写前的内容时才出。结果就地
// 说，不结束面板。
function createOverwriteUndo(note, { buttons, isBusy, setBusy }) {
    const status = el('div', { className: 'mined-action-subtitle mined-definition-status' });
    status.style.display = 'none';
    const button = el('button', {
        className: 'mined-action-btn ghost mined-overwrite-undo',
        textContent: window.i18nMinedUndoOverwrite || '撤销上次覆写',
        onclick: async () => {
            if (isBusy()) return;
            setBusy(true);
            let reply = null;
            try {
                reply = await __fushiPopupBridge.callHandler('undoUpdateEntry', {
                    noteId: note.note.noteId,
                    noteCollection: note.note.noteCollection,
                });
            } catch (e) {
                window.__fushiReportCaughtError('undoUpdateEntry', e);
            }
            setBusy(false);
            status.textContent = (reply && typeof reply.message === 'string' && reply.message)
                || window.i18nMinedActionFailed || '操作失败';
            status.classList.toggle('failed', !(reply && reply.ok === true));
            status.style.display = '';
            if (reply) button.style.display = reply.canUndo === true ? '' : 'none';
        },
    });
    buttons.push(button);
    return { button, status };
}

// 渲染页内操作面板，resolve 用户的选择：
//   {action:'cancel'} / {action:'duplicate'} / {action:'overwrite', note}
// 「在 Anki 中打开」就地执行、不结束面板（用户可能只是想先看一眼再决定覆写）。
// 与 app 内对话框一致：点遮罩不关闭（制卡/覆写有副作用，误触不该丢掉整次操作），
// 只有「取消」与 Esc 能取消。
function showMinedCardActionPanel(matches, options) {
    return new Promise((resolve) => {
        // 弹窗是否拥有整个文档：app 内/app 外都是独立的 popup.html 文档（true）；
        // 浏览器扩展把同一份 popup.js 注入到宿主页面的 shadow root 里（__fushiRoot），
        // 那里的 <html> 是别人的页面，既不该被我们挂 class，也没有窗口高度问题。
        const ownsDocument = !window.__fushiRoot;
        const rootEl = document.documentElement;
        const panel = uiText(el('div', { className: 'mined-action-panel' }));
        const backdrop = el('div', { className: 'mined-action-backdrop' }, [panel]);
        let settled = false;
        let busy = false;

        const onKey = (e) => {
            if (e.key === 'Escape' || e.key === 'Esc') {
                // 面板自己吃掉 Esc：否则会冒泡到弹窗的关闭处理器，把整个查词窗一起关了。
                e.preventDefault();
                e.stopPropagation();
                if (!busy) finish({ action: 'cancel' });
            }
        };
        // BUG-1269：宿主页面（阅读器/漫画/视频）往弹窗里装了一座 capture 阶段的输入桥，
        // 把绑到「关闭词典」等动作的键与鼠标键交回宿主。那座桥在 onLoadStop 就注册，比
        // 本面板的 capture 监听早得多——不声明「模态开着」它就会抢在上面这个 onKey 前面
        // 吃掉 Esc，于是用户想关面板却把整个查词窗关了（正是上面那行注释要防的事）。
        // 深度计数而非布尔：面板可能叠开（↗ 多卡选择套在 ✓ 操作单之上）。
        window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
        const finish = (result) => {
            if (settled) return;
            settled = true;
            window.__fushiPopupModalDepth =
                Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
            document.removeEventListener('keydown', onKey, true);
            backdrop.remove();
            if (ownsDocument) rootEl.classList.remove(MINED_ACTION_OPEN_CLASS);
            resolve(result);
        };

        // 面板内的指针事件绝不能冒泡到 document——popup.js 的 document 点击处理器会
        // 把「点空白」理解成关闭弹窗，那样点面板等于关窗。
        ['click', 'mousedown', 'pointerdown', 'touchstart'].forEach((type) => {
            backdrop.addEventListener(type, (e) => { e.stopPropagation(); }, false);
        });

        const buttons = [];
        const setBusy = (value) => {
            busy = value;
            panel.classList.toggle('busy', value);
            buttons.forEach((btn) => { btn.disabled = value; });
        };
        const error = el('div', { className: 'mined-action-error' });
        error.style.display = 'none';
        const showError = (msg) => {
            error.textContent = msg;
            error.style.display = '';
        };

        panel.appendChild(el('div', {
            className: 'mined-action-title',
            textContent: window.i18nMinedCardTitle || '卡片已在 Anki 中',
        }));
        if (options && options.target) {
            panel.appendChild(el('div', { className: 'mined-action-target' }, [
                el('strong', { textContent: options.target.label }),
                el('span', {
                    textContent: [options.target.deckLabel, options.target.deck].join(' '),
                }),
            ]));
        }
        const subtitle = (matches.length > 1)
            ? (window.i18nMinedMultipleMatches || '{count} 张匹配的卡片')
                .replace('{count}', String(matches.length))
            : (window.i18nMinedCardSubtitle || '选择对这张已存在的卡片做什么。');
        panel.appendChild(el('div', { className: 'mined-action-subtitle', textContent: subtitle }));

        const list = el('div', { className: 'mined-action-list' });
        matches.forEach((note) => {
            const row = el('div', { className: 'mined-action-row' });
            row.appendChild(el('div', {
                className: 'mined-action-preview',
                textContent: note.preview || ('#' + note.note.noteId),
            }));
            const rowButtons = el('div', { className: 'mined-action-row-buttons' });
            const overwriteBtn = el('button', {
                className: 'mined-action-btn ghost',
                textContent: window.i18nMinedActionOverwrite || '覆写这张卡',
                onclick: () => {
                    if (busy) return;
                    setBusy(true);
                    finish({ action: 'overwrite', note: note.note });
                },
            });
            const viewBtn = el('button', {
                className: 'mined-action-btn ghost',
                textContent: window.i18nMinedActionView || '查看 / 在 Anki 中打开',
                onclick: async () => {
                    if (busy) return;
                    setBusy(true);
                    const ok = await openMinedNoteInAnki(note.note);
                    setBusy(false);
                    if (ok) {
                        finish({ action: 'cancel' });
                    } else {
                        showError(window.i18nMinedOpenFailed || '无法在 Anki 中打开这张卡片。');
                    }
                },
            });
            buttons.push(viewBtn);
            buttons.push(overwriteBtn);
            if (fushiHasBridge('updateEntry')) rowButtons.appendChild(overwriteBtn);
            if (fushiHasBridge('openMinedNote')) rowButtons.appendChild(viewBtn);
            row.appendChild(rowButtons);
            if (note.canUndoOverwrite && fushiHasBridge('undoUpdateEntry')) {
                const undo = createOverwriteUndo(note, { buttons, isBusy: () => busy, setBusy });
                rowButtons.appendChild(undo.button);
                row.appendChild(undo.status);
            }
            const swap = options && options.mainDefinition;
            if (note.canSwapMainDefinition && swap && swap.dictionaries.length &&
                fushiHasBridge('swapMainDefinition')) {
                const ui = createMainDefinitionSwap(
                    note, swap, { buttons, isBusy: () => busy, setBusy });
                rowButtons.appendChild(ui.toggleBtn);
                rowButtons.appendChild(ui.undoBtn);
                row.appendChild(ui.list);
                row.appendChild(ui.status);
            }
            list.appendChild(row);
        });
        panel.appendChild(list);
        panel.appendChild(error);

        const actions = el('div', { className: 'mined-action-actions' });
        const cancelBtn = el('button', {
            className: 'mined-action-btn ghost',
            textContent: window.i18nMinedActionCancel || '取消',
            onclick: () => { if (!busy) finish({ action: 'cancel' }); },
        });
        const duplicateBtn = el('button', {
            className: 'mined-action-btn filled',
            textContent: window.i18nMinedActionAddDuplicate || '新增为重复卡',
            onclick: () => {
                if (busy) return;
                setBusy(true);
                finish({ action: 'duplicate' });
            },
        });
        buttons.push(cancelBtn);
        actions.appendChild(cancelBtn);
        buttons.push(duplicateBtn);
        actions.appendChild(duplicateBtn);
        panel.appendChild(actions);

        // 瞬态查词窗的窗口高度会被收缩到卡片内容高度（host measureAndReport），矮卡片
        // 下面板会被窗口下沿裁掉。开面板时给 <html> 挂 class，popup.css 借它撑出最小
        // 高度，host 的下一次测量就把窗口放大到够放面板（面板关掉即恢复）。
        if (ownsDocument) rootEl.classList.add(MINED_ACTION_OPEN_CLASS);
        __fushiThemedOverlayParent().appendChild(backdrop);
        document.addEventListener('keydown', onKey, true);
        duplicateBtn.focus();
    });
}

// =====================================================================
// 跨应用语音缓存 · 制卡前试听 + 调起止（拍板 design-cross-app-audio-trim-ui，方案 A）。
//
// 应用外查词卡（电脑端 WebView2 覆盖窗 / Android 查词窗）一键「+」带的句子音频是宿主从
// 「查词前最近 30 秒的其他 app 声音」里自动截的最后一句。这里在「+」旁给一颗「调整句子
// 音频」：在**这张卡自己的 WebView 里**画波形、拖起止、试听，确认后照常回点本词条的
// 「+」——不唤起主窗口、不抢游戏的前台焦点（方案 B 会把全屏游戏切到后台）。
//
// 宿主只出两根只读桥：crossAppAudioAvailable（这次查词有没有录到声音）与
// crossAppAudioPreview（波形柱高 + 自动截句区间 + 16 kHz 单声道 WAV data URL）。用户拖出
// 的起止以**相对自动截句的偏移**写进本次制卡 payload 的 miningOverrides（与 app 内「高级
// 制卡」同一 wire 键 MiningRequestOverrides.audioStartDeltaMs / audioEndDeltaMs），宿主
// 制卡时从同一份快照重算默认区间再加偏移——没有新的写路径。
// =====================================================================

// 拖动 / 方向键的基础粒度（毫秒）：与高级制卡 kAdvancedMiningAudioDragSnapMs 同值。
const CROSS_APP_AUDIO_SNAP_MS = 10;
// 方向键一步（毫秒）；Shift ×10 粗调、Ctrl / ⌘ 降到 CROSS_APP_AUDIO_SNAP_MS 细调。
const CROSS_APP_AUDIO_KEY_STEP_MS = 50;
// 端点命中容差（CSS px，单侧）：手指 / 鼠标落在端点两侧这么宽内算抓住端点。
const CROSS_APP_AUDIO_EDGE_HIT_PX = 14;
// 瞬态查词窗会把窗口高度收缩到卡片内容高度：面板开着时给 <html> 挂它，popup.css 撑出
// 最小高度，host 下一次测量就把窗口放大到够放面板（同 mined-action-open）。
const CROSS_APP_AUDIO_OPEN_CLASS = 'crossapp-audio-open';
const CROSS_APP_SENTENCE_OPEN_CLASS = 'crossapp-sentence-open';

// 本次渲染的「有没有录到声音」探测（每次 renderPopup 重置：新的查词 = 新的快照）。
let __fushiCrossAppAudioProbe = null;

function __fushiResetCrossAppAudioProbe() {
    __fushiCrossAppAudioProbe = null;
}

function crossAppAudioAvailable() {
    if (window.__fushiCrossAppAudioHost !== true) return Promise.resolve(false);
    if (!__fushiCrossAppAudioProbe) {
        __fushiCrossAppAudioProbe = Promise.resolve()
            .then(() => __fushiPopupBridge.callHandler('crossAppAudioAvailable'))
            .then((ok) => ok === true)
            .catch((err) => {
                // 探测失败（桥没注册 / 宿主抛错）按「没录到」处理，但原因要留痕。
                console.error('crossAppAudioAvailable probe failed', err);
                return false;
            });
    }
    return __fushiCrossAppAudioProbe;
}

// 区间几何（纯函数，node 单测直接调）：把 [startMs, endMs] 夹进 [0, totalMs]，并保证
// 不短于 minClipMs——拖哪一端就只动哪一端，另一端原地不动；'move' 保持长度整体平移。
function crossAppAudioClampRange(range, totalMs, minClipMs, moving) {
    const total = Math.max(0, Math.round(totalMs));
    const minLen = Math.min(Math.max(1, Math.round(minClipMs)), total);
    let start = Math.round(range.startMs);
    let end = Math.round(range.endMs);
    if (moving === 'start') {
        start = Math.max(0, Math.min(start, end - minLen));
    } else if (moving === 'end') {
        end = Math.min(total, Math.max(end, start + minLen));
    } else {
        const len = Math.max(minLen, Math.min(end - start, total));
        start = Math.max(0, Math.min(start, total - len));
        end = start + len;
    }
    start = Math.max(0, Math.min(start, total));
    end = Math.max(start, Math.min(end, total));
    return { startMs: start, endMs: end };
}

// 用户选区 → 写进 payload 的覆盖项（相对自动截句的偏移；两端都没动 = null，等价一键「+」）。
function crossAppAudioOverrides(defaultRange, chosen) {
    const startDelta = Math.round(chosen.startMs - defaultRange.startMs);
    const endDelta = Math.round(chosen.endMs - defaultRange.endMs);
    if (startDelta === 0 && endDelta === 0) return null;
    const out = {};
    if (startDelta !== 0) out.audioStartDeltaMs = startDelta;
    if (endDelta !== 0) out.audioEndDeltaMs = endDelta;
    return out;
}

// 「本次跳过句子音频」的覆盖项（拍板 Z0DtSVYC7A）：只作用于这一笔制卡，不改任何设置。
function crossAppAudioSkipOverrides() {
    return { omitAudio: true };
}

function crossAppAudioFormatSeconds(ms) {
    return (Math.max(0, ms) / 1000).toFixed(2) + 's';
}

// 词条在本卡里的稳定 DOM 序（:scope > .entry），与 fushiPopupMineEntryByIndex 同一套索引。
function __fushiEntryIndexOf(node) {
    const entryEl = node && node.closest ? node.closest('.entry') : null;
    if (!entryEl || !entryEl.parentNode) return 0;
    const siblings = entryEl.parentNode.querySelectorAll(':scope > .entry');
    const idx = Array.prototype.indexOf.call(siblings, entryEl);
    return idx < 0 ? 0 : idx;
}

// 「+」旁的入口。宿主可能有跨应用语音（__fushiCrossAppAudioHost）时才建；先隐藏，探测到
// 这次查词真的录到了声音才淡入——没开缓存 / 查的是 app 内文字时永远不出现。
function buildCrossAppAudioButton() {
    const i18n = window.i18nCrossAppAudio || {};
    const button = el('button', {
        // 外观借「高级制卡」那颗 tonal 圆钮（M3E / Apple / 墨水屏三套已在 popup.css 写好）。
        className: 'inline-action-button ctx-adjust-button crossapp-audio-button',
        // BUG-3210：确认后经 fushiPopupMineEntryByIndex 回点「+」，那条路没有 pointerdown，
        // 选区只能在这里快照。
        onpointerdown: () => { snapshotSelection(); },
        ontouchstart: () => { snapshotSelection(); },
        onclick: () => {
            openCrossAppAudioPanel(__fushiEntryIndexOf(button));
        },
    });
    setButtonIcon(button, 'graphicEq');
    if (__fushiPopupReducedMotion()) button.classList.add('no-motion');
    setInlineButtonTip(button, i18n.button || '');
    // 不用 hidden 属性：.inline-action-button 自带 display，会盖掉 [hidden]。
    button.style.display = 'none';
    crossAppAudioAvailable().then((ok) => {
        if (!ok || button.isConnected === false) return;
        button.style.display = '';
        button.classList.add('crossapp-audio-revealed');
        __fushiScheduleHeadLayout(button);
    });
    return button;
}

// 反馈 uEnwXmBIR0：应用外查词卡「编辑例句后制卡」。点了带 {editSentence: true} 回点同一颗
// 「+」（fushiPopupMineEntryByIndex，制卡桥仍只此一处调用）：宿主先弹编辑框让用户改例句，
// 改完照常走这张卡的制卡路径，截图 / 句子音频由宿主照旧带上；在编辑框里取消 = 不制这张卡。
// 编辑框在哪：宿主接了 cardTextInput（Windows / macOS 覆盖窗能临时把键盘交给这张卡，拍板
// 7kbmnugTRi-window）就画在下面的面板里；没接的（Android 查词窗、Linux）由宿主弹自己的对话框。
function buildSentenceEditButton() {
    const button = el('button', {
        className: 'inline-action-button ctx-adjust-button sentence-edit-button',
        // BUG-3210：回点「+」那条路没有 pointerdown，选区只能在这里快照。
        onpointerdown: () => { snapshotSelection(); },
        ontouchstart: () => { snapshotSelection(); },
        onclick: () => {
            const idx = __fushiEntryIndexOf(button);
            crossAppAudioAvailable().then(hasAudio => openCrossAppAudioPanel(idx, true, hasAudio));
        },
    });
    setButtonIcon(button, 'editNote');
    if (__fushiPopupReducedMotion()) button.classList.add('no-motion');
    setInlineButtonTip(button, window.i18nSentenceEdit || '');
    return button;
}

// 「复制当前句」：宿主（window.__fushiCopySentenceHost 为真时）把本次查词所在的那一句写进
// 系统剪贴板并给 toast。句子在宿主那一侧（popup 不知道当前句），这里只发信号；
// 宿主没接这根桥的表面不会注入门控，按钮就不建。
function buildCopySentenceButton() {
    const button = el('button', {
        className: 'inline-action-button ctx-adjust-button copy-sentence-button',
        onclick: async () => {
            if (button.dataset.busy === '1') return;
            button.dataset.busy = '1';
            try {
                await __fushiPopupBridge.callHandler('copySentence');
            } catch (e) {
                console.error('copySentence failed', e);
            } finally {
                button.dataset.busy = '';
            }
        },
    });
    setButtonIcon(button, 'copy');
    if (__fushiPopupReducedMotion()) button.classList.add('no-motion');
    setInlineButtonTip(button, window.i18nCopySentence || '');
    return button;
}

function __fushiDecodeDataUrlBytes(dataUrl) {
    const comma = dataUrl.indexOf(',');
    const binary = atob(dataUrl.slice(comma + 1));
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return bytes;
}

// 试听器：Web Audio 按样本精确地只播 [start, end)（<audio> 的 timeupdate 一秒只有几次，
// 停点会越过终点几百毫秒）。没有 Web Audio 的宿主退回 <audio>。
function createCrossAppAudioPlayer(dataUrl, onStateChange) {
    const Ctx = window.AudioContext || window.webkitAudioContext;
    let ctx = null;
    let bufferPromise = null;
    let source = null;
    let fallback = null;
    let fallbackStop = null;
    let playing = null; // {startMs, endMs, t0}
    // 试听请求代号（HBK-AUDIT-212）：play() 在第一次 await 之前就领号、登记为当前请求
    // （pendingId）；stop()——含换范围、关面板——让号作废。解码 / resume / <audio>.play()
    // 回来时号已不是当前的，那次试听就此作罢：任何时刻最多只有一段在响，「停止」停的就是它。
    // 以前播放对象要等解码完才登记，解码期间换范围再点试听会排进第二个 BufferSource。
    let requestId = 0;
    let pendingId = 0; // 0 = 没有等待中的试听
    const volume = typeof window.lookupAudioVolume === 'number' ? window.lookupAudioVolume : 1;

    function settle() {
        playing = null;
        onStateChange(false);
    }

    function stop() {
        requestId++;
        pendingId = 0;
        if (source) {
            const node = source;
            source = null;
            node.onended = null;
            try { node.stop(); } catch (_) { /* 已停 */ }
        }
        if (fallback) {
            fallback.pause();
            if (fallbackStop) fallback.removeEventListener('timeupdate', fallbackStop);
            fallbackStop = null;
        }
        if (playing) settle();
    }

    async function play(startMs, endMs) {
        stop();
        const id = ++requestId;
        pendingId = id;
        try {
            await startPlayback(id, startMs, endMs);
        } finally {
            if (pendingId === id) pendingId = 0;
        }
    }

    // 只在 id 仍是当前请求时出声；等待期间被 stop / 新的 play 取代就静默放弃。
    async function startPlayback(id, startMs, endMs) {
        const superseded = () => id !== requestId;
        if (Ctx) {
            if (!ctx) ctx = new Ctx();
            if (!bufferPromise) {
                bufferPromise = ctx.decodeAudioData(__fushiDecodeDataUrlBytes(dataUrl).buffer);
            }
            const buffer = await bufferPromise;
            if (superseded() || !ctx) return; // 解码途中被取代 / 面板已关
            if (ctx.state === 'suspended') {
                await ctx.resume();
                if (superseded() || !ctx) return;
            }
            const node = ctx.createBufferSource();
            node.buffer = buffer;
            const gain = ctx.createGain();
            gain.gain.value = volume;
            node.connect(gain);
            gain.connect(ctx.destination);
            node.onended = () => {
                if (source === node) {
                    source = null;
                    settle();
                }
            };
            source = node;
            playing = { startMs, endMs, t0: ctx.currentTime };
            node.start(0, startMs / 1000, Math.max(0.01, (endMs - startMs) / 1000));
            onStateChange(true);
            return;
        }
        if (!fallback) fallback = new Audio(dataUrl);
        fallback.volume = Math.max(0, Math.min(1, volume));
        fallback.currentTime = startMs / 1000;
        fallbackStop = () => {
            if (fallback && fallback.currentTime * 1000 >= endMs) stop();
        };
        fallback.addEventListener('timeupdate', fallbackStop);
        playing = { startMs, endMs, t0: null };
        try {
            await fallback.play();
        } catch (err) {
            // 等待期间被 stop() 暂停：play() 以 AbortError 收场，这是取消不是失败。
            if (superseded()) return;
            throw err;
        }
        if (superseded()) return;
        onStateChange(true);
    }

    // 当前播放头（毫秒，快照时间轴）；没在播返回 null。
    function positionMs() {
        if (!playing) return null;
        if (ctx && playing.t0 !== null) {
            return Math.min(playing.endMs, playing.startMs + (ctx.currentTime - playing.t0) * 1000);
        }
        return fallback ? fallback.currentTime * 1000 : null;
    }

    function dispose() {
        stop();
        if (ctx) {
            try { ctx.close(); } catch (_) { /* 已关 */ }
            ctx = null;
        }
        fallback = null;
    }

    return {
        play,
        stop,
        positionMs,
        dispose,
        isPlaying: () => playing !== null,
        // 在响或还在等解码：换范围时两种都要停（后者是作废那次等待中的试听）。
        isActive: () => playing !== null || pendingId !== 0,
    };
}

// 画波形：选区外的柱子淡、选区里的实；柱高取每个柱位覆盖的峰值。颜色取 canvas 的
// CSS color（popup.css 按 M3E / 默认主题给主色），不在 JS 里写死。
function drawCrossAppAudioWave(canvas, peaks, totalMs, range) {
    const ratio = window.devicePixelRatio || 1;
    const width = canvas.clientWidth;
    const height = canvas.clientHeight;
    if (width <= 0 || height <= 0) return;
    if (canvas.width !== Math.round(width * ratio)) canvas.width = Math.round(width * ratio);
    if (canvas.height !== Math.round(height * ratio)) canvas.height = Math.round(height * ratio);
    const g = canvas.getContext('2d');
    if (!g) return;
    g.setTransform(ratio, 0, 0, ratio, 0, 0);
    g.clearRect(0, 0, width, height);
    const barStep = 3;
    const columns = Math.max(1, Math.floor(width / barStep));
    const startX = totalMs > 0 ? range.startMs / totalMs * width : 0;
    const endX = totalMs > 0 ? range.endMs / totalMs * width : width;
    const mid = height / 2;
    g.fillStyle = getComputedStyle(canvas).color || '#1a73e8';
    for (let c = 0; c < columns; c++) {
        const from = Math.floor(c / columns * peaks.length);
        const to = Math.max(from + 1, Math.floor((c + 1) / columns * peaks.length));
        let peak = 0;
        for (let i = from; i < to && i < peaks.length; i++) peak = Math.max(peak, peaks[i]);
        const x = c * barStep;
        const center = x + barStep / 2;
        const barHeight = Math.max(1, peak * (height - 4));
        g.globalAlpha = (center >= startX && center <= endX) ? 0.95 : 0.3;
        g.fillRect(x, mid - barHeight / 2, barStep - 1, barHeight);
    }
    g.globalAlpha = 1;
}

let __fushiCrossAppPanelClose = null;

// 换词 / 重渲时收掉还开着的面板：它挂在 body 上、不随词条容器清空，留着会把上一个词的
// 草稿（和借来的键盘）带到下一张卡。
function __fushiDismissCrossAppPanel() {
    if (__fushiCrossAppPanelClose) __fushiCrossAppPanelClose();
}

// 卡内句子编辑框（拍板 7kbmnugTRi-window）。覆盖窗平时不拿键盘焦点（不抢正在看的程序），
// 只在编辑期间经 cardTextInput 桥向宿主借：宿主激活这张卡、回这张卡本来要用的句子；收面板 /
// 收起编辑框时还回去，宿主把前台交还原程序。
//   · 句子只填一次，且只填进用户还没动过的框；
//   · 键盘没借到、或中途被别的窗口拿走（卡片钉住时不会关），点一下输入框重新借。
function createCardSentenceEditor(onInput) {
    const field = el('textarea', {
        className: 'crossapp-sentence-field',
        rows: 3,
        'aria-label': window.i18nSentenceEdit || '',
    });
    field.spellcheck = false;
    let active = false;
    let loaded = false;
    let touched = false;
    const request = (on) => Promise.resolve()
        .then(() => __fushiPopupBridge.callHandler('cardTextInput', on));
    const reportFailure = (err) => console.error('cardTextInput failed', err);
    const onBorrowed = (reply) => {
        if (!active) return;
        if (!loaded && reply && typeof reply.sentence === 'string') {
            loaded = true;
            if (!touched) field.value = reply.sentence;
        }
        field.focus();
        onInput();
    };
    // 借不到键盘：句子框照样可用（已有的字能改、面板能提交），只是没有宿主给的原句。
    const borrow = () => {
        request(true)
            .catch((err) => {
                reportFailure(err);
                return null;
            })
            .then(onBorrowed)
            .catch(reportFailure);
    };
    const giveBack = () => {
        request(false).catch(reportFailure);
    };
    field.addEventListener('input', () => {
        touched = true;
        onInput();
    });
    field.addEventListener('pointerdown', () => {
        if (active && typeof document.hasFocus === 'function' && !document.hasFocus()) borrow();
    });
    return {
        field,
        text: () => field.value || '',
        open() {
            if (active) return;
            active = true;
            borrow();
        },
        close() {
            if (!active) return;
            active = false;
            field.blur();
            giveBack();
        },
    };
}

// 打开第 idx 个词条的「调整句子音频」面板。与 showMinedCardActionPanel 同一套模态纪律：
// 点遮罩不关、只有「取消」与 Esc 能取消；面板内指针事件不冒泡到 document（否则被当成
// 「点空白关弹窗」）；开着时声明 __fushiPopupModalDepth（宿主输入桥别抢 Esc）。
// 两个入口（改句子 / 调句子音频）共用这一份草稿。宿主接了 cardTextInput 时句子就在这张
// 面板里改（createCardSentenceEditor），否则只带 {editSentence: true}，由宿主弹它的编辑框。
function openCrossAppAudioPanel(idx, editSentence = false, hasAudio = true) {
    if (__fushiRootNode().querySelector('.crossapp-audio-panel')) return;
    const i18n = window.i18nCrossAppAudio || {};
    const ownsDocument = !window.__fushiRoot;
    const rootEl = document.documentElement;
    const title = (hasAudio ? i18n.title : window.i18nSentenceEdit) || '';
    const panel = uiText(el('div', {
        className: 'mined-action-panel crossapp-audio-panel',
        role: 'dialog',
        'aria-label': title,
    }));
    if (__fushiPopupReducedMotion()) panel.classList.add('no-motion');
    const backdrop = el('div', { className: 'mined-action-backdrop crossapp-audio-backdrop' }, [panel]);
    let settled = false;
    let player = null;
    let rafId = 0;
    let sentence = null;

    const onKey = (e) => {
        // 输入法组词中的 Esc 是取消候选，归输入法（keyCode 229 = 组词期间的按键）。
        if (e.isComposing || e.keyCode === 229) return;
        if (e.key === 'Escape' || e.key === 'Esc') {
            // 面板自己吃掉 Esc：否则会冒泡到弹窗的关闭处理器，把整个查词窗一起关了。
            e.preventDefault();
            e.stopPropagation();
            finish();
        }
    };
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    function finish() {
        if (settled) return;
        settled = true;
        window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
        document.removeEventListener('keydown', onKey, true);
        if (rafId) cancelAnimationFrame(rafId);
        rafId = 0;
        if (player) player.dispose();
        player = null;
        // 先还键盘再制卡：消息按序到宿主，制卡（截图、关窗）时前台已经交还原程序。
        if (sentence) sentence.close();
        backdrop.remove();
        if (__fushiCrossAppPanelClose === finish) __fushiCrossAppPanelClose = null;
        if (ownsDocument) rootEl.classList.remove(CROSS_APP_AUDIO_OPEN_CLASS, CROSS_APP_SENTENCE_OPEN_CLASS);
    }
    __fushiCrossAppPanelClose = finish;
    ['click', 'mousedown', 'pointerdown', 'touchstart'].forEach((type) => {
        backdrop.addEventListener(type, (e) => { e.stopPropagation(); }, false);
    });

    panel.appendChild(el('div', { className: 'mined-action-title', textContent: title }));
    const status = el('div', {
        className: 'mined-action-subtitle crossapp-audio-status',
        textContent: i18n.loading || '',
    });
    panel.appendChild(status);
    const draft = { slot: 'mine', editSentence };
    // 确认制卡的几颗按钮：句子改空了就不许按（要不带例句就别改句子）。
    const mineButtons = [];
    const sentenceBlank = () => sentence !== null && draft.editSentence && !sentence.text().trim();
    const refreshMineButtons = () => {
        for (const button of mineButtons) button.disabled = sentenceBlank();
    };
    const addMineButton = (button) => {
        mineButtons.push(button);
        button.disabled = sentenceBlank();
        return button;
    };
    if (window.__fushiPreMineSentenceEdit === true && fushiHasBridge('cardTextInput')) {
        sentence = createCardSentenceEditor(refreshMineButtons);
    }
    const schemes = (window.__fushiHeaderButtons || {}).schemes || {};
    const submit = async (overrides) => {
        if (settled || sentenceBlank()) return;
        const request = !draft.editSentence ? overrides
            : sentence ? {...overrides, editedSentence: sentence.text().trim()}
                : {...overrides, editSentence: true};
        finish();
        await window.fushiPopupMineEntryByIndex(idx, request, draft.slot);
    };
    if (window.__fushiPreMineSentenceEdit === true) {
        const edit = el('button', {
            className: 'mined-action-btn ghost crossapp-edit-text',
            onclick: () => {
                draft.editSentence = !draft.editSentence;
                paintEdit();
                if (!sentence) return;
                if (draft.editSentence) sentence.open();
                else sentence.close();
            },
        });
        function paintEdit() {
            edit.setAttribute('aria-pressed', String(draft.editSentence));
            edit.textContent = (draft.editSentence ? '✓ ' : '') + window.i18nSentenceEdit;
            if (!sentence) return;
            sentence.field.style.display = draft.editSentence ? '' : 'none';
            if (ownsDocument) rootEl.classList.toggle(CROSS_APP_SENTENCE_OPEN_CLASS, draft.editSentence);
            refreshMineButtons();
        }
        paintEdit();
        panel.appendChild(edit);
        if (sentence) panel.appendChild(sentence.field);
    }
    if (Object.keys(schemes).length) {
        const targets = el('div', {className: 'mined-action-actions'});
        const choices = new Map();
        const choose = (slot) => {
            draft.slot = slot;
            for (const [key, option] of choices) {
                option.classList.toggle('filled', slot === key);
                option.classList.toggle('ghost', slot !== key);
                option.setAttribute('aria-pressed', String(slot === key));
            }
        };
        for (const [slot, scheme] of [['mine', {label: i18n.defaultTarget || '+'}], ...Object.entries(schemes)]) {
            if (!scheme || !scheme.label) continue;
            const option = el('button', {className: 'mined-action-btn', textContent: scheme.label,
                onclick: () => choose(slot)});
            choices.set(slot, option);
            targets.appendChild(option);
        }
        choose('mine');
        panel.appendChild(targets);
    }
    const actions = el('div', { className: 'mined-action-actions' });
    const cancelBtn = el('button', {
        className: 'mined-action-btn ghost',
        textContent: i18n.cancel || '',
        onclick: () => finish(),
    });
    actions.appendChild(cancelBtn);
    // 拍板 Z0DtSVYC7A（方案 b）：查的词本来就没有句子语音时，录环里是刚才别的声音，按次
    // 跳过即可，不必去设置里关掉整个跨应用语音缓存。不依赖试听数据：读取中 / 读不出时也能点。
    // 宿主 prepareSentenceAudio 见 omitAudio 直接不截（与高级制卡「不要句子音频」同一 wire 键）。
    const skipBtn = el('button', {
        className: 'mined-action-btn ghost crossapp-audio-skip',
        textContent: i18n.skip || '',
        onclick: async () => {
            await submit(crossAppAudioSkipOverrides());
        },
    });
    if (hasAudio) actions.appendChild(addMineButton(skipBtn));
    else {
        status.textContent = '';
        actions.appendChild(addMineButton(el('button', {className: 'mined-action-btn filled',
            textContent: i18n.mine || window.i18nSentenceEdit, onclick: () => submit({})})));
    }
    panel.appendChild(actions);

    if (ownsDocument) rootEl.classList.add(CROSS_APP_AUDIO_OPEN_CLASS);
    __fushiThemedOverlayParent().appendChild(backdrop);
    document.addEventListener('keydown', onKey, true);
    if (sentence && draft.editSentence) sentence.open();
    else cancelBtn.focus();

    if (!hasAudio) return;
    Promise.resolve()
        .then(() => __fushiPopupBridge.callHandler('crossAppAudioPreview'))
        .catch(() => null)
        .then((preview) => {
            if (settled) return;
            if (!preview || typeof preview.totalMs !== 'number' || preview.totalMs <= 0 ||
                !Array.isArray(preview.peaks) || typeof preview.audio !== 'string') {
                status.textContent = i18n.unavailable || '';
                return;
            }
            buildEditor(preview);
        });

    function buildEditor(preview) {
        const totalMs = preview.totalMs;
        const minClipMs = typeof preview.minClipMs === 'number' ? preview.minClipMs : 100;
        const defaultRange = crossAppAudioClampRange(
            { startMs: preview.startMs, endMs: preview.endMs }, totalMs, minClipMs, 'move');
        let range = defaultRange;
        status.textContent = i18n.hint || '';

        const wave = el('div', { className: 'crossapp-audio-wave' });
        const canvas = el('canvas', { className: 'crossapp-audio-canvas' });
        const selection = el('div', { className: 'crossapp-audio-selection' });
        const playhead = el('div', { className: 'crossapp-audio-playhead' });
        playhead.style.display = 'none';
        const makeHandle = (edge) => el('div', {
            className: 'crossapp-audio-handle ' + edge,
            tabIndex: 0,
            role: 'slider',
            'aria-label': (edge === 'start' ? i18n.start : i18n.end) || '',
            'aria-valuemin': '0',
            'aria-valuemax': String(totalMs),
        });
        const startHandle = makeHandle('start');
        const endHandle = makeHandle('end');
        wave.append(canvas, selection, playhead, startHandle, endHandle);
        const label = el('div', { className: 'crossapp-audio-range' });
        panel.insertBefore(wave, actions);
        panel.insertBefore(label, actions);

        const playBtn = el('button', {
            className: 'mined-action-btn ghost crossapp-audio-play',
            textContent: i18n.play || '',
        });
        const resetBtn = el('button', {
            className: 'mined-action-btn ghost crossapp-audio-reset',
            textContent: i18n.reset || '',
        });
        const mineBtn = el('button', {
            className: 'mined-action-btn filled crossapp-audio-mine',
            textContent: i18n.mine || '',
        });
        actions.insertBefore(playBtn, cancelBtn);
        actions.insertBefore(resetBtn, cancelBtn);
        actions.appendChild(addMineButton(mineBtn));

        player = createCrossAppAudioPlayer(preview.audio, (isPlaying) => {
            playBtn.textContent = (isPlaying ? i18n.stop : i18n.play) || '';
            playBtn.classList.toggle('playing', isPlaying);
            if (isPlaying) {
                tickPlayhead();
            } else {
                playhead.style.display = 'none';
                if (rafId) cancelAnimationFrame(rafId);
                rafId = 0;
            }
        });

        function tickPlayhead() {
            const pos = player ? player.positionMs() : null;
            if (pos === null) {
                playhead.style.display = 'none';
                rafId = 0;
                return;
            }
            playhead.style.display = '';
            playhead.style.left = (pos / totalMs * 100) + '%';
            rafId = requestAnimationFrame(tickPlayhead);
        }

        function paint() {
            const left = range.startMs / totalMs * 100;
            const right = range.endMs / totalMs * 100;
            selection.style.left = left + '%';
            selection.style.width = Math.max(0, right - left) + '%';
            startHandle.style.left = left + '%';
            endHandle.style.left = right + '%';
            startHandle.setAttribute('aria-valuenow', String(range.startMs));
            startHandle.setAttribute('aria-valuetext', crossAppAudioFormatSeconds(range.startMs));
            endHandle.setAttribute('aria-valuenow', String(range.endMs));
            endHandle.setAttribute('aria-valuetext', crossAppAudioFormatSeconds(range.endMs));
            label.textContent = crossAppAudioFormatSeconds(range.startMs) + ' – ' +
                crossAppAudioFormatSeconds(range.endMs) + ' · ' +
                crossAppAudioFormatSeconds(range.endMs - range.startMs);
            resetBtn.disabled = range.startMs === defaultRange.startMs &&
                range.endMs === defaultRange.endMs;
            drawCrossAppAudioWave(canvas, preview.peaks, totalMs, range);
        }

        function setRange(next, moving) {
            range = crossAppAudioClampRange(next, totalMs, minClipMs, moving);
            // 起止变了，正在试听（或还在解码、马上要响）的那段已不是用户要的：停掉，免得
            // 听着旧区间以为是新的。
            if (player && player.isActive()) player.stop();
            paint();
        }

        const snap = (ms) => Math.round(ms / CROSS_APP_AUDIO_SNAP_MS) * CROSS_APP_AUDIO_SNAP_MS;
        const msAt = (clientX) => {
            const rect = wave.getBoundingClientRect();
            if (rect.width <= 0) return 0;
            return snap(Math.max(0, Math.min(1, (clientX - rect.left) / rect.width)) * totalMs);
        };
        let drag = null; // {mode, grabOffsetMs, pointerId}
        wave.addEventListener('pointerdown', (e) => {
            if (typeof e.button === 'number' && e.button !== 0) return;
            const rect = wave.getBoundingClientRect();
            const x = e.clientX - rect.left;
            const startX = range.startMs / totalMs * rect.width;
            const endX = range.endMs / totalMs * rect.width;
            const ms = msAt(e.clientX);
            let mode;
            if (Math.abs(x - startX) <= CROSS_APP_AUDIO_EDGE_HIT_PX &&
                Math.abs(x - startX) <= Math.abs(x - endX)) {
                mode = 'start';
            } else if (Math.abs(x - endX) <= CROSS_APP_AUDIO_EDGE_HIT_PX) {
                mode = 'end';
            } else if (x > startX && x < endX) {
                mode = 'move';
            } else {
                // 选区外按下：就近把那一端拖过去（比没反应直观）。
                mode = x < startX ? 'start' : 'end';
                setRange(mode === 'start'
                    ? { startMs: ms, endMs: range.endMs }
                    : { startMs: range.startMs, endMs: ms }, mode);
            }
            drag = { mode, grabOffsetMs: ms - range.startMs, pointerId: e.pointerId };
            try { wave.setPointerCapture(e.pointerId); } catch (_) { /* 合成事件没有捕获 */ }
            wave.classList.add('dragging');
            e.preventDefault();
        });
        wave.addEventListener('pointermove', (e) => {
            if (!drag || e.pointerId !== drag.pointerId) return;
            const ms = msAt(e.clientX);
            if (drag.mode === 'start') {
                setRange({ startMs: ms, endMs: range.endMs }, 'start');
            } else if (drag.mode === 'end') {
                setRange({ startMs: range.startMs, endMs: ms }, 'end');
            } else {
                const len = range.endMs - range.startMs;
                const start = ms - drag.grabOffsetMs;
                setRange({ startMs: start, endMs: start + len }, 'move');
            }
        });
        const endDrag = (e) => {
            if (!drag || e.pointerId !== drag.pointerId) return;
            drag = null;
            wave.classList.remove('dragging');
        };
        wave.addEventListener('pointerup', endDrag);
        wave.addEventListener('pointercancel', endDrag);

        // 端点是 role=slider：Tab 聚焦后方向键微调，Shift 粗调 ×10，Ctrl / ⌘ 细调。
        const onHandleKey = (edge) => (e) => {
            let dir = 0;
            if (e.key === 'ArrowLeft' || e.key === 'ArrowDown') dir = -1;
            if (e.key === 'ArrowRight' || e.key === 'ArrowUp') dir = 1;
            if (!dir) return;
            e.preventDefault();
            e.stopPropagation();
            const step = (e.ctrlKey || e.metaKey) ? CROSS_APP_AUDIO_SNAP_MS
                : (e.shiftKey ? CROSS_APP_AUDIO_KEY_STEP_MS * 10 : CROSS_APP_AUDIO_KEY_STEP_MS);
            if (edge === 'start') {
                setRange({ startMs: range.startMs + dir * step, endMs: range.endMs }, 'start');
            } else {
                setRange({ startMs: range.startMs, endMs: range.endMs + dir * step }, 'end');
            }
        };
        startHandle.addEventListener('keydown', onHandleKey('start'));
        endHandle.addEventListener('keydown', onHandleKey('end'));

        playBtn.onclick = () => {
            if (!player) return;
            if (player.isPlaying()) {
                player.stop();
                return;
            }
            player.play(range.startMs, range.endMs).catch((err) => {
                console.error('crossAppAudio preview failed', err);
            });
        };
        resetBtn.onclick = () => setRange(defaultRange, 'move');
        mineBtn.onclick = async () => {
            const overrides = crossAppAudioOverrides(defaultRange, range);
            await submit(overrides);
        };

        paint();
        // 覆盖窗测高会改窗口尺寸、Android 窗会旋转：宽度变了重画波形。
        if (typeof ResizeObserver === 'function') {
            const observer = new ResizeObserver(() => {
                if (settled) {
                    observer.disconnect();
                    return;
                }
                drawCrossAppAudioWave(canvas, preview.peaks, totalMs, range);
            });
            observer.observe(wave);
        }
        // 正在改句子就别把光标从输入框里抢走。
        if (!(sentence && draft.editSentence)) playBtn.focus();
    }
}

// BUG-1064：按钮旁的一次性短提示（1.8s 后自渐隐）。app 外没有 Flutter toast 可用，
// 「这个词在 Anki 里已经没有卡了」「打不开 Anki」这类结果必须就地说清楚，绝不静默。
// 定位/样式复用 showNoAudioHint 那套（.inline-hint 与 .audio-hint 同一条 CSS 规则），
// 锚到按钮的屏幕坐标，故窗口被裁到卡片 bbox 的 app 外覆盖窗里同样可见。
function showInlineHint(button, message) {
    const stale = __fushiRootNode().querySelector('.inline-hint');
    if (stale) stale.remove();
    const hint = uiText(el('div', { className: 'inline-hint', textContent: message }));
    __fushiOverlayParent().appendChild(hint);
    __fushiPositionAnchoredOverlay(hint, __fushiHeadAnchorOf(button).getBoundingClientRect(), {
        prefer: 'above',
        gap: 6,
        margin: 4,
        maxStyleWidth: 300,
    });
    requestAnimationFrame(() => hint.classList.add('visible'));
    setTimeout(() => {
        hint.classList.remove('visible');
        setTimeout(() => hint.remove(), 220);
    }, inlineHintDurationMs(message));
}

// 制卡失败的原因（宿主经 reply.message 带来的一整句）读完要时间：短提示照旧 1.8s，
// 长句按字数延长，封顶 6s。宿主不再另弹 toast，这里是这次失败唯一的说法。
function inlineHintDurationMs(message) {
    const length = String(message || '').length;
    return Math.min(6000, Math.max(1800, 1200 + length * 60));
}

// BUG-2051：↗「在 Anki 中打开这个词的卡」——**唯一**一条车道，app 内外同一根桥。
//
// 旧实现按宿主能力分成两条：app 内交给宿主，app 外自己先 findMinedMatches 反查 note id
// 再 openMinedNote。那条反查按第一字段**名**查（`"Expression:词"`），而画 ✓ 的查重是
// Anki 内建的第一字段 checksum（跨全部笔记类型，不看字段叫什么）。同一个卡组里混装两
// 种笔记类型时两者给出相反答案：✓ 说已制卡，↗ 说「没有找到已制的卡片」。判据只能留一条，
// 于是页内那条整个删掉，宿主统一把 Anki 浏览器过滤到「Anki 认为这个词已有的卡」。
//
// 回传是三态名（'opened' / 'noMatch' / 'failed'）；**null 专指「这个宿主没接这根桥」**
// （浏览器扩展的 bridge-shim 默认分支），与 'failed' 同样提示打不开，但语义分开保留，
// 免得以后有人把「没人管」读成「Anki 打不开」。
async function openWordInAnki(button, expression, reading) {
    let outcome = null;
    try {
        outcome = await __fushiPopupBridge.callHandler(
            'openInAnki', { expression, reading });
    } catch (e) {
        // 桥本身抛（宿主已重载/未注册）→ 与 failed 同待遇，绝不静默。
        console.error('open-anki button: openInAnki failed', e);
        outcome = 'failed';
    }
    if (outcome === 'opened') return;
    showInlineHint(button, outcome === 'noMatch'
        ? (window.i18nMinedOpenNoCard || '没有找到已制的卡片。')
        : (window.i18nMinedOpenFailed || '无法在 Anki 中打开这张卡片。'));
}

// 页内面板的完整编排。返回：
//   'handled'     —— 面板已处理（含用户取消），调用方只需按 Anki 真值刷新按钮态。
//   'fallthrough' —— Anki 里其实已经没有这张卡（别处删了），按普通新卡制卡。
//   'mineNew'     —— 单击且「允许重复」开着（宿主判，见 findMinedMatches）：不弹面板，
//                    带 allowDuplicate 直接再制一张。
async function runInPageMinedCardAction(
        expression, reading, frequencies, pitches, rules, matched, frozen, popupSelectionText,
        openChooser, miningOverrides, target) {
    let matches = await findMinedMatches(expression, reading, openChooser, miningOverrides);
    if (matches === MINED_TAP_MINE_NEW) {
        return { outcome: 'mineNew', result: { ankiConnect: false, note: null } };
    }
    if (matches === null) {
        // 宿主列不出命中卡（浏览器扩展）：用画 ✓ 的同一判据再核一次「卡还在不在」。还在就
        // 照样问用户——面板只剩「新增为重复卡 / 取消」（没有可覆写的行），对齐 app 交互式
        // 单条制卡的 DuplicatePolicy.ask；此前这里一律当「卡已不在」重制，后端判重复拒掉，
        // 用户只看到「已存在」，根本没有加重复卡的机会（反馈 _3tWQR6J2G）。
        let stillMined = false;
        try {
            stillMined = await checkMinedCard(
                miningOverrides && typeof miningOverrides === 'object'
                    ? { expression, reading, overrides: miningOverrides }
                    : { expression, reading }) === true;
        } catch (_) {
            stillMined = false;
        }
        if (!stillMined) {
            return { outcome: 'fallthrough', result: { ankiConnect: false, note: null } };
        }
        matches = [];
    } else if (!matches.length) {
        return { outcome: 'fallthrough', result: { ankiConnect: false, note: null } };
    }
    const choice = await showMinedCardActionPanel(matches, {
        target,
        mainDefinition: {
            dictionaries: mainDefinitionDictionariesFor(frozen.entry),
            run: async (note, request) => {
                const args = {
                    noteId: note.noteId,
                    noteCollection: note.noteCollection,
                    ...request,
                };
                if (request.undo !== true) {
                    args.fields = await buildMinePayload(
                        expression, reading, frequencies, pitches, rules, matched,
                        frozen, popupSelectionText, miningOverrides);
                }
                return await __fushiPopupBridge.callHandler('swapMainDefinition', args);
            },
        },
    });
    if (choice.action === 'overwrite') {
        const reply = await updateEntry(
            choice.note, expression, reading, frequencies, pitches, rules, matched,
            frozen, popupSelectionText, miningOverrides);
        return { outcome: 'handled', result: parseMineResult(reply) };
    }
    if (choice.action === 'duplicate') {
        // 反馈 _3tWQR6J2G：页内车道（浏览器扩展 / app 外裸窗）此前不带重复标记，后端按全局
        // allowDupes（默认关）把这次判成重复拒掉——用户选了「新增为重复卡」却只得到「已存在」。
        const reply = await mineEntry(
            expression, reading, frequencies, pitches, rules, matched, frozen, popupSelectionText,
            true, miningOverrides);
        return { outcome: 'handled', result: parseMineResult(reply) };
    }
    return { outcome: 'handled', result: { ankiConnect: false, note: null } };
}

const INLINE_HTML_RE = /<(?:ruby|rt|rp|b|i|em|strong|span|sup|sub|br)\b[^>]*>/i;
const URL_RE = /(?:https?:\/\/|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?:com|org|net|edu|gov|io|dev|app|jp|uk|de|fr|info|me|co)\/)[^\s<>　，、。！））)]+/gi;
const SAFE_TAGS = new Set(['ruby','rt','rp','b','i','em','strong','span','sup','sub','br','a']);

// 导出 / 内联两条路径共用的净化（只在惰性树上动，见 parseDictHtmlInert）。
function sanitizeHtmlTree(root) {
    root.querySelectorAll('script,iframe,object,embed,form,meta,link,style,svg,math,template,base')
        .forEach(el => el.remove());
    root.querySelectorAll('*').forEach(el => {
        for (const attr of [...el.attributes]) {
            if (attr.name.startsWith('on') || attr.name === 'srcdoc' ||
                (attr.name === 'href' && /^\s*(javascript|data):/i.test(attr.value)) ||
                (attr.name === 'src' && /^\s*(javascript|data):/i.test(attr.value))) {
                el.removeAttribute(attr.name);
            }
        }
    });
}

// 导出卡片用：净化后的 DocumentFragment。BUG-3762：原实现 DOMParser 净化后
// `body.innerHTML` 序列化、调用方再 `tempDiv.innerHTML = …` 解析回来——两次解析的
// 上下文不同，mXSS 结构会在第二次解析时复活 `<img onerror>`，而 tempDiv 属于主文档，
// 脚本照样在主文档里跑。
function sanitizeHtmlFragment(html) {
    const root = parseDictHtmlInert(html).content;
    sanitizeHtmlTree(root);
    return document.importNode(root, true);
}

function sanitizeInlineFragment(html) {
    const root = parseDictHtmlInert(html).content;
    sanitizeHtmlTree(root);
    root.querySelectorAll('*').forEach(el => {
        const tag = el.tagName.toLowerCase();
        if (!SAFE_TAGS.has(tag)) {
            el.replaceWith(...el.childNodes);
            return;
        }
        [...el.attributes].forEach(attr => {
            if (attr.name.startsWith('on') || attr.name === 'style' && /expression|javascript/i.test(attr.value)) {
                el.removeAttribute(attr.name);
            }
        });
    });
    return document.importNode(root, true);
}

/* ---------------------------------------------------------------------------
   词典内容的安全边界（BUG-3762 / BUG-3765，设计见
   docs/specs/2026-10-23-dictionary-script-sandbox.md）。

   词典是外来数据：结构化内容的标签名、MDX 的整段 HTML、styles.css 都由词典作者
   决定。弹窗主文档握着原生桥（制卡 / 改卡 / 打开链接），所以主文档里**不允许**
   出现任何词典可控的脚本：
   - 结构化内容只认 Yomitan 规范的标签，`href` 拒危险 scheme，style 拒外部 url()；
   - 不带 <script> 的 HTML 释义净化后留在主文档（交互、选词、导出照旧）；
   - 带 <script> 的 HTML 释义整块进 `sandbox="allow-scripts"`（**无**
     allow-same-origin）的 iframe，而且只在宿主确认「桥已锁到顶层 frame」之后才挂载
     ——Android 的 addJavascriptInterface 等桥对所有 frame 可见，光有 sandbox 不够；
     锁不上（旧插件 / 不支持的宿主）就只显示净化后的静态内容。
--------------------------------------------------------------------------- */

// Yomitan structured-content 规范的标签，外加几种常见内联标签容错。其余标签按
// span 渲染（保留内容，丢掉标签语义），绝不 createElement 一个词典给的任意名字。
const STRUCTURED_CONTENT_TAGS = new Set([
    'br', 'ruby', 'rb', 'rt', 'rtc', 'rp', 'table', 'thead', 'tbody', 'tfoot', 'tr', 'td', 'th',
    'span', 'div', 'ol', 'ul', 'li', 'details', 'summary', 'a', 'img',
    'b', 'i', 'u', 's', 'em', 'strong', 'small', 'sub', 'sup', 'p', 'code',
]);

function structuredContentTagName(tag) {
    const name = typeof tag === 'string' ? tag.toLowerCase() : '';
    return STRUCTURED_CONTENT_TAGS.has(name) ? name : 'span';
}

// 浏览器解析 URL 前会剥掉控制字符与空白，`java\tscript:` 照样是 javascript:。
function isDangerousDictUrl(value) {
    const compact = `${value}`.replace(/[\u0000- \u007f-\u009f]+/g, '');
    return /^(?:javascript|vbscript|data|livescript|mocha):/i.test(compact) &&
        !/^data:image\/(?:png|gif|jpe?g|webp|avif|bmp);/i.test(compact);
}

// 外部网络引用：http(s):// 与协议相对 //。词典内容一旦能发外部请求，每次查词都会
// 把用户查了什么词泄露出去（BUG-3765）。
const DICT_REMOTE_URL_RE = /^\s*(?:https?:)?\/\//i;
// 正则里的引号一律写成 Unicode 转义：源码守卫的词法器不认正则字面量，裸引号会被当成
// 串的开头、把后面整段源码掩码掉。
const DICT_CSS_REMOTE_URL_RE = /url\(\s*[\u0027\u0022]?\s*(?:https?:)?\/\/[^)]*\)/gi;

function isRemoteDictUrl(value) {
    return DICT_REMOTE_URL_RE.test(`${value}`);
}

// styles.css / 内联 <style> / style 属性里的外部引用：@import 整条丢（相对路径的
// @import 在弹窗里本来也解析不到词典目录），外部 url() 换成空 url()。
function stripDictCssRemoteRefs(css) {
    if (!css) return css;
    return `${css}`
        .replace(/@import\b[^;]*;?/gi, '')
        .replace(DICT_CSS_REMOTE_URL_RE, 'url()');
}

function isSafeStructuredContentStyleValue(value) {
    if (typeof value !== 'string') return true;
    return !/url\s*\(|image-set\s*\(|expression\s*\(|javascript:/i.test(value);
}

// 主文档里不允许存在的元素：能执行脚本、能导航、能嵌入外部文档或改写文档基址的。
// math / svg 整个命名空间不要：外来命名空间与 HTML 的解析规则交错（mglyph / mtext /
// foreignObject 里的 <style> 是文本还是标签取决于上下文）是 mXSS 的温床，词典里也
// 几乎用不到（BUG-3762 审查复现过 math 路径的绕过）。
const DICT_HTML_BLOCKED_SELECTOR = [
    'script', 'iframe', 'frame', 'frameset', 'object', 'embed', 'applet', 'portal',
    'base', 'meta', 'form', 'noscript', 'template', 'math', 'svg',
].join(',');

// 会让浏览器自动发起请求的属性（不需要用户点击）。
const DICT_AUTO_FETCH_ATTRS = new Set([
    'src', 'srcset', 'imagesrcset', 'poster', 'background', 'lowsrc', 'dynsrc', 'data', 'ping',
]);

// 词典 HTML → 惰性 DOM。<template> 解析不跑脚本、不加载资源，<link>/<style> 也留在原位
// （DOMParser 会把它们挪进 head 丢掉）。净化与改写都在这棵树上做，最后 importNode 挂进
// 文档——**不再序列化成字符串再 innerHTML**：两次解析的上下文不同就是 mXSS。
function parseDictHtmlInert(html) {
    const template = document.createElement('template');
    template.innerHTML = `${html}`;
    return template;
}

function sanitizeDictElementAttributes(element) {
    const tag = element.tagName.toLowerCase();
    for (const attr of [...element.attributes]) {
        const name = attr.name.toLowerCase();
        const value = attr.value;
        if (name.startsWith('on') || name === 'srcdoc' || name === 'formaction' ||
            name === 'action' || name === 'http-equiv') {
            element.removeAttribute(attr.name);
            continue;
        }
        const isUrlAttr = name === 'href' || name === 'xlink:href' || DICT_AUTO_FETCH_ATTRS.has(name);
        if (isUrlAttr && isDangerousDictUrl(value)) {
            element.removeAttribute(attr.name);
            continue;
        }
        // 外链 <a href="https://…"> 是用户点了才走 openLink 的正常交叉引用，保留；
        // 其余元素上的外部地址会被浏览器自动请求，一律去掉。
        const isNavigationHref = (name === 'href' || name === 'xlink:href') &&
            (tag === 'a' || tag === 'area');
        if (isUrlAttr && !isNavigationHref && name !== 'srcset' && name !== 'imagesrcset' &&
            isRemoteDictUrl(value)) {
            element.removeAttribute(attr.name);
            continue;
        }
        if ((name === 'srcset' || name === 'imagesrcset') && /(?:https?:)?\/\//i.test(value)) {
            element.removeAttribute(attr.name);
            continue;
        }
        if (name === 'style') {
            const stripped = stripDictCssRemoteRefs(value);
            if (/expression\s*\(|javascript:/i.test(stripped)) {
                element.removeAttribute(attr.name);
            } else if (stripped !== value) {
                element.setAttribute(attr.name, stripped);
            }
        }
    }
    if (tag === 'style') {
        element.textContent = stripDictCssRemoteRefs(element.textContent);
    }
}

function __fushiWrapRawTables(root) {
    if (!root || typeof root.querySelectorAll !== 'function') return;
    const tables = [...root.querySelectorAll('table')];
    for (const table of tables) {
        if (!table.parentNode) continue;
        if (table.closest && (table.closest('.gloss-sc-table-container') ||
            (table.parentElement && table.parentElement.closest && table.parentElement.closest('table')))) {
            continue;
        }
        const container = document.createElement('div');
        container.className = 'gloss-sc-table-container';
        table.parentNode.insertBefore(container, table);
        container.appendChild(table);
    }
}

// 词典 HTML → 可以直接挂进主文档的 DocumentFragment（净化 + 媒体链接改写都在惰性树上）。
function dictHtmlFragment(html, dictName) {
    const root = parseDictHtmlInert(html).content;
    root.querySelectorAll(DICT_HTML_BLOCKED_SELECTOR).forEach(node => node.remove());
    root.querySelectorAll('*').forEach(sanitizeDictElementAttributes);
    rewriteDictLinksInTree(root, dictName);
    const fragment = document.importNode(root, true);
    __fushiWrapRawTables(fragment);
    applyDictTreeTheme(fragment, __dictSandboxHostTheme());
    return fragment;
}

// 沙箱 iframe 里的 HTML（序列化后进 srcdoc——在沙箱里重新解析无所谓，那边本来就
// 允许脚本）：脚本与内联事件就是要保留的东西，只去掉能逃出沙箱语义或嵌入外部文档的
// 元素，并切断外部网络引用（iframe 自己的 CSP 再兜一层）。
//
// [linkScripts]（app 内，BUG-6136）：外链 <script src> 改写成词典资源根下的真实地址
// （dictResourceUrl）。源码仍由父页面取回内联（__dictSandboxInlineScripts），这个地址留在
// 占位元素上当脚本的 document.currentScript.src：此前内联后 src 是空串，以自己位置为基址加载
// 同包资源的词典脚本（物書堂转换版检索壳第一行 `new URL(document.currentScript.src)`）直接
// 抛错。浏览器扩展不传：它的沙箱页没有这个资源根。
function dictSandboxHtml(html, dictName, linkScripts = false) {
    const template = parseDictHtmlInert(html);
    const root = template.content;
    root.querySelectorAll('iframe,frame,frameset,object,embed,applet,portal,base,meta')
        .forEach(node => node.remove());
    root.querySelectorAll('*').forEach(element => {
        for (const attr of [...element.attributes]) {
            const name = attr.name.toLowerCase();
            if (name === 'srcdoc') element.removeAttribute(attr.name);
            if (name === 'style') {
                element.setAttribute(attr.name, stripDictCssRemoteRefs(attr.value));
            }
            if (DICT_AUTO_FETCH_ATTRS.has(name) && isRemoteDictUrl(attr.value)) {
                element.removeAttribute(attr.name);
            }
        }
        if (element.tagName.toLowerCase() === 'style') {
            element.textContent = stripDictCssRemoteRefs(element.textContent);
        }
        if (linkScripts && element.tagName.toLowerCase() === 'script' && element.hasAttribute('src')) {
            const url = dictResourceUrl(element.getAttribute('src'), dictName);
            if (url) element.setAttribute('src', url);
        }
    });
    rewriteDictLinksInTree(root, dictName);
    return template.innerHTML;
}

function dictHtmlHasScript(html) {
    return /<script\b/i.test(`${html}`);
}

// 主文档 CSP（BUG-3765）：外联的兜底不能只靠改字符串——CSS 转义（`\75rl(`、`@\69mport`）、
// image-set、各种 *srcset、.mdd 里原样返回的样式表，正则永远追不完。图片 / 样式 / 字体
// 只认本机来源；frame-src 'none' 让沙箱 iframe 的自导航在请求发出**之前**就被拦（srcdoc
// 不是网络导航，不受影响）。
//
// media-src 刻意放开 http(s)：桌面 / iOS 的词条发音就是弹窗里 `new Audio(远程 URL)` 播的
// （只有 Android 交给原生播放器），限死成本地会让在线发音全部失效。词典内容本身没有发起
// 媒体请求的通路——净化器删掉媒体元素上的外部 src，CSS 也载不了媒体。
//
// 不管 script-src：Windows / iOS 把脚本内联注入、其余平台走 file:// 或自定义 scheme，
// 没有真机覆盖就收紧脚本来源，可能让某个平台整页白屏；主文档脚本由净化 + DOM 直挂兜住。
const FUSHI_POPUP_LOCAL_SOURCES =
    "'self' image: dictmedia: data: blob: file: fushi-popup: https://fushi.local https://hibiki.popup";
const FUSHI_POPUP_DOCUMENT_CSP = [
    `img-src ${FUSHI_POPUP_LOCAL_SOURCES}`,
    `font-src ${FUSHI_POPUP_LOCAL_SOURCES}`,
    `style-src 'unsafe-inline' ${FUSHI_POPUP_LOCAL_SOURCES}`,
    `media-src ${FUSHI_POPUP_LOCAL_SOURCES} https: http:`,
    "frame-src 'none'",
].join('; ');

// 脚本插入的 <meta http-equiv="Content-Security-Policy"> 照样生效，所以一处装载覆盖所有
// 宿主（内联 HTML / file:// / 自定义 scheme / app 外查词宿主 / 弹窗 Activity / 样式预览）。
function __fushiInstallDocumentCsp() {
    try {
        if (typeof document === 'undefined' || !document.head ||
            typeof document.createElement !== 'function') return;
        // 浏览器扩展里本脚本跑在别人的网页（content script）或扩展页上：往宿主网页塞 CSP
        // 等于改写别人的站点。扩展不执行词典脚本，外联由净化器管。
        if (typeof chrome !== 'undefined' && chrome && chrome.runtime && chrome.runtime.id) return;
        if (document.querySelector('meta[data-fushi-popup-csp]')) return;
        const meta = document.createElement('meta');
        meta.setAttribute('http-equiv', 'Content-Security-Policy');
        meta.setAttribute('data-fushi-popup-csp', '');
        meta.setAttribute('content', FUSHI_POPUP_DOCUMENT_CSP);
        document.head.appendChild(meta);
    } catch (_) { /* 装不上就只剩内容层净化，不能因此毁掉渲染 */ }
}
__fushiInstallDocumentCsp();

const FUSHI_BRIDGE_LOCKED = 'fushi-bridge-locked-v1';
let __fushiBridgeLockPromise = null;

// 让宿主把原生桥锁到本文档：锁定后宿主只认带令牌的调用，沙箱 iframe 即使摸得到桥
// 对象也调不动。只认专用返回值——没实现锁定的宿主对未知 handler 可能回 true / null，
// 那都不算锁住。每个文档只锁一次（宿主在新文档提交时清令牌）。
//
// 这里不判「自己是不是顶层 frame」：Windows app 外查词宿主把本页放在一个同源子 frame
// 里、由宿主页代为锁定；该拒的子 frame 请求由各平台的桥脚本自己拒。
function fushiLockBridge() {
    // 原生安全握手独立于业务能力表，只有原生桥的确认值才能放行。
    if (__fushiBridgeLockPromise) return __fushiBridgeLockPromise;
    __fushiBridgeLockPromise = (async () => {
        const bridge = window.flutter_inappwebview;
        if (!bridge || typeof bridge.callHandler !== 'function') return false;
        try {
            return (await bridge.callHandler('_fushiLockBridge')) === FUSHI_BRIDGE_LOCKED;
        } catch (_) {
            return false;
        }
    })();
    return __fushiBridgeLockPromise;
}

const __dictSandboxFrames = new Set();
let __dictSandboxListening = false;
let __dictSandboxLastAction = 0;

// 不渲染文字的元素：它们下面的文字节点不算「看得见的字」。沙箱辅助脚本的 visibleText 与
// 父文档的静态判据 __fushiGlossaryNodeEmpty 共用这一份（BUG-6133），改一处两边一起变。
const __FUSHI_NON_RENDERED_TEXT_HOSTS = 'script,style,template,noscript';

// iframe 内的辅助脚本（我们自己的，排在词典脚本之前）：把高度、链接点击、点词
// 交给父页面。它和词典脚本同处沙箱，父页面因此只把这些消息当「用户在 iframe 里点了
// 什么」的提示：类型白名单、长度封顶、要求真实用户激活、限频。
const DICT_SANDBOX_HELPER_JS = `(function () {
  var NON_RENDERED_TEXT_HOSTS = ${JSON.stringify(__FUSHI_NON_RENDERED_TEXT_HOSTS)};
  function post(message, transfer) {
    message.__fushiDictSandbox = 1;
    try { parent.postMessage(message, '*', transfer || []); } catch (e) {}
  }
  // 词典脚本与同包资源（BUG-6136）。MDX 阅读器的通行约定：释义脚本有真实的 src，脚本以
  // document.currentScript.src 为基址再加载同一本词典里的资源（物書堂转换版检索壳：
  // new URL(document.currentScript.src)，再动态 <script src> 载入索引分片，分片按
  // currentScript.src 认领）。沙箱 frame 自己按 URL 取不到词典资源：Chromium 把它放进独立
  // 进程，WebView2 的拦截器收不到它的请求（BUG-6132），各平台 WebView 也不一致。所以
  // 脚本字节一律由父页面经桥取（getDictAsset），这里负责让脚本看到的语义与「按 src 加载」一致：
  //   · 初始脚本（父页面内联进 srcdoc，__dictSandboxInlineScripts）：原位留一个不执行的占位
  //     <script type=DICT_SCRIPT_TYPE src=资源地址>，紧跟带 data-fushi-dict-script 的内联
  //     源码；源码执行期间 document.currentScript 指向占位元素（真实 src）。解析期执行、
  //     顺序不变，document.write 照常。
  //   · 运行时插入的 <script src=本词典资源根下的地址>：插入前改成不执行的类型，插入后向父
  //     页面要源码，执行（currentScript 同样指向该元素），再派发 load / error。
  var DICT_SCRIPT_TYPE = 'text/x-fushi-dict-script';
  var RESOURCE_ROOT = 'image://dict/';
  var forcedScript = null;
  var currentScriptOf = (function () {
    var d = Object.getOwnPropertyDescriptor(Document.prototype, 'currentScript');
    return d && d.get;
  })();
  if (currentScriptOf) {
    try {
      Object.defineProperty(document, 'currentScript', { configurable: true, get: function () {
        if (forcedScript) return forcedScript;
        var running = currentScriptOf.call(document);
        if (running && running.hasAttribute('data-fushi-dict-script')) {
          var placeholder = running.previousElementSibling;
          if (placeholder && placeholder.type === DICT_SCRIPT_TYPE) return placeholder;
        }
        return running;
      } });
    } catch (e) {}
  }
  function ownResource(url) {
    return typeof url === 'string' && url.slice(0, RESOURCE_ROOT.length).toLowerCase() === RESOURCE_ROOT;
  }
  function claimScript(script, value) {
    if (script.__fushiDictScript) return;
    var url = '';
    try { url = new URL(String(value), document.baseURI).href; } catch (e) { return; }
    if (!ownResource(url)) return;
    var type = (script.getAttribute('type') || '').trim().toLowerCase();
    if (type && !new RegExp('^(text|application)/(x-)?(java|ecma)script$').test(type)) return;
    script.__fushiDictScript = true;
    script.type = DICT_SCRIPT_TYPE;
  }
  var scriptSrc = Object.getOwnPropertyDescriptor(HTMLScriptElement.prototype, 'src');
  if (scriptSrc && scriptSrc.set) {
    Object.defineProperty(HTMLScriptElement.prototype, 'src', {
      configurable: true, enumerable: scriptSrc.enumerable, get: scriptSrc.get,
      set: function (value) { claimScript(this, value); scriptSrc.set.call(this, value); },
    });
  }
  var setAttribute = Element.prototype.setAttribute;
  HTMLScriptElement.prototype.setAttribute = function (name, value) {
    if (String(name).toLowerCase() === 'src') claimScript(this, value);
    return setAttribute.apply(this, arguments);
  };
  var assetWaiters = {};
  var assetSeq = 0;
  // 还在等父页面回字节的脚本数。等待期间内容还没出来（检索壳要等索引），不能判「空」：
  // 判空的记录会被父页面收起，收起后 frame 不再渲染、ResizeObserver 不再触发，内容后到
  // 也报不出来（Windows 真 WebView2 首次查词实测：frame 停在 0px）。
  var pendingAssets = 0;
  window.addEventListener('message', function (event) {
    var data = event.data;
    if (event.source !== parent || !data || data.__fushiDictHost !== 1 || data.type !== 'asset') return;
    var waiter = assetWaiters[data.id];
    if (!waiter) return;
    delete assetWaiters[data.id];
    waiter(typeof data.text === 'string' ? data.text : null);
  });
  // 词典字体按需取（@font-face 的地址由父页面换成词典媒体的绝对 URL，不随 srcdoc 带来）。把这些声明
  // 换成同样描述符、但必然加载失败的 FontFace：浏览器排版时要用哪一片就会去加载哪一片，失败即
  // 说明用得上，这时才向父页面要字节。脚本后来加的字同样走这条路。同一个文件只取一次；一批都
  // 到齐了再换上，只重排一次。
  var fontFiles = {};
  var fontReady = [];
  var fontFaces = [];
  // 与 fontFaces 对应的声明次序：样式表里拆出来的按原序号，其余（正文自带的样式表）排在它们后面。
  var fontOrder = new Map();
  var fontTail = 1e6;
  var pendingFonts = 0;
  var fontSeq = 0;
  var fontWaiters = {};
  function settleFonts() {
    if (pendingFonts > 0) return;
    var ready = fontReady;
    fontReady = [];
    var swapped = false;
    ready.forEach(function (item) {
      try {
        var at = fontFaces.indexOf(item.face);
        document.fonts.delete(item.face);
        fontFaces[at] = new FontFace(item.family, item.bytes, item.descriptors);
        fontOrder.set(fontFaces[at], fontOrder.get(item.face));
        swapped = true;
      } catch (e) {}
    });
    if (swapped) orderFonts();
    if (recheckFonts) recheckFonts();
  }
  // 同名字体的 unicode-range 重叠时后声明的优先：按原来的顺序整组重新登记。
  function orderFonts() {
    fontFaces.sort(function (a, b) { return fontOrder.get(a) - fontOrder.get(b); });
    fontFaces.forEach(function (face) { document.fonts.delete(face); });
    fontFaces.forEach(function (face) { document.fonts.add(face); });
  }
  function fontFile(url) {
    if (!fontFiles[url]) {
      fontFiles[url] = new Promise(function (resolve) {
        fontSeq += 1;
        fontWaiters[fontSeq] = resolve;
        post({ type: 'font', id: fontSeq, url: url });
      });
    }
    return fontFiles[url];
  }
  var fontAskedFor = new Set();
  // [order]：排版才发现用得上的那条声明的序号（父页面记下，下一条提前要）；-1 = 不用报。
  function fontWanted(face, family, descriptors, url, order) {
    if (fontAskedFor.has(face)) return;
    fontAskedFor.add(face);
    if (order >= 0) post({ type: 'faceUsed', order: order });
    pendingFonts += 1;
    fontFile(url).then(function (bytes) {
      pendingFonts -= 1;
      if (bytes) fontReady.push({ face: face, family: family, descriptors: descriptors, bytes: bytes });
      settleFonts();
    });
  }
  window.addEventListener('message', function (event) {
    var data = event.data;
    if (event.source !== parent || !data || data.__fushiDictHost !== 1 || data.type !== 'font') return;
    var waiter = fontWaiters[data.id];
    if (!waiter) return;
    delete fontWaiters[data.id];
    waiter(data.data instanceof Uint8Array ? data.data : null);
  });
  function claimFonts(sheet) {
    var given = sheet.ownerNode && sheet.ownerNode.getAttribute && sheet.ownerNode.getAttribute('data-fushi-faces');
    var numbers = given ? given.split(',') : null;
    var eager = new Set();
    if (numbers) {
      eager = new Set((sheet.ownerNode.getAttribute('data-fushi-eager') || '').split(','));
      sheet.ownerNode.removeAttribute('data-fushi-faces');
      sheet.ownerNode.removeAttribute('data-fushi-eager');
    }
    var rules = null;
    try { rules = sheet.cssRules; } catch (e) { return; }
    if (!rules) return;
    var claimed = [];
    for (var i = 0; i < rules.length; i++) {
      var rule = rules[i];
      if (rule.type !== 5) {
        var media = rule.media && rule.media.mediaText;
        if (rule.cssRules && rule.type !== 1 && (!media || matchMedia(media).matches)) claimFonts(rule);
        continue;
      }
      var style = rule.style;
      var src = style.getPropertyValue('src');
      var own = new RegExp('url\\\\(\\\\s*["\\x27]?(image:[^"\\x27)]*)["\\x27]?\\\\s*\\\\)', 'i').exec(src);
      if (!own) continue;
      var descriptors = {};
      [['style', 'font-style'], ['weight', 'font-weight'], ['stretch', 'font-stretch'],
        ['unicodeRange', 'unicode-range'], ['featureSettings', 'font-feature-settings'],
        ['display', 'font-display']].forEach(function (pair) {
        var value = style.getPropertyValue(pair[1]);
        if (value) descriptors[pair[0]] = value;
      });
      var family = style.getPropertyValue('font-family').trim().replace(new RegExp('^(["\\x27])(.*)\\\\1$'), '$2');
      // 占位地址各不相同：WebKit 记住同一地址的失败，之后的同址字体不再派发失败。
      try {
        var face = new FontFace(family, src.replace(own[0], 'url("data:font/woff,' + fontFaces.length + '")'), descriptors);
        face.loaded.then(null, fontWanted.bind(null, face, family, descriptors, own[1], numbers ? Number(numbers[i]) : -1));
        document.fonts.add(face);
        fontFaces.push(face);
        fontOrder.set(face, numbers ? Number(numbers[i]) : fontTail++);
        if (numbers && eager.has(numbers[i])) fontWanted(face, family, descriptors, own[1], -1);
        claimed.push(i);
      } catch (e) {}
    }
    for (var j = claimed.length - 1; j >= 0; j--) sheet.deleteRule(claimed[j]);
  }
  // 父页面只给了正文里的字用得上的字体声明（data-fushi-faces）；脚本写进来的新字按字补要。
  var facesOnDemand = !!document.querySelector('style[data-fushi-faces]');
  var facesAsked = new Set();
  var facesSeq = 0;
  var facesWaiters = {};
  function wantFaces(text, done) {
    var fresh = '';
    if (facesOnDemand) {
      new Set(text).forEach(function (ch) {
        if (ch <= '\\u007f' || facesAsked.has(ch)) return;
        facesAsked.add(ch);
        fresh += ch;
      });
    }
    if (!fresh) { if (done) done(); return; }
    pendingFonts += 1;
    facesSeq += 1;
    facesWaiters[facesSeq] = done || function () {};
    post({ type: 'faces', id: facesSeq, text: fresh });
  }
  window.addEventListener('message', function (event) {
    var data = event.data;
    if (event.source !== parent || !data || data.__fushiDictHost !== 1 || data.type !== 'faces') return;
    var waiter = facesWaiters[data.id];
    if (!waiter) return;
    delete facesWaiters[data.id];
    pendingFonts -= 1;
    if (data.css) {
      var style = document.createElement('style');
      style.setAttribute('data-fushi-faces', data.order);
      style.setAttribute('data-fushi-eager', data.eager);
      style.textContent = data.css;
      (document.head || document.documentElement).appendChild(style);
      if (style.sheet) claimFonts(style.sheet);
      orderFonts();
    }
    settleFonts();
    waiter();
  });
  function claimAllFonts() {
    if (typeof FontFace !== 'function' || !document.fonts) return;
    for (var i = 0; i < document.styleSheets.length; i++) claimFonts(document.styleSheets[i]);
  }
  // 脚本后来写进来（或才显示出来）的字：WebKit 不会为它去加载脚本登记的字体，要明说一声
  // （document.fonts.load）。每种字体的每个字只说一次。
  var fontAsked = {};
  var fontScanTimer = 0;
  function askLateFonts() {
    fontScanTimer = 0;
    var wanted = {};
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (var node = walker.nextNode(); node; node = walker.nextNode()) {
      var host = node.parentElement;
      if (!host || !host.getClientRects().length) continue;
      var style = getComputedStyle(host);
      var font = style.fontStyle + ' ' + style.fontWeight + ' ' + style.fontSize + ' ' + style.fontFamily;
      var asked = fontAsked[font] || (fontAsked[font] = new Set());
      Array.from(node.data).forEach(function (ch) {
        if (asked.has(ch)) return;
        asked.add(ch);
        wanted[font] = (wanted[font] || '') + ch;
      });
    }
    var fonts = Object.keys(wanted);
    wantFaces(fonts.map(function (font) { return wanted[font]; }).join(''), function () {
      fonts.forEach(function (font) {
        try { document.fonts.load(font, wanted[font]).then(null, function () {}); } catch (e) {}
      });
    });
  }
  claimAllFonts();
  document.addEventListener('DOMContentLoaded', function () {
    claimAllFonts();
    if ((!fontFaces.length && !facesOnDemand) || !document.body) return;
    // 解析期间脚本已经写进来的字，不在父页面看到的正文里。
    wantFaces(document.body.textContent);
    new MutationObserver(function () {
      if (!fontScanTimer) fontScanTimer = setTimeout(askLateFonts, 50);
    }).observe(document.body, { childList: true, characterData: true, subtree: true,
      attributes: true, attributeFilter: ['class', 'style', 'hidden', 'open'] });
  });
  function fire(target, type) {
    try { target.dispatchEvent(new Event(type)); } catch (e) {}
  }
  function runScript(script, code) {
    var runner = document.createElement('script');
    runner.text = code;
    forcedScript = script;
    try {
      (document.head || document.documentElement).appendChild(runner);
    } finally {
      forcedScript = null;
      if (runner.parentNode) runner.parentNode.removeChild(runner);
    }
  }
  function loadScript(script) {
    if (script.__fushiDictLoading) return;
    script.__fushiDictLoading = true;
    var id = ++assetSeq;
    pendingAssets += 1;
    assetWaiters[id] = function (code) {
      pendingAssets -= 1;
      if (script.isConnected) {
        if (code === null) {
          fire(script, 'error');
        } else {
          runScript(script, code);
          fire(script, 'load');
        }
      }
      // 脚本跑完（它的 Promise 续体也跑完）后重量一次：frame 可能还是 0 高、不渲染，
      // 等不到 ResizeObserver。
      setTimeout(reportHeight, 0);
    };
    post({ type: 'asset', id: id, url: script.src });
  }
  function loadInserted(node) {
    if (!node || node.nodeType !== 1) return;
    var list = node.localName === 'script' ? [node] : node.getElementsByTagName('script');
    for (var i = 0; i < list.length; i++) {
      if (list[i].__fushiDictScript) loadScript(list[i]);
    }
  }
  try {
    new MutationObserver(function (records) {
      for (var i = 0; i < records.length; i++) {
        var added = records[i].addedNodes;
        for (var j = 0; j < added.length; j++) loadInserted(added[j]);
      }
    }).observe(document.documentElement, { childList: true, subtree: true });
  } catch (e) {}
  var lastHeight = -1;
  // 竖排释义（writing-mode: vertical-* / sideways-*，大辞林这类默认竖排的 MDX）：块方向是
  // 水平的，每列的长度就是视口高度。「高度跟内容走」在这里会自锁——frame 初始很矮 → 每列
  // 很短、内容向左溢出 → 量到的 scrollHeight 还是那么矮——于是整条释义挤成一条横向滚动带。
  // 所以正文主体是竖排时只报「竖排」，高度交给父页面定一个阅读高度，内容在 frame 里横向
  // 滚动（vertical-rl 文档初始就停在右端，正好是开头）。判据：竖排元素承载了一半以上的文字。
  function isVertical() {
    var body = document.body;
    // 只数看得见的文字（visibleText）：真实 MDX 记录在 body 里常带几十 KB 的内联脚本（BUG-6134），
    // 按 textContent 算，短词条的竖排正文只占一点点，会被误判成横排、frame 自锁成一条矮带。
    // 数一遍全文不便宜：正文容器自己就是竖排的不用数，没遇到竖排元素也不用数。
    if (!body || !hasVisibleText(body)) return false;
    var total = -1;
    var queue = [body];
    for (var seen = 0; queue.length && seen < 400; seen++) {
      var el = queue.shift();
      var mode = getComputedStyle(el).writingMode || '';
      if (mode.indexOf('vertical') === 0 || mode.indexOf('sideways') === 0) {
        if (el === body) return true;
        if (total < 0) total = visibleText(body).length;
        if (visibleText(el).length * 2 >= total) return true;
        continue;
      }
      for (var child = el.firstElementChild; child; child = child.nextElementSibling) queue.push(child);
    }
    return false;
  }
  // 记录渲染完（含词典脚本的产出）仍没有可见文字、也没有图片 / 媒体 / 表单控件：父页面把
  // 这一条连同它的序号收起（BUG-6046）。随内容变化重报，脚本稍后才填进内容也会再显示出来。
  var MEDIA = 'img,svg,video,audio,canvas,object,embed,picture,math,input,select,textarea,button,iframe';
  // 判据与 frame 渲不渲染无关（BUG-6133）：父页面收起记录（display:none）后 frame 不再渲染，
  // 依赖布局的量（innerText、getClientRects）会换一套结论——渲染时按 innerText 判空 → 收起 →
  // 不渲染时又判不空 → 重新显示……来回翻转。所以文字与媒体只看 DOM + computed style
  // （computed style 不需要布局，frame 不渲染时照样取得到），收起前后结论一致。
  // 唯一依赖布局的是「整体占高度」（只有背景色 / 边框的色块）：它只在渲染时成立，只能把
  // 「显示着的记录」判成不空，不会把收起的记录翻回来。
  function isEmpty() {
    if (pendingAssets > 0) return false;
    var body = document.body;
    if (!body) return true;
    if (body.scrollHeight > 1) return false;
    if (hasVisibleText(body)) return false;
    var media = body.querySelectorAll(MEDIA);
    var hidden = hiddenCheck();
    for (var i = 0; i < media.length; i++) {
      if (!hidden(media[i])) return false;
    }
    return true;
  }
  // el 自身是否看不见：自己或任一祖先 display:none，或自己的 computed visibility 不是 visible
  // （visibility 是继承属性，子元素可以设回 visible，所以只看自己这一层）。祖先的 display
  // 结论在一次判定内缓存。
  function hiddenCheck() {
    var displayNone = new Map();
    function undisplayed(el) {
      if (!el || el.nodeType !== 1) return false;
      if (displayNone.has(el)) return displayNone.get(el);
      var none = getComputedStyle(el).display === 'none' || undisplayed(el.parentElement);
      displayNone.set(el, none);
      return none;
    }
    return function (el) {
      return undisplayed(el) || getComputedStyle(el).visibility !== 'visible';
    };
  }
  // 有没有看得见的文字：见到第一个就够，长词条不必逐个文字节点取样式。口径同 visibleText。
  function hasVisibleText(root) {
    var hidden = hiddenCheck();
    var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (var node = walker.nextNode(); node; node = walker.nextNode()) {
      if (!/\\S/.test(node.data)) continue;
      var parent = node.parentElement;
      if (parent && !parent.closest(NON_RENDERED_TEXT_HOSTS) && !hidden(parent)) return true;
    }
    return false;
  }
  // 看得见的文字：跳过脚本 / 样式 / template / noscript 里的文字节点，以及被 CSS 藏起来的。
  function visibleText(root) {
    var out = '';
    var hidden = hiddenCheck();
    var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (var node = walker.nextNode(); node; node = walker.nextNode()) {
      var parent = node.parentElement;
      if (!parent || parent.closest(NON_RENDERED_TEXT_HOSTS) || hidden(parent)) continue;
      out += node.data;
    }
    return out;
  }
  var lastEmpty = null;
  // 按视口排版的内容（BUG-6136，物書堂转换版检索占位壳的结果面板：列表高度取
  // visualViewport.height 减去自身位置）：内容把主体放进**自己的**纵向滚动容器、按视口
  // 定它的高。frame 按内容撑高时视口就是内容本身，两者互相收缩，滚动容器被压到最小
  // （64px）。与竖排同一个解法：父页面给固定阅读高度，frame 自己纵向滚动。判据（与竖排
  // 「竖排元素承载了一半以上的文字」同一思路）：某个纵向滚动容器里藏着的内容不少于整个
  // 文档露出来的高度——小的「例句框」那种局部滚动不算。一旦成立就不再回退，免得结果
  // 变少时来回切换。
  var viewportBound = false;
  function isViewportBound() {
    if (viewportBound) return true;
    var body = document.body;
    if (!body) return false;
    var shown = Math.max(document.documentElement.scrollHeight, body.scrollHeight);
    var all = body.getElementsByTagName('*');
    for (var i = 0; i < all.length && i < 5000; i++) {
      var el = all[i];
      var hidden = el.scrollHeight - el.clientHeight;
      if (hidden < 2 || hidden < shown) continue;
      var overflow = getComputedStyle(el).overflowY;
      if (overflow !== 'auto' && overflow !== 'scroll') continue;
      viewportBound = true;
      document.documentElement.style.overflowY = 'auto';
      return true;
    }
    return false;
  }
  // 与父页面 __dictSandboxMaxHeight 同一个上限：超过才由 frame 自己滚。
  var maxFrameHeight = document.documentElement.hasAttribute('data-fushi-article') ? 200000 : 20000;
  // 第一次报高度就是父页面把 frame 亮出来的时刻：等这一屏用到的词典字体换好再报，不然先画一遍
  // 替代字体、再整段跳成词典字体。字体迟迟不来（1 秒）就不等了。
  var fontsSettled = false;
  var onSettled = null;
  var beforeReveal = null;
  var recheckFonts = null;
  function whenFontsSettled(done) {
    var over = false;
    var finish = function () { if (!over) { over = true; done(); } };
    if (!document.fonts) { finish(); return; }
    setTimeout(finish, 1000);
    // 不等 document.fonts.ready：frame 还没露面时 Chromium 不走渲染，它迟迟不完成。
    // 连着两次都没有在加载才算好——「加载失败 = 用得上」的登记（fontWanted）夹在两次之间。
    var idle = 0;
    var timer = 0;
    var check = function () {
      timer = 0;
      if (over) return;
      void document.documentElement.offsetHeight; // 排版才知道要用哪些字体
      idle = pendingFonts > 0 || document.fonts.status === 'loading' ? 0 : idle + 1;
      if (idle >= 2) finish();
      else timer = setTimeout(check, idle ? 0 : 10);
    };
    // 字体一换上就查，不等下一次轮询。
    recheckFonts = function () {
      if (over || !timer) return;
      clearTimeout(timer);
      timer = setTimeout(check, 0);
    };
    check();
  }
  // 同一个 WebKit 缺陷也作用在排版上：根元素的可用宽度是 clientWidth 而不是看得见的 innerWidth——横排
  // 一行排到 frame 外面，竖排从更右边起笔、开头几列看不见。把根元素按回看得见的宽度。
  function fitRoot() {
    var root = document.documentElement;
    var extra = root.clientWidth - window.innerWidth;
    var fix = extra > 1 && window.innerWidth > 0;
    var vertical = /^(?:vertical|sideways)/.test(getComputedStyle(root).writingMode || '');
    root.style.marginRight = fix && vertical ? extra + 'px' : '';
    root.style.maxWidth = fix && !vertical ? window.innerWidth + 'px' : '';
  }
  window.addEventListener('resize', fitRoot);
  // 内容在根元素上占多宽 / 多高。frame 被父页面的 CSS zoom 放大时，WebKit 的 clientWidth /
  // clientHeight 多乘了一遍 zoom（innerWidth 没有），scrollWidth / scrollHeight 又不小于它：照它撑
  // 大 frame，下一次量到的更大，一路涨到上限（BUG-6798）。这时改量内容自己的框。
  function contentExtent(horizontal) {
    var root = document.documentElement;
    var scroll = horizontal ? root.scrollWidth : root.scrollHeight;
    var client = horizontal ? root.clientWidth : root.clientHeight;
    var view = horizontal ? window.innerWidth : window.innerHeight;
    if (scroll > client || client <= view + 1 || !document.body) return scroll;
    var range = document.createRange();
    range.selectNodeContents(document.body);
    var inner = range.getBoundingClientRect(), body = document.body.getBoundingClientRect();
    // 横向只有竖排（从右沿往左长）才量。
    var extent = horizontal ? view - Math.min(inner.left, body.left) : Math.max(inner.bottom, body.bottom);
    return Math.max(view, Math.ceil(extent));
  }
  function reportHeight() {
    if (!fontsSettled) return;
    fitRoot();
    var root = document.documentElement;
    var height = Math.ceil(Math.max(contentExtent(false), document.body ? document.body.scrollHeight : 0));
    var vertical = isVertical();
    var viewport = !vertical && isViewportBound();
    if (vertical) {
      // 整条阅读的 frame 已撑到内容全宽，横向滚动归父页面；这里再留 auto，缩放取整差不到 1px 就
      // 会多出一条滚动条。
      root.style.overflowX = articleMode === 'vertical' ? 'hidden' : 'auto';
    } else if (viewport || height > maxFrameHeight) {
      root.style.overflowY = 'auto';
    } else {
      root.style.overflowY = 'hidden';
    }
    var empty = isEmpty();
    var key = vertical ? 'vertical' : viewport ? 'viewport' : height;
    if (key !== lastHeight || empty !== lastEmpty) {
      lastHeight = key;
      lastEmpty = empty;
      post({ type: 'height', value: height, vertical: vertical, viewport: viewport, empty: empty });
    }
  }
  function sandboxInnerVerticalScroller(target, dy) {
    var node = target && target.nodeType === 3 ? target.parentElement : target;
    var root = document.documentElement;
    while (node && node.nodeType === 1) {
      var canScroll = false;
      if (node === root) {
        canScroll = node.style.overflowY === 'auto' && node.scrollHeight > node.clientHeight + 2;
      } else if (node !== document.body) {
        var st = getComputedStyle(node);
        var oy = st.overflowY;
        var ox = st.overflowX;
        var minOv = (ox === 'auto' || ox === 'scroll') ? 8 : 2;
        canScroll = (oy === 'auto' || oy === 'scroll') && node.scrollHeight > node.clientHeight + minOv;
      }
      if (canScroll) {
        var atTop = node.scrollTop <= 0.5;
        var atBottom = node.scrollTop + node.clientHeight >= node.scrollHeight - 1;
        if ((dy < 0 && !atTop) || (dy > 0 && !atBottom)) return node;
      }
      if (node === root) break;
      node = node.parentElement;
    }
    return null;
  }
  // 竖排时纵向滚轮翻成横向：读竖排就是从右往左翻；翻到头不拦，让外层照常滚。
  // app 内（data-fushi-inapp-wheel）：WebView2 的 SendMouseInput(WHEEL) 直接落在子 frame 上且
  // wheel 不跨 iframe 冒泡，若放任浏览器走 OOPIF 原生滚轮回退会触发 BUG-5555 的 250ms 缓动速度重置
  // 与 500ms 边界锁死，故未被内部真正滚动容器消费的纵向/快捷键滚轮统一转发给父弹窗 1:1 处理器。
  window.addEventListener('wheel', function (event) {
    if (lastHeight === 'vertical' && !event.ctrlKey && Math.abs(event.deltaY) > Math.abs(event.deltaX)) {
      var scroller = document.scrollingElement || document.documentElement;
      var before = scroller.scrollLeft;
      var delta = event.deltaMode === 1 ? event.deltaY * 16 : event.deltaY;
      scroller.scrollLeft = before - delta;
      if (scroller.scrollLeft !== before) {
        event.preventDefault();
        return;
      }
    }
    if (!document.documentElement.hasAttribute('data-fushi-inapp-wheel') ||
        document.documentElement.hasAttribute('data-fushi-article')) {
      return;
    }
    var absY = Math.abs(event.deltaY);
    var absX = Math.abs(event.deltaX);
    if (!event.ctrlKey && !event.altKey) {
      if (absY === 0 || absX > absY + 6) return;
      var inner = sandboxInnerVerticalScroller(event.target, event.deltaY);
      if (inner) {
        event.preventDefault();
        var stepPx = event.deltaMode === 1
          ? event.deltaY * 16
          : (event.deltaMode === 2 ? event.deltaY * (window.innerHeight || 400) : event.deltaY);
        inner.scrollBy({ top: stepPx, behavior: 'auto' });
        return;
      }
    } else if (absY === 0) {
      return;
    }
    event.preventDefault();
    post({
      type: 'popupWheel',
      dx: event.deltaX,
      dy: event.deltaY,
      wheelDeltaX: event.wheelDeltaX,
      wheelDeltaY: event.wheelDeltaY,
      mode: event.deltaMode,
      ctrl: !!event.ctrlKey,
      alt: !!event.altKey,
      shift: !!event.shiftKey,
      meta: !!event.metaKey
    });
  }, { passive: false });
  document.addEventListener('DOMContentLoaded', function () {
    whenFontsSettled(function () {
      fontsSettled = true;
      if (beforeReveal) beforeReveal();
      reportHeight();
      if (onSettled) onSettled();
    });
    try {
      var ro = new ResizeObserver(reportHeight);
      ro.observe(document.documentElement);
      if (document.body) ro.observe(document.body);
    } catch (e) { setInterval(reportHeight, 500); }
    // 已被收起的记录 frame 不渲染，ResizeObserver 不再触发；脚本晚填进内容、或改 class / style
    // 让藏着的内容露出来时，靠 DOM 变化重判，记录才能重新显示出来（BUG-6133）。只在当前判为空时重判。
    try {
      new MutationObserver(function () { if (lastEmpty) reportHeight(); })
        .observe(document.body || document.documentElement,
          { childList: true, subtree: true, characterData: true, attributes: true });
    } catch (e) {}
  });
  window.addEventListener('load', reportHeight);
  window.addEventListener('error', function (event) {
    post({ type: 'error', message: String(event && event.message || '') });
  });
  function rectOf(x, y, element) {
    var r = element ? element.getBoundingClientRect() : null;
    return r ? { x: r.left, y: r.top, width: r.width, height: r.height, vertical: /^(?:vertical|sideways)/.test(getComputedStyle(element).writingMode || '') }
             : { x: x, y: y, width: 0, height: 0 };
  }
  // 点中的那个字的框，带上它是不是竖排：竖排时宿主把弹窗放在这一列的左右侧，不压住正在读的列。
  function charRect(node, offset, x, y) {
    var range = document.createRange();
    range.setStart(node, offset);
    range.setEnd(node, offset + 1);
    var rects = range.getClientRects();
    var hit = null;
    for (var i = 0; i < rects.length && !hit; i++) {
      var r = rects[i];
      if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) hit = r;
    }
    var rect = hit ? { x: hit.left, y: hit.top, width: hit.width, height: hit.height } : rectOf(x, y, null);
    var parent = node.parentElement;
    rect.vertical = !!parent && /^(?:vertical|sideways)/.test(getComputedStyle(parent).writingMode || '');
    return rect;
  }
  function baseText(anchor) {
    var clone = anchor.cloneNode(true);
    var ruby = clone.querySelectorAll('rt,rp');
    for (var i = 0; i < ruby.length; i++) ruby[i].remove();
    return (clone.textContent || '').trim();
  }
  var stop = /[\\s\\u3000-\\u3002\\uff01\\uff0c\\uff0e\\uff1a\\uff1b\\uff1f\\u300c-\\u300f.,;:!?()\\[\\]{}\\u0022\\u0027<>]/;
  function isJapanese(code) {
    return (code >= 0x3040 && code <= 0x30ff) || (code >= 0x3400 && code <= 0x9fff) ||
           (code >= 0xf900 && code <= 0xfaff) || (code >= 0xff66 && code <= 0xff9f);
  }
  function anchorOf(event) {
    var target = event.target && event.target.nodeType === 3 ? event.target.parentElement : event.target;
    return target && target.nodeType === 1 ? rawClosest.call(target, 'a[href]') : null;
  }
  // caretRangeFromPoint 给的是离点最近的字间缝：点在字的右半边，偏移已经指向下一个字
  // （BUG-4753，点「訪」查成「問」）。与 selection.js getCharacterAtPoint 同一判据：在
  // caret、caret-1、caret+1 里取字框真包含这一点的那个字；都不包含就不算点中字。
  function hitOffset(node, caret, x, y) {
    var probe = document.createRange();
    var order = [caret, caret - 1, caret + 1];
    for (var i = 0; i < order.length; i++) {
      var offset = order[i];
      if (offset < 0 || offset >= node.data.length) continue;
      probe.setStart(node, offset);
      probe.setEnd(node, offset + 1);
      var rects = probe.getClientRects();
      for (var j = 0; j < rects.length; j++) {
        var r = rects[j];
        if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return offset;
      }
    }
    return -1;
  }
  function isSoundLink(anchor) {
    return /^sound:/i.test((anchor.getAttribute('href') || '').trim());
  }
  // sound:// 是 MDict 约定由宿主从 MDD 取字节播放的协议，沙箱里的词典脚本自己播不了
  // （CSP 不放行网络与相对路径媒体）。词典脚本却常在释义根节点上委托接管 speaker 点击并
  // return false（LDOCE5++ 的 LM5Switch.js 在桌面 Chrome UA 下改走 ldoceonline 在线发音），
  // 冒泡阶段的监听因此既收不到、也被 defaultPrevented 挡掉，发音整个哑掉。所以在 window
  // 捕获阶段先接住：早于词典脚本的任何监听，只阻止默认导航、不拦传播，词典自己的 UI 照跑。
  window.addEventListener('click', function (event) {
    var anchor = anchorOf(event);
    if (!anchor || !isSoundLink(anchor)) return;
    event.preventDefault();
    post({ type: 'link', href: anchor.getAttribute('href') || '', text: baseText(anchor),
           rect: rectOf(event.clientX, event.clientY, anchor) });
  }, true);
  // 词典脚本自己接管的点击（OALDPE 顶部的 noun / verb / All 词性切换、OALD 的 Verb Forms
  // 折叠……）不能再被当成点词查词。这类控件多是没有 href 的 span，词典脚本用元素监听或
  // jQuery 委托处理，通常既不 preventDefault 也不拦传播；点的若是已选中的那一项，或脚本
  // 在定时器里才改 DOM，这次点击期间 DOM 根本不变。所以不看「点完变没变」，看「词典脚本
  // 有没有认领被点的这个控件」（dictScriptClaims），DOM 同步变动只作补充（dictScriptReacted）。
  // 本辅助脚本排在全部词典脚本之前执行，下面的记录在词典脚本注册任何监听之前就已就位。
  //
  // 「控件」= 被点元素自身或祖先里、文字不超过 CONTROL_TEXT_MAX 的元素（<html> / <body> 除外）：
  // 词性标签、折叠标题、按钮都在此列；整条词条、整个释义容器不算——词典常在根节点上挂一个
  // 总监听，若把它也算认领，整本词典的点词查词就废了。
  var CLAIM_TYPES = { click: 1, mousedown: 1, mouseup: 1, pointerdown: 1, pointerup: 1, touchstart: 1, touchend: 1 };
  var CLAIM_PROPS = ['onclick', 'onmousedown', 'onmouseup', 'onpointerdown', 'onpointerup', 'ontouchstart', 'ontouchend'];
  var CONTROL_TEXT_MAX = 64;
  var rawClosest = Element.prototype.closest;
  var rawMatches = Element.prototype.matches;
  function isContent(node) {
    return !!node && node.nodeType === 1 && node !== document.documentElement && node !== document.body;
  }
  function isControl(node) {
    return isContent(node) && (node.textContent || '').trim().length <= CONTROL_TEXT_MAX;
  }
  // ① 词典脚本在哪些元素上直接挂了点击类监听（jQuery 的 .on / .click 最终也落到这里）。
  var boundListeners = new WeakMap();
  (function () {
    var proto = EventTarget.prototype;
    var add = proto.addEventListener;
    var remove = proto.removeEventListener;
    proto.addEventListener = function (type, listener) {
      if (listener && CLAIM_TYPES[type] && isContent(this)) {
        boundListeners.set(this, (boundListeners.get(this) || 0) + 1);
      }
      return add.apply(this, arguments);
    };
    proto.removeEventListener = function (type, listener) {
      if (listener && CLAIM_TYPES[type] && isContent(this)) {
        var count = boundListeners.get(this) || 0;
        if (count > 0) boundListeners.set(this, count - 1);
      }
      return remove.apply(this, arguments);
    };
  })();
  // ② 委托式监听（挂在 document / 容器上，先用选择器认目标）：这次点击派发期间，词典代码
  //    对哪些元素做过选择器判断并命中。jQuery 的委托不走原生 matches（带 seed 的选择器由它
  //    自己的匹配器求值），另在 jQueryClaims 里按它登记的选择器比对。
  var selectorHits = null;
  function recordHit(element) {
    if (selectorHits && element && selectorHits.length < 256) selectorHits.push(element);
  }
  Element.prototype.closest = function () {
    var hit = rawClosest.apply(this, arguments);
    if (hit) recordHit(hit);
    return hit;
  };
  Element.prototype.matches = function () {
    var hit = rawMatches.apply(this, arguments);
    if (hit) recordHit(this);
    return hit;
  };
  if (typeof Element.prototype.webkitMatchesSelector === 'function') {
    var rawWebkitMatches = Element.prototype.webkitMatchesSelector;
    Element.prototype.webkitMatchesSelector = function () {
      var hit = rawWebkitMatches.apply(this, arguments);
      if (hit) recordHit(this);
      return hit;
    };
  }
  // 词典自带的 jQuery 可能改过名（noConflict），按形状在全局里找。
  function jQueries() {
    var found = [];
    var keys = [];
    try { keys = Object.keys(window); } catch (e) {}
    for (var i = 0; i < keys.length; i++) {
      var value;
      try { value = window[keys[i]]; } catch (e) { continue; }
      if (typeof value === 'function' && value.fn && typeof value.fn.jquery === 'string' &&
          typeof value._data === 'function' && found.indexOf(value) < 0) found.push(value);
    }
    return found;
  }
  function jQueryClaims(chain) {
    var jqs = jQueries();
    var holders = chain.concat([document]);
    for (var j = 0; j < jqs.length; j++) {
      for (var h = 0; h < holders.length; h++) {
        var events = null;
        try { events = jqs[j]._data(holders[h], 'events'); } catch (e) {}
        if (!events) continue;
        for (var type in events) {
          if (!CLAIM_TYPES[type] || !events[type]) continue;
          for (var k = 0; k < events[type].length; k++) {
            var selector = events[type][k] && events[type][k].selector;
            if (!selector) continue;
            for (var c = 0; c < chain.length && chain[c] !== holders[h]; c++) {
              if (!isControl(chain[c])) continue;
              try { if (rawMatches.call(chain[c], selector)) return true; } catch (e) {}
            }
          }
        }
      }
    }
    return false;
  }
  function dictScriptClaims(target) {
    var chain = [];
    for (var node = target; node && node.nodeType === 1; node = node.parentElement) chain.push(node);
    var i;
    var hits = selectorHits || [];
    for (i = 0; i < hits.length; i++) {
      if (chain.indexOf(hits[i]) >= 0 && isControl(hits[i])) return true;
    }
    for (i = 0; i < chain.length; i++) {
      if (!isControl(chain[i])) continue;
      if (boundListeners.get(chain[i]) > 0) return true;
      for (var p = 0; p < CLAIM_PROPS.length; p++) {
        if (typeof chain[i][CLAIM_PROPS[p]] === 'function') return true;
      }
    }
    if (jQueryClaims(chain)) return true;
    // ③ 词典 CSS 把控件标成可点（cursor: pointer），且不是从外层大容器继承来的。
    var outer = null;
    for (i = 0; i < chain.length; i++) {
      if (isContent(chain[i]) && !isControl(chain[i])) { outer = chain[i]; break; }
    }
    var inherited = false;
    try { inherited = !!outer && getComputedStyle(outer).cursor === 'pointer'; } catch (e) {}
    if (!inherited) {
      for (i = 0; i < chain.length && chain[i] !== outer; i++) {
        if (!isControl(chain[i])) continue;
        try { if (getComputedStyle(chain[i]).cursor === 'pointer') return true; } catch (e) {}
      }
    }
    return false;
  }
  // ④ 补充：这次点击派发期间，词典脚本同步改了被点元素的祖先链或后代（<html> / <body> 除外，
  //    免得「每次点击都顺手改别处」的全局监听把整本词典的点词废掉）。
  var clickObserver = null;
  try { clickObserver = new MutationObserver(function () {}); } catch (e) {}
  window.addEventListener('click', function () {
    selectorHits = [];
    if (!clickObserver) return;
    clickObserver.disconnect();
    clickObserver.observe(document.documentElement,
      { subtree: true, childList: true, attributes: true, characterData: true });
  }, true);
  function dictScriptReacted(target) {
    if (!clickObserver) return false;
    var records = clickObserver.takeRecords();
    clickObserver.disconnect();
    for (var i = 0; i < records.length; i++) {
      var node = records[i].target;
      if (node && node.nodeType !== 1) node = node.parentElement;
      if (!node || node === document.documentElement || node === document.body) continue;
      if (node === target || node.contains(target) || target.contains(node)) return true;
    }
    return false;
  }
  // 页内跳转（#id、MDict 的 entry://#id）：在本词典块里滚到目标，不拿链接文字去查词。
  // iframe 按内容撑高、自己不滚动，真正滚动的是父页面，所以只报目标在 frame 里的纵坐标。
  // 词典脚本自己也处理跳转时照样滚（它在不滚动的 iframe 里滚不动），所以不看认领判据。
  function fragmentOf(anchor) {
    var href = (anchor.getAttribute('href') || '').trim();
    var match = /^(?:entry:\\/\\/)?#(.+)$/i.exec(href);
    if (match) {
      try { return decodeURIComponent(match[1]); } catch (e) { return match[1]; }
    }
    // entry://<键>#<锚>：锚在本条释义里就是页内跳转（词条自己的语义索引链接常这样写）；
    // 不在就交给父页面按键回查（BUG-6136）。
    match = /^entry:\\/\\/[^#]+#(.+)$/i.exec(href);
    if (!match) return null;
    var id;
    try { id = decodeURIComponent(match[1]); } catch (e) { id = match[1]; }
    return fragmentTarget(id) ? id : null;
  }
  // 目标右沿离 frame 右沿多远。竖排正文往左长：frame 的宽度随内容撑开时，离左沿的距离会变，
  // 离右沿的不变。
  function fromRight(rect) { return window.innerWidth - rect.right; }
  function fragmentTarget(id) {
    var byId = document.getElementById(id);
    if (byId) return byId;
    var named = document.getElementsByName(id);
    return named.length ? named[0] : null;
  }
  window.addEventListener('click', function (event) {
    var target = event.target && event.target.nodeType === 3 ? event.target.parentElement : event.target;
    var reacted = target ? dictScriptReacted(target) : false;
    // 必须在下面替链接 preventDefault 之前读：之后读到的就是我们自己设的。
    var dictPrevented = event.defaultPrevented;
    var anchor = anchorOf(event);
    if (anchor && isSoundLink(anchor)) { selectorHits = null; return; }
    if (anchor) {
      event.preventDefault();
      var fragment = fragmentOf(anchor);
      if (fragment !== null) {
        selectorHits = null;
        var jumpTo = fragmentTarget(fragment);
        if (jumpTo) {
          var jumpRect = jumpTo.getBoundingClientRect();
          post({ type: 'scroll', y: jumpRect.top, right: fromRight(jumpRect) });
        }
        return;
      }
    }
    // 链接本来就是控件（UA 样式给它 cursor: pointer），认领判据只用在点词上；链接只在词典
    // 脚本明确接管（preventDefault / 同步改了它）时不回查，交叉引用照常可用。
    var claimed = dictPrevented || reacted || (!anchor && !!target && dictScriptClaims(target));
    selectorHits = null;
    if (claimed) return;
    if (anchor) {
      post({ type: 'link', href: anchor.getAttribute('href') || '', text: baseText(anchor),
             rect: rectOf(event.clientX, event.clientY, anchor) });
      return;
    }
    if (!document.caretRangeFromPoint) return;
    var range = document.caretRangeFromPoint(event.clientX, event.clientY);
    if (!range || range.startContainer.nodeType !== 3) return;
    var data = range.startContainer.data;
    var start = hitOffset(range.startContainer, range.startOffset, event.clientX, event.clientY);
    if (start < 0) return;
    if (!isJapanese(data.charCodeAt(start))) {
      while (start > 0 && !stop.test(data[start - 1])) start--;
    }
    var charAt = hitOffset(range.startContainer, range.startOffset, event.clientX, event.clientY);
    var end = start;
    while (end < data.length && end - start < 20 && !stop.test(data[end])) end++;
    if (end <= start) return;
    post({ type: 'select', text: data.slice(start, end),
           rect: charRect(range.startContainer, charAt, event.clientX, event.clientY) });
  });
  // 词典翻阅的整条阅读（宿主在 <html data-fushi-article> 上标了呈现）：竖排时 frame 的高度
  // 由父页面钉成整屏，这里报内容宽度让 frame 横向撑开、滚轮交给父页面横向翻页；锚点跳转
  // 由父页面请求、这里回报目标在 frame 里的位置（父页面看不见沙箱内部）。查词弹窗不走这段。
  var articleMode = document.documentElement.getAttribute('data-fushi-article') || '';
  // 词典声明了竖排，这一页不一定是：物書堂的附录、索引、扫描页自己写着横排（或什么都没写），塞进
  // 竖排版面只剩右边一窄条。正文自己排成竖排的才按竖排呈现，否则这一页按横排，并告诉父页面。
  var settleOrientation = function () {
    if (articleMode !== 'vertical' || !document.body) return;
    var vertical = isVertical();
    // 正文还没有字（等脚本填）：看最外几层有没有写竖排。
    if (!vertical && !hasVisibleText(document.body)) {
      for (var el = document.body, i = 0; el && i < 6 && !vertical; el = el.firstElementChild, i++) {
        vertical = /^(?:vertical|sideways)/.test(getComputedStyle(el).writingMode || '');
      }
    }
    if (vertical) {
      var sheet = document.querySelector('style[data-fushi-vertical]');
      if (sheet) sheet.media = 'all';
      window.addEventListener('wheel', function (event) {
        if (event.ctrlKey) return;
        event.preventDefault();
        post({ type: 'wheel', dx: event.deltaX, dy: event.deltaY, mode: event.deltaMode });
      }, { passive: false });
    } else {
      articleMode = 'horizontal';
      document.documentElement.setAttribute('data-fushi-article', articleMode);
    }
    post({ type: 'orientation', vertical: vertical });
  };
  if (articleMode) {
    var lastWidth = -1;
    var reportWidth = function () {
      // 字体没换好时量到的宽度作不得数：报了父页面就撑一次 frame，换好再撑一次，白排两遍。
      if (articleMode !== 'vertical' || !fontsSettled) return;
      var width = contentExtent(true);
      if (width !== lastWidth) { lastWidth = width; post({ type: 'width', value: width }); }
    };
    // 词典自己的样式常把竖排正文限成一段高（物書堂转换版：min(40em, 80vh)），那是给几条叠着看
    // 准备的。整条阅读一次只有这一条，最外层的竖排块撑满整屏；里面的版式不动。
    var filled = [];
    // 用 innerHeight 的像素，不用 100vh / 100%：宿主 <html> 有 zoom 时，WebKit 的 frame 里这两个
    // 都少算了缩放，正文只占八成高。
    var setFilled = function () {
      if (articleMode !== 'vertical') return;
      document.documentElement.style.height = window.innerHeight + 'px';
      filled.forEach(function (item) {
        item.el.style.setProperty('height', (window.innerHeight - item.margin) + 'px', 'important');
      });
    };
    var fillHeight = function () {
      if (articleMode !== 'vertical' || !document.body) return;
      var fill = function (el, depth) {
        var style = getComputedStyle(el);
        if (style.display === 'contents') {
          if (depth < 6) for (var c = el.firstElementChild; c; c = c.nextElementSibling) fill(c, depth + 1);
          return;
        }
        if (style.display !== 'block' && style.display !== 'flow-root') return;
        if (style.position === 'absolute' || style.position === 'fixed' || style.float !== 'none') return;
        if ((style.writingMode || '').indexOf('vertical') !== 0) return;
        if (!hasVisibleText(el)) return;
        el.style.setProperty('box-sizing', 'border-box', 'important');
        el.style.setProperty('max-height', 'none', 'important');
        // 先放开高度再读外边距：高度写死、撑不满时，WebKit 把剩下的空也算进 marginBottom。
        el.style.setProperty('height', 'auto', 'important');
        filled.push({ el: el, margin: (parseFloat(style.marginTop) || 0) + (parseFloat(style.marginBottom) || 0) });
      };
      for (var c = document.body.firstElementChild; c; c = c.nextElementSibling) fill(c, 0);
      setFilled();
    };
    // 父页面 → 本文档的锚点请求只走这里交出去的专用 port：本文档是不透明源，父页面若用
    // window.postMessage 只能对 '*' 广播；port 由本文档自己建、随 articleReady 交给父页面，
    // 父页面认 frame 的口径与其它沙箱消息相同（origin 'null' + 在册 frame 的 contentWindow）。
    var anchored = '';
    var anchorAt = '';
    var reportAnchor = function () {
      if (!anchored) return;
      var target = fragmentTarget(anchored);
      if (!target) return;
      var rect = target.getBoundingClientRect();
      var at = Math.round(rect.top) + ',' + Math.round(fromRight(rect));
      if (at === anchorAt) return;
      anchorAt = at;
      post({ type: 'anchor', id: anchored, y: rect.top, right: fromRight(rect) });
    };
    var anchorRequest = function (event) {
      var data = event.data;
      if (!data || data.type !== 'fushi-article-anchor') return;
      anchored = String(data.id || '');
      anchorAt = '';
      reportAnchor();
    };
    // 字体、图片晚到会把目标推走：用户还没动过手就跟着重报，动了就不再跟。
    ['wheel', 'touchstart', 'pointerdown', 'keydown'].forEach(function (type) {
      window.addEventListener(type, function () {
        if (!anchored) return;
        anchored = '';
        post({ type: 'anchorRelease' });
      }, { passive: true, capture: true });
    });
    beforeReveal = reportWidth;
    document.addEventListener('DOMContentLoaded', function () {
      settleOrientation();
      fitRoot();
      fillHeight();
      reportWidth();
      var reflowed = function () { reportWidth(); reportAnchor(); };
      try {
        var articleSize = new ResizeObserver(reflowed);
        articleSize.observe(document.documentElement);
        if (document.body) articleSize.observe(document.body);
      } catch (e) { setInterval(reflowed, 500); }
      // 父页面按报出的宽度改了 frame：锚点到右沿的距离要按新尺寸重量。
      window.addEventListener('resize', function () { setFilled(); reflowed(); });
      if (document.fonts && document.fonts.addEventListener) {
        document.fonts.addEventListener('loadingdone', reflowed);
      }
      var channel = typeof MessageChannel === 'function' ? new MessageChannel() : null;
      if (channel) channel.port1.onmessage = anchorRequest;
      // 排在第一个高度之后：frame 还是 0 高时问锚点，父页面滚不到位。
      onSettled = function () { post({ type: 'articleReady' }, channel ? [channel.port2] : []); };
      if (fontsSettled) onSettled();
    });
    {
      // 横排整条阅读的左右滑 = 上一条 / 下一条：WebView 在 Flutter 手势竞技场里吃掉了水平
      // 拖（TODO-896），只能在页面里认。判据与宿主文档同一套（__fushiArticleSwipeDir）。
      var swipeStart = null;
      window.addEventListener('touchstart', function (event) {
        var touch = event.touches && event.touches.length === 1 ? event.touches[0] : null;
        swipeStart = touch && !swipeInScroller(event.target)
          ? { x: touch.clientX, y: touch.clientY, at: Date.now() } : null;
      }, { passive: true });
      window.addEventListener('touchend', function (event) {
        var start = swipeStart;
        swipeStart = null;
        var touch = event.changedTouches && event.changedTouches[0];
        if (!start || !touch || articleMode === 'vertical') return;
        var dx = touch.clientX - start.x;
        var dy = touch.clientY - start.y;
        if (Date.now() - start.at > 700 || Math.abs(dx) < 64 || Math.abs(dx) < 2 * Math.abs(dy)) return;
        var sel = window.getSelection ? window.getSelection() : null;
        if (sel && !sel.isCollapsed) return;
        post({ type: 'swipe', dir: dx < 0 ? 1 : -1 });
      }, { passive: true });
      var swipeInScroller = function (node) {
        for (var el = node && node.nodeType === 1 ? node : (node && node.parentElement);
             el && el !== document.documentElement; el = el.parentElement) {
          var ox = getComputedStyle(el).overflowX;
          if ((ox === 'auto' || ox === 'scroll') && el.scrollWidth > el.clientWidth) return true;
        }
        return false;
      };
    }
  }
})();`;

// ── 词典脚本的 localStorage（拍板台 c3n-b6Qmjg）─────────────────────────────────────────
// 沙箱 frame 没有 allow-same-origin，文档是不透明源：读 window.localStorage /
// sessionStorage 直接抛 SecurityError。带设置页的 MDX 词典（韦氏高阶双解的 maldpeconfig、
// OALDPEX 的 oaldcfg）开头就读 localStorage 里的选项，一抛错整段初始化脚本中止：选项点不动、
// 默认该收起的块全部展开。给不了同源（那等于撤掉沙箱），所以存储由宿主代持：
//   · 沙箱文档里先装一个 Storage 形状的对象顶替 window.localStorage（DICT_SANDBOX_STORAGE_JS，
//     排在辅助脚本与全部词典脚本之前）。初值是宿主在生成文档时写进去的这本词典的快照，
//     读是同步的；写入按微任务攒成一条 storage 消息交给父页面。
//   · 父页面按 frame 所属词典把写入攒一小段时间（DICT_STORAGE_FLUSH_MS），经 dictStorage 桥
//     交宿主落盘（app：Dart DictScriptStorage，一本词典一个文件；浏览器扩展：chrome.storage.local）。
//   · 存储按词典名分区：一本词典读不到别的词典写的值；宿主自己的 localStorage / cookie 不经这里。
//   · sessionStorage 只在这个 frame 里活着，不过桥。document.cookie 不垫（仍按不透明源抛错）。
// 配额与浏览器的 localStorage 同构（超了抛 QuotaExceededError），三个数与 Dart
// kDictScriptStorage*、dict-frame.js、bridge-shim.js 同值（dict_script_storage_test.dart 守着）。
const DICT_STORAGE_MAX_KEY_LENGTH = 256;
const DICT_STORAGE_MAX_ITEMS = 512;
const DICT_STORAGE_MAX_SIZE = 262144;
const DICT_STORAGE_FLUSH_MS = 150;

// 以 (seed, limits) 调用的函数源码。seed 是 [[key, value], …]（不用对象字面量：键可以是
// __proto__）。不含反斜杠与模板插值，原样拼进沙箱文档。
const DICT_SANDBOX_STORAGE_JS = `function (seed, limits) {
  var pending = [];
  var pendingClear = false;
  var scheduled = false;
  function flush() {
    scheduled = false;
    var message = { __fushiDictSandbox: 1, type: 'storage', clear: pendingClear, changes: pending };
    pending = [];
    pendingClear = false;
    try { parent.postMessage(message, '*'); } catch (e) {}
  }
  // key 为 null 表示 clear：它之前攒下的写入都被它盖掉。
  function persist(key, value) {
    if (key === null) {
      pending = [];
      pendingClear = true;
    } else {
      pending.push([key, value]);
    }
    if (scheduled) return;
    scheduled = true;
    Promise.resolve().then(flush);
  }
  function quota() {
    try {
      return new DOMException('The quota has been exceeded.', 'QuotaExceededError');
    } catch (e) {
      var error = new Error('The quota has been exceeded.');
      error.name = 'QuotaExceededError';
      return error;
    }
  }
  function makeStorage(initial, write) {
    var items = new Map();
    var size = 0;
    for (var i = 0; i < initial.length; i++) {
      var pair = initial[i];
      if (!pair || typeof pair[0] !== 'string' || typeof pair[1] !== 'string' || items.has(pair[0])) continue;
      items.set(pair[0], pair[1]);
      size += pair[0].length + pair[1].length;
    }
    var api = {};
    function method(name, fn) {
      Object.defineProperty(api, name, { configurable: true, writable: true, enumerable: false, value: fn });
    }
    method('getItem', function (key) {
      key = String(key);
      return items.has(key) ? items.get(key) : null;
    });
    method('setItem', function (key, value) {
      key = String(key);
      value = String(value);
      var had = items.has(key);
      var old = had ? items.get(key) : '';
      if (had && old === value) return;
      var next = had ? size - old.length + value.length : size + key.length + value.length;
      if (key.length > limits.maxKeyLength || next > limits.maxSize ||
          (!had && items.size >= limits.maxItems)) throw quota();
      items.set(key, value);
      size = next;
      if (write) write(key, value);
    });
    method('removeItem', function (key) {
      key = String(key);
      if (!items.has(key)) return;
      size -= key.length + items.get(key).length;
      items.delete(key);
      if (write) write(key, null);
    });
    method('clear', function () {
      if (!items.size) return;
      items.clear();
      size = 0;
      if (write) write(null, null);
    });
    method('key', function (index) {
      var keys = Array.from(items.keys());
      index = Math.trunc(Number(index)) || 0;
      return index >= 0 && index < keys.length ? keys[index] : null;
    });
    Object.defineProperty(api, 'length', { configurable: true, enumerable: false, get: function () { return items.size; } });
    // 具名属性访问（localStorage.foo / localStorage['foo'] = 1 / delete / in / Object.keys）
    // 与 Storage 一致：方法名优先，其余落到条目上。
    return new Proxy(api, {
      get: function (target, prop) {
        if (typeof prop === 'symbol' || prop in target) return target[prop];
        return items.has(prop) ? items.get(prop) : undefined;
      },
      set: function (target, prop, value) {
        if (typeof prop === 'symbol') {
          target[prop] = value;
          return true;
        }
        target.setItem(prop, value);
        return true;
      },
      deleteProperty: function (target, prop) {
        if (typeof prop !== 'symbol') target.removeItem(prop);
        return true;
      },
      has: function (target, prop) {
        return (typeof prop !== 'symbol' && items.has(prop)) || prop in target;
      },
      ownKeys: function () {
        return Array.from(items.keys());
      },
      getOwnPropertyDescriptor: function (target, prop) {
        if (typeof prop === 'symbol' || !items.has(prop)) return undefined;
        return { value: items.get(prop), writable: true, enumerable: true, configurable: true };
      },
    });
  }
  function install(name, storage) {
    try {
      Object.defineProperty(window, name, { configurable: true, enumerable: true, get: function () { return storage; } });
    } catch (e) {}
  }
  install('localStorage', makeStorage(seed, persist));
  install('sessionStorage', makeStorage([], null));
}`;

// 沙箱文档里装存储的那段 <script>。[seed] 是 __dictStorageLoad 的结果。
function __dictSandboxStorageScript(seed) {
    const limits = {
        maxKeyLength: DICT_STORAGE_MAX_KEY_LENGTH,
        maxItems: DICT_STORAGE_MAX_ITEMS,
        maxSize: DICT_STORAGE_MAX_SIZE,
    };
    // JSON 进 <script>：`<` 转义掉（值里的 </script> 不能收掉标签），U+2028 / U+2029 在旧引擎里
    // 是脚本源码的行终止符。
    const json = JSON.stringify(Array.isArray(seed) ? seed : [])
        .replace(/</g, '\\u003c').replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029');
    return `<script>(${DICT_SANDBOX_STORAGE_JS})(${json},${JSON.stringify(limits)});</script>`;
}

function __dictStorageBridge() {
    if (!fushiHasBridge('dictStorage')) return null;
    const bridge = window.flutter_inappwebview;
    return bridge && typeof bridge.callHandler === 'function' ? bridge : null;
}

// 词典名 → { clear, changes: Map<key, value | null> }：还没交给宿主的写入。同一个键只留最后
// 一次；clear 盖掉它之前的全部写入。
const __dictStoragePending = new Map();
let __dictStorageTimer = null;
let __dictStoragePagehide = false;

// 沙箱发来的 storage 消息：逐条校验后并进待写队列。形状不对的整条丢弃（辅助脚本不会发出
// 这种消息，只能是词典脚本伪造的）。不要求用户激活：设置页之外，词典脚本在加载时写默认值
// 也是正常行为；写入只进这本词典自己的分区，不出本机。
function __dictStorageQueue(dictName, data) {
    if (!dictName || !Array.isArray(data.changes) ||
        data.changes.length > DICT_STORAGE_MAX_ITEMS * 2) return;
    const changes = [];
    for (const change of data.changes) {
        if (!Array.isArray(change) || change.length !== 2) return;
        const key = change[0];
        const value = change[1];
        if (typeof key !== 'string' || key.length > DICT_STORAGE_MAX_KEY_LENGTH) return;
        if (value !== null && (typeof value !== 'string' || value.length > DICT_STORAGE_MAX_SIZE)) return;
        changes.push([key, value]);
    }
    const clear = data.clear === true;
    if (!clear && !changes.length) return;
    let entry = __dictStoragePending.get(dictName);
    if (!entry) {
        entry = { clear: false, changes: new Map() };
        __dictStoragePending.set(dictName, entry);
    }
    if (clear) {
        entry.clear = true;
        entry.changes.clear();
    }
    for (const [key, value] of changes) {
        entry.changes.delete(key);
        entry.changes.set(key, value);
    }
    if (!__dictStoragePagehide) {
        __dictStoragePagehide = true;
        window.addEventListener('pagehide', () => { void __dictStorageFlush(); });
    }
    if (__dictStorageTimer === null) {
        __dictStorageTimer = setTimeout(() => {
            __dictStorageTimer = null;
            void __dictStorageFlush();
        }, DICT_STORAGE_FLUSH_MS);
    }
}

// 把待写队列交给宿主（[only] 给了就只交这一本）。宿主回 false = 超配额被整批拒绝（沙箱里的
// 垫片本该先抛 QuotaExceededError，走到这里说明消息是伪造的），记一条词典脚本错误；
// 回 null = 这个宿主不存词典设置（样式预览等），设置只在当前 frame 里有效。
function __dictStorageFlush(only = null) {
    const bridge = __dictStorageBridge();
    const sends = [];
    for (const [dictName, entry] of [...__dictStoragePending]) {
        if (only !== null && dictName !== only) continue;
        __dictStoragePending.delete(dictName);
        if (!bridge) continue;
        const request = { op: 'apply', dictionary: dictName, clear: entry.clear, changes: [...entry.changes] };
        sends.push(Promise.resolve()
            .then(() => __fushiPopupBridge.callHandler('dictStorage', request))
            .then((ok) => {
                if (ok === false) {
                    reportDictScriptError(dictName, 'storage', { message: 'storage write rejected by the host' });
                }
            })
            .catch((error) => reportDictScriptError(dictName, 'storage', error)));
    }
    return Promise.all(sends);
}

// 这本词典此刻的存储快照 [[key, value], …]，写进即将生成的沙箱文档。先把这本词典的待写队列
// 交掉：同一页里刚在设置页改的选项，紧接着渲染的词条就要读到。桥调用失败只记错误、按空存储
// 渲染——词条本身要照常显示，写入是逐键的增量，不会拿这份空快照去盖掉宿主里的值。
async function __dictStorageLoad(dictName) {
    const seed = [];
    try {
        await __dictStorageFlush(dictName);
        const bridge = __dictStorageBridge();
        const reply = bridge ? await __fushiPopupBridge.callHandler('dictStorage', { op: 'load', dictionary: dictName }) : null;
        if (Array.isArray(reply)) {
            for (const pair of reply) {
                if (Array.isArray(pair) && typeof pair[0] === 'string' && typeof pair[1] === 'string') {
                    seed.push([pair[0], pair[1]]);
                }
            }
        }
    } catch (error) {
        reportDictScriptError(dictName, 'storage', error);
    }
    return seed;
}

function __dictSandboxEnsureListener() {
    if (__dictSandboxListening) return;
    __dictSandboxListening = true;
    window.addEventListener('message', __dictSandboxOnMessage);
    // 宿主在顶层新文档提交时清令牌；页面若被 bfcache 留下再恢复，本文档以为自己还
    // 锁着、原生侧却已解锁。离开时就拆掉所有沙箱，恢复后桥闭包里还留着旧令牌、
    // 再锁会被拒，于是不会再挂新的沙箱——只剩静态内容，偏安全那一侧。
    window.addEventListener('pagehide', () => {
        for (const frame of __dictSandboxFrames) frame.remove();
        __dictSandboxFrames.clear();
    });
}

function __dictSandboxFrameFor(source) {
    for (const frame of __dictSandboxFrames) {
        if (!frame.isConnected) {
            __dictSandboxFrames.delete(frame);
            continue;
        }
        if (frame.contentWindow === source) return frame;
    }
    return null;
}

// 只放行「用户刚在 iframe 里交互过」时的动作消息：用户在子 frame 里点击会把激活
// 传播到祖先 frame；不支持 userActivation 的引擎退回「焦点在这个 iframe 上」。
function __dictSandboxUserActive(frame) {
    const activation = navigator.userActivation;
    if (activation && typeof activation.isActive === 'boolean') return activation.isActive;
    return document.activeElement === frame;
}

function __dictSandboxOnMessage(event) {
    const data = event.data;
    if (!data || typeof data !== 'object' || data.__fushiDictSandbox !== 1) return;
    // 沙箱 iframe 没有 allow-same-origin，它的文档是不透明源，发来的消息 origin 恒为字面量
    // 'null'。frame 一旦被导航到真实站点，origin 就不再是 'null'——与「二次 load 即移除」
    // 互为兜底，导航后的页面发来的消息一律不认。
    if (event.origin !== 'null') return;
    const frame = __dictSandboxFrameFor(event.source);
    if (!frame) return;
    __dictSandboxHandleMessage(frame, data, event.ports);
}

// 沙箱 frame 以 0 高挂进词典块时，净化后的静态副本先留着，等沙箱报出第一个高度再撤
// （__dictSandboxReveal）。此前挂 frame 就直接换掉静态内容：frame 从 0 高撑到内容高度要
// 等沙箱文档加载、词典脚本跑完、辅助脚本报出高度，这期间整块空白（OALDPEX 这类词条带好几个
// 外联 <script src>、要先逐个取回的词典尤其明显）。沙箱迟迟不报高度，静态副本就一直顶在
// 那里——它是这条释义的兜底，与「桥没锁定 → 只留静态内容」同一口径。
const __dictSandboxPendingStatic = new WeakMap();

// 整条阅读里还在等沙箱的正文容器（__fushiArticleTrackBody 藏着它们，好了才亮出来）。
const __dictSandboxPendingWrappers = new WeakSet();

// 切换词条时留在上面的上一条正文（__fushiArticleHold）；新正文亮出来的同一刻撤掉，中间不留空白。
let __fushiArticleHeld = null;

function __fushiArticleReleaseHeld() {
    const held = __fushiArticleHeld;
    if (!held) return;
    __fushiArticleHeld = null;
    clearTimeout(held.timer);
    held.layer.remove();
}

// 整条阅读里兜底的静态副本：沙箱没起来才用得上，先不排版（整条正文按词典样式排一遍要一两百毫秒）。
// 正文容器 -> 装着静态副本的元素。
const __fushiArticleSpareStatic = new WeakMap();

function __fushiArticleShowBody(wrapper) {
    const spare = __fushiArticleSpareStatic.get(wrapper);
    if (spare) {
        __fushiArticleSpareStatic.delete(wrapper);
        if (spare.isConnected) {
            spare.style.display = '';
            __dictClearPageBackground(
                wrapper, document.documentElement.getAttribute('data-theme'), __fushiArticleClearedBackgrounds);
        }
    }
    // 上一条自己的兜底计时器也会走到这里，它不算「新正文好了」。
    if (__fushiArticleHeld && wrapper.isConnected && !__fushiArticleHeld.layer.contains(wrapper)) {
        __fushiArticleReleaseHeld();
    }
    const wasPending = __dictSandboxPendingWrappers.delete(wrapper);
    if (wrapper.style?.visibility === 'hidden') wrapper.style.visibility = '';
    // 沙箱没起来，静态副本就是正文：等着的锚点落到它上面。
    const anchor = wasPending && !wrapper.querySelector?.('iframe') && window.__fushiArticlePendingAnchor;
    if (anchor) window.__fushiArticleScrollTo(anchor);
}

function __dictSandboxIsPending(node) {
    for (let at = node; at; at = at.parentElement) {
        if (__dictSandboxPendingWrappers.has(at)) return true;
    }
    return false;
}

function __dictSandboxKeepStatic(frame, wrapper) {
    __dictSandboxPendingStatic.set(frame, [...wrapper.childNodes]);
    // 竖排整条阅读的 frame 一挂上就是整屏高，不等报高度就会和静态副本并排露出来。
    frame.style.visibility = 'hidden';
    wrapper.appendChild(frame);
}

function __dictSandboxReveal(frame) {
    const nodes = __dictSandboxPendingStatic.get(frame);
    if (!nodes) return;
    __dictSandboxPendingStatic.delete(frame);
    for (const node of nodes) node.remove();
    frame.style.visibility = '';
    if (frame.parentElement) __fushiArticleShowBody(frame.parentElement);
}

// 沙箱消息的统一处理：app 内 srcdoc 沙箱（window message，上面按 event.source 认 frame）
// 与浏览器扩展的两层 frame（MessageChannel port，见 __dictSandboxMountExtensionFrame）
// 都走这里——类型白名单、长度封顶、用户激活与限频只有这一份。
// 竖排释义 frame 的阅读高度：视口的六成，夹在 240–640px 之间（小弹窗也能读几列，
// 大窗口不至于一屏只看到一条释义的一小段）。
function __dictSandboxVerticalHeight() {
    const z = typeof __fushiPopupContentZoom === 'function' ? __fushiPopupContentZoom() : 1;
    const viewport = (window.innerHeight || 600) / z;
    return Math.round(Math.max(240 / z, Math.min(viewport * 0.6, 640 / z)));
}

// 沙箱 frame 的高度上限：防内容按 vh 定高、和 frame 互相撑。整条阅读放宽——大词条（ウィズダム英和
// 的 take 两万多 px）封在里面会内外各滚一次、多出一条滚动条。
function __dictSandboxMaxHeight() {
    return window.__fushiArticle ? 200000 : 20000;
}

// ports：随消息转交的 MessagePort（只有 app 内 srcdoc 沙箱的 articleReady 会带，见
// __fushiArticleFrameMessage）；扩展的两层 frame 由中继逐字段重建消息，不转交 port。
function __dictSandboxHandleMessage(frame, data, ports) {
    if (!data || typeof data !== 'object') return;
    const dictName = frame.getAttribute('data-dictionary') || '';
    if (data.type === 'height') {
        const height = Number(data.value);
        if (Number.isFinite(height)) {
            // 竖排释义不跟内容高度（见 DICT_SANDBOX_HELPER_JS 的 isVertical）：给固定阅读高度，
            // 内容在 frame 里横向滚动。
            // 按视口排版的内容（data.viewport，BUG-6136）同理：高度跟内容走会互相收缩。
            const vertical = data.vertical === true;
            const viewport = data.viewport === true;
            const target = vertical || viewport ? __dictSandboxVerticalHeight() : height;
            frame.toggleAttribute('data-vertical', vertical);
            frame.toggleAttribute('data-viewport', viewport);
            frame.style.height = `${Math.max(0, Math.min(target, __dictSandboxMaxHeight()))}px`;
            if (typeof data.empty === 'boolean') {
                const content = frame.closest('.glossary-content');
                if (content) __fushiApplyGlossaryEmpty(content, data.empty);
            }
            // 同一个回调里先撑高再撤静态副本：中间不经过绘制，不会露出空白。
            __dictSandboxReveal(frame);
        }
        return;
    }
    if (data.type === 'error') {
        reportDictScriptError(dictName, 'sandbox', { message: `${data.message || ''}`.slice(0, 500) });
        return;
    }
    if (data.type === 'scroll') {
        // 沙箱里点了页内跳转（#id / entry://#id）：frame 按内容撑高、不自己滚动，由这里
        // 把 frame 内纵坐标 y 处滚到弹窗可视区顶端。只动弹窗自己的滚动，不碰原生桥，
        // 所以不占下面的动作节流；仍要求用户激活，沙箱脚本不能自顾自地把弹窗滚走。
        if (!__dictSandboxUserActive(frame)) return;
        // 竖排整条阅读：目标所在的列滚到阅读区右沿（横向），不是纵向。
        window.__fushiArticleHeldAnchor = null;
        if (__fushiArticleRevealFramePoint(frame, data)) return;
        const y = Number(data.y);
        if (Number.isFinite(y)) scrollPopupToElementOffset(frame, Math.max(0, Math.min(y, __dictSandboxMaxHeight())));
        return;
    }
    if (data.type === 'asset') {
        void __dictSandboxServeAsset(frame, data, dictName);
        return;
    }
    if (data.type === 'font') {
        void __dictSandboxServeFont(frame, data, dictName);
        return;
    }
    if (data.type === 'faceUsed') {
        __dictSandboxNoteFace(frame, data.order, dictName);
        return;
    }
    if (data.type === 'faces') {
        __dictSandboxServeFaces(frame, data, dictName);
        return;
    }
    if (data.type === 'swipe') {
        // 不查用户激活：成了滑动 / 滚动手势的触摸在 Chromium 里不授予激活（Android 真机
        // 实测，沙箱里的左右滑因此全被丢掉）。改由 __fushiArticleFrameMessage 节流——最坏
        // 情况是词典脚本让阅读区翻到相邻词条，碰不到别的。
        __fushiArticleFrameMessage(frame, data);
        return;
    }
    if (data.type === 'popupWheel') {
        const num = (v) => (Number.isFinite(Number(v)) ? Number(v) : 0);
        const dy = num(data.dy);
        if (data.ctrl === true) {
            if (dy !== 0 && typeof window.__fushiPopupZoomStep === 'function') {
                window.__fushiPopupZoomStep(dy < 0 ? 1 : -1);
            }
            return;
        }
        if (typeof __fushiPopupWheelListener === 'function') {
            __fushiPopupWheelListener({
                target: frame,
                deltaX: num(data.dx),
                deltaY: dy,
                wheelDeltaX: data.wheelDeltaX === undefined ? undefined : num(data.wheelDeltaX),
                wheelDeltaY: data.wheelDeltaY === undefined ? undefined : num(data.wheelDeltaY),
                deltaMode: num(data.mode),
                ctrlKey: false,
                altKey: data.alt === true,
                shiftKey: data.shift === true,
                metaKey: data.meta === true,
                composedPath() { return [frame, document.body, document.documentElement, document, window]; },
                preventDefault() {},
                stopPropagation() {},
            });
        }
        return;
    }
    if (data.type === 'width' || data.type === 'wheel' || data.type === 'anchor' ||
        data.type === 'anchorRelease' || data.type === 'articleReady' || data.type === 'orientation') {
        __fushiArticleFrameMessage(frame, data, ports);
        return;
    }
    if (data.type === 'storage') {
        __dictStorageQueue(dictName, data);
        return;
    }
    if (data.type !== 'link' && data.type !== 'select') return;
    if (!__dictSandboxUserActive(frame)) return;
    const href = `${data.href || ''}`.trim().slice(0, 2048);
    // 沙箱来源的 link 消息**不放行外链**：上面的激活判据只证明「用户刚在页面里点过
    // 一下」，证明不了点的就是这条链接——沙箱脚本完全掌控自己的文档，可以在用户随便
    // 点一下释义时伪造一条带参的 https 链接把查词内容外带出去。父页面看不见沙箱内部，
    // 没有可靠判据区分「用户点了链接」与「脚本借机发消息」，所以只认回查词和
    // sound: 本地音频；外链在这里直接丢弃（静态释义里的外链不经沙箱，不受影响）。
    // 必须在下面的动作节流**之前**丢：被丢弃的消息不是动作，若先占了节流时间戳，
    // 沙箱抢先发一条外链就能把紧随其后的真实查词吞掉。
    if (data.type === 'link' && /^https?:\/\//i.test(href)) return;
    const now = Date.now();
    if (now - __dictSandboxLastAction < 300) return;
    __dictSandboxLastAction = now;

    const frameRect = typeof __fushiClientRect === 'function' ? __fushiClientRect(frame) : frame.getBoundingClientRect();
    // frame 报的是它自己的 px；界面缩放、阅读字号都把整个 frame 放大过，要乘回去才是视口坐标（BUG-6797）。
    const scale = frameRect.width > 0 && frame.offsetWidth > 0 ? frameRect.width / frame.offsetWidth : 1;
    const raw = data.rect && typeof data.rect === 'object' ? data.rect : {};
    const num = (v) => (Number.isFinite(Number(v)) ? Number(v) : 0);
    const rect = {
        x: frameRect.left + num(raw.x) * scale,
        y: frameRect.top + num(raw.y) * scale,
        width: num(raw.width) * scale,
        height: num(raw.height) * scale,
        vertical: raw.vertical === true,
    };
    const bridge = window.flutter_inappwebview;
    if (!bridge || typeof bridge.callHandler !== 'function') return;

    if (data.type === 'select') {
        const text = `${data.text || ''}`.slice(0, 64);
        if (!text) return;
        if (window.__hasChildPopup) {
            __fushiPopupBridge.callHandler('tapOutside');
            return;
        }
        __fushiPopupBridge.callHandler('textSelected', text, rect);
        return;
    }

    if (/^sound:/i.test(href)) {
        const soundPath = href.replace(/^sound:\/{0,}/i, '');
        const soundUrl = soundPath ? rewriteDictionaryMediaPath(soundPath, dictName) : null;
        if (soundUrl) playWordAudio(soundUrl);
        return;
    }
    if (isDangerousDictUrl(href)) return;
    // entry://<键>（MDict）/ bword://<键>：按链接里的键回查，不按可见文字（BUG-6136）。
    const target = dictEntryLinkTarget(href);
    const query = (target ? target.key : `${data.text || ''}`.trim()).slice(0, 128);
    // 词典翻阅：交原始 href（连同可见文字作退路）给宿主按键路由（spec §6.2）。
    if (__fushiArticleState() && href) {
        __fushiPopupBridge.callHandler('onEntryLink', href, `${data.text || ''}`.trim().slice(0, 128), rect);
        return;
    }
    if (!query) return;
    __fushiPopupBridge.callHandler('onLinkClick', query, rect);
}

function escapeHtmlAttribute(value) {
    return `${value}`.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/'/g, '&#39;')
        .replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

// 沙箱里出现的词典资源地址（dictResourceUrl 生成、或词典脚本以它为基址拼出的）→ 本词典
// 媒体库里的路径（BUG-6136）。只认这本词典资源根下的地址：别的词典、../ 越出资源根的一律 null。
function __dictSandboxResourcePath(url, dictName) {
    const value = `${url || ''}`;
    if (!/^image:\/\/dict\//i.test(value) || typeof dictResourceBaseUrl !== 'function') return null;
    const base = dictResourceBaseUrl(dictName);
    if (!value.startsWith(base)) return null;
    let segments;
    try {
        segments = value.slice(base.length).replace(/[?#][\s\S]*$/, '').split('/').map(decodeURIComponent);
    } catch (_) {
        return null;
    }
    if (segments.some((segment) => segment === '..' || segment === '.')) return null;
    return normalizeDictMediaPath(segments.join('/')) || null;
}

// 沙箱里的词典脚本运行时要的同包脚本（见 DICT_SANDBOX_HELPER_JS 的资源加载）：按 frame 所属
// 词典取，只回这本词典资源根下的 .js（getDictAsset 本身也只放行 .js），回包只投给这个 frame。
// 不要求用户激活：检索壳打开时就要载入索引，这只是让脚本读到本来就属于它的字节。
// 只要 id 合法就必回一条 asset 消息（取不到 / 中途抛错回 text:null）：沙箱里的脚本在等这条回包，
// 等不到它就不派发 load / error，pendingAssets 也不归零，记录永远判「不空」。
async function __dictSandboxServeAsset(frame, data, dictName) {
    const id = Number(data.id);
    if (!Number.isSafeInteger(id) || id <= 0) return;
    let text = null;
    try {
        const path = __dictSandboxResourcePath(`${data.url || ''}`.slice(0, 2048), dictName);
        const source = path && /\.js$/i.test(path) ? await fetchDictAsset(dictName, path) : null;
        if (typeof source === 'string') text = source;
    } finally {
        const target = frame.isConnected ? frame.contentWindow : null;
        if (target) target.postMessage({ __fushiDictHost: 1, type: 'asset', id, text }, '*');
    }
}

// 沙箱排版时真正用到的词典字体（见 DICT_SANDBOX_HELPER_JS 的 claimFonts）：只回这个 frame 所属
// 词典里的字体文件，一个 frame 要的总量封顶。与 asset 一样，id 合法就必回一条。
const __dictSandboxFontMaxBytes = 16 * 1024 * 1024;
const __dictSandboxFontBytes = new WeakMap();

// 沙箱 frame -> { styles, given }：词典样式拆出的字体声明，以及已经给过这个 frame 的序号。
const __dictSandboxFaces = new WeakMap();

// 每本词典真正用到过的字体声明（词典名 -> { styles, used: 序号 }）。下一条词条里又有它覆盖的字时，沙箱
// 一解析到声明就来要，不等排完版才发现——字节多半还在取回缓存里，和正文解析并行。记的是声明不是文件：
// 同一个文件常挂在好几个字体名下，每登记一个都要解析一遍。
const __dictSandboxUsedFaces = new Map();
const __dictSandboxEagerMaxFaces = 64;

function __dictSandboxNoteFace(frame, order, dictName) {
    const known = __dictSandboxFaces.get(frame);
    if (!known || !Number.isSafeInteger(order) || !known.given.has(order)) return;
    let entry = __dictSandboxUsedFaces.get(dictName);
    if (!entry || entry.styles !== known.styles) {
        if (__dictSandboxUsedFaces.size >= 16) {
            __dictSandboxUsedFaces.delete(__dictSandboxUsedFaces.keys().next().value);
        }
        __dictSandboxUsedFaces.set(dictName, entry = { styles: known.styles, used: new Set() });
    }
    entry.used.add(order);
}

function __dictSandboxFacesCss(styles, picked, dictName) {
    const known = __dictSandboxUsedFaces.get(dictName);
    const eager = known && known.styles === styles
        ? picked.filter((index) => known.used.has(index)).slice(0, __dictSandboxEagerMaxFaces) : [];
    return {
        order: picked.join(','),
        eager: eager.join(','),
        css: picked.map((index) => styles.faces[index].css).join('\n'),
    };
}

// 沙箱里出现了新的字（词典脚本写进来的）：补上覆盖这些字、还没给过的字体声明。id 合法就必回一条。
function __dictSandboxServeFaces(frame, data, dictName) {
    const id = Number(data.id);
    if (!Number.isSafeInteger(id) || id <= 0) return;
    const known = __dictSandboxFaces.get(frame);
    const faces = known
        ? __dictSandboxFacesCss(known.styles,
            fushiDictSandboxFacesFor(known.styles, `${data.text || ''}`.slice(0, 200000), known.given), dictName)
        : { order: '', eager: '', css: '' };
    const target = frame.isConnected ? frame.contentWindow : null;
    if (target) target.postMessage({ __fushiDictHost: 1, type: 'faces', id, ...faces }, '*');
}

async function __dictSandboxServeFont(frame, data, dictName) {
    const id = Number(data.id);
    if (!Number.isSafeInteger(id) || id <= 0) return;
    let bytes = null;
    try {
        const url = `${data.url || ''}`.slice(0, 2048);
        const prefix = `image://?dictionary=${encodeURIComponent(dictName)}&path=`;
        const own = url.startsWith(prefix) && !url.slice(prefix.length).includes('&');
        const result = own && typeof fetchDictMediaInline === 'function' ? await fetchDictMediaInline(url) : null;
        const used = __dictSandboxFontBytes.get(frame) || 0;
        const font = result && !result.tooLarge &&
            (/^(?:font|application)\//i.test(result.mime) || /\.(?:woff2?|otf|ttf|ttc)$/i.test(url));
        if (font && used + result.size <= __dictSandboxFontMaxBytes) {
            __dictSandboxFontBytes.set(frame, used + result.size);
            bytes = __dictInlineBytes(result);
        }
    } finally {
        const target = frame.isConnected ? frame.contentWindow : null;
        if (target) target.postMessage({ __fushiDictHost: 1, type: 'font', id, data: bytes }, '*');
    }
}

// ── 沙箱 ↔ 词典翻阅整条阅读（spec docs/specs/2026-12-10-mdx-browse-mode.md §6）──
// 沙箱消息处理与沙箱文档拼装要读的整条阅读状态、frame 回报的处理放在沙箱段落里（这一段
// 须自洽：dict-script-sandbox.test.js 按 FUSHI_BRIDGE_LOCKED ～「把文本节点里的裸 URL」
// 截出来单独执行），整条阅读的呈现 / 翻页 / 监听在文件后部的「词典翻阅」段。
function __fushiArticleState() {
    const state = typeof window !== 'undefined' ? window.__fushiArticle : null;
    return state && typeof state === 'object' ? state : null;
}

// 正在显示的这一页按竖排还是横排呈现（state.vertical）。词典声明的排向（state.declaredVertical）
// 只是起点：每个正文容器看过自己的排向后报上来，全是横排的，这一页就按横排。class 挂在正文容器上，
// 切换时留在原位的上一条（__fushiArticleHold）不受新一条影响。
function __fushiArticleApplyLayout() {
    const state = __fushiArticleState();
    const vertical = !!(state && state.vertical);
    document.documentElement.classList.toggle('fushi-article-vertical', vertical);
    const container = document.getElementById('entries-container');
    if (container && container.classList) container.classList.toggle('fushi-article-vertical', vertical);
    if (typeof __fushiArticleSyncListeners === 'function') __fushiArticleSyncListeners();
}

const __fushiArticleOrientations = new WeakMap(); // 正文容器 -> 自己是不是竖排

function __fushiArticleNoteOrientation(wrapper, vertical) {
    __fushiArticleOrientations.set(wrapper, vertical);
    const state = __fushiArticleState();
    const container = document.getElementById('entries-container');
    if (!state || !state.vertical || !container || !container.contains(wrapper)) return;
    if (typeof __fushiArticleBodies !== 'undefined') {
        for (const body of __fushiArticleBodies) {
            if (container.contains(body) && __fushiArticleOrientations.get(body) !== false) return;
        }
    }
    if (vertical) return;
    state.vertical = false;
    __fushiArticleApplyLayout();
}

// 各沙箱 frame 随 articleReady 交来的锚点请求 port（见 DICT_SANDBOX_HELPER_JS）。父页面往
// 不透明源的 frame 只能经它投递，不对 '*' 广播；frame 摘掉后随 WeakMap 一起回收。
const __fushiArticleFramePorts = new WeakMap();

// 元素自己的 1px 在视口里是多少 px：界面缩放（<html> 的 zoom）与阅读字号（容器的 zoom）都算在内。
// 视口坐标与元素内坐标 / 滚动量之间换算用它。
function __fushiElementScale(element) {
    const rect = element.getBoundingClientRect();
    const layout = element.offsetWidth;
    return rect.width > 0 && layout > 0 ? rect.width / layout : 1;
}

// 沙箱 frame 回报的目标位置（离 frame 右沿多远，frame 内坐标）：竖排时横向定位并返回 true。
function __fushiArticleRevealFramePoint(frame, data) {
    const state = __fushiArticleState();
    if (!state || !state.vertical) return false;
    const right = Math.max(-200000, Math.min(Number(data.right) || 0, 200000));
    __fushiArticleRevealRight(frame.getBoundingClientRect().right - right * __fushiElementScale(frame));
    return true;
}

// 沙箱 frame 发来的整条阅读消息（见 DICT_SANDBOX_HELPER_JS 末尾）：竖排宽度、滚轮、锚点位置。
function __fushiArticleFrameMessage(frame, data, ports) {
    const state = __fushiArticleState();
    if (!state) return;
    if (data.type === 'width') {
        const width = Number(data.value);
        if (state.vertical && Number.isFinite(width)) {
            frame.style.width = `${Math.max(0, Math.min(width, 200000))}px`;
        }
        return;
    }
    if (data.type === 'orientation') {
        if (frame.parentElement) __fushiArticleNoteOrientation(frame.parentElement, data.vertical === true);
        return;
    }
    if (data.type === 'wheel') {
        if (state.vertical) __fushiArticleWheelBy(data.dx, data.dy, data.mode);
        return;
    }
    if (data.type === 'articleReady') {
        const port = ports && ports.length === 1 ? ports[0] : null;
        if (!port || typeof port.postMessage !== 'function') return;
        // 一个 frame 一份文档、一次 articleReady；重复来的不换 port（先到的那份才是辅助脚本建的）。
        if (__fushiArticleFramePorts.has(frame)) return;
        __fushiArticleFramePorts.set(frame, port);
        const pending = window.__fushiArticlePendingAnchor;
        if (pending) __fushiArticleAskFrameForAnchor(frame, pending);
        return;
    }
    if (data.type === 'anchor') {
        // 只认宿主正在等的那个锚点，或刚定位过、用户还没动手的那个（字体晚到会把它推走，frame
        // 重报）：沙箱脚本不能自己把阅读区滚走。
        const id = `${data.id || ''}`;
        if (!id) return;
        if (id === window.__fushiArticlePendingAnchor) {
            window.__fushiArticlePendingAnchor = null;
            window.__fushiArticleHeldAnchor = { id, frame };
        } else if (id !== window.__fushiArticleHeldAnchor?.id || frame !== window.__fushiArticleHeldAnchor.frame) {
            return;
        }
        if (!__fushiArticleRevealFramePoint(frame, data)) {
            scrollPopupToElementOffset(frame, Math.max(0, Math.min(Number(data.y) || 0, 200000)));
        }
        return;
    }
    if (data.type === 'anchorRelease') {
        window.__fushiArticleHeldAnchor = null;
        return;
    }
    if (data.type === 'swipe') {
        if (state.vertical) return;
        const now = Date.now();
        if (now - __fushiArticleFrameSwipeAt < 400) return;
        __fushiArticleFrameSwipeAt = now;
        __fushiArticleSwipe(Number(data.dir) > 0 ? 1 : -1);
    }
}

let __fushiArticleFrameSwipeAt = 0;

// 还没报 articleReady 的 frame 没有 port：它载完时由 articleReady 再问（pending 锚点还在）。
function __fushiArticleAskFrameForAnchor(frame, id) {
    const port = __fushiArticleFramePorts.get(frame);
    if (!port) return;
    try {
        port.postMessage({ type: 'fushi-article-anchor', id: id });
    } catch (_) { /* port 已关 */ }
}

// 外链 <script src> 的源码由父页面经桥取回、内联进 srcdoc，原位留一个不执行的占位
// <script type="text/x-fushi-dict-script" src=原地址>（BUG-6136）：源码执行时
// document.currentScript 指向占位元素，脚本读得到自己的真实 src（见 DICT_SANDBOX_HELPER_JS）。
// app 内地址已由 dictSandboxHtml 改写到词典资源根下；浏览器扩展的沙箱页没有这个资源根，
// 运行时再按 src 取同包资源的脚本在扩展里仍跑不起来（登记的平台限制）。
async function __dictSandboxInlineScripts(html, dictName) {
    const pattern = /<script\b([^>]*)\bsrc\s*=\s*([\u0027\u0022])([^\u0027\u0022]*)\2([^>]*)>\s*<\/script\s*>/gi;
    const matches = [...`${html}`.matchAll(pattern)];
    let out = `${html}`;
    for (const match of matches) {
        const src = match[3];
        const path = /^image:\/\/dict\//i.test(src)
            ? __dictSandboxResourcePath(src, dictName)
            : normalizeDictMediaPath(src);
        const code = path ? await fetchDictAsset(dictName, path) : null;
        const replacement = code
            ? `<script type="text/x-fushi-dict-script"${match[1]}src=${match[2]}${src}${match[2]}${match[4]}></script>` +
                `<script data-fushi-dict-script>${code.replace(/<\/script/gi, '<\\/script')}</script>`
            : '';
        out = out.replace(match[0], () => replacement);
    }
    return out;
}

// 沙箱文档的 CSP。srcdoc 里的 meta 只管初始文档；同一份策略再挂成 iframe 的嵌入方
// `csp` 属性（Chromium 的 CSP Embedded Enforcement），frame 导航到别处后的文档也受约束。
// 真正挡住「自导航把查词带出去」的是主文档 CSP 的 frame-src（见 __fushiInstallDocumentCsp），
// 它在请求发出前生效；这里与「第二次 load 即移除」是后两道。
const DICT_SANDBOX_CSP = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; " +
    "style-src 'unsafe-inline' image: dictmedia: data:; img-src image: dictmedia: data: blob:; " +
    "font-src image: dictmedia: data:; media-src image: dictmedia: data: blob:; " +
    "connect-src 'none'; form-action 'none'; base-uri image:";

// 沙箱 frame 的内联样式（app 内 srcdoc 沙箱与浏览器扩展的外层 frame 共用）。
//
// color-scheme 必须是 normal：color-scheme 是继承属性，不写的话 frame 元素从宿主的主题载体
// 继承（app 内是 <html data-theme="dark">、浏览器扩展是 #entries-container[data-theme="dark"]，
// 两边的样式表都给它 color-scheme: dark），而沙箱文档根没有声明（normal）。两边不一致时
// Chromium 给子 frame 画一层**不透明**画布：深色主题下是白的，词典内容像被放进了一个白色
// 弹窗（OALDPEX 这类按 prefers-color-scheme 配了深色的词典，沙箱里调色板是深的，衬在白底上
// 整个变「浅色界面」）。沙箱文档自己 background: transparent、不带主题，嵌入它的元素不该替
// 它声明配色方案；normal 与文档根始终一致，宿主热切换主题、系统明暗与宿主明暗不一致时
// 也都成立。
const DICT_SANDBOX_FRAME_STYLE =
    'display:block;width:100%;height:0;border:0;background:transparent;color-scheme:normal;';

// 沙箱文档拿不到宿主的明暗：不透明源 + 无 allow-same-origin，看不到宿主的 data-theme / CSS 变量；
// prefers-color-scheme 又跟系统走、不跟 app（系统浅色 + app 深色时词典按浅色画，落在深色弹窗上）。
// 所以宿主在生成沙箱文档时把明暗写进去：① <html data-theme> ② 词典 CSS / 内联 <style> 里的
// prefers-color-scheme 媒体查询改写成恒真 / 恒假 ③ 辅助脚本里的 matchMedia 同样改写。
// app 内 srcdoc 沙箱与浏览器扩展的两层 frame 都经 __dictSandboxDocument，一处收口。
// 返回 'dark' / 'light'，找不到主题载体时 null（保持浏览器默认，不乱改）。
function __dictSandboxHostTheme(host) {
    try {
        const carrier = (host && host.closest && host.closest('[data-theme]')) ||
            (typeof __fushiContainer === 'function' && __fushiContainer()) ||
            document.documentElement;
        const theme = carrier && carrier.getAttribute && carrier.getAttribute('data-theme');
        if (theme === 'dark' || theme === 'light') return theme;
        const root = document.documentElement.getAttribute('data-theme');
        return root === 'dark' || root === 'light' ? root : null;
    } catch (_) {
        return null;
    }
}

// 沙箱独立运行。只接收父 frame 的明暗枚举；保留词典脚本状态和原始规则，
// 新插入的样式与 media 属性也能在后续主题变化时重新求值。
// 词典给整条正文铺的「纸面」底色（物書堂转换版深色下是 #1e1e1e，也有写白底的）：弹窗 / 阅读区
// 自己有背景，同明暗的中性底色叠上去就是一块突兀的方框，竖排时是一根柱子。只清掉包住全部正文的
// 那几层；里面的标签、例句块是版式的一部分，不动。明暗与宿主相反的底（只有浅色的词典配黑字）
// 必须留着，清了字就看不见。
// 沙箱文档（container = body）与整条阅读里直接放在主文档的正文共用这一份。清掉的记进 cleared，
// 换主题时用 __dictRestorePageBackground 还原再重算。
function __dictClearPageBackground(container, theme, cleared) {
    if (!container || (theme !== 'dark' && theme !== 'light')) return;
    const set = (node, prop, value) => {
        cleared.push({
            node, prop,
            value: node.style.getPropertyValue(prop),
            priority: node.style.getPropertyPriority(prop),
        });
        node.style.setProperty(prop, value, 'important');
    };
    const rgba = (value) => {
        const c = /^rgba?\(\s*([\d.]+)[, ]+([\d.]+)[, ]+([\d.]+)(?:\s*[,\/]\s*([\d.]+))?/.exec(value || '');
        return c && [Number(c[1]), Number(c[2]), Number(c[3]), c[4] === undefined ? 1 : Number(c[4])];
    };
    const luminance = (c) => [0.2126, 0.7152, 0.0722].reduce((sum, k, i) => {
        const v = c[i] / 255;
        return sum + k * (v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4));
    }, 0);
    let bare = false;
    const visit = (node, depth) => {
        const style = getComputedStyle(node);
        if (style.display === 'none') return;
        const m = rgba(style.backgroundColor);
        if (m && m[3] > 0 && (style.backgroundImage || 'none') === 'none') {
            const rgb = m.slice(0, 3);
            const max = Math.max(...rgb);
            const min = Math.min(...rgb);
            if (max - min <= 24 && (theme === 'dark' ? max <= 72 : min >= 232)) {
                set(node, 'background-color', 'transparent');
                bare = true;
            }
        }
        if (depth >= 6) return;
        // 只沿「唯一的内容子元素」往里走：分岔之后就是正文里的块了。
        let only = null;
        for (const child of node.childNodes) {
            if (child.nodeType === 3 && /\S/.test(child.data)) return;
            if (child.nodeType !== 1 || /^(style|script|link|meta|br|template)$/i.test(child.localName)) continue;
            if (only) return;
            only = child;
        }
        if (only) visit(only, depth + 1);
    };
    for (const child of container.children) {
        if (!/^(style|script|link|meta|template|iframe)$/i.test(child.localName)) visit(child, 0);
    }
    // 先读完再写，免得反复重算样式。
    const writes = [];
    // 笔顺图这类白底（深色下反相成黑底）的图靠 mix-blend-mode 融进纸面；纸面清掉就没有可混的底，露出
    // 一个个方块。改成按明暗算透明度，底真的透掉。
    if (bare) {
        for (const img of container.querySelectorAll('img')) {
            const style = getComputedStyle(img);
            const blend = style.mixBlendMode;
            if (blend !== 'multiply' && blend !== 'screen') continue;
            const own = style.filter && style.filter !== 'none' ? style.filter + ' ' : '';
            writes.push([img, 'filter', own + 'url(#fushi-dict-' + blend + ')']);
        }
    }
    if (writes.length && !document.getElementById('fushi-dict-multiply')) {
        const matrix = (k, base) => '1 0 0 0 0 0 1 0 0 0 0 0 1 0 0 ' +
            [0.2126, 0.7152, 0.0722].map((v) => v * k).join(' ') + ' 0 ' + base;
        const holder = document.createElement('div');
        holder.innerHTML = '<svg aria-hidden="true" width="0" height="0" style="position:absolute">' +
            [['multiply', matrix(-1.25, 1.25)], ['screen', matrix(1.25, 0)]].map(([id, values]) =>
                '<filter id="fushi-dict-' + id + '" color-interpolation-filters="sRGB">' +
                '<feColorMatrix type="matrix" values="' + values + '"/>' +
                // 图外（滤镜区比图大一圈）与图里本来就透明的地方保持透明。
                '<feComposite in2="SourceGraphic" operator="in"/></filter>').join('') + '</svg>';
        document.documentElement.appendChild(holder.firstChild);
    }
    // 词典把链接写死成浏览器默认的纯蓝、又没配深色的，在深色底上看不见：保留色相、提亮。落在自己的
    // 浅色块上的不动。
    if (theme === 'dark') {
        const onLight = (node) => {
            for (let n = node; n && n !== container; n = n.parentElement) {
                const bg = rgba(getComputedStyle(n).backgroundColor);
                if (bg && bg[3] >= 0.25) return luminance(bg) > 0.35;
            }
            return false;
        };
        for (const link of container.querySelectorAll('a[href]')) {
            const c = rgba(getComputedStyle(link).color);
            if (!c || c[3] === 0 || luminance(c) >= 0.15 || onLight(link)) continue;
            const lift = (v) => Math.round(v + (255 - v) * 0.6);
            writes.push([link, 'color', 'rgba(' + [lift(c[0]), lift(c[1]), lift(c[2]), c[3]].join(',') + ')']);
        }
    }
    for (const [node, prop, value] of writes) set(node, prop, value);
}

function __dictRestorePageBackground(cleared) {
    for (const item of cleared.splice(0)) {
        if (item.value) item.node.style.setProperty(item.prop, item.value, item.priority);
        else item.node.style.removeProperty(item.prop);
    }
}

// 注入沙箱文档，排在辅助脚本之前：第一个高度报出去（父页面据此把 frame 亮出来）时底色已经清好。
function __dictSandboxPageBackgroundRuntime(clear, restore) {
    const cleared = [];
    const sync = () => {
        restore(cleared);
        clear(document.body, document.documentElement.getAttribute('data-theme'), cleared);
    };
    document.addEventListener('DOMContentLoaded', () => {
        sync();
        new MutationObserver(sync)
            .observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
    });
    window.addEventListener('load', sync);
}

function __dictSandboxThemeRuntime(theme, rewrite) {
    const originals = new WeakMap();
    function apply(node) {
        const style = node.localName === 'style';
        const text = style ? node.textContent : null;
        const media = node.getAttribute('media');
        const before = originals.get(node) || {};
        const raw = text === before.text ? before.raw : text;
        const query = media === before.media ? before.query : media;
        const nextText = raw && rewrite(raw, theme);
        const nextMedia = query && rewrite(query, theme);
        originals.set(node, { raw, query, text: nextText, media: nextMedia });
        if (style && text !== nextText) node.textContent = nextText;
        if (media !== nextMedia) node.setAttribute('media', nextMedia);
    }
    function scan(root) {
        if (root.nodeType !== 1) return;
        if (root.matches('style,[media]')) apply(root);
        root.querySelectorAll('style,[media]').forEach(apply);
    }
    scan(document.documentElement);
    new MutationObserver((mutations) => {
        for (const m of mutations) {
            const node = m.type === 'characterData' ? m.target.parentElement : m.target;
            if (node && (node.localName === 'style' || m.type === 'attributes')) apply(node);
            for (const added of m.addedNodes) scan(added);
        }
    }).observe(document.documentElement, {
        childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ['media'],
    });

    // CSSOM 的 insertRule / replace 不产生 DOM 变更。保存媒体规则对象，
    // 切换时只改条件，不重建样式表（词典脚本可能持有其它规则的引用）。
    const conditions = new Map();
    function bindRules(rules) {
        for (const rule of rules) {
            if (rule.media && /prefers-color-scheme/i.test(rule.media.mediaText)) {
                conditions.set(rule, rule.media.mediaText);
                rule.media.mediaText = rewrite(rule.media.mediaText, theme);
            }
            if (rule.cssRules) bindRules(rule.cssRules);
        }
    }
    for (const method of ['insertRule', 'replaceSync', 'replace']) {
        const original = CSSStyleSheet.prototype[method];
        if (!original) continue;
        CSSStyleSheet.prototype[method] = function(...args) {
            const value = original.apply(this, args);
            if (/prefers-color-scheme/i.test(args[0])) {
                if (method === 'replace') return value.then(sheet => { bindRules(sheet.cssRules); return sheet; });
                bindRules(method === 'insertRule' ? [this.cssRules[value]] : this.cssRules);
            }
            return value;
        };
    }

    const nativeMatch = window.matchMedia.bind(window);
    const queries = new Set();
    window.matchMedia = function(query) {
        const raw = String(query);
        if (!/prefers-color-scheme/i.test(raw)) return nativeMatch(raw);
        const listener = new EventTarget();
        let current = nativeMatch(rewrite(raw, theme));
        function notify() {
            const event = new MediaQueryListEvent('change', { media: raw, matches: current.matches });
            listener.dispatchEvent(event);
            if (typeof listener.onchange === 'function') listener.onchange(event);
        }
        Object.defineProperties(listener, {
            media: { value: raw }, matches: { get: () => current.matches },
            addListener: { value: fn => listener.addEventListener('change', fn) },
            removeListener: { value: fn => listener.removeEventListener('change', fn) },
        });
        current.addListener(notify);
        queries.add(() => {
            const before = current.matches;
            current.removeListener(notify);
            current = nativeMatch(rewrite(raw, theme));
            current.addListener(notify);
            if (before !== current.matches) notify();
        });
        return listener;
    };
    window.addEventListener('message', (event) => {
        if (event.source !== parent || !event.data || event.data.__fushiDictTheme !== 1) return;
        const next = event.data.theme;
        if ((next !== 'dark' && next !== 'light') || next === theme) return;
        theme = next;
        document.documentElement.setAttribute('data-theme', theme);
        scan(document.documentElement);
        for (const [rule, raw] of conditions) rule.media.mediaText = rewrite(raw, theme);
        for (const update of [...queries]) update();
    });
}

const __dictExtensionThemePorts = new WeakMap();
function __dictSendTheme(frame, theme) {
    if (!theme || !frame.isConnected) return;
    const port = __dictExtensionThemePorts.get(frame);
    if (port) port.postMessage({ type: 'theme', theme });
    else if (__dictSandboxFrames.has(frame)) {
        frame.contentWindow.postMessage({ __fushiDictTheme: 1, theme }, '*');
    }
}

// 注入沙箱 head 的词典 styles.css（剥掉外部引用）。app 内那条路先经 fushiDictSandboxInlineCss
// 把其中的 url() 内联再交给 __dictSandboxDocument。
function __dictSandboxDictCss(dictName) {
    return stripDictCssRemoteRefs(window.dictionaryStyles?.[dictName] ?? '');
}

// [dictCss]：词典 styles.css（__dictSandboxDictCss，app 内已内联 url()）。
// [resourceBase]：词典资源根（dictResourceBaseUrl，BUG-6136），写成 <base href>，词典脚本运行时
// 拼出的相对地址（动态 <script src>、<img src>）按它解析到同一本词典；浏览器扩展的沙箱页没有
// 这个资源根，传 null。
// [storage]：这本词典的存储快照（__dictStorageLoad）。
// [faces]：从 dictCss 里拆出来、这一条用得上的字体声明（__dictSandboxFacesCss）；null = 没拆。
function __dictSandboxDocument(bodyHtml, dictCss, host, resourceBase = null, storage = null, faces = null) {
    const theme = __dictSandboxHostTheme(host);
    let color = '';
    let font = '';
    try {
        const computed = getComputedStyle(host);
        color = computed.color;
        font = `${computed.fontSize} ${computed.fontFamily}`;
    } catch (_) { /* 宿主未挂载时用浏览器默认 */ }
    const escapeStyle = (css) => `${css}`.replace(/<\/style/gi, '<\\/style');
    // 词典翻阅的整条阅读：标出呈现（辅助脚本据此报宽度 / 转发滚轮 / 回报锚点）。竖排的样式先不
    // 生效，辅助脚本看过正文自己确是竖排才打开（settleOrientation）：文档根整体 vertical-rl、高度跟 frame（frame 由父页面钉成整屏高）。
    const article = __fushiArticleState();
    const articleMode = article ? (article.vertical ? 'vertical' : 'horizontal') : '';
    const articleCss = articleMode === 'vertical'
        ? '<style data-fushi-vertical media="not all">html{writing-mode:vertical-rl;height:100%;overflow:hidden;' +
            (article.verticalFeatures ? `font-feature-settings:${escapeStyle(article.verticalFeatures)};` : '') +
            '}body{height:100%;overflow:visible;}</style>'
        : '';
    const inAppWheel = !articleMode &&
        (resourceBase !== null || !(typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.id));
    return '<!doctype html><html' + (theme ? ` data-theme="${theme}"` : '') +
        (articleMode ? ` data-fushi-article="${articleMode}"` : '') +
        (inAppWheel ? ' data-fushi-inapp-wheel="1"' : '') +
        '><head><meta charset="utf-8">' +
        `<meta http-equiv="Content-Security-Policy" content="${DICT_SANDBOX_CSP}">` +
        (resourceBase ? `<base href="${escapeHtmlAttribute(resourceBase)}">` : '') +
        '<style>html,body{margin:0;padding:0;background:transparent;overflow-x:auto;overflow-y:hidden;}' +
        // frame 的 color-scheme 恒为 normal（见上），不写颜色的滚动条在深色界面里是一条白槽。
        ':where(html){scrollbar-width:thin;scrollbar-color:rgba(128,128,128,0.5) transparent;}' +
        `body{color:${color};font:${font};word-break:break-word;}</style>` +
        (faces ? `<style data-fushi-faces="${faces.order}" data-fushi-eager="${faces.eager}">${escapeStyle(faces.css)}</style>` : '') +
        `<style>${escapeStyle(dictCss)}</style>` +
        articleCss +
        '<script>(' + __dictSandboxThemeRuntime.toString() + ')(' +
        JSON.stringify(theme) + ',' + rewriteDictScheme.toString() + ');</script>' +
        __dictSandboxStorageScript(storage) +
        '<script>(' + __dictSandboxPageBackgroundRuntime.toString() + ')(' +
        __dictClearPageBackground.toString() + ',' + __dictRestorePageBackground.toString() + ');</script>' +
        `<script>${DICT_SANDBOX_HELPER_JS}</script>` +
        `</head><body>${bodyHtml}</body></html>`;
}

// 浏览器扩展（Chrome MV3）里外层 frame 的地址；不在扩展里（app 内各宿主）回 null。
// 只认 chrome-extension: —— app 内浏览器的扩展宿主模式垫了 chrome.runtime（getURL 给
// fushi-ext:// 地址），那里不加载 popup.js，即便将来加载也不会误走这条路。
function __dictSandboxExtensionFrameUrl() {
    try {
        if (typeof chrome === 'undefined' || !chrome || !chrome.runtime || !chrome.runtime.id ||
            typeof chrome.runtime.getURL !== 'function') return null;
        const url = chrome.runtime.getURL('dict-frame.html');
        return /^chrome-extension:\/\//i.test(`${url}`) ? `${url}` : null;
    } catch (_) {
        return null;
    }
}

const __dictSandboxExtensionFrames = new Set();
let __dictSandboxExtensionPagehide = false;

// 浏览器扩展：popup.js 跑在别人的网页（content script）或扩展页里，没有原生桥可锁，也不能
// 往宿主网页塞 frame-src。改成两层 frame（manifest 声明）：
//   外层 dict-frame.html —— 扩展页，CSP `frame-src 'self'`：内层自导航到外网在请求发出前就被拦；
//                           只做中继，只认我们交给它的 MessageChannel port。
//   内层 dict-sandbox.html —— manifest sandbox 页（不透明源、CSP 同 DICT_SANDBOX_CSP 收紧），
//                           document.write 渲染我们投递的文档，词典脚本在这里跑。
// 内层消息经外层白名单过滤后从 port 回来，仍交 __dictSandboxHandleMessage 做激活 / 限频检查。
function __dictSandboxMountExtensionFrame(wrapper, html, dictName, frameUrl) {
    (async () => {
        let body = await __dictSandboxInlineScripts(dictSandboxHtml(html, dictName), dictName);
        // 扩展分叉 dict-media.js 的占位媒体（data-fushi-media-path）在主文档里由 MutationObserver
        // 兑现成 blob:——那是 content script 所在源的 blob，不透明源的沙箱页加载不了；这里先在
        // 父侧把字节取回、内联成 data: / <style>，再整份交给沙箱。
        body = await fushiDictSandboxInlineMedia(body);
        const storage = await __dictStorageLoad(dictName);
        if (!wrapper.isConnected) return;
        const documentHtml =
            __dictSandboxDocument(body, __dictSandboxDictCss(dictName), wrapper, null, storage);
        // 不用 new URL().origin：非特殊 scheme 在不少 URL 实现里算出 'null'，postMessage 就投不出去。
        const frameOrigin = /^chrome-extension:\/\/[^/]+/i.exec(frameUrl)[0];
        const frame = document.createElement('iframe');
        frame.setAttribute('referrerpolicy', 'no-referrer');
        frame.setAttribute('data-dictionary', dictName);
        frame.className = 'dict-script-sandbox';
        frame.style.cssText = DICT_SANDBOX_FRAME_STYLE;
        let port = null;
        const drop = (message) => {
            __dictSandboxExtensionFrames.delete(frame);
            if (port) port.close();
            frame.remove();
            reportDictScriptError(dictName, 'sandbox', { message });
        };
        frame.addEventListener('load', () => {
            // 外层只加载一次；再 load 说明它被换了地址（宿主页能改这个 iframe 的 src），
            // 那已不是我们的中继，拆掉。
            if (port) {
                drop('sandbox relay frame reloaded; removed');
                return;
            }
            const channel = new MessageChannel();
            port = channel.port1;
            port.onmessage = (event) => {
                if (!frame.isConnected) {
                    __dictSandboxExtensionFrames.delete(frame);
                    port.close();
                    return;
                }
                __dictSandboxHandleMessage(frame, event.data);
            };
            // targetOrigin 钉扩展源：frame 若已被换成别的页面，port 与文档都投不过去。
            frame.contentWindow.postMessage(
                { __fushiDictFrame: 1, type: 'connect' }, frameOrigin, [channel.port2]);
            __dictExtensionThemePorts.set(frame, port);
            port.postMessage({ type: 'render', html: documentHtml });
            __dictSendTheme(frame, __dictSandboxHostTheme(frame));
        });
        frame.src = frameUrl;
        __dictSandboxExtensionFrames.add(frame);
        if (!__dictSandboxExtensionPagehide) {
            __dictSandboxExtensionPagehide = true;
            window.addEventListener('pagehide', () => {
                for (const item of __dictSandboxExtensionFrames) item.remove();
                __dictSandboxExtensionFrames.clear();
            });
        }
        __dictSandboxKeepStatic(frame, wrapper);
    })().catch((error) => reportDictScriptError(dictName, 'sandbox', error));
}

// 带脚本的 HTML 释义：先放净化后的静态内容，桥锁定成功后挂沙箱 iframe（静态副本留到沙箱
// 报出第一个高度，见 __dictSandboxKeepStatic）。
// 浏览器扩展里不锁桥，换成扩展自己的两层沙箱 frame（__dictSandboxMountExtensionFrame）。
function mountDictScriptSandbox(wrapper, html, dictName) {
    wrapper.replaceChildren(dictHtmlFragment(html, dictName));
    const extensionFrameUrl = __dictSandboxExtensionFrameUrl();
    if (extensionFrameUrl) {
        __dictSandboxMountExtensionFrame(wrapper, html, dictName, extensionFrameUrl);
        return;
    }
    __dictSandboxPendingWrappers.add(wrapper);
    if (__fushiArticleState()) {
        const spare = document.createElement('div');
        spare.style.display = 'none';
        for (const node of [...wrapper.childNodes]) spare.appendChild(node);
        wrapper.appendChild(spare);
        __fushiArticleSpareStatic.set(wrapper, spare);
    }
    fushiLockBridge().then(async (locked) => {
        if (!locked) {
            __fushiArticleShowBody(wrapper);
            return;
        }
        let body = await __dictSandboxInlineScripts(dictSandboxHtml(html, dictName, true), dictName);
        // BUG-6132：图片 / 样式表（连同其中的字体）也先在父侧经桥取回内联，与扩展那条路同名同序
        // （app 的 dict-media.js 走 getDictAsset 桥）。Windows 上隔离进程里的沙箱 frame 启动期
        // 发出的 image:// / dictmedia:// 请求宿主收不到。
        // 词典 styles.css 与正文里的 <style> / style 属性中的 url() 同理（沙箱 <base> 是词典资源根，
        // 相对引用就是启动期请求）。一份预算，按文档序：head 里的 styles.css 先记账。
        const budget = fushiDictInlineBudget();
        // 按字切片的字体声明只带这一条用得上的，其余的等脚本写进新字时按字补给（__dictSandboxServeFaces）。
        const styles = fushiDictSandboxStyles(__dictSandboxDictCss(dictName), dictName);
        const dictCss = await fushiDictSandboxInlineCss(styles.rest, dictName, budget);
        body = await fushiDictSandboxInlineMedia(body, dictName, budget);
        const storage = await __dictStorageLoad(dictName);
        if (!wrapper.isConnected) return;
        const given = new Set();
        const faces = styles.faces.length
            ? __dictSandboxFacesCss(styles, fushiDictSandboxFacesFor(styles, html, given), dictName) : null;
        const frame = document.createElement('iframe');
        if (faces) __dictSandboxFaces.set(frame, { styles, given });
        frame.setAttribute('sandbox', 'allow-scripts');
        frame.setAttribute('csp', DICT_SANDBOX_CSP);
        frame.setAttribute('referrerpolicy', 'no-referrer');
        frame.setAttribute('data-dictionary', dictName);
        frame.className = 'dict-script-sandbox';
        frame.style.cssText = DICT_SANDBOX_FRAME_STYLE;
        // srcdoc 只加载一次；再来一次 load 说明 frame 被词典脚本导航走了——那已经不是
        // 我们的文档，立刻拆掉，它发来的消息也不再被认（__dictSandboxFrameFor 只认在册 frame）。
        let loads = 0;
        frame.addEventListener('load', () => {
            loads += 1;
            if (loads < 2) {
                __dictSendTheme(frame, __dictSandboxHostTheme(frame));
                return;
            }
            __dictSandboxFrames.delete(frame);
            frame.remove();
            reportDictScriptError(dictName, 'sandbox', { message: 'sandbox navigated away; removed' });
        });
        frame.srcdoc =
            __dictSandboxDocument(body, dictCss, wrapper, dictResourceBaseUrl(dictName), storage, faces);
        __dictSandboxEnsureListener();
        __dictSandboxFrames.add(frame);
        __dictSandboxKeepStatic(frame, wrapper);
    }).catch((error) => {
        __fushiArticleShowBody(wrapper);
        reportDictScriptError(dictName, 'sandbox', error);
    });
}

// 把文本节点里的裸 URL 换成 <a>——直接建节点，不拼 HTML 串再解析。
function linkifyTextNodes(root) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const textNodes = [];
    while (walker.nextNode()) textNodes.push(walker.currentNode);
    for (const textNode of textNodes) {
        const text = textNode.textContent;
        URL_RE.lastIndex = 0;
        if (!URL_RE.test(text)) continue;
        URL_RE.lastIndex = 0;
        const pieces = document.createDocumentFragment();
        let last = 0;
        for (const match of text.matchAll(URL_RE)) {
            const url = match[0];
            const href = /^https?:\/\//i.test(url) ? url : 'https://' + url;
            pieces.append(text.slice(last, match.index));
            if (/^\s*(javascript|data|vbscript):/i.test(href)) {
                pieces.append(url);
            } else {
                const anchor = document.createElement('a');
                anchor.setAttribute('href', href);
                anchor.textContent = url;
                pieces.append(anchor);
            }
            last = match.index + url.length;
        }
        pieces.append(text.slice(last));
        textNode.replaceWith(pieces);
    }
    URL_RE.lastIndex = 0;
}

function appendRichTextLine(parent, line) {
    const hasHtml = INLINE_HTML_RE.test(line);
    const hasUrl = URL_RE.test(line);
    URL_RE.lastIndex = 0;
    if (!hasHtml && !hasUrl) {
        parent.appendChild(document.createTextNode(line));
        return;
    }
    // BUG-3762：全程在 DOM 上做（净化 → 链接化 → 挂载），不再「净化成串 → innerHTML」。
    let fragment;
    if (hasHtml) {
        fragment = sanitizeInlineFragment(line);
    } else {
        fragment = document.createDocumentFragment();
        fragment.appendChild(document.createTextNode(line));
    }
    linkifyTextNodes(fragment);
    if (hasHtml && window.__fushiPopupDebug) {
        const probe = document.createElement('span');
        probe.appendChild(fragment.cloneNode(true));
        console.log('[RICHTEXT_HTML] input=' + line.substring(0, 150) + ' | sanitized=' + probe.innerHTML.substring(0, 150));
    }
    parent.appendChild(fragment);
}

function renderStructuredContent(parent, node, language = null, dictName = null, exporting = false) {
    if (typeof node === 'string') {
        node.split(/\r?\n/).forEach((line, i) => {
            if (i > 0) {
                parent.appendChild(document.createElement('br'));
            }
            if (line) {
                // 原判据是 `!language && ...`：传了 language 就干脆不标 lang，
                // 因为上游假设更外层已经标过。本 app 没有那个外层，于是「传了词典
                // 语言」反而比「不传」丢的信息更多。改成只要父节点还没标就标，
                // getLanguageFromText 在 language 已知时直接回传它（不瞎猜）。
                if (!parent.hasAttribute('lang')) {
                    const detected = getLanguageFromText(line, language);
                    if (detected) {
                        parent.setAttribute('lang', detected);
                    }
                }
                appendRichTextLine(parent, line);
            }
        });
        return;
    }
    
    if (Array.isArray(node)) {
        // Yomitan "form-of"/non-lemma glossary: an array of [term, [tag, ...]]
        // pairs (e.g. wty-ja-en alt-of entries arrive as
        // [["时",["Hyōgai"]],["时",["alt-of"]],...]). The generic flattening
        // below would emit bare adjacent text nodes with no spacing or styling
        // → "时Hyōgai时alt-of时alternative时kanji", which reads as mojibake
        // (BUG-057). Render each pair as its own line: term + tag chips.
        if (node.length > 0 && node.every(isTaggedTermPair)) {
            renderTaggedTermPairs(parent, node);
            return;
        }

        const isStringArray = node.every(item => typeof item === 'string');
        const insideSpan = parent.tagName === 'SPAN';
        if (isStringArray && node.length > 1 && !insideSpan) {
            const ul = document.createElement('ul');
            ul.classList.add('glossary-list');
            node.forEach(child => {
                const li = document.createElement('li');
                appendRichTextLine(li, child);
                ul.appendChild(li);
            });
            parent.appendChild(ul);
            return;
        }
        
        const items = node.map(item =>
                               item?.type === 'structured-content' ? item.content : item
                               );
        const isLinkArray = items.every(item => item?.tag === 'a');
        if (isLinkArray && node.length > 1) {
            const ul = document.createElement('ul');
            ul.classList.add('glossary-list');
            node.forEach(child => {
                const li = document.createElement('li');
                renderStructuredContent(li, child, language, dictName, exporting);
                ul.appendChild(li);
            });
            parent.appendChild(ul);
            return;
        }
        
        node.forEach(child => renderStructuredContent(parent, child, language, dictName, exporting));
        return;
    }
    
    if (!node || typeof node !== 'object') {
        return;
    }
    
    if (node.type === 'structured-content') {
        const container = document.createElement('span');
        container.classList.add('structured-content');
        parent.appendChild(container);
        renderStructuredContent(container, node.content, language, dictName, exporting);
        return;
    }
    
    if (node.tag === 'img' || node.type === 'image') {
        parent.appendChild(createDefinitionImage(node, dictName, exporting));
        return;
    }
    
    // BUG-3762：标签名来自词典，只认白名单（`{"tag":"script"}` 曾原样 createElement）。
    const tagName = structuredContentTagName(node.tag || 'span');
    const element = document.createElement(tagName);
    element.classList.add(`gloss-sc-${tagName}`);
    let nextLanguage = language;

    if (node.href && typeof node.href === 'string' && !isDangerousDictUrl(node.href)) {
        element.setAttribute('href', node.href);
        const isExternal = /^https?:\/\//i.test(node.href);
        element.onclick = (e) => {
            e.preventDefault();
            e.stopPropagation();
            if (__fushiClickEndsTextSelection(e)) return;
            if (isExternal) {
                openExternalLink(node.href);
            } else {
                // BUG-2456：没有 ?query= 时以链接的**基字**文本为查询词，不能用裸
                // textContent——它会把 <rt> 振假名拼进去（见 linkVisibleBaseText）。
                const query = node.href.indexOf('?') >= 0
                    ? new URLSearchParams(node.href.substring(node.href.indexOf('?'))).get('query') || linkVisibleBaseText(element)
                    : linkVisibleBaseText(element);
                const box = __fushiLinkRect(element);
                // 词典翻阅：交原始 href 给宿主按键路由，查询词作退路（与 handleGlossaryAnchorClick 同一口径）。
                if (__fushiArticleState()) {
                    __fushiPopupBridge.callHandler('onEntryLink', node.href, query, box);
                    return;
                }
                __fushiPopupBridge.callHandler('onLinkClick', query, box);
            }
        };
    }
    
    if (node.title) {
        element.setAttribute('title', node.title);
    }
    
    if (node.lang) {
        element.setAttribute('lang', node.lang);
        nextLanguage = node.lang;
    }
    
    if (node.data) {
        // this is necessary to fix formatting in dicts like daijisen
        for (const [k, v] of Object.entries(node.data)) {
            const isCJK = /^[\u3000-\u9FFF\uF900-\uFAFF]/.test(k);
            element.setAttribute(`data-sc${isCJK ? '' : '-'}${toKebabCase(k)}`, v);
        }
    }
    
    if (node.style) {
        setStructuredContentElementStyle(element, node.style);
    }
    
    if (node.content) {
        renderStructuredContent(element, node.content, nextLanguage, dictName, exporting);
    }
    
    if (node.colSpan) {
        element.setAttribute('colspan', node.colSpan);
    }
    
    if (node.rowSpan) {
        element.setAttribute('rowspan', node.rowSpan);
    }
    
    if (tagName === 'table') {
        const container = document.createElement('div');
        container.classList.add('gloss-sc-table-container');
        if (exporting) {
            // BUG-1676：弹窗有 popup.css 的
            // `.gloss-sc-table-container{display:block;overflow-x:auto}`（上游 Yomitan 同款）
            // 兜住超宽表格，Anki 卡片上没有那份 CSS。`table-layout:auto` 的 td 首选宽度
            // 不理会百分比 max-width（循环依赖，浏览器直接忽略），所以卡片上任何一张超宽
            // structured-content 表格都会连带把整张卡撑出屏幕，而不只是自己变宽。
            // 把护栏放在容器上：表格保留自己的列宽算法，溢出改为容器内横向滚动。
            container.style.cssText += 'display:block;max-width:100%;overflow-x:auto;';
        }
        container.appendChild(element);
        parent.appendChild(container);
        return;
    }
    
    parent.appendChild(element);
}

function isPartOfSpeech(tag) {
    return POS_TAGS.has(tag) || tag.startsWith('v5');
}

function parseTags(raw) {
    return (raw || '').split(' ').filter(Boolean);
}

function createGlossaryTags(tags, className = 'glossary-tags') {
    if (!tags?.length) {
        return null;
    }
    return el('div', { className }, tags.map(tag => el('span', { className: 'glossary-tag', textContent: tag })));
}

// True for a Yomitan "form-of" glossary item: a [term, [tag, ...]] pair where
// the term is a string and the tags are an array of strings. See the array
// branch of renderStructuredContent (BUG-057).
function isTaggedTermPair(item) {
    return Array.isArray(item)
        && item.length === 2
        && typeof item[0] === 'string'
        && Array.isArray(item[1])
        && item[1].every(tag => typeof tag === 'string');
}

// Renders an array of [term, [tag, ...]] pairs as a readable list: each pair on
// its own line with the referenced term followed by its tag chips. Replaces the
// generic flattening that produced unspaced "时Hyōgai时alt-of…" mojibake.
function renderTaggedTermPairs(parent, pairs) {
    const list = el('div', { className: 'form-of-list' });
    pairs.forEach(([term, tags]) => {
        const item = el('div', { className: 'form-of-item' });
        const termEl = el('span', { className: 'form-of-term', textContent: term });
        termEl.style.marginRight = '4px';
        item.appendChild(termEl);
        const tagRow = createGlossaryTags(tags, 'glossary-tags form-of-tags');
        if (tagRow) {
            item.appendChild(tagRow);
        }
        list.appendChild(item);
    });
    parent.appendChild(list);
}

function createDeinflectionTag(tag) {
    // 语法说明来自 assets/transforms/<lang>.json，随 deinflectionTrace 一起送到。
    // 文本变体归一的回落标签（colour → color）没有说明，这时不加 has-description：
    // 不给指针手型、不挂 hover/click，免得点开一个空框。
    const hasDescription = !!tag.description;
    if (!hasDescription) {
        return el('span', {
            className: 'deinflection-tag',
            textContent: tag.name
        });
    }
    return el('span', {
        className: 'deinflection-tag has-description',
        textContent: tag.name,
        'data-description': tag.description,
        onclick() {
            /* 点击 = 钉住／收起（toggle），与 hover 预览共用同一套浮层，
               不再另开 `.overlay` 全屏卡片（BUG-2041）。 */
            if (_grammarPinnedAnchor === this) {
                hideGrammarTooltip();
                return;
            }
            showGrammarTooltip(this, true);
        },
        onmouseenter() {
            // 已钉住时，鼠标划过别的标签不抢浮层：钉住是用户的显式选择，
            // 被划过就顶掉会很跳。要换看哪一条，点它。
            if (_grammarPinnedAnchor) return;
            showGrammarTooltip(this, false);
        },
        onmouseleave() {
            if (_grammarPinnedAnchor) return;
            hideGrammarTooltip();
        }
    });
}

function createFrequencyGroup(freqGroup) {
    const values = freqGroup.frequencies.map(f => f.displayValue || f.value).join(', ');
    return el('span', { className: 'frequency-group', 'data-details': freqGroup.dictionary }, [
        el('span', { className: 'frequency-dict-label', textContent: __fushiDictDisplayName(freqGroup.dictionary) }),
        el('span', { className: 'frequency-values', textContent: values })
    ]);
}

function createHarmonicFrequencyTag(frequencies) {
    const rank = getFrequencyHarmonicRank(frequencies);
    return el('span', { className: 'frequency-group harmonic-frequency' }, [
        el('span', { className: 'frequency-dict-label', textContent: 'avg' }),
        el('span', { className: 'frequency-values', textContent: rank })
    ]);
}

// https://github.com/yomidevs/yomitan/blob/c24d4c9b39ceec1b5fd133df774c41972e9ebbdc/ext/js/language/ja/japanese.js#L350
function isMoraPitchHigh(moraIndex, pitchAccentValue) {
    // BUG-5054：Yomitan 的 pitch position 也可以是 H/L 模式串（大辞泉+ / NHK-meta 的
    // "LHHLLL"）。与上游 japanese.js 同法：第 i 拍高低直接读第 i 个字符，越界即低。
    if (typeof pitchAccentValue === 'string') {
        return pitchAccentValue[moraIndex] === 'H';
    }
    switch (pitchAccentValue) {
        case 0: return (moraIndex > 0);
        case 1: return (moraIndex < 1);
        default: return (moraIndex > 0 && moraIndex < pitchAccentValue);
    }
}

// https://github.com/yomidevs/yomitan/blob/c24d4c9b39ceec1b5fd133df774c41972e9ebbdc/ext/js/language/ja/japanese.js#L406
function getKanaMorae(text) {
    const morae = [];
    let i;
    for (const c of text) {
        if (SMALL_KANA_SET.has(c) && (i = morae.length) > 0) {
            morae[i - 1] += c;
        } else {
            morae.push(c);
        }
    }
    return morae;
}

// this might be unreliable
function isVerbOrAdjective(rules) {
    return rules?.some(tag => tag.startsWith('v') || tag.startsWith('adj-i')) ?? false;
}

// https://github.com/yomidevs/yomitan/blob/c24d4c9b39ceec1b5fd133df774c41972e9ebbdc/ext/js/language/ja/japanese.js#L366
function getPitchCategory(reading, pitchAccentValue, verbOrAdjective = false) {
    if (pitchAccentValue === 0) {
        return 'heiban';
    }
    if (verbOrAdjective) {
        return pitchAccentValue > 0 ? 'kifuku' : null;
    }
    if (pitchAccentValue === 1) {
        return 'atamadaka';
    }
    if (pitchAccentValue > 1) {
        const moraCount = getKanaMorae(reading).length;
        return pitchAccentValue >= moraCount ? 'odaka' : 'nakadaka';
    }
    return null;
}

// https://github.com/yomidevs/yomitan/blob/c24d4c9b39ceec1b5fd133df774c41972e9ebbdc/ext/js/display/pronunciation-generator.js#L38
function createPitchHtml(reading, pitchValue) {
    const morae = getKanaMorae(reading);
    const container = el('span', { className: 'pronunciation-text' });
    
    for (let i = 0; i < morae.length; i++) {
        const mora = morae[i];
        const isHigh = isMoraPitchHigh(i, pitchValue);
        const isHighNext = isMoraPitchHigh(i + 1, pitchValue);
        
        const moraSpan = el('span', {
            className: 'pronunciation-mora',
            'data-pitch': isHigh ? 'high' : 'low',
            'data-pitch-next': isHighNext ? 'high' : 'low',
            textContent: mora
        });
        
        moraSpan.appendChild(el('span', { className: 'pronunciation-mora-line' }));
        container.appendChild(moraSpan);
    }
    
    return container;
}

// TODO-688: IPA transcriptions ship in popup JSON per pitch GROUP (alongside
// `pitchPositions`, populated only for Yomitan `ipa`-mode dicts; empty for plain
// pitch-accent dicts). They are phonetic notation — same nature as pitch — so we
// render them inside the pitch group, as small `[ipa]` tags after the accent
// list. An empty/absent transcriptions array renders nothing (plain pitch dicts
// and dicts without IPA are untouched).
function createTranscriptionsHtml(transcriptions) {
    if (!transcriptions?.length) return null;
    const list = el('ul', { className: 'pitch-transcriptions' });
    transcriptions.forEach((ipa) => {
        const li = el('li', { className: 'pitch-transcription' });
        li.appendChild(el('span', { className: 'pitch-transcription-tag', textContent: `[${ipa}]` }));
        list.appendChild(li);
    });
    return list;
}

// BUG-2122：同一个音调型被多本词典各渲染成一行。五本音调词典都把「ギター」
// 标成 [1] 时，用户看到的是五行一模一样的 ￣ギター [1]，读起来像坏了。Yomitan 在
// getGroupedPronunciations 里把相同发音合并成一条、后面挂上全部来源；这里做同样的事：
// 整份 payload 全等（pitchPositions / patterns / transcriptions 三者）的词典合并成一行，
// dictionaries 带上全部来源名。判据故意取「全等」而不是逐条位置求交：宁可少合
// 一次，也不把读法不同的两本词典混进同一行。
//
// 本函数是渲染前的最后一道纯变换，跑在 deduplicatePitchAccents 分支之后：去重打开
// 时（app 默认）各存活组的位置互斥，payload 不可能全等，合并对位置组恒为 no-op，
// 默认外观一字不变；去重关闭时才塌行。（两本纯 IPA 词典给出完全相同的
// transcriptions 是唯一例外，那也本就该合。）
// BUG-5054：H/L 模式串（"LHHHH"）是「逐拍高低」的写法，和数字下降位描述的是同一件事。
// 这里把它换算回数字位：能唯一换算的串就是那个数字位，弹窗画高低线、制卡字段写 [0]，
// 并且和数字位词典（アクセント辞典 的 [0]）走同一套合并 / 去重——此前 [LHHHH] 与
// [0] 是同一个平板型却分成两行。
//
// 串长必须是「拍数」或「拍数 + 1（后接助词那一拍）」；只给到拍数且末拍为高时平板
// （0）与尾高（拍数）无法区分，不硬猜，返回 null 留作模式串。返回 null 的串仍由
// createPitchGroup 按逐拍高低画图（只要长度对得上），只是不参与数字位合并。
const PITCH_HL_PATTERN_RE = /^[HL]+$/;

function pitchPatternFitsReading(reading, pattern) {
    if (typeof pattern !== 'string' || !PITCH_HL_PATTERN_RE.test(pattern)) {
        return false;
    }
    const moraCount = getKanaMorae(reading || '').length;
    return moraCount > 0 && (pattern.length === moraCount || pattern.length === moraCount + 1);
}

function pitchPatternToDownstep(reading, pattern) {
    if (!pitchPatternFitsReading(reading, pattern)) {
        return null;
    }
    const moraCount = getKanaMorae(reading).length;
    let found = null;
    for (let position = 0; position <= moraCount; position++) {
        let expected = '';
        for (let i = 0; i < pattern.length; i++) {
            expected += isMoraPitchHigh(i, position) ? 'H' : 'L';
        }
        if (expected === pattern) {
            if (found !== null) {
                return null;
            }
            found = position;
        }
    }
    return found;
}

// 每组里能换算的 H/L 串并进 pitchPositions（不重复追加），换算不了的留在 patterns。
// 纯变换，不改入参；要跑在 mergeIdenticalPitchGroups 之前，合并 / 去重才看得见数字位。
function normalizePitchPatterns(groups, reading) {
    return (groups || []).map((group) => {
        const patterns = group.patterns || [];
        if (!patterns.length) {
            return group;
        }
        const positions = [...(group.pitchPositions || [])];
        const keptPatterns = [];
        patterns.forEach((pattern) => {
            const position = pitchPatternToDownstep(reading, pattern);
            if (position === null) {
                keptPatterns.push(pattern);
            } else if (!positions.includes(position)) {
                positions.push(position);
            }
        });
        return Object.assign({}, group, { pitchPositions: positions, patterns: keptPatterns });
    });
}

function mergeIdenticalPitchGroups(groups) {
    const merged = [];
    const byPayload = new Map();
    groups.forEach((group) => {
        // 位置数组**排序后**入键：同一音调型的两本词典给的位置顺序可能不同，
        // 不排序就漏合。渲染仍用原组的原顺序，排序只影响「是不是同一型」的判断。
        const key = JSON.stringify([
            [...(group.pitchPositions || [])].sort((a, b) => a - b),
            group.patterns || [],
            group.transcriptions || [],
        ]);
        const existing = byPayload.get(key);
        if (existing) {
            if (!existing.dictionaries.includes(group.dictionary)) {
                existing.dictionaries.push(group.dictionary);
            }
            return;
        }
        const entry = Object.assign({}, group, { dictionaries: [group.dictionary] });
        byPayload.set(key, entry);
        merged.push(entry);
    });
    return merged;
}

function createPitchGroup(pitchData, reading) {
    const dictionaries = pitchData.dictionaries || [pitchData.dictionary];
    // data-details 仍用**真名**（选择器/样式按真名匹配），只有渲染出来的标签走显示名。
    const container = el('div', { className: 'pitch-group', 'data-details': dictionaries.join(', ') });
    const sourcePills = dictionaries.map((dictionary) => el('span', { className: 'pitch-dict-label', textContent: __fushiDictDisplayName(dictionary) }));
    let countPill = null;
    if (sourcePills.length > 1) {
        // 合并行默认只挂**一枚**「音调 · N」药丸：五本音调词典同标 [3] 时一排五枚来源
        // 药丸把读音挤到下一行，读起来仍像重复。来源名单不丢——悬停看 title，点击
        // （触屏没有悬停）就地展开 / 收起各来源药丸。
        // 来源名单走文档内的 CSS 悬停提示（data-sources → ::after），**不用原生 title**：
        // Windows WebView2 的 title 提示是一个独立的 Win32 顶层弹窗，视频页查词浮层关闭 /
        // 热槽 WebView 被藏起时它不随文档消失，残留在画面上关不掉（用户 10-09 反馈）。
        const sourceNames = sourcePills.map((pill) => pill.textContent).join(', ');
        countPill = uiText(el('span', {
            className: 'pitch-dict-label pitch-dict-count',
            // 用户 10-09：「N 本辞典」看不出这是音调，改成「音调 · N」（标出是什么 + 保留来源数）。
            textContent: (window.i18nPitchSourceCount || '音调 · {count}')
                .replace('{count}', String(sourcePills.length)),
            'data-sources': sourceNames,
        }));
        countPill.setAttribute('aria-label', sourceNames);
        countPill.setAttribute('role', 'button');
        countPill.setAttribute('aria-expanded', 'false');
        sourcePills.forEach((pill) => { pill.style.display = 'none'; });
        countPill.addEventListener('pointerenter', () => {
            if (typeof countPill.getBoundingClientRect !== 'function') return;
            const rect = __fushiClientRect(countPill);
            const host = window.__fushiRoot && window.__fushiRoot.host;
            const hostRect = host && typeof host.getBoundingClientRect === 'function'
                ? host.getBoundingClientRect() : null;
            const leftEdge = hostRect && hostRect.width > 0 ? hostRect.left : 0;
            const rightEdge = hostRect && hostRect.width > 0 ? hostRect.right : __fushiViewportWidth();
            if (rightEdge > leftEdge && (rect.left + rect.width / 2) > (leftEdge + rightEdge) / 2) {
                countPill.setAttribute('data-sources-align', 'end');
            } else {
                countPill.removeAttribute('data-sources-align');
            }
        });
        countPill.addEventListener('click', () => {
            const expand = countPill.getAttribute('aria-expanded') !== 'true';
            countPill.setAttribute('aria-expanded', expand ? 'true' : 'false');
            sourcePills.forEach((pill) => { pill.style.display = expand ? '' : 'none'; });
        });
    }

    const list = el('ul', { className: 'pitch-entries' });
    (pitchData.pitchPositions || []).forEach((pitch) => {
        const li = el('li');
        li.appendChild(createPitchHtml(reading, pitch));
        li.appendChild(document.createTextNode(` [${pitch}]`));
        list.appendChild(li);
    });
    // 79c55c2 二期：pattern 式 accent（字符串位）。BUG-5054：长度对得上读音的 H/L 串
    // 按逐拍高低画高低线（能换算成数字位的已在 normalizePitchPatterns 里并走），
    // 其它字符串（"heiban" 这类名字、长度对不上的串）仍以文本渲染。
    (pitchData.patterns || []).forEach((pattern) => {
        const li = el('li');
        if (pitchPatternFitsReading(reading, pattern)) {
            li.appendChild(createPitchHtml(reading, pattern));
            li.appendChild(document.createTextNode(` [${pattern}]`));
        } else {
            li.appendChild(document.createTextNode(`[${pattern}]`));
        }
        list.appendChild(li);
    });
    container.appendChild(list);

    const transcriptions = createTranscriptionsHtml(pitchData.transcriptions);
    if (transcriptions) {
        container.appendChild(transcriptions);
    }
    // 读音在前，来源跟在后面。计数药丸是展开 / 收起的开关，不算来源：收起时只藏各来源。
    if (countPill) container.appendChild(countPill);
    sourcePills.forEach((pill) => container.appendChild(pill));

    return container;
}

function createExpressionTagsSection(entry) {
    if (!window.showExpressionTags) return null;
    const container = el('div', { className: 'entry-tags' });
    const row = el('div', { className: 'tag-row expr-tag-row' });
    row.appendChild(el('span', { className: 'expr-tag', textContent: entry.expression }));
    if (entry.reading && entry.reading !== entry.expression) {
        row.appendChild(el('span', { className: 'expr-tag', textContent: entry.reading }));
    }
    container.appendChild(row);
    return container;
}

function createDeinflectionSection(entry) {
    const { deinflectionTrace } = entry;
    if (!deinflectionTrace?.length) return null;
    const container = el('div', { className: 'entry-tags' });
    const row = el('div', { className: 'tag-row' });
    deinflectionTrace.forEach(tag => row.appendChild(createDeinflectionTag(tag)));
    container.appendChild(row);
    return container;
}

function createFrequencySection(frequencies) {
    if (!frequencies?.length) return null;
    const section = el('div', { className: 'category-section frequency-section' });
    const body = el('div', { className: 'category-body' });
    // 有词频词典却没有一个能算的数值（只有文字档位）：平均值是排序用的占位数，照样列各词典的原文。
    if (window.harmonicFrequency && getFrequencyHarmonicRank(frequencies) !== DEFAULT_HARMONIC_RANK) {
        const normalRow = el('div', { className: 'tag-row', style: 'display:none' });
        frequencies.forEach(freq => normalRow.appendChild(createFrequencyGroup(freq)));
        const harmonicRow = el('div', { className: 'tag-row' });
        harmonicRow.appendChild(createHarmonicFrequencyTag(frequencies));
        const toggle = () => {
            const swap = harmonicRow.style.display !== 'none';
            harmonicRow.style.display = swap ? 'none' : '';
            normalRow.style.display = swap ? '' : 'none';
        };
        normalRow.addEventListener('click', toggle);
        harmonicRow.addEventListener('click', toggle);
        body.appendChild(harmonicRow);
        body.appendChild(normalRow);
    } else {
        const row = el('div', { className: 'tag-row' });
        frequencies.forEach(freq => row.appendChild(createFrequencyGroup(freq)));
        body.appendChild(row);
    }
    section.appendChild(body);
    return section;
}

function createPitchSection(pitches, reading) {
    if (!pitches?.length) return null;
    const section = el('div', { className: 'category-section pitch-section' });
    const body = el('div', { className: 'category-body' });
    const pitchContainer = el('div', { className: 'pitch-list' });
    // BUG-2122：**先合并再去重**。反过来（去重在前）时，`deduplicate_pitch_accents`
    // 默认为 true 的那一档里，第二本同型词典的 `unique` 已经是空数组，整组被丢掉，
    // 词典来源名随之消失——那正是本 bug 的「一档丢信息」那一半，也是绝大多数用户
    // 所在的那一档。先合并则 5 本同标 [1] 的词典先并成一组 5 枚药丸，再走去重，
    // `unique=[1]` 存活，5 个来源全留住。
    //
    // 关去重那一档逐字节不变：合并对它本来就是幂等的（原实现也是合并后渲染）。
    // BUG-5054：先把 H/L 模式串换算成数字位，[LHHHH] 才会和 [0] 合并 / 去重。
    const merged = mergeIdenticalPitchGroups(normalizePitchPatterns(pitches, reading));
    const groups = [];
    if (window.deduplicatePitchAccents) {
        // BUG-2397：去重必须覆盖**三类可见条目**，各自一套 seen。此前只有数字
        // 位置进 seen，`patterns`（“heiban” 等 pattern 式音调）与 `transcriptions`（IPA）
        // 一概不管：两本词典都标 heiban、或都给同一段 IPA 时，它们照样各占一行，
        // 用户看到的就是「开了去重还是重复」。（mergeIdenticalPitchGroups 只能接住整份
        // payload 全等的那一种；只要两本词典在另一个字段上差一点，合并就不成立，
        // 重复全部落到这一步。）
        //
        // 三类各一个 Set、不合并成一个：位置是数字、另两类是字符串，混在一起
        // `1` 与 `'1'` 会互相误杀（Set 按 SameValueZero 比，不会相等，但语义上
        // 把三个值域摆进同一个命名空间本身就是错的）。
        const seenPositions = new Set();
        const seenPatterns = new Set();
        const seenTranscriptions = new Set();
        merged.forEach(group => {
            const unique = (group.pitchPositions || []).filter(pos => !seenPositions.has(pos));
            // TODO-688: a group with no unique pitch positions but with IPA
            // transcriptions (Yomitan `ipa`-mode dicts have no pitch positions)
            // must still render, or the transcriptions are silently dropped.
            // Pattern-style accents (79c55c2) likewise keep the group alive.
            // BUG-2397：保活的判据从「原始字段非空」改成「**去重后**还剩东西」——
            // 前者会把一整行已经显示过的 IPA / pattern 再画一遍。
            const uniquePatterns = (group.patterns || []).filter(p => !seenPatterns.has(p));
            const uniqueTranscriptions =
                (group.transcriptions || []).filter(ipa => !seenTranscriptions.has(ipa));
            if (unique.length > 0 || uniquePatterns.length > 0 || uniqueTranscriptions.length > 0) {
                unique.forEach(pos => seenPositions.add(pos));
                uniquePatterns.forEach(p => seenPatterns.add(p));
                uniqueTranscriptions.forEach(ipa => seenTranscriptions.add(ipa));
                // 保留合并出来的 `dictionaries`，只把三类可见条目换成去重后的那份。
                groups.push(Object.assign({}, group, {
                    pitchPositions: unique,
                    patterns: uniquePatterns,
                    transcriptions: uniqueTranscriptions,
                }));
            }
        });
    } else {
        merged.forEach(group => groups.push(group));
    }
    groups.forEach(
        group => pitchContainer.appendChild(createPitchGroup(group, reading)));
    body.appendChild(pitchContainer);
    section.appendChild(body);
    return section;
}

// Redirect-only dictionary records add no definition: they only point the
// queried spelling at another headword. English dictionaries encode that
// intent in a few equivalent ways (a `redirect`/`redirected` definition or term
// tag, a "Redirected from …" structured-content label, or a `non-lemma` entry
// whose structured content contains the standalone `redirect` chip). Keep the
// predicate data-shaped rather than dictionary-name-shaped so the same rule
// works for LDOCE, OALD, and future imports without per-dictionary branches.
function redirectMarkerKind(content) {
    if (typeof content === 'string') {
        let value = content;
        const trimmed = value.trim();
        if ((trimmed.startsWith('{') || trimmed.startsWith('['))) {
            try {
                return redirectMarkerKind(JSON.parse(trimmed));
            } catch (_) {
                // Not JSON; it may be dictionary HTML, handled as text below.
            }
        }
        value = value
            .replace(/<[^>]*>/g, ' ')
            .replace(/\s+/g, ' ')
            .trim()
            .toLowerCase();
        if (/\bredirected\s+from\b/.test(value)) return 2;
        if (value === 'redirect') return 1;
        return 0;
    }
    if (Array.isArray(content)) {
        return content.reduce(
            (kind, item) => Math.max(kind, redirectMarkerKind(item)), 0);
    }
    if (content && typeof content === 'object') {
        // Yomitan structured-content nodes keep user-visible text below
        // `content` (and legacy text nodes below `text`). Do not scan style/data
        // metadata: a CSS class named "redirect" is not a redirect record.
        if (Object.prototype.hasOwnProperty.call(content, 'content')) {
            return redirectMarkerKind(content.content);
        }
        if (typeof content.text === 'string') {
            return redirectMarkerKind(content.text);
        }
    }
    return 0;
}

// glossary.content 经桥接过来时可能是 JSON 字符串；两个 redirect 谓词共用同一种归一。
function parseGlossaryContent(content) {
    if (typeof content === 'string') {
        const trimmed = content.trim();
        if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
            try {
                return JSON.parse(trimmed);
            } catch (_) {
                // Not JSON: dictionary HTML or plain text.
            }
        }
    }
    return content;
}

function glossaryVisibleText(content) {
    if (typeof content === 'string') {
        return content.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim();
    }
    if (Array.isArray(content)) {
        return content.map(glossaryVisibleText).join(' ').trim();
    }
    if (content && typeof content === 'object') {
        if (Object.prototype.hasOwnProperty.call(content, 'content')) {
            return glossaryVisibleText(content.content);
        }
        if (typeof content.text === 'string') return glossaryVisibleText(content.text);
    }
    return '';
}

// BUG-2566: a record is redirect-only when the redirect label is all it has.
// OALDPE10 prefixes every phrasal-verb record with a self-redirect label
// `["give up", ["Redirected from give up"]]` and carries the real
// structured-content definition right next to it (its alias records such as
// `give-up` consist of that label alone). The label must not hide the
// definition: a top-level item that has visible text and no redirect marker of
// its own is a definition, and its presence keeps the record.
function hasStandaloneDefinition(content) {
    const parsed = parseGlossaryContent(content);
    if (!Array.isArray(parsed)) return false;
    return parsed.some(
        (item) => redirectMarkerKind(item) === 0 && glossaryVisibleText(item) !== '');
}

function isRedirectGlossary(glossary) {
    if (!glossary) return false;
    const tags = `${glossary.definitionTags || ''} ${glossary.termTags || ''}`
        .trim()
        .toLowerCase();
    if (/(?:^|\s)redirect(?:ed)?(?:\s|$)/.test(tags)) return true;

    const marker = redirectMarkerKind(glossary.content);
    const redirectMarked =
        marker === 2 || (marker === 1 && /(?:^|\s)non-lemma(?:\s|$)/.test(tags));
    return redirectMarked && !hasStandaloneDefinition(glossary.content);
}

function createGlossarySectionWrapper(entry) {
    // 关掉的词典（词典管理里的显示开关）不会出现在 entry.glossaries 里：宿主在把
    // 词条交给 JS 之前就按当前词典选择过滤了，这里不再有第二层过滤。
    const grouped = {};
    // glossaryIndex 是**原始** entry.glossaries 下标，不是分组后的序号：它是屏幕 DOM 与
    // 制卡导出树之间唯一的共享坐标（选中高亮靠它对齐，见 collectGlossarySelectionSpans）。
    // 分组、重定向过滤都会打乱顺序或留空洞，只有原始下标不受影响。
    entry.glossaries.forEach((g, glossaryIndex) => {
        if (isRedirectGlossary(g)) return;
        if (!grouped[g.dictionary]) grouped[g.dictionary] = [];
        grouped[g.dictionary].push({
            content: g.content,
            definitionTags: g.definitionTags,
            termTags: g.termTags,
            glossaryIndex,
            remote: g.remote === true
        });
    });
    const dictNames = Object.keys(grouped);
    if (!dictNames.length) return null;
    const section = el('div', { className: 'category-section glossary-section' });
    const body = el('div', { className: 'category-body' });
    section.appendChild(body);
    return { details: section, body, grouped, dictNames };
}

// request：wordAudioRequestOf(entry) 构造的单词音频请求，原样交给宿主。
async function fetchAudioUrl(request) {
    try {
        return await __fushiPopupBridge.callHandler('resolveWordAudio', request);
    } catch {
        return null;
    }
}

// 单词音频播放：统一走 WebView 自己的 HTML5 <audio>，不再回 Dart 交给 native
// MediaPlayer（Android）或 libmpv（桌面 just_audio）——那条桌面路径每播一次都要
// stop→loadfile→play，比手机的原生同步 prepare 慢。三端（app 内 InAppWebView / app 外
// overlay WebView2 / 浏览器扩展真实浏览器）现在同一路径：resolveWordAudio 已返回可直接
// 播放的 URL（远端 http、本地 base64 data:）。新播放固定先掐上一段（interrupt 行为；
// 宿主从未注入过别的模式），留 window.__fushiWordAudio 句柄。音量取
// window.lookupAudioVolume（0..1，宿主注入；扩展缺省 1）。
// BUG-1204：播放失败的**原因**必须留下痕迹。原实现是 `.catch(() => false)`，把
// `audio.play()` 抛出的 DOMException 整个丢掉，宿主只拿到一个光秃秃的 false —— 于是
// 「app 启动后第一次发音必失败、之后都成功」这种可复现的症状，日志里查不出到底是
// autoplay 策略拦截（NotAllowedError）、解码失败（NotSupportedError）还是被后一次播放
// 掐掉（AbortError），只能靠猜。三种原因的修法完全不同，这正是 BUG-1015 吃过的亏。
//
// 返回值仍是 boolean（`if (!await playWordAudio(url))` 与宿主的 `r === true` 契约一字
// 未动），原因另存到 realm 上的 [__fushiWordAudioLastError]，由注入的 report 包装读走
// 并随 `wordAudioPlayed` 回传。成功时清空，避免下一次失败读到上一次的陈旧原因。
//
// BUG-3311：Android app 内宿主注入 `window.__fushiWordAudioViaHost = true`，单词音频改交
// 宿主原生播放器（不申请音频焦点）。WebView 的 <audio> 一出声，Chromium 的
// AudioFocusDelegate 就以 GAIN_TRANSIENT_MAY_DUCK 申请系统音频焦点——宿主无法关掉；
// 部分 ROM（联想 ZUI 实测）据此把 app 自己正在播的视频一起压低数秒。宿主播放失败
// （返回非 true / 桥异常）才回落 <audio>，保证不哑。宿主的 true 只在原生播放器真的
// start 之后才回：远端源 404 / 断网 / 编码不支持时原生回 false，这里回落 <audio>，
// 仍失败就照旧记 __fushiWordAudioLastError 并由调用方 showAudioError。
function playWordAudio(audioUrl) {
    const noteError = (e) => {
        window.__fushiWordAudioLastError =
            (e && (e.name || e.message)) || 'UnknownError';
    };
    try {
        if (!audioUrl) {
            window.__fushiWordAudioLastError = 'EmptyUrl';
            return Promise.resolve(false);
        }
        if (window.__fushiWordAudio) {
            try { window.__fushiWordAudio.pause(); } catch (_) { /* no-op */ }
        }
        if (window.__fushiWordAudioViaHost === true && window.flutter_inappwebview &&
            fushiHasBridge('playWordAudioNative')) {
            return Promise.resolve(__fushiPopupBridge.callHandler(
                'playWordAudioNative', audioUrl)).then((r) => {
                if (r === true) {
                    window.__fushiWordAudioLastError = '';
                    return true;
                }
                return playWordAudioInWebView(audioUrl);
            }, () => playWordAudioInWebView(audioUrl));
        }
        return playWordAudioInWebView(audioUrl);
    } catch (e) {
        noteError(e);
        return Promise.resolve(false);
    }
}

function playWordAudioInWebView(audioUrl) {
    const noteError = (e) => {
        window.__fushiWordAudioLastError =
            (e && (e.name || e.message)) || 'UnknownError';
    };
    try {
        const audio = new Audio(audioUrl);
        const v = window.lookupAudioVolume;
        if (typeof v === 'number' && isFinite(v)) {
            audio.volume = Math.max(0, Math.min(1, v));
        }
        window.__fushiWordAudio = audio;
        return audio.play().then(() => {
            window.__fushiWordAudioLastError = '';
            return true;
        }).catch((err) => {
            noteError(err);
            return false;
        });
    } catch (e) {
        noteError(e);
        return Promise.resolve(false);
    }
}

// Dart 自动发音（打开词条自动读）驱动入口：宿主解析好 URL 后经 evaluateJavascript
// 调此函数，让弹窗用同一 <audio> 路径播，桌面自动发音同样变快、且与手动 ♪ 一致。
window.__fushiPlayWordAudioUrl = playWordAudio;

function showAudioError(button) {
    setButtonIcon(button, 'audioOff');
    setTimeout(() => {
        setButtonIcon(button, 'audio');
    }, 1500);
}

// BUG-842：Windows 桌面查词弹窗是 WebView2 离屏合成（CompositionController→DirectComposition
// visual→WGC 捕获→Flutter texture，再经 FushiAppUiScale 的 FittedBox 拉伸）。HTML `title`
// 的原生工具提示是 WebView2 生成的独立 top-level OS 窗口，按「父 HWND 原点 + WebView 内部未
// 拉伸的逻辑坐标」定位，与纹理真正合成的位置（弹窗卡片）错位，于是提示「飞」到窗口角落。
// 同型的原生右键菜单错位已由 dictionary_popup_webview.dart 换 Flutter showMenu 规避，但 title
// 无法拦截/重定位。这里给内联动作按钮改用 DOM 内自绘提示（随纹理正确合成），并去掉原生
// title。复用 .audio-hint 的视觉（popup.css 里 .fushi-btn-tip 与其共用规则）。
let __fushiBtnTipEl = null;
let __fushiBtnTipHideTimer = 0;

// 探测 fixed 浮层的包含块原点、样式 px → getBoundingClientRect px 比例及可见边界：
// 同一套 (0,0)→(100,100) 探针把标准 CSS zoom 与扩展 shadow 宿主（zoom + backdrop-filter）
// 的坐标差一次消掉，避免把视觉坐标直接写进 style.left/top 导致二次放大飞出视口。
function __fushiProbeFixedOverlay(overlay) {
    const s = overlay.style;
    const prevRight = s.right;
    const prevBottom = s.bottom;
    s.right = 'auto';
    s.bottom = 'auto';
    s.left = '0px';
    s.top = '0px';
    const origin = overlay.getBoundingClientRect();
    s.left = '100px';
    s.top = '100px';
    const probe = overlay.getBoundingClientRect();
    const probed = Math.abs(probe.left - origin.left) > 1 || Math.abs(probe.top - origin.top) > 1;
    const sx = probed ? ((probe.left - origin.left) / 100 || 1) : 1;
    const sy = probed ? ((probe.top - origin.top) / 100 || 1) : 1;
    let left = 0;
    let top = 0;
    let right = __fushiViewportWidth();
    let bottom = __fushiVisibleViewportHeight();
    if (probed) {
        s.left = 'auto';
        s.top = 'auto';
        s.right = '0px';
        s.bottom = '0px';
        const edge = overlay.getBoundingClientRect();
        left = origin.left;
        top = origin.top;
        right = edge.right > left ? edge.right : right;
        bottom = edge.bottom > top ? edge.bottom : bottom;
        const ih = window.innerHeight || 0;
        const vh = __fushiVisibleViewportHeight();
        if (ih > 0 && vh > 0 && vh < ih && edge.bottom > top) {
            bottom = top + (edge.bottom - top) * (vh / ih);
        }
        const host = window.__fushiRoot && window.__fushiRoot.host;
        if (host && typeof host.getBoundingClientRect === 'function') {
            const r = host.getBoundingClientRect();
            if (r.width > 0 && r.height > 0) {
                const ow = host.offsetWidth || r.width;
                const scrollbar = host.clientWidth ? Math.max(0, (ow - host.clientWidth) * (r.width / ow)) : 0;
                left = Math.max(left, r.left);
                top = Math.max(top, r.top);
                right = Math.min(right, r.right - scrollbar);
                bottom = Math.min(bottom, r.bottom);
            }
        }
    }
    s.right = prevRight || 'auto';
    s.bottom = prevBottom || 'auto';
    s.left = '0px';
    s.top = '0px';
    return {
        probed,
        origin: probed ? origin : { left: 0, top: 0 },
        sx,
        sy,
        bounds: { left, top, right, bottom },
    };
}

function __fushiPositionAnchoredOverlay(overlay, anchorRect, opts) {
    const gap = (opts && typeof opts.gap === 'number') ? opts.gap : 6;
    const margin = (opts && typeof opts.margin === 'number') ? opts.margin : 4;
    const prefer = (opts && opts.prefer) || 'below';
    const box = __fushiProbeFixedOverlay(overlay);
    const { origin, sx, sy, bounds } = box;
    if (box.probed && opts && opts.maxStyleWidth > 0) {
        const availW = Math.max(80, bounds.right - bounds.left - margin * 2);
        overlay.style.maxWidth = Math.max(80, Math.min(opts.maxStyleWidth * sx, availW) / sx) + 'px';
    }
    const overlayRect = overlay.getBoundingClientRect();
    const minLeft = bounds.left + margin;
    const maxLeft = bounds.right - overlayRect.width - margin;
    let left = anchorRect.left + anchorRect.width / 2 - overlayRect.width / 2;
    left = maxLeft < minLeft ? minLeft : Math.max(minLeft, Math.min(left, maxLeft));
    let top;
    if (prefer === 'above') {
        top = anchorRect.top - overlayRect.height - gap;
        if (top < bounds.top + margin) top = anchorRect.bottom + gap;
    } else {
        top = anchorRect.bottom + gap;
        if (top + overlayRect.height > bounds.bottom - margin) {
            top = anchorRect.top - overlayRect.height - gap;
        }
    }
    const minTop = bounds.top + margin;
    const maxTop = bounds.bottom - overlayRect.height - margin;
    top = maxTop < minTop ? minTop : Math.max(minTop, Math.min(top, maxTop));
    overlay.style.left = ((left - origin.left) / sx) + 'px';
    overlay.style.top = ((top - origin.top) / sy) + 'px';
}

// 按钮提示的分行内容（制卡方案按钮，拍板台 pr5389b）；普通提示为 null。
function __fushiTipDetailsOf(button) {
    return button && typeof button.__fushiTipDetails === 'function'
        ? button.__fushiTipDetails()
        : null;
}

// 每颗制卡方案按钮（槽位）的卡此刻写进哪个牌组：宿主按当前制卡落点答（顶栏切了牌组 / 配置后
// 就变），所以每次渲染与每次亮提示都重问，不当成一次性注入的常量。{value, note}。
let __fushiSchemeDecks = {};
let __fushiSchemeDecksPending = null;

function __fushiSchemeDeck(scheme) {
    return __fushiSchemeDecks[scheme.slot] ||
        (scheme.details && scheme.details.deck) || { value: '', note: '' };
}

function __fushiSchemeDeckText(deck) {
    return [deck.value, deck.note].filter(Boolean).join(' ');
}

function __fushiRefreshSchemeDecks() {
    if (__fushiSchemeDecksPending || !fushiHasBridge('miningSchemeDecks')) return;
    __fushiSchemeDecksPending = (async () => {
        try {
            const reply = await __fushiPopupBridge.callHandler('miningSchemeDecks');
            if (!reply || typeof reply !== 'object') return;
            __fushiSchemeDecks = reply;
            (window.__fushiRoot || document).querySelectorAll('.mine-scheme-button')
                .forEach((button) => {
                    if (typeof button.__fushiApplySchemeDeck === 'function') {
                        button.__fushiApplySchemeDeck();
                    }
                });
            if (__fushiBtnTipEl && __fushiBtnTipButton &&
                __fushiTipDetailsOf(__fushiBtnTipButton) !== null) {
                __fushiLayoutButtonTip(__fushiBtnTipButton);
            }
        } catch (e) {
            window.__fushiReportCaughtError('miningSchemeDecks', e);
        } finally {
            __fushiSchemeDecksPending = null;
        }
    })();
}

// 此刻亮着的提示属于哪颗按钮；[__fushiBtnTipPinned] = 触屏长按钉住的（松手 / 移出不收，
// 点别处或滚动才收）。
let __fushiBtnTipButton = null;
let __fushiBtnTipPinned = false;

function __fushiUnpinButtonTip(e) {
    if (e && e.type === 'pointerdown' && __fushiBtnTipButton &&
        e.composedPath && e.composedPath().includes(__fushiBtnTipButton)) return;
    __fushiHideButtonTip({ pinned: true });
}

function __fushiPinButtonTip(pinned) {
    if (__fushiBtnTipPinned === pinned) return;
    __fushiBtnTipPinned = pinned;
    const method = pinned ? 'addEventListener' : 'removeEventListener';
    document[method]('pointerdown', __fushiUnpinButtonTip, true);
    // 滚动不冒泡：捕获阶段才收得到内层滚动容器的。
    document[method]('scroll', __fushiUnpinButtonTip, true);
}

// 把 [button] 的提示写进提示框并摆好（先量尺寸再定位）。
function __fushiLayoutButtonTip(button) {
    const details = __fushiTipDetailsOf(button);
    __fushiBtnTipEl.classList.toggle('is-details', details !== null);
    if (details === null) {
        __fushiBtnTipEl.textContent = button.dataset.fushiTip;
    } else {
        const list = el('dl');
        for (const row of details.rows) {
            const value = el('dd', { textContent: row.value || '' });
            if (row.note) {
                if (row.value) value.append(' ');
                value.append(el('span', { className: 'fushi-tip-note', textContent: row.note }));
            }
            list.append(el('dt', { textContent: row.label || '' }), value);
        }
        __fushiBtnTipEl.textContent = '';
        __fushiBtnTipEl.append(
            el('div', { className: 'fushi-tip-title', textContent: details.title }), list);
    }
    // 按钮行在弹窗顶部，优先置于按钮下方居中；下方放不下再翻到上方，并夹在视口内。锚定
    // 屏幕坐标而非视口边缘，in-app 全窗弹窗与 app 外覆盖窗都可见。
    __fushiPositionAnchoredOverlay(__fushiBtnTipEl, button.getBoundingClientRect(), {
        prefer: 'below',
        gap: 6,
        margin: 4,
        maxStyleWidth: details === null ? 240 : 260,
    });
}

function __fushiShowButtonTip(button, options) {
    const text = button && button.dataset ? button.dataset.fushiTip : '';
    if (!text) return;
    const pinned = !!(options && options.pinned);
    // 已经钉住的提示不因补发的 focus / pointerenter 退回「移出就收」。
    if (__fushiBtnTipPinned && __fushiBtnTipButton === button && !pinned) return;
    __fushiBtnTipButton = button;
    __fushiPinButtonTip(pinned);
    if (__fushiTipDetailsOf(button) !== null) __fushiRefreshSchemeDecks();
    if (__fushiBtnTipHideTimer) {
        clearTimeout(__fushiBtnTipHideTimer);
        __fushiBtnTipHideTimer = 0;
    }
    if (!__fushiBtnTipEl || !__fushiBtnTipEl.isConnected) {
        __fushiBtnTipEl = uiText(el('div', { className: 'fushi-btn-tip' }));
        __fushiOverlayParent().appendChild(__fushiBtnTipEl);
    }
    __fushiBtnTipEl.classList.remove('visible'); // 先复位再量尺寸定位
    __fushiLayoutButtonTip(button);
    requestAnimationFrame(() => {
        if (__fushiBtnTipEl) __fushiBtnTipEl.classList.add('visible');
    });
}
// 收起提示。钉住的提示只认 {pinned: true}（点别处 / 滚动 / 再按这颗按钮）。
function __fushiHideButtonTip(options) {
    if (__fushiBtnTipPinned && !(options && options.pinned === true)) return;
    __fushiPinButtonTip(false);
    __fushiBtnTipButton = null;
    if (!__fushiBtnTipEl) return;
    __fushiBtnTipEl.classList.remove('visible');
    if (__fushiBtnTipHideTimer) clearTimeout(__fushiBtnTipHideTimer);
    __fushiBtnTipHideTimer = setTimeout(() => {
        if (__fushiBtnTipEl) {
            __fushiBtnTipEl.remove();
            __fushiBtnTipEl = null;
        }
        __fushiBtnTipHideTimer = 0;
    }, 220);
}
// 可制卡的「＋」的提示：制卡快捷键（宿主注入整句，如「制卡（Ctrl+Enter）」）。宿主只在
// 本表面真有键盘派发时才注入非空串；没注入（浏览器扩展）或空串 = 不提示，绝不写一个
// 按了没反应的键。
function fushiMineShortcutHint() {
    return typeof window.i18nMineShortcutHint === 'string'
        ? window.i18nMineShortcutHint
        : '';
}

// 给内联动作按钮挂 DOM 悬停/聚焦提示（替代会在离屏 WebView2 上飞走的原生 title）。
// 设 aria-label 保留可访问性、显式移除 title（关键：不再依赖原生工具提示）。用
// dataset 标志保证监听器只挂一次——refresh 时可反复调用刷新文案而不叠加监听。
function setInlineButtonTip(button, text) {
    if (!button) return;
    button.removeAttribute('title');
    if (!text) {
        delete button.dataset.fushiTip;
        button.removeAttribute('aria-label');
        return;
    }
    button.dataset.fushiTip = text;
    button.setAttribute('aria-label', text);
    if (button.dataset.fushiTipBound === '1') return;
    button.dataset.fushiTipBound = '1';
    button.addEventListener('pointerenter', function() { __fushiShowButtonTip(button); });
    button.addEventListener('focus', function() { __fushiShowButtonTip(button); });
    button.addEventListener('pointerleave', __fushiHideButtonTip);
    button.addEventListener('blur', __fushiHideButtonTip);
    button.addEventListener('pointerdown', function() { __fushiHideButtonTip({ pinned: true }); });
    button.addEventListener('keydown', function(e) {
        if (e.key === 'Enter' || e.key === ' ') __fushiHideButtonTip({ pinned: true });
    });
}

// TODO-1251: 当词条本来就没有配置音频源（resolveWordAudio 返回 null）时，旧行为只瞬间
// 把 ♪ 闪成 ✕ 再静默恢复，读起来像「点了没反应/出错了」，用户不知道是「这个
// 词没有发音」。这里在按钮旁弹一个短暂的本地化提示（i18nNoAudioAvailable，宿主经
// buildPopupSettingsJs 注入），并把按钮暂时切到静音态，明确「暂无发音」而非静默。提示
// 锚定到按钮的屏幕坐标而非视口边缘，保证在 in-app 全窗弹窗和 app 外覆盖窗
// （窗口被裁到卡片 bbox）两种表面都可见。区别于真正的播放失败（showAudioError）。
function showNoAudioHint(button) {
    const message = window.i18nNoAudioAvailable || '暂无发音';
    setButtonIcon(button, 'audioOff');
    button.classList.add('audio-unavailable');
    // BUG-842：原生 title 在离屏 WebView2 上会飞到窗口角落，且这里已有自绘 .audio-hint
    // 提示，故只保留 aria-label（可访问性），不设 title。
    button.setAttribute('aria-label', message);
    // 移除可能残留的旧提示，避免叠加。
    const stale = __fushiRootNode().querySelector('.audio-hint');
    if (stale) stale.remove();
    const hint = uiText(el('div', { className: 'audio-hint', textContent: message }));
    __fushiOverlayParent().appendChild(hint);
    // 先量尺寸再定位：置于按钮上方居中，空间不足翻到下方，并夹在视口内。
    __fushiPositionAnchoredOverlay(hint, __fushiHeadAnchorOf(button).getBoundingClientRect(), {
        prefer: 'above',
        gap: 6,
        margin: 4,
        maxStyleWidth: 240,
    });
    requestAnimationFrame(() => hint.classList.add('visible'));
    setTimeout(() => {
        setButtonIcon(button, 'audio');
        button.classList.remove('audio-unavailable');
        hint.classList.remove('visible');
        setTimeout(() => hint.remove(), 220);
    }, 1800);
}

function createAudioButton(entry, entryIndex) {
    const request = wordAudioRequestOf(entry);
    const button = el('button', {
        className: 'inline-action-button audio-button',
        onclick: async () => {
            const audioUrl = await resolveCachedAudioUrl(request, entryIndex);
            if (!audioUrl) {
                // TODO-1251: 无音频源 → 明确「暂无发音」提示，区别于播放失败。
                showNoAudioHint(button);
                return;
            }
            if (!await playWordAudio(audioUrl)) {
                showAudioError(button);
            }
        }
    });
    setButtonIcon(button, 'audio');
    if (fushiHasBridge('listWordAudioSources')) bindAudioSourceMenuTriggers(button, request);
    return button;
}

// ── 「选择音频源」菜单 ────────────────────────────────────────────────────────────
// 单击 ♪ 播默认源（首个解析出的源，与原行为一致）；长按 ~450ms（触屏 / 触控笔 / 鼠标
// 主键）/ 右键 / 按钮聚焦时 Shift+F10 或 ContextMenu 键 → 在按钮旁弹出菜单，列出当前词每个启用
// 音频源各自解析出的候选（源名 + 变体），点项即播并关菜单。列表经宿主桥
// `listWordAudioSources(wordAudioRequestOf(entry))` → `[{name, variant, url}]` 取得：
// app 内 / app 外由 Dart 逐源解析（listWordAudioWebViewChoices），扩展经 background
// 打 /api/lookup/audio/list。旧宿主没有这根桥（抛错 / 回 null）时菜单退化为只列
// 默认源一项，绝不报错。点过的那项记为本轮该词的选中发音（selectedWordAudio），制卡与
// 「高级制卡」都用它，换词即清；单击 ♪ 仍播默认源。
// 菜单挂在 __fushiOverlayParent() 顶层（与 .audio-hint 同一套 fixed 定位），开着时
// 记一层 __fushiPopupModalDepth，让宿主键桥（BUG-1347）把方向键 / Esc 让给菜单。
let __fushiAudioMenu = null; // { menu, button, modal, onDocPointerDown, generation }
let __fushiAudioMenuGeneration = 0;

function bindAudioSourceMenuTriggers(button, request) {
    button.setAttribute('aria-haspopup', 'menu');
    button.setAttribute('aria-expanded', 'false');
    bindPopupSecondaryActionTriggers(button, {
        isOpen: () => !!(__fushiAudioMenu && __fushiAudioMenu.button === button),
        open: ({ focusFirst }) => openAudioSourceMenu(button, request, { focusFirst }),
    });
}

async function fetchAudioSourceChoices(request) {
    let list = null;
    try {
        list = await __fushiPopupBridge.callHandler('listWordAudioSources', request);
    } catch (_) {
        list = null;
    }
    if (Array.isArray(list)) {
        return list.filter((item) => item && typeof item.url === 'string' && item.url);
    }
    // 旧宿主没有列表桥：退化成只列默认源。
    const url = await fetchAudioUrl(request);
    return url ? [{ name: '', variant: '', url, sourceIndex: '-1' }] : [];
}

function closeAudioSourceMenu(restoreFocus) {
    const state = __fushiAudioMenu;
    if (!state) return;
    __fushiAudioMenu = null;
    window.__fushiAudioMenuOpen = false;
    document.removeEventListener('pointerdown', state.onDocPointerDown, true);
    if (state.onViewportChange) {
        window.removeEventListener('scroll', state.onViewportChange, true);
        window.removeEventListener('resize', state.onViewportChange);
    }
    if (state.modal) {
        window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    }
    state.button.setAttribute('aria-expanded', 'false');
    const menu = state.menu;
    menu.classList.remove('visible');
    setTimeout(() => menu.remove(), 160);
    if (restoreFocus && state.button.isConnected) {
        try { state.button.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    }
}
window.fushiCloseAudioSourceMenu = closeAudioSourceMenu;

// 扩展里菜单挂在 shadow root 顶层，是 #entries-container 的兄弟：容器上 setProperty 的
// 主题变量（--md-* 等）继承不到，材质 / 墨水屏 class 也不在祖先链上。这里把这几样从
// 容器（in-app 是 <html>）抄到菜单自身。in-app 菜单挂 body，变量本就继承，抄一遍无害。
const AUDIO_MENU_THEME_VARS = [
    '--text-color', '--background-color', '--md-primary', '--md-on-primary',
    '--md-surface-container-high', '--md-outline-variant', '--primary-color',
    '--surface-container-high', '--outline-variant', '--fushi-card-bg-rgb',
];
function applyAudioMenuTheme(menu) {
    const container = __fushiContainer();
    const themeEl = (window.__fushiRoot && container) ? container : document.documentElement;
    const html = document.documentElement;
    try {
        const cs = getComputedStyle(themeEl);
        for (const name of AUDIO_MENU_THEME_VARS) {
            const v = cs.getPropertyValue(name);
            if (v && v.trim()) menu.style.setProperty(name, v.trim());
        }
        // 独立 shadow 宿主里没有弹窗的字体链，沿用弹窗容器的。
        if (cs.fontFamily) menu.style.fontFamily = cs.fontFamily;
    } catch (_) { /* 无样式信息：走 CSS 兜底色 */ }
    const has = (cls) => html.classList.contains(cls) ||
        !!(container && container.classList && container.classList.contains(cls));
    if (has('fushi-glass-host') || has('fushi-glass')) menu.classList.add('is-glass');
    if (has('eink')) menu.classList.add('is-eink');
    // 宿主声明背后采不到模糊（iOS / macOS）：菜单用实底，不赌 backdrop-filter。
    if (has('fushi-solid-backdrop')) menu.classList.add('is-solid');
    // 明暗：菜单可能挂在独立 shadow 宿主里，祖先链上没有 data-theme，从容器 / <html> 抄。
    const theme = (container && container.getAttribute && container.getAttribute('data-theme')) ||
        html.getAttribute('data-theme');
    if (theme) menu.setAttribute('data-theme', theme);
}

// 菜单落点（纯函数，供测试）：所有坐标都在 getBoundingClientRect 同一空间。
// 默认在按钮下方、右缘对齐按钮右缘（popover 口径），间距 [gap]；下方放不下且上方更宽裕
// 时翻到上方；横向夹进 [bounds]（弹窗可见区，已扣滚动条）内、两侧留 [margin]。
// 返回 { left, top, placement: 'below'|'above', maxHeight, originX }，originX 是按钮
// 右缘在菜单内的横坐标（展开动画的 transform-origin 落在贴按钮的那个角）。
function computeAudioMenuPlacement(btn, menuW, menuH, bounds, gap, margin) {
    const availBelow = bounds.bottom - btn.bottom - gap - margin;
    const availAbove = btn.top - bounds.top - gap - margin;
    const below = availBelow >= menuH || availBelow >= availAbove;
    const maxHeight = Math.max(60, below ? availBelow : availAbove);
    const height = Math.min(menuH, maxHeight);
    const minLeft = bounds.left + margin;
    const maxLeft = bounds.right - margin - menuW;
    let left = btn.right - menuW;
    left = maxLeft < minLeft ? minLeft : Math.max(minLeft, Math.min(left, maxLeft));
    const top = below ? btn.bottom + gap : btn.top - gap - height;
    const originX = Math.max(0, Math.min(menuW, btn.right - left));
    return { left, top, placement: below ? 'below' : 'above', maxHeight, originX };
}

// 弹窗的可见区（getBoundingClientRect 空间）：视口（fixed right/bottom:0 量出，天然扣掉
// 经典滚动条；底边按宿主注入的可见高度 BUG-2734 收缩），再与扩展弹窗宿主（shadow host，
// 固定尺寸、内部滚动的那只卡）的内侧求交——菜单挂在宿主外面，但仍只在弹窗范围里展开。
function audioMenuBounds(menu, origin) {
    const s = menu.style;
    s.left = 'auto';
    s.top = 'auto';
    s.right = '0px';
    s.bottom = '0px';
    const edge = menu.getBoundingClientRect();
    s.right = 'auto';
    s.bottom = 'auto';
    s.left = '0px';
    s.top = '0px';
    const bounds = { left: origin.left, top: origin.top, right: edge.right, bottom: edge.bottom };
    const ih = window.innerHeight || 0;
    const vh = __fushiVisibleViewportHeight();
    if (ih > 0 && vh > 0 && vh < ih) {
        bounds.bottom = bounds.top + (bounds.bottom - bounds.top) * (vh / ih);
    }
    const host = window.__fushiRoot && window.__fushiRoot.host;
    if (host && typeof host.getBoundingClientRect === 'function') {
        const r = host.getBoundingClientRect();
        if (r.width > 0 && r.height > 0) {
            const ow = host.offsetWidth || r.width;
            const scrollbar = host.clientWidth ? Math.max(0, (ow - host.clientWidth) * (r.width / ow)) : 0;
            bounds.left = Math.max(bounds.left, r.left);
            bounds.top = Math.max(bounds.top, r.top);
            bounds.right = Math.min(bounds.right, r.right - scrollbar);
            bounds.bottom = Math.min(bounds.bottom, r.bottom);
        }
    }
    return bounds;
}

function positionAudioSourceMenu(menu, button) {
    const s = menu.style;
    __fushiMenuHoldStill(menu);
    s.maxHeight = '';
    // fixed 的包含块与缩放都不一定是视口原样（宿主 zoom、带 filter 的祖先）：放到 (0,0)
    // 与 (100,100) 各量一次，得到包含块原点与「样式 px → 矩形 px」的比例，再换算回去。
    s.right = 'auto';
    s.bottom = 'auto';
    s.left = '0px';
    s.top = '0px';
    const origin = menu.getBoundingClientRect();
    s.left = '100px';
    s.top = '100px';
    const probe = menu.getBoundingClientRect();
    const sx = (probe.left - origin.left) / 100 || 1;
    const sy = (probe.top - origin.top) / 100 || 1;
    s.left = '0px';
    s.top = '0px';
    const bounds = audioMenuBounds(menu, origin);
    const margin = 8;
    s.maxWidth = Math.max(160, Math.min(320 * sx, bounds.right - bounds.left - margin * 2) / sx) + 'px';
    const size = menu.getBoundingClientRect();
    const btn = button.getBoundingClientRect();
    const place = computeAudioMenuPlacement(btn, size.width, size.height, bounds, 6, margin);
    s.maxHeight = (place.maxHeight / sy) + 'px';
    s.left = ((place.left - origin.left) / sx) + 'px';
    s.top = ((place.top - origin.top) / sy) + 'px';
    s.transformOrigin = (place.originX / sx) + 'px ' + (place.placement === 'below' ? '0' : '100%');
    __fushiMenuRelease(menu);
    menu.dataset.placement = place.placement;
}

// 量菜单时摘掉展开动画的 scale（transform 会改变 getBoundingClientRect）。transform 自己带过渡：
// 不先停掉它，已经画过一帧的菜单（宿主状态更新后重摆）从 scale 过渡到 none，量到的仍是缩小的框。
function __fushiMenuHoldStill(menu) {
    menu.style.transitionProperty = 'opacity';
    menu.style.transform = 'none';
}

function __fushiMenuRelease(menu) {
    menu.style.transform = '';
    void menu.offsetHeight; // 先落到动画起点，再还回过渡
    menu.style.transitionProperty = '';
}

// 弹窗随内容收短，菜单又只在弹窗里展开：短释义会把菜单压得要滚才看得全。菜单放不下时给内容
// 容器垫一个最小高度，走「内容变高 → 宿主把弹窗长高」的现成通路，关菜单就撤。菜单开着期间只
// 增不减：长高之后就放得下了，若随即撤掉会来回伸缩。
var __fushiMenuRoomPx = 0;
function __fushiReserveMenuRoom(px) {
    const container = __fushiContainer();
    if (!container || !container.style) return;
    // 「弹窗设置」面板开着时，它自己的高是底线：面板里的菜单关掉不能把面板下半截缩没了。
    const next = px > 0 ? Math.max(__fushiMenuRoomPx, Math.ceil(px)) : Math.ceil(__fushiSettingsRoom());
    if (next === __fushiMenuRoomPx) return;
    __fushiMenuRoomPx = next;
    container.style.minHeight = next ? next + 'px' : '';
}

// 菜单的挂载点。in-app / 嵌套子层（iframe 文档）挂 body：fixed 就是弹窗自己的视口。
// 扩展第一层的 __fushiRoot 是 shadow root，它的宿主是固定尺寸、overflow 滚动、带
// backdrop-filter 的卡——backdrop-filter 让宿主成为 fixed 的包含块，菜单会跟着内容滚、
// 被宿主的 overflow 裁掉右半边（用户截图）。这里给菜单单独建一个挂在 documentElement
// 上的 shadow 宿主（零尺寸、无 filter / transform，fixed 回到视口），样式表从弹窗
// shadow root 克隆过来。嵌套子层的 shadow 宿主铺满自己的 iframe，同样适用。
function __fushiAudioMenuMount() {
    const root = window.__fushiRoot;
    if (!root || !root.host || typeof document.createElement !== 'function') return document.body;
    // 全屏时顶层是 fullscreenElement，挂在它外面的节点画在全屏层下面看不见（菜单却已记了
    // 模态层、拿走焦点，Esc 关不掉查词窗）——与弹窗本体同一挂载点，已建的宿主随全屏状态迁移。
    const parent = document.fullscreenElement || document.documentElement || document.body;
    let host = typeof document.getElementById === 'function'
        ? document.getElementById('fushi-audio-menu-host') : null;
    if (host && host.shadowRoot && host.parentNode !== parent) parent.appendChild(host);
    if (!host || !host.shadowRoot) {
        host = document.createElement('div');
        host.id = 'fushi-audio-menu-host';
        // 菜单宿主挂在弹窗宿主之外（与 fushiHost 平级），但属于同一个查词会话：扩展 content.js 的
        // 外部点击 / 悬停离开判据只认 data-fushi-session-host（fWIaHFV1qD）。没有这个标记，右键
        // 音频菜单里点选项会被当成点在弹窗外，整窗关掉、点击被吞、不播放。
        if (typeof host.setAttribute === 'function') host.setAttribute('data-fushi-session-host', '');
        host.style.cssText = 'position:fixed;top:0;left:0;width:0;height:0;z-index:2147483647;';
        const shadow = host.attachShadow({ mode: 'open' });
        for (const node of Array.from(root.children || [])) {
            const tag = (node.tagName || '').toLowerCase();
            if (tag === 'style' || (tag === 'link' && node.rel === 'stylesheet')) {
                shadow.appendChild(node.cloneNode(true));
            }
        }
        parent.appendChild(host);
    }
    return host.shadowRoot;
}

function audioMenuItems(menu) {
    return Array.from(menu.querySelectorAll('.fushi-audio-menu-item:not([aria-disabled="true"])'));
}

function onAudioMenuKeyDown(e) {
    const state = __fushiAudioMenu;
    if (!state) return;
    const items = audioMenuItems(state.menu);
    const menuRoot = typeof state.menu.getRootNode === 'function' ? state.menu.getRootNode() : null;
    const active = (menuRoot && menuRoot.activeElement) || document.activeElement;
    const index = items.indexOf(active && active.closest
        ? active.closest('.fushi-audio-menu-item') : null);
    const focusAt = (i) => {
        if (!items.length) return;
        const next = items[(i + items.length) % items.length];
        try { next.focus({ preventScroll: false }); } catch (_) { /* no-op */ }
    };
    switch (e.key) {
        case 'ArrowDown':
            focusAt(index < 0 ? 0 : index + 1);
            break;
        case 'ArrowUp':
            focusAt(index < 0 ? items.length - 1 : index - 1);
            break;
        case 'Home':
            focusAt(0);
            break;
        case 'End':
            focusAt(items.length - 1);
            break;
        case 'Escape':
        case 'Esc':
            closeAudioSourceMenu(true);
            break;
        case 'Tab':
            closeAudioSourceMenu(true);
            break;
        case 'Enter':
        case ' ':
            if (index >= 0) items[index].click();
            break;
        default:
            return;
    }
    e.preventDefault();
    e.stopPropagation();
}

// 菜单项文案：主标签 = 实际音频源名，副标签 = 来自哪个已配置的源。列表型远端源
// （Yomitan 本地音频服务器那类，一个 URL 回 NHK16 / SMK8 / Forvo (说话人) / JPod101 多条）
// 的 `name` 是用户给这条配置起的名字（例如「Anki」），`variant` 才是具体音频源——
// 旧实现拿 name 当主标签，于是每项都显示成「Anki」、真正的源名挤在第二行被截断。
function audioMenuItemLabel(choice, reading, showSource) {
    // 音频源服务器回的名字可能是没填参的格式串（实测「TAAS %s」）：占位符一律剥掉，
    // 剥完为空就退回配置名 / URL 域名 / 读音，绝不把 %s 摆给用户看。
    const clean = (v) => String(v || '')
        .replace(/%(\d+\$)?[sdif@]/g, '')
        .replace(/\{\s*\w*\s*\}/g, '')
        .replace(/[(（[【]\s*[)）\]】]/g, '')
        .replace(/\s+/g, ' ')
        .replace(/^[\s\-–—:：·•|,，(（]+|[\s\-–—:：·•|,，(（]+$/g, '')
        .trim();
    const name = clean(choice && choice.name);
    const variant = clean(choice && choice.variant);
    let host = '';
    try {
        const u = choice && choice.url;
        if (typeof u === 'string' && /^https?:/i.test(u)) host = new URL(u).hostname;
    } catch (_) { /* 非法 URL：不给域名 */ }
    if (variant) {
        const secondary = showSource !== false && name && name !== variant ? name : '';
        return { primary: variant, secondary };
    }
    return { primary: name || host || String(reading || ''), secondary: '' };
}

// 副标签（来自哪个已配置的源）只在有信息量时显示：菜单里出现了不止一个配置源。
// 全部来自同一个源（常见：只配了一个 Yomitan 本地音频服务器，每项都是「Anki」）时
// 那一行纯属噪音，各项收成单行。
function audioMenuShowsSource(choices) {
    const names = new Set();
    for (const c of choices || []) {
        if (c && String(c.variant || '').trim()) names.add(String(c.name || '').trim());
    }
    return names.size > 1;
}

// 重新打开菜单时列表是新拉的、令牌 URL 已换：按身份认，没有身份（旧宿主）才比 URL。
function isSameAudioChoice(a, b) {
    if (!a || !b) return false;
    if (a.sourceIndex === undefined || b.sourceIndex === undefined) return a.url === b.url;
    return ['sourceIndex', 'variant', 'variantIndex']
        .every((k) => String(a[k] ?? '') === String(b[k] ?? ''));
}

function renderAudioSourceMenuItems(menu, button, choices, request) {
    const selections = selectedWordAudio;
    const selectionKey = audioCacheKey(request);
    const selected = selections.get(selectionKey);
    menu.removeAttribute('aria-busy');
    menu.textContent = '';
    if (!choices.length) {
        const empty = uiText(el('div', {
            className: 'fushi-audio-menu-item',
            role: 'menuitem',
            tabIndex: -1,
            textContent: window.i18nNoAudioAvailable || '暂无发音',
        }));
        empty.setAttribute('aria-disabled', 'true');
        menu.appendChild(empty);
        return;
    }
    const showSource = audioMenuShowsSource(choices);
    choices.forEach((choice, i) => {
        const item = el('button', {
            className: 'fushi-audio-menu-item',
            role: 'menuitemradio',
            tabIndex: -1,
            type: 'button',
        });
        item.dataset.audioIndex = String(i);
        item.setAttribute('aria-checked', String(isSameAudioChoice(selected, choice)));
        const label = audioMenuItemLabel(choice, request.reading, showSource);
        item.title = label.secondary ? label.primary + ' — ' + label.secondary : label.primary;
        item.appendChild(el('span', {
            className: 'fushi-audio-menu-name',
            textContent: label.primary,
        }));
        if (label.secondary) {
            item.appendChild(el('span', {
                className: 'fushi-audio-menu-variant',
                textContent: label.secondary,
            }));
        }
        item.addEventListener('click', async (e) => {
            e.preventDefault();
            e.stopPropagation();
            selections.set(selectionKey, choice);
            closeAudioSourceMenu(true);
            if (!await playWordAudio(choice.url)) showAudioError(button);
        });
        menu.appendChild(item);
    });
}

async function openAudioSourceMenu(button, request, options) {
    if (!button || !button.isConnected) return;
    closeAudioSourceMenu(false);
    __fushiHideButtonTip();
    const generation = ++__fushiAudioMenuGeneration;
    const menuId = 'fushi-audio-menu-' + generation;
    if (!button.id) button.id = 'fushi-audio-button-' + generation;
    const menu = el('div', {
        className: 'fushi-audio-menu',
        role: 'menu',
        id: menuId,
        tabIndex: -1,
    });
    menu.setAttribute('aria-labelledby', button.id);
    menu.setAttribute('aria-busy', 'true');
    const loading = el('div', { className: 'fushi-audio-menu-loading' },
        [el('span'), el('span'), el('span')]);
    menu.appendChild(loading);
    menu.addEventListener('keydown', onAudioMenuKeyDown);
    // 菜单内的指针事件不外溢：不触发文档 click 的 tapOutside / 选词。
    menu.addEventListener('click', (e) => e.stopPropagation());
    menu.addEventListener('contextmenu', (e) => { e.preventDefault(); e.stopPropagation(); });
    applyAudioMenuTheme(menu);
    try {
        if (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
            menu.classList.add('no-motion');
        }
    } catch (_) { /* no-op */ }
    __fushiAudioMenuMount().appendChild(menu);
    const onDocPointerDown = (e) => {
        const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
        if (path.includes(menu) || path.includes(button) || menu.contains(e.target)) return;
        closeAudioSourceMenu(false);
    };
    document.addEventListener('pointerdown', onDocPointerDown, true);
    // 内容滚动 / 窗口变化：按钮已经挪走，菜单不再贴着它——直接关（菜单自身内部滚动除外）。
    const onViewportChange = (e) => {
        if (e && e.type === 'scroll' && e.target && (e.target === menu ||
            (typeof menu.contains === 'function' && menu.contains(e.target)))) return;
        closeAudioSourceMenu(false);
    };
    window.addEventListener('scroll', onViewportChange, true);
    window.addEventListener('resize', onViewportChange);
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    __fushiAudioMenu = { menu, button, modal: true, onDocPointerDown, onViewportChange, generation };
    window.__fushiAudioMenuOpen = true;
    button.setAttribute('aria-expanded', 'true');
    button.setAttribute('aria-controls', menuId);
    positionAudioSourceMenu(menu, button);
    requestAnimationFrame(() => menu.classList.add('visible'));
    try { menu.focus({ preventScroll: true }); } catch (_) { /* no-op */ }

    const choices = await fetchAudioSourceChoices(request);
    if (!__fushiAudioMenu || __fushiAudioMenu.generation !== generation) return;
    renderAudioSourceMenuItems(menu, button, choices, request);
    positionAudioSourceMenu(menu, button);
    const items = audioMenuItems(menu);
    if (items.length && (options && options.focusFirst)) {
        try { items[0].focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    } else {
        try { menu.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    }
}

// 收藏词的释义快照（纯文本）：按词典分段「【词典名】释义」，跳过隐藏词典与重定向
// 条目（与制卡 constructGlossaryHtml 同一过滤口径）。收藏夹只做展示用，故取纯文本
// 并截断——完整 HTML 释义在批量制卡时由 Dart 侧重新查词生成，不靠这份快照。
const FAVORITE_GLOSSARY_MAX_CHARS = 2000;
function favoriteGlossaryText(entryIndex) {
    const entry = window.lookupEntries?.[entryIndex];
    if (!entry || !Array.isArray(entry.glossaries)) return '';
    const sections = [];
    let lastDict = null;
    let current = [];
    const flush = () => {
        if (lastDict !== null && current.length) {
            sections.push(`【${lastDict}】${current.join('; ')}`);
        }
        current = [];
    };
    for (const g of entry.glossaries) {
        if (isRedirectGlossary(g)) continue;
        if (g.dictionary !== lastDict) {
            flush();
            lastDict = g.dictionary;
        }
        const tempDiv = document.createElement('div');
        try {
            const content = typeof g.content === 'string' ? JSON.parse(g.content) : g.content;
            renderStructuredContent(tempDiv, content, dictionaryLanguageOf(g.dictionary), g.dictionary, true);
        } catch {
            renderStructuredContent(tempDiv, g.content, dictionaryLanguageOf(g.dictionary), g.dictionary, true);
        }
        const text = (tempDiv.textContent || '').replace(/\s+/g, ' ').trim();
        if (text) current.push(text);
    }
    flush();
    const joined = sections.join('\n');
    return joined.length > FAVORITE_GLOSSARY_MAX_CHARS
        ? `${joined.slice(0, FAVORITE_GLOSSARY_MAX_CHARS)}…`
        : joined;
}

// 收藏按钮（☆/★）：切换收藏当前词条。书内阅读与视频共用同一套弹窗，故两表面
// 都获得此按钮；落库/计入统计的来源由 Dart 侧 dictionarySourceType 决定。
// 带上释义快照：此前只传 {expression, reading}，收藏夹里的词只剩词形。原句与
// 定位锚点由宿主（阅读器 / 视频页）在 Dart 侧补，JS 不知道当前句。
function createFavoriteButton(expression, reading, entryIndex) {
    const button = el('button', {
        className: 'inline-action-button favorite-button',
        onclick: async () => {
            if (!fushiHasBridge('favoriteEntry')) return;
            invalidateEntryStateCheck(button);
            button.disabled = true;
            try {
                let glossary = '';
                try {
                    glossary = favoriteGlossaryText(entryIndex);
                } catch (e) {
                    // 释义快照只是展示用，渲染失败不能挡住收藏本身。
                    console.error('favorite button: glossary snapshot failed', e);
                }
                const nowFav = await __fushiPopupBridge.callHandler(
                    'favoriteEntry', { expression, reading, glossary });
                setButtonIcon(button, nowFav ? 'favorited' : 'favorite');
                button.classList.toggle('favorited', !!nowFav);
            } catch (e) {
                // 收藏失败不能让按钮卡死，恢复可点状态并记日志。
                console.error('favorite button: favoriteEntry failed', e);
            } finally {
                button.disabled = false;
            }
        }
    });
    setButtonIcon(button, 'favorite');
    if (!fushiHasBridge('favoriteCheck')) return button;
    // 初始状态：接近可见时查询是否已收藏，避免不可见词条挤占首屏渲染。
    scheduleEntryStateCheck(
        button,
        `favorite\u0000${mineEntryKey(expression, reading)}`,
        () => __fushiPopupBridge.callHandler(
            'favoriteCheck', { expression, reading }),
        (isFav) => {
            setButtonIcon(button, isFav ? 'favorited' : 'favorite');
            button.classList.toggle('favorited', !!isFav);
        },
    );
    return button;
}

// design-2026-08 讨论区反馈: the old kanji-breakdown chip row repeated every kanji of the
// headword on its own line just to make it clickable. The chips are gone;
// instead each kanji INSIDE the headword is its own tap target (dotted
// underline affordance, popup.css .kanji-inline). This is a post-pass over an
// already-built subtree (called from the tail of postProcessRuby, so every
// render path that fixes ruby also gets inline kanji): it only splits TEXT
// nodes under .expression, skipping the reading machinery (rt / rp / .ruby-rt /
// .ruby-reserve) — the per-base .ruby-unit anchor + em reserve geometry
// (BUG-722/733/850/1487) is untouched, and each kanji stays a live text node
// (one span deeper) so ruby lookup selection (BUG-110/123/125/129) keeps
// working. Idempotent like postProcessRuby itself (BUG-1098): text already
// inside a .kanji-inline is rejected by the walker filter.
function wrapExpressionInlineKanji(container) {
    const roots = container.classList?.contains('expression')
        ? [container]
        : container.querySelectorAll('.expression');
    roots.forEach(root => {
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
            acceptNode(node) {
                const p = node.parentElement;
                if (!node.textContent || !p) return NodeFilter.FILTER_REJECT;
                if (p.closest('rt, rp, .ruby-rt, .ruby-reserve, .expr-char')) {
                    return NodeFilter.FILTER_REJECT;
                }
                return NodeFilter.FILTER_ACCEPT;
            }
        });
        const textNodes = [];
        while (walker.nextNode()) textNodes.push(walker.currentNode);
        // 过滤器已排掉读音与孪生体，剩下的可见基字按文档序拼起来就是 expression
        // 本身，所以这个累加偏移与 expression 的 UTF-16 下标同域。点击处理器还会
        // 拿「本格字面 == expression 该位置的字符」再自校验一次：ruby 结构哪天让
        // 基字序与 expression 错位，也只是退回整词，不会去查一段错位的串。
        let offset = 0;
        for (const node of textNodes) {
            const frag = document.createDocumentFragment();
            for (const ch of segmentExpressionText(node.textContent)) {
                const span = document.createElement('span');
                span.className = isSingleInlineKanji(ch)
                    ? 'expr-char kanji-inline'
                    : 'expr-char';
                span.setAttribute('data-char-index', String(offset));
                span.textContent = ch;
                frag.appendChild(span);
                offset += ch.length;
            }
            node.replaceWith(frag);
        }
    });
}

// Contiguous complex-shaping runs (Arabic excluding punctuation U+060C/061B/061F,
// Devanagari excluding danda U+0964/0965, other Brahmic/Indic, Tibetan, Thai,
// Myanmar, Khmer U+1780..17FF excluding punctuation U+17D4..17DA, Vedic &
// Devanagari Extended) stay inside a single `.expr-char` span so CoreText /
// HarfBuzz / DirectWrite shape conjuncts and matras natively and keep the
// shirorekha bar unbroken; splitting code points into separate spans turns
// matras/halants into dotted circles (◌). Other scripts keep combining marks
// and backward-attaching ZWNJ (U+200C) or ZWJ-joined sequences intact while
// preserving per-character CJK cells. Kept below `wrapExpressionInlineKanji` so
// test slices anchored at `function wrapExpressionInlineKanji(container) {`
// include these helpers.
const EXPRESSION_SHAPING_TOKEN_RE =
    /[\u0600-\u060B\u060D-\u061A\u061C-\u061E\u0620-\u06FF\u0750-\u077F\u08A0-\u08FF\u0900-\u0963\u0966-\u109F\u1780-\u17D3\u17DB-\u17FF\u1CD0-\u1CFF\uA8E0-\uA8FF][\u0600-\u060B\u060D-\u061A\u061C-\u061E\u0620-\u06FF\u0750-\u077F\u08A0-\u08FF\u0900-\u0963\u0966-\u109F\u1780-\u17D3\u17DB-\u17FF\u1CD0-\u1CFF\uA8E0-\uA8FF\u200C\u200D\p{M}]*|[\s\S](?:\p{M}|\u200C|\u200D[\s\S])+/gu;
const INLINE_KANJI_VS_RE = /^(?:[\uFE00-\uFE0F]|[\u{E0100}-\u{E01EF}])+$/u;

function isSingleInlineKanji(token) {
    if (!token) return false;
    const first = token.codePointAt(0);
    const firstLen = first > 0xFFFF ? 2 : 1;
    if (!KANJI_PATTERN.test(token.slice(0, firstLen))) return false;
    return token.length === firstLen || INLINE_KANJI_VS_RE.test(token.slice(firstLen));
}

function segmentExpressionText(text) {
    const out = [];
    if (!text) return out;
    EXPRESSION_SHAPING_TOKEN_RE.lastIndex = 0;
    let last = 0;
    let match;
    while ((match = EXPRESSION_SHAPING_TOKEN_RE.exec(text)) !== null) {
        if (match.index > last) {
            for (const ch of text.slice(last, match.index)) out.push(ch);
        }
        out.push(match[0]);
        last = match.index + match[0].length;
    }
    if (last < text.length) {
        for (const ch of text.slice(last)) out.push(ch);
    }
    return out;
}

// 词头上的一次点击落在哪个字格上、该查什么。
//
// - 汉字格（.kanji-inline）：查这个字本身。单字查询才带汉字卡（Dart 侧
//   queryKanjiForTerm 只对单字生效），design-2026-08 的「点词头汉字看单字」入口
//   照旧。
// - 其余字格（假名 / 拉丁 …）：查**从这个字到词尾**的那一段。用户 2026-09-10
//   反馈：点「置かない」的 か 要能出「かない」，而不是把整个词头原样再搜一遍
//   ——那是一次空转查询，点了等于没点。
// - 落在读音(rt)、孪生体或字与字之间的空隙：返回 null，调用方退回整词（旧行为）。
function resolveExpressionTapTarget(expression, target) {
    const cell = target instanceof Element ? target.closest('.expr-char') : null;
    if (!cell) return null;
    const ch = cell.textContent || '';
    if (cell.classList.contains('kanji-inline')) {
        return { term: ch, anchorEl: cell };
    }
    const index = Number(cell.getAttribute('data-char-index'));
    if (!Number.isInteger(index) || index < 0 || index >= expression.length) {
        return null;
    }
    if (!expression.startsWith(ch, index)) return null;
    return { term: expression.slice(index), anchorEl: cell };
}

function createEntryHeader(entry, idx) {
    const { expression, reading, matched, frequencies, pitches, rules } = entry;
    const header = el('div', { className: 'entry-header' });
    
    const expressionSpan = el('span', { className: 'expression' });
    // 词头语言：由 Dart 按「当前查词来源」注入（正在读的书/视频/游戏的内容语言，
    // 否则全局默认）。标上 lang 之后，popup.css 里既有的 :lang() 规则自动接管词头
    // 与振假名的字体——不需要再为词头单开一条 CSS。
    //
    // 词头与释义分属两条独立的语言轴：词头是**被查的那个词**（语言由用户在读什么
    // 决定），释义跟**这本词典**（语言由词典自己声明）。日中词典里两者本来就不同。
    if (window.__fushiLookupLanguage) {
        expressionSpan.setAttribute('lang', window.__fushiLookupLanguage);
    }
    // 词头不叠振假名：读音写在第二行（带音调线），滚动后跟在词头后面。
    expressionSpan.textContent = expression;
    expressionSpan.style.cursor = 'pointer';
    expressionSpan.addEventListener('click', (e) => {
        e.preventDefault();
        e.stopPropagation();
        // 拖选词头文字的收尾 click 不是「点词头」：放过它，选区留给复制。
        if (__fushiClickEndsTextSelection(e)) return;
        // 词头的每个字都是自己的点击目标（wrapExpressionInlineKanji 逐字包格）：
        // 汉字格查该字（汉字卡入口，design-2026-08 讨论区反馈），其余字格查「从该
        // 字到词尾」的那一段（用户 2026-09-10 反馈）。onLinkClick 通道与锚点矩形
        // 语义与被删掉的 kanji-breakdown chip 时代一致。落空（读音/空隙）才退回
        // 整词再查一遍。
        const hit = resolveExpressionTapTarget(expression, e.target);
        const anchorEl = hit ? hit.anchorEl : expressionSpan;
        const term = hit ? hit.term : expression;
        const rect = anchorEl.getBoundingClientRect();
        __fushiPopupBridge.callHandler('onLinkClick', term, {
            x: rect.left,
            y: rect.top,
            width: rect.width,
            height: rect.height
        });
    });
    // 词头不折行，超长横向滚动；吸住之后读音（.entry-head-reading）跟在它后面。
    const headerMain = el('div', { className: 'entry-header-main' });
    const expressionScroll = el('div', { className: 'expression-scroll' });
    expressionScroll.appendChild(expressionSpan);
    headerMain.appendChild(expressionScroll);
    if (reading && reading !== expression) {
        const headReading = el('span', { className: 'entry-head-reading', textContent: reading });
        if (window.__fushiLookupLanguage) headReading.setAttribute('lang', window.__fushiLookupLanguage);
        headerMain.appendChild(headReading);
    }
    header.appendChild(headerMain);

    // 按钮先按槽位登记，末尾由 fushiAssembleEntryHead 按用户排布（常驻 / 更多 / 隐藏）挂上。
    // 槽位名与 Dart PopupHeaderButton.wire 一致。
    const headerSlots = [];
    let audioButton = null;
    const addHeaderSlot = (slot, ...nodes) => { headerSlots.push({ slot, nodes }); };

    // 「制卡」功能模块（Dart 侧 ModuleId.cardCreation）关掉时，词条头上的「+」制卡
    // 按钮与跟它同源的「在 Anki 中打开」↗ 按钮**整颗不渲染**：模块关掉的语义是「该
    // 模块的全部入口消失」，不是「按钮还在、点了没反应」。
    //
    // 判据写成 `!== false` 而不是真值判断：宿主没注入过这个 flag（浏览器扩展 content
    // 侧、node 单测）时是 undefined → 照旧渲染，零回归。形态与既有的
    // window.sentenceDraftEnabled / window.sentenceContextPreviewEnabled 一致——由宿主
    // 声明能力，JS 侧只读不猜。注入点见 popup_settings_injection.dart（in-app 弹窗与
    // app 外全局查词窗共用同一段 head，故两类表面同时生效）。
    const miningEnabled = window.__fushiMiningEnabled !== false && fushiHasBridge('mineEntry');
    
    if (window.audioSources?.length && fushiHasBridge('resolveWordAudio')) {
        audioButton = createAudioButton(entry, idx);
    }

    if (fushiHasBridge('favoriteEntry')) {
        addHeaderSlot('favorite', createFavoriteButton(expression, reading, idx));
    }

    // Fushi 复习词状态（复习模块关着时为 null，既不渲染也不发桥调用）。
    const srsBadge = createSrsStatusBadge(expression, reading);
    if (srsBadge) {
        addHeaderSlot('srs', srsBadge);
    }

    // BUG-185 (TODO-084/087): the mine button's "已制卡 ✓ / 可制卡 +" state is
    // DETECTED AT LOOKUP TIME and reflects Anki's REAL card existence.
    //
    // PRIMARY MECHANISM — detection at lookup time:
    //   When the popup renders this word (createEntryHeader runs as part of
    //   renderPopup, which rebuilds the DOM on every lookup), the initial
    //   `duplicateCheck` below queries Anki live (AnkiConnect findNotes /
    //   AnkiDroid findDuplicateNotes — both already real-time) and sets a real
    //   `data-mined` state: card in Anki → 已制卡 ✓; card absent → 可制卡 +.
    //   `data-mined` is the source of truth for what a click does, so the ✓ is
    //   NOT decorative — it means "Anki has this card right now".
    //
    //   TODO-084 (re-look-up the word after deleting its card in Anki) is
    //   satisfied for free: a fresh lookup re-renders → re-runs this detection →
    //   card is gone → 可制卡 → can re-mine.
    //
    // EDGE-CASE FALLBACK — same popup, card deleted in Anki WITHOUT re-looking
    //   up (TODO-087): a click on the 已制卡 ✓ button re-verifies against Anki
    //   first; if the card is genuinely gone it re-mines, if it still exists
    //   (dupes off) it just refreshes ✓ and adds nothing. This is a safety net
    //   for stale state, not the primary path.
    //
    // TODO-270 D — THIRD STATE "latest editable": the single most-recently-mined
    //   word (whose backend returned a real note id, AnkiConnect only) shows a
    //   GREEN ✓ with an undo glyph (✓⤺) instead of an ordinary ✓. Clicking it
    //   OVERWRITES that card (updateEntry → repo.updateMinedNote) so a mistake on
    //   the last card is fixed in place — no delete-then-recreate. Mining another
    //   word, or re-querying, supersedes it back to an ordinary ✓ (only the most
    //   recent card stays editable). AnkiDroid returns no id → never green ✓⤺.
    // TODO-1360：「在 Anki 中打开卡片」按钮——仅当该词已制卡（data-mined）时显示。点击
    // 让宿主据 expression/reading 反查 Anki 全部命中卡并直接跳转打开（单卡直开 / 多卡弹
    // 选择 / 无卡提示）。与制卡 ✓ 解耦：✓ 仍走覆写·新增·查看的操作单，本按钮只做「查找并
    // 在 Anki 中打开」这一件事。初始隐藏，由 setMineState 据真实制卡态切换可见性。
    const openAnkiButton = el('button', {
        className: 'inline-action-button open-anki-button open-anki-hidden',
        onclick: async () => {
            // 单飞守卫：跳转是异步（反查 + 打开 Anki），避免连点重复触发。始终在
            // finally 释放，绝不永久禁用（与 mineButton 单飞同源）。
            if (openAnkiButton.dataset.busy === '1') return;
            openAnkiButton.dataset.busy = '1';
            openAnkiButton.disabled = true;
            try {
                // BUG-2051：不再按宿主能力分流——↗ 在 app 内外走同一根桥、同一条判据。
                // 结果提示画在按钮旁边（app 外没有 Flutter toast），见 openWordInAnki。
                await openWordInAnki(openAnkiButton, expression, reading);
            } finally {
                openAnkiButton.dataset.busy = '';
                openAnkiButton.disabled = false;
            }
        }
    });
    setButtonIcon(openAnkiButton, 'openInAnki');
    // 制卡目标 = Fushi 复习（宿主注入 __fushiSrsMiningTarget）时，↗ 走的是
    // SrsMiningAnkiRepository.openWordInAnki → 复习笔记编辑页，与上面复习状态标记
    // （「新卡」/「复习中 · 3天后」）点开的是同一张笔记：两颗按钮去同一个地方，只留
    // 带状态配色 / 提示的那颗（它同样画 ↗ 图标，见 applySrsStatusBadge）。制卡目标 = Anki 时两者去处不同（Anki / Fushi 复习），照旧都在。
    //
    // 用户 10-29「制完卡跳转没了」：旧实现在渲染时就静态认定「徽标接管 ↗」而不画这颗按钮，
    // 可徽标要 srsTermStatus 回非空才显示——回 null（状态还没取回 / 读音对不上 / 卡在别处）
    // 时已制卡条目就一个跳转入口都没有。现在两颗都在 DOM 里，徽标可见时由 CSS 兄弟选择器
    // 藏掉 ↗（见 popup.css `.open-anki-srs-owned`），徽标不可见时 ↗ 兜底。
    // 一颗制卡按钮（拍板台 b1JDe8McbS）：[scheme] 为 null = 一键「+」（当前制卡设置）；否则是
    // 「+假名」这类制卡方案按钮 {slot, label, overrides}。每颗按钮各有自己的制卡态（✓ / 最新可改 /
    // 已加入队列 / 重试凭据）、各按自己的方案查重与反查同词卡（duplicateCheck / findMinedMatches 带
    // overrides，宿主走 isDuplicateFor / findMatchingNotesFor），所以「+」已制卡不会让「+假名」也画 ✓，
    // 「+」那张还在后台写入也不挡「+假名」另起一张。快捷键 / 高级制卡回点 / 宿主刷新入口找的
    // `.mine-button` 只有一键「+」带，方案按钮挂 `.mine-scheme-button`。
    // 词条在 :scope > .entry 里的稳定 DOM 序：与确认制卡回点的 fushiPopupMineEntryByIndex 同一套索引。
    const entryDomIndexOf = (button) => {
        const entryEl = button.closest('.entry');
        if (!entryEl || !entryEl.parentNode) return 0;
        const siblings = entryEl.parentNode.querySelectorAll(':scope > .entry');
        return Math.max(0, Array.prototype.indexOf.call(siblings, entryEl));
    };
    // 打开宿主的「高级制卡」对话框。slot = 从哪颗制卡按钮进来，确认时回点同一颗。
    //
    // BUG-1326：参数必须原样传**对象**（与本文件其余 callHandler 一致）。曾经独一份地
    // JSON.stringify 过，宿主 handler 只认 Map，于是 entryIndex 恒退化成 0、matched 恒为空——
    // 「确认制卡」永远去点第一个词条的按钮。
    // entryIndex / matched / expression / reading 是词条身份（app 外覆盖窗转交主窗时按它们找回
    // 同一词条，reading 必须是原值）；wordAudio 是对话框单词音频分区的请求，同样只由
    // wordAudioRequestOf 构造（BUG-5946），选过发音时带上它的身份。
    const openAdvancedMiningDialog = (button, slot) => {
        const wordAudio = wordAudioRequestOf(entry);
        __fushiPopupBridge.callHandler(
            'openAdvancedMining',
            { entryIndex: entryDomIndexOf(button), matched: matched, expression: expression, reading: reading || '', wordAudio: wordAudioRequestWithChoice(wordAudio, selectedWordAudio.get(audioCacheKey(wordAudio))), slot: slot });
    };
    const buildMineButton = (scheme) => {
        const slot = scheme ? scheme.slot : 'mine';
        const schemeOverrides = scheme && scheme.overrides && typeof scheme.overrides === 'object'
            ? scheme.overrides
            : null;
        const dupArgs = schemeOverrides
            ? { expression, reading, overrides: schemeOverrides }
            : { expression, reading };
        const details = scheme ? scheme.details : null;
        // 方案按钮的提示：名字 + 分行写它做什么（与设置里按钮列表的说明同一份数据）。
        const idleTip = () => (scheme ? scheme.label : fushiMineShortcutHint());
        const tipDetails = () => {
            const deck = __fushiSchemeDeck(scheme);
            return {
                title: scheme.label,
                rows: [
                    { label: details.deckLabel || '', value: deck.value, note: deck.note, deck: true },
                    ...(Array.isArray(details.rows) ? details.rows : []),
                ],
            };
        };
        let queuedLocally = false;
        // 本按钮那次后台写卡的凭据（宿主 queued 回包的 queuedToken），结局推来时凭它认领。
        let queuedToken = null;
        // 后台写卡失败、宿主还留着那张卡做好的画面与句音（结局带 retryable）时记着它的
        // token：下一次点 + 不重新制卡（那会重抓已经换掉的游戏画面），而是请宿主原样重写。
        let retryToken = null;
        const hostOwnsQueue = () => typeof window.fushiIsEntryQueued === 'function';
        const isEntryQueued = () => hostOwnsQueue()
            ? window.fushiIsEntryQueued({ expression, reading }) === true
            : queuedLocally;
        const setMineState = (isMined) => {
            // BUG-3492：Anki 里已经有这张卡 = 后台那次制卡已经落地，本弹窗记的「已加入」
            // 标记就此作废（宿主落地后推来的刷新、点击时的回问都经这里）。
            if (isMined) {
                queuedLocally = false;
                retryToken = null;
            }
            // 本按钮的制卡态至少有过一次真值（lookup-time 探测，或点按钮后的回问）。
            // 「范围未知」的宿主刷新只重问这类按钮，见 refreshRenderedMineStates。
            mineButton.__fushiMineStateKnown = true;
            const queued = isEntryQueued();
            mineButton.dataset.queued = queued ? '1' : '';
            mineButton.__fushiTipDetails = !queued && !isMined && details ? tipDetails : null;
            // 已制卡的 ✓ 提示「管理」手势（右键 / 长按）在哪——单击在「允许重复」开着时会直接新增。
            // BUG-842 / 反馈 3UHYaFPP8g：走 DOM 自绘提示，不用原生 title——离屏 WebView2 上
            // 原生提示按未拉伸坐标定位，会飘到上一个词条上方。
            setInlineButtonTip(mineButton, queued
                ? (window.i18nMineQueued || '已加入制卡队列')
                : (isMined
                    ? minedManageHint()
                    : idleTip()));
            mineButton.classList.toggle('queued', queued);
            // Single source of truth for the button's lookup-time-detected state.
            // The optional second flag is the "latest editable" sub-state; it is only
            // meaningful when the word is the current latest-mined card.
            const latest = isMined && isLatestEditable(expression, reading, slot);
            mineButton.dataset.mined = isMined ? '1' : '';
            if (!scheme) __fushiMarkMineMenu(mineButton);
            mineButton.dataset.latest = latest ? '1' : '';
            // TODO-1325 还原：应用户要求，制卡按钮回到 ✓✓↩ 文本标记（+ 可制卡 /
            // ✓ 已制卡 / ✓↩ 最新可改），不再走 SVG 图标（audio/favorite 等其余按钮保留 SVG）。
            // TODO-1338：给 ↩ 追加 VS15(U+FE0E) 强制「文本呈现」，杜绝系统把 U+21A9 走彩色
            // emoji 回退变乱码（字体隔离在 popup.css .mine-button 单色符号栈里，此处是双保险）。
            mineButton.dataset.mineGlyph = isMined ? (latest ? 'latest' : 'mined') : (queued ? 'mined' : 'add');
            __fushiPaintMineGlyph(mineButton);
            if (isMined || queued) {
                mineButton.classList.add('duplicate');
            } else {
                mineButton.classList.remove('duplicate');
            }
            if (latest) {
                mineButton.classList.add('latest');
            } else {
                mineButton.classList.remove('latest');
            }
            // TODO-1360：「在 Anki 中打开卡片」按钮的可见性跟随真实制卡态——已制卡（✓）时
            // 显示、可制卡（+）时隐藏。与 mineButton 同源于 data-mined，绝不装饰。
            if (!scheme && openAnkiButton) {
                openAnkiButton.classList.toggle('open-anki-hidden', !isMined);
                __fushiScheduleHeadLayout(openAnkiButton);
            }
        };
        // BUG-932/1895：挂 `inline-action-button` 基类是**有意的**，与上面 TODO-1325
        // 「不再走 SVG 图标」不矛盾：基类只给**布局**（inline-flex 居中 + pointer
        // 光标 + hover/active/disabled 三态），它自己既没有 padding 也没有 font-size，
        // 而它的 SVG 尺寸规则是 `.inline-action-button > svg`（本按钮只有文本子节点，
        // 永远不命中）。字形尺寸/内边距/单色符号字体栈全由 `.mine-button` 自己定
        // （字体栈还带 !important）。去掉基类反而会丢掉同排居中与手形光标——
        // 见 popup.css 那段 BUG-932/1895 注释与守卫 popup_cards_nav_icon_guard #8。
        const mineButton = el('button', {
            className: 'inline-action-button mine-button',
            textContent: '+',
            // Pointer-down runs before the button takes focus / the bubbling document
            // click handler clears the native selection. Keep this unified mouse,
            // pen, and touch path so selecting definition text can populate the
            // card's popupSelectionText on desktop as well as mobile.
            onpointerdown: () => {
                snapshotSelection();
            },
            // Older embedded WebViews without Pointer Events keep the existing
            // touch fallback. Duplicate snapshots are harmless and preserve the
            // exact selected text until onclick builds the mining payload.
            ontouchstart: () => {
                snapshotSelection();
            },
            onclick: async () => {
                // 本次请求的覆盖项（「调整句子音频」面板确认的起止偏移）：只有
                // fushiPopupMineEntryByIndex(idx, overrides) 在调本处理器前一刻置一次性的
                // __fushiMiningOverridesOnce；与 openChooser 同一纪律，第一个 await 之前先读后清，
                // 之后只沿下面每一条组包路径显式传下去，不再经任何页面全局（HBK-AUDIT-211）。
                // 制卡方案按钮（拍板台 b1JDe8McbS）的覆盖项与一次性覆盖项合并：方案定「这是
                // 哪种卡」，一次性覆盖项只调这一笔的音频 / 画面。
                const onceOverrides = mineButton.__fushiMiningOverridesOnce || null;
                mineButton.__fushiMiningOverridesOnce = null;
                const miningOverrides = schemeOverrides
                    ? Object.assign({}, schemeOverrides, onceOverrides || {})
                    : onceOverrides;
                // openChooser：false = 单击；true = 「管理」手势（右键 / 长按 / 菜单键，只对已制卡的
                // ✓ 生效，见 bindMinedCardManageTriggers，它置一次性的 __fushiOpenChooserOnce 再调
                // 本处理器）——永远弹覆写 / 新增 / 查看的选择单，不走「最新可改」原地覆写，也不因
                // 「允许重复」直接新增（PR #2980 审查：开了允许重复，覆写指定旧卡 / 查看这两个入口
                // 不能跟着消失）。先读后清：无论下面哪条早退，这个意图都只作用于这一次。
                const openChooser = mineButton.__fushiOpenChooserOnce === true;
                mineButton.__fushiOpenChooserOnce = false;
                // 「点按先打开高级制卡」的方案按钮（反馈 riEwJuzcZl）：这一下只开对话框，确认后宿主经
                // fushiPopupMineEntryByIndex 回点本按钮（confirmed）才真正制卡。后台那张还在写入 /
                // 等着重试时照常走下面的分支，不再开一次对话框。
                const confirmed = mineButton.__fushiMineConfirmedOnce === true;
                mineButton.__fushiMineConfirmedOnce = false;
                if (!confirmed && !openChooser && !queuedLocally && !retryToken &&
                    scheme && scheme.openAdvanced && advancedMiningAvailable()) {
                    openAdvancedMiningDialog(mineButton, slot);
                    return;
                }
                // Single-flight guard against double-firing one click. Always cleared
                // in finally — it is the ONLY thing that disables the button, never a
                // permanent lock (BUG-077).
                if (mineButton.dataset.mining === '1') return;
                if (!fushiHasBridge('mineEntry')) return;
                // 宿主自己持有制卡队列（浏览器扩展）：排队中就是排队中，它的队列会如实回答。
                if (hostOwnsQueue() && isEntryQueued()) {
                    setMineState(mineButton.dataset.mined === '1');
                    return;
                }
                mineButton.dataset.mining = '1';
                mineButton.disabled = true;
                // 这张卡的输入在这里冻结（第一个 await 之前），页面与宿主各一份；下面每条组包路径
                // 都只用它。「高级制卡」回点自己带着提交标识，宿主那头早已冻结。
                const frozen = freezeMineInputs(expression, reading, matched, idx, lastSelection);
                const selectionText = lastSelection;
                const submission = onceOverrides && onceOverrides.__fushiConfirmId != null
                    ? null
                    : beginMineSubmission(expression, reading, miningOverrides);
                if (submission) frozen.submissionId = submission.id;
                let failure = null;
                // 这颗按钮还在页面上 = 还是那一次查词。换了词之后，按词条下标存的词典选择已经是
                // 后来那个词的，这一笔不能去动它。
                const buttonShown = () => mineButton.isConnected !== false;
                try {
                    // BUG-3492：app 内（在线视频后台制卡）的「已加入」只是本弹窗记下的一个
                    // 标记，卡落地后没有任何东西会把它撤掉——以前这里一律 return，于是同一个
                    // 弹窗里再点 ✓、或从「高级制卡」回点，都永远没反应，只有关掉弹窗重新查词
                    // （新弹窗没有这个标记）才能走覆盖。现在先问一次 Anki：卡已经在了 →
                    // setMineState(true) 撤掉标记，落到下面已制卡的正常路径（操作单 / 覆盖）；
                    // 还没落地 → 把这次覆盖交给宿主排队（所有者拍板的方案 B：写入落地后自动
                    // 覆盖、同词只留最后一次）；宿主不收（没有后台写入这条路）就就地说明。
                    // review-gal-overlay-mine-fail：后台写卡失败、宿主说还能重写 → 这一下就是
                    // 重试（与主窗 toast 的「重试」共用宿主同一个一次性入口）。先画回「已加入」，
                    // 结局照常推来；宿主说入口已失效（toast 上已点过 / 被挤出）就撤回并就地说明。
                    if (retryToken !== null && !openChooser) {
                        const token = retryToken;
                        retryToken = null;
                        queuedLocally = true;
                        queuedToken = token;
                        setMineState(false);
                        const reply = await __fushiPopupBridge.callHandler(
                            'retryQueuedMine', token);
                        // 结局可能已先于这份回包推到并认领过（queuedToken 已变）：那就不动。
                        if (!(reply && reply.accepted === true) &&
                            queuedLocally && queuedToken === token) {
                            queuedLocally = false;
                            queuedToken = null;
                            setMineState(false);
                            showInlineHint(mineButton, window.i18nMineRetryUnavailable ||
                                '这张卡已无法重试，请重新查词制卡。');
                        }
                        return;
                    }
                    if (queuedLocally && !hostOwnsQueue()) {
                        if (scheme) {
                            // 这颗方案按钮自己的上一张还在后台写入：宿主的「落地后自动覆盖」按词
                            // 排队，会和一键「+」那张混在一起，所以方案卡不排覆盖，就地说明。
                            // （别的按钮——包括一键「+」——排着队不挡这一颗，它们各管各的卡。）
                            showInlineHint(mineButton, window.i18nMineStillQueued || '还在写入 Anki，稍后再试');
                            return;
                        }
                        const landed = await checkMinedCard(dupArgs);
                        if (landed !== true) {
                            const reply = await queueOverwrite(
                                expression, reading, frequencies, pitches, rules, matched, frozen, selectionText,
                                miningOverrides);
                            const accepted = !!(reply && reply.accepted === true);
                            const message = reply && typeof reply.message === 'string' ? reply.message : '';
                            // 宿主说这次后台写入在上面那次回问之后才结束（赛跑窗口）：落地了 →
                            // 落到下面已制卡的正常路径；失败了 → 撤掉「已加入」，卡不在 Anki 里，
                            // 不能再说「还在写入」。
                            const settled = !accepted && reply ? reply.settled : null;
                            if (settled !== 'landed') {
                                if (settled === 'failed') queuedLocally = false;
                                setMineState(false);
                                const hint = message || (accepted
                                    ? ''
                                    : (window.i18nMineStillQueued || '还在写入 Anki，稍后再试'));
                                if (hint) showInlineHint(mineButton, hint);
                                return;
                            }
                        }
                        setMineState(true);
                    }
                    // IntersectionObserver may not have delivered its first callback
                    // yet. Join/start the scheduled duplicateCheck before consulting
                    // data-mined, then invalidate late decoration work for this click.
                    await runEntryStateCheckNow(mineButton);
                    invalidateEntryStateCheck(mineButton);
                    // 「管理」手势只对已制卡有意义：探测后发现其实是 +（别处删了）就什么都不做。
                    if (openChooser && mineButton.dataset.mined !== '1') return;
                    // 单击「允许重复」直接新增时，这次 mineEntry 要带上重复标记（同 BUG-2605）。
                    let allowDuplicateThisClick = false;
                    if (!openChooser && mineButton.dataset.latest === '1' && isLatestEditable(expression, reading, slot)) {
                        // TODO-270 D green ✓⤺: this is the latest mined card and it
                        // carries a real note id → OVERWRITE that note in place with
                        // the freshly-built fields (does NOT create a second card).
                        submission?.commit(true);
                        const reply = await updateEntry(
                            lastMinedNote, expression, reading, frequencies, pitches, rules, matched, frozen, selectionText,
                            miningOverrides);
                        const result = parseMineResult(reply);
                        if (result.staleConfirmation) return;
                        // A successful update keeps the same note id (handler echoes it)
                        // → stays the editable latest. A failed update drops the latest
                        //   flag back to a plain ✓ (the card is still mined).
                        if (buttonShown() || result.note) {
                            rememberLatestMined(expression, reading, result.note, slot);
                        }
                        // BUG-1908：覆写失败以前把 result.message 直接丢掉。宿主
                        // （gal_hook_text_overlay_controller）**专门为覆写失败算好了**本地化
                        // 文案 —— toPopupReply(message: failureMessage)，updateNoteId != null
                        // 就是这条路 —— 扔掉后那段 Dart 在覆写路上成了没有消费者的死代码，
                        // 用户看到的是一个「成功」的绿勾外加零解释。
                        //
                        // 按钮态本身不用改：这条路进来时卡**已经**在 Anki 里，覆写成不成功它
                        // 都还在，所以 ✓ 是真的；失败时 result.note 为 null，上一行的
                        // rememberLatestMined 已经把「最新可改」降级回普通 ✓。要补的只是原因。
                        if (!result.ankiConnect) {
                            reportMineFailure(mineButton, result);
                        }
                        setMineState(true);
                        return;
                    }

                    if (mineButton.dataset.mined === '1') {
                        // TODO-1007/1008: the card already exists (detected at lookup
                        // time, but NOT this session's editable latest). Instead of the
                        // old silent re-verify-then-return (which made ✓ feel dead),
                        // ALWAYS hand off to the host action sheet so the user can
                        // explicitly choose: overwrite a specific matching card, add a
                        // new duplicate, or view / open the card in Anki. Works for
                        // cards created elsewhere / in a previous session.
                        if (typeof window.flutter_inappwebview.callHandler === 'function') {
                            // BUG-1064 两条车道，同一套选择：
                            //   * 宿主有原生对话框（app 内）→ minedCardAction，Flutter 居中
                            //     对话框（BUG-1040），行为逐字不变。
                            //   * 宿主没有（app 外裸窗 / 扩展）→ 在本 WebView 里画页内面板。
                            //     以前这里也调 minedCardAction，但那些宿主只会回 null，
                            //     于是点 ✓ 完全没反应。
                            // 两条车道回同一个 {outcome, result}，收尾只有一份。
                            const action = hasNativeMinedCardAction()
                                ? {
                                    outcome: 'handled',
                                    result: parseMineResult(await minedCardAction(
                                        expression, reading, frequencies, pitches, rules, matched, frozen, selectionText,
                                        openChooser, miningOverrides,
                                        details ? scheme.label : '')),
                                }
                                : await runInPageMinedCardAction(
                                    expression, reading, frequencies, pitches, rules, matched, frozen, selectionText,
                                    openChooser, miningOverrides,
                                    details ? {
                                        label: scheme.label,
                                        deckLabel: details.deckLabel || '',
                                        deck: __fushiSchemeDeckText(__fushiSchemeDeck(scheme)),
                                    } : null);
                            if (action.outcome === 'handled') {
                                if (action.result.staleConfirmation) return;
                                // The host applied the chosen action (or the user cancelled,
                                // in which case it echoes the unchanged mined state). Refresh
                                // from Anki and update the editable-latest flag.
                                if (buttonShown()) window.resetSelectedDictionariesForEntry(idx);
                                if (action.result.ankiConnect) {
                                    rememberLatestMined(expression, reading, action.result.note, slot);
                                }
                                // BUG-1908：宿主给了原因就说出来。这条分支也覆盖「用户取消」
                                // ——取消不带 message，所以判据是 message 非空，而不是
                                // !ankiConnect（否则取消会被误报成失败）。
                                if (action.result.message) {
                                    reportMineFailure(mineButton, action.result);
                                }
                                const stillMined = await checkMinedCard(dupArgs);
                                setMineState(stillMined);
                                return;
                            }
                            // outcome === 'fallthrough'：反查发现 Anki 里其实已经没有这张卡
                            // （别处删了）→ 不弹面板，落到下面的新卡制卡路径重制，与 app 内
                            // runAnkiMinedCardAction 的 matches.isEmpty → mineNew 同语义。
                            // outcome === 'mineNew'：单击且「允许重复」开着（宿主判）→ 同样落到
                            // 下面，带重复标记再制一张，与 app 内 mineNew 的 withAllowDuplicate 同口径。
                            allowDuplicateThisClick = action.outcome === 'mineNew';
                            mineButton.dataset.mined = '';
                        }
                        // 旧的「无桥退化宿主」分支（读从未注入的 window.allowDupes）已删：它在
                        // callHandler 不是函数时还去调 callHandler，本身就跑不通；「允许重复」的
                        // 判据只在宿主（见 findMinedMatches / minedCardAction）。
                    }

                    submission?.commit();
                    const reply = await mineEntry(
                        expression, reading, frequencies, pitches, rules, matched, frozen, selectionText,
                        allowDuplicateThisClick, miningOverrides);
                    const result = parseMineResult(reply);
                    // 较早请求的回包不能清掉新查词的词典选择或最新笔记。
                    if (result.staleConfirmation) return;
                    // TODO-645 / BUG-358: the dictionary pick is one-shot too — drop
                    // THIS entry selection so the next card mined from the same
                    // (reused warm-slot) entryIdx does not inherit it. Per-entry only:
                    // sibling entries keep their own picks.
                    if (buttonShown()) window.resetSelectedDictionariesForEntry(idx);
                    const refreshFromAnki = async () => {
                        // Re-detect from Anki so the post-mine state is the real one.
                        const wasAdded = await checkMinedCard(dupArgs);
                        setMineState(wasAdded);
                    };

                    if (result.queued) {
                        queuedLocally = true;
                        queuedToken = result.queuedToken;
                        // 结局可能先于这份回包到了（见 settleQueuedMine）：当场兑现，不挂「已加入」。
                        const early = takeEarlyQueuedSettlement(queuedToken);
                        if (early && typeof mineButton.__fushiSettleQueuedMine === 'function') {
                            await mineButton.__fushiSettleQueuedMine(early);
                        } else {
                            setMineState(false);
                        }
                    } else if (result.cancelled) {
                        // 拍板 EuOLprw_dV：用户自己在框选页放弃了这次制卡——不是失败，不说
                        // 「制卡失败」，也不回查 Anki（TODO-448），按钮放回可点的 '+'。
                        setMineState(false);
                    } else if (result.ankiConnect) {
                        // TODO-270 D: a freshly mined card with a real note id becomes
                        // the new "latest editable"; this also supersedes any prior
                        // latest word (only one editable card at a time).
                        rememberLatestMined(expression, reading, result.note, slot);
                        await refreshFromAnki();
                        // BUG-4287：成功结果带回的提示（如「保存到」被主机退回默认）。只有 app 外
                        // 浮窗的宿主会在成功回包里放 message（它那边没有结果 toast）；应用内表面
                        // 成功不带 message，由宿主 toast 说，这里不会重复。
                        if (result.message && buttonShown()) showInlineHint(mineButton, result.message);
                    } else {
                        // BUG-1908：制卡失败必须**就地**说出来。
                        //
                        // 此前这里整段没有 else：`ankiConnect:false` 是正常 resolve、不抛，
                        // 既不进 catch 也不进 if —— 浮窗里零反馈。而 galgame 浮窗是独立的
                        // native WebView2 窗口，宿主那边的 Flutter toast 画在主 app 窗口的
                        // Overlay 上，游戏全屏时主窗在后台，用户一个也看不见（用户报
                        // 「gal 制卡报错没有明显提示」）。
                        //
                        // showInlineHint 正是 BUG-1064 为「app 外没有 Flutter toast 可用」
                        // 建的页内车道，锚在按钮屏幕坐标上，窗口被裁到卡片 bbox 也可见。
                        // BUG-3652 续：按钮已被换掉 / 宿主已 toast 时不在这里画，见 reportMineFailure。
                        reportMineFailure(mineButton, result);
                        // TODO-448 原样保住：失败/不确定**绝不**回查 Anki 再把按钮翻成 ✓
                        // （addNote 到了 Anki 但响应连接断了那次，延迟 duplicateCheck 会让用户
                        // 先看到「失败」再看到 ✓）。所以这里不发任何 duplicateCheck。
                        //
                        // BUG-1908：但也不能再无条件写死 '+'。`MineResult.duplicate` 走的正是
                        // success:false（error_log_service 的 duplicate 分支），此时 Anki 里
                        // **确定**有这张卡 —— 画 '+' 是谎，↗「在 Anki 中打开」还会跟着藏起来，
                        // 用户被告知「已存在」却没有任何入口。宿主把这个确定事实放进同一条
                        // reply 的 `duplicate` 位，浮窗照它画，既不猜也不回查。
                        setMineState(result.duplicate === true);
                    }
                } catch (e) {
                    // BUG-077: a rejected mineEntry/duplicateCheck (Dart handler threw,
                    // or a JS payload-builder error) must never leave the button stuck
                    // disabled showing '+' with no feedback. Restore it to a clickable
                    // 可制卡 + so the user sees it failed and can retry.
                    console.error('mine button: mineEntry failed', e);
                    // 原生高级制卡可能已经离开，由原生任务统一报告启动失败。
                    if (onceOverrides && onceOverrides.__fushiConfirmId != null) return false;
                    // BUG-1908：桥自身 reject（Dart handler 抛 / JS 组包出错）时以前只有
                    // console.error —— 对用户完全静默，与「点了没反应」无法区分。走同一条
                    // 页内提示车道说出来（app 外没有 Flutter toast 可用）。
                    // 这一笔登记在宿主那头时，按钮不在页面上 / 弹窗已收起由宿主说（end 的 failure）。
                    failure = { failed: true, shown: buttonShown() };
                    if (!submission || buttonShown()) showInlineHint(mineButton, window.i18nMineFailed || '制卡失败');
                    // 状态不可知（抛出的很可能就是桥本身，再发 duplicateCheck 只会再抛），
                    // 退回可点的 '+' 让用户重试 —— BUG-077 契约，也是 TODO-448 要的方向。
                    setMineState(false);
                } finally {
                    submission?.end(failure);
                    // The single-flight guard is ALWAYS released; the button's
                    // long-term enabled/disabled is driven only by data-mined, never
                    // stuck disabled.
                    mineButton.dataset.mining = '';
                    mineButton.disabled = false;
                    // 制卡目标含 Fushi 复习时，这一下可能刚把卡写进复习库：重问一次词状态。
                    if (srsBadge) {
                        srsBadge.__fushiRefreshSrsStatus();
                    }
                }
            }
        });
        bindMinedCardManageTriggers(mineButton, () => {
            mineButton.__fushiOpenChooserOnce = true;
            return mineButton.onclick();
        });
        // 反馈 -K86qlwBg6：「高级制卡」字段预填要的是**这颗按钮点下去会发出的那份** payload
        // ——同一组闭包参数、同一个 buildMinePayload、同一份选区快照（lastSelection），
        // 只是不走 mineEntry 桥、不改按钮状态。见 fushiPopupBuildMinePayloadByIndex。
        mineButton.__fushiBuildMinePayload = () => buildMinePayload(
            expression, reading, frequencies, pitches, rules, matched, idx, lastSelection);
        // 初始字形（未制卡）：Apple 下立即画 SF plus，查重回来后 setMineState 再改。
        mineButton.dataset.mineGlyph = 'add';
        // 方案名随按钮走（BUG-6360）：任何重画入口都按它画「+名字」。
        if (scheme) mineButton.dataset.mineSchemeLabel = scheme.label || '';
        if (details) {
            // 读屏：名字是 aria-label（画法函数写），各行是补充说明；牌组问回来后跟着改。
            mineButton.__fushiTipDetails = tipDetails;
            mineButton.__fushiApplySchemeDeck = () => mineButton.setAttribute(
                'aria-description', tipDetails().rows
                    .map((row) => row.label + ' ' + row.value + (row.note ? ' ' + row.note : ''))
                    .join(details.separator || ', '));
            mineButton.__fushiApplySchemeDeck();
        }
        __fushiPaintMineGlyph(mineButton);
        if (scheme) {
            // 方案按钮换掉 `.mine-button`：快捷键 / 高级制卡回点 / 宿主刷新只认一键「+」那颗。
            mineButton.className = 'inline-action-button mine-scheme-button';
            mineButton.dataset.miningSlot = scheme.slot;
            uiText(mineButton);
            if (__fushiPopupReducedMotion()) mineButton.classList.add('no-motion');
        } else {
            if (advancedMiningAvailable()) mineButton.__fushiOpenAdvanced = () => openAdvancedMiningDialog(mineButton, slot);
            // 方案按钮随后才挂进来，等这一行装好再算。
            Promise.resolve().then(() => __fushiMarkMineMenu(mineButton));
        }
        // Lookup-time detection: query Anki's real card existence for THIS word as
        // the popup renders it, and set the accurate 已制卡 ✓ / 可制卡 + state.
        //
        // TODO-614 (overwrite scope = all): when the card already exists but is NOT
        // this session's most-recently-mined word, ask the host for an overwrite
        // target note id. The host only returns a real id when the user set the
        // overwrite range to "all" (AnkiConnect can resolve the id); it returns null
        // for the default "latest" range or AnkiDroid. A real id promotes this
        // earlier card to the editable ✓↩ latest state so a single click overwrites
        // it in place — no need to have mined it in this popup session. A null reply
        // keeps the ordinary two-state behaviour (Never break userspace).
        // 制卡模块关掉时上面一颗制卡按钮都没渲染，这里的查重探测也一并停掉——模块
        // 关掉 = 它的后台流量（每次查词一次 Anki 查重 + 可能的覆写目标反查）也一起停。
        // 查重探测是懒加载（滚进视口才问），回来之前「＋」就得带上快捷键提示。
        setInlineButtonTip(mineButton, idleTip());
        // 宿主推来的刷新入口（window.fushiRefreshMineStates → 本闭包）。setMineState
        // 是 createEntryHeader 的闭包局部，外面拿不到，所以把重问+重画整条挂到按钮上。
        mineButton.__fushiMineExpression = expression || '';
        mineButton.__fushiMineReading = reading || '';
        mineButton.__fushiRefreshMineState = async () => {
            try {
                // 先作废在途的 lazy 探测：它问得比这次早，答案更旧，settle 后不得再
                // 覆盖我们刚拿到的真值（applyIfCurrent 靠的就是这个 version）。
                invalidateEntryStateCheck(mineButton);
                const isMined = await checkMinedCard(dupArgs);
                setMineState(isMined === true);
            } catch (e) {
                // 刷新只是纠正装饰态：失败一律保持现状，绝不把 ✓ 抹回 +（那会诱导
                // 用户再制一张重复卡，比不刷新更糟）。
                console.error('refreshMineState failed', e);
            }
        };
        // 宿主推来的后台写卡结局（window.fushiSettleQueuedMine → 本闭包）。返回本按钮
        // 是否认领了它（= 本弹窗排过这张卡的队）。
        mineButton.__fushiSettleQueuedMine = async (settlement) => {
            const outcome = settlement?.outcome;
            const token = settlement?.token;
            // 带 token 的结局只认那一次排队（同词排过两次时旧结局不撤新「已加入」）；
            // 失败后留着重试入口的按钮也认同一个 token（主窗 toast 上点的重试推来 requeued）。
            const mine = (queuedLocally &&
                (typeof token !== 'number' || token === queuedToken)) ||
                (typeof token === 'number' && token === retryToken);
            if (!mine) {
                // 不是本按钮排的队：只在卡真的进了 Anki 时，让已经探测过的同词按钮
                // 跟着重问一次（失败 / 重复对它没有新信息，不动）。
                if (outcome === 'landed' && mineButton.__fushiMineStateKnown === true) {
                    await mineButton.__fushiRefreshMineState();
                }
                return false;
            }
            if (outcome === 'requeued') {
                // 失败后点了重试：同一张卡又在后台写了，画回「已加入」等下一条结局。
                retryToken = null;
                queuedLocally = true;
                queuedToken = token;
                setMineState(false);
                return true;
            }
            queuedLocally = false;
            queuedToken = null;
            retryToken = null;
            if (outcome === 'landed') {
                // 与陪等路径的成功分支同口径：带回真 note id 的这张卡成为「最新可改」✓↩。
                rememberLatestMined(expression, reading, noteHandleOf(settlement), slot);
                await mineButton.__fushiRefreshMineState();
                return true;
            }
            // 失败 / 重复：与陪等路径的失败分支同口径（TODO-448）——不回查 Anki，按宿主
            // 给的确定事实画（重复 = 卡确实在 Anki 里 → ✓；失败 → 可点的 +，用户可重挖）。
            setMineState(outcome === 'duplicate');
            // 宿主还留着画面与句音：+ 成了「重试」，提示里跟着说一句。
            const retryable = outcome === 'failed' && settlement.retryable === true &&
                fushiHasBridge('retryQueuedMine') &&
                typeof token === 'number';
            if (retryable) retryToken = token;
            let message = typeof settlement.message === 'string' ? settlement.message : '';
            if (retryable) {
                const retryHint = window.i18nMineRetryHint || '点 + 用同一张截图和音频重试。';
                message = message ? `${message} ${retryHint}` : retryHint;
            }
            if (message && mineButton.isConnected !== false) {
                showInlineHint(mineButton, message);
            }
            return true;
        };
        if (!fushiHasBridge('duplicateCheck')) return mineButton;
        scheduleEntryStateCheck(
            mineButton,
            `duplicate\u0000${mineEntryKey(expression, reading, slot)}`,
            () => checkMinedCard(dupArgs),
            async (isDuplicate) => {
                const stateEpoch = entryStateCheckEpoch;
                const stateVersion = mineButton.__fushiEntryStateVersion || 0;
                // Paint ✓/+ as soon as duplicateCheck answers. The optional
                // overwrite-target probe is a second Anki round trip and must not
                // hold the basic lookup-time state hostage.
                setMineState(isDuplicate);
                // 「覆写范围 = 全部」的覆写目标反查只按一键「+」的口径问（宿主
                // findOverwriteTargetNoteId 没有方案维度）：方案按钮不把别处的卡提成「最新可改」。
                if (!scheme && isDuplicate && !isLatestEditable(expression, reading) &&
                    fushiHasBridge('updateEntry') && fushiHasBridge('overwriteTargetNoteId')) {
                    try {
                        // 回包是句柄 `{noteId, noteCollection}` 或 null（拍板台 pr5240a）。
                        const target = noteHandleOf(await __fushiPopupBridge.callHandler(
                            'overwriteTargetNoteId', { expression, reading }));
                        if (stateEpoch !== entryStateCheckEpoch ||
                            stateVersion !== (mineButton.__fushiEntryStateVersion || 0) ||
                            mineButton.isConnected === false) return;
                        if (target) {
                            rememberLatestMined(expression, reading, target, slot);
                            setMineState(true);
                        }
                    } catch (e) {
                        // A failed overwrite-target probe must never break the ✓/+ paint;
                        // fall back to the ordinary mined state below.
                        console.error('overwriteTargetNoteId probe failed', e);
                    }
                }
            },
        );
        return mineButton;
    };

    if (miningEnabled) {
        addHeaderSlot('mine', buildMineButton(null));
        // 额外的制卡按钮，每颗绑一套制卡方案（只记和当前设置不一样的项）。
        const schemes = window.__fushiHeaderButtons && window.__fushiHeaderButtons.schemes;
        if (schemes && typeof schemes === 'object') {
            for (const [schemeSlot, scheme] of Object.entries(schemes)) {
                if (!scheme || typeof scheme !== 'object') continue;
                const label = typeof scheme.label === 'string' ? scheme.label : '';
                // 「这颗按钮做什么」（牌组 / 笔记类型 / 卡型 / 改写字段 / 媒体各一行），宿主按
                // 界面语言写好；用户关了详情时没有这一项，提示只写名字。
                const details = scheme.details && typeof scheme.details === 'object'
                    ? scheme.details
                    : null;
                if (details) __fushiRefreshSchemeDecks();
                addHeaderSlot(schemeSlot, buildMineButton({
                    slot: schemeSlot,
                    label,
                    details,
                    overrides: scheme.overrides,
                    openAdvanced: scheme.openAdvanced === true,
                }));
            }
        }
    }

    if (miningEnabled && fushiHasBridge('openInAnki')) {
        if (srsBadge !== null && srsBadgeOwnsOpenWord()) {
            openAnkiButton.classList.add('open-anki-srs-owned');
        }
        addHeaderSlot('openAnki', openAnkiButton);
    }

    // 「复制当前句」：与制卡无关，制卡模块关着也能用。
    if (window.__fushiCopySentenceHost === true && fushiHasBridge('copySentence')) {
        addHeaderSlot('copySentence', buildCopySentenceButton());
    }

    // 「目录」：打开总目录（全部词条 × 词典）；「搜索释义」：打开搜索条。功能开启时才渲染（BUG-6244）。
    if (typeof __fushiIsTocFeatureEnabled === 'function' && __fushiIsTocFeatureEnabled()) {
        addHeaderSlot('toc', buildTocButton());
        addHeaderSlot('find', buildFindButton());
    }

    // 「高级制卡」入口（原「调整上下文」按钮）：点开宿主的**原生**对话框，为这一张卡选
    // 卡组 / 句子上下文 / 句子音频起止 / 图片方式 / 漫画裁切，确认后宿主经
    // fushiPopupMineEntryByIndex 回点本词条的「+」并带上覆盖项。一键「+」不受影响。
    //   · app 内：宿主接了 onOpenAdvancedMining（制卡模块开着）时注入
    //     window.advancedMiningEnabled = true——所有挂 DictionaryPopupWebView 的表面都有，
    //     不再只限支持句子草稿的表面（纯查词页的对话框只有卡组分区）。
    //   · 浏览器扩展：没有「高级制卡」宿主，仍是它自己的「调整上下文」页内模态（content.js
    //     注入 sentenceContextPreviewEnabled、bridge-shim 接 openSentenceContextModal）。
    //     同一颗按钮、同一套 entryIndex，只是 handler 名与提示文案按宿主能力分流；app 内
    //     不再注入 sentenceContextPreviewEnabled，所以 app 里只有一个入口。
    // 「+」不渲染（制卡模块关）时它也不渲染：确认要回点的正是那颗按钮。
    // 跨应用语音缓存 · 制卡前试听 + 调起止（拍板 design-cross-app-audio-trim-ui）：应用外
    // 查词卡（电脑端覆盖窗 / Android 查词窗）在「+」旁给「调整句子音频」。宿主不注入
    // __fushiCrossAppAudioHost（app 内表面 / 浏览器扩展）时不建、不发探测；建了也要等探测
    // 确认这次查词录到了声音才露出。确认制卡回点的是同一颗「+」，所以「+」不渲染时它也不渲染。
    if (miningEnabled && window.__fushiCrossAppAudioHost === true &&
        fushiHasBridge('crossAppAudioAvailable') && fushiHasBridge('crossAppAudioPreview')) {
        addHeaderSlot('crossAppAudio', buildCrossAppAudioButton());
    }
    // 反馈 uEnwXmBIR0：应用外查词卡（宿主注入 __fushiPreMineSentenceEdit）给「编辑例句后
    // 制卡」。回点的是同一颗「+」，所以「+」不渲染时它也不渲染。
    if (miningEnabled && window.__fushiPreMineSentenceEdit === true) {
        addHeaderSlot('sentenceEdit', buildSentenceEditButton());
    }

    const advancedMining = advancedMiningAvailable();
    const contextPreview = window.sentenceContextPreviewEnabled && fushiHasBridge('openSentenceContextModal');
    if (miningEnabled && (advancedMining || contextPreview)) {
        const adjustBtn = el('button', {
            className: 'inline-action-button ctx-adjust-button',
            // BUG-3210：确认制卡走 fushiPopupMineEntryByIndex 回点「+」，那条路没有
            // pointerdown，选区只能在**这里**快照（document click 处理器清选区之前）。
            onpointerdown: () => {
                snapshotSelection();
            },
            ontouchstart: () => {
                snapshotSelection();
            },
            onclick: function() {
                if (advancedMining) {
                    openAdvancedMiningDialog(adjustBtn, 'mine');
                } else {
                    __fushiPopupBridge.callHandler(
                        'openSentenceContextModal',
                        { entryIndex: entryDomIndexOf(adjustBtn), matched: matched });
                }
            },
        });
        adjustBtn.dataset.advancedMining = '';
        // 图标与提示随上下文锁变，见 paintAdvancedMiningButton。
        // BUG-842：DOM 提示替代原生 title（离屏 WebView2 上原生 title 会飞到窗口角落）。
        paintAdvancedMiningButton(adjustBtn);
        // M3E 按压形状变形 / 缩放：系统「减弱动态效果」或墨水屏下归零（popup.css 不能写
        // @media，生成扩展 content.css 的脚本不处理嵌套 at-rule；同音频源菜单 .no-motion）。
        if (__fushiPopupReducedMotion()) adjustBtn.classList.add('no-motion');
        addHeaderSlot('advanced', adjustBtn);
    }

    fushiAssembleEntryHead(header, { audio: audioButton, slots: headerSlots });
    return header;
}

// 快捷键 / 手柄动作落在哪个词条上：用户用 Alt+滚轮 / 手柄十字键 / 键盘绑定移到的
// 当前词条（.entry-current，见 fushiFocusDictionaryEntryMove）优先；还没移动过时才是
// 第一个词条。旧实现永远取全文第一颗按钮——移到第 3 个词条按 Ctrl+Enter / 手柄 X，
// 制出来的却是第 1 个词条的卡。
// 当前词条本身没有这颗按钮时返回 null，绝不退回去点别的词条（那会制错卡）。
function __fushiPopupEntryActionButton(selector) {
    const root = __fushiRootNode();
    if (!root) return null;
    // .entry-current 只会挂在 .entry 上（applyCurrent），单类选择器即可。
    const current = root.querySelector('.entry-current');
    if (current) return current.querySelector(selector);
    return root.querySelector(selector);
}

// 名字保留 MineFirstEntry：Dart（dictionary_popup_webview / gal 浮窗宿主）按名调用。
// 同步返回（不是 async）：滚轮监听要在同一帧里按「是否真的执行了」决定吞不吞这一格。
window.fushiPopupMineFirstEntry = function() {
    if (!fushiHasBridge('mineEntry')) return false;
    const mineButton = __fushiPopupEntryActionButton('.mine-button');
    if (!mineButton || mineButton.disabled) {
        return false;
    }
    // BUG-3210：快捷键/手柄制卡不经按钮的 pointerdown，选区要在这里按「此刻」快照，
    // 否则沿用的是上一次点按钮时的旧选区。
    snapshotSelection();
    mineButton.click();
    return true;
};

// 手柄（Dart 侧 dictionaryPopup scope 派发，默认 Y）：播放当前词条（没移动过时是第一个
// 词条）的发音。与 fushiPopupMineFirstEntry 同模板、同一套词条选择：点既有按钮复用其
// 全部音源解析/回退/提示逻辑，绝不另起第二条音频桥。
window.fushiPopupPlayFirstAudio = function() {
    if (!fushiHasBridge('resolveWordAudio')) return false;
    const audioButton = __fushiPopupEntryActionButton('.audio-button');
    if (!audioButton || audioButton.disabled) {
        return false;
    }
    audioButton.click();
    return true;
};

// 查词弹窗 scope 的动作 id（Dart 侧唯一登记源是 popup_settings_injection.dart 的
// popupScopeJsActionIds；注入表 __fushiPopupKeyBindings / __fushiPopupWheelBindings 的
// 键就是它们）。数组序 = 同一输入命中多条时的判定优先序。
const FUSHI_POPUP_ACTIONS = ['mine', 'next', 'prev', 'audio', 'toc', 'find',
    'dictprev', 'dictnext', 'top', 'bottom'];

// 执行一个弹窗动作，同步返回是否真的执行了。键盘 / 滚轮监听与 app 外宿主的手柄转发
// （global_lookup_host.js gamepadAction）共用这一个执行体，不各写一份分派：
//   · next / prev：只有词条焦点真的移动了（'moved'）才算执行；单词条 / 已到首尾是
//     'blocked'，返回 false，调用方把这一下交还给页面（滚轮照常滚动内容）；
//   · mine / audio：点当前词条的既有按钮（三态 / 单飞门 / 查重全在按钮 onclick 里，
//     绝不另起第二条桥）；没有可点的按钮返回 false；
//   · toc / find：开关总目录 / 打开内容内搜索（没有词条时返回 false）。app 内由 Dart 经
//     DictionaryPopupWebViewState 调同两个入口，搜索还要把键盘焦点交进 WebView；
//   · dictprev / dictnext / top / bottom：上 / 下一个词典、到顶 / 到底，与底部跳转按钮排同一个
//     执行体（fushiPopupJump），按钮排关着也能用；到头返回 false。
window.fushiPopupRunAction = function(action) {
    // 目录菜单 / 搜索条开着时由它们先接（见 window.__fushiTocRouteAction）：执行体只认这一个
    // 挂钩，不直接引用目录模块的状态——键盘监听被单独切出来执行时也不会因未定义而失效。
    const routed = typeof window.__fushiTocRouteAction === 'function'
        ? window.__fushiTocRouteAction(action) : undefined;
    if (routed !== undefined) return routed;
    if (action === 'mine') return window.fushiPopupMineFirstEntry() === true;
    if (action === 'audio') return window.fushiPopupPlayFirstAudio() === true;
    if (action === 'toc') return typeof window.fushiPopupToggleToc === 'function' && window.fushiPopupToggleToc() === true;
    if (action === 'find') return typeof window.fushiPopupOpenFind === 'function' && window.fushiPopupOpenFind() === true;
    if ((action === 'next' || action === 'prev') &&
        typeof window.fushiFocusDictionaryEntryMove === 'function') {
        return window.fushiFocusDictionaryEntryMove(action) === 'moved';
    }
    if ((action === 'dictprev' || action === 'dictnext' || action === 'top' || action === 'bottom') &&
        typeof window.fushiPopupJump === 'function') {
        return window.fushiPopupJump(action) === true;
    }
    return false;
};

// 当前按下的修饰键集合（与 Dart 侧 ModifierKey.label 小写同名），键盘与滚轮共用。
function fushiPopupPressedMods(e) {
    const pressed = [];
    if (e.altKey) pressed.push('alt');
    if (e.ctrlKey) pressed.push('ctrl');
    if (e.shiftKey) pressed.push('shift');
    if (e.metaKey) pressed.push('meta');
    return pressed;
}

// 在绑定表 cfg 里按 FUSHI_POPUP_ACTIONS 的顺序找第一个命中的动作：某条绑定满足
// inputMatches(b)，且修饰键集合与 pressed **全等**（故 Ctrl+Enter 绝不会被
// Ctrl+Shift+Enter 误触、Alt+滚轮绝不会被 Ctrl+Alt+滚轮误触）。没有命中返回 null。
function fushiPopupMatchAction(cfg, pressed, inputMatches) {
    for (const action of FUSHI_POPUP_ACTIONS) {
        const list = cfg[action];
        if (Array.isArray(list) && list.some((b) => b && inputMatches(b) &&
            Array.isArray(b.mods) && b.mods.length === pressed.length &&
            b.mods.every((m) => pressed.indexOf(m) >= 0))) {
            return action;
        }
    }
    return null;
}

// 手柄右摇杆（Dart 侧连续派发）：滚动弹窗内容 dy CSS 像素（正=向下）。不走 wheel
// 事件——那条路挂着弹窗动作的滚轮绑定判定（__fushiPopupWheelBindings），纯滚动直接动
// 文档滚动元素即可。
window.fushiPopupScrollBy = function(dy) {
    const el = __fushiPopupScroller();
    __fushiYieldReadingAnchor();
    el.scrollBy(0, dy);
    return true;
};

// 查词弹窗的键盘快捷键（用户请求：「点那个加号的动作」要能用键盘触发）。
// 实际覆盖面：app 内弹窗、浏览器扩展、以及 app 外**已获得焦点的剪贴板面板**。app 外的
// 瞬态查词覆盖窗平时不拿键盘焦点（WS_EX_NOACTIVATE，runner 也不转发键盘），本监听在
// 那个表面上收不到 keydown；只有制卡面板里改句子时才借到键盘（cardTextInput 桥），那时
// 面板开着、本监听让位。别把那个表面算进「都能用」。
// 制卡默认 Ctrl+Enter；app 外的裸 WebView2 表面由 popup_settings_injection
// 注入 window.__fushiPopupKeyBindings 覆盖成用户在「快捷键」设置里配的绑定（dictionaryPopup
// scope 的三个动作）。三种取值语义各不相同，别合并：
//   · undefined（浏览器扩展：没有注入通道）→ 用下面的内置默认；
//   · null（app 内宿主：Dart 侧派发）→ 本监听整个关掉，避免同一次按键被 JS 和 Flutter
//     各处理一遍而制出两张卡；
//   · 某个动作是 []（未绑 / 用户清空）→ 该动作关掉，而不是回退默认（否则「清空」等于没清）。
// 表里带上 next/prev 而不只是 mine，是因为 Flutter 侧的通道开关按 scope 生效：设置页会给
// 本 scope 每个动作都渲染键盘入口，只认 mine 会让另两个成为「能配、按了没反应」的死绑定。
// 制卡实现上只调 fushiPopupMineFirstEntry() 去点那颗按钮，**绝不另起第二条制卡桥调用**：
// 三态（＋/✓/✓↩︎）、单飞门、查重刷新全在按钮的 onclick 里，另起一条既会绕过它们，也会
// 撞上「本文件里制卡桥有且只有一处调用」的守卫测试（popup_append_sentence_asset_test）。
const FUSHI_POPUP_KEY_DEFAULT_BINDINGS = {
    mine: [{ key: 'enter', mods: ['ctrl'] }],
    next: [],
    prev: [],
    audio: [],
    // 目录 / 内容内搜索：Dart 出厂表是 T / Ctrl+F（macOS ⌘F）；扩展不知道平台，两个修饰键都认。
    toc: [{ key: 't', mods: [] }],
    find: [{ key: 'f', mods: ['ctrl'] }, { key: 'f', mods: ['meta'] }],
    dictprev: [],
    dictnext: [],
    top: [],
    bottom: [],
};
// 本次 keydown 命中哪个弹窗动作（FUSHI_POPUP_ACTIONS 之一）/ null。判据与滚轮那套同构：
// 键名归一后相等，且修饰键集合全等（fushiPopupMatchAction）。
function fushiPopupKeyAction(e) {
    const raw = window.__fushiPopupKeyBindings;
    if (raw === null) return null;
    const cfg = (raw && typeof raw === 'object') ? raw : FUSHI_POPUP_KEY_DEFAULT_BINDINGS;
    // Flutter 侧 _webKeyName 的同款归一：全小写 + 去空格，空格键特判成 'space'。
    const name = e.key === ' ' ? 'space' : String(e.key || '').toLowerCase().replace(/ /g, '');
    if (!name) return null;
    return fushiPopupMatchAction(cfg, fushiPopupPressedMods(e),
        (b) => String(b.key || '').toLowerCase() === name);
}
// 扩展场景下本监听常驻在**宿主页面**的 document 上（弹窗是注入宿主页的 DOM，不是独立文档），
// 所以每一层放行判据都要写足，绝不能在没有弹窗时吞掉网页自己的按键：
//   · 输入框/可编辑区一律放行（宿主页的搜索框、弹窗自己的句子编辑框都靠这条）；
//   · IME 组词期间放行（e.isComposing）——日语输入法的 Enter 是用来确认候选词的，抢了它
//     就等于把输入法打坏，这在一个日语学习工具里是不可接受的回归；
//   · 只有 fushiPopupRunAction() 真的执行了（制卡即 fushiPopupMineFirstEntry() 点到了
//     按钮）才 preventDefault，没弹窗 / 按钮禁用 / 词条到首尾时事件原样交还给页面。
function fushiPopupIsEditableTarget(t) {
    if (!t) return false;
    if (t.isContentEditable) return true;
    const tag = String(t.tagName || '').toUpperCase();
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT';
}
window.__fushiPopupKeyListener = function(e) {
    if (!e || e.isComposing || e.repeat) return;
    // 「选择音频源」菜单开着：按键归菜单（方向键 / Enter / Esc），弹窗动作不抢。
    if (window.__fushiAudioMenuOpen === true) return;
    // 「改句子 / 调句子音频」面板开着：制卡只走面板里的按钮，底下词条的快捷键不抢。
    if (__fushiCrossAppPanelClose) return;
    if (fushiPopupIsEditableTarget(e.target)) return;
    const action = fushiPopupKeyAction(e);
    if (!action) return;
    // 目录 / 搜索：由目录模块判这一下归不归它（菜单开着时按键归菜单；扩展里本监听挂在宿主页
    // document 上，只认来自弹窗内部的按键，否则弹窗开着时宿主页自己的 T / Ctrl+F 全被吞）。
    if ((action === 'toc' || action === 'find') &&
        !(typeof window.__fushiTocAcceptsKey === 'function' && window.__fushiTocAcceptsKey(e))) return;
    let handled = false;
    // 与滚轮同一执行体（fushiPopupRunAction）：词条到首尾、没有可点的按钮时返回 false，
    // 这一下交还给页面（不吞按键）。
    try { handled = window.fushiPopupRunAction(action) === true; } catch (_) { handled = false; }
    if (handled) {
        e.preventDefault();
        e.stopPropagation();
    }
};
try {
    document.addEventListener('keydown', window.__fushiPopupKeyListener, true);
} catch (_) { /* 无 document（node 单测直接 require 本文件）：跳过 */ }

// 词条 [entry] 里槽位 [slot] 那颗制卡按钮：'mine' = 一键「+」，其余是绑了方案的按钮。
function fushiMineButtonOfSlot(entry, slot) {
    return slot === 'mine' ? entry.querySelector('.mine-button') :
        Array.from(entry.querySelectorAll('.mine-scheme-button')).find(node => node.dataset.miningSlot === slot) || null;
}

// BUG-763/766：确认「制卡前调整」原生对话框时，Dart 回点第 idx 个词条（:scope > .entry
// DOM 序，与打开对话框时的 entryIndex 同源）的制卡按钮，复用其全部制卡/查重/覆写逻辑。
// [slot]：回点哪颗制卡按钮（默认一键「+」；绑了方案的按钮给它的槽位名）。
// [miningOverrides]（可选）：这一笔制卡的覆盖项（「调整句子音频」面板），只随这一次回点交给「+」。
window.fushiPopupMineEntryByIndex = function(idx, miningOverrides, slot = 'mine', confirmId = null) {
    if (!fushiHasBridge('mineEntry')) return false;
    const root = __fushiRootNode();
    const first = root && root.querySelector('.entry');
    const container = first && first.parentNode;
    if (!container) return false;
    const entries = container.querySelectorAll(':scope > .entry');
    const entry = entries[idx];
    if (!entry) return false;
    const b = fushiMineButtonOfSlot(entry, slot);
    if (!b || b.disabled) return false;
    // 回点后**等它落地**再回给 Dart（BUG-2627 审查）：mine 按钮的 onclick 是 async
    // （查重 → 取音 → mineEntry 桥调用），同步 `return true` 只代表「点下去
    // 了」。Dart 拿到 true 就关对话框、撤掉弹窗保护，落地前那几百毫秒到几秒里悬停离开
    // 自动关栈 / 低内存 dismiss 会把弹窗连制卡草稿一起撤掉——卡制成了但上下文全丢，
    // 或 WebView 半路销毁回到「无卡无提示」。所以直接调 onclick 取回它的 promise，让
    // Dart await 到 mineEntry 回执再关窗。三条 `return false` 保持同步（没点到）。
    // 覆盖项只交给这一次调用：处理器在第一个 await 之前就读走并清掉；这里调用后再清一次，
    // 处理器提前返回（单飞守卫等）时也不会留给下一次普通点击。
    // 路由标识只跟随这一次 onclick。普通「+」没有标识，不能借用在途确认的选择。
    b.__fushiMiningOverridesOnce = confirmId == null ? miningOverrides || null
        : Object.assign({}, miningOverrides, { __fushiConfirmId: confirmId });
    b.__fushiMineConfirmedOnce = true;
    let result;
    try {
        result = typeof b.onclick === 'function' ? b.onclick() : b.click();
    } finally {
        b.__fushiMiningOverridesOnce = null;
        b.__fushiMineConfirmedOnce = false;
    }
    return Promise.resolve(result).then(value => confirmId == null || value !== false);
};

// 反馈 -K86qlwBg6：「高级制卡」的卡片字段预填。按与 fushiPopupMineEntryByIndex 相同的
// DOM 序（:scope > .entry）找到第 idx 个词条的「+」，取回它点下去会发出的 payload
// （按钮上挂的 __fushiBuildMinePayload），不点按钮、不走桥。[slot] 同上。找不到 → null。
window.fushiPopupBuildMinePayloadByIndex = async function(idx, slot = 'mine') {
    const root = __fushiRootNode();
    const first = root && root.querySelector('.entry');
    const container = first && first.parentNode;
    if (!container) return null;
    const entry = container.querySelectorAll(':scope > .entry')[idx];
    const b = entry && fushiMineButtonOfSlot(entry, slot);
    if (!b || typeof b.__fushiBuildMinePayload !== 'function') return null;
    return await b.__fushiBuildMinePayload();
};

// 拍板台 rf--UcsGta-overlay：应用外查词卡的「高级制卡」转交主窗查词页后，主窗按词条身份
// （表记 / 读音 / 命中文本）在**自己**的结果里找回同一个词条，回它的 DOM 序（与
// fushiPopupMineEntryByIndex / fushiPopupBuildMinePayloadByIndex 同一套 :scope > .entry
// 下标）。不沿用覆盖窗那边的下标：两边各查一遍，渲染时机 / 被隐藏词典过滤掉的空词条
// 不保证一致，下标错一位就制错卡。
// 尾批词条还在分片渲染（_renderInProgress）时 _entryDomIndex 还不全，回 -2，宿主等
// 下一次 popupRendered（尾批画完必发）再问；找不到回 -1。
// 覆盖窗那边的词条带了读音时，表记 + 读音必须都对上：同表记异读音（生 なま / 生 せい）
// 是另一个词条，退到「只认表记」会把预填和制卡都套到错词上（HBK-AUDIT-005）。只有
// 转交没带读音时才退到只认表记。
window.fushiPopupEntryDomIndexFor = function(expression, reading, matched) {
    if (window._renderInProgress) return -2;
    const entries = window.lookupEntries;
    const domIndex = window._entryDomIndex;
    if (!Array.isArray(entries) || !Array.isArray(domIndex)) return -1;
    const wantExpression = String(expression || '');
    const wantReading = String(reading || '');
    const wantMatched = String(matched || '');
    const tiers = [
        (e) => e.expression === wantExpression
            && (e.reading || '') === wantReading
            && (e.matched || '') === wantMatched,
        (e) => e.expression === wantExpression
            && (e.reading || '') === wantReading,
    ];
    if (!wantReading) tiers.push((e) => e.expression === wantExpression);
    for (const tier of tiers) {
        for (let i = 0; i < entries.length; i++) {
            const dom = domIndex[i];
            if (typeof dom === 'number' && dom >= 0 && entries[i] && tier(entries[i])) {
                return dom;
            }
        }
    }
    return -1;
};

// 收藏夹一键制卡：为 (expression, reading) 在当前 window.lookupEntries 里挑一个词条，
// 产出与手动点「+」**逐字段相同**的制卡 payload（释义 HTML / 单词典释义 / 频率 / 音调 /
// 单词音频 / 外字媒体），但**不点任何按钮、不画任何 UI、不走桥**——落卡由 Dart 批量
// 流程自己做（它还要配句子音频 / 视频片段）。
//
// 选词条（下标是 lookupEntries 下标，与 buildMinePayload 的 entryIndex 同一套）：
//   ① 表记 + 读音都相同；② 仅表记相同；③ 第一条。每一档都优先「至少有一条释义」
//   的词条——没有释义的词条弹窗里根本不渲染，拿它制卡是一张空卡。
// 没有任何词条时回 null（Dart 据此把这一条记为「词典里没有这个词」）。
window.fushiPopupBuildMinePayloadFor = async function(expression, reading) {
    const entries = window.lookupEntries;
    if (!Array.isArray(entries) || entries.length === 0) return null;
    const hasVisibleGlossary = (entry) => Array.isArray(entry && entry.glossaries)
        && entry.glossaries.length > 0;
    const wantExpression = String(expression || '');
    const wantReading = String(reading || '');
    const tiers = [
        (e) => e.expression === wantExpression
            && (e.reading || '') === wantReading,
        (e) => e.expression === wantExpression,
        () => true,
    ];
    let idx = -1;
    for (const matches of tiers) {
        idx = entries.findIndex(e => e && matches(e) && hasVisibleGlossary(e));
        if (idx < 0) idx = entries.findIndex(e => e && matches(e));
        if (idx >= 0) break;
    }
    if (idx < 0) return null;
    const entry = entries[idx];
    const payload = await buildMinePayload(
        entry.expression, entry.reading, entry.frequencies, entry.pitches,
        entry.rules, entry.matched, idx, '');
    payload.entryIndex = idx;
    return payload;
};

// TODO-1325 #5 part1：多词条焦点导航（上/下一条词条跳转）。一次查询可能返回多个词条
// (.entry)，每条自成一栏（读音 + 词典释义）。这里提供纯 JS + CSS 的「当前词条」焦点指示：
// 给每条打 data-fushi-entry-index，给当前条加 .entry-current（popup.css 用
// .entry-current .entry-header::before 画 #1a73e8 蓝三角，零字体依赖，与折叠三角同法），并
// scrollIntoView 进视口。Dart 焦点驱动（阅读器 caret 管线 → DictionaryPopupWebViewState.
// focusEntryMove → 这里）按 next/prev 调用。与逐字光标 fushiCaret 正交：只移动词条级指示与
// 视口，绝不触碰 caret ring；用户决策「咱们没有前进后退·咱们是嵌套查词」，故不做历史栈。
(function() {
    const CONTAINER_ID = 'entries-container';
    const CURRENT_CLASS = 'entry-current';

    // DOM 顺序的全部词条 <div.entry>（container 的直接子节点）。
    function listEntries() {
        const container = __fushiContainer();
        if (!container) return [];
        return Array.prototype.slice.call(
            container.querySelectorAll(':scope > .entry'));
    }

    // 给每条打 data-fushi-entry-index（0-based，DOM 顺序），返回词条数组。每次导航前重建，
    // 兼容增量渲染后词条集合变化。
    function indexEntries() {
        const entries = listEntries();
        for (let i = 0; i < entries.length; i++) {
            entries[i].setAttribute('data-fushi-entry-index', String(i));
        }
        return entries;
    }

    // 当前 .entry-current 的下标；无当前项返回 -1。
    function currentIndex(entries) {
        for (let i = 0; i < entries.length; i++) {
            if (entries[i].classList.contains(CURRENT_CLASS)) return i;
        }
        return -1;
    }

    // 把 node 所在的每一层纵向滚动表面滚回顶部。只在弹窗自己的文档 / shadow 树内走：
    // 遇到 ShadowRoot（扩展里弹窗挂在宿主页的 shadow host 下）就停，绝不去滚宿主网页。
    function scrollOwnSurfacesToTop(node) {
        let el = node ? node.parentNode : null;
        while (el && el.nodeType === 1) {
            if (el.scrollTop > 0) el.scrollTop = 0;
            el = el.parentNode;
        }
        // el 停在 Document（in-app：整份文档就是弹窗）或 ShadowRoot（扩展）上。只有前者
        // 才把文档滚动表面也归零。
        if (el && el.nodeType === 9) {
            const surface = el.scrollingElement || el.documentElement;
            if (surface && surface.scrollTop > 0) surface.scrollTop = 0;
        }
    }

    // 只切「当前词条」标记，不动滚动位置。
    function markCurrent(entries, index) {
        for (let i = 0; i < entries.length; i++) {
            if (i === index) entries[i].classList.add(CURRENT_CLASS);
            else entries[i].classList.remove(CURRENT_CLASS);
        }
    }

    // 把焦点落到下标 index 的词条：切 .entry-current 并把词条开头对齐到视口顶部。
    // 反馈 3LdKiAjwWa：旧实现 scrollIntoView({block:'nearest'})——比视口高的词条只滚最小
    // 距离，停在上一条释义中间；回到第 0 条也只把它滚进视口，到不了结果区最顶（词条之前
    // 还有汉字卡等头部）。对齐 Yomitan：切词定位到词条开头（block:'start'，留白由
    // .entry 的 scroll-margin-top 给），第 0 条直接回到整个结果区最顶。index 越界即无
    // 操作交由调用方（这里只在合法下标调用）。
    function applyCurrent(entries, index) {
        markCurrent(entries, index);
        const target = entries[index];
        if (!target) return;
        if (typeof window.__fushiNavNoteEntry === 'function') window.__fushiNavNoteEntry(index);
        __fushiBeginReadingJump();
        if (index === 0) {
            scrollOwnSurfacesToTop(target);
        } else if (target.scrollIntoView) {
            target.scrollIntoView({ block: 'start', inline: 'nearest' });
            __fushiAnchorJumpTarget(target);
        }
    }

    // 聚焦指定下标的词条（越界夹到 [0, n-1]）。返回 'moved'（已聚焦）/ 'blocked'（无词条）。
    function focusEntry(index) {
        const entries = indexEntries();
        if (entries.length === 0) return 'blocked';
        let target = index | 0;
        if (target < 0) target = 0;
        if (target > entries.length - 1) target = entries.length - 1;
        applyCurrent(entries, target);
        return 'moved';
    }

    // 相对移动：'next'/'down'/'forward' → 下一条；其余（'prev'/'up'/'backward'）→ 上一条。
    // 到边界返回 'blocked'（不回绕）。首次无当前项时，next 落第 0 条、prev 落最后一条。
    function moveEntry(direction) {
        const entries = indexEntries();
        if (entries.length === 0) return 'blocked';
        const forward = direction === 'next' || direction === 'down'
            || direction === 'forward';
        const cur = currentIndex(entries);
        let next;
        if (cur < 0) {
            next = forward ? 0 : entries.length - 1;
        } else {
            next = forward ? cur + 1 : cur - 1;
        }
        if (next < 0 || next > entries.length - 1) return 'blocked';
        applyCurrent(entries, next);
        return 'moved';
    }

    // 清除当前词条焦点（保留 data-fushi-entry-index），返回词条数。
    function resetEntry() {
        const entries = indexEntries();
        for (let i = 0; i < entries.length; i++) {
            entries[i].classList.remove(CURRENT_CLASS);
        }
        return entries.length;
    }

    window.fushiFocusDictionaryEntry = focusEntry;
    window.fushiFocusDictionaryEntryMove = moveEntry;
    window.fushiFocusDictionaryEntryReset = resetEntry;
    // 跳到某本词典时，标记跟到它所在的词条上（滚动由词典跳转自己做）。
    window.__fushiMarkDictionaryEntry = (index) => markCurrent(indexEntries(), index);
})();

// 「自动展开」的单位是「行」，不是「本」：展开数 = window.autoExpandRows × 该词条有效列数。
// 历史设计里它是绝对本数 N，与 --dict-columns 的 N 列 masonry 毫无关联，于是 N 不是列数的整数倍
// 时顶部就参差——比如 1 本展开 + 2 列，展开卡独占第 0 列变很高，剩下的折叠条因第 1 列还是 0 高
// 全堆到第 1 列，「一张大卡 vs 一摞折叠条」。改成按行计数后展开数天生跟随列数，顶部永远是整行。
//
// cols 与 masonry 的 `cols = Math.min(configured, items.length)`（layoutMasonry）严格同源：
// 都用 dictColumns()（= 视口收敛后的 effectiveDictColumns()）再对该词条实际卡片数封顶，所以
// 词典数 < 列数时不会凭空展开不存在的卡。默认列数 1 时 rows × 1 === 旧的绝对本数，老用户零改变。
function autoExpandCount(totalDicts) {
    const rows = window.autoExpandRows ?? 1;
    if (!(rows > 0)) return 0;
    const total = Number.isFinite(totalDicts) && totalDicts > 0 ? totalDicts : 1;
    const cols = Math.max(1, Math.min(dictColumns(), total));
    return rows * cols;
}

// TODO-845: `dictIdx` is the dictionary's global position within an entry's
// glossary body (0-based); `totalDicts` is that entry's total block count, needed
// to cap the effective column count the same way masonry does. The popup
// auto-expands the leading `autoExpandCount(totalDicts)` blocks even when
// collapseDictionaries is on (default 1 row = the historical "only the first
// dictionary expanded" behaviour at the default single column).
//
// BUG-1264: per-dictionary collapse OUTRANKS auto-expand. `collapsedDictionaryNames`
// is an explicit per-book decision the user made in 词典管理 (one tap per row);
// autoExpandRows is a bulk default for the books that carry no such decision.
// Ranking the bulk default first made the per-book toggle a no-op for the leading
// rows x columns blocks -- at the shipped 3 rows x 3 columns that silently ignored
// the flag on the first NINE dictionaries, i.e. "I collapsed it and it still opens".
// So the per-dict flag short-circuits both auto-expand and the global switch; a
// non-collapsed block still follows the old rule (auto-expanded, or global collapse
// off). Users can still open a collapsed block by hand -- <details> stays clickable.
// 每本词典一份 <style>（BUG-2039 ②）。词典样式的选择器本来就是 `[data-dictionary="名"]`
// 全局作用域，与它挂在哪个块里无关；旧实现却给**每个词典块**都塞一份逐字相同的
// <style>——N 词条 × M 词典就是 N×M 个样式表，每插一个都让整个文档样式失效、下一次
// 布局读（masonry 量高）就得把全部卡片重算一遍，尾批越长越慢。现在按词典名去重：
// 首次见到就建一个挂到 head（扩展是 shadow root），文本变了（设置改了 compact / 词典
// CSS 换了）就地改 textContent。层叠顺序必须与旧位置等价：基础 popup.css（更早）<
// 词典样式 < 用户自定义 CSS（applyCustomCSS 追加在末尾）——所以同一容器里若已有
// `style.fushi-custom-css`，新样式插在它前面，否则追加到末尾。
const __fushiDictStyleNodes = new Map();
const __fushiDictStyleSources = new WeakMap();
let __fushiLastDictTheme;
function __fushiRefreshDictTheme() {
    const theme = __dictSandboxHostTheme();
    if (theme === __fushiLastDictTheme) return;
    __fushiLastDictTheme = theme;
    applyDictTreeTheme(__fushiOverlayParent(), theme, true);
    for (const [name, node] of __fushiDictStyleNodes) {
        const source = __fushiDictStyleSources.get(node);
        if (!node.isConnected || !source || !source.dictStyle) continue;
        const text = source.base + '\n' + __fushiHostedDictCss(stripDictCssRemoteRefs(source.dictStyle), name, theme);
        if (node.textContent !== text) node.textContent = text;
    }
    applyCustomCSS();
    for (const frames of [__dictSandboxFrames, __dictSandboxExtensionFrames]) {
        for (const frame of frames) {
            if (!frame.isConnected) frames.delete(frame);
            else __dictSendTheme(frame, __dictSandboxHostTheme(frame));
        }
    }
}
// 每本词典一个专属类名，挂在它的 [data-dictionary] 容器上，并折进词典样式的作用域前缀。
// 浏览器跳过无关规则靠的是「祖先里有没有这个类名 / id / 属性名」，不看属性值；弹窗里每个
// 节点都在某个 data-dictionary 里，只写 [data-dictionary="甲"] 时，甲的每条规则都要在
// 乙、丙……的全部节点上逐个试配（38 本词典、3 万节点实测试配约 1800 万次）。带上类名后
// 别的词典的规则一步就排除。:where() 不计特异度，层叠结果与原前缀相同。
const __fushiDictScopeClasses = new Map();
function __fushiDictScopeClass(dictName) {
    let name = __fushiDictScopeClasses.get(dictName);
    if (name === undefined) {
        name = `fushi-dict-scope-${__fushiDictScopeClasses.size + 1}`;
        __fushiDictScopeClasses.set(dictName, name);
    }
    return name;
}
function __fushiHostedDictCss(css, dictName, theme) {
    return hostedDictCss(css, dictName, theme, dictName === null
        ? undefined
        : `[data-dictionary="${dictName}"]:where(.${__fushiDictScopeClass(dictName)})`);
}

function __fushiDictStyleParent() {
    return window.__fushiRoot || document.head || document.body;
}
function __fushiFirstCustomCssNode(parent) {
    const children = parent && parent.children;
    if (!children) return null;
    for (const child of children) {
        if (child.classList && child.classList.contains('fushi-custom-css')) return child;
    }
    return null;
}
function ensureDictionaryStyle(dictName, styleText) {
    // 静态词条也会独立渲染，不能依赖稍后的 M3E 后处理才订阅明暗。
    __fushiObserveM3eToneHosts();
    const parent = __fushiDictStyleParent();
    let node = __fushiDictStyleNodes.get(dictName);
    if (node && node.parentNode !== parent) {
        try { node.remove(); } catch (_) { /* 已被换掉的 realm 根 */ }
        node = null;
    }
    if (!node) {
        node = el('style', { className: 'fushi-dict-style', textContent: styleText });
        node.setAttribute('data-dictionary', dictName);
        const anchor = __fushiFirstCustomCssNode(parent);
        if (anchor && typeof parent.insertBefore === 'function') {
            parent.insertBefore(node, anchor);
        } else {
            parent.appendChild(node);
        }
        __fushiDictStyleNodes.set(dictName, node);
        return;
    }
    if (node.textContent !== styleText) node.textContent = styleText;
}

// 服务器来源小图标（Material「dns」描边版，内联 SVG，不依赖图标字体）。颜色随
// currentColor（跟 .dict-label 的字色走），aria-label / title 是来源说明。
function __fushiRemoteDictGlyph() {
    const label = window.i18nRemoteDictionarySource || 'From a paired server';
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('width', '14');
    svg.setAttribute('height', '14');
    svg.setAttribute('aria-hidden', 'true');
    const path = document.createElementNS(ns, 'path');
    path.setAttribute('fill', 'currentColor');
    // Apple 设计系统换 SF 的 cloud（同 iconSvg 的分流）。
    const appleRemote = __fushiAppleIcons() ? APPLE_ICON_PATHS.remote : null;
    if (appleRemote) svg.setAttribute('viewBox', appleRemote.viewBox);
    path.setAttribute('d', appleRemote ? appleRemote.d : 'M19 15v4H5v-4h14m1-2H4c-.55 0-1 .45-1 1v6c0 .55.45 1 1 1h16c.55 0 1-.45 1-1v-6c0-.55-.45-1-1-1zM7 18.5c-.82 0-1.5-.67-1.5-1.5s.68-1.5 1.5-1.5 1.5.67 1.5 1.5-.67 1.5-1.5 1.5zM19 5v4H5V5h14m1-2H4c-.55 0-1 .45-1 1v6c0 .55.45 1 1 1h16c.55 0 1-.45 1-1V4c0-.55-.45-1-1-1zM7 8.5c-.82 0-1.5-.67-1.5-1.5S6.18 5.5 7 5.5s1.5.68 1.5 1.5S7.83 8.5 7 8.5z');
    svg.appendChild(path);
    const glyph = el('span', { className: 'dict-remote-glyph', title: label });
    glyph.setAttribute('role', 'img');
    glyph.setAttribute('aria-label', label);
    glyph.appendChild(svg);
    return glyph;
}

// BUG-6046：MDict 一个 headword 下可以有多条记录，有的记录渲染出来什么都没有（只有
// <script> / <link> 的占位记录）。照样画出来就是一个空的「1.」。这类记录连同序号收起；
// 判据只看渲染结果有没有可见文字或媒体，不认任何词典。带脚本的记录先按静态副本判，
// 沙箱跑完词典脚本后按它回报的 empty 更正（__dictSandboxHandleMessage）。
const __FUSHI_GLOSSARY_MEDIA =
    'img,svg,video,audio,canvas,object,embed,picture,math,input,select,textarea,button,iframe:not(.dict-script-sandbox)';

// 静态判据比沙箱保守：还没上屏量不了高度，所以带 class / style / id 的元素（可能靠样式表
// 画出色块、图标）一律当作有内容，只收起真正光秃秃的记录。
function __fushiGlossaryNodeEmpty(root) {
    if (root.querySelector(__FUSHI_GLOSSARY_MEDIA)) return false;
    for (const element of root.querySelectorAll('[class],[style],[id]')) {
        if (element.closest('.dict-script-sandbox')) continue;
        if (!/^(?:LINK|META|SCRIPT|STYLE|TEMPLATE|NOSCRIPT)$/.test(element.tagName)) return false;
    }
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        const parent = node.parentElement;
        if (parent && parent.closest(__FUSHI_NON_RENDERED_TEXT_HOSTS)) continue;
        if (/\S/.test(node.data)) return false;
    }
    return true;
}

function __fushiApplyGlossaryEmpty(content, empty) {
    const item = content.parentElement;
    if (!item) return;
    // 有释义标签（词性等）的记录不算空：标签本身就是要给人看的内容。
    const hide = empty && !item.querySelector(':scope > .glossary-tags');
    item.toggleAttribute('data-fushi-empty-record', hide);
    item.style.display = hide ? 'none' : '';
    const list = item.parentElement;
    if (list && list.tagName === 'OL') {
        // 只剩一条可见时不编号，和单条记录的排法一致。
        const visible = [...list.children].filter((li) => !li.hasAttribute('data-fushi-empty-record')).length;
        list.style.listStyle = visible <= 1 ? 'none' : '';
        list.style.paddingInlineStart = visible <= 1 ? '0' : '';
    }
    __fushiArticleSyncEmpty();
}

// 词典翻阅的整条阅读：这条词条的记录按 BUG-6046 的同一判据全被收起时，阅读区不能只剩
// 空白——放一行「本条无可显示的内容」（文案由宿主随 __fushiSetArticle 下发）；有记录
// 后来又显示出来（脚本晚填内容）就撤掉。查词弹窗不走这段。
// 整条阅读里直接画在主文档的词典正文（没有脚本的词典；有脚本的在沙箱载好前先垫的静态副本）也要
// 清整页底色，而且要赶在第一次绘制之前——不然切换词条时那根柱子会闪一下。
const __fushiArticleBodies = new Set();
const __fushiArticleClearedBackgrounds = [];

// 正文先藏着（占位不变），底色清好、字体就绪再一次亮出来：没有脚本的词典等主文档的字体；有脚本的
// 等沙箱（__dictSandboxReveal）。沙箱起不来或迟迟不报，就亮出静态副本兜底。
function __fushiArticleTrackBody(wrapper) {
    if (!window.__fushiArticle) return;
    __fushiArticleBodies.add(wrapper);
    const sandboxed = __dictSandboxPendingWrappers.has(wrapper);
    wrapper.style.visibility = 'hidden';
    setTimeout(() => __fushiArticleShowBody(wrapper), sandboxed ? 3000 : 1000);
    if (sandboxed) return;
    const prepare = () => {
        if (!__fushiArticleBodies.has(wrapper)) return;
        // 还没挂进文档就取不到样式：等到要画的那一帧（rAF 在绘制之前）。
        if (!wrapper.isConnected) {
            requestAnimationFrame(prepare);
            return;
        }
        __dictClearPageBackground(
            wrapper, document.documentElement.getAttribute('data-theme'), __fushiArticleClearedBackgrounds);
        if (window.__fushiArticle?.vertical) {
            __fushiArticleNoteOrientation(wrapper, __fushiArticleStaticVertical(wrapper));
        }
        void wrapper.offsetHeight; // 排版才知道要用哪些字体
        if (!document.fonts || document.fonts.status !== 'loading') {
            __fushiArticleShowBody(wrapper);
            return;
        }
        const show = () => __fushiArticleShowBody(wrapper);
        document.fonts.ready.then(show, show);
    };
    queueMicrotask(prepare);
}

// 不进沙箱的正文自己是不是竖排：去掉阅读区给的竖排再看，竖排元素装着一半以上的文字才算。
function __fushiArticleStaticVertical(wrapper) {
    const container = wrapper.closest('#entries-container');
    const had = container?.classList.contains('fushi-article-vertical');
    if (had) container.classList.remove('fushi-article-vertical');
    const total = wrapper.textContent.length;
    const queue = [wrapper];
    let vertical = false;
    for (let seen = 0; queue.length && seen < 400 && !vertical; seen++) {
        const el = queue.shift();
        if (/^(?:vertical|sideways)/.test(getComputedStyle(el).writingMode || '')) {
            vertical = el.textContent.length * 2 >= total;
        } else {
            queue.push(...el.children);
        }
    }
    if (had) container.classList.add('fushi-article-vertical');
    return vertical;
}

// 换词条：宿主在重渲染之前调。正显示着的那个正文容器原地留下（位置、滚动不变，脱离排版流），
// 前面插一个空的新容器给新的一条；新的亮出来再撤旧的（__fushiArticleReleaseHeld）——不然每次切换
// 都先空白半秒。旧容器一步都不挪：frame 一换父节点就会重新加载。
let __fushiArticleRenderedVertical = null;
window.__fushiArticleHold = function () {
    const state = window.__fushiArticle;
    const container = state && __fushiContainer();
    if (!container) return;
    const sameLayout = __fushiArticleRenderedVertical === state.declaredVertical;
    __fushiArticleRenderedVertical = state.declaredVertical;
    // 新的一条：重新从词典声明的排向起步（上一条可能是横排的附录）。
    state.vertical = state.declaredVertical;
    const settle = () => {
        // 这次没有要等的正文（空结果、出错）：不能把上一条一直盖在上面。
        const waiting = [...__fushiArticleBodies].some(
            (body) => body.isConnected && body.style.visibility === 'hidden');
        if (!waiting) __fushiArticleReleaseHeld();
    };
    if (__fushiArticleHeld) {
        // 连着切换、上一次还没好：留在上面的仍是最后一条看得见的。
        clearTimeout(__fushiArticleHeld.timer);
        __fushiArticleHeld.timer = setTimeout(__fushiArticleReleaseHeld, 3500);
        __fushiArticleApplyLayout();
        queueMicrotask(settle);
        return;
    }
    const body = container.querySelector('.glossary-content');
    if (!sameLayout || !body) {
        __fushiArticleApplyLayout();
        return;
    }
    const at = body.getBoundingClientRect();
    const left = container.scrollLeft, top = container.scrollTop;
    const width = container.offsetWidth, height = container.offsetHeight;
    // 两个容器同一个 id：词典样式与阅读样式都按 #entries-container 写。新的在文档里排在前面，
    // 按 id 找到的就是它。
    const fresh = container.cloneNode(false);
    container.before(fresh);
    container.classList.add('fushi-article-held');
    container.setAttribute('aria-hidden', 'true');
    container.inert = true;
    container.style.cssText += `;position:fixed;left:0;top:0;margin:0;box-sizing:border-box;` +
        `width:${width}px;height:${height}px;max-width:none;max-height:none;min-height:0;` +
        `pointer-events:none;z-index:1`;
    container.scrollLeft = left;
    container.scrollTop = top;
    // 按正文本身对回原位：页面可能有 zoom（按比例折算），外边距合并脱离排版流后也不一样。
    const now = body.getBoundingClientRect();
    const ratio = width > 0 ? container.getBoundingClientRect().width / width || 1 : 1;
    container.style.left = `${(at.left - now.left) / ratio}px`;
    container.style.top = `${(at.top - now.top) / ratio}px`;
    __fushiArticleApplyLayout();
    // 盯着容器的观察器跟到新容器上。
    if (__fushiContentResizeObserver) {
        __fushiContentResizeObserver.unobserve(container);
        __fushiContentResizeObserver.observe(fresh);
    }
    if (__fushiM3eObserver) __fushiObserveM3eToneHosts();
    __fushiArticleHeld = { layer: container, timer: setTimeout(__fushiArticleReleaseHeld, 3500) };
    queueMicrotask(settle);
};

// 换主题：还原再按新主题重算。
function __fushiArticleSyncBackgrounds() {
    __dictRestorePageBackground(__fushiArticleClearedBackgrounds);
    const theme = document.documentElement.getAttribute('data-theme');
    for (const wrapper of __fushiArticleBodies) {
        if (wrapper.isConnected) __dictClearPageBackground(wrapper, theme, __fushiArticleClearedBackgrounds);
        else __fushiArticleBodies.delete(wrapper);
    }
}

function __fushiArticleSyncEmpty() {
    const state = window.__fushiArticle;
    const container = document.getElementById('entries-container');
    const existing = document.getElementById('fushi-article-empty');
    if (!state || !container) {
        if (existing) existing.remove();
        return;
    }
    const records = [...container.querySelectorAll('.glossary-content')]
        .filter((content) => !content.closest('#fushi-article-empty'));
    const allEmpty = records.length > 0 && records.every((content) =>
        content.parentElement && content.parentElement.hasAttribute('data-fushi-empty-record'));
    if (!allEmpty || !state.emptyLabel) {
        if (existing) existing.remove();
        return;
    }
    if (existing) {
        existing.textContent = state.emptyLabel;
        return;
    }
    const notice = document.createElement('div');
    notice.id = 'fushi-article-empty';
    notice.className = 'fushi-article-empty';
    notice.textContent = state.emptyLabel;
    container.insertBefore(notice, container.firstChild);
}

function createGlossarySection(dictName, contents, dictIdx, entryIdx, totalDicts) {
    const details = el('details', { className: 'glossary-group' });
    // BUG-2158：折叠是**三态**，优先级 显式展开 > 显式折叠 > 继承。
    //
    // 修复前只有 collapsedDictionaryNames 一个名单，「不在名单里」既表示「用户要
    // 展开」又表示「用户没表态」。两者在这里的行为天差地别：没表态时
    // `window.collapseDictionaries`（默认 true）会把它关掉，于是用户在设置页点
    // 「展开」的那些词典，只要落在自动展开窗口之外就照样是关的——他点了个寂寞。
    // 现在多一个 expandedDictionaryNames 名单专门表达「用户要展开」，它压过
    // 自动展开窗口和全局开关。
    const perDictExpanded = (window.expandedDictionaryNames || []).includes(dictName);
    const perDictCollapsed = (window.collapsedDictionaryNames || []).includes(dictName);
    const autoExpandN = autoExpandCount(totalDicts);
    const autoExpanded = dictIdx < autoExpandN;
    if (perDictExpanded) {
        details.open = true;
    } else if (!perDictCollapsed && (autoExpanded || !window.collapseDictionaries)) {
        details.open = true;
    }
    __fushiRestoreOpen(details, __fushiViewKey(entryIdx, dictName));

    const summary = el('summary', { className: 'dict-label' });
    summary.appendChild(el('span', { className: 'dict-name', textContent: __fushiDictDisplayName(dictName) }));
    // 释义来自已配对服务器（宿主合并结果时给服务器那份打 `remote: true`）：词典名旁
    // 一枚服务器小图标，悬停说明来源。没有这个标记（本机释义、浏览器扩展、旧宿主）
    // 时什么都不画，渲染与以前逐像素一致。
    if (Array.isArray(contents) && contents.some(c => c?.remote === true)) {
        summary.appendChild(__fushiRemoteDictGlyph());
    }
    details.appendChild(summary);

    let longPressTimer = null;
    // 本次指针按下是否已经被长按（选词典）消费。只由指针长按计时器置位——键盘 / 手柄
    // 长按（__fushiDictLongPress）直接调 toggleSelection，没有随后的 click 要吞，
    // 置位反而会把下一次真点击误吞（ZdghRxjVCm）。
    let longPressed = false;
    const toggleSelection = () => {
        const selected = selectedDictionaries[entryIdx];
        selected?.label.classList.remove('selected');
        if (selected?.name === dictName) {
            delete selectedDictionaries[entryIdx];
        } else {
            selectedDictionaries[entryIdx] = { name: dictName, label: summary };
            summary.classList.add('selected');
        }
    };
    summary.__fushiToggleSelection = toggleSelection;
    if (__fushiKeptView && __fushiKeptView.selected.get(entryIdx) === dictName) {
        __fushiKeptView.selected.delete(entryIdx);
        toggleSelection();
    }
    window.__fushiDictLongPress = (summaryEl) => {
        const toggle = summaryEl?.__fushiToggleSelection;
        if (typeof toggle !== 'function') return false;
        toggle();
        return true;
    };
    const fireLongPress = () => {
        longPressed = true;
        toggleSelection();
    };
    summary.addEventListener('touchstart', (e) => {
        longPressed = false;
        longPressTimer = setTimeout(fireLongPress, 500);
    }, { passive: true });
    summary.addEventListener('touchend', (e) => {
        clearTimeout(longPressTimer);
        if (longPressed) e?.preventDefault?.();
    });
    summary.addEventListener('touchmove', () => clearTimeout(longPressTimer));
    // BUG-2447：`<summary>` 是查词弹窗里唯一「鼠标点一下就会拿到 DOM 焦点」的元素——
    // 按钮与链接在 macOS WebKit 下按平台惯例 `isMouseFocusable` 恒为 false，释义正文与
    // 留白根本不可聚焦。而节点一旦获得焦点，WebKit 就让承载它的 WKWebView 成为窗口的
    // first responder，此后 `keyDown:` 全部进 WebKit，FlutterViewController 再也收不到
    // 按键。macOS 上**没有任何东西能把 first responder 还回来**：Flutter 引擎的平台视图
    // 层（FlutterMutatorView / FlutterPlatformViewController）整层没有 firstResponder
    // 代码，`PageFocusOwnership.reclaim` 只动 Flutter 自己的焦点树，而 Windows 那条兜底
    // （fork 的 custom_platform_view 每次 onPointerDown 都 requestFocus）依赖 WebView2 的
    // 无窗口合成、在真原生 WKWebView 上并不存在。于是「展开/折叠一次词典分组」之后宿主
    // 页面的快捷键整条失效，只剩 JS 桥里宿主显式转发的那两三个动作还活着——BUG-1269 当年
    // 补的正是那条桥，它按构造覆盖不到其余绑定。
    //
    // 取消 mousedown 的默认动作即掐断「点击 → 节点获焦」这一步，而 `<details>` 的开合是
    // `click` 的 activation behavior，与 mousedown 的默认动作无关，照常发生；Tab 聚焦也
    // 不受影响（只有**鼠标**聚焦是 mousedown 的默认动作）。只对主键生效：非主键本就不
    // 参与聚焦，中键/右键要原样留给弹窗输入桥的 `Mouse<n>` 转发判定。
    summary.addEventListener('mousedown', (e) => {
        longPressed = false;
        longPressTimer = setTimeout(fireLongPress, 500);
        if (e && e.button === 0) e.preventDefault();
    });
    summary.addEventListener('mouseup', () => clearTimeout(longPressTimer));
    summary.addEventListener('mouseleave', () => clearTimeout(longPressTimer));
    // ZdghRxjVCm：长按与单击是同一次按下的两种结局，只能二选一。`<details>` 的展开 /
    // 折叠是 `<summary>` 上 click 的 activation behavior——鼠标长按松开后照样派发
    // click（触屏由上面 touchend 的 preventDefault 掐掉合成 click，鼠标没有对应的
    // 一步），于是长按选完词典又把它折叠了。这里在 click 上认领：本次按下已被长按
    // 消费就取消默认动作（不开合），并复位，下一次单击照常开合。
    summary.addEventListener('click', (e) => {
        if (longPressed) {
            longPressed = false;
            e?.preventDefault?.();
            return;
        }
        // 粘顶的标题：开合要保住标题在屏幕上的位置与分列，由下面的函数接管这次开合。
        if (e && __fushiToggleStuckDictionary(details, summary)) {
            e.preventDefault?.();
            e.__fushiStuckHeaderToggled = true;
        }
    });
    
    const dictWrapper = document.createElement('div');
    dictWrapper.setAttribute('data-dictionary', dictName);
    dictWrapper.classList.add(__fushiDictScopeClass(dictName));
    const compactCss = window.compactGlossaries ? `
        ul[data-sc-content="glossary"],
        ol[data-sc-content="glossary"],
        .glossary-list {
            list-style: none;
            padding-left: 0;
            margin: 0;
        }
        ul[data-sc-content="glossary"] > li,
        ol[data-sc-content="glossary"] > li,
        .glossary-list > li {
            display: inline;
        }
        ul[data-sc-content="glossary"] > li::after,
        ol[data-sc-content="glossary"] > li::after,
        .glossary-list > li::after {
            content: " | ";
            opacity: 0.6;
        }
        ul[data-sc-content="glossary"] > li:last-child::after,
        ol[data-sc-content="glossary"] > li:last-child::after,
        .glossary-list > li:last-child::after {
            content: "";
        }
    ` : '';
    
    const dictStyle = window.dictionaryStyles?.[dictName] ?? '';
    let styleText = `
        [data-dictionary="${dictName}"] {
            color: var(--text-color);
            ${compactCss}
        }
    `.trim();
    const base = styleText;
    if (dictStyle) {
        styleText += '\n' + __fushiHostedDictCss(stripDictCssRemoteRefs(dictStyle), dictName, __dictSandboxHostTheme());
    }
    ensureDictionaryStyle(dictName, styleText);
    __fushiDictStyleSources.set(__fushiDictStyleNodes.get(dictName), { base, dictStyle });

    const termTags = [...new Set(parseTags(contents[0]?.termTags))];
    const renderContent = (parent, content) => {
        if (typeof content === 'string') {
            try {
                renderStructuredContent(parent, JSON.parse(content), null, dictName);
            } catch {
                if (/<[a-z][\s\S]*>/i.test(content)) {
                    const wrapper = el('div');
                    // BUG-3762：词典 HTML 不再原样进主文档。带脚本的进沙箱 iframe，
                    // 其余净化后留在这里（事件属性 / 危险 URL / 外部请求都去掉）。
                    if (dictHtmlHasScript(content)) {
                        mountDictScriptSandbox(wrapper, content, dictName);
                    } else {
                        wrapper.replaceChildren(dictHtmlFragment(content, dictName));
                    }
                    parent.appendChild(wrapper);
                    __fushiArticleTrackBody(wrapper);
                } else {
                    renderStructuredContent(parent, content, null, dictName);
                }
            }
        } else {
            renderStructuredContent(parent, content, null, dictName);
        }
    };
    
    const termTagsRow = createGlossaryTags(termTags);
    if (termTagsRow) {
        dictWrapper.appendChild(termTagsRow);
    }
    
    if (contents.length > 1) {
        const ol = el('ol');
        let prevTags = null;
        contents.forEach((item) => {
            const li = el('li');
            const parsedTags = parseTags(item.definitionTags).filter(tag => !NUMERIC_TAG.test(tag));
            const posTags = [...new Set(parsedTags.filter(isPartOfSpeech))].sort();
            const currentTags = JSON.stringify(posTags);
            const filteredTags = parsedTags.filter(tag => !isPartOfSpeech(tag) || !(prevTags !== null && prevTags === currentTags));
            const tags = createGlossaryTags(filteredTags);
            if (tags) {
                li.appendChild(tags);
            }
            const content = el('div', { className: 'glossary-content' });
            tagGlossaryContent(content, entryIdx, item.glossaryIndex);
            renderContent(content, item.content);
            li.appendChild(content);
            ol.appendChild(li);
            __fushiApplyGlossaryEmpty(content, __fushiGlossaryNodeEmpty(content));
            prevTags = currentTags;
        });
        dictWrapper.appendChild(ol);
    } else {
        contents.forEach((item, idx) => {
            const wrapper = el('div');
            const tags = createGlossaryTags(parseTags(item.definitionTags).filter(tag => !NUMERIC_TAG.test(tag)));
            if (tags) {
                wrapper.appendChild(tags);
            }
            const content = el('div', { className: 'glossary-content' });
            tagGlossaryContent(content, entryIdx, item.glossaryIndex);
            renderContent(content, item.content);
            wrapper.appendChild(content);
            dictWrapper.appendChild(wrapper);
            __fushiApplyGlossaryEmpty(content, __fushiGlossaryNodeEmpty(content));
        });
    }
    
    details.appendChild(dictWrapper);
    // 目录来源 ①（结构化词条的词性）要原始的 definitionTags 与 glossaryIndex，不从 DOM 反推。
    // 目录关闭时不挂原始内容引用，避免查词结果在屏期间额外驻留一份 JS 对象树。
    if (__fushiIsTocFeatureEnabled()) {
        dictWrapper.__fushiTocItems = contents;
    }
    __fushiChunkLongGlossary(dictWrapper, dictName);

    // MDX 词典的条目 HTML 自带 <script>（NLT 的頻度条形图、OALDPEX 的配置界面和
    // 中文翻译开关）。它们只在沙箱 iframe 里跑（renderContent → mountDictScriptSandbox，
    // BUG-3762），主文档里不执行任何词典脚本。

    return details;
}

// TODO-833: predicate shared by every entry-render path (renderPopup first /
// rest entries + updatePopupIncremental). A term entry only earns a card when
// it has at least one *visible* glossary section, i.e. createGlossarySectionWrapper
// returns non-null. The wrapper is the single point that applies the BUG-419
// hidden-dictionary filter, so "glossaryWrapper === null" means every dictionary
// for this entry was hidden (or the entry carried no glossary at all). In that
// case header + frequency/pitch badges would render alone as an empty shell card
// (BUG-419 only stripped the body, never the shell). The frequency badge is
// redundant — the same expression's real card already carries it — so skipping
// the whole entry loses no information. Kanji cards go through buildKanjiCards()
// (a separate path) and never reach buildEntryElement, so this never affects them.
//
// Returns the prebuilt glossary wrapper (object) when the entry is renderable, or
// null when it must be skipped. buildEntryElement reuses the same wrapper so the
// hidden filter runs exactly once per entry.
function entryGlossaryWrapperOrNull(entry) {
    return createGlossarySectionWrapper(entry);
}

function buildEntryElement(entry, idx, maximumDictionaryBlocks = Infinity) {
    // TODO-833: decide first whether this entry has any visible glossary. If the
    // hidden-dictionary filter (BUG-419) removed every dictionary, this term entry
    // would otherwise render as a header-only shell with a redundant frequency
    // badge ("标题+频率徽章但正文空白"). Skip the whole card by returning null.
    const glossaryWrapper = entryGlossaryWrapperOrNull(entry);
    if (!glossaryWrapper) {
        return null;
    }

    const entryDiv = el('div', { className: 'entry' });
    // 目录 / 内容内搜索按它找回 window.lookupEntries 里的词条（DOM 序与词条序不一一对应，TODO-833）。
    entryDiv.dataset.fushiEntryIdx = String(idx);
    entryDiv.appendChild(createEntryHeader(entry, idx));

    const exprTags = createExpressionTagsSection(entry);

    const deinflection = createDeinflectionSection(entry);

    // 第二行：读音（音调线）→ 词频 → 词形 → 变形，纯文字，可换行。它是词条头的下一个兄弟，跟正文
    // 滚走；弹窗够宽时由 __fushiLayoutEntryHeads 整行并进第一行（80-entry-head.js）。
    const header = entryDiv.firstElementChild;
    const freqSection = createFrequencySection(entry.frequencies);
    const pitchSection = createPitchSection(entry.pitches, entry.reading);
    // 音调没画出读音（没有音调数据 / 只有 IPA）时，读音自己占一项。
    const plainReading = entry.reading && entry.reading !== entry.expression &&
        !(pitchSection && pitchSection.querySelector('.pronunciation-text'))
        ? el('span', { className: 'entry-reading', textContent: entry.reading }) : null;
    if (plainReading && window.__fushiLookupLanguage) plainReading.setAttribute('lang', window.__fushiLookupLanguage);
    const metaItems = [plainReading, pitchSection, freqSection, exprTags, deinflection].filter(Boolean);
    if (metaItems.length) {
        const meta = el('div', { className: 'entry-header-meta' }, metaItems);
        entryDiv.appendChild(meta);
        meta.__fushiHeader = header;
        header.__fushiHead.meta = meta;
    }
    __fushiObserveEntryHead(header);

    const { details, body, grouped, dictNames } = glossaryWrapper;
    entryDiv.appendChild(details);
    const dictionaryBlockLimit = Number.isFinite(maximumDictionaryBlocks)
        ? Math.max(0, Math.min(dictNames.length, Math.floor(maximumDictionaryBlocks)))
        : dictNames.length;
    for (let dictIdx = 0; dictIdx < dictionaryBlockLimit; dictIdx++) {
        body.appendChild(createGlossarySection(dictNames[dictIdx], grouped[dictNames[dictIdx]], dictIdx, idx, dictNames.length));
    }

    // renderPopup can ask for only the first visible dictionary block, then append
    // the remainder one block per macrotask. Keep the already-filtered/grouped plan
    // on the detached entry node so deferred work never reruns the visibility filter
    // or loses the original dictionary order. Full-build callers retain no state.
    if (dictionaryBlockLimit < dictNames.length) {
        entryDiv.__fushiDeferredGlossaryState = {
            body,
            grouped,
            dictNames,
            entryIdx: idx,
            nextDictionaryIndex: dictionaryBlockLimit,
        };
        body.__fushiExpectedCards = dictNames.length;
    }

    return entryDiv;
}

// 元数据 section 排成一行的固有宽（只读）。section 里的 chip 行（频率 / 词形 / 变形的
// .tag-row，音调的 .pitch-group）各自是「项宽之和 + 行 gap」；上下叠放的多行取最宽那行，
// display:none 的行（宽 0，如调和频率的备用行）不计。项（chip）自身不会被 flex 压缩，所以
// 这个宽与 section 当前被容器封顶成多宽无关。没有 chip 行的 section 退回自己的盒宽。
function metaSectionRowWidth(section) {
    if (!section) return 0;
    const sectionWidth = section.offsetWidth || 0;
    if (sectionWidth <= 0) return 0;
    const rows = section.querySelectorAll('.tag-row, .pitch-group');
    // 几组音调在 .pitch-list 里并排，其余分区的行是二选一（平均 / 逐本），取最宽的那行。
    const sideBySide = section.classList.contains('pitch-section');
    let widest = 0;
    let total = 0;
    for (let i = 0; i < rows.length; i++) {
        const row = rows[i];
        if (!(row.offsetWidth > 0)) continue;
        const gap = parseFloat(getComputedStyle(row).columnGap) || 0;
        let sum = 0;
        let count = 0;
        const items = row.children || [];
        for (let j = 0; j < items.length; j++) {
            const item = items[j];
            const w = item.offsetWidth || 0;
            if (w <= 0) continue;
            const st = getComputedStyle(item);
            sum += w + (parseFloat(st.marginLeft) || 0) + (parseFloat(st.marginRight) || 0);
            count++;
        }
        if (count > 1) sum += gap * (count - 1);
        if (sum > widest) widest = sum;
        total += (total > 0 ? gap : 0) + sum;
    }
    if (sideBySide && total > 0) return total;
    return widest > 0 ? widest : sectionWidth;
}

function appendNextDeferredGlossaryBlock(entryDiv) {
    const state = entryDiv && entryDiv.__fushiDeferredGlossaryState;
    if (!state || state.nextDictionaryIndex >= state.dictNames.length) return false;
    const dictIdx = state.nextDictionaryIndex;
    const dictName = state.dictNames[dictIdx];
    const section = createGlossarySection(
        dictName,
        state.grouped[dictName],
        dictIdx,
        state.entryIdx,
        state.dictNames.length,
    );
    // BUG-1727：body 已被 masonry 接管（dataset.masonryCols 在）时，既有卡片全是绝对定位、
    // body 高度被钉死——此刻 append 的静态流卡片会从 body 顶部铺开，压在旧卡片上，直到全部
    // 词典块建完 _firePopupRendered 才重排（--dict-columns>=2 且词典>=2 时整个渲染期卡片叠成
    // 一团）。先把新卡片藏好（不进流、不可见）并写好列宽，交给下面合帧的 layoutMasonry
    // 统一定位并恢复可见——中间帧彻底消失。
    if (state.body.dataset.masonryCols) {
        __fushiPrestageMasonryItem(section, state.body);
    }
    state.body.appendChild(section);
    postProcessRuby(section);
    state.nextDictionaryIndex++;
    if (state.nextDictionaryIndex >= state.dictNames.length) {
        delete entryDiv.__fushiDeferredGlossaryState;
        delete state.body.__fushiExpectedCards;
    }
    // BUG-1727：每追加一块就合帧重排（masonryRaf 去重，同帧多次调用只跑一次 layoutMasonry），
    // 不再等全部建完——新卡片在下一帧就落到自己的列位并可见。只标脏本词条的 body：
    // 其余词条的卡片没变，全量重铺是「O((词条×词典)²) 次强制回流」的来源。
    markMasonryDirty(state.body);
    scheduleMasonry();
    return true;
}

function postProcessRuby(container) {
    // Glossary bodies only: the headword carries no ruby (its reading is plain text in the head row).
    container.querySelectorAll('.glossary-content ruby').forEach(ruby => {
        // Wrap each base — a bare text node OR an element base like <rb>/<span>
        // (monolingual dicts such as 明鏡 emit element bases, not bare text) — in
        // a <span class="ruby-unit"> and pull that base's OWN <rt> into the span.
        // popup.css positions the rt absolutely (left:0/right:0/top:0) against its
        // nearest positioned ancestor AND reserves vertical room via the unit's
        // padding-top; making the per-base unit that ancestor keeps each rt
        // sized/centred over — and lifted above — its own kanji.
        //   - Multi-kanji word (one <ruby>, several base+<rt> pairs, e.g.
        //     将<rt>しょう</rt>棋<rt>ぎ</rt>): without per-base units every rt
        //     stretched to the full <ruby> width and superimposed (BUG-722).
        //   - Element base (<ruby><rb>未然形</rb><rt>みぜんけい</rt></ruby>): the
        //     old text-node-only wrap skipped the <rb>, so no .ruby-unit was made;
        //     the rt kept position:absolute;top:0 but anchored to the bare <ruby>
        //     (line-height:1, no padding-top reserve) and the reading collapsed
        //     onto the base (BUG-733). Wrapping ANY base restores the reserve.
        // Keeping the base as a live text node (bare, in place) or a live element
        // (moved whole, not flattened) preserves ruby lookup selection
        // (BUG-110/123/125/129 must not regress).
        const isEl = (n, tag) =>
            n.nodeType === Node.ELEMENT_NODE && n.tagName === tag;
        const isBlankText = (n) =>
            n.nodeType === Node.TEXT_NODE && !n.textContent.trim();
        const children = Array.from(ruby.childNodes);
        for (const node of children) {
            // A base is anything that is not a reading (<rt>), a fallback paren
            // (<rp>), or inter-token whitespace.
            if (isEl(node, 'RT') || isEl(node, 'RP') || isBlankText(node)) {
                continue;
            }
            // BUG-1098: idempotence. renderPopup calls postProcessRuby(firstEntry)
            // and then postProcessRuby(container) for the tail entries, and the
            // container CONTAINS the first entry — so entry 0's ruby is walked
            // twice. Without this guard the second pass wraps the existing
            // .ruby-unit in ANOTHER .ruby-unit, stacking a second padding-top and
            // pushing entry 0's base text down relative to every other entry.
            // An already-wrapped base is done; leave it alone.
            if (node.nodeType === Node.ELEMENT_NODE &&
                node.classList.contains('ruby-unit')) {
                continue;
            }
            const unit = document.createElement('span');
            unit.className = 'ruby-unit';
            if (node.nodeType === Node.TEXT_NODE) {
                // Bare text base: keep the text live inside the unit.
                unit.textContent = node.textContent;
                node.replaceWith(unit);
            } else {
                // Element base (<rb>/<span>/nested structured-content): move the
                // element itself into the unit so its inner text stays a live,
                // selectable node while the unit becomes the positioned per-base
                // box.
                node.replaceWith(unit);
                unit.appendChild(node);
            }
            // Move this base's own <rt> into the unit, stepping over <rp> fallback
            // parens and whitespace text nodes that sit between a base and its
            // reading.
            let sib = unit.nextSibling;
            while (sib && (isBlankText(sib) || isEl(sib, 'RP'))) {
                sib = sib.nextSibling;
            }
            if (sib && isEl(sib, 'RT')) {
                // BUG-1487: the positioned annotation box is a NEUTRAL span, not
                // the <rt>. WebKit (iOS/macOS WKWebView) force-resets `position`
                // to static on <rt> at the renderer level — measured on a real
                // WKWebView: getComputedStyle(rt).position === 'static' even
                // with display:block forced — so the whole absolute-anchor
                // scheme silently collapsed there and the reading rendered
                // inline to the RIGHT of its kanji (将しょう棋ぎ) while the
                // padding-top reserve stayed empty. Blink honoured it, which is
                // why this only ever showed up on iOS. No engine special-cases a
                // bare <span>, so .ruby-rt carries the position and the <rt>
                // survives as a semantic in-flow child — keeping ruby lookup
                // selection (selection.js closest('rt, rp'),
                // BUG-110/123/125/129) and dictionary `rt {}` custom CSS intact.
                const rtBox = document.createElement('span');
                rtBox.className = 'ruby-rt';
                unit.appendChild(rtBox);
                rtBox.appendChild(sib);
                // BUG-1778: keep the historical reading twin for DOM parity,
                // but popup.css now positions it out of flow. It must not widen
                // a one-kanji base to a long reading such as 体/からだ, because
                // that produces the visibly separated正文 shown in the report.
                // aria-hidden + user-select:none still keep it out of
                // accessibility and ruby lookup selection (BUG-110/123/125/129).
                const reserve = document.createElement('span');
                reserve.className = 'ruby-reserve';
                reserve.setAttribute('aria-hidden', 'true');
                reserve.textContent = sib.textContent;
                unit.insertBefore(reserve, unit.firstChild);
            }
        }
    });
    markTouchingRubyUnits(container);
    // design-2026-08 讨论区反馈: inline-kanji tap targets ride the same post-pass so every
    // render path that ruby-fixes a subtree (first entry, deferred tail
    // entries, incremental updates) also gets them; both passes are idempotent
    // so the double walk over entry 0 (BUG-1098) stays harmless.
    wrapExpressionInlineKanji(container);
    // M3E 暗色下词典自带浅色底的对比度修正：同样挂在这条每个渲染路径都会走的后处理上。
    // 推到下一帧做——首个词条的后处理先于 applyCustomCSS()，此刻词典样式表还没进文档，
    // 读到的计算色不是最终色。
    __fushiScheduleM3eDictTone(container);
}

/* =====================================================================
 * M3E 暗色：词典自带强制底色的对比度修正。
 *
 * 词典样式表 / 结构化内容的内联 style 常为浅色主题写死一块浅底（例句粉块、注释黄块），
 * 在 M3E 暗色卡面上就是一块刺眼的亮斑，且词典没写字色时整块继承浅色正文，几乎读不出。
 * CSS 读不到「这个元素被词典涂了什么底色」，只能在渲染后读计算色逐个改写：
 *   - 浅底（相对亮度 > 0.35、不透明度 ≥ 0.25）→ 保留色相、饱和度封顶 0.5、亮度压到
 *     0.22（贴近 surfaceContainerHigh 的明度），读起来仍是「那一块粉色例句」；
 *   - 该块里为浅底写的深色字（亮度 < 0.3）→ 同色相提亮到 0.82；继承来的字照旧继承。
 * 只改颜色，不动结构 / 字号 / 间距。只在 M3E（html.fushi-m3e 或扩展容器 .fushi-m3e）且
 * data-theme=dark 时运行；浅色主题、Apple 设计系统、墨水屏零变化。每个元素只处理一次
 * （postProcessRuby 对首个词条会走两遍）。
 *
 * HBK-AUDIT-015：调色是**可逆**的。改写前把元素原本的内联 background-color / color（值 +
 * 优先级）记在元素上，登记进 __fushiM3eTonedNodes；主题切换（宿主热更新只注入 CSS 变量 /
 * 改 data-theme / class，不重建词条）时由观察器排一帧 __fushiRetoneDictColors：先全部复原
 * 成原始内联值，再按**新**明暗重读计算色重新调色。暗→浅不再残留暗块，浅→暗也会调色；
 * 只改颜色，不重建任何节点，选区 / 焦点 / 展开状态不受影响。
 * ===================================================================== */
var __fushiM3eToneRoots = null;
var __fushiM3eToneRaf = 0;
var __fushiM3eTonedNodes = null;
var __fushiM3eObserved = null;
var __fushiM3eObserver = null;

function __fushiM3eRememberInline(node, prop) {
    const key = prop === 'color' ? '__fushiM3eOrigColor' : '__fushiM3eOrigBg';
    if (node[key]) return;
    node[key] = {
        value: node.style.getPropertyValue(prop),
        priority: node.style.getPropertyPriority(prop),
    };
    if (!__fushiM3eTonedNodes) __fushiM3eTonedNodes = new Set();
    __fushiM3eTonedNodes.add(node);
}

// 把调色写过的内联色全部还原成调色前的原值（原本没有内联值的就移除），清掉一次性标记。
function __fushiRestoreDictTone() {
    if (!__fushiM3eTonedNodes) return;
    __fushiM3eTonedNodes.forEach((node) => {
        try {
            for (const [key, prop] of [['__fushiM3eOrigBg', 'background-color'], ['__fushiM3eOrigColor', 'color']]) {
                const orig = node[key];
                if (!orig) continue;
                if (orig.value) node.style.setProperty(prop, orig.value, orig.priority);
                else if (typeof node.style.removeProperty === 'function') node.style.removeProperty(prop);
                else node.style.setProperty(prop, '');
                node[key] = null;
            }
        } catch (_) { /* 节点已脱离文档 */ }
    });
    __fushiM3eTonedNodes.clear();
}

// 清掉「已处理」标记（含只读过、没改写的节点），让下一轮按新明暗重新判定。
function __fushiClearDictToneMarks(root) {
    if (!root || !root.querySelectorAll) return;
    const all = [root, ...root.querySelectorAll('.glossary-group > div[data-dictionary], .glossary-group > div[data-dictionary] *')];
    all.forEach((n) => { n.__fushiM3eToned = false; n.__fushiM3eTextToned = false; });
}

// 排过调色的根（词条容器 / 首个词条）：主题变化时逐个重做。脱离文档的在重做时剔除。
var __fushiM3eKnownRoots = null;

// HBK-AUDIT-029：换词会整批替换词条节点；调色登记表与根集合是强引用 Set，不剔除就把每一次
// 查词的旧词条（及其整棵子树）一直留在内存里。每次排调色时剔除已脱离文档的节点——它们不会再
// 显示，也无需复原。
function __fushiPruneDetachedTone() {
    for (const set of [__fushiM3eTonedNodes, __fushiM3eKnownRoots]) {
        if (!set) continue;
        set.forEach((n) => { if (n && n.isConnected === false) set.delete(n); });
    }
}

// 主题变化后的可逆重调色：复原 → 按当前明暗重做。宿主热更新主题后也可直接调用。
// 复原不在这里同步做，而是挂起到重调那一帧开头（__fushiM3eRestorePending）：同步复原、
// 下一帧才重调，中间那一帧画出来的就是词典原色——暗色下每次滚动 / nudge 都闪一下浅底。
var __fushiM3eRestorePending = false;
function __fushiRetoneDictColors() {
    __fushiM3eRestorePending = true;
    const roots = __fushiM3eKnownRoots ? [...__fushiM3eKnownRoots] : [];
    const container = __fushiContainer();
    if (container && !roots.includes(container)) roots.push(container);
    roots.forEach((root) => {
        if (root.isConnected === false) {
            __fushiM3eKnownRoots.delete(root);
            return;
        }
        __fushiClearDictToneMarks(root);
        __fushiScheduleM3eDictTone(root);
    });
}
if (typeof window !== 'undefined') window.__fushiRetoneDictColors = __fushiRetoneDictColors;

// 观察明暗 / 主题载体（documentElement 与弹窗容器的 data-theme / class / style——宿主热更新只
// 写 CSS 变量也落在 style 上），变化时排一帧重调色。只观察属性，不观察子树：调色自己写的是
// 词条节点的内联色，不会自激。
function __fushiObserveM3eToneHosts() {
    if (typeof MutationObserver !== 'function') return;
    if (!__fushiM3eObserver) {
        __fushiM3eObserved = new WeakSet();
        let pending = 0;
        __fushiM3eObserver = new MutationObserver(() => {
            if (pending || typeof requestAnimationFrame !== 'function') return;
            pending = requestAnimationFrame(() => {
                pending = 0;
                __fushiRefreshDictTheme();
                const dark = __fushiM3eDarkSurface();
                // 明暗没变且当前也没有调过色的节点：无事可做。
                if (dark === __fushiM3eLastDark && !(dark && __fushiM3eTonedNodes && __fushiM3eTonedNodes.size)) return;
                // 调色输入没变：无事可做。滚动指示每个 scroll 事件都 classList.add
                // popup-scroll-active（类已在也照样产生 mutation 记录）、nudge 写 opacity、
                // 宽度 / zoom 注入也落在 style 上，它们都不影响颜色。
                const signature = __fushiM3eToneSignature();
                if (signature !== null && signature === __fushiM3eLastToneSignature) return;
                __fushiRetoneDictColors();
            });
        });
    }
    const opts = { attributes: true, attributeFilter: ['data-theme', 'class', 'style'] };
    for (const target of [document.documentElement, __fushiContainer()]) {
        if (!target || __fushiM3eObserved.has(target)) continue;
        __fushiM3eObserved.add(target);
        try { __fushiM3eObserver.observe(target, opts); } catch (_) { /* 不可观察：只能等宿主显式调用 */ }
    }
}
var __fushiM3eLastDark = null;
var __fushiM3eLastToneSignature = null;

// 调色依赖的全部输入拼成的签名：明暗、统一开关，以及两个主题载体上的 data-theme、去掉
// 瞬态类后的 class、与颜色相关的内联声明（CSS 变量 / *color* / background* / filter）。
// 读不出（非浏览器测试壳等）返回 null：调用方一律当作「变了」，退回照常重调。
var __FUSHI_M3E_TRANSIENT_CLASSES = ['popup-scroll-active'];
function __fushiM3eToneSignature() {
    try {
        const parts = [__fushiM3eDarkSurface() ? 'd' : 'l', __fushiDictUnifiedEnabled() ? 'u' : '-'];
        for (const host of [document.documentElement, __fushiContainer()]) {
            if (!host) { parts.push('∅'); continue; }
            parts.push(host.getAttribute('data-theme') || '');
            parts.push([...host.classList]
                .filter((c) => !__FUSHI_M3E_TRANSIENT_CLASSES.includes(c)).sort().join(' '));
            const style = host.style;
            const decls = [];
            for (let i = 0; style && i < style.length; i++) {
                const prop = style[i];
                if (prop.startsWith('--') || prop.includes('color') ||
                    prop.startsWith('background') || prop === 'filter') {
                    decls.push(prop + ':' + style.getPropertyValue(prop));
                }
            }
            parts.push(decls.sort().join(';'));
        }
        return parts.join('|');
    } catch (_) {
        return null;
    }
}

function __fushiM3eDarkSurface() {
    try {
        const container = __fushiContainer();
        if (container && container.classList && container.classList.contains('fushi-m3e')) {
            return container.getAttribute('data-theme') === 'dark';
        }
        const root = document.documentElement;
        return !!(root && root.classList && root.classList.contains('fushi-m3e') &&
            root.getAttribute('data-theme') === 'dark');
    } catch (_) {
        return false;
    }
}

function __fushiScheduleM3eDictTone(root) {
    if (!root || typeof requestAnimationFrame !== 'function' ||
        typeof getComputedStyle !== 'function') return;
    if (!__fushiM3eToneRoots) __fushiM3eToneRoots = new Set();
    __fushiM3eToneRoots.add(root);
    if (!__fushiM3eKnownRoots) __fushiM3eKnownRoots = new Set();
    __fushiM3eKnownRoots.add(root);
    __fushiPruneDetachedTone();
    __fushiObserveM3eToneHosts();
    if (__fushiM3eToneRaf) return;
    __fushiM3eToneRaf = requestAnimationFrame(() => {
        __fushiM3eToneRaf = 0;
        const roots = [...__fushiM3eToneRoots];
        __fushiM3eToneRoots.clear();
        // 重调色挂起的复原与重调落在同一帧：先复原（下面读计算色才是词典原色），再按当前
        // 明暗重做，绘制前完成，不露出中间态。
        if (__fushiM3eRestorePending) {
            __fushiM3eRestorePending = false;
            __fushiRestoreDictTone();
        }
        const dark = __fushiM3eDarkSurface();
        __fushiM3eLastDark = dark;
        __fushiM3eLastToneSignature = __fushiM3eToneSignature();
        // 词典样式统一（开着时）：颜色整体交给 popup.css 的令牌规则，暗色调色这层不再
        // 需要——先复原它写过的内联色，否则统一层量到的是调过色的值而不是词典原色。
        if (__fushiDictUnifiedEnabled()) {
            __fushiRestoreDictTone();
            roots.forEach((r) => {
                try {
                    if (r.isConnected !== false) __fushiUnifyDictStyles(r);
                } catch (e) {
                    console.error('[popup] dictionary style unify failed', e);
                }
            });
            return;
        }
        roots.forEach((r) => __fushiClearDictUnify(r));
        // 非暗色：上一轮暗色调过的颜色必须复原（不能只是「不再调色」）。
        if (!dark) { __fushiRestoreDictTone(); return; }
        roots.forEach((r) => {
            try {
                if (r.isConnected !== false) __fushiToneDictColors(r);
            } catch (e) {
                console.error('[popup] m3e dictionary tone failed', e);
            }
        });
    });
}

function __fushiParseRgb(value) {
    const m = /^rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:\s*[,/]\s*([\d.]+)(%?))?\s*\)$/
        .exec(String(value || '').trim());
    if (!m) return null;
    let a = m[4] === undefined ? 1 : parseFloat(m[4]);
    if (m[5] === '%') a /= 100;
    return { r: +m[1], g: +m[2], b: +m[3], a };
}

function __fushiRelLuminance(c) {
    const ch = (v) => {
        v /= 255;
        return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

function __fushiRgbToHsl(c) {
    const r = c.r / 255, g = c.g / 255, b = c.b / 255;
    const max = Math.max(r, g, b), min = Math.min(r, g, b);
    const l = (max + min) / 2;
    if (max === min) return { h: 0, s: 0, l };
    const d = max - min;
    const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
    let h;
    if (max === r) h = (g - b) / d + (g < b ? 6 : 0);
    else if (max === g) h = (b - r) / d + 2;
    else h = (r - g) / d + 4;
    return { h: h * 60, s, l };
}

function __fushiHslCss(h, s, l, a) {
    const hh = Math.round(h), ss = Math.round(s * 100), ll = Math.round(l * 100);
    return a < 1
        ? `hsla(${hh}, ${ss}%, ${ll}%, ${Math.round(a * 100) / 100})`
        : `hsl(${hh}, ${ss}%, ${ll}%)`;
}

function __fushiToneDictColors(root) {
    const scope = '.glossary-group > div[data-dictionary]';
    const nodes = [];
    if (root.matches && root.matches(scope)) nodes.push(root);
    root.querySelectorAll(`${scope}, ${scope} *`).forEach((n) => nodes.push(n));
    // 相 1（读）：一次读完所有计算色，再统一写，避免读写交错反复重算样式。
    const toned = [];
    for (const node of nodes) {
        if (node.__fushiM3eToned || node.tagName === 'IMG' || node.tagName === 'svg') continue;
        node.__fushiM3eToned = true;
        const bg = __fushiParseRgb(getComputedStyle(node).backgroundColor);
        if (!bg || bg.a < 0.25 || __fushiRelLuminance(bg) <= 0.35) continue;
        toned.push({ node, bg });
    }
    const textFixes = [];
    toned.forEach(({ node }) => {
        [node, ...node.querySelectorAll('*')].forEach((n) => {
            if (n.__fushiM3eTextToned) return;
            n.__fushiM3eTextToned = true;
            const fg = __fushiParseRgb(getComputedStyle(n).color);
            if (fg && __fushiRelLuminance(fg) < 0.3) textFixes.push({ n, fg });
        });
    });
    // 相 2（写）。
    toned.forEach(({ node, bg }) => {
        const hsl = __fushiRgbToHsl(bg);
        __fushiM3eRememberInline(node, 'background-color');
        node.style.setProperty('background-color',
            __fushiHslCss(hsl.h, Math.min(hsl.s, 0.5), 0.22, bg.a), 'important');
    });
    textFixes.forEach(({ n, fg }) => {
        const hsl = __fushiRgbToHsl(fg);
        __fushiM3eRememberInline(n, 'color');
        n.style.setProperty('color',
            __fushiHslCss(hsl.h, Math.min(hsl.s, 0.6), 0.82, fg.a), 'important');
    });
}

/* =====================================================================
 * 词典样式统一（M3E，按宿主开关）：导入词典的 styles.css / 结构化内容 inline style 各自
 * 写死颜色（红底词性标签、绿/蓝/红强调字、深红汉字框、彩色边框……），与 app 主题
 * 毫无关系。统一模式按**语义**把它们重映射到 ColorScheme 令牌：
 *   - 带底色的短行内元素（标签 / 徽标）→ chip：secondaryContainer / onSecondaryContainer；
 *   - 带深色底的块（或字号放大的大字框）→ block：primaryContainer / onPrimaryContainer；
 *   - 带浅色底的块（例句底纹）→ panel：surfaceContainerHighest；
 *   - 四边都描了框的短行内元素 → chip-outline：outline 描边；
 *   - 被染彩色的文字 → accent：primary；被染灰的文字 → muted：onSurfaceVariant；
 *   - 其余颜色 / 底色 / 边框色一律交给 popup.css 的统一层（继承正文色、透明底、
 *     outlineVariant 边框），字号 / 边距 / ruby / 表格 / 图片一概不动。
 * CSS 读不到「这个元素被词典涂成了什么」，所以在渲染后量一次计算样式（量的时候作用域
 * 类必须摘掉，量到的才是词典原色），把语义写成 data-fushi-dt* 属性；配色全在 popup.css
 * 里按 --md-sys-color-* 取，换强调色 / 明暗只是 CSS 变量变化，不必重新分类。
 * 不按词典名写任何特例。只有宿主明确打开（window.__fushiDictUnifiedStyle === true）才统一；
 * 关掉就摘掉作用域类，词典原样式原样回来。宿主没注入 / 浏览器扩展连不上 app = 关，与 app
 * 默认值一致（app 内由 popup_settings_injection 注入；扩展由查词响应 dictionaryUnifiedStyle
 * 经 dict-media.js applyFushiPopupCss 落到同一个全局）。
 * ===================================================================== */
const FUSHI_DICT_UNIFIED_CLASS = 'fushi-dict-unified';
// 量原色期间挂的类：popup.css 里会改写词典颜色的旧规则（暗色浅底调灰）见到它就让路，
// 否则量到的是被那条规则压过的灰色。
const FUSHI_DICT_UNIFY_MEASURING_CLASS = 'fushi-dict-unify-measuring';
// 不参与分类的节点：媒体本体与 popup 自己画的组件（它们已经吃主题令牌）。
const FUSHI_DICT_UNIFIED_SKIP = 'img, svg, svg *, canvas, video, audio, picture, '
    + '.gloss-image-background, .gloss-image-sizer, .ruby-reserve, .deinflection-tag';
// 「短」标签的字数上限：再长就是一段被涂了底色的正文，不当 chip 画。
const FUSHI_DICT_UNIFIED_CHIP_MAX_CHARS = 16;

function __fushiDictUnifiedEnabled() {
    return typeof window !== 'undefined' && window.__fushiDictUnifiedStyle === true;
}

function __fushiDictUnifiedScopes(root) {
    const scopes = [];
    if (!root) return scopes;
    if (root.matches && root.matches('.glossary-content')) scopes.push(root);
    if (root.querySelectorAll) root.querySelectorAll('.glossary-content').forEach((s) => scopes.push(s));
    return scopes;
}

// 底色是否「有意义」：近乎透明、或近白无彩（词典给整块写的白底）都不算。
function __fushiDictUnifiedSolidBg(bg) {
    if (!bg || bg.a < 0.12) return false;
    const hsl = __fushiRgbToHsl(bg);
    if (hsl.s < 0.12 && hsl.l > 0.92) return false;
    return true;
}

function __fushiDictUnifiedSameColor(a, b) {
    if (!a || !b) return false;
    return Math.abs(a.r - b.r) + Math.abs(a.g - b.g) + Math.abs(a.b - b.b) <= 12
        && Math.abs(a.a - b.a) < 0.1;
}

// 文字色语义：彩色 → accent；中灰 → muted；近黑 → plain（显式回到正文色）。
// 近白字（多半是为深色底写的）不打标，跟随所在容器的 on-color。
function __fushiDictUnifiedTextTone(color) {
    if (!color || color.a < 0.3) return null;
    const hsl = __fushiRgbToHsl(color);
    if (hsl.s >= 0.25 && hsl.l >= 0.12 && hsl.l <= 0.88) return 'accent';
    if (hsl.l > 0.88) return null;
    if (hsl.l >= 0.3) return 'muted';
    return 'plain';
}

function __fushiDictUnifiedHasFullBorder(cs) {
    for (const side of ['Top', 'Right', 'Bottom', 'Left']) {
        if (!(parseFloat(cs[`border${side}Width`]) > 0)) return false;
        const style = cs[`border${side}Style`];
        if (!style || style === 'none' || style === 'hidden') return false;
    }
    const color = __fushiParseRgb(cs.borderTopColor);
    return !!(color && color.a > 0.2);
}

const FUSHI_DICT_UNIFIED_ATTRS = ['data-fushi-dt', 'data-fushi-dt-pad', 'data-fushi-dt-before', 'data-fushi-dt-after'];

// 读相：只读计算样式，产出 [node, attr, value] 写单。调用方保证作用域类已摘掉。
function __fushiDictUnifiedClassify(scope, writes) {
    const scopeCs = getComputedStyle(scope);
    const info = new Map();
    info.set(scope, {
        color: __fushiParseRgb(scopeCs.color),
        fontSize: parseFloat(scopeCs.fontSize) || 0,
        ctx: null,
    });
    const nodes = scope.querySelectorAll('*');
    for (const node of nodes) {
        const parentInfo = info.get(node.parentElement) || info.get(scope);
        for (const attr of FUSHI_DICT_UNIFIED_ATTRS) {
            if (node.hasAttribute(attr)) writes.push([node, attr, null]);
        }
        if (node.matches(FUSHI_DICT_UNIFIED_SKIP)) {
            info.set(node, parentInfo);
            continue;
        }
        const cs = getComputedStyle(node);
        const color = __fushiParseRgb(cs.color);
        const fontSize = parseFloat(cs.fontSize) || parentInfo.fontSize;
        const bg = __fushiParseRgb(cs.backgroundColor);
        const gradient = /gradient\(/i.test(cs.backgroundImage || '');
        const hasBg = gradient || __fushiDictUnifiedSolidBg(bg);
        const inline = /^(inline|ruby)/.test(cs.display || '');
        const textLen = (node.textContent || '').trim().length;
        let tag = null;
        if (hasBg && parentInfo.ctx !== 'chip') {
            const big = parentInfo.fontSize > 0 && fontSize >= parentInfo.fontSize * 1.4;
            if (inline && !big && textLen <= FUSHI_DICT_UNIFIED_CHIP_MAX_CHARS) {
                tag = 'chip';
            } else {
                // 深色 / 饱和的底是「强调块」（大字框），浅色底是「底纹」（例句块）。
                const hsl = bg ? __fushiRgbToHsl(bg) : { s: 1, l: 0.5 };
                tag = (!gradient && hsl.l > 0.8) ? 'panel' : 'block';
            }
            if (tag === 'chip' && !(parseFloat(cs.paddingLeft) >= 1)) {
                writes.push([node, 'data-fushi-dt-pad', '']);
            }
        } else if (!hasBg && parentInfo.ctx === null && inline && textLen > 0
            && textLen <= FUSHI_DICT_UNIFIED_CHIP_MAX_CHARS
            && __fushiDictUnifiedHasFullBorder(cs)) {
            tag = 'chip-outline';
        } else if (gradient) {
            tag = 'flat';
        }
        if (tag === null && parentInfo.ctx !== 'chip'
            && !__fushiDictUnifiedSameColor(color, parentInfo.color)) {
            const tone = __fushiDictUnifiedTextTone(color);
            // 容器里的灰 / 黑字跟随容器的 on-color；只有彩色强调保留。
            if (tone === 'accent' || (tone && parentInfo.ctx === null)) tag = tone;
        }
        if (tag) writes.push([node, 'data-fushi-dt', tag]);
        // 伪元素（词典常用 ::before 画「動」「名」之类的标签）。
        for (const pseudo of ['before', 'after']) {
            const ps = getComputedStyle(node, `::${pseudo}`);
            const content = ps && ps.content;
            if (!content || content === 'none' || content === 'normal') continue;
            const pbg = __fushiParseRgb(ps.backgroundColor);
            let ptag = null;
            if (/gradient\(/i.test(ps.backgroundImage || '') || __fushiDictUnifiedSolidBg(pbg)) {
                ptag = 'chip';
            } else if (!__fushiDictUnifiedSameColor(__fushiParseRgb(ps.color), color)
                && __fushiDictUnifiedTextTone(__fushiParseRgb(ps.color)) === 'accent') {
                ptag = 'accent';
            }
            if (ptag) writes.push([node, `data-fushi-dt-${pseudo}`, ptag]);
        }
        const ctx = (tag === 'chip' || tag === 'block' || tag === 'panel' || tag === 'chip-outline')
            ? (tag === 'chip-outline' ? 'chip' : tag)
            : parentInfo.ctx;
        info.set(node, {
            // 容器（chip / block / panel）里子孙的「父色」不再是词典原色：容器统一后
            // 字色是它的 on-color，拿 null 让子孙按自身颜色重新判定。
            color: ctx !== parentInfo.ctx ? null : color,
            fontSize,
            ctx,
        });
    }
}

// 对 root 下尚未统一过的作用域：摘类 → 量 → 写属性 → 挂类。读写分相，整批只重算两次样式。
function __fushiUnifyDictStyles(root) {
    const todo = __fushiDictUnifiedScopes(root).filter((s) => !s.__fushiDictUnifiedDone);
    if (!todo.length) return;
    todo.forEach((s) => {
        s.classList.remove(FUSHI_DICT_UNIFIED_CLASS);
        s.classList.add(FUSHI_DICT_UNIFY_MEASURING_CLASS);
    });
    const writes = [];
    try {
        todo.forEach((s) => __fushiDictUnifiedClassify(s, writes));
    } finally {
        todo.forEach((s) => s.classList.remove(FUSHI_DICT_UNIFY_MEASURING_CLASS));
    }
    writes.forEach(([node, attr, value]) => {
        if (value === null) node.removeAttribute(attr);
        else node.setAttribute(attr, value);
    });
    todo.forEach((s) => {
        s.__fushiDictUnifiedDone = true;
        s.classList.add(FUSHI_DICT_UNIFIED_CLASS);
    });
}

// 退回词典原样式：摘掉作用域类（属性留着无害——没有作用域类时 popup.css 的规则不生效）。
function __fushiClearDictUnify(root) {
    __fushiDictUnifiedScopes(root).forEach((s) => {
        s.__fushiDictUnifiedDone = false;
        s.classList.remove(FUSHI_DICT_UNIFIED_CLASS);
    });
}

// 宿主改了开关后调用：已渲染的词条就地切换，不必重新查词。
function __fushiApplyDictUnifiedStyle() {
    const roots = __fushiM3eKnownRoots ? [...__fushiM3eKnownRoots] : [];
    const container = __fushiContainer();
    if (container && !roots.includes(container)) roots.push(container);
    roots.forEach((root) => {
        if (root && root.isConnected !== false) __fushiClearDictUnify(root);
    });
    __fushiRetoneDictColors();
}
if (typeof window !== 'undefined') window.__fushiApplyDictUnifiedStyle = __fushiApplyDictUnifiedStyle;

// BUG-1898: 给「隔壁也带注音」的基字单元打上 .ruby-tight，popup.css 只对它们把
// .ruby-reserve 放回 in-flow。
//
// .ruby-rt 是 absolute + nowrap，宽度恒等于基字宽，读音比基字长时向两侧溢出而不
// 撑开任何东西。溢出落在普通文字上没问题（原生 ruby 的悬出行为，BUG-1778 要保住
// 的正是这个紧凑字距）；落在**另一个单元的读音**上就是糊成一团（BUG-850，明鏡
// 「登場人物」= 登場(とうじょう)+人物(じんぶつ) 两个紧邻单元，相碰约 0.7em）。
//
// 所以判据是纯 DOM 的：两个单元之间除空白外没有任何内容 → 两侧都标。用 Range 取
// 二者之间的文本，不触发任何布局测量（渲染期不能引入 reflow，BUG-1868）。两个都
// 标是有意的：孪生体宽度是 max-content，读音不比基字宽时撑不开单元，标了等于没标，
// 省掉「到底该谁让位」的分支。
function markTouchingRubyUnits(container) {
    const units = container.querySelectorAll('.ruby-unit');
    for (let i = 1; i < units.length; i++) {
        const prev = units[i - 1];
        const curr = units[i];
        // 没有读音的单元不会溢出，也就不会撞到谁。
        if (!rubyUnitHasReading(prev) || !rubyUnitHasReading(curr)) continue;
        if (!rubyUnitsAreTouching(prev, curr)) continue;
        prev.classList.add('ruby-tight');
        curr.classList.add('ruby-tight');
    }
}

function rubyUnitHasReading(unit) {
    for (const child of (unit.childNodes || [])) {
        if (child.nodeType === Node.ELEMENT_NODE &&
            child.classList && child.classList.contains('ruby-rt')) {
            return true;
        }
    }
    return false;
}

// 文档序的下一个节点。`skipChildren` 用于跳过起点自身的子树（基字与读音是它自己的
// 内容，不能算作「两个单元之间」）。只用 childNodes/nextSibling/parentNode —— 不碰
// Range / :scope / compareDocumentPosition，这样真 WebView 与测试用的假 DOM 走完全
// 同一条代码路径，行为测试才真的在测生产逻辑。
function nextNodeInDocumentOrder(node, skipChildren) {
    if (!skipChildren && node.childNodes && node.childNodes.length > 0) {
        return node.childNodes[0];
    }
    let cursor = node;
    while (cursor) {
        if (cursor.nextSibling) return cursor.nextSibling;
        cursor = cursor.parentNode;
    }
    return null;
}

// a 与 b 之间除空白外没有任何文本 → 两个注音会撞在一起。元素本身不算内容（它的文本
// 会在下潜时作为文本节点被看到），所以 `</ruby><ruby>` 这种跨 ruby 的紧邻也判得出
// —— 明鏡的四字熟語正是这个形状（曲学(きょくがく)+阿世(あせい)）。
function rubyUnitsAreTouching(a, b) {
    let node = nextNodeInDocumentOrder(a, true);
    // 步数上限只防御环形/畸形 DOM；正常相邻只需几步。走超了就当判不出 → 不标记，
    // 维持 BUG-1778 的悬出行为，绝不猜。
    let steps = 0;
    while (node && node !== b && steps++ < 512) {
        if (node.nodeType === Node.TEXT_NODE &&
            String(node.textContent || '').trim() !== '') {
            return false;
        }
        node = nextNodeInDocumentOrder(node, false);
    }
    return node === b;
}

// P2-F（2026-10-20）：自定义 CSS 按「键 → <style> 节点」diff 落地，未变的一个都不动。
// 旧实现每次渲染（首词条、尾批、增量追加各一次）都把全部 style.fushi-custom-css 删掉
// 再整批重插——哪怕内容一字未变，每次增删 <style> 都让整个文档的样式失效重算，词条
// 越多越贵。现在与 ensureDictionaryStyle 同一思路：节点按键常驻，文本变了才改
// textContent，键集合或顺序变了才重排。键：全局 CSS 用以 NUL 开头的保留键（词典名
// 不可能含 NUL，不会撞车），词典 CSS 用词典名。
const __FUSHI_GLOBAL_CUSTOM_CSS_KEY = '\u0000global';
// 已落地的节点，按应在文档里出现的顺序（全局在前，词典按 customDictCSS 的键序）。
let __fushiCustomCssNodes = [];
function __fushiDesiredCustomCss() {
    const desired = [];
    if (window.globalDictCSS) {
        desired.push({ key: __FUSHI_GLOBAL_CUSTOM_CSS_KEY, raw: window.globalDictCSS, dictName: null });
    }
    if (window.customDictCSS && typeof window.customDictCSS === 'object') {
        for (const [dictName, css] of Object.entries(window.customDictCSS)) {
            if (!css) continue;
            desired.push({ key: dictName, raw: css, dictName: dictName });
        }
    }
    return desired;
}
function applyCustomCSS() {
    const parent = __fushiOverlayParent();
    const desired = __fushiDesiredCustomCss();
    const theme = __dictSandboxHostTheme();
    const current = __fushiCustomCssNodes;
    // 原位更新的前提：同一组键、同一顺序、节点都还挂在当前 realm 根下。任一不满足就
    // 整批重建（键集合变化 = 用户改了设置，罕见），保持「全局在前」的层叠顺序不变。
    let inPlace = current.length === desired.length;
    for (let i = 0; inPlace && i < desired.length; i++) {
        const node = current[i];
        inPlace = node.key === desired[i].key && node.style.parentNode === parent;
    }
    if (inPlace) {
        for (let i = 0; i < desired.length; i++) {
            const node = current[i];
            if (node.raw === desired[i].raw && node.theme === theme) continue;
            node.raw = desired[i].raw;
            node.theme = theme;
            node.style.textContent = __fushiHostedDictCss(node.raw, desired[i].dictName, theme);
        }
        return;
    }
    // 连同不在表里的遗留节点（换过 realm 根、旧版本插入的）一起清掉，再按序重建。
    parent.querySelectorAll('style.fushi-custom-css').forEach(el => el.remove());
    for (const node of current) {
        try { node.style.remove(); } catch (_) { /* 已随旧 realm 根一起移除 */ }
    }
    __fushiCustomCssNodes = desired.map((d) => {
        const style = document.createElement('style');
        style.className = 'fushi-custom-css';
        style.textContent = __fushiHostedDictCss(d.raw, d.dictName, theme);
        parent.appendChild(style);
        return { key: d.key, raw: d.raw, style: style, theme };
    });
}

// TODO-094 S5: kanji dictionary card. A single-character lookup carries
// per-character kanji results (onyomi / kunyomi / radical / strokes / meanings)
// on window.kanjiResults, injected alongside window.lookupEntries by
// dictionary_popup_webview.dart. Rendered as its own card ABOVE the term
// entries so the reading/meaning of the character itself is visible even when
// the same character is also a term headword. Field names mirror
// FushiKanjiResult.toMap (Dart). Empty / missing -> nothing rendered, so
// multi-char / kana / latin lookups are unaffected.
function createKanjiReadingRow(label, value) {
    if (!value) {
        return null;
    }
    const row = el('div', { className: 'kanji-card-row' });
    row.appendChild(el('span', { className: 'kanji-card-label', textContent: label }));
    row.appendChild(el('span', { className: 'kanji-card-value', textContent: value }));
    return row;
}

function createKanjiCard(kanji) {
    if (!kanji || !kanji.character) {
        return null;
    }
    const card = el('div', { className: 'kanji-card' });

    const head = el('div', { className: 'kanji-card-head' });
    const charEl = el('div', { className: 'kanji-card-char', textContent: kanji.character });
    // Tapping the big character re-looks it up (consistent with the term
    // headword + inline kanji, design-2026-08 讨论区反馈), so a kanji card is also a jump-off
    // point for a fresh lookup.
    charEl.addEventListener('click', (e) => {
        e.preventDefault();
        e.stopPropagation();
        if (__fushiClickEndsTextSelection(e)) return;
        // 宿主按客户区坐标锚嵌套弹窗（BUG-4753：旧 WebKit 的元素框要先换回客户区）。
        const rect = __fushiClientRect(charEl);
        __fushiPopupBridge.callHandler('onLinkClick', kanji.character, {
            x: rect.left,
            y: rect.top,
            width: rect.width,
            height: rect.height
        });
    });
    head.appendChild(charEl);

    const headMeta = el('div', { className: 'kanji-card-meta' });
    const radicalRow = createKanjiReadingRow(window._kanjiLabels?.radical || 'Radical', kanji.radical);
    if (radicalRow) {
        headMeta.appendChild(radicalRow);
    }
    if (typeof kanji.strokes === 'number' && kanji.strokes > 0) {
        const strokesRow = createKanjiReadingRow(
            window._kanjiLabels?.strokes || 'Strokes', String(kanji.strokes));
        if (strokesRow) {
            headMeta.appendChild(strokesRow);
        }
    }
    if (headMeta.children.length > 0) {
        head.appendChild(headMeta);
    }
    card.appendChild(head);

    const onyomiRow = createKanjiReadingRow(window._kanjiLabels?.onyomi || 'On', kanji.onyomi);
    if (onyomiRow) {
        card.appendChild(onyomiRow);
    }
    const kunyomiRow = createKanjiReadingRow(window._kanjiLabels?.kunyomi || 'Kun', kanji.kunyomi);
    if (kunyomiRow) {
        card.appendChild(kunyomiRow);
    }

    // v2 词典的完整 stats 键值对（JLPT/grade 等，FushiKanjiResult.stats 直通）。
    // v1 存量词典 stats 为空对象，零渲染开销；复用 kanji-card-row 现有样式。
    if (kanji.stats && typeof kanji.stats === 'object') {
        for (const [statKey, statValue] of Object.entries(kanji.stats)) {
            if (typeof statValue !== 'string' || statValue.length === 0) continue;
            const statRow = createKanjiReadingRow(statKey, statValue);
            if (statRow) {
                card.appendChild(statRow);
            }
        }
    }

    const meanings = Array.isArray(kanji.meanings)
        ? kanji.meanings.filter((m) => typeof m === 'string' && m.length > 0)
        : [];
    if (meanings.length > 0) {
        const meaningEl = el('div', { className: 'kanji-card-meanings' });
        meaningEl.textContent = meanings.join(', ');
        card.appendChild(meaningEl);
    }

    if (kanji.dictName) {
        card.appendChild(el('div', { className: 'kanji-card-dict', textContent: __fushiDictDisplayName(kanji.dictName) }));
    }

    return card;
}

// 汉字区块默认是否展开（拍板台 6uasoIUvSR）。判据与术语词典的三态同构（BUG-2158）：
// 区块里任一本汉字词典被显式「展开」→ 展开；否则只有全局「折叠词典」关着、且区块里的
// 词典没有全部显式「折叠」时才展开。与术语词典不同，这里**不吃**自动展开窗口
// （autoExpandRows）：汉字卡排在词条之上，按窗口规则它总是「第一本」、永远展开，
// 折叠就成了摆设——单字查询的首屏应留给词条释义。名单由宿主按词典管理「汉字」分区
// 的逐本设置注入（混合词典的汉字部分单记一份，不复用术语部分的名单，BUG-3573）。
// window.collapseDictionaries 缺省（未注入的壳）按默认的「折叠」处理。
// 例外：查询已结束且没有任何词条（只在汉字词典里有的生僻字）时，汉字区块就是唯一的
// 结果，按术语词典「第一本自动展开」同理展开——没有词条可让首屏，只剩一行折叠条
// 等于让用户多点一下才看得到唯一的结果。查询还在进行（lookupPending）时不算，免得
// 词条随后到达时区块从展开跳回折叠。显式「折叠」仍压过这条（与 BUG-2158 同序）。
function kanjiSectionInitiallyOpen(dictNames) {
    const expanded = window.kanjiExpandedDictionaryNames || [];
    const collapsed = window.kanjiCollapsedDictionaryNames || [];
    if (dictNames.some((name) => expanded.includes(name))) return true;
    if (dictNames.length > 0 && dictNames.every((name) => collapsed.includes(name))) return false;
    const entries = window.lookupEntries;
    const onlyResult = !(Array.isArray(entries) && entries.length > 0)
        && window.lookupPending !== true;
    if (onlyResult) return true;
    return window.collapseDictionaries === false;
}

// Builds the collapsible block holding every kanji card for the current lookup,
// or null when there are no kanji results. Each character in a multi-character
// (rare, but the array supports it) result gets its own card.
//
// 拍板台 6uasoIUvSR：汉字卡仍排在词条之上，但整块是一张与词典卡同款的
// <details class="glossary-group">，默认折叠成一行「汉字 · 粉  词典名…」，点标题行展开，
// 交互与其它词典的折叠一致（同一套卡片皮肤 / 箭头 / 状态层）。根节点保留
// .kanji-card-section：点空白不关弹窗的判据（handleDocumentClick）认的就是它。
// Load once per character when the user opens the kanji group. Only parsed
// geometry crosses the bridge. Never insert dictionary markup or remote SVG.
async function appendKanjiStrokes(body, character) {
    if (!window.i18nKanjiStrokes || !window.flutter_inappwebview?.callHandler) return;
    const data = await __fushiPopupBridge.callHandler('kanjiStrokes', { character });
    if (!data?.paths?.length || !body.isConnected) return;
    const diagram = el('details', { className: 'kanji-stroke-order' });
    diagram.appendChild(el('summary', { textContent: window.i18nKanjiStrokes + ' · ' + character }));
    const svgEl = (tag) => document.createElementNS('http://www.w3.org/2000/svg', tag);
    const svg = svgEl('svg');
    svg.setAttribute('viewBox', '0 0 ' + data.size + ' ' + data.size);
    svg.setAttribute('width', '10em');
    svg.setAttribute('role', 'img');
    svg.setAttribute('aria-label', window.i18nKanjiStrokes + ' · ' + character);
    const paths = data.paths.map(d => {
        const path = svgEl('path');
        path.setAttribute('d', d);
        path.setAttribute('fill', 'none');
        path.setAttribute('stroke', 'currentColor');
        path.setAttribute('stroke-linecap', 'round');
        path.setAttribute('stroke-width', '3');
        svg.appendChild(path);
        return path;
    });
    for (const [x, y, n] of data.numbers) {
        const text = svgEl('text');
        text.setAttribute('x', x);
        text.setAttribute('y', y);
        text.setAttribute('font-size', '8');
        text.setAttribute('fill', 'currentColor');
        text.textContent = String(n);
        svg.appendChild(text);
    }
    diagram.addEventListener('toggle', () => {
        if (!diagram.open || __fushiPopupReducedMotion()) return;
        paths.forEach((path, i) => path.animate?.([{ opacity: 0.12 }, { opacity: 1 }],
            { duration: 220, delay: i * 220, fill: 'backwards' }));
    });
    __fushiRestoreOpen(diagram, 'strokes ' + character);
    diagram.appendChild(svg);
    diagram.appendChild(el('div', { textContent: 'KanjiVG · CC BY-SA 3.0' }));
    body.prepend(diagram);
}

function buildKanjiCards() {
    const kanji = window.kanjiResults;
    if (!Array.isArray(kanji) || kanji.length === 0) {
        return null;
    }
    const cards = [];
    const characters = [];
    const dictNames = [];
    for (const entry of kanji) {
        const card = createKanjiCard(entry);
        if (!card) continue;
        cards.push(card);
        if (!characters.includes(entry.character)) characters.push(entry.character);
        if (entry.dictName && !dictNames.includes(entry.dictName)) dictNames.push(entry.dictName);
    }
    if (cards.length === 0) return null;

    const section = el('details', { className: 'kanji-card-section glossary-group' });
    section.open = kanjiSectionInitiallyOpen(dictNames);
    __fushiRestoreOpen(section, 'kanji');

    const summary = el('summary', { className: 'dict-label kanji-card-summary' });
    const label = window.i18nKanjiSection || 'Kanji';
    summary.appendChild(el('span', {
        className: 'dict-name',
        textContent: `${label} · ${characters.join(' ')}`
    }));
    if (dictNames.length > 0) {
        summary.appendChild(el('span', {
            className: 'kanji-card-summary-dicts',
            textContent: dictNames.map(__fushiDictDisplayName).join(' · ')
        }));
    }
    // BUG-2447 同款：鼠标按下不让 <summary> 拿 DOM 焦点（macOS WKWebView 会因此抢走
    // 宿主快捷键）；开合是 click 的默认动作，不受影响。只对主键生效。
    summary.addEventListener('mousedown', (e) => {
        if (e && e.button === 0) e.preventDefault();
    });
    section.appendChild(summary);

    const body = el('div', { className: 'kanji-card-body' });
    for (const card of cards) body.appendChild(card);
    if (window.i18nKanjiStrokes) {
        const showStrokes = () => {
            if (!section.open) return;
            section.removeEventListener('toggle', showStrokes);
            for (const c of characters) void appendKanjiStrokes(body, c);
        };
        section.addEventListener('toggle', showStrokes);
        showStrokes();
    }
    section.appendChild(body);
    return section;
}

window._renderGeneration = 0;

// ===== 尾批调度原语 =====
// 首词条同步渲染后，余下词典块在宏任务里补建。原实现一块一个 setTimeout(fn, 0)：HTML 规范
// 把嵌套 >5 层的 timer 钳到最短 4ms，50 块尾巴光排队就等 ≥200ms，且每块独占一帧。
// MessageChannel 宏任务没有嵌套钳制、照样让出主线程给渲染与输入（React scheduler 同款）。
// 无 MessageChannel 的壳（node 测试沙箱）回落 setTimeout(fn, 0)。队列 FIFO：同一时刻至多
// 一条渲染链在途，换代由 generation 判掉，故不需要取消接口。
const __fushiTailQueue = [];
const __fushiTailChannel =
    (typeof MessageChannel === 'function') ? new MessageChannel() : null;
if (__fushiTailChannel) {
    __fushiTailChannel.port1.onmessage = () => {
        const task = __fushiTailQueue.shift();
        if (task) task();
    };
}
function scheduleRenderTail(task) {
    if (__fushiTailChannel) {
        __fushiTailQueue.push(task);
        __fushiTailChannel.port2.postMessage(null);
        return;
    }
    setTimeout(task, 0);
}
// 一个尾批宏任务里连续建块的时间预算（ms）：留出同一帧内 masonry 合帧重排与绘制的余量。
const TAIL_SLICE_BUDGET_MS = 6;

// 浏览器扩展性能诊断钩子。app 内 WebView 没有注入该函数时是零成本 no-op；Side Panel/
// content script 注入后，把首卡同步 DOM 与尾批完成耗时关联到同一个 lookup id。
function _emitPopupRenderPerf(phase, startedAt, entryCount, extra) {
    const callback = window.__fushiOnPopupPerf;
    if (typeof callback !== 'function') return;
    const payload = {
        phase,
        renderMs: Number((performance.now() - startedAt).toFixed(1)),
        entryCount: Number(entryCount) || 0,
        ...(extra || {}),
    };
    // callback 会发 chrome.runtime IPC；推到下一个宏任务，绝不把日志调用塞进
    // 首词条 DOM 构建/宿主 reveal 的同步关键路径。callback 在此处捕获，换词后
    // 仍归属于发起本轮 render 的 lookup context。
    setTimeout(() => {
        try { callback(payload); } catch (_) { /* 诊断绝不阻断词典渲染 */ }
    }, 0);
}

// TODO-058 fail-safe: always notify Dart that rendering finished, even when
// buildEntryElement / postProcessRuby throws. Without this a render exception
// would swallow the `popupRendered` signal forever, leaving a cold nested popup
// permanently hidden (pending reveal). Fired exactly once per render.
function _reportPopupHeight() {
    // 把当前内容高度报给宿主（宿主据此给弹窗窗口/浮层定尺、并驱动 reveal 门）。
    // 抽成独立函数是因为 masonry 铺完后容器高度会变（紧密堆比行对齐 grid 更矮），必须
    // 复报一次，否则宿主拿的是 masonry 前的旧高度、弹窗底部会留空白。只报高度、不触发
    // relayout，避免 _firePopupRendered→relayout→report→relayout 的死循环。
    try {
        __fushiPopupBridge.callHandler('popupRendered',
            __fushiReportedContentHeight(),
            window.__fushiRenderToken || 0,
            window.innerHeight || document.documentElement.clientHeight || 0);
    } catch (e) {
        console.error('[popup] popupRendered callHandler failed', e);
    }
}

// BUG-1651 ②：报给宿主的内容高度必须与 `window.innerHeight` **同单位**（host CSS px）。
// `__fushiScrollHeight()` 读的是容器 `scrollHeight`——CSS `zoom` 不改它，返回的是**未乘
// z 的 layout px**；而 `window.innerHeight` 是视口高度，不随元素 zoom 变。宿主
// （dictionary_popup_layer.dart 的 resolveAutoFitPopupHeight）拿这两个数作差去增减弹窗
// 外壳高，两者差一个 z 就按 z 倍收错：z>1 收得过狠（内容被裁 / 凭空出滚动条），z<1 收
// 不干净。默认（界面大小 100% + 词典字号 16）z=1 恰好是恒等变换，所以默认设置下看不出来。
// 宿主侧 global_lookup_host.js 的 measureContentHeight 用的是同一套换算
// （Math.ceil(layoutPx * frameContentZoom(record))）。
//
// zoom 的落点有两处（同 popupCurrentZoom 的 BUG-688 说明）：in-app 弹窗由
// popup_settings_injection.dart 写在 document.documentElement 上（popupContentZoom =
// 界面大小 x 词典字号/16，Ctrl+滚轮还会就地改它，所以真值只能在 JS 侧现读）；扩展浮窗
// 由 content.js 写在 shadow host 上。读不到或非法一律回落 1（= 不换算）。
// 元素在客户区坐标（视觉 px）里的框。旧 WebKit 的 getBoundingClientRect 除过 CSS zoom，
// 换算与引擎判据只在 selection.js 的 clientRectOf 里写一份（BUG-4753）；没装 selection.js
// 的上下文按标准引擎处理。
function __fushiClientRect(element){
    var sel = window.fushiSelection;
    return (sel && typeof sel.clientRectOf === 'function')
        ? sel.clientRectOf(element)
        : element.getBoundingClientRect();
}
// 被点链接的框，带上它的排向（竖排的弹窗放在这一列的左右侧）。
function __fushiLinkRect(anchor){
    const rect = __fushiClientRect(anchor);
    return { x: rect.left, y: rect.top, width: rect.width, height: rect.height,
        vertical: /^(?:vertical|sideways)/.test(getComputedStyle(anchor).writingMode || '') };
}
function __fushiPopupContentZoom(){
    var host = window.__fushiRoot && window.__fushiRoot.host;
    var raw = (host && host.style && host.style.zoom) ||
        (document.documentElement && document.documentElement.style &&
            document.documentElement.style.zoom);
    var z = parseFloat(raw);
    return (Number.isFinite(z) && z > 0) ? z : 1;
}
// 元素在内容布局坐标系里的真实高度（layout px，精确到子像素）：优先从客户区视觉高除回
// 当前 zoom，避免 offsetHeight 取整在非 100% 缩放下与实际底边差半格；无布局盒（单测假
// DOM）时回落 offsetHeight。
function __fushiElementLayoutHeight(element){
    if (!element) return 0;
    if (typeof element.getBoundingClientRect === 'function') {
        const h = __fushiClientRect(element).height;
        if (Number.isFinite(h) && h > 0) return h / __fushiPopupContentZoom();
    }
    return element.offsetHeight || 0;
}
// BUG-2734：宿主注入可见高度（null = 撤销，回到 innerHeight）。注入了可见高度说明外壳
// 在裁剪 WebView：内容在两次渲染之间变高（<details> 展开、图片载入、masonry 重排之外的
// 任何重排）时，若不复报，多出来的部分会落进被裁掉、且滚不到的区域——WebView 视口比
// 内容高，根本不出滚动条。所以这种模式下观察内容容器尺寸，变化即复报给宿主重算外壳高度。
// 走独立的 popupContentResized 而不是 popupRendered：后者带渲染 token 语义、会驱动 reveal
// 与宿主的「渲染完成」后续动作，重排不是一次渲染。
var __fushiContentResizeObserver = null;
var __fushiContentResizeRaf = 0;
var __fushiLastContentResizeReport = -1;
window.__fushiSetVisibleViewportHeight = function(height){
    var v = Number(height);
    window.__fushiVisibleViewportHeightPx = (height != null && isFinite(v) && v > 0) ? v : null;
    if (window.__fushiVisibleViewportHeightPx != null) __fushiObserveContentResize();
    if (typeof __fushiReplaceOpenMenu === 'function') __fushiReplaceOpenMenu();
    // 可见底边动了：跳转按钮排跟着贴过去。
    if (typeof window.__fushiNavUpdate === 'function') window.__fushiNavUpdate();
};
// 宿主的悬浮控件（手机底部导航胶囊）压在 WebView 底部多高（视觉 px，0 = 没有）。与上面的可见
// 高度不同：那一截没被裁掉、内容照样从下面滚过，只是末尾要垫出来才读得到。
window.__fushiSetBottomCover = function(height){
    var v = Number(height);
    window.__fushiBottomCoverPx = (isFinite(v) && v > 0) ? v : 0;
    __fushiNavUpdate();
};
function __fushiScheduleContentResizeReport(){
    if (!fushiHasBridge('popupContentResized')) return;
    if (window.__fushiVisibleViewportHeightPx == null) return;
    if (!window.flutter_inappwebview || typeof window.flutter_inappwebview.callHandler !== 'function') return;
    if (__fushiContentResizeRaf) return;
    var schedule = typeof requestAnimationFrame === 'function' ? requestAnimationFrame : function(cb){ cb(); return 0; };
    __fushiContentResizeRaf = schedule(function(){
        __fushiContentResizeRaf = 0;
        var h = __fushiReportedContentHeight();
        if (Math.abs(h - __fushiLastContentResizeReport) < 1) return;
        __fushiLastContentResizeReport = h;
        try {
            __fushiPopupBridge.callHandler('popupContentResized', h,
                window.innerHeight || document.documentElement.clientHeight || 0);
        } catch (_) { /* 复报失败只是少一次伸缩，绝不阻断弹窗 */ }
    });
}
function __fushiObserveContentResize(){
    if (!fushiHasBridge('popupContentResized')) return;
    if (__fushiContentResizeObserver || typeof ResizeObserver !== 'function') return;
    if (!window.flutter_inappwebview || typeof window.flutter_inappwebview.callHandler !== 'function') return;
    var target = __fushiContainer() || document.body;
    if (!target) return;
    __fushiContentResizeObserver = new ResizeObserver(function(){
        __fushiScheduleContentResizeReport();
    });
    __fushiContentResizeObserver.observe(target);
    if (!window.__fushiRoot && document.body && document.body !== target) {
        __fushiContentResizeObserver.observe(document.body);
    }
}

// popupRendered 的 args[0]：内容高度，host CSS px。Math.ceil 只防子像素短一格
// （z=1 时 scrollHeight 本就是整数，换算逐字节等价于换算前）。
function __fushiReportedContentHeight(){
    return Math.ceil(__fushiScrollHeight() * __fushiPopupContentZoom());
}

// 弹窗内原地跳转（对齐 Hoshi Reader iOS 的 backStack/forwardStack）：后退 / 前进回到
// 历史页时，Dart 在 renderPopup() 之前把该页离开时的 scrollTop 写进
// window.__fushiPendingScrollTop（新词 / load-more 写 0 = 不恢复）。内容是分批进
// DOM 的，首发 popupRendered 时文档往往还不够高、直接 scrollTo 会被夹到底；所以
// 每个尾批切片后都试一次「够高就恢复」，尾批全部完成（final）时不管够不够高都
// 应用一次兜底（浏览器自行夹紧）。只有 final 才清零：尾批期间内容会瞬时变矮（瀑布流重排、
// 占位换真实高度），浏览器把已经恢复好的位置夹低后不会自己还回来，要等内容定了再落一次。
// 同一份 pending 绝不影响下一次渲染。期间用户自己滚了就作废（__fushiDropPendingScroll），
// 不能在 final 把人拽回去。
window.__fushiPendingScrollTop = 0;
// 用户直接滚：滚轮、手指、滚动键、拖滚动条（按下的目标就是滚动容器本身）、中键自动滚动。
// 普通点击不算——尾批没画完就点开设置 / 菜单，位置照样要恢复。
function __fushiIsUserScrollInput(e) {
    if (e.type === 'keydown') return NAV_SCROLL_KEYS.includes(e.key);
    if (e.type !== 'pointerdown' || e.button === 1) return true;
    const target = typeof e.composedPath === 'function' ? e.composedPath()[0] : e.target;
    return target === document.documentElement || target === __fushiPopupScroller();
}
function __fushiOnPendingScrollInput(e) {
    if (__fushiIsUserScrollInput(e)) __fushiDropPendingScroll();
}
// 只在有待恢复位、尾批还在途的这一小段挂着：扩展的 content script 与网页共用 window，
// 滚轮 / 按键监听不能常驻（BUG-1078）。
const PENDING_SCROLL_INPUTS = ['wheel', 'touchmove', 'pointerdown', 'keydown'];
let __fushiPendingScrollWatched = false;
function __fushiWatchPendingScroll(on) {
    if (__fushiPendingScrollWatched === on || typeof window.addEventListener !== 'function') return;
    __fushiPendingScrollWatched = on;
    for (const type of PENDING_SCROLL_INPUTS) {
        if (on) window.addEventListener(type, __fushiOnPendingScrollInput, { capture: true, passive: true });
        else window.removeEventListener(type, __fushiOnPendingScrollInput, { capture: true });
    }
}
function __fushiDropPendingScroll() {
    window.__fushiPendingScrollTop = 0;
    __fushiWatchPendingScroll(false);
}

// 「新查词会话从顶部开始」的唯一实现：in-app 热槽（dictionary_popup_webview.dart 全量
// 推送前调用）与 app 外查词窗 / galgame 内嵌查词的常驻根 iframe（global_lookup_host.js
// beginLookup / 停驻 realm 复位）共用这一份。BUG-141 只在 in-app 注入块里归零，TODO-1095
// 让 global 根 iframe 跨查词复用后没跟过去，上一次滚到哪下一次就停在哪。顺带停掉滚轮缓动
// 与待恢复位，否则上一次在途的 rAF / pending 会在归零后把页面又滚回去。
window.__fushiResetPopupScroll = function() {
    popupWheelEaseStop();
    __fushiCloseSettings();
    __fushiUserScrollInputAt = 0;
    if (__fushiDeferredHeightTimer) {
        clearTimeout(__fushiDeferredHeightTimer);
        __fushiDeferredHeightTimer = 0;
    }
    // 新会话也关上一会话的放大图：同词重查 / app 外根 iframe 复用时内容不变、不走
    // renderPopup，灯箱（挂在词条容器之外）否则一直盖在新会话上（反馈 GmLVWNpQKc）。
    closeImageLightbox();
    window.__fushiPendingScrollTop = 0;
    __fushiNavCursor = null;
    __fushiNavFollowBottom = false;
    __fushiYieldReadingAnchor();
    const scroller = __fushiPopupScroller();
    scroller.scrollTop = 0;
    // 整份文档就是弹窗时，真正在滚的可能是视口或 body（随 WebView 与文档模式而定），一起归零。
    // 弹窗自带滚动容器（扩展）时文档是宿主网页，不能动。
    if (__fushiIsDocScroller(scroller)) {
        window.scrollTo(0, 0);
        document.body.scrollTop = 0;
    }
};

function __fushiApplyPendingScrollTop(isFinal) {
    const y = window.__fushiPendingScrollTop || 0;
    if (!(y > 0)) { __fushiWatchPendingScroll(false); return; }
    const el = __fushiPopupScroller();
    if (isFinal || (el.scrollHeight - el.clientHeight) >= y) {
        __fushiYieldReadingAnchor(); // 连 pending 一起作废，没到 final 的下面补回
        el.scrollTop = y;
    }
    if (isFinal) return;
    window.__fushiPendingScrollTop = y;
    __fushiWatchPendingScroll(true);
}

// 性能（查词时延）：多词条渲染现在**双发**同一 token 的 popupRendered——首词条
// 同步渲染完（build + 局部 postProcessRuby + applyCustomCSS）立即发第一次，宿主
// 据此撤盖板/翻可见（首屏可见性只依赖首词条，Dart 侧全部消费方幂等）；尾批词条
// 在宏任务里补建完成后发第二次（Windows global-lookup host 依赖第二发把窗口量到
// 全高）。[stillRendering]=true 表示尾批仍在途：置 _renderInProgress 让
// updatePopupIncremental 在此窗口内回退全量 renderPopup（临时 counts/domIndex
// 不可做增量 diff）。
function _firePopupRendered(stillRendering) {
    window._renderInProgress = !!stillRendering;
    const generation = window._renderGeneration;
    const finish = () => {
        // A newer lookup replaced this DOM while the cold font was decoding.
        // Its own render signal owns the reveal gate; never let this stale
        // callback reveal the new card early.
        if (generation !== window._renderGeneration) return;
        __fushiApplyPendingScrollTop(!stillRendering);
        // 跳转按钮排与末尾占位先挂好，再报内容高度。
        if (typeof __fushiNavUpdate === 'function') __fushiNavUpdate();
        _reportPopupHeight();
        // 词典方框排列：渲染完成后（含首条 + 其余条两次调用）铺 masonry。masonry 在下一帧
        // RAF 里跑，跑完会自行 _reportPopupHeight() 复报修正后的高度。
        window.fushiRelayoutDictionaries();
        // 目录：整轮渲染完成后空闲时再建，不占首帧。
        if (!stillRendering && typeof __fushiTocSchedule === 'function') __fushiTocSchedule();
    };

    // Custom file fonts are injected immediately before renderPopup(), but
    // FontFace decoding is asynchronous. popupRendered is the host's reveal
    // gate, so reporting before `document.fonts.ready` exposes one fallback-font
    // frame in every cold/nested popup. Force style/layout discovery, then keep
    // the already-hidden layer parked until the configured font is ready. Warm
    // slots hit an already-resolved promise and only pay one microtask.
    if (window.__fushiDictionaryFontsConfigured &&
        document.fonts && document.fonts.ready) {
        try { void document.body.offsetWidth; } catch (_) { /* no-op */ }
        Promise.resolve(document.fonts.ready).then(finish, finish);
    } else {
        finish();
    }
}

// ===== N 列 masonry 词典方框排列（照抄 Niratan Features/Popup/popup.js layoutMasonry，
//        一般化到 Fushi 的 --dict-columns N 列）=====
// develop 原本用 CSS grid `.glossary-section > .category-body`(repeat(--dict-columns,1fr))
// 行对齐排列：同一行的词典卡片被该行最高者顶到同一水平线，矮卡片下方留空隙（Niratan 的
// 紧密堆则无此空隙）。这里在 grid 之上叠一层运行时 masonry——cols>1 且多卡时用 inline-style
// 把每张卡片绝对定位进「当前最矮的那一列」（最短列打包，无空隙，Pinterest 式），cols<=1 或
// 单卡时清掉 inline 回落到 CSS grid/block。CSS 规则原样保留作「无 JS 兜底」，故所有现有 grid
// 守卫测试不受影响。高度变化（<details> 展开/收起、图片异步加载、ruby、字体替换）由挂在每张
// 卡片上的 ResizeObserver 捕捉重排（不依赖 toggle 事件跨 shadow 边界）；宽度变化走 resize。
// 曾经这里有个 HAS_NATIVE_MASONRY = CSS.supports('display','grid-lanes')，命中时
// layoutMasonry() 直接 return「交给 CSS 原生 masonry」。但 CSS 侧的那条分支**从未写过**
// （全仓 grep `grid-lanes` 只命中这行检测本身），于是它把布局交给了一个不存在的分支。
//
// 2026-08 macOS 26 / Safari 26 的 WebKit 开始支持 `display: grid-lanes`，检测转为 true，
// 弹窗在 macOS/iOS 上静默退化成 `.glossary-section > .category-body` 的**行对齐 grid**：
// 同一行的词典卡按最高的那张对齐，矮卡（已折叠 / 义项少的词典）下方留出大片空洞。
//
// 特性检测只有在「对应实现确实存在」时才能提前返回。CSS 原生分支落地前，masonry 一律
// 由 JS 铺。守卫测试：`fushi/test/pages/popup_masonry_no_dead_branch_guard_test.dart`。
let masonryRaf = null;
let masonryObserver = null;
// 脏 body 集合：增量追加块 / 卡片尺寸变化只重铺涉及的 body；resize、换列数、渲染收尾
// 走全量（masonryDirtyAll）。两者在同一个合帧 RAF 里消费。scheduleMasonry() 在没有任何
// body 被标脏时等价于全量（保留历史无参调用语义），标脏后只铺脏 body。
const masonryDirtyBodies = new Set();
let masonryDirtyAll = false;

function markMasonryDirty(body) {
    if (body) masonryDirtyBodies.add(body);
}

// 节点所属的词典义项容器（.glossary-section > .category-body）；不在任何 masonry body
// 内返回 null（调用方据此退化成全量）。
function masonryBodyOf(node) {
    const body = node && typeof node.closest === 'function'
        ? node.closest('.category-body') : null;
    return body && body.parentElement &&
        body.parentElement.classList.contains('glossary-section') ? body : null;
}

// masonry 是叠在 CSS grid 之上的渐进增强：需要 ResizeObserver（捕捉卡片高度变化重排）
// 与 requestAnimationFrame（合帧）。环境不具备（老 WebView / 非浏览器测试壳）时整体不做
// masonry，静默回落到 CSS grid 行对齐布局——不崩、不报错，只是没有紧密堆。
function masonrySupported() {
    return typeof requestAnimationFrame === 'function'
        && typeof ResizeObserver === 'function';
}

function dictColumns() {
    // --dict-columns 由宿主注入到 documentElement（app_model / dictionary_popup_webview /
    // popup_settings_injection 三面同源），即使弹窗挂在 shadow root 也从此处读。
    // 与 CSS grid 的 --dict-columns-effective 同源：masonry 用「视口收敛后的有效列数」
    //（min(用户设置, 每列 ≥DICT_COLUMN_MIN_WIDTH px 装得下的列数)）。历史 bug：masonry
    // 直接读 --dict-columns 原始值，无视窄面板收敛 → 用户「最多列数（自动填充）」的自动
    // 调整对词典方框布局不生效（窄面板照塞满列、卡片互相挤压）。effectiveDictColumns() 是
    // grid 与 masonry 的单一真值来源，二者不再分叉。
    return effectiveDictColumns();
}

function masonryGap() {
    // 与 popup.css `.glossary-section > .category-body` 的列距同源；列间竖线画在它正中。
    return 24;
}

function masonryBodies() {
    const root = __fushiContainer();
    if (!root || typeof root.querySelectorAll !== 'function') return [];
    // 只抓词典义项容器；frequency-section / pitch-section 也用 .category-body，不能误抓。
    return [...root.querySelectorAll('.glossary-section > .category-body')];
}

function resetMasonryBody(body) {
    body.style.removeProperty('--fushi-cols');
    body.style.position = '';
    body.style.display = '';
    body.style.height = '';
    body.__fushiKeepColumns = false;
    delete body.dataset.masonryCols; // 清粘着列记录：回落单列/CSS 后再进 masonry 会重新最短列打包
    [...body.children].forEach(item => {
        item.style.position = '';
        item.style.left = '';
        item.style.top = '';
        item.style.width = '';
        item.style.marginTop = '';
        __fushiSetMasonryItemHidden(item, false); // BUG-1727：清增量预藏，回落 CSS 流布局时卡片必须可见
        delete item.dataset.masonryCol;
    });
}

// 只在值真变时写 inline style：同值重写在部分引擎仍会失效样式，且让后面的几何读再付一次布局。
function setStyleIfChanged(el, prop, value) {
    if (el.style[prop] !== value) el.style[prop] = value;
}

// 三相批处理（读几何 → 写定位 → 读高度 → 写位置）。此前每张卡片「写 6 个样式 → 读
// offsetHeight」，一次重铺 = 卡片数次强制同步布局；叠加「每追加一块就全量重铺」就是
// O((词条×词典)²) 次回流：50 块的查词尾巴要 0.8s 才铺完，期间卡片逐帧跳位、弹窗高度反复变。
// 现在整轮只有两次强制布局（相 1 读 clientWidth、相 3 读 offsetHeight），与卡片数无关。
// 列分配沿用最短列打包；仅尺寸未变时复用列号，单列/空 body 仍回落 CSS。
// 卡片用 left / top 摆位，不用 transform：`position: sticky` 的偏移按布局坐标算、不看
// transform，卡片若全在 top:0 再平移，每张卡的标题都会以为自己从容器顶开始，被推下整个
// scrollTop 去盖住正文（BUG-6244）。布局坐标是真的，标题就各自粘在本列、停在本卡底边。
// [targetBodies] 缺省 = 全部词典义项容器；scheduleMasonry 只传脏 body。
// body.__fushiKeepColumns：高度变了也不换列（从粘顶标题开合过，见 __fushiToggleStuckDictionary）。
// 最近一次真实量到的词典义项容器宽度（相 1），供被跳过渲染的词条预写列宽。
let __fushiMasonryBodyWidth = 0;

// 还没摆过位的卡片先藏起来。用 clip-path 而不是 visibility：visibility 是继承属性，藏一次、
// 显一次各让整张卡片的全部后代重算一遍样式（一本大词典一张卡就有上万节点）；clip-path 不
// 继承，只动卡片自己，同样不绘制、不接收点击。
function __fushiSetMasonryItemHidden(item, hidden) {
    setStyleIfChanged(item, 'clipPath', hidden ? 'inset(100%)' : '');
}

// 该词条铺几列：封顶到它的词典本数。尾批还没建完时按最终本数算，先到的卡片从一开始就在
// 最终列宽上，不会先占满整行、下一块到了再缩窄重排。
function masonryColumnCount(body, itemCount, configured) {
    return Math.min(configured, Math.max(itemCount, body.__fushiExpectedCards || 0));
}

function masonryColumnWidth(bodyWidth, cols, gap) {
    return (bodyWidth - (cols - 1) * gap) / cols;
}

// 尾批往已铺好的 body 里追加卡片：藏好、脱离文档流，并直接写上最终列宽。不写宽度的绝对
// 定位卡片要先按「内容自适应」把整棵子树量一遍，layoutMasonry 给出列宽后再排第二遍。
function __fushiPrestageMasonryItem(item, body) {
    __fushiSetMasonryItemHidden(item, true);
    item.style.position = 'absolute';
    item.style.left = '0';
    item.style.top = '0';
    if (__fushiMasonryBodyWidth > 0) {
        const cols = masonryColumnCount(body, body.children.length + 1, dictColumns());
        item.style.marginTop = '0';
        item.style.width = `${masonryColumnWidth(__fushiMasonryBodyWidth, cols, masonryGap())}px`;
    }
}
// 首词条还有后续词典块时，首帧就进 masonry，不先按 CSS grid 排一遍再整体切换。
function __fushiEnterMasonryForFirstPaint(body) {
    if (body && masonrySupported()) layoutMasonry([body]);
}

// 卡片脱离文档流并落到列宽上。
function writeMasonryBox(body, items, columnWidth) {
    setStyleIfChanged(body, 'position', 'relative');
    setStyleIfChanged(body, 'display', 'block');
    const width = `${columnWidth}px`;
    items.forEach(item => {
        if (item.style.position !== 'absolute') item.style.position = 'absolute';
        setStyleIfChanged(item, 'marginTop', '0');
        setStyleIfChanged(item, 'width', width);
    });
}

function layoutMasonry(targetBodies) {
    const configured = dictColumns();
    const gap = masonryGap();
    const plans = [];
    const presize = [];
    (targetBodies || masonryBodies()).forEach(body => {
        const items = [...body.children].filter(c => c.classList.contains('glossary-group'));
        // BUG-3274：浏览器跳过渲染的屏外词条不读几何——读一次就把整棵子树强制排版。
        // 只预写列宽（相 2 的写，不触发排版），它滚进视口时按最终列宽只排一遍，
        // __fushiOnLazyEntryVisibility 随后只剩量高与摆位。
        if (__fushiBodyRenderSkipped(body)) {
            if (configured > 1 && items.length > 0) {
                presize.push({ body, items, cols: masonryColumnCount(body, items.length, configured) });
            }
            return;
        }
        // 经典单列（设置=1）或该词条无词典卡：不做 masonry，清 inline 回落 CSS
        //（block 纵向堆叠 + CSS margin-top / 空容器）。
        if (configured <= 1 || items.length === 0) {
            resetMasonryBody(body);
            return;
        }
        // 有效列数封顶到该词条实际的词典卡片数：词典数 < 设置列数时（如上限 2 但只有 1 本），
        // 现有卡片平分整行宽度——单卡走 cols=1 满宽、2 卡 3 列走 cols=2 各半，不再让右侧空出
        // 没有卡片的列。cols 每 body 独立计算（不同词条词典数不同）；masonry 仍绝对定位、按
        // 最短列打包。cols=1 时 columnWidth=整宽、单卡摆在 (0,0) 即满宽（取代旧「单卡回落
        // 半宽 grid」——grid 用全局 --dict-columns 无法感知本词条只有 1 本词典）。
        const cols = masonryColumnCount(body, items.length, configured);
        plans.push({ body, items, cols, columnWidth: 0, itemHeights: null });
    });
    if (plans.length === 0 && presize.length === 0) return;

    // 相 0（写）：还没进 masonry 的 body 先按上次量到的容器宽落好最终布局。直接去读宽度会让
    // 新内容先以 CSS grid 完整算一遍样式和排版，相 2 切成绝对定位后再全部重来。各词条同构
    // 同宽，猜中时相 2 什么也不改；猜错（弹窗刚改过尺寸）由相 1 的实测值改正。
    if (__fushiMasonryBodyWidth > 0) {
        plans.forEach(({ body, items, cols }) => {
            if (body.dataset.masonryCols) return;
            writeMasonryBox(body, items, masonryColumnWidth(__fushiMasonryBodyWidth, cols, gap));
        });
    }
    // 相 1（读）：所有 body 的可用宽度一次读完。body 从 grid 切到 block 不改变其宽度
    //（都是撑满父容器的块级盒），故不必先写后读。
    plans.forEach(plan => {
        plan.columnWidth = masonryColumnWidth(plan.body.clientWidth, plan.cols, gap);
        __fushiMasonryBodyWidth = plan.body.clientWidth;
    });
    // 被跳过渲染的 body 与已渲染的 body 同宽（同一容器下的同构词条），用最近一次真实量到
    // 的宽度；一次都没量过（首屏全被跳过，不会发生）就不预写，留给可见时整铺。
    if (__fushiMasonryBodyWidth > 0) {
        presize.forEach(({ body, items, cols }) => {
            const width = `${masonryColumnWidth(__fushiMasonryBodyWidth, cols, gap)}px`;
            setStyleIfChanged(body, 'position', 'relative');
            setStyleIfChanged(body, 'display', 'block');
            items.forEach(item => {
                // 还没摆过位的卡片先藏起来（同 BUG-1727 增量预藏）：可见时相 4 摆位并恢复，
                // 绝不露出叠在 (0,0) 的一帧。
                if (item.dataset.masonryCol === undefined) {
                    __fushiSetMasonryItemHidden(item, true);
                    setStyleIfChanged(item, 'left', '0');
                    setStyleIfChanged(item, 'top', '0');
                }
                if (item.style.position !== 'absolute') item.style.position = 'absolute';
                setStyleIfChanged(item, 'marginTop', '0');
                setStyleIfChanged(item, 'width', width);
            });
        });
    }
    if (plans.length === 0) return;
    // 相 2（写）：定位与列宽。宽度决定高度，必须在量高之前落下；位置（left / top）不影响
    // 高度，留到相 4。
    plans.forEach(({ body, items, columnWidth }) => writeMasonryBox(body, items, columnWidth));
    // 相 3（读）：按目标列宽回流后一次量完全部卡片高度——整轮唯一一次因写而起的强制布局。
    plans.forEach(plan => {
        plan.itemHeights = plan.items.map(item => item.offsetHeight);
    });
    // 相 4（写）：分列 + 摆位 + 容器高度。
    plans.forEach(({ body, items, cols, columnWidth, itemHeights }) => {
        // BUG-2998：按当前需求恢复原最短列算法的自适应行为。辞典展开/收起、图片或字体
        // 改变任一卡片实测高度时，旧列分配已不适合当前空间，整组重新打包。只在列数、
        // 高度和列号都未变时复用；保留同高 RO 通知过滤与批处理，避免无变化时反复移动。
        const prevCols = Number.parseInt(body.dataset.masonryCols, 10);
        const canReuse = prevCols === cols &&
            items.every((item, index) => {
                const c = Number.parseInt(item.dataset.masonryCol, 10);
                return Number.isFinite(c) && c >= 0 && c < cols &&
                    (body.__fushiKeepColumns === true || item.__fushiMasonryHeight === itemHeights[index]);
            });

        const heights = new Array(cols).fill(0);
        items.forEach((item, index) => {
            let c;
            if (canReuse) {
                c = Number.parseInt(item.dataset.masonryCol, 10); // 尺寸未变，保留当前列
            } else {
                c = 0;
                for (let i = 1; i < cols; i++) {
                    if (heights[i] < heights[c]) c = i; // 按当前实测高度选最短列
                }
                item.dataset.masonryCol = String(c); // 供尺寸未变的后续测量复用
            }
            setStyleIfChanged(item, 'left', `${c * (columnWidth + gap)}px`);
            setStyleIfChanged(item, 'top', `${heights[c]}px`);
            __fushiSetMasonryItemHidden(item, false); // BUG-1727：增量预藏的卡片定位完成即恢复可见
            item.__fushiMasonryHeight = itemHeights[index]; // 供 ResizeObserver 判「真变了没」
            if (heights[c] === 0) item.dataset.columnFirst = ''; else delete item.dataset.columnFirst;
            heights[c] += itemHeights[index];
        });
        body.dataset.masonryCols = String(cols);
        body.style.setProperty('--fushi-cols', String(cols));
        setStyleIfChanged(body, 'height', `${Math.max(...heights)}px`);
    });
}

// BUG-3274：查词结果的尾批词条交给浏览器按需渲染（`content-visibility: auto`）。
// 实测 38 本词典查「トランクルーム」：10 个词头 2.1MB 释义建出约 3.9 万个节点、内容高约
// 4 万 px，而弹窗一屏只露 700px。旧实现每追加一块词典卡就合帧铺一次 masonry，相 1/相 3
// 的几何读会把**整页**未排版的新内容同步排一遍——4 倍降速（≈平板）下尾批 4.2 秒、单帧
// 最长 600ms，用户看到的就是「查出来要好几秒、滑动成块卡顿、卡片来回跳」。
// 屏外词条被浏览器跳过样式 / 布局 / 绘制；masonry 只铺渲染中的词条（几何读不会再强制
// 排版屏外子树），词条滚进视口（contentvisibilityautostatechange skipped=false）时在
// 同一个渲染更新里就地铺好，不露一帧行对齐 grid。不支持该事件的引擎（旧 WebKit）不加
// 这个类，行为与旧版完全一致。首词条永不延迟：它是同步 reveal 路径。
const __fushiLazyEntriesSupported = (() => {
    try {
        return typeof window !== 'undefined'
            && 'oncontentvisibilityautostatechange' in window
            && typeof CSS !== 'undefined' && typeof CSS.supports === 'function'
            && CSS.supports('content-visibility', 'auto');
    } catch (_) {
        return false;
    }
})();

let __fushiDeferredHeightTimer = 0;
function __fushiReportHeightAfterRelayout() {
    if (window._renderInProgress) return;
    // 用户正在滑动且外壳未被裁剪（已撑满最大高度）时，中途屏外词条 / 切块转回真实高度只会改变
    // 总滚动条长度，不会改变弹窗外壳尺寸；若在滑动热路径里同步读 scrollHeight 并调 popupRendered，
    // 既触发整页同步回流，又让宿主误走「渲染完成」重跑 evaluateJavascript / 表面重绘 nudge。
    // 延后到滑动停稳后合并上报一次（宿主支持 popupContentResized 时走纯尺寸通道）。
    if (__fushiIsUserScrollingNow() && window.__fushiVisibleViewportHeightPx == null) {
        if (__fushiDeferredHeightTimer) return;
        __fushiDeferredHeightTimer = setTimeout(() => {
            __fushiDeferredHeightTimer = 0;
            if (window._renderInProgress) return;
            if (__fushiIsUserScrollingNow() && window.__fushiVisibleViewportHeightPx == null) {
                __fushiReportHeightAfterRelayout();
                return;
            }
            if (window.flutter_inappwebview &&
                typeof window.flutter_inappwebview.callHandler === 'function' &&
                fushiHasBridge('popupContentResized')) {
                try {
                    __fushiPopupBridge.callHandler('popupContentResized',
                        __fushiReportedContentHeight(),
                        window.innerHeight || document.documentElement.clientHeight || 0);
                } catch (_) { /* no-op */ }
            } else {
                _reportPopupHeight();
            }
        }, LAZY_WARM_SCROLL_QUIET_MS);
        return;
    }
    _reportPopupHeight();
}

function __fushiOnLazyEntryVisibility(ev) {
    const entryEl = ev.currentTarget;
    // 事件会冒泡：词条里每个切段变可见也会到这里，不能当成整个词条变可见。
    if (!entryEl || ev.target !== entryEl) return;
    entryEl.__fushiRenderSkipped = !!ev.skipped;
    if (ev.skipped || !entryEl.isConnected) return;
    const bodies = [...entryEl.querySelectorAll('.glossary-section > .category-body')];
    if (bodies.length) layoutMasonry(bodies);
    if (typeof window.__fushiTocNotifyEntryRendered === 'function') {
        window.__fushiTocNotifyEntryRendered();
    }
    // 词条从 contain-intrinsic-size 的预估高度换成了真实高度：结果不满一屏时宿主是按
    // 内容高度给弹窗定尺的，不复报就会按预估高度留白。尾批在途时由收尾那一发统一报。
    if (!window._renderInProgress) __fushiReportHeightAfterRelayout();
}

// [entryEl] 交给浏览器按需渲染。初始视为「被跳过」：首次渲染判定前 masonry 不碰它，
// 否则几何读会强制把它整个排版，延迟就白做了。判定为可见时事件立即把它铺好。
function __fushiMarkLazyEntry(entryEl) {
    if (!__fushiLazyEntriesSupported || !entryEl || !entryEl.classList) return;
    entryEl.classList.add('fushi-lazy-entry');
    entryEl.__fushiRenderSkipped = true;
    entryEl.addEventListener('contentvisibilityautostatechange', __fushiOnLazyEntryVisibility);
}

// BUG-3274：长释义切块按需渲染。『明鏡』とる 一张卡约 1 万字，单卡排版在 4 倍降速下
// 要 0.3–1 秒、且无法拆分——整张卡只要进视口就一次付清。把卡片正文**已有的块级子元素**
// 各自标成 content-visibility:auto，滚到哪段才排哪段；尾批建完后空闲时逐段转回普通渲染
// （__fushiWarmLazyContent）。
//
// containment 有副作用（溢出部分被裁、子元素外边距不再穿透、style containment 把计数器
// 圈成新实例），所以：
//   · 段一进入浏览器的预渲染区（contentvisibilityautostatechange skipped=false，视口外
//     还有一段边距）就立刻摘掉类名回到普通渲染——用户看到的始终是原样排版，containment
//     只作用于从没进过视口的部分。
//   · 只标已有元素、绝不插包装：插包装会让词典 CSS 的 `>` / `+` / `:first-child` 失配，
//     包进行内元素还会改变断行。「文字 + <br>」平铺的正文因此不切（整块渲染）。
//   · `li` 永不标；词典样式 / 用户 CSS / 正文内联样式里出现 counter 的整张卡不切；出现
//     list-item（隐式列表计数器）时，<ol> 里面不自成列表的段不切。
const LAZY_GLOSSARY_MIN_CHARS = 300;    // 正文不到这个量的卡片不切（切了也省不了什么）
const LAZY_CHUNK_SPLIT_CHARS = 2400;    // 子树比这大就继续往里切
const LAZY_CHUNK_MIN_CHARS = 30;        // 比这小的块不值得单独成段
const LAZY_CHUNK_TAGS = new Set(['DIV', 'P', 'TABLE', 'SECTION', 'ARTICLE', 'UL', 'OL', 'DL', 'BLOCKQUOTE', 'DETAILS']);
const LAZY_COUNTER_PATTERN = /counter/;
const LAZY_LIST_ITEM_PATTERN = /list-item/;

// 只在 Blink（WebView2 / Android WebView / Chrome 扩展）上切块。WebKit（iOS / macOS
// WKWebView，Mac 实测 macOS 27.2）在元素摘掉 content-visibility 后不重建渲染对象：containment
// 期间建立的独立格式化上下文残留下来，子元素外边距从此不再向外合并——释放后的段与从没
// 切过的排版不同（『明鏡』とる 卡内整体下移 1.125px；偏差量 = 子元素外边距，换词典可达
// 1em），强制重排也不恢复，只有 display:none 重建渲染对象才恢复。Gecko 未验证，同样不切。
// 词条级按需渲染（fushi-lazy-entry）在 WebKit 上逐屏像素与修复前一致，照常生效。
const __fushiLazyChunksSupported = __fushiLazyEntriesSupported && (() => {
    try {
        return /(Chrome|Chromium|Edg)\//.test(String(navigator.userAgent || ''));
    } catch (_) {
        return false;
    }
})();

function __fushiDictCssMatches(dictName, pattern) {
    const custom = window.customDictCSS && typeof window.customDictCSS === 'object'
        ? window.customDictCSS[dictName] : '';
    return [window.dictionaryStyles?.[dictName], window.globalDictCSS, custom]
        .some(css => typeof css === 'string' && pattern.test(css));
}

// 段回到普通渲染：摘类名与预估高度、卸监听。浏览器判定它将要可见时（预渲染区）与空闲
// 预热时各调一次，幂等。
// contain-intrinsic-size 留着：没有 containment 时它不参与排版，但其中的 `auto` 让浏览器记住
// 这一段排好后的真实高度，改窗口宽度重新切块时（__fushiRelazyForWidthChange）就按它占位。
function __fushiReleaseLazyChunk(chunk) {
    chunk.removeEventListener('contentvisibilityautostatechange', __fushiOnLazyChunkVisibility);
    chunk.classList.remove('fushi-lazy-chunk');
    chunk.__fushiRenderSkipped = false;
    __fushiReleasedLazy.add(chunk);
}

function __fushiOnLazyChunkVisibility(ev) {
    const chunk = ev.currentTarget;
    if (!chunk || ev.target !== chunk) return;   // 嵌套段的事件会冒泡上来
    if (ev.skipped) {
        chunk.__fushiRenderSkipped = true;
        return;
    }
    __fushiReleaseLazyChunk(chunk);
}

function __fushiChunkLongGlossary(root, dictName) {
    if (!__fushiLazyChunksSupported || !root || typeof root.textContent !== 'string') return;
    // 历史页回退要按真实高度恢复滚动位，同 lazyTailEntries 的约定：这次渲染全量排版。
    if (window.__fushiPendingScrollTop > 0) return;
    if (root.textContent.length < LAZY_GLOSSARY_MIN_CHARS) return;
    if (__fushiDictCssMatches(dictName, LAZY_COUNTER_PATTERN)) return;
    const hasInline = (text) => typeof root.querySelector === 'function'
        && !!root.querySelector(`[style*="${text}"]`);
    if (hasInline('counter')) return;
    // `display: list-item` 的元素会占用外层 <ol> 的编号，段被跳过时后面的编号就少算一格。
    // 只有 <ol> 里面、且不自成一个列表的段有这个问题；别处（最常见的是折叠箭头
    // summary{display:list-item}）照切。
    const listItemsCount = __fushiDictCssMatches(dictName, LAZY_LIST_ITEM_PATTERN)
        || hasInline('list-item');
    // 预估高度只求量级对：未渲染的段按「字数 / 每行字数 × 行高」占位，渲染过一次后
    // `auto` 记住真实高度。宽度取最近一次量到的词典容器宽度（不读几何，不强制排版）。
    const zoom = __fushiDocumentZoom();
    const bodyWidth = __fushiMasonryBodyWidth > 0
        ? __fushiMasonryBodyWidth : __fushiViewportWidth() / zoom;
    const columnWidth = bodyWidth / Math.max(1, dictColumns());
    const fontPx = 16;
    const charsPerLine = Math.max(8, Math.floor(columnWidth / fontPx));
    const walk = (node, insideOl) => {
        for (const child of node.children) {
            const chars = (child.textContent || '').length;
            if (chars === 0) continue;
            const tag = child.tagName;
            const childInsideOl = tag === 'OL' || (insideOl && tag !== 'UL');
            if (chars > LAZY_CHUNK_SPLIT_CHARS && child.children.length > 0) {
                walk(child, childInsideOl);
                continue;
            }
            if (chars < LAZY_CHUNK_MIN_CHARS) continue;
            if (listItemsCount && insideOl && tag !== 'UL' && tag !== 'OL') {
                walk(child, childInsideOl);
                continue;
            }
            // 不少 MDX 词典全用 <span> 搭结构，样式里再设成块级。建 DOM 时还不知道它最终是
            // 不是块级：行内元素上 content-visibility 不起作用，标了也无害，所以标上之后还要
            // 继续往里找真正的块。
            const span = tag === 'SPAN';
            if (!span && !LAZY_CHUNK_TAGS.has(tag)) continue;
            const lines = Math.ceil(chars / charsPerLine);
            child.classList.add('fushi-lazy-chunk');
            child.style.containIntrinsicSize = `auto ${Math.round(lines * fontPx * 1.8)}px`;
            child.__fushiRenderSkipped = true;
            child.addEventListener('contentvisibilityautostatechange', __fushiOnLazyChunkVisibility);
            if (span) walk(child, childInsideOl);
        }
    };
    walk(root, false);
}

// 已回到普通渲染、改窗口宽度时要重新切回按需渲染的段与词条。
const __fushiReleasedLazy = new Set();
let __fushiRelazyWidth = 0;
let __fushiRelazyTimer = null;
// 改宽后、预热补齐前为真：这期间视口上方的内容一批批换成真实高度，要守住阅读位置。
let __fushiRelazySettling = false;

// 弹窗宽度变了：全部内容都要按新宽度重排。空闲预热早已把每一段转回普通渲染，不处理的话整页
// （几十本词典、几万个节点）要在一帧里排完，旧宽度的画面就停在屏幕上半秒到几秒，拖动窗口时每个
// 中间宽度都付一次。把它们切回按需渲染：这一帧只排视口附近，其余等宽度停稳后再照常预热。
// 必须赶在任何几何读取之前调用。
function __fushiRelazyForWidthChange() {
    const width = window.innerWidth || 0;
    if (width <= 0 || width === __fushiRelazyWidth) return;
    const first = __fushiRelazyWidth === 0;
    __fushiRelazyWidth = width;
    if (first || !__fushiLazyEntriesSupported) return;
    // 尾批在途时新内容本来就是按需渲染的，收尾会自己起预热。
    if (window._renderInProgress) return;
    let relazied = false;
    __fushiReleasedLazy.forEach(node => {
        if (!node.isConnected) return;
        relazied = true;
        node.__fushiRenderSkipped = true;
        if (node.classList.contains('entry')) {
            __fushiMarkLazyEntry(node);
        } else {
            node.classList.add('fushi-lazy-chunk');
            node.addEventListener('contentvisibilityautostatechange', __fushiOnLazyChunkVisibility);
        }
    });
    __fushiReleasedLazy.clear();
    if (!relazied) return;
    __fushiSetRelazySettling(true);
    __fushiHoldReadingAnchor();
    clearTimeout(__fushiRelazyTimer);
    const generation = window._renderGeneration;
    __fushiRelazyTimer = setTimeout(() => {
        if (generation === window._renderGeneration) __fushiWarmLazyContent(generation);
    }, LAZY_WARM_SCROLL_QUIET_MS);
}

// 换代：上一轮的段与词条不再登记（否则脱离文档的旧节点一直被引用），宽度基准取这一轮的。
function __fushiResetRelazy() {
    __fushiReleasedLazy.clear();
    __fushiRelazyWidth = window.innerWidth || 0;
    __fushiReadingAnchor = null;
    __fushiCancelReadingAnchorCapture();
    __fushiSetRelazySettling(false);
    clearTimeout(__fushiRelazyTimer);
}

// 阅读位置锚点：滚动停下后记住视口顶端那一小段内容与它离滚动容器顶边的距离。改宽后上方内容先按
// 旧高度占位、再一段段换成真实高度，浏览器自带的滚动锚定遇到多列重铺改 top 就失效，所以自己守住它。
//
// 守位期间「谁在滚」只看滚动位置：我们每次补偿后记下落点（at），下次看到的位置不是它，就是别人
// 滚的——手柄、目录 / 查找跳转、宿主脚本、惯性、拖滚动条，不必逐个认识来源。别人一滚就放手，
// 等滚动真正停下再按新位置重新记。守着时关掉浏览器自带的锚定，免得它挪的位置被当成别人滚的。
// 补偿是瞬时滚动，会打断刚发起、还没动第一帧的平滑滚动（那时位置还没变，看不出来），所以主动
// 跳转的入口另外显式调用 __fushiYieldReadingAnchor / __fushiBeginReadingJump。
let __fushiReadingAnchor = null; // { el, top, scroller, at }；at 为 null = 改宽后还没量过落点
let __fushiReadingAnchorPending = null; // 滚动还没停稳、锚点待重新记时为这一次的令牌
let __fushiReadingAnchorTimer = null;
let __fushiReadingAnchorLastArm = 0;
let __fushiReadingAnchorRaf = 0;

function __fushiScrollerTop(scroller) {
    return __fushiIsDocScroller(scroller) ? 0 : __fushiClientRect(scroller).top;
}
// 浏览器自带的锚定在排版时就排好了要挪多少、之后才落实，所以必须在量新锚点 / 跳转之前关掉，
// 量完再关就会在我们记下落点之后又挪一次。放手后由守位的逐帧循环还给浏览器。
function __fushiSuppressNativeScrollAnchoring(suppress) {
    const container = __fushiContainer();
    if (!container || !container.style) return;
    const value = suppress ? 'none' : '';
    if ((container.style.overflowAnchor || '') !== value) container.style.overflowAnchor = value;
}
function __fushiSetRelazySettling(settling) {
    __fushiRelazySettling = settling;
    __fushiSuppressNativeScrollAnchoring(settling && !!__fushiReadingAnchor);
}
function __fushiCaptureReadingAnchor() {
    __fushiCancelReadingAnchorCapture();
    __fushiReadingAnchor = null;
    if (__fushiRelazySettling) __fushiSuppressNativeScrollAnchoring(true);
    const root = __fushiContainer();
    const rootNode = __fushiRootNode();
    const scroller = __fushiPopupScroller();
    if (!root || !scroller || !(scroller.scrollTop > 1) || !rootNode || typeof rootNode.elementFromPoint !== 'function') return;
    const line = __fushiStickyLine();
    const box = __fushiClientRect(root);
    // 避开粘在顶端的词典标题：往下找第一处正文；附近全是收起的词典时退到卡片 / 词条本身。
    let fallback = null;
    for (const dy of [4, 40, 80, 120, 200]) {
        const el = rootNode.elementFromPoint(box.left + Math.min(60, box.width / 4), line + dy);
        if (!el || !root.contains(el) || el === root) continue;
        if (!el.closest('summary') && el.closest('.glossary-content, .entry-header')) {
            __fushiAnchorReadingAt(el);
            return;
        }
        fallback = fallback || el.closest('.glossary-group, .entry');
    }
    if (fallback) __fushiAnchorReadingAt(fallback);
}
// 以 [el] 现在的位置为阅读位置。
function __fushiAnchorReadingAt(el) {
    const scroller = __fushiPopupScroller();
    if (!el || !scroller || typeof el.getClientRects !== 'function' || el.getClientRects().length === 0) return;
    __fushiCancelReadingAnchorCapture();
    const top = __fushiClientRect(el).top - __fushiScrollerTop(scroller);
    __fushiReadingAnchor = { el, top, scroller, at: scroller.scrollTop };
}
// 瞬时跳到某个元素之前 / 之后各调一次：守位期间落点周围还是占位高度，马上就要换成真实高度，等停稳再记就
// 已经被顶走了，所以跳转目标直接当新的阅读位置。
function __fushiBeginReadingJump() {
    __fushiYieldReadingAnchor();
    if (__fushiRelazySettling) __fushiSuppressNativeScrollAnchoring(true);
}
function __fushiAnchorJumpTarget(el) {
    if (__fushiRelazySettling) __fushiAnchorReadingAt(el);
}
function __fushiCancelReadingAnchorCapture() {
    if (__fushiReadingAnchorTimer !== null) {
        clearTimeout(__fushiReadingAnchorTimer);
        __fushiReadingAnchorTimer = null;
    }
    __fushiReadingAnchorPending = null;
}
// 每次滚动都重新计时；144Hz 连续滚动期每 80ms 才重设一次定时器（到期再核对距末次滚动是否已满静默期），
// 避免每帧 clearTimeout/setTimeout 与闭包分配。静止够久之后还要真的走过两帧仍没有新的滚动才算停下。
function __fushiScheduleReadingAnchor() {
    const now = performance.now();
    if (__fushiReadingAnchorTimer !== null &&
        __fushiReadingAnchorPending !== null &&
        (now - __fushiReadingAnchorLastArm) < 80) {
        return;
    }
    __fushiCancelReadingAnchorCapture();
    __fushiReadingAnchorLastArm = now;
    const token = {};
    __fushiReadingAnchorPending = token;
    const arm = (delay) => {
        __fushiReadingAnchorTimer = setTimeout(() => {
            __fushiReadingAnchorTimer = null;
            if (__fushiReadingAnchorPending !== token) return;
            const elapsed = performance.now() - __fushiLastScrollAt;
            if (__fushiLastScrollAt > 0 && elapsed < LAZY_WARM_SCROLL_QUIET_MS - 8) {
                arm(LAZY_WARM_SCROLL_QUIET_MS - elapsed);
                return;
            }
            const settled = () => {
                if (__fushiReadingAnchorPending === token) __fushiCaptureReadingAnchor();
            };
            if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => requestAnimationFrame(settled));
            else settled();
        }, delay);
    };
    arm(LAZY_WARM_SCROLL_QUIET_MS);
}
// 放手：不再把阅读位置拉回原处，等滚动停下按新位置重新记。
function __fushiReleaseReadingAnchor() {
    __fushiReadingAnchor = null;
    __fushiScheduleReadingAnchor();
}
// 要主动滚动内容的入口在滚之前调用。预热也一并让路，平滑滚动途中不往同一帧里塞排版。
function __fushiYieldReadingAnchor() {
    __fushiDropPendingScroll();
    if (!__fushiLazyEntriesSupported) return;
    __fushiReleaseReadingAnchor();
    __fushiLastScrollAt = performance.now();
}
// 守位期间滚动位置是不是被别人动过。内容变矮时浏览器会把位置夹到底，那不是滚动。
function __fushiReadingAnchorMovedByOthers(anchor) {
    const now = anchor.scroller.scrollTop;
    if (anchor.at === null || Math.abs(now - anchor.at) < 0.5) {
        anchor.at = now;
        return false;
    }
    const clamped = now < anchor.at && now >= anchor.scroller.scrollHeight - anchor.scroller.clientHeight - 1.5;
    if (clamped) anchor.at = now;
    return !clamped;
}
function __fushiRestoreReadingAnchor() {
    const anchor = __fushiReadingAnchor;
    if (!anchor || !__fushiRelazySettling) return;
    if (__fushiReadingAnchorMovedByOthers(anchor)) {
        __fushiReleaseReadingAnchor();
        return;
    }
    // 锚点被折起 / 筛掉 / 移出文档：没有盒子，位置读出来全是 0，照着补偿会逐帧漂走。就地换一个。
    if (!anchor.el.isConnected || anchor.el.getClientRects().length === 0) {
        __fushiCaptureReadingAnchor();
        return;
    }
    const delta = __fushiClientRect(anchor.el).top - __fushiScrollerTop(anchor.scroller) - anchor.top;
    if (Math.abs(delta) < 0.5) return;
    __fushiScrollByVisual(delta);
    anchor.at = anchor.scroller.scrollTop;
}
// 宽度变化到预热补齐之间逐帧守着。
function __fushiHoldReadingAnchor() {
    if (__fushiReadingAnchor) __fushiReadingAnchor.at = null; // 改宽本身就会挪动滚动位置，落点重新量
    if (__fushiReadingAnchorRaf) return;
    const tick = () => {
        __fushiReadingAnchorRaf = 0;
        if (!__fushiRelazySettling) return;
        __fushiRestoreReadingAnchor();
        __fushiSuppressNativeScrollAnchoring(!!__fushiReadingAnchor);
        __fushiReadingAnchorRaf = requestAnimationFrame(tick);
    };
    __fushiReadingAnchorRaf = requestAnimationFrame(tick);
}
function __fushiOnReadingScroll() {
    if (!__fushiLazyEntriesSupported) return;
    // 守着时自己的补偿也会发 scroll 事件，落点没变就不算滚动。
    if (__fushiRelazySettling && __fushiReadingAnchor && !__fushiReadingAnchorMovedByOthers(__fushiReadingAnchor)) return;
    __fushiReleaseReadingAnchor();
}
if (typeof window !== 'undefined' && typeof window.addEventListener === 'function' && __fushiLazyEntriesSupported) {
    // 手指 / 滚轮 / 按键一来就放手，不等它真的滚动，免得手感上被拽一下。
    for (const type of ['wheel', 'touchmove', 'pointerdown', 'keydown']) {
        window.addEventListener(type, () => {
            if (__fushiRelazySettling) __fushiReleaseReadingAnchor();
        }, { capture: true, passive: true });
    }
}

function __fushiUnlazyEntry(entryEl) {
    entryEl.removeEventListener('contentvisibilityautostatechange', __fushiOnLazyEntryVisibility);
    entryEl.classList.remove('fushi-lazy-entry');
    entryEl.__fushiRenderSkipped = false;
    __fushiReleasedLazy.add(entryEl);
    entryEl.querySelectorAll('.glossary-section > .category-body').forEach(markMasonryDirty);
    scheduleMasonry();
    if (typeof window.__fushiTocNotifyEntryRendered === 'function') {
        window.__fushiTocNotifyEntryRendered();
    }
}

// 尾批建完后，空闲时自上而下把仍按需渲染的词条与长释义段转回普通渲染：用户滚到之前
// 它们大概率已经排好。每个空闲时段按字数预算处理若干项（脚本里只是摘类名，排版成本
// 落在随后那一帧），单帧成本有上界——与旧版「整个巨型词条一帧付清」不同。用户正在滚动
// 时暂停：滚动中靠近视口的段浏览器本就会按需渲染，预热再往同一帧里塞排版只会添堵。
// 查词时视频是暂停的，这段空闲 CPU 不与播放争抢；换词（换代）立即停止。
const LAZY_WARM_CHARS_PER_STEP = 800;   // 4 倍降速下一步约 50ms
const LAZY_WARM_SCROLL_QUIET_MS = 200;
let __fushiLastScrollAt = 0;
let __fushiUserScrollInputAt = 0;
let __fushiWarmId = 0; // 改宽会重新起一轮预热，旧的一轮就此停下
function __fushiNoteUserScrollInput() {
    __fushiUserScrollInputAt = performance.now();
}
function __fushiIsUserScrollingNow() {
    return __fushiUserScrollInputAt > 0 &&
        (performance.now() - __fushiUserScrollInputAt) < LAZY_WARM_SCROLL_QUIET_MS;
}
if (typeof window !== 'undefined') {
    window.__fushiIsUserScrollingNow = __fushiIsUserScrollingNow;
}
function __fushiNoteScroll() {
    __fushiOnReadingScroll();
    // 守阅读位置时的滚动是补偿、不是用户在滑，不该让预热停下来等。
    if (__fushiRelazySettling && __fushiReadingAnchor) return;
    __fushiLastScrollAt = performance.now();
}
if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
    window.addEventListener('scroll', __fushiNoteScroll, { capture: true, passive: true });
}
// 浏览器扩展里弹窗挂在 shadow root 上，滚动容器的 scroll 事件不穿出 shadow 边界，window
// 收不到；在弹窗自己的根上再挂一次（幂等）。
function __fushiWatchPopupScroll() {
    const rootNode = __fushiRootNode();
    if (!rootNode || rootNode === document || rootNode.__fushiScrollWatched) return;
    if (typeof rootNode.addEventListener !== 'function') return;
    rootNode.__fushiScrollWatched = true;
    rootNode.addEventListener('scroll', __fushiNoteScroll, { capture: true, passive: true });
}
function __fushiWarmLazyContent(generation) {
    __fushiWatchPopupScroll();
    const schedule = (typeof requestIdleCallback === 'function')
        ? (fn) => requestIdleCallback(fn, { timeout: 500 })
        : (fn) => setTimeout(fn, 32);
    const warmId = ++__fushiWarmId;
    const step = () => {
        if (generation !== window._renderGeneration || warmId !== __fushiWarmId) return;
        const root = __fushiContainer();
        if (!root || typeof root.querySelector !== 'function') return;
        const sinceScroll = performance.now() - __fushiLastScrollAt;
        if (__fushiLastScrollAt > 0 && sinceScroll < LAZY_WARM_SCROLL_QUIET_MS) {
            setTimeout(() => schedule(step), LAZY_WARM_SCROLL_QUIET_MS - sinceScroll);
            return;
        }
        // 滚动刚停、新位置还没记下：先不放开内容，否则记下的是被顶歪之后的位置。
        const anchorPending = __fushiRelazySettling && __fushiReadingAnchorPending;
        if (anchorPending || __fushiTocMenuWaiting()) { setTimeout(() => schedule(step), LAZY_WARM_SCROLL_QUIET_MS); return; }
        let budget = LAZY_WARM_CHARS_PER_STEP;
        while (budget > 0) {
            const entryEl = root.querySelector(':scope > .entry.fushi-lazy-entry');
            if (entryEl) {
                // 词条本体的排版成本 = 去掉仍切着的段之后剩下的字数。
                let chunked = 0;
                entryEl.querySelectorAll('.fushi-lazy-chunk').forEach(c => {
                    chunked += (c.textContent || '').length;
                });
                budget -= Math.max(1, (entryEl.textContent || '').length - chunked);
                __fushiUnlazyEntry(entryEl);
                continue;
            }
            // 进过预渲染区的段已在事件里回到普通渲染，剩下的都是从没渲染过的。
            const chunk = root.querySelector('.fushi-lazy-chunk');
            if (!chunk) {
                // 最后一批段的高度在下一帧才报上来，那次重铺仍要保住阅读位置。
                setTimeout(() => { if (warmId === __fushiWarmId) __fushiSetRelazySettling(false); }, LAZY_WARM_SCROLL_QUIET_MS);
                return;
            }
            // 字数已含里面嵌着的段，一次放开；逐层放开等于同一段内容重排好几遍。
            budget -= (chunk.textContent || '').length;
            chunk.querySelectorAll('.fushi-lazy-chunk').forEach(__fushiReleaseLazyChunk);
            __fushiReleaseLazyChunk(chunk);
        }
        schedule(step);
    };
    schedule(step);
}

function __fushiBodyRenderSkipped(body) {
    const entryEl = body && typeof body.closest === 'function' ? body.closest('.entry') : null;
    return !!(entryEl && entryEl.__fushiRenderSkipped === true);
}

function observeMasonryTargets() {
    if (!masonrySupported()) return;
    if (!masonryObserver) {
        // 卡片尺寸变化只标脏它所在的 body（其它词条纹丝不动）；找不到所属 body 时退化全量。
        masonryObserver = new ResizeObserver(observed => {
            let scoped = true;
            let changed = false;
            observed.forEach(entry => {
                const target = entry.target;
                // masonry 刚按列宽写完、量完的卡片，ResizeObserver 会在同一轮渲染管线
                // 末尾再报一次（首次 observe 也必报一次）。高度与上一轮量到的一致就
                // 不是「内容变了」，不必再铺一帧——只有 <details> 开关、图片/字体到位
                // 这类真实高度变化才重排。回调跑在布局之后，此处读 offsetHeight 不强制回流。
                if (target.__fushiMasonryHeight !== undefined &&
                    target.__fushiMasonryHeight === target.offsetHeight) {
                    return;
                }
                changed = true;
                const body = masonryBodyOf(target);
                if (body) markMasonryDirty(body); else scoped = false;
            });
            if (!changed) return;
            if (scoped) scheduleMasonry(); else scheduleMasonryAll();
        });
    }
    // 只观察卡片本身（内容高度变化），不观察容器（避免 body.style.height 自触发死循环）；
    // 容器宽度变化由 window resize 覆盖。observe 同一元素幂等，增量新增卡片可安全重观察。
    masonryBodies().forEach(body => {
        [...body.children].forEach(item => {
            if (item.classList.contains('glossary-group')) masonryObserver.observe(item);
        });
    });
}

function scheduleMasonry() {
    if (!masonrySupported()) return;
    // 没标脏任何 body 的调用 = 全量（历史无参语义：resize / 换列数 / 收尾）。
    if (masonryDirtyBodies.size === 0) masonryDirtyAll = true;
    if (masonryRaf) return;
    const generation = window._renderGeneration;
    masonryRaf = requestAnimationFrame(() => {
        masonryRaf = null;
        const all = masonryDirtyAll;
        // 已被换代渲染摘掉的 body 不再铺（它们的卡片也不在 DOM 里了）。
        const dirty = [...masonryDirtyBodies].filter(body => body.isConnected !== false);
        masonryDirtyAll = false;
        masonryDirtyBodies.clear();
        if (generation !== window._renderGeneration) return;
        layoutMasonry(all ? undefined : dirty);
        if (__fushiRelazySettling) __fushiRestoreReadingAnchor();
        // 没在守位时内容自己变了高度（展开词典、图片到位）：锚点离顶边的距离过期了，重新记。
        else if (__fushiReadingAnchor) __fushiScheduleReadingAnchor();
        // 铺完复报高度（容器高度已由 masonry 改写），让宿主给弹窗重新定尺。
        // 尾批在途（首发与末发 popupRendered 之间）的中间高度不报：那些帧的高度
        // 每帧都变，宿主每收一次就重定尺一次弹窗——这就是「弹窗高度反复变」的抖动
        // 本体。宿主要的只有两个稳定值：首词条高度（撤盖板）与全部建完的终高。
        if (!window._renderInProgress) {
            __fushiReportHeightAfterRelayout();
            __fushiUpdateStuckHeaders();
        }
    });
}

function scheduleMasonryAll() {
    masonryDirtyAll = true;
    scheduleMasonry();
}

// ===== 词典标题粘顶（qm9Vw-nIXh）=====
// 粘住与「停在本卡底边、由同列下一本接上」都由 popup.css 的 position:sticky 完成；这里只做
// CSS 做不到的两件事：给粘住的标题挂 .fushi-stuck（实底 / 玻璃，免得正文透上来），以及
// 从粘顶标题开合时保住标题的屏幕位置。

// 滚动容器：app 内是文档本身，扩展里是 shadow root 的宿主元素——沿祖先（跨过 shadow 边界）
// 找第一个真能滚的。
function __fushiPopupScroller() {
    const container = __fushiContainer();
    const docScroller = document.scrollingElement || document.documentElement;
    for (let n = container; n && n !== document.body && n !== document.documentElement;
        n = n.parentElement || (n.parentNode && n.parentNode.host)) {
        let oy = '';
        try { oy = getComputedStyle(n).overflowY; } catch (_) { oy = ''; }
        if (oy === 'auto' || oy === 'scroll') return n;
    }
    return docScroller;
}

function __fushiIsDocScroller(scroller) {
    return scroller === document.scrollingElement || scroller === document.documentElement || scroller === document.body;
}

// 词典名的粘顶线（getBoundingClientRect 空间）：吸顶的词条头底边（80-entry-head.js）。
function __fushiStickyLine() {
    return __fushiHeadLine() + __fushiHeadHeight();
}

let __fushiStuckHeaders = new Set();
function __fushiUpdateStuckHeaders() {
    __fushiUpdateEntryHeads();
    const next = new Set();
    // 屏外被跳过渲染的词条不读几何（BUG-3274）。
    const bodies = masonryBodies().filter(b => !__fushiBodyRenderSkipped(b));
    if (bodies.length) {
        const line = __fushiStickyLine();
        const crosses = node => {
            const r = __fushiClientRect(node);
            return r.top < line - 0.5 && r.bottom > line;
        };
        for (const body of bodies) {
            if (!crosses(body)) continue; // 只有跨过粘顶线的词条里才可能有粘住的标题
            for (const card of body.children) {
                if (card.open !== true || !card.classList.contains('glossary-group') || !crosses(card)) continue;
                const header = card.__fushiSummaryEl || (card.__fushiSummaryEl = card.querySelector('summary'));
                if (header) next.add(header);
            }
        }
    }
    __fushiStuckHeaders.forEach(h => { if (!next.has(h)) h.classList.remove('fushi-stuck'); });
    next.forEach(h => { if (!__fushiStuckHeaders.has(h)) h.classList.add('fushi-stuck'); });
    __fushiStuckHeaders = next;
}

let __fushiStuckRaf = 0;
function __fushiOnStickyScroll() {
    if (__fushiStuckRaf || typeof requestAnimationFrame !== 'function') return;
    __fushiStuckRaf = requestAnimationFrame(() => {
        __fushiStuckRaf = 0;
        __fushiUpdateStuckHeaders();
    });
}
if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
    // scroll 不冒泡：捕获阶段收。扩展的滚动容器是 shadow 宿主本身（在外层文档里），同样到得了这里。
    window.addEventListener('scroll', __fushiOnStickyScroll, { capture: true, passive: true });
}

// 点标题开合一本词典。标题正粘着（卡顶已滚出粘顶线）时返回 true 并在同一帧内做完：
//   · 收起后标题留在手指 / 鼠标下原来的位置，同列下一本紧接在它下面；浏览器默认的开合只改
//     高度、不动滚动，卡顶在屏外时会把收起的标题连同后面几本一起带出视口。
//   · 分列不变：BUG-2998 的「高度变了就重新打包」会让另一列正在读的词典换列、跳位。钉在 body
//     上而不是只管这一次重铺——图片到位、长释义切块预热随后还会改高度、再触发重铺。
// 这样收起的卡再点一次恢复，同样不换列；点一个没粘住的标题就恢复按高度重新打包，返回 false
// 照旧走浏览器默认行为。
function __fushiToggleStuckDictionary(card, header) {
    const body = masonryBodyOf(card);
    if (!body || !masonrySupported()) return false;
    const stuck = card.open === true && __fushiClientRect(card).top < __fushiStickyLine() - 0.5;
    if (!stuck && !(card.open === false && card.__fushiCollapsedWhileStuck)) {
        body.__fushiKeepColumns = false;
        return false;
    }
    body.__fushiKeepColumns = true;
    const anchor = __fushiClientRect(header).top;
    card.open = !card.open;
    card.__fushiCollapsedWhileStuck = !card.open;
    layoutMasonry([body]);
    const delta = __fushiClientRect(header).top - anchor;
    if (Math.abs(delta) >= 0.5) __fushiScrollByVisual(delta);
    __fushiUpdateStuckHeaders();
    return true;
}

// 按屏幕坐标（getBoundingClientRect 空间）的位移滚动，瞬时、不走平滑。
function __fushiScrollByVisual(delta) {
    const scroller = __fushiPopupScroller();
    if (__fushiIsDocScroller(scroller)) {
        window.scrollBy({ top: delta, behavior: 'instant' });
        return;
    }
    // 元素滚动按它自己的 CSS px 算：扩展把字号缩放写在宿主的 style.zoom 上，屏幕位移要折回去。
    const height = scroller.offsetHeight || 0;
    const scale = height > 0 ? __fushiClientRect(scroller).height / height : 1;
    scroller.scrollBy({ top: delta / (scale > 0 ? scale : 1), behavior: 'instant' });
}

// BUG-1833 — the global lookup host parks and rebinds a physical iframe realm.
// Retire every callback/observer that belongs to the old logical card before
// the realm can receive a new frame id. The generation checks cover font/tail/
// masonry callbacks; explicit cancellation also lets the new render schedule
// its own masonry immediately instead of being blocked by an old non-null rAF.
window.__fushiPrepareRealmForReuse = () => {
    window._renderGeneration += 1;
    __fushiResetRelazy();
    window._renderInProgress = false;
    hideGrammarTooltip();
    resetEntryStateChecks();
    if (masonryRaf != null) {
        try { cancelAnimationFrame(masonryRaf); } catch (_) { /* no-op */ }
        masonryRaf = null;
    }
    try { masonryObserver?.disconnect(); } catch (_) { /* no-op */ }
    masonryObserver = null;
    masonryDirtyBodies.clear();
    masonryDirtyAll = false;
    return window._renderGeneration;
};

// 宿主改列数 / 外部触发时可调；渲染钩子已在 _firePopupRendered / updatePopupIncremental 里调。
window.fushiRelayoutDictionaries = () => {
    // 宿主改了弹窗宽（扩展拖拽把手 / 尺寸设置）：grid 列数跟着重算（BUG-3666）。
    updateEffectiveDictColumns();
    if (typeof __fushiFind !== 'undefined' && __fushiFind && typeof __fushiFindSyncStickyTop === 'function') {
        __fushiFindSyncStickyTop(__fushiFind, true);
    }
    observeMasonryTargets();
    scheduleMasonryAll();
};

// 顶层注册用 typeof 守卫：真实浏览器一定有 addEventListener；非浏览器测试壳缺此 API 时
// 跳过注册即可（masonry 本就会被 masonrySupported 门控掉）。
if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
    // 顺序要紧：先切回按需渲染，后面的监听才会去读几何。
    window.addEventListener('resize', __fushiRelazyForWidthChange);
    window.addEventListener('resize', scheduleMasonryAll);
}
// <details> 展开/收起改高度：capture 阶段兜底（ResizeObserver 已是主路，故 shadow 边界不影响正确性）。
// 只重铺被开关的那个词条的 body；事件目标不在 masonry body 内时退化全量。
if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
    document.addEventListener('toggle', event => {
        const body = masonryBodyOf(event && event.target);
        if (body) { markMasonryDirty(body); scheduleMasonry(); } else { scheduleMasonryAll(); }
    }, true);
}

// 真机第 5 轮 — 视口感知的词典列数收敛：TODO-1357 只按平台定默认（桌面 2 列
// Niratan 双栏、移动 1 列「不硬塞多列避免窄屏挤爆」），但面板窗可被拖到很窄，
// 固定多列会让底下的词典玻璃卡互相挤压重叠。这里把同一「窄了就收」判断按真实
// 视口宽度动态化：每列至少 DICT_COLUMN_MIN_WIDTH px（可读下限），有效列数 =
// min(用户设置, 装得下的列数)，写 --dict-columns-effective 供 grid 消费；
// resize 只改 CSS 变量（grid 自动 reflow，零重渲）。in-app 弹窗同规则受益。
const DICT_COLUMN_MIN_WIDTH = 170;
// 触屏设备（主指针 coarse）列宽门槛放宽到 1.5 倍：每列至少 1.5×DICT_COLUMN_MIN_WIDTH
// 才许并排。手机竖屏弹窗 ~360–400px 宽 → 255 门槛下仍是单列，维持「竖着堆叠才是手机上
// 正确形态」的原裁决；平板横屏、in-app 桌面尺寸大窗这类 coarse 且宽的场景按视口正常出
// 多列（审计报告 #1295：老版 coarse→1 把 in-app 弹窗静默锁死单列，没有任何逃生门）。
// BUG-3139：门槛曾是 2 倍（340），手机横屏的视频查词弹窗（384×853@2.81 横过来约 620px
// 宽）永远只装得下一列，用户设了「最多三列」也从不出现两列。fine 指针（桌面）门槛不变。
// CSS grid 与 JS masonry 都经本函数取列数。
function isCoarsePointerType() {
    try {
        return !!(window.matchMedia
            && window.matchMedia('(pointer: coarse)').matches);
    } catch (e) {
        return false;
    }
}
// 视口感知的有效列数（单一真值来源）：min(用户设置 --dict-columns, 每列 ≥DICT_COLUMN_MIN_WIDTH
// px 装得下的列数)。CSS grid 经 --dict-columns-effective 消费、masonry 经 dictColumns() 消费，
// 两者都走此函数——绝不再分叉（历史上 masonry 漏了视口收敛，自动调整对方框布局不生效）。
function __fushiDictColumnFloor() {
    return isCoarsePointerType() ? DICT_COLUMN_MIN_WIDTH * 1.5 : DICT_COLUMN_MIN_WIDTH;
}
function effectiveDictColumns() {
    // 整条阅读一次只有一本词典的一条，不分列。
    if (__fushiArticleState()) return 1;
    // 报告 #1295：coarse 不再「一律单列」，改为提高单列门槛（见上方注释）。
    const colFloor = __fushiDictColumnFloor();
    let configured = 1;
    try {
        // BUG-3274：宿主把 --dict-columns 写在 documentElement 的内联样式上，先读内联值；
        // getComputedStyle 会强制整页样式重算，而 masonry 每帧都要问一次列数（尾批期间实测
        // 占主线程 1/8）。内联没有时才回落计算样式（样式表默认值）。
        const docStyle = document.documentElement.style;
        const inline = docStyle && typeof docStyle.getPropertyValue === 'function'
            ? docStyle.getPropertyValue('--dict-columns') : '';
        configured = parseInt(inline || getComputedStyle(document.documentElement)
            .getPropertyValue('--dict-columns'), 10) || 1;
    } catch (e) {
        configured = 1;
    }
    if (!(configured > 0)) configured = 1;
    // 列宽门槛是 CSS px，比较对象必须是**布局**宽度：A−/A+（documentElement.style.zoom）
    // 改的是 CSS px 与屏幕 px 的比例，视口物理宽不变、可排版的 CSS px 却按 1/zoom 变化。
    // 拿物理宽比，放大字号后仍按小字号时的列数排，卡片被挤成一字一行（反向缩小时少排列）。
    const width = __fushiColumnLayoutWidth();
    const fit = width > 0
        ? Math.max(1, Math.floor(width / colFloor))
        : configured;
    return Math.min(configured, fit);
}
// 词典列实际分到的布局宽度（CSS px）。
// BUG-3666：浏览器扩展把弹窗画进网页里的 shadow root（window.__fushiRoot），这时
// window.innerWidth 是**整张网页**的宽度（桌面上 1000+ px），按它算「装得下几列」永远
// 装得下用户设的上限——370px 宽的弹窗里硬挤三列词典，每列一百来 px、一字一行。
// shadow 宿主的 style.width 是弹窗基准宽（未乘宿主自己的 zoom，正是内容排版用的 CSS px），
// 再按 `max-width: calc(100vw - 16px)` 的视口上限折算；其余宿主（app 内 / app 外整窗
// WebView）弹窗即视口，沿用视口宽 ÷ 文档 zoom。
function __fushiColumnLayoutWidth() {
    const root = window.__fushiRoot;
    const host = root && root.host;
    if (host && host.style) {
        // Only parse explicit px widths (nested extension frames set width: '100%',
        // where parseFloat('100%') === 100 would crush the layout to 100px wide).
        const rawWidth = typeof host.style.width === 'string' ? host.style.width.trim() : '';
        if (rawWidth.endsWith('px')) {
            const base = parseFloat(rawWidth);
            if (base > 0 && isFinite(base)) {
                const hostZoom = parseFloat(host.style.zoom);
                const z = (hostZoom > 0 && isFinite(hostZoom)) ? hostZoom : 1;
                const vw = window.innerWidth || 0;
                return vw > 0 ? Math.min(base, Math.max(0, vw - 16) / z) : base;
            }
        }
    }
    return __fushiViewportWidth() / __fushiDocumentZoom();
}
// documentElement 上的 CSS zoom（A−/A+ 与「词典字号」注入写在这里）；非法值按 1。
function __fushiDocumentZoom() {
    let z = 1;
    try {
        z = parseFloat(document.documentElement.style.zoom);
    } catch (e) {
        z = 1;
    }
    return (z > 0 && isFinite(z)) ? z : 1;
}

// A−/A+ 缩放后的重排入口（宿主的 __fushiApplyPopupViewport 收尾调用）。缩放改了
// #entries-container 的 CSS 宽度，但 masonry 卡片的 inline 宽是上一次按旧宽度写死的 px：
// 收起的卡片高度在 CSS px 下不随 zoom 变，ResizeObserver 不报，于是旧列宽一直留着——
// 放大后两列卡片总宽超过容器，右列被裁出弹窗（PDF 第 2 页「缩放时词典条目溢出」）。
// 这里按新宽度重算有效列数并整体重铺，不依赖 resize / 卡片高度变化去碰运气。
function __fushiRelayoutPopupColumns() {
    __fushiRelazyForWidthChange();
    updateEffectiveDictColumns();
    if (typeof __fushiNavUpdate === 'function') __fushiNavUpdate();
    if (typeof __fushiFind !== 'undefined' && __fushiFind && typeof __fushiFindSyncStickyTop === 'function') {
        __fushiFindSyncStickyTop(__fushiFind, true);
    }
    scheduleMasonryAll();
}
if (typeof window !== 'undefined') window.__fushiRelayoutPopupColumns = __fushiRelayoutPopupColumns;

function updateEffectiveDictColumns() {
    const doc = document.documentElement;
    if (!doc || !doc.style || typeof doc.style.setProperty !== 'function') {
        return;
    }
    const cols = effectiveDictColumns();
    doc.style.setProperty('--dict-columns-effective', String(cols));
}
if (typeof window.addEventListener === 'function'
    && !window.__fushiDictColsResizeHooked) {
    window.__fushiDictColsResizeHooked = true;
    window.addEventListener('resize', updateEffectiveDictColumns);
}

// 查询中的加载态（WebView 内）。宿主在**结果还没到**时推的是搜索期占位（app 内
// `kPopupSearchingPlaceholderResult`，注入 `window.lookupPending = true`）；旧实现把它
// 当成「没有词条」直接画「No results」，查词开始到结果落地之间就会闪一下假空态（Flutter
// 盖板一撤、新结果还没渲染完的那几帧尤其明显）。这里改画加载指示器：
//   · 150ms 后才露出（快查询根本不闪）；
//   · 一旦露出至少停 300ms（结果早到就把这次渲染推迟到满 300ms，避免一闪而过）；
//   · 结果替换掉已露出的指示器时淡入 150ms。
// 指示器是 MD3 Expressive 加载指示器的 CSS 版（主色圆角形状在几种轮廓间变形旋转）；
// 墨水屏 / 系统要求减少动态效果时换成静止三点。与 Flutter 侧 FushiDeferredLoading
// 同一组时长。
//
// 指示器的 infinite 动画只能在「查询确实还在进行、且文档可见」时存在：热槽 WebView
// 初始化 / 关闭复位都会推一次搜索期占位，随后停驻在屏外；Windows 上 WebView2 是纹理
// 合成，停驻页里只要有一个 infinite 动画就会持续出帧（空闲 CPU / GPU）。所以占位
// 本身只是一个**空的** `.popup-loading` 盒子，动画元素到 150ms 阈值、确认仍 pending
// 且文档可见时才插入；任何换 DOM 的渲染、文档转隐藏都会把它摘掉（不是暂停）。
// 注意：app 内热槽 seed / 复位推的也是 `lookupPending = true`（同一个占位单例），
// 页面内无法区分「停驻空闲」与「真在查」——停驻期能否不插指示器取决于宿主是否在
// 停驻时撤掉 pending / 让文档转 hidden。
const POPUP_LOADING_DELAY_MS = 150;
const POPUP_LOADING_MIN_VISIBLE_MS = 300;
const POPUP_RESULTS_FADE_MS = 150;
let __fushiLoadingTimer = 0;
let __fushiLoadingShownAt = 0;
let __fushiLoadingNode = null;
let __fushiDeferredRenderTimer = 0;

function __fushiPopupReducedMotion() {
    try {
        if (document.documentElement.classList.contains('eink')) return true;
        return !!(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches);
    } catch (_) {
        return false;
    }
}

function __fushiPopupDocumentHidden() {
    try {
        return document.visibilityState === 'hidden';
    } catch (_) {
        return false;
    }
}

// 摘掉已插入的指示器元素（动画随元素一起消失），保留空占位盒子；挂起的露出计时作废。
function __fushiUnmountPopupLoadingIndicator() {
    if (__fushiLoadingTimer) clearTimeout(__fushiLoadingTimer);
    __fushiLoadingTimer = 0;
    __fushiLoadingShownAt = 0;
    const node = __fushiLoadingNode;
    if (!node) return;
    node.innerHTML = '';
    node.classList.remove('visible');
    node.classList.remove('is-static');
}

// 阈值到时才插入指示器：仍是同一个占位、仍挂在文档上、宿主仍声明 pending、文档可见。
function __fushiArmPopupLoadingIndicator() {
    if (__fushiLoadingTimer) clearTimeout(__fushiLoadingTimer);
    __fushiLoadingTimer = 0;
    const node = __fushiLoadingNode;
    if (!node || __fushiPopupDocumentHidden()) return;
    __fushiLoadingTimer = setTimeout(() => {
        __fushiLoadingTimer = 0;
        if (node !== __fushiLoadingNode || !node.isConnected) return;
        if (window.lookupPending !== true || __fushiPopupDocumentHidden()) return;
        const still = __fushiPopupReducedMotion();
        // 只插入实际要显示的那一种：静止三点没有动画，变形形状才有。
        node.innerHTML = still
            ? '<div class="popup-loading-dots"><span></span><span></span><span></span></div>'
            : '<div class="popup-loading-shape"></div>';
        if (still) node.classList.add('is-static');
        // 先落一次样式再加 .visible，0→1 的淡入过渡才会真的跑。
        void node.offsetWidth;
        node.classList.add('visible');
        __fushiLoadingShownAt = performance.now();
    }, POPUP_LOADING_DELAY_MS);
}

function renderPopupLoading(container) {
    __fushiUnmountPopupLoadingIndicator();
    container.innerHTML = '<div class="popup-loading" role="status" aria-busy="true"></div>';
    __fushiLoadingNode = container.querySelector('.popup-loading');
    __fushiArmPopupLoadingIndicator();
}

// 文档转隐藏（WebView 被挂起 / 窗口隐藏）：摘掉指示器；重新可见且仍在等结果时按同一
// 150ms 阈值重新插入。
function __fushiOnPopupVisibilityChange() {
    if (__fushiPopupDocumentHidden()) {
        __fushiUnmountPopupLoadingIndicator();
        return;
    }
    const node = __fushiLoadingNode;
    if (node && node.isConnected && window.lookupPending === true
        && !__fushiLoadingShownAt && !__fushiLoadingTimer) {
        __fushiArmPopupLoadingIndicator();
    }
}
if (typeof document !== 'undefined' && document
    && typeof document.addEventListener === 'function'
    && !window.__fushiPopupLoadingVisibilityHooked) {
    window.__fushiPopupLoadingVisibilityHooked = true;
    document.addEventListener('visibilitychange', __fushiOnPopupVisibilityChange);
}

// 本次渲染要替换掉一个已露出的加载指示器、且它露出不足 300ms：返回还要等多久（ms）。
function popupLoadingHoldRemaining(now, shownAt, minVisible) {
    if (!shownAt) return 0;
    return Math.max(0, minVisible - (now - shownAt));
}

// 拍板 design-clipboard-overlay-whole — 应用外覆盖窗根卡顶部的源文本条：整段文字（剪贴板 /
// 选区）在卡上显示全文，点任意字在这张卡里原地重查（Yomitan 式扫描，与应用内查词页的
// SourceLookupTextPanel 同一形态）。描述由宿主 Dart 每次渲染写进 window.__fushiSourceStrip
// （global_lookup_render.dart，SourceLookupStrip.toRenderMap）：{chars: [...], highlight:
// {start, length}}，没有条时为 null。分字、点字取后缀、高亮跨度、制卡例句全在 Dart
// （clipboard_lookup_text_panel.dart / source_lookup_strip.dart）——这里只按 chars 逐字
// 渲染、把被点的下标交回去，自己不切分、不算后缀，两个表面不会各写一套。
// 应用内弹窗与浏览器扩展从不写这个全局，条不出现。
const FUSHI_SOURCE_STRIP_ID = 'fushi-source-strip';
var __fushiSourceStripLastHover = -1;

function __fushiSourceStripLookup(strip, index) {
    if (!fushiHasBridge('sourceStripLookup')) return;
    // 即时反馈：先只框住被点的那个字；宿主查完重渲时换成引擎命中的整词跨度。
    strip.querySelectorAll('.fushi-source-strip-char.fushi-dict-highlight')
        .forEach((n) => n.classList.remove('fushi-dict-highlight'));
    const hit = strip.querySelector('[data-index="' + index + '"]');
    if (hit) hit.classList.add('fushi-dict-highlight');
    const bridge = window.flutter_inappwebview;
    if (bridge && typeof bridge.callHandler === 'function') {
        __fushiPopupBridge.callHandler('sourceStripLookup', index);
    }
}

function __fushiBuildSourceStrip(desc) {
    const chars = desc && Array.isArray(desc.chars) ? desc.chars : null;
    if (!chars || !chars.length) return null;
    const hl = desc.highlight && typeof desc.highlight === 'object' ? desc.highlight : null;
    const hlStart = hl && Number.isFinite(hl.start) ? hl.start : -1;
    const hlEnd = hlStart >= 0 && Number.isFinite(hl.length) ? hlStart + hl.length : -1;
    const strip = el('div', { id: FUSHI_SOURCE_STRIP_ID, className: 'fushi-source-strip' });
    let firstLit = null;
    chars.forEach((ch, i) => {
        const lit = i >= hlStart && i < hlEnd;
        // textContent（绝不 innerHTML）：剪贴板 / 前台程序的文字是不可信数据。
        const span = el('span', {
            className: 'fushi-source-strip-char' + (lit ? ' fushi-dict-highlight' : ''),
            textContent: String(ch),
        });
        span.setAttribute('data-index', String(i));
        if (lit && !firstLit) firstLit = span;
        span.addEventListener('click', (e) => {
            // 截住冒泡：文档级点击处理会把条上的点击当成「点了卡片外」。
            e.preventDefault();
            e.stopPropagation();
            if (__fushiClickEndsTextSelection(e)) return;
            __fushiSourceStripLastHover = i;
            __fushiSourceStripLookup(strip, i);
        });
        // 按住 Shift 悬停 = 点字（与应用内源文本条同一手势）；同一个字只查一次。
        span.addEventListener('mousemove', (e) => {
            if (!e.shiftKey) { __fushiSourceStripLastHover = -1; return; }
            if (__fushiSourceStripLastHover === i) return;
            __fushiSourceStripLastHover = i;
            __fushiSourceStripLookup(strip, i);
        }, { passive: true });
        strip.appendChild(span);
    });
    strip.__fushiFirstLit = firstLit;
    return strip;
}

// 每次 renderPopup 都按当前描述重建（或摘掉）条。条挂在 #entries-container 之前，是词条
// 容器的兄弟：换 innerHTML 不碰它，宿主量的 body 高度把它算进卡片尺寸。
function __fushiRenderSourceStrip(container) {
    const parent = container && container.parentNode;
    if (!parent) return;
    const old = parent.querySelector('#' + FUSHI_SOURCE_STRIP_ID);
    const hadOld = !!old;
    if (old) old.remove();
    __fushiSourceStripLastHover = -1;
    const strip = __fushiBuildSourceStrip(window.__fushiSourceStrip);
    if (!strip) {
        if (hadOld) __fushiScheduleContentResizeReport();
        return;
    }
    parent.insertBefore(strip, container);
    __fushiScheduleContentResizeReport();
    // 条在自己的限高视口里滚：命中的字不在视口内时只滚条本身把它露出来。
    const lit = strip.__fushiFirstLit;
    if (lit && strip.scrollHeight > strip.clientHeight) {
        const top = lit.offsetTop - strip.offsetTop;
        if (top < strip.scrollTop || top + lit.offsetHeight > strip.scrollTop + strip.clientHeight) {
            strip.scrollTop = Math.max(0, top - (strip.clientHeight - lit.offsetHeight) / 2);
        }
    }
}

// 指针是否落在源文本条里（条有自己的点字 / Shift 悬停，不走正文取词与卡外点击）。
function __fushiInSourceStrip(e) {
    const t0 = __fushiEventTarget(e);
    const t = t0 && t0.nodeType === Node.TEXT_NODE ? t0.parentElement : t0;
    return !!(t && typeof t.closest === 'function' && t.closest('.fushi-source-strip'));
}

// ===== 改设置时留住当前查词的状态 =====
// 换词的渲染一切从头开始；改设置的重渲染（fushiSettingsChanged）还是同一个词，用户手动开合过的
// 词典、长按选中的词典、选过的发音要留着，句子草稿与滚动位置也不动。下一轮渲染建到哪张卡就把它的
// 那一份取走，没被取走的（尾批还没建到就又改了一次设置）并进下一份快照。
let __fushiKeptView = null;
let __fushiKeptViewNext = null;
let __fushiRenderedAudioSources = '';

function __fushiViewKey(entryIdx, dictName) {
    return entryIdx + ' ' + dictName;
}

// 开合的卡建好默认状态后调：记下默认值（和它不同才算用户动过），再套上留住的状态。
function __fushiRestoreOpen(details, key) {
    details.__fushiViewKey = key;
    details.__fushiDefaultOpen = details.open === true;
    if (!__fushiKeptView || !__fushiKeptView.open.has(key)) return;
    details.open = __fushiKeptView.open.get(key);
    __fushiKeptView.open.delete(key);
}

function __fushiSnapshotView() {
    const view = {
        open: new Map(__fushiKeptView ? __fushiKeptView.open : []),
        selected: new Map(__fushiKeptView ? __fushiKeptView.selected : []),
    };
    const container = __fushiContainer();
    if (container) {
        for (const details of container.querySelectorAll('details')) {
            if (details.__fushiViewKey === undefined) continue;
            if (details.open !== details.__fushiDefaultOpen) view.open.set(details.__fushiViewKey, details.open);
        }
    }
    for (const [idx, selected] of Object.entries(selectedDictionaries)) {
        view.selected.set(Number(idx), selected.name);
    }
    return view;
}

// 当前查词原样重画一遍（设置变了）。面板整页盖着时滚动位置由面板记着，这里不碰。
function __fushiRerenderKeepingView() {
    __fushiKeptViewNext = __fushiSnapshotView();
    window.resetSelectedDictionaries();
    if (!__fushiSettingsIsOpen()) {
        window.__fushiPendingScrollTop = window.__fushiPendingScrollTop || __fushiPopupScroller().scrollTop;
    }
    window.renderPopup();
}

window.renderPopup = function() {
    // 新的一次渲染 = 新的查词（或换了词条）：「有没有录到声音」重新问宿主。
    __fushiResetCrossAppAudioProbe();
    __fushiDismissCrossAppPanel();
    // 目录菜单 / 搜索条属于上一轮结果。
    __fushiTocReset();
    __fushiNavReset();
    __fushiTocSyncEnabledClass();
    // 有结果要替换已露出的加载指示器：先补足最短停留时间，再真正渲染（宿主等的
    // popupRendered 随之后移，渲染令牌不变）。仍是搜索期占位时不必等。
    if (__fushiDeferredRenderTimer) {
        clearTimeout(__fushiDeferredRenderTimer);
        __fushiDeferredRenderTimer = 0;
    }
    if (window.lookupPending !== true) {
        const hold = popupLoadingHoldRemaining(
            performance.now(), __fushiLoadingShownAt, POPUP_LOADING_MIN_VISIBLE_MS);
        if (hold > 0) {
            __fushiDeferredRenderTimer = setTimeout(() => {
                __fushiDeferredRenderTimer = 0;
                window.renderPopup();
            }, hold);
            return;
        }
    }
    // 走到这里就要换掉当前 DOM：没露出的指示器计时作废、已插入的指示器摘掉（下面
    // 换 innerHTML 也会摘，这里先显式断开引用）；露出过的，结果淡入接上。
    const replacingLoader = __fushiLoadingShownAt > 0;
    __fushiUnmountPopupLoadingIndicator();
    __fushiLoadingNode = null;
    const t0 = performance.now();
    // Invalidate every deferred dictionary-block task from the preceding DOM
    // before taking ANY early return. Previously no-results/kanji-only paths
    // returned before advancing this generation, so an old multi-entry timer
    // could append stale cards into the freshly-rendered empty state.
    const gen = ++window._renderGeneration;
    __fushiKeptView = __fushiKeptViewNext;
    __fushiKeptViewNext = null;
    __fushiResetRelazy();
    // 单色 SVG 外字的着色色值（dict-media.js fushiDictMediaInk）按本轮主题重新取。
    if (typeof fushiResetDictMediaInk === 'function') fushiResetDictMediaInk();
    // 上一轮解析出的单词音频 URL 随换代作废：音频源设置可能已改（BUG-6162）。
    resetAudioUrlCache();
    // 上一轮明确选过的发音只属于上一轮的词；改设置的重渲染还是这个词，除非音频源本身改了。
    const audioSourcesKey = JSON.stringify(window.audioSources || null);
    if (!__fushiKeptView || audioSourcesKey !== __fushiRenderedAudioSources) resetSelectedWordAudio();
    __fushiRenderedAudioSources = audioSourcesKey;
    // 换词重渲染：上一个词的音频源菜单随旧 DOM 作废。
    if (typeof closeAudioSourceMenu === 'function') closeAudioSourceMenu(false);
    // 灯箱挂在 __fushiOverlayParent()（词条容器之外），换 innerHTML 摘不掉它：上一个词的
    // 放大图会盖在新结果上（反馈 GmLVWNpQKc）。它属于旧 DOM，随换代一起关。
    closeImageLightbox();
    // 上一轮的 masonry ResizeObserver 还观察着即将被 innerHTML='' 摘掉的全部卡片：
    // 观察目标被 observer 强引用，热槽 WebView 跨成百上千次查词不重载，这些
    // 已脱离文档的卡片子树就一直攒在内存里。换代时整体断开，新卡片由收尾的
    // observeMasonryTargets 重新观察（幂等）。
    if (masonryObserver) {
        try { masonryObserver.disconnect(); } catch (_) { /* no-op */ }
    }
    // 同理：词条头布局的观察目标随旧词条一起换代；「⋯」菜单属于旧词条，一起关。
    __fushiResetEntryHeads();
    masonryDirtyBodies.clear();
    masonryDirtyAll = false;
    // 变形说明属于上一轮查词结果，不能独立于查询会话存活。它挂在 entries-container
    // 外面，单纯重建词条 DOM 不会移除，因此每轮渲染必须显式关闭并清空（含钉住态）。
    hideGrammarTooltip();
    // BUG-3210：选区快照属于上一轮查词结果。热槽 WebView 跨查词不重载，不清的话
    // 下一次**不经 pointerdown 的**制卡（「调整上下文」确认回点、快捷键/手柄制卡）会
    // 把上一个词释义里选中的文字写进这张卡的 SelectionText。
    clearSelectionSnapshot();
    // Cancel not-yet-visible status probes from the previous DOM before any new
    // entry headers are built. In-flight probes are epoch-gated on completion.
    resetEntryStateChecks();
    // 真机第 5 轮 — settingsJs 可能刚更新了 --dict-columns；渲染前按当前视口
    // 重算有效列数（resize 监听兜住渲染后的窗口拖拽）。
    updateEffectiveDictColumns();
    const container = __fushiContainer();
    if (!container) { _firePopupRendered(); return; }
    __fushiRenderSourceStrip(container);

    const entries = window.lookupEntries;
    // TODO-094 S5: a kanji-dictionary card may be present even with NO term
    // entries (a single kanji that is only in a kanji dictionary, not a term
    // headword). Build it first so it sits above the terms, and so a kanji-only
    // result still renders instead of falling through to "No results".
    let kanjiSection = null;
    try {
        kanjiSection = buildKanjiCards();
    } catch (e) {
        console.error('[popup] renderPopup kanji card render failed', e);
        window.__fushiReportCaughtError('renderPopup.kanjiCard', e);
        kanjiSection = null;
    }

    if ((!entries || !entries.length) && !kanjiSection
        && (window.lookupPending === true || window.lookupIdle === true)) {
        // 搜索期占位：查询还没结束，不是「没有结果」。
        // BUG-3274：宿主推的空闲占位（热槽 seed / 换词复位，lookupIdle=true）同样不是
        // 「没有结果」——换词时隐藏层先收到它（层未翻可见 ⇒ pending=false），旧实现画成
        // 「未找到」留在 DOM 里，结果一慢、宿主兜底强制翻可见就露出假空态。空闲时只留
        // 空占位盒：指示器只在 pending 为真时才会插入（见 __fushiArmPopupLoadingIndicator）。
        renderPopupLoading(container);
        window._renderedGlossaryCounts = [];
        _firePopupRendered();
        return;
    }
    if (replacingLoader && !__fushiPopupReducedMotion() && typeof container.animate === 'function') {
        try {
            container.animate([{ opacity: 0 }, { opacity: 1 }],
                { duration: POPUP_RESULTS_FADE_MS, easing: 'ease-out' });
        } catch (_) { /* no-op */ }
    }

    if ((!entries || !entries.length) && !kanjiSection) {
        // M3E 空态：主题色 tonal 色块里的 search_off 矢量图标 + 标题 + 可选建议，
        // 整块在容器里水平垂直居中（.no-results 跨满所有分栏，见 popup.css）。旧版
        // 是一枚彩色 emoji 放大镜，各平台字形不同、不随主题变色。
        // 应用外查词窗的提示卡（没有选中文字 / 取词失败）：同一个空态，文字换成宿主
        // 每次渲染写进 window.__fushiNotice 的那句（global_lookup_render.dart）。
        const notice = window.__fushiNotice;
        const hint = notice ? notice.hint && escapeHtmlAttribute(notice.hint) : window._noResultsHint;
        const title = notice ? escapeHtmlAttribute(notice.title) : (window._noResultsMessage || 'No results found.');
        const ui = uiTextAttrs();
        container.innerHTML = '<div class="no-results">'
            + '<div class="no-results-icon">' + iconSvg('searchOff') + '</div>'
            + '<div class="no-results-title"' + ui + '>' + title + '</div>'
            + (hint ? '<div class="no-results-hint"' + ui + '>' + hint + '</div>' : '')
            + '</div>';
        __fushiMountBareHead(container);
        window._renderedGlossaryCounts = [];
        _firePopupRendered();
        _emitPopupRenderPerf('complete', t0, 0, { noResults: true });
        return;
    }

    // TODO-833: entries that the hidden-dictionary filter leaves with no visible
    // glossary are skipped (buildEntryElement returns null), so the rendered DOM
    // `.entry` nodes are no longer 1:1 with `entries`. _entryDomIndex maps each
    // entries index to its `.entry` DOM index (or -1 when skipped). _renderedGlossaryCounts
    // stays length=entries.length (the per-entry glossary count we last rendered).
    // updatePopupIncremental relies on this map to locate an entry's node — a bare
    // existingEntries[idx] would otherwise pour entry A's definitions into entry B's
    // card once any earlier entry was skipped.
    let renderedDomCount = 0;
    const entryDomIndex = new Array(entries.length).fill(-1);

    // Kanji-only result (no term entries): render just the kanji card(s).
    if (!entries || !entries.length) {
        container.innerHTML = '';
        if (kanjiSection) {
            container.appendChild(kanjiSection);
        }
        __fushiMountBareHead(container);
        applyCustomCSS();
        window._renderedGlossaryCounts = [];
        if (window.__fushiPopupDebug) { console.log('[popup-perf] renderPopup: ' + (performance.now() - t0).toFixed(1) + 'ms entries=0 kanji=1'); }
        _firePopupRendered();
        _emitPopupRenderPerf('complete', t0, 0, { kanjiOnly: true });
        return;
    }

    let firstEntry = null;
    try {
        container.innerHTML = '';

        // Only the first visible dictionary block belongs to the synchronous
        // reveal path. One entry can still contain many expensive blocks.
        firstEntry = buildEntryElement(entries[0], 0, 1);
        if (firstEntry) {
            __fushiAdoptKanjiSection(firstEntry, kanjiSection);
            container.appendChild(firstEntry);
            __fushiMountFirstEntryHead(firstEntry);
            postProcessRuby(firstEntry);
            entryDomIndex[0] = renderedDomCount++;
        } else {
            // 第一个词条被隐藏词典过滤空了：先只有控件（和汉字卡），后面有词条建成就由它接手。
            if (kanjiSection) container.appendChild(kanjiSection);
            __fushiMountBareHead(container);
        }
        applyCustomCSS();
    } catch (e) {
        // 渲染抛错也发信号让 Dart 翻可见（哪怕内容不全），杜绝永久挂起。
        console.error('[popup] renderPopup first-entry render failed', e);
        window.__fushiReportCaughtError('renderPopup.firstEntry', e);
        try { firstEntry?.remove(); } catch (_) { /* partially appended first card */ }
        window._renderedGlossaryCounts = [];
        window._entryDomIndex = [];
        _firePopupRendered();
        _emitPopupRenderPerf('error', t0, entries.length, { where: 'first-entry' });
        return;
    }

    const firstEntryHasDeferredBlocks =
        !!firstEntry?.__fushiDeferredGlossaryState;
    const hasDeferredWork = firstEntryHasDeferredBlocks || entries.length > 1;
    if (!hasDeferredWork) {
        window._renderedGlossaryCounts = entries.map(
            e => (e && Array.isArray(e.glossaries)) ? e.glossaries.length : 0);
        window._entryDomIndex = entryDomIndex;
        if (window.__fushiPopupDebug) { console.log('[popup-perf] renderPopup: ' + (performance.now() - t0).toFixed(1) + 'ms entries=1'); }
        _firePopupRendered();
        _emitPopupRenderPerf('complete', t0, 1, { firstVisible: true });
        return;
    }

    // 首词条的 header + 第一个可见词典块已经就绪，先让宿主撤盖板；剩余词典块
    // （包括 entries.length === 1 的情况）和后续词条都留给下面的宏任务队列。
    // counts/domIndex 在途值只作占位，最终值由 finishRemainingEntries 写齐。
    window._renderedGlossaryCounts = [entries[0].glossaries.length];
    window._entryDomIndex = [entryDomIndex[0]];
    if (window.__fushiPopupDebug) { console.log('[popup-perf] renderPopup first-entry: ' + (performance.now() - t0).toFixed(1) + 'ms entries=' + entries.length); }
    __fushiEnterMasonryForFirstPaint(firstEntry?.__fushiDeferredGlossaryState?.body);
    _firePopupRendered(true);
    _emitPopupRenderPerf('first-entry-dom', t0, entries.length);

    // 每个宏任务最多创建一个词典块。新词条的 header 与它的首块同任务建立；
    // 同词条余块逐任务追加。generation 变化立即取消旧队列。
    let nextEntryIndex = 1;
    // BUG-3274：尾批词条按需渲染。历史页回退要把滚动位恢复到离开时的像素位置，那个值
    // 是按真实高度量的；屏外词条若只占预估高度，恢复会落错地方——这种渲染全量排版。
    const lazyTailEntries = __fushiLazyEntriesSupported &&
        !(window.__fushiPendingScrollTop > 0);
    let lazyActive = false;
    let activeEntryElement = firstEntryHasDeferredBlocks ? firstEntry : null;
    let activeEntryIndex = activeEntryElement ? 0 : -1;
    let activeEntrySeparator = null;
    const finishRemainingEntries = (
        completedCount = entries.length,
        terminalPhase = 'complete',
        terminalExtra = {},
    ) => {
        const completed = entries.slice(0, completedCount);
        window._renderedGlossaryCounts = completed.map(
            e => (e && Array.isArray(e.glossaries)) ? e.glossaries.length : 0);
        window._entryDomIndex = entryDomIndex.slice(0, completedCount);
        if (window.__fushiPopupDebug) {
            console.log('[popup-perf] renderPopup: ' + (performance.now() - t0).toFixed(1) +
                'ms entries=' + completedCount + '/' + entries.length);
        }
        _firePopupRendered();
        _emitPopupRenderPerf(terminalPhase, t0, completedCount, {
            expectedEntryCount: entries.length,
            ...terminalExtra,
        });
    };
    const activeEntryHasDeferredBlocks = () =>
        !!activeEntryElement?.__fushiDeferredGlossaryState;
    const releaseCompletedActiveEntry = () => {
        if (!activeEntryElement || activeEntryHasDeferredBlocks()) return;
        activeEntryElement = null;
        activeEntryIndex = -1;
        activeEntrySeparator = null;
    };
    const rollbackActiveEntry = () => {
        if (!activeEntryElement || activeEntryIndex < 0) return;
        try { activeEntryElement.remove(); } catch (_) {}
        try { activeEntrySeparator?.remove(); } catch (_) {}
        if (entryDomIndex[activeEntryIndex] >= 0) {
            entryDomIndex[activeEntryIndex] = -1;
            renderedDomCount = Math.max(0, renderedDomCount - 1);
        }
        activeEntryElement = null;
        activeEntryIndex = -1;
        activeEntrySeparator = null;
    };
    const renderNextDictionaryBlock = () => {
        if (gen !== window._renderGeneration) {
            const completedCount = activeEntryElement
                ? Math.max(0, activeEntryIndex)
                : nextEntryIndex;
            _emitPopupRenderPerf('cancelled', t0, completedCount, {
                expectedEntryCount: entries.length,
                reason: 'superseded',
            });
            return;
        }
        // 时间预算分片：一个宏任务里连续建块直到预算用尽，而不是一块一任务。逐块的
        // 抛错回滚 / 收尾语义不变（catch 内 return 直接结束整条链）。
        const sliceStart = performance.now();
        do {
            let taskEntryIndex = activeEntryIndex >= 0
                ? activeEntryIndex
                : nextEntryIndex;
            try {
                if (activeEntryElement) {
                    appendNextDeferredGlossaryBlock(activeEntryElement);
                } else if (nextEntryIndex < entries.length) {
                    const idx = nextEntryIndex++;
                    taskEntryIndex = idx;
                    const entry = entries[idx];
                    const element = entry ? buildEntryElement(entry, idx, 1) : null;
                    if (element) {
                        const fragment = document.createDocumentFragment();
                        let separator = null;
                        // Only add a separator when a card precedes this one; hidden
                        // entries never create either a card or a separator.
                        if (renderedDomCount > 0) {
                            separator = document.createElement('hr');
                            fragment.appendChild(separator);
                        }
                        const isFirstRendered = renderedDomCount === 0;
                        if (isFirstRendered) {
                            container.querySelector(':scope > .entry-header.is-bare')?.remove();
                            __fushiAdoptKanjiSection(element, kanjiSection);
                        }
                        fragment.appendChild(element);
                        entryDomIndex[idx] = renderedDomCount++;
                        if (lazyTailEntries && !lazyActive) {
                            // 已有内容超过两屏才开始延迟：结果少时宿主按内容高度给弹窗
                            // 定尺，预估占位会让它先撑大再缩回；超过两屏时弹窗本就是最大
                            // 高度。一旦成立就不再读几何（读一次即强制排版）。
                            lazyActive = __fushiScrollHeight() >
                                2 * (window.innerHeight || 0);
                        }
                        if (lazyActive) __fushiMarkLazyEntry(element);
                        container.appendChild(fragment);
                        if (isFirstRendered) __fushiMountFirstEntryHead(element);
                        activeEntryElement = element;
                        activeEntryIndex = idx;
                        activeEntrySeparator = separator;
                        postProcessRuby(element);
                    }
                }
            } catch (e) {
                console.error('[popup] renderPopup rest-entries render failed', e);
                window.__fushiReportCaughtError('renderPopup.restEntries', e);
                // Partial cards cannot satisfy the count/map contract. Remove the
                // current card and publish only the trustworthy completed prefix.
                rollbackActiveEntry();
                finishRemainingEntries(
                    Math.max(0, taskEntryIndex),
                    'error',
                    { where: 'dictionary-block' },
                );
                return;
            }
            releaseCompletedActiveEntry();
        } while ((activeEntryElement || nextEntryIndex < entries.length) &&
            performance.now() - sliceStart < TAIL_SLICE_BUDGET_MS);
        if (activeEntryElement || nextEntryIndex < entries.length) {
            // 历史页回退：内容一够高就把滚动位恢复回去，不等尾批全部完成。
            __fushiApplyPendingScrollTop(false);
            scheduleRenderTail(renderNextDictionaryBlock);
            return;
        }
        // Second signal with the same token measures the final all-block height.
        finishRemainingEntries();
        if (__fushiLazyEntriesSupported) __fushiWarmLazyContent(gen);
    };
    scheduleRenderTail(renderNextDictionaryBlock);
};

window.updatePopupIncremental = function() {
    const container = __fushiContainer();
    if (!container || !window.lookupEntries?.length) return;
    if (typeof fushiResetDictMediaInk === 'function') fushiResetDictMediaInk();

    // 首发 popupRendered 后、尾批完成前的窗口：counts/domIndex 是仅含首词条的
    // 临时值，增量 diff 不可靠（else 分支会把尾批在建的词条当新增追加成重复
    // 卡片）。全量重建：renderPopup 换代自动取消 pending 尾批。
    if (window._renderInProgress) {
        window.renderPopup();
        return;
    }

    const entries = window.lookupEntries;
    const prevCounts = window._renderedGlossaryCounts || [];
    // TODO-833: existing `.entry` DOM nodes are NOT 1:1 with `entries` — skipped
    // (empty after hidden-dictionary filter) entries have no node. _entryDomIndex
    // maps each entries index to its `.entry` DOM index (-1 = no node). Index the
    // live NodeList through this map, never by raw entries idx, or A's definitions
    // land in B's card. Fall back to a full renderPopup() if the map is absent
    // (e.g. a render path that predates it) or its length disagrees with prevCounts.
    const domIndex = window._entryDomIndex;
    const existingEntries = container.querySelectorAll(':scope > .entry');
    const mapUsable = Array.isArray(domIndex) && domIndex.length === prevCounts.length;

    for (let idx = 0; idx < entries.length; idx++) {
        const entry = entries[idx];
        const newCount = entry.glossaries.length;

        if (idx < prevCounts.length) {
            if (newCount === prevCounts[idx]) {
                continue;
            }
            // TODO-833: the entry's visible-glossary status may flip when the load
            // attaches a glossary from a non-hidden dictionary to a previously empty
            // (skipped) entry, or removes the last visible one. The incremental
            // in-place update can only patch an existing card; a skipped→visible (or
            // the reverse) transition changes the card count and ordering, so rebuild
            // the whole popup — correct over clever, and rare.
            const nowRenderable = entryGlossaryWrapperOrNull(entry) !== null;
            const domIdx = mapUsable ? domIndex[idx] : idx;
            const hadCard = mapUsable ? domIdx >= 0 : true;
            if (!mapUsable || nowRenderable !== hadCard) {
                window.renderPopup();
                return;
            }
            if (!nowRenderable) {
                continue;
            }
            const entryDiv = existingEntries[domIdx];
            if (!entryDiv) {
                window.renderPopup();
                return;
            }
            const body = entryDiv.querySelector('.glossary-section .category-body');
            if (body) {
                const existingDicts = new Set();
                body.querySelectorAll(':scope > .glossary-group > [data-dictionary]').forEach(
                    node => existingDicts.add(node.getAttribute('data-dictionary')));
                const grouped = {};
                entry.glossaries.forEach(g => {
                    if (isRedirectGlossary(g)) return;
                    if (!grouped[g.dictionary]) grouped[g.dictionary] = [];
                    grouped[g.dictionary].push({
                        content: g.content,
                        definitionTags: g.definitionTags,
                        termTags: g.termTags,
                        remote: g.remote === true,
                    });
                });
                // TODO-845: the auto-expand threshold keys off each block's global
                // index within the entry's glossary body. New blocks land *after*
                // the already-rendered ones, so seed appendIndex with the live count
                // of visible `.glossary-group` children and bump it per appended
                // block — same `dictIdx < autoExpandN` rule as the first-paint loop,
                // never a bare `false` (which would forbid any incremental expand).
                // totalDicts must be the entry's POST-append block count: the row-based
                // threshold caps columns at the real card count, so counting only the
                // already-rendered blocks would under-report columns and collapse cards
                // that the finished layout does have room to expand.
                let appendIndex =
                    body.querySelectorAll(':scope > .glossary-group').length;
                const appendDictNames = Object.keys(grouped)
                    .filter(dictName => !existingDicts.has(dictName));
                const totalDicts = appendIndex + appendDictNames.length;
                for (const dictName of appendDictNames) {
                    const section = createGlossarySection(dictName, grouped[dictName], appendIndex, idx, totalDicts);
                    appendIndex++;
                    body.appendChild(section);
                    postProcessRuby(section);
                }
            }
        } else {
            // TODO-833: newly appended entry — skip it entirely (no card, no hr) when
            // the hidden-dictionary filter leaves it with no visible glossary.
            const newElement = buildEntryElement(entry, idx);
            if (!newElement) {
                continue;
            }
            const bare = container.querySelector(':scope > .entry-header.is-bare');
            const isFirstRendered = !container.querySelector(':scope > .entry');
            if (isFirstRendered) {
                if (bare) bare.remove();
                __fushiAdoptKanjiSection(newElement, container.querySelector(':scope > .kanji-card-section'));
            } else {
                container.appendChild(document.createElement('hr'));
            }
            container.appendChild(newElement);
            if (isFirstRendered) __fushiMountFirstEntryHead(newElement);
            postProcessRuby(newElement);
        }
    }

    // TODO-833: rebuild the dom-index map so a subsequent incremental call still
    // locates nodes correctly (tail entries may have been skipped above).
    const rebuiltDomIndex = new Array(entries.length).fill(-1);
    const finalEntries = container.querySelectorAll(':scope > .entry');
    let domCursor = 0;
    for (let idx = 0; idx < entries.length; idx++) {
        if (entryGlossaryWrapperOrNull(entries[idx]) !== null) {
            rebuiltDomIndex[idx] = domCursor < finalEntries.length ? domCursor : -1;
            domCursor++;
        }
    }
    window._renderedGlossaryCounts = entries.map(e => e.glossaries.length);
    window._entryDomIndex = rebuiltDomIndex;
    applyCustomCSS();

    // 增量追加了新的词典方框，重排 masonry 并观察新卡片。
    window.fushiRelayoutDictionaries();
    if (typeof __fushiNavUpdate === 'function') __fushiNavUpdate();

    __fushiPopupBridge.callHandler('popupRendered',
        __fushiReportedContentHeight(),
        window.__fushiRenderToken || 0,
        window.innerHeight || document.documentElement.clientHeight || 0);
};


// BUG-260: finer mouse-wheel scroll granularity for the lookup popup.
//
// The popup has no wheel listener of its own, so wheel events fell through to
// the WebView's native page scroll, which steps a fixed, coarse number of CSS
// px per notch. Worse, dictionary_popup_webview injects
// `document.documentElement.style.zoom` (popupContentZoom, follows UI scale +
// dictionary font size): a scroll of D *layout* px moves D*zoom px on screen,
// so any zoom>1 amplifies the already-coarse native step and each notch jumps
// even further. Result: scrolling feels chunky, unlike a normal web page.
//
// Take over 'wheel' (passive:false so preventDefault works), normalize the
// delta across deltaMode (LINE/PAGE report in lines/pages, not px), apply a
// smaller fraction so a single notch travels a browser-like distance, cap one
// unusually large device delta in visual pixels, then divide the layout-px
// scroll amount by the current zoom so the *visual* step is the same regardless
// of zoom (a V-px visual move needs V/zoom layout px). behavior:auto keeps it
// crisp (no smooth-scroll lag stacking up across rapid notches).
//
// Inner vertically-scrollable containers (the description overlay, any glossary
// element with its own y-overflow) keep native scroll until they hit a boundary,
// so nested scroll regions are not stolen — only the main document scroll, which
// is the coarse one, is refined.
const POPUP_WHEEL_PIXEL_FACTOR = 0.48;      // fraction of the raw px delta (coarse mouse notch)
const POPUP_WHEEL_MAX_VISUAL_STEP = 120;    // px cap after scaling, before zoom
const POPUP_WHEEL_LINE_HEIGHT = 16;         // px per line for deltaMode === LINE
// BUG-870: a precision touchpad / high-resolution wheel reports deltaMode=PIXEL
// with small per-frame deltas; the coarse-mouse downscale (tuned for a notch,
// deltaY≈100-120) makes those devices too slow — the "very hard to scroll"
// symptom. A pixel-mode frame whose |deltaY| is below this many px is treated as a
// fine device and scrolls ~1:1 (factor 1.0, still zoom-corrected); at/above it is a
// coarse mouse notch and keeps the 0.48 taming. A mouse notch on WebView2/Chromium
// is ≈100px, well above this; slow touchpad frames are well below.
const POPUP_WHEEL_MOUSE_NOTCH_PX = 60;
const POPUP_WHEEL_TRACKPAD_FACTOR = 1.0;    // fine devices: natural 1:1, no downscale
// TODO-1387: a wheel frame counts as "horizontal" (left to native) only when the
// horizontal delta leads the vertical delta by MORE than this many px. A touchpad
// two-finger *vertical* scroll carries horizontal jitter that momentarily exceeds
// deltaY; without this slack those frames were dropped and the scroll felt choppy.
const POPUP_WHEEL_HORIZONTAL_MARGIN = 6;
// TODO-1387: sub-pixel wheel remainder carried across events (see the wheel
// handler for the full rationale). Keyed to the surface being scrolled and reset
// after an idle gap so a stale carry can never trigger a delayed jump.
const POPUP_WHEEL_RESIDUAL_IDLE_MS = 200;
let _popupWheelResidual = 0;
let _popupWheelResidualSurface = null;
let _popupWheelResidualAt = 0;
// BUG-870: device-class latch for the current gesture. A small pixel-mode frame
// marks the stream as a fine device (touchpad / hi-res wheel); it stays latched
// until the idle/surface reset so one occasional large mid-fling frame is not
// mis-classified as a coarse mouse notch and momentarily over-tamed.
let _popupWheelFineDevice = false;
// BUG-2834: 粗滚轮一格不再 behavior:auto 瞬跳——以 rAF 指数缓动走到目标，连拨从
// 尚未到达的目标继续累加（与正文阅读器 kContinuousWheelScrollJs、Flutter 侧
// SmoothWheelScrollScope 同一手感）。距离不变（仍是 48px 视觉步长 / zoom），只补
// 插值。触控板 / 高精度滚轮本身连续上报，仍 1:1 同步；墨水屏瞬时模式不缓动。缓动
// 途中表面被别处滚动（键盘、跳词条、scrollIntoView）就让位；贴边就停。
const POPUP_WHEEL_EASE_FACTOR = 0.18;
const POPUP_WHEEL_EASE_SNAP_PX = 0.5;
let _popupWheelEase = null; // { surface, target, pos, raf }
function popupWheelEaseRead(surface) {
    return surface ? surface.scrollTop : window.scrollY;
}
function popupWheelMove(surface, delta) {
    if (surface) { surface.scrollBy({ top: delta, behavior: 'auto' }); }
    else { window.scrollBy({ top: delta, behavior: 'auto' }); }
}
function popupWheelEaseStop() {
    const ease = _popupWheelEase;
    _popupWheelEase = null;
    if (ease && ease.raf && typeof cancelAnimationFrame === 'function') {
        cancelAnimationFrame(ease.raf);
    }
}
function popupWheelEaseFrame() {
    const ease = _popupWheelEase;
    if (!ease) return;
    ease.raf = 0;
    const shown = popupWheelEaseRead(ease.surface);
    if (Math.abs(shown - ease.pos) > 2) { _popupWheelEase = null; return; }
    const remaining = ease.target - ease.pos;
    const next = Math.abs(remaining) <= POPUP_WHEEL_EASE_SNAP_PX
        ? ease.target
        : ease.pos + remaining * POPUP_WHEEL_EASE_FACTOR;
    popupWheelMove(ease.surface, next - shown);
    const stuck = Math.abs(next - shown) >= 1 &&
        Math.abs(popupWheelEaseRead(ease.surface) - shown) < 0.5;
    if (stuck || next === ease.target) { _popupWheelEase = null; return; }
    ease.pos = next;
    ease.raf = requestAnimationFrame(popupWheelEaseFrame);
}
function popupWheelEaseBy(surface, step) {
    if (typeof requestAnimationFrame !== 'function') {
        popupWheelMove(surface, step);
        return;
    }
    let ease = _popupWheelEase;
    const forward = step > 0;
    if (!ease || ease.surface !== surface || (ease.target > ease.pos) !== forward) {
        popupWheelEaseStop();
        const shown = popupWheelEaseRead(surface);
        ease = { surface, target: shown, pos: shown, raf: 0 };
        _popupWheelEase = ease;
    }
    ease.target += step;
    if (!ease.raf) ease.raf = requestAnimationFrame(popupWheelEaseFrame);
}
// BUG-2284: 墨水屏「瞬时滚动」（app 设置 lookup.popup_instant_scroll，经
// popup_settings_injection / 扩展 theme 下发 window.__fushiPopupInstantScroll）。
// 墨水屏刷一次全屏才划算，按 delta 比例的连续滚动会一路刷出残影；开启后滚轮改成
// 「每次手势跳固定距离」——步长 = 被滚表面视口高度 × VIEWPORT_FRACTION，乘用户的
// 滚轮速度倍率后夹在 [MIN_STEP, 一屏] 内（永不跳过整屏内容），并在 COOLDOWN_MS 内
// 吃掉后续帧：触控板一次惯性滑动会连发几十帧，不合并就直接跳到底。
const POPUP_EINK_WHEEL_VIEWPORT_FRACTION = 0.5; // 一次跳半屏
const POPUP_EINK_WHEEL_MIN_STEP = 48;           // 视口异常小时的下限（布局 px）
const POPUP_EINK_WHEEL_COOLDOWN_MS = 140;       // 一次手势内的跳跃合并窗口
let _popupEinkWheelAt = 0;
// 步长比例用户可调：滚轮 / 触摸各一个旋钮（app 设置 lookup.popup_instant_scroll_
// {wheel,touch}_step，偏好 popup_instant_scroll_{wheel,touch}_step）。in-app 由
// popup_settings_injection 注入 window.__fushiPopupInstantScroll{Wheel,Touch}Step；
// 扩展经查词响应 theme 的 --fushi-instant-scroll-wheel-step 由 content.js /
// side-panel.js 设同名全局（触摸半边扩展侧不挂，见 BUG-2415 块注释）。缺省 / 非法
// → 上面的 VIEWPORT_FRACTION 常量，即改前行为；夹在 [0.1, 1]，与 Dart 侧 clamp 同界。
const POPUP_EINK_STEP_FRACTION_MIN = 0.1;
function popupEinkStepFraction(value, fallback) {
    if (typeof value !== 'number' || !isFinite(value) || value <= 0) return fallback;
    return Math.min(1, Math.max(POPUP_EINK_STEP_FRACTION_MIN, value));
}
// 被滚表面的视口高度，单位与 scrollBy 的实参一致（布局 px）。扩展的滚动者是 shadow
// host（zoom 设在 host 上，clientHeight 已是它自己的布局 px）；in-app 滚 document，
// window.innerHeight 是视觉 px，要除以 documentElement 的 zoom 才是布局 px。
function popupEinkWheelExtent(scroller) {
    if (scroller && scroller.clientHeight > 0) return scroller.clientHeight;
    return (window.innerHeight || 0) / popupCurrentZoom(null);
}
function popupCurrentZoom(scroller) {
    // BUG-688: read the zoom of the surface we are about to scroll. The in-app
    // popup zooms document.documentElement (popup_settings_injection.dart sets
    // documentElement.style.zoom); the extension floating popup zooms the shadow
    // host instead (content.js fushiRender sets host.style.zoom). Inner scrollable
    // elements inside the in-app document inherit documentElement's zoom.
    const raw = (scroller && scroller.style && scroller.style.zoom) ||
        (document.documentElement && document.documentElement.style && document.documentElement.style.zoom);
    const z = parseFloat(raw);
    return (Number.isFinite(z) && z > 0) ? z : 1;
}
// Normalize a wheel delta (any axis) to CSS pixels, accounting for deltaMode.
function popupWheelDeltaToPixels(delta, deltaMode, pageExtent) {
    if (deltaMode === 1 /* DOM_DELTA_LINE */) {
        return delta * POPUP_WHEEL_LINE_HEIGHT;
    }
    if (deltaMode === 2 /* DOM_DELTA_PAGE */) {
        return delta * (pageExtent || POPUP_WHEEL_LINE_HEIGHT);
    }
    return delta; // DOM_DELTA_PIXEL
}
function popupIsNonNotchWheelDelta(wd) {
    if (typeof wd !== 'number' || !Number.isFinite(wd) || wd === 0) return false;
    const abs = Math.abs(wd);
    // 原生层跨帧保留亚单位滚轮余量（|residual| < 1）时，触控板下滑残余与随后反向的
    // 物理鼠标滚轮首格（±120）相加可能截断成 ±119 或 ±121；给 120 整数倍留 ±1 容差，
    // 既杜绝物理鼠标首格误锁成细粒度设备，又完整识别触控板细粒度/快滑非整格帧。
    if (abs < 119) return true;
    const rem = abs % 120;
    return rem > 1 && rem < 119;
}
function popupClampWheelVisualStep(step) {
    if (!Number.isFinite(step) || step === 0) {
        return 0;
    }
    if (Math.abs(step) <= POPUP_WHEEL_MAX_VISUAL_STEP) {
        return step;
    }
    return Math.sign(step) * POPUP_WHEEL_MAX_VISUAL_STEP;
}
let _popupWheelTargetCacheKey = null;
let _popupWheelTargetCacheAt = 0;
let _popupWheelTargetCacheList = null;

function popupVerticalOverflowAncestors(target) {
    const now = typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now();
    if (target && target === _popupWheelTargetCacheKey &&
        _popupWheelTargetCacheList !== null &&
        (now - _popupWheelTargetCacheAt) <= POPUP_WHEEL_RESIDUAL_IDLE_MS) {
        _popupWheelTargetCacheAt = now;
        return _popupWheelTargetCacheList;
    }
    const host = __fushiShadowHost();
    let node = (target && target.nodeType === Node.TEXT_NODE)
        ? target.parentElement : target;
    const list = [];
    while (node && node !== host && node !== document.body && node !== document.documentElement) {
        const style = window.getComputedStyle(node);
        const oy = style && style.overflowY;
        if (oy === 'auto' || oy === 'scroll') {
            const ox = style && style.overflowX;
            // BUG-3288 同类陷阱：横向滚动包装（overflow-x: auto）会把 overflow-y: visible
            // 隐式提升成 auto，注音/行高溢出 1–6px 就被误判成纵向滚动容器。
            const minOverflow = (ox === 'auto' || ox === 'scroll') ? 8 : 2;
            list.push({ node, minOverflow });
        }
        node = node.parentElement;
    }
    _popupWheelTargetCacheKey = target || null;
    _popupWheelTargetCacheAt = now;
    _popupWheelTargetCacheList = list;
    return list;
}

function popupFindInnerVerticalScroller(target, deltaPx) {
    const candidates = popupVerticalOverflowAncestors(target);
    for (let i = 0; i < candidates.length; i++) {
        const { node, minOverflow } = candidates[i];
        if (node.scrollHeight <= node.clientHeight + minOverflow) continue;
        const atTop = node.scrollTop <= 0.5;
        const atBottom = node.scrollTop + node.clientHeight >= node.scrollHeight - 1;
        if ((deltaPx < 0 && !atTop) || (deltaPx > 0 && !atBottom)) {
            return node;
        }
    }
    return null;
}

// Walk up from the event target looking for an ancestor that can still consume
// this vertical wheel natively (it scrolls on Y and is not yet at the boundary
// in the wheel's direction). In native browsers / extension content scripts we
// leave the event to the browser's compositor; in-app WebView2 receives synthetic
// SendMouseInput(WHEEL) ticks whose native handler suffers BUG-5555 smooth-scroll
// resets and 500ms boundary scroll-latching, so in-app returns false here and
// drives the matched inner scroller 1:1 below.
function popupAncestorAbsorbsVerticalWheel(target, deltaPx) {
    if (typeof window !== 'undefined' && window.flutter_inappwebview) {
        return false;
    }
    return popupFindInnerVerticalScroller(target, deltaPx) !== null;
}
// 查词弹窗 scope 的滚轮绑定（scope 全部动作：上/下一个词条 = Yomitan 的 Next/Previous
// entry，默认 Alt+滚轮下/上；制卡 / 发音默认不绑）。in-app 与 app 外由
// popup_settings_injection 注入 window.__fushiPopupWheelBindings 覆盖成用户在「快捷键」
// 设置里配的绑定；浏览器扩展没有那条注入通道，就吃这里的默认值。
const FUSHI_POPUP_WHEEL_DEFAULT_BINDINGS = {
    mine: [],
    next: [{ dir: 'down', mods: ['alt'] }],
    prev: [{ dir: 'up', mods: ['alt'] }],
    audio: [],
    toc: [],
    find: [],
};
// 本次 wheel 事件命中哪个弹窗动作（FUSHI_POPUP_ACTIONS 之一）/ null。
// 判据：deltaY 的符号给方向，修饰键集合全等（fushiPopupMatchAction）。裸滚轮永远留给
// 内容滚动，绝不劫持。
function popupWheelAction(e) {
    const raw = window.__fushiPopupWheelBindings;
    const cfg = (raw && typeof raw === 'object')
        ? raw
        : FUSHI_POPUP_WHEEL_DEFAULT_BINDINGS;
    const dir = e.deltaY > 0 ? 'down' : (e.deltaY < 0 ? 'up' : null);
    if (!dir) return null;
    const pressed = fushiPopupPressedMods(e);
    if (pressed.length === 0) return null;
    return fushiPopupMatchAction(cfg, pressed, (b) => b.dir === dir);
}
/* BUG-1078: this listener is non-passive by necessity (it preventDefault()s to
   re-implement popup scrolling), but a RESIDENT non-passive document wheel
   listener forces the browser off the compositor fast-scroll path on every page
   the extension content script touches. Two-part fix:
   - in-app popup WebView (no chrome.runtime): the document IS the popup — keep
     the resident document listener exactly as before (BUG-1026 wheel speed,
     BUG-1065 DPR parity and the Alt+wheel entry navigation all live here);
   - extension content script: never attach to document. The handler is exposed
     as window.__fushiPopupWheelListener and content.js mounts it on the popup
     shadow host ({passive:false}) when the popup is created, unmounting it in
     fushiRemoveContainer — host pages carry ZERO non-passive wheel listeners
     while no popup is open. */
const __fushiPopupWheelListener = (e) => {
    // BUG-1078 前置早退：先用最廉价的判定（一次 composedPath + indexOf）解析滚轮
    // 表面。扩展 content script 里滚轮不在弹窗 shadow 内 ⇒ 与弹窗无关，立即放行
    // 原生滚动——昂贵的祖先 getComputedStyle/scrollHeight 遍历和词条导航判定都不再
    // 为宿主页滚轮买单。（BUG-732 的放行守卫从 preventDefault 前挪到最前；挂载本身
    // 已随 BUG-1078 懒装到 shadow host，此守卫是纵深防御 + in-app/扩展共用判据。）
    let scroller = __fushiWheelScroller(e);
    const inExtensionContentScript =
        typeof chrome !== 'undefined' && !!(chrome.runtime && chrome.runtime.id);
    if (!scroller && inExtensionContentScript) return;
    // 反馈 UIF7NkYCjL：弹窗里的滚轮一律不许冒泡到宿主页。下面几条早退（Ctrl 缩放、
    // 横滚、祖先自己能滚、词条导航 blocked）只是「不接管滚动」，事件却会继续冒到站点——
    // b 站播放器在祖先上监听 wheel 调音量。只截传播、不 preventDefault，原生滚动照常。
    if (scroller && inExtensionContentScript) e.stopPropagation();
    // 弹窗动作的滚轮绑定先于一切滚动处理判定（否则 ctrlKey 早退会吃掉 Ctrl 系绑定）。
    // 只有动作真的执行了（fushiPopupRunAction 返回 true）才吞掉事件：单词条 / 已到首尾、
    // 没有可点的制卡 / 发音按钮时，这一帧继续走下面的正常滚动，弹窗不会「按住 Alt 就
    // 滚不动」。作用域判据由上面的前置早退保证：走到这里的滚轮要么在弹窗 shadow 内
    // （扩展），要么整份文档就是弹窗（in-app）。
    const popupAction = popupWheelAction(e);
    if (popupAction && window.fushiPopupRunAction(popupAction) === true) {
        e.preventDefault();
        return;
    }
    // Ignore zoom gestures (ctrl+wheel / pinch) and predominantly-horizontal wheels.
    if (e.ctrlKey) return;
    // TODO-1387: treat a frame as horizontal (leave it to native) only when the
    // horizontal delta clearly leads the vertical one. Strict '>' (was '<=') keeps
    // 45deg / equal-magnitude frames scrolling vertically instead of dropping them;
    // the HORIZONTAL_MARGIN slack stops touchpad horizontal jitter from shredding a
    // genuine vertical two-finger scroll frame-by-frame. A pure horizontal wheel
    // (deltaY 0) or shift+wheel still falls through to native scrolling.
    const absY = Math.abs(e.deltaY);
    const absX = Math.abs(e.deltaX);
    if (absY === 0) return;
    if (absX > absY + POPUP_WHEEL_HORIZONTAL_MARGIN) return;
    const deltaPx = popupWheelDeltaToPixels(e.deltaY, e.deltaMode, window.innerHeight);
    if (deltaPx === 0) return;
    if (popupAncestorAbsorbsVerticalWheel(__fushiEventTarget(e), deltaPx)) return;
    if (!scroller) {
        const innerScroller = popupFindInnerVerticalScroller(__fushiEventTarget(e), deltaPx);
        if (innerScroller) scroller = innerScroller;
    }
    __fushiNoteUserScrollInput();
    // BUG-732: 这段缩放平滑滚动只服务查词弹窗。扩展里弹窗是宿主页上的 shadow 覆盖层，
    // __fushiWheelScroller 仅当滚轮 composedPath 穿过弹窗 shadow 才返回 host（scroller
    // 已在本监听最顶部解析并早退）；返回 null 时唯一合法「滚 window」的表面是 in-app
    // 弹窗文档（整份文档即弹窗，且无 chrome.runtime）。普通网页上扩展 content script 有
    // chrome.runtime.id，滚轮不在弹窗内已在顶部放行原生滚动：否则整页会被
    // POPUP_WHEEL_PIXEL_FACTOR(0.48) 降速 + preventDefault 抢走原生滚动。
    e.preventDefault();
    // TODO-1387: carry the sub-pixel remainder across events; BUG-870: also reset
    // the device-class latch here so each new gesture is classified fresh. A
    // precision touchpad reports deltaMode=PIXEL with small fractional deltaY;
    // after the zoom divide each frame can be a fraction of a layout pixel.
    // scrollBy only moves whole (sub)pixels, so without the accumulator the
    // fraction was discarded every frame — preventDefault killed native scroll
    // while the popup advanced ~0px. Accumulate the fraction and emit only the
    // whole part, keeping the remainder for the next event. Reset the carry (and
    // the latch) on a surface switch or after an idle gap so a stale remainder can
    // never cause a delayed jump.
    const nowMs = performance.now();
    if (scroller !== _popupWheelResidualSurface ||
        (nowMs - _popupWheelResidualAt) > POPUP_WHEEL_RESIDUAL_IDLE_MS) {
        _popupWheelResidual = 0;
        _popupWheelResidualSurface = scroller;
        _popupWheelFineDevice = false;
    }
    _popupWheelResidualAt = nowMs;
    // BUG-870: the 0.48 downscale is tuned for a COARSE mouse notch (deltaMode
    // PIXEL, deltaY≈100-120 → visualStep≈48) so a notch does not jump a huge
    // chunk. A precision touchpad / hi-res wheel reports small pixel deltas;
    // applying the coarse-mouse factor to them makes scrolling unnaturally slow.
    // Classify per gesture: a small pixel-mode frame latches the stream as a fine
    // device (kept until the idle reset above, so an occasional large mid-fling
    // frame is not mis-tamed); fine devices scroll ~1:1 (factor 1.0, still divided
    // by zoom below). LINE/PAGE mode is always a classic mouse.
    const nonNotchWheelDelta =
        popupIsNonNotchWheelDelta(e.wheelDeltaY) ||
        popupIsNonNotchWheelDelta(e.wheelDeltaX);
    const fineFrame = e.deltaMode === 0 &&
        (absY < POPUP_WHEEL_MOUSE_NOTCH_PX || absX > 0 || nonNotchWheelDelta);
    if (fineFrame) { _popupWheelFineDevice = true; }
    const coarseMouseNotch = !_popupWheelFineDevice &&
        (e.deltaMode !== 0 || absY >= POPUP_WHEEL_MOUSE_NOTCH_PX);
    // BUG-1026: 用户可调「滚轮速度」倍率。in-app 由 popup_settings_injection 注入
    // window.__fushiPopupWheelSpeed；浏览器扩展经查词响应 theme 的 --fushi-wheel-speed
    // 由 content.js 设同名全局（content/popup 同隔离世界共享 window）。缺省/非法 → 1.0，
    // 与改前逐帧一致。倍率同乘粗鼠标(0.24)与触控板(1.0)，作为统一滚轮速度旋钮。
    const wheelSpeed = (typeof window.__fushiPopupWheelSpeed === 'number' &&
        isFinite(window.__fushiPopupWheelSpeed) && window.__fushiPopupWheelSpeed > 0)
        ? window.__fushiPopupWheelSpeed
        : 1;
    // BUG-2284: 墨水屏瞬时滚动——固定距离跳，不按 delta 比例连续滚。放在这里是因为
    // 它要复用上面已解析的 wheelSpeed（同一个「滚轮速度」旋钮同时缩放两种模式）与
    // scroller/deltaPx，且必须走在比例滚动的 factor/亚像素余量之前把事件吃掉。
    if (window.__fushiPopupInstantScroll) {
        if ((nowMs - _popupEinkWheelAt) < POPUP_EINK_WHEEL_COOLDOWN_MS) return;
        _popupEinkWheelAt = nowMs;
        _popupWheelResidual = 0; // 比例模式的余量在瞬时模式下无意义，切换回去也别延迟跳
        popupWheelEaseStop();
        const extent = popupEinkWheelExtent(scroller);
        const wheelFraction = popupEinkStepFraction(
            window.__fushiPopupInstantScrollWheelStep, POPUP_EINK_WHEEL_VIEWPORT_FRACTION);
        const jump = Math.max(
            POPUP_EINK_WHEEL_MIN_STEP,
            Math.min(extent, extent * wheelFraction * wheelSpeed));
        const step = Math.trunc(deltaPx < 0 ? -jump : jump);
        if (step === 0) return;
        if (scroller) { scroller.scrollBy({ top: step, behavior: 'auto' }); }
        else { window.scrollBy({ top: step, behavior: 'auto' }); }
        return;
    }
    const factor = (coarseMouseNotch
        ? POPUP_WHEEL_PIXEL_FACTOR
        : POPUP_WHEEL_TRACKPAD_FACTOR) * wheelSpeed;
    // Scale the notch, cap unusually large coarse-mouse deltas, then divide by
    // zoom so the on-screen step is zoom-independent. Latched fine devices
    // (touchpad / hi-res wheel) track finger travel 1:1 without the 120px notch cap.
    const rawVisualStep = deltaPx * factor;
    const visualStep = coarseMouseNotch
        ? popupClampWheelVisualStep(rawVisualStep)
        : rawVisualStep;
    // BUG-688: scroll the surface the wheel is actually over. Extension popup:
    // the shadow host is the scroll container (the ancestor walk above cannot
    // cross the shadow boundary, so it never absorbs there). In-app popup and
    // wheels over the host page: the window, exactly as before the shadow move.
    const layoutStep = visualStep / popupCurrentZoom(scroller);
    // BUG-2834: 粗滚轮一格缓动到位（同距离、只补插值）；其余设备逐帧 1:1，并把
    // 尚未走完的同表面缓动余量折回同步累加器，避免快滑首拍误入缓动后下一拍切换时丢行程。
    if (coarseMouseNotch) {
        popupWheelEaseBy(scroller, layoutStep);
        return;
    }
    if (_popupWheelEase && _popupWheelEase.surface === scroller) {
        const pending = _popupWheelEase.target - popupWheelEaseRead(scroller);
        if (Number.isFinite(pending)) {
            _popupWheelResidual += pending;
        }
    }
    popupWheelEaseStop();
    _popupWheelResidual += layoutStep;
    const step = Math.trunc(_popupWheelResidual);
    _popupWheelResidual -= step;
    if (step === 0) return; // sub-pixel this frame — carried to the next event
    if (scroller) { scroller.scrollBy({ top: step, behavior: 'auto' }); }
    else { window.scrollBy({ top: step, behavior: 'auto' }); }
};
if (typeof chrome !== 'undefined' && !!(chrome.runtime && chrome.runtime.id)) {
    // BUG-1078: 扩展 content script——绝不常驻 document。content.js 在弹窗 shadow host
    // 创建时把这个监听挂上去（{passive:false} 只作用于弹窗内滚轮）、销毁时卸载；弹窗
    // 不在场时宿主页 document 上没有任何非 passive wheel 监听，浏览器保留合成器快速
    // 滚动路径。
    window.__fushiPopupWheelListener = __fushiPopupWheelListener;
} else {
    // in-app 弹窗 WebView：整份文档就是弹窗，常驻 document 监听是正确行为（不变）。
    document.addEventListener('wheel', __fushiPopupWheelListener, { passive: false });
}

/* BUG-2415: 墨水屏「瞬时滚动」（app 设置 lookup.popup_instant_scroll）的**触摸**半边。
   BUG-2284 把 window.__fushiPopupInstantScroll 接进了 wheel 监听，但墨水屏设备
   （Android e-ink 阅读器）上根本没有滚轮——用户是用手指上下**滑**弹窗的，而那条路径
   此前 100% 走 WebView 原生滚动：逐帧连续位移 + 松手后的惯性 fling。设置文案承诺的正是
   「按固定距离瞬时跳动、无动画滚动（for e-ink screens）」，触摸路径不认这个开关 =
   在唯一真正的墨水屏输入方式上开关等于没接线（与 BUG-2284 ① 同一类空开关）。

   与滚轮同源但不同形：滚轮是离散 notch，可以「一格跳半屏」；手指是连续位移，同样按
   固定距离跳，但量化的是**手指行程**——每滑够一步就跳一步，即「量化的 1:1 跟手」。
   这样既保留方向反馈（与 _BodySwipeDismissDetector 跟手期刻意保留 Transform.translate
   同理，见 BUG-2283 备注），又把整段滑动的重绘从每帧一次压成每步一次，preventDefault
   再把松手惯性彻底掐掉——墨水屏上「松手后还要糊几秒」正是惯性拖出来的。

   接管判定放在 touchstart 一次定死，touchmove 里不再判轴：Chromium 只在某一帧
   touchmove 未被 preventDefault 时才会启动原生滚动，一旦启动，后续帧的 cancelable
   就变 false、再 preventDefault 也没用。若留一段「判轴死区」不拦截，Android 的
   ~8dp touch slop 恰好落在死区里，原生滚动会抢先起步 → 变成原生滚动与瞬跳同时位移。
   所以要么从第一帧就拿下整轮手势，要么整轮不碰。

   整轮不碰的三个豁免（都在 touchstart 判）：多指（缩放/系统手势）、已有选区（选区手柄
   拖动也是 touchmove，拦了就拖不动手柄，嵌套查词要靠它选词）、以及手指落在**真正横向
   溢出**的祖先上（.expression-scroll / .gloss-image-scroll / .gloss-sc-table-container，
   见 popup.css）——拿下整轮会连它们的横滚一起掐掉。判据是实际溢出而非 CSS 声明，所以
   短词头那种没溢出的 .expression-scroll 不会误触发豁免。

   只在 in-app 弹窗挂载：扩展镜像里 popup.js 与宿主页共用 document，非 passive 的
   touchmove 会掐掉宿主页整页的合成器快速滚动路径（wheel 那条为此专门只挂 shadow
   host，见 BUG-1078），而墨水屏场景是 app 内弹窗，扩展侧没有这个需求。三镜像仍逐字节
   一致（TODO-1267 parity guard），差别只在运行期分支。 */
const POPUP_EINK_TOUCH_VIEWPORT_FRACTION = 0.25; // 一步跳 1/4 屏
const POPUP_EINK_TOUCH_MIN_STEP = 24;            // 视口异常小时的下限（布局 px）
// 防御性上限：一帧内最多补几步。正常一帧手指走不了几步，这个上限只为杜绝异常输入
// （极端 zoom / 视口塌成 0）下的死循环。
const POPUP_EINK_TOUCH_MAX_STEPS_PER_MOVE = 20;
let _popupEinkTouchId = null;
let _popupEinkTouchScroller = null;
let _popupEinkTouchAnchorY = 0;

function __fushiPopupEinkTouchReset() {
    _popupEinkTouchId = null;
    _popupEinkTouchScroller = null;
}

// 一步的距离：被滚表面视口高度 × FRACTION，夹在 [MIN_STEP, 一屏] 内（永不一步跳过整屏
// 内容）。复用滚轮那条的 extent 解析——zoom → 布局 px 的换算已经在里面。
function popupEinkTouchStep(scroller) {
    const extent = popupEinkWheelExtent(scroller);
    const touchFraction = popupEinkStepFraction(
        window.__fushiPopupInstantScrollTouchStep, POPUP_EINK_TOUCH_VIEWPORT_FRACTION);
    return Math.max(
        POPUP_EINK_TOUCH_MIN_STEP,
        Math.min(extent, extent * touchFraction));
}

// 从触点向上找**真正横向溢出**的祖先（不是只看 CSS 声明）。找到 → 本轮不接管。
function __fushiPopupEinkTouchHasHorizontalScroll(node) {
    let el = node;
    let hops = 0;
    while (el && el.nodeType === 1 && hops < 32) {
        if (el.scrollWidth > el.clientWidth + 1) {
            let overflowX = '';
            try {
                overflowX = (window.getComputedStyle(el) || {}).overflowX || '';
            } catch (_) { overflowX = ''; }
            if (overflowX === 'auto' || overflowX === 'scroll') return true;
        }
        el = el.parentElement || (el.parentNode && el.parentNode.host) || null;
        hops++;
    }
    return false;
}

function __fushiPopupEinkTouchStart(e) {
    __fushiPopupEinkTouchReset();
    if (!window.__fushiPopupInstantScroll) return;
    if (!__fushiEventInsidePopup(e)) return;
    if (!e.touches || e.touches.length !== 1) return;
    try {
        const sel = __fushiSel();
        if (sel && !sel.isCollapsed) return;
    } catch (_) { /* 读不到选区就按「无选区」走，最坏是拦了一次手柄拖动 */ }
    if (__fushiPopupEinkTouchHasHorizontalScroll(__fushiEventTarget(e))) return;
    const t = e.touches[0];
    _popupEinkTouchId = t.identifier;
    _popupEinkTouchScroller = __fushiWheelScroller(e);
    _popupEinkTouchAnchorY = t.clientY;
}

function __fushiPopupEinkTouchMove(e) {
    if (_popupEinkTouchId === null) return;
    if (!window.__fushiPopupInstantScroll) { __fushiPopupEinkTouchReset(); return; }
    // 中途落下第二根指针：本轮永久失效（不能把剩余指针重新解释成新的一次纵滑，
    // 与 _BodySwipeDismissDetector 的 BUG-1242 同一条纪律）。
    if (!e.touches || e.touches.length !== 1) { __fushiPopupEinkTouchReset(); return; }
    const t = e.touches[0];
    if (t.identifier !== _popupEinkTouchId) { __fushiPopupEinkTouchReset(); return; }
    // 已经不可取消 = 原生滚动已起步（理论上进不来，touchstart 已拿下整轮）。此时再跳
    // 会和原生一起双倍位移，直接弃掉本轮。
    if (e.cancelable === false) { __fushiPopupEinkTouchReset(); return; }
    e.preventDefault();
    const step = popupEinkTouchStep(_popupEinkTouchScroller);
    if (!(step > 0)) return;
    // 手指上滑（clientY 变小）→ 正 → 内容下滚，与原生方向一致。
    let travel = _popupEinkTouchAnchorY - t.clientY;
    let guard = 0;
    while (Math.abs(travel) >= step && guard < POPUP_EINK_TOUCH_MAX_STEPS_PER_MOVE) {
        const dir = travel > 0 ? 1 : -1;
        const jump = Math.trunc(dir * step);
        if (jump === 0) break;
        if (_popupEinkTouchScroller) {
            _popupEinkTouchScroller.scrollBy({ top: jump, behavior: 'auto' });
        } else {
            window.scrollBy({ top: jump, behavior: 'auto' });
        }
        // 锚点跟着走一步：手指要再滑满一步才触发下一跳（这就是 1:1 量化）。
        _popupEinkTouchAnchorY -= dir * step;
        travel -= dir * step;
        guard++;
    }
}

if (typeof chrome !== 'undefined' && !!(chrome.runtime && chrome.runtime.id)) {
    // 扩展镜像：不挂（理由见上方块注释）。留空分支是为了让三镜像逐字节一致时，
    // 「扩展侧刻意不挂」这条决定在代码里看得见，而不是靠读注释推断。
} else {
    // in-app 弹窗 WebView：整份文档就是弹窗。touchmove 必须 passive:false，否则
    // preventDefault 无效、惯性照旧（这正是 BUG-2415 要掐的东西）。
    document.addEventListener('touchstart', __fushiPopupEinkTouchStart, { passive: true });
    document.addEventListener('touchend', __fushiPopupEinkTouchReset, { passive: true });
    document.addEventListener('touchcancel', __fushiPopupEinkTouchReset, { passive: true });
    __fushiInstallPopupEinkTouchMoveGate();
}

/* BUG-2877: 非 passive 的 touchmove 只在瞬时滚动开着时才挂。
   document 级 touchmove 一旦显式 passive:false，Chromium「document 级触摸监听默认
   passive」的干预就不生效：每次起滑都要等主线程跑完 JS 应答，合成器才肯开始滚动。
   BUG-2415 把它常驻挂上，而瞬时滚动默认是关的——关着时 move 回调第一行就 return，
   却让所有用户的词典滑动都背上主线程往返：弹窗滚动期间主线程本来就在解码图片、跑
   词条状态探测、重排 masonry，弱 CPU 的手机（墨水屏机型尤甚）上滑动跟不住手、惯性
   被吞（HiBreak 真机：主线程忙 1.2 s 时同一次滑动 901px → 473px）。
   开关由 popup_settings_injection 运行期写 window.__fushiPopupInstantScroll，可能晚于
   本文件执行、也会随设置变更重写，所以把它改成访问器属性：每次写入同步挂/卸。 */
function __fushiInstallPopupEinkTouchMoveGate() {
    let instantScroll = window.__fushiPopupInstantScroll;
    let attached = false;
    const sync = () => {
        const want = !!instantScroll;
        if (want === attached) return;
        attached = want;
        if (want) {
            document.addEventListener('touchmove', __fushiPopupEinkTouchMove, { passive: false });
        } else {
            document.removeEventListener('touchmove', __fushiPopupEinkTouchMove, { passive: false });
            __fushiPopupEinkTouchReset();
        }
    };
    Object.defineProperty(window, '__fushiPopupInstantScroll', {
        configurable: true,
        enumerable: true,
        get() { return instantScroll; },
        set(value) { instantScroll = value; sync(); },
    });
    sync();
}


let _popupMouseDownPos = null;
function __fushiPopupMouseDown(e) {
    if (!__fushiEventInsidePopup(e)) return;
    _popupMouseDownPos = { x: e.clientX, y: e.clientY };
}

// BUG-767：MDX 词典条目里的交叉引用（類義語 等）是原始 HTML
// `<a href="entry://词（読み）">词</a>`，经 innerHTML 注入到 .glossary-content
// （renderContent → rewriteDictLinks，dict-media.js 只重写 <link>/<img>，不碰 <a>）。
// 它既没有结构化内容链接那套 onclick（preventDefault + onLinkClick 重查，见
// renderStructuredContent），结果 WebView 也没有装 shouldOverrideUrlLoading 导航拦截、
// 未注册 entry:// scheme。裸点击 → 浏览器对结果框架发起默认导航到无法解析的 entry:// URL →
// 主框架离开 popup.html、已渲染词条 DOM 全被销毁 → 内容区空白（只剩 Flutter 画的页头）。
// 统一在此拦下 glossary 内锚点：先 preventDefault（根因——绝不让结果框架被导走），外链交给
// openExternalLink，发音媒体节点忽略，其余内部交叉引用用可见词头 textContent 作查询词转成
// onLinkClick 重查（与结构化内容链接、app 的干净词头索引一致）。抽成具名函数便于 test/js
// jsdom 行为测试直接执行判据。
// BUG-2456：词典正文里链接的「可见基字文本」——拿来当查询词时必须剥掉振假名。
//
// 交叉引用（明鏡逆引き列出的惯用句、MDX 類義語 等）多半带 <ruby>：
//   <a><ruby>足<rt>あし</rt></ruby>が<ruby>棒<rt>ぼう</rt></ruby>になる</a>
// 裸 textContent 把读音一起拼进来 → 「足あしが棒ぼうになる」。Dart 侧 searchDictionary
// 是从串首由长到短的**前缀扫描**（scan_candidates 只产出前缀），这串能命中的最长前缀
// 只剩首字「足」→ 单字查询 → 汉字卡。这就是用户报的「惯用句开头是汉字就进不去、
// 被重定向到那个汉字」；开头是假名的链接读音跟在后面的汉字后，前缀恰好还能多命中
// 一段，才显得时好时坏。postProcessRuby 还会给每个 rt 克隆一份 .ruby-reserve
// （aria-hidden 占位孪生体），textContent 里读音其实是双份。
//
// 过滤集与 wrapExpressionInlineKanji 的 walker 一致：rt / rp / .ruby-rt / .ruby-reserve
// 一律不收，只拼基字文本节点；空白折叠成单个空格后 trim（拉丁词典的多词链接仍保留
// 词间空格）。故意用 childNodes 递归而不用 TreeWalker：结构化内容链接与 MDX 锚点两条
// 路径共用，且能在无 TreeWalker 的极简 DOM 桩里执行（fushi/test/pages 的 node 行为测试）。
function linkVisibleBaseText(root) {
    if (!root) return '';
    let out = '';
    const walk = (node) => {
        if (node.nodeType === Node.TEXT_NODE) {
            out += node.textContent || '';
            return;
        }
        if (node.nodeType !== Node.ELEMENT_NODE) return;
        if (node.tagName === 'RT' || node.tagName === 'RP') return;
        const cls = node.classList;
        if (cls && (cls.contains('ruby-rt') || cls.contains('ruby-reserve'))) return;
        for (const child of node.childNodes) walk(child);
    };
    walk(root);
    return out.replace(/\s+/g, ' ').trim();
}

// 用户反馈（10-09）：拖选复制释义时把振假名一起带出来（「折檻せっかん」），Yomitan /
// Hoshi 都只复制基字。CSS 已让注音不可选（popup.css .ruby-rt / rt / rp user-select:none），
// 但各引擎对「选区跨过 user-select:none 节点时序列化要不要带上它」并不一致，所以复制
// 与宿主取选区文本（右键「复制 / 搜索」走 evaluateJavascript）都改由这里出文本：克隆
// 选区片段，剔掉 rt / rp / .ruby-rt / .ruby-reserve 再取文本——与 linkVisibleBaseText
// 同一套过滤集。选区不碰任何注音时与 String(selection) 逐字相同。
function __fushiSelectionPlainText(selection) {
    const sel = selection || __fushiSel();
    if (!sel || !sel.rangeCount) return '';
    const raw = String(sel);
    let out = '';
    let touchedRuby = false;
    for (let i = 0; i < sel.rangeCount; i++) {
        const frag = sel.getRangeAt(i).cloneContents();
        frag.querySelectorAll('rt, rp, .ruby-rt, .ruby-reserve').forEach((n) => {
            touchedRuby = true;
            n.remove();
        });
        out += frag.textContent || '';
    }
    return touchedRuby ? out : raw;
}
if (typeof window !== 'undefined') window.__fushiSelectionPlainText = __fushiSelectionPlainText;
if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
    document.addEventListener('copy', (event) => {
        const sel = __fushiSel();
        if (!sel || !sel.rangeCount || !event.clipboardData) return;
        const text = __fushiSelectionPlainText(sel);
        if (text === String(sel)) return; // 没碰注音：交给浏览器原生复制（保留富文本）
        event.clipboardData.setData('text/plain', text);
        event.preventDefault();
    });
}

// 把 element 内纵坐标 offsetY 处滚到它所在滚动容器的可视区顶端。弹窗的滚动容器因宿主而异
// （app 内是文档本身，扩展里是 shadow root 下的内层容器），所以沿祖先找第一个真能滚的。
function scrollPopupToElementOffset(element, offsetY) {
    let container = element.parentElement;
    while (container && container !== document.body && container !== document.documentElement) {
        const overflowY = getComputedStyle(container).overflowY;
        if ((overflowY === 'auto' || overflowY === 'scroll') &&
            container.scrollHeight > container.clientHeight) break;
        container = container.parentElement;
    }
    const scroller = container && container !== document.body && container !== document.documentElement
        ? container : (document.scrollingElement || document.documentElement);
    // 落点让到吸顶的词条头下面。
    const viewportTop = scroller === __fushiPopupScroller()
        ? __fushiStickyLine()
        : (scroller === (document.scrollingElement || document.documentElement)
            ? 0 : scroller.getBoundingClientRect().top);
    __fushiBeginReadingJump();
    // offsetY 是 element 自己的 px，滚动量是滚动容器自己的 px；两边都可能带缩放。
    const onDocument = scroller === (document.scrollingElement || document.documentElement);
    const delta = element.getBoundingClientRect().top + offsetY * __fushiElementScale(element) - viewportTop;
    scroller.scrollTop += onDocument ? delta : delta / __fushiElementScale(scroller);
    __fushiAnchorJumpTarget(element);
}

// MDX 的页内跳转：`#id`，以及 MDict 约定的 `entry://#id`（= 当前词条内的锚点）。返回解码后
// 的 id；不是页内跳转返回 null。`entry://word#id` 指向另一个词条，仍按交叉引用回查。
function dictFragmentOf(href) {
    const match = /^(?:entry:\/\/)?#(.+)$/i.exec(href);
    if (!match) return null;
    try { return decodeURIComponent(match[1]); } catch (_) { return match[1]; }
}

// MDX 指名记录的链接：`entry://<键>[#锚]`（MDict）与 `bword://<键>`（GoldenDict 惯例）。返回
// `{ key, fragment }`（都已解码）；页内跳转（`entry://#id`）、空键、别的链接返回 null。
function dictEntryLinkTarget(href) {
    const match = /^(?:entry|bword):\/\/([^#]*)(?:#([\s\S]*))?$/i.exec(`${href || ''}`.trim());
    if (!match) return null;
    const decode = (value) => {
        try { return decodeURIComponent(value); } catch (_) { return value; }
    };
    const key = decode(match[1]).trim();
    if (!key) return null;
    return { key, fragment: match[2] ? decode(match[2]) : '' };
}

function handleGlossaryAnchorClick(event, anchor) {
    event.preventDefault();
    const href = (anchor.getAttribute('href') || '').trim();
    const fragment = dictFragmentOf(href);
    if (fragment !== null) {
        // OALD 的「Idioms」「Phrasal verbs」跳转等：在本词典块里滚到目标，不拿链接文字去查词
        // （此前会查成「Idioms」这个词）。同一弹窗里多张词条卡可能各有一份同名 id，只在被点
        // 的这一块里找；找不到就什么也不做。
        const scope = anchor.closest('[data-dictionary]') || anchor.closest('.glossary-content');
        const escaped = typeof CSS !== 'undefined' && CSS.escape ? CSS.escape(fragment)
            : fragment.replace(/["\\]/g, '\\$&');
        const jumpTo = scope
            ? scope.querySelector(`[id="${escaped}"], [name="${escaped}"]`)
            : null;
        if (jumpTo && !__fushiArticleRevealElement(jumpTo)) scrollPopupToElementOffset(jumpTo, 0);
        return;
    }
    if (/^https?:\/\//i.test(href)) {
        openExternalLink(href);
        return;
    }
    if (/^sound:/i.test(href)) {
        // BUG-1261：词典发音媒体节点（sound://xxx）。不是查词目标；导航已被阻止，
        // 改走与 <img>/gaiji 完全相同的词典媒体字节通道播放：剥掉 sound: 前缀后交给
        // rewriteDictionaryMediaPath（app 内 → image:// 自定义 scheme，四个宿主表面
        // 均已注册；浏览器扩展 → 带 token 的 /api/media/dictionary HTTP 端点），
        // 再用 playWordAudio 播（与单词 ♪ 同一入口：音量/interrupt 语义一致；Android 主引擎上
        // 同样经 playWordAudioNative 交宿主原生播放器，宿主按 image:// 取词典媒体字节，
        // 不申请音频焦点、与 ♪ 互相打断而不叠播——BUG-3311）。
        // dictName 取最近的 [data-dictionary] 容器（MDX 释义 wrapper 3052 行必设）。
        const dictNode = anchor.closest('[data-dictionary]');
        const soundDict = dictNode ? dictNode.getAttribute('data-dictionary') : '';
        const soundPath = href.replace(/^sound:\/*/i, '');
        if (soundDict && soundPath) {
            const soundUrl = rewriteDictionaryMediaPath(soundPath, soundDict);
            if (soundUrl) playWordAudio(soundUrl);
        }
        return;
    }
    // MDX 的 entry://<键>（与 GoldenDict 的 bword://<键>）指名的是记录的键：按键回查
    // （BUG-6136；GoldenDict 把它当成对这个词的查询）。键带锚、而锚就在被点的这一块
    // 释义里时是页内跳转（词条自己的语义索引链接 `entry://本条#D001`）。
    const target = dictEntryLinkTarget(href);
    if (target && target.fragment) {
        const scope = anchor.closest('[data-dictionary]') || anchor.closest('.glossary-content');
        const escaped = typeof CSS !== 'undefined' && CSS.escape ? CSS.escape(target.fragment)
            : target.fragment.replace(/["\\]/g, '\\$&');
        const jumpTo = scope ? scope.querySelector(`[id="${escaped}"], [name="${escaped}"]`) : null;
        if (jumpTo) {
            // 竖排整条阅读里横向定位（与上面 #id 的页内跳转同一判据）。
            if (!__fushiArticleRevealElement(jumpTo)) scrollPopupToElementOffset(jumpTo, 0);
            return;
        }
    }
    // 其余链接（相对 href 等）仍用可见基字文本，不取振假名（BUG-2456，见 linkVisibleBaseText）。
    const query = target ? target.key : linkVisibleBaseText(anchor);
    // 词典翻阅：交原始 href（可见基字文本作退路：键在本词典里解不出时按它查词）给宿主
    // 按键路由（spec §6.2）。
    if (__fushiArticleState() && href) {
        __fushiPopupBridge.callHandler('onEntryLink', href, linkVisibleBaseText(anchor), __fushiLinkRect(anchor));
        return;
    }
    if (!query) return;
    __fushiPopupBridge.callHandler('onLinkClick', query, __fushiLinkRect(anchor));
}

function __fushiPopupClick(e) {
    if (!__fushiEventInsidePopup(e)) return;
    if (_popupMouseDownPos) {
        const dx = e.clientX - _popupMouseDownPos.x;
        const dy = e.clientY - _popupMouseDownPos.y;
        _popupMouseDownPos = null;
        if (dx * dx + dy * dy > 25) {
            return;
        }
    }

    // 从粘顶标题开合一本词典是在读到一半时腾地方：另一列正选着的字留着（qm9Vw-nIXh）。
    if (e.__fushiStuckHeaderToggled) return;

    const sel = __fushiSel();
    if (sel && sel.toString().length > 0) {
        sel.removeAllRanges();
        return;
    }

    const _t0 = __fushiEventTarget(e); const target = _t0?.nodeType === Node.TEXT_NODE ? _t0.parentElement : _t0;
    // 弹窗尺寸拖拽把手（浏览器扩展 Phase D）是宿主页 body 顶层兄弟 #fushi-popup-resize-grip，
    // 不在任何弹窗内部选择器内，点/拖它会落到本函数末尾的 tapOutside 关窗（用户报「拖动关窗」）。
    // 这里显式豁免：点/拖把手绝不关窗。app 内弹窗文档里无此元素，closest 永不命中 → no-op。
    if (target?.closest?.('#fushi-popup-resize-grip')) return;
    // 源文本条（应用外覆盖窗根卡）的字自带点字处理；条的留白同样不是「卡片外」。
    if (target?.closest('.fushi-source-strip')) return;
    // TODO-1189：词条头那一行的按钮（发音 / 制卡 / 收藏 / ⋯ / 关闭……）绝不落到关窗路径——父卡片上
    // 点它们曾落进下面的 .entry 分支，__hasChildPopup 为真时误关子弹窗。没有词头的那一行同理。
    if (target?.closest('.entry-header button') || target?.closest('.entry-header.is-bare') ||
        target?.closest('.fushi-audio-menu')) return;
    // BUG-2041：语法说明浮层的钉住态是可交互的（选中复制 / 关闭按钮），且它挂在
    // __fushiOverlayParent() 顶层、**不在 .entry 内**——不豁免就会一路落到本函数末尾
    // 的 tapOutside，点说明正文直接关掉整个查词窗。被它取代的旧 `.overlay` 卡片同样
    // 是顶层节点，当年正是这个毛病。
    if (target?.closest('.grammar-tooltip')) return;
    if (target?.closest('summary')) return;
    // 可点词查词的文本节点：词典释义正文 .glossary-content，以及汉字卡片的读音/stats
    // 值（.kanji-card-value）与释义（.kanji-card-meanings）。汉字卡片正文与释义正文
    // 同语义（点哪个字从哪个字扫词），selection.js 本就不分容器；此前它们落到下面的
    // .kanji-card-section 卡片分支裸 return，点了没反应。大字 .kanji-card-char 自带
    // onLinkClick + stopPropagation，不经这里。
    if (target?.closest('.glossary-content, .kanji-card-value, .kanji-card-meanings')) {
        // BUG-767：glossary 内的锚点（MDX 原始 HTML 交叉引用/外链/发音）统一走
        // handleGlossaryAnchorClick——preventDefault 阻止默认导航（否则结果框架被导走→白屏），
        // 内部引用转 onLinkClick 重查。结构化内容链接自带 onclick + stopPropagation，永不冒泡到此。
        const glossaryAnchor = target?.closest('a[href]');
        if (glossaryAnchor) {
            handleGlossaryAnchorClick(e, glossaryAnchor);
            return;
        }
        // TODO-869 收尾：词典释义正文（.glossary-content）是父卡片占面积最大的可点
        // 区，也是用户说的「词典部分」。若本层有子弹窗（__hasChildPopup，宿主据
        // index < entries.length-1 注入），点正文应先关掉后代层（dismissDescendantsOf），
        // 与点卡片留白/背景同语义——否则点父窗正文只选词、子窗永远关不掉（用户原始
        // 症状）。叶子层（__hasChildPopup falsy）仍选词，TODO-859 不回归。
        if (window.__hasChildPopup) {
            __fushiPopupBridge.callHandler('tapOutside');
            return;
        }
        if (!fushiHasBridge('textSelected')) return;
        window.fushiSelection?.selectText(e.clientX, e.clientY, FUSHI_POPUP_SCAN_TEXT_MAX_LEN);
        return;
    }
    // TODO-859 方案1：用「点击是否落在某张词条卡片内」的正向判定取代旧黑名单。旧逻辑
    // 列举 .entry-header/.entry-tags/.glossary-group/.category-section「之外才发
    // tapOutside」，但词条卡片(.entry)内还有这些选择器都覆盖不到的留白——li 外边距、
    // category-body padding、词条之间、kanji-card-section、单义项的无 class wrapper——
    // 点这些留白既不选词(上面 .glossary-content 分支只命中文字本体)也不发 tapOutside，
    // 成了「关不掉子弹窗」的死区，用户得往父弹窗上面的真空白带才能关。
    //
    // 方案1语义：词条卡片区域(卡片本体文字+其留白)一律保留本层(点文字走上面的选词
    // 分支)，只有点到所有卡片之外的纯弹窗背景(body/no-results 占位)才发 tapOutside 关
    // 后代。卡片根=.entry(词条卡片) 或 .kanji-card-section(汉字卡片容器)。汉字卡片真正
    // 的顶层根是 buildKanjiCards 建的 .kanji-card-section，.kanji-card 只是它的子节点；
    // 用 .kanji-card 会漏掉「两张 kanji-card 之间的 4px 间隙」和「section 自身的上下外
    // 边距」——点这些留白两个 closest 都不命中→落 tapOutside 关子窗=死区对汉字卡复发。
    // 改判 .kanji-card-section 才能覆盖卡间留白 + section 外边距。
    if (target?.closest('.entry') || target?.closest('.kanji-card-section')) {
        // TODO-869：点卡片本体留白本应保留本层（TODO-859 语义）。但若本层有子弹窗
        // （__hasChildPopup，宿主据 index < entries.length-1 注入），点卡片区也得发
        // tapOutside 让宿主关掉后代层（dismissDescendantsOf）——否则父窗点卡片关不掉子
        // 窗（卡片占父弹窗绝大面积）。叶子层 __hasChildPopup falsy → 仍裸 return 保持
        // 859 不回归。点文字本体走上面 .glossary-content 选词分支，不经这里。
        if (window.__hasChildPopup) {
            __fushiPopupBridge.callHandler('tapOutside');
        }
        return;
    }
    __fushiPopupBridge.callHandler('tapOutside');
}

// BUG-5485：弹窗内嵌套取词交给宿主的文本上限，不是扫描窗口（窗口由引擎按「扫描长度」设置切）。
// 与 app 阅读器 / 内置浏览器 / 浏览器扩展页面取词同为 400；旧值 20 会截断更长的英文词，
// 也让调到 20 以上的扫描长度在嵌套层不生效。
const FUSHI_POPUP_SCAN_TEXT_MAX_LEN = 400;
var _popupShiftLastX = -1, _popupShiftLastY = -1;
// 弹窗内悬停扫描延迟（反馈 r4tpeIzVuD，与网页侧反馈 L4Vhk0hOjM 同一个设置）：浏览器扩展各 realm
// 注入 __fushiScanDelayMs（content.js / side-panel.js / nested-popup.js，判据 = 各自的
// fushiEffectiveScanDelay：只在触发键 none 时取 storage.scanDelay，其余 0）。> 0 时指针停稳这么久
// 不再动才按最后坐标扫，期间每次 mousemove 重新计时；松开触发键 / 指针离开弹窗作废。
// app 内没有这个钩子 = 0，立即扫（旧行为）。
var _popupScanDelayTimer = null;
function __fushiPopupScanDelayMs() {
    if (typeof window.__fushiScanDelayMs !== 'function') return 0;
    var ms = Number(window.__fushiScanDelayMs());
    return isFinite(ms) && ms > 0 ? ms : 0;
}
function __fushiPopupCancelScanDelay() {
    if (_popupScanDelayTimer === null) return;
    clearTimeout(_popupScanDelayTimer);
    _popupScanDelayTimer = null;
}
function __fushiPopupScanAt(x, y) {
    var dx = x - _popupShiftLastX, dy = y - _popupShiftLastY;
    if (dx * dx + dy * dy < 64) return;
    _popupShiftLastX = x; _popupShiftLastY = y;
    if (window.fushiSelection && fushiHasBridge('textSelected')) {
        window.fushiSelection.selectText(x, y, FUSHI_POPUP_SCAN_TEXT_MAX_LEN);
    }
}
function __fushiPopupMouseMove(e) {
    if (!__fushiEventInsidePopup(e)) return;
    // 源文本条上的 Shift 悬停由条自己换起点重查，不当成正文取词压嵌套子卡。
    if (__fushiInSourceStrip(e)) { __fushiPopupCancelScanDelay(); return; }
    // 浏览器扩展里查词触发键可配置（content.js 注入 __fushiScanModifierHeld，反馈 ulS75hVkAK）；
    // app 内没有这个钩子，仍是 Shift。
    var scanHeld = typeof window.__fushiScanModifierHeld === 'function'
        ? window.__fushiScanModifierHeld(e) : e.shiftKey;
    if (!scanHeld) { _popupShiftLastX = -1; _popupShiftLastY = -1; __fushiPopupCancelScanDelay(); return; }
    var delay = __fushiPopupScanDelayMs();
    __fushiPopupCancelScanDelay();
    if (delay > 0) {
        var x = e.clientX, y = e.clientY;
        // HBK-AUDIT-231：排着的扫描与「排它那一刻的弹窗 + 设置」绑定，到点先核对再扫。
        // 只捕获坐标的话，Esc 关窗（宿主清 __fushiRoot、推进 _renderGeneration，不派 mouseout）、
        // 换词重渲染、或热切换触发键 / 延迟之后计时照样触发，selectText 落到宿主网页的选区
        // 或新开的弹窗上。三项任一变了 = 这次扫描所属的弹窗 / 设置已不存在，作废。
        var root = window.__fushiRoot || null;
        var generation = window._renderGeneration;
        _popupScanDelayTimer = setTimeout(function() {
            _popupScanDelayTimer = null;
            if ((window.__fushiRoot || null) !== root) return;
            if (window._renderGeneration !== generation) return;
            if (__fushiPopupScanDelayMs() !== delay) return;
            __fushiPopupScanAt(x, y);
        }, delay);
        return;
    }
    __fushiPopupScanAt(e.clientX, e.clientY);
}
// 指针离开弹窗（去了网页 / 窗口外）：作废排着的延迟扫描，不替已不在弹窗上的指针查词。
// relatedTarget 仍在弹窗树内 = 只是在弹窗里换了元素，不动。
function __fushiPopupMouseOut(root, e) {
    var to = e && e.relatedTarget;
    if (to && typeof root.contains === 'function' && root.contains(to)) return;
    __fushiPopupCancelScanDelay();
}

// 扩展与播放器共享 document，必须在 ShadowRoot 内完成正文取词和交叉引用处理，
// 再截住冒泡；到 document 才拦截时，站点监听可能已把视频恢复播放并关闭查词窗。
// App WebView 仍由 document 委托；每个新建的扩展 ShadowRoot 单独绑定一次。
var __fushiPopupInteractionRoots = new WeakSet();
window.__fushiBindPopupInteractions = function(root) {
    if (!root || __fushiPopupInteractionRoots.has(root)) return;
    __fushiPopupInteractionRoots.add(root);
    const handlers = {
        mousedown: __fushiPopupMouseDown,
        click: __fushiPopupClick,
        mousemove: __fushiPopupMouseMove,
    };
    Object.keys(handlers).forEach(function(type) {
        root.addEventListener(type, function(event) {
            if (root !== document) event.stopPropagation();
            handlers[type](event);
        }, type === 'mousemove' ? { passive: true } : false);
    });
    // mouseout 只用来撤延迟扫描，不截冒泡（网页自己的 mouseout 逻辑照常收到）。
    root.addEventListener('mouseout', function(event) {
        __fushiPopupMouseOut(root, event);
    }, { passive: true });
};
if (!(typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.id)) {
    window.__fushiBindPopupInteractions(document);
} else if (window.__fushiRoot) {
    window.__fushiBindPopupInteractions(window.__fushiRoot);
}

// Niratan 对齐（2026-08-23）— 滚动条静止隐形、滚动时浮现。popup.css 的
// ::-webkit-scrollbar-thumb 静止透明，靠 :hover 或 .popup-scroll-active 显形；
// hover 只覆盖桌面鼠标，这里补触屏/键盘滚动：任意滚动事件给根节点 + body +
// 事件目标挂 .popup-scroll-active，900ms 无滚动后整体清除（与 Niratan
// setPopupScrollIndicatorActive 同法同参）。capture:true 才收得到内部滚动容器
// （.grammar-tooltip / .expression-scroll 等）的 scroll（scroll 不冒泡）。
var __fushiPopupScrollIndicatorTimer = 0;
var __fushiPopupScrollIndicatorLastArm = 0;
var __fushiPopupScrollIndicatorTargets = new Set();
document.addEventListener('scroll', function (event) {
    var root = document.documentElement;
    var body = document.body;
    var activeClass = 'popup-scroll-active';
    // 类已在时不重复 classList.add：DOMTokenList.add 即便类名已存在也会写属性并触发
    // MutationObserver 记录（见 popup_dark_retone_no_flash_test.js），144Hz 下每帧污染根样式。
    if (root && !root.classList.contains(activeClass)) {
        root.classList.add(activeClass);
    }
    if (body && !body.classList.contains(activeClass)) {
        body.classList.add(activeClass);
    }
    var scrollTarget = event.target && event.target.nodeType === Node.ELEMENT_NODE
        ? event.target
        : null;
    if (scrollTarget && scrollTarget !== root && scrollTarget !== body &&
        scrollTarget.classList && !scrollTarget.classList.contains(activeClass)) {
        scrollTarget.classList.add(activeClass);
        __fushiPopupScrollIndicatorTargets.add(scrollTarget);
    }
    var now = typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now();
    if (__fushiPopupScrollIndicatorTimer && (now - __fushiPopupScrollIndicatorLastArm) < 180) {
        return;
    }
    __fushiPopupScrollIndicatorLastArm = now;
    if (__fushiPopupScrollIndicatorTimer) {
        clearTimeout(__fushiPopupScrollIndicatorTimer);
    }
    __fushiPopupScrollIndicatorTimer = setTimeout(function () {
        __fushiPopupScrollIndicatorTimer = 0;
        if (root) root.classList.remove(activeClass);
        if (body) body.classList.remove(activeClass);
        __fushiPopupScrollIndicatorTargets.forEach(function (element) {
            if (element && element.classList) {
                element.classList.remove(activeClass);
            }
        });
        __fushiPopupScrollIndicatorTargets.clear();
    }, 900);
}, { passive: true, capture: true });

// ── 词典翻阅：整条阅读呈现 + 查词结果里的「翻阅」桥（spec docs/specs/2026-12-10-mdx-browse-mode.md §6–§7）──
//
// 整条阅读（article）：翻阅页的阅读区复用本文件渲染一个键的全部记录。宿主每次推送前调
// __fushiSetArticle({dictionary, vertical, scale})：不画词头卡片头与词典折叠（词典标识与词头
// 在宿主工具栏里），该词典强制展开；正文链接交原始 href 给宿主（onEntryLink）；竖排时正文根
// 整屏高、右→左横向滚动，滚轮 / 方向键 / 翻页键按视口宽翻页（只用 scrollBy + 读尺寸，不读
// scrollLeft 的正负号：竖排 RTL 横向滚动的 scrollLeft 口径各引擎不同）。查词弹窗从不调它，
// 行为逐字不变。沙箱消息要用的状态读取与 frame 回报处理在沙箱段落里（__fushiArticleState 起）。

const __FUSHI_ARTICLE_STYLE = `
html.fushi-article #entries-container .entry-header,
html.fushi-article #entries-container summary.dict-label { display: none !important; }
/* 阅读区就是书页，不套查词弹窗的词典卡片。 */
html.fushi-article #entries-container .glossary-group {
    padding: 0 !important;
    border: 0 !important;
    border-radius: 0 !important;
    background: none !important;
    box-shadow: none !important;
}
html.fushi-article #fushi-article-empty { padding: 24px 16px; opacity: 0.7; text-align: center; }
html.fushi-article #entries-container { zoom: var(--fushi-article-scale, 1); }
/* 竖排从右沿起笔：留出书页的天头地脚与订口，不贴着边。 */
html.fushi-article #entries-container.fushi-article-vertical { padding-inline: 12px; padding-block-start: clamp(12px, 4vw, 56px); }
html.fushi-article-vertical, html.fushi-article-vertical body { height: 100%; overflow: hidden; }
html.fushi-article #entries-container.fushi-article-vertical {
    writing-mode: vertical-rl;
    /* 宿主给的竖排字形特性（Linux 引擎不自动开 vert，见 VerticalGlyphFeatures）。 */
    font-feature-settings: var(--fushi-article-vertical-features, normal);
    /* 正交流：竖排块在横排父级里的宽度默认随内容撑开（整条几千 px 宽、不滚动），
       必须钉成视口宽，横向溢出才落在它自己的滚动条上。zoom 之前的尺寸要除回倍数。 */
    width: calc(100% / var(--fushi-article-scale, 1));
    max-width: calc(100% / var(--fushi-article-scale, 1));
    height: calc(100vh / var(--fushi-article-page-zoom, 1) / var(--fushi-article-scale, 1));
    overflow-x: auto;
    overflow-y: hidden;
    box-sizing: border-box;
}
html.fushi-article #entries-container.fushi-article-vertical iframe.dict-script-sandbox {
    height: calc(100vh / var(--fushi-article-page-zoom, 1) / var(--fushi-article-scale, 1) - 38px) !important;
}
/* 竖排要横着拖着读：滚动条一直看得见，也够粗。 */
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar { height: 14px; }
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar-thumb {
    min-width: 64px;
    border-width: 3px;
    background-color: var(--popup-scrollbar-thumb, rgba(128, 128, 128, 0.42));
}
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar-thumb:hover,
html.fushi-article #entries-container.fushi-article-vertical::-webkit-scrollbar-thumb:active {
    background-color: var(--popup-scrollbar-thumb-active, rgba(128, 128, 128, 0.64));
}
`;

// vh 不随 <html> 的 zoom（界面大小 × 词典字号，Ctrl+滚轮还会就地改）缩放：竖排的整屏高要除回去，
// 不然界面缩小时正文只占上面一截。
let __fushiArticleZoomObserver = null;
let __fushiArticleThemeObserver = null;
function __fushiArticleSyncPageZoom() {
    const root = document.documentElement;
    const zoom = String(__fushiPopupContentZoom());
    if (root.style.getPropertyValue('--fushi-article-page-zoom') !== zoom) {
        root.style.setProperty('--fushi-article-page-zoom', zoom);
    }
    if (!__fushiArticleZoomObserver && typeof MutationObserver === 'function') {
        __fushiArticleZoomObserver = new MutationObserver(__fushiArticleSyncPageZoom);
        __fushiArticleZoomObserver.observe(root, { attributes: true, attributeFilter: ['style'] });
    }
}

// 正文容器的宽度由宿主按视口钉死（__fushiApplyPopupViewport），换了字号倍数、进出整条阅读都要按新的
// 倍数重算。拖字号滑块时一帧只算一次。
let __fushiArticleWidthScale = 1;
let __fushiArticleWidthFrame = 0;
function __fushiArticleSyncWidth() {
    const scale = window.__fushiArticle ? window.__fushiArticle.scale : 1;
    if (scale === __fushiArticleWidthScale || typeof window.__fushiApplyPopupViewport !== 'function') return;
    if (__fushiArticleWidthFrame) return;
    __fushiArticleWidthFrame = requestAnimationFrame(() => {
        __fushiArticleWidthFrame = 0;
        __fushiArticleWidthScale = window.__fushiArticle ? window.__fushiArticle.scale : 1;
        window.__fushiApplyPopupViewport();
    });
}

window.__fushiSetArticle = function (options) {
    const opts = options && typeof options === 'object' ? options : null;
    const root = document.documentElement;
    if (!opts) {
        window.__fushiArticle = null;
        __fushiArticleReleaseHeld();
        __fushiArticleRenderedVertical = null;
        window.__fushiArticleHeldAnchor = null;
        __fushiArticleZoomObserver?.disconnect();
        __fushiArticleZoomObserver = null;
        __fushiArticleThemeObserver?.disconnect();
        __fushiArticleThemeObserver = null;
        __dictRestorePageBackground(__fushiArticleClearedBackgrounds);
        __fushiArticleBodies.clear();
        root.classList.remove('fushi-article');
        __fushiArticleApplyLayout();
        __fushiArticleSyncWidth();
        __fushiArticleSyncListeners();
        __fushiArticleSyncEmpty();
        return;
    }
    const scale = Number(opts.scale);
    const before = __fushiArticleState();
    const declaredVertical = opts.vertical === true;
    // 只是改字号 / 重发设置：这一页已经认定的排向留着（换词条由 __fushiArticleHold 重新起步）。
    const samePage = before && before.dictionary === `${opts.dictionary || ''}` &&
        before.declaredVertical === declaredVertical;
    window.__fushiArticle = {
        dictionary: `${opts.dictionary || ''}`,
        declaredVertical,
        vertical: samePage ? before.vertical : declaredVertical,
        scale: Number.isFinite(scale) && scale > 0 ? Math.min(Math.max(scale, 0.5), 3) : 1,
        emptyLabel: `${opts.emptyLabel || ''}`.slice(0, 200),
        verticalFeatures: `${opts.verticalFeatures || ''}`.slice(0, 200),
    };
    if (!document.getElementById('fushi-article-style')) {
        const style = document.createElement('style');
        style.id = 'fushi-article-style';
        style.textContent = __FUSHI_ARTICLE_STYLE;
        (document.head || root).appendChild(style);
    }
    root.classList.add('fushi-article');
    // 上一条的正文已经（或马上）换掉，不留着它们。
    __fushiArticleClearedBackgrounds.length = 0;
    __fushiArticleBodies.clear();
    if (!__fushiArticleThemeObserver && typeof MutationObserver === 'function') {
        __fushiArticleThemeObserver = new MutationObserver(__fushiArticleSyncBackgrounds);
        __fushiArticleThemeObserver.observe(root, { attributes: true, attributeFilter: ['data-theme'] });
    }
    __fushiArticleApplyLayout();
    root.style.setProperty('--fushi-article-scale', String(window.__fushiArticle.scale));
    root.style.setProperty(
        '--fushi-article-vertical-features', window.__fushiArticle.verticalFeatures || 'normal');
    __fushiArticleSyncPageZoom();
    __fushiArticleSyncWidth();
    // 阅读区只有这一本：它的记录一律展开（压过「折叠词典」设置，静态段重发也随之再补）。
    const dict = window.__fushiArticle.dictionary;
    const expanded = Array.isArray(window.expandedDictionaryNames)
        ? window.expandedDictionaryNames : [];
    if (dict && !expanded.includes(dict)) {
        window.expandedDictionaryNames = expanded.concat([dict]);
    }
    window.__fushiArticlePendingAnchor = null;
    window.__fushiArticleHeldAnchor = null;
    __fushiArticleSyncListeners();
    __fushiArticleSyncEmpty();
};

function __fushiArticleScroller() {
    const state = __fushiArticleState();
    if (state && state.vertical) return __fushiContainer();
    return document.scrollingElement || document.documentElement;
}

// 翻一页：dir > 0 往后读，< 0 往回。竖排往后读是向左。
window.__fushiArticlePage = function (dir) {
    const scroller = __fushiArticleScroller();
    if (!scroller) return;
    window.__fushiArticleHeldAnchor = null;
    const state = __fushiArticleState();
    const forward = dir > 0 ? 1 : -1;
    if (state && state.vertical) {
        const step = Math.max(1, Math.round(scroller.clientWidth * 0.9));
        scroller.scrollBy({ left: -forward * step, behavior: 'auto' });
    } else {
        const step = Math.max(1, Math.round((window.innerHeight || scroller.clientHeight) * 0.9));
        __fushiYieldReadingAnchor();
        scroller.scrollBy({ top: forward * step, behavior: 'auto' });
    }
};

// 竖排时宿主文档里的滚轮：纵向滚动量翻成横向（向下滚 = 往后读 = 向左）。
function __fushiArticleWheelBy(deltaX, deltaY, deltaMode) {
    const scroller = __fushiArticleScroller();
    if (!scroller) return;
    const unit = deltaMode === 1 ? 16 : (deltaMode === 2 ? scroller.clientWidth : 1);
    const dy = Number(deltaY) || 0;
    const dx = Number(deltaX) || 0;
    window.__fushiArticleHeldAnchor = null;
    const delta = Math.abs(dy) >= Math.abs(dx) ? -dy : dx;
    const clamped = Math.max(-4000, Math.min(4000, delta * unit));
    if (clamped) scroller.scrollBy({ left: clamped, behavior: 'auto' });
}

// BUG-1078 约定：wheel / keydown / touch 监听不常驻——扩展的 content script 在 <all_urls>
// 载入同一份 popup.js，顶层挂非 passive 的 wheel 会让每个网页的滚动退出合成器快速路径。
// 只在 __fushiSetArticle 进入整条阅读时挂、退出时摘（竖排才要 wheel）。
function __fushiArticleWheelListener(event) {
    const state = __fushiArticleState();
    if (!state || !state.vertical || event.ctrlKey) return;
    event.preventDefault();
    if (typeof event.stopImmediatePropagation === 'function') event.stopImmediatePropagation();
    __fushiArticleWheelBy(event.deltaX, event.deltaY, event.deltaMode);
}

function __fushiArticleKeyListener(event) {
    const state = __fushiArticleState();
    if (!state || event.ctrlKey || event.metaKey || event.altKey) return;
    let dir = 0;
    switch (event.key) {
        case 'PageDown': dir = 1; break;
        case 'PageUp': dir = -1; break;
        case ' ': dir = event.shiftKey ? -1 : 1; break;
        case 'ArrowLeft': dir = state.vertical ? 1 : 0; break;
        case 'ArrowRight': dir = state.vertical ? -1 : 0; break;
        default: dir = 0;
    }
    if (!dir) return;
    event.preventDefault();
    window.__fushiArticlePage(dir);
}

// 横排整条阅读的左右滑（窄屏词条页翻条）。WebView 在 Flutter 手势竞技场里声明了水平拖
// （TODO-896，框选要用），外层的手势检测器拿不到，只能在页面里认：单指、700ms 内、水平
// 位移 ≥ 64px 且至少是竖直位移的两倍、没有选区、起点不在能横向滚动的元素（宽表格）里。
// 左滑（dx < 0）= 往后读 = 1。
function __fushiArticleSwipeDir(start, x, y, now) {
    if (!start) return 0;
    const dx = x - start.x;
    const dy = y - start.y;
    if (now - start.at > 700) return 0;
    if (Math.abs(dx) < 64 || Math.abs(dx) < 2 * Math.abs(dy)) return 0;
    return dx < 0 ? 1 : -1;
}

function __fushiArticleInHorizontalScroller(node) {
    let el = node && node.nodeType === 1 ? node : (node && node.parentElement);
    for (; el && el !== document.documentElement && el !== document.body; el = el.parentElement) {
        const ox = getComputedStyle(el).overflowX;
        if ((ox === 'auto' || ox === 'scroll') && el.scrollWidth > el.clientWidth) return true;
    }
    return false;
}

let __fushiArticleTouch = null;

function __fushiArticleTouchStart(event) {
    const touch = event.touches && event.touches.length === 1 ? event.touches[0] : null;
    __fushiArticleTouch = touch && !__fushiArticleInHorizontalScroller(event.target)
        ? { x: touch.clientX, y: touch.clientY, at: Date.now() } : null;
}

function __fushiArticleTouchEnd(event) {
    const start = __fushiArticleTouch;
    __fushiArticleTouch = null;
    const touch = event.changedTouches && event.changedTouches[0];
    if (!start || !touch) return;
    const dir = __fushiArticleSwipeDir(start, touch.clientX, touch.clientY, Date.now());
    if (!dir) return;
    try {
        const sel = window.getSelection ? window.getSelection() : null;
        if (sel && !sel.isCollapsed) return;
    } catch (_) { /* 无选区 API */ }
    __fushiArticleSwipe(dir);
}

function __fushiArticleSwipe(dir) {
    const state = __fushiArticleState();
    if (!state || state.vertical) return;
    if (typeof window.flutter_inappwebview?.callHandler === 'function') {
        __fushiPopupBridge.callHandler('onArticleSwipe', dir > 0 ? 1 : -1);
    }
}

// 用户在宿主文档里动了手（滚动条、键盘、触摸）：定位过的锚点不再跟着版面变化重新对齐。
const __FUSHI_ARTICLE_RELEASE_EVENTS = ['wheel', 'pointerdown', 'touchstart', 'keydown'];
function __fushiArticleReleaseAnchor() {
    window.__fushiArticleHeldAnchor = null;
}

let __fushiArticleWheelAttached = false;
let __fushiArticleInputAttached = false;

function __fushiArticleSyncListeners() {
    if (typeof window === 'undefined' || typeof window.addEventListener !== 'function') return;
    const state = __fushiArticleState();
    const wantWheel = !!(state && state.vertical);
    if (wantWheel !== __fushiArticleWheelAttached) {
        if (wantWheel) {
            window.addEventListener('wheel', __fushiArticleWheelListener, { passive: false, capture: true });
        } else {
            window.removeEventListener('wheel', __fushiArticleWheelListener, true);
        }
        __fushiArticleWheelAttached = wantWheel;
    }
    const wantInput = !!state;
    if (wantInput !== __fushiArticleInputAttached) {
        if (wantInput) {
            window.addEventListener('keydown', __fushiArticleKeyListener, true);
            __FUSHI_ARTICLE_RELEASE_EVENTS.forEach((type) =>
                window.addEventListener(type, __fushiArticleReleaseAnchor, { passive: true, capture: true }));
            window.addEventListener('touchstart', __fushiArticleTouchStart, { passive: true });
            window.addEventListener('touchend', __fushiArticleTouchEnd, { passive: true });
        } else {
            window.removeEventListener('keydown', __fushiArticleKeyListener, true);
            __FUSHI_ARTICLE_RELEASE_EVENTS.forEach((type) =>
                window.removeEventListener(type, __fushiArticleReleaseAnchor, true));
            window.removeEventListener('touchstart', __fushiArticleTouchStart);
            window.removeEventListener('touchend', __fushiArticleTouchEnd);
            __fushiArticleTouch = null;
        }
        __fushiArticleInputAttached = wantInput;
    }
}

// 竖排：把视口坐标 rightX 处的列滚到阅读区右沿（往后读是向左，列的起点在右沿）。
function __fushiArticleRevealRight(rightX) {
    const scroller = __fushiArticleScroller();
    if (!scroller || !Number.isFinite(rightX)) return;
    scroller.scrollBy({
        left: (rightX - scroller.getBoundingClientRect().right) / __fushiElementScale(scroller),
        behavior: 'auto',
    });
}

// 宿主文档里的页内跳转目标：竖排时横向定位并返回 true；横排返回 false 交给纵向滚动。
function __fushiArticleRevealElement(element) {
    const state = __fushiArticleState();
    if (!state || !state.vertical || !element) return false;
    __fushiArticleRevealRight(element.getBoundingClientRect().right);
    return true;
}

// 滚到词条里的锚点（entry://X#id 打开后，或同一词条内的 entry://当前键#id）。先在宿主文档里
// 找；正文在沙箱 frame 里时请各 frame 回报位置（frame 还没载完的，由它的 articleReady 再问）。
window.__fushiArticleScrollTo = function (id) {
    const anchorId = `${id || ''}`;
    if (!anchorId) return false;
    const container = __fushiContainer();
    if (!container) return false;
    window.__fushiArticleHeldAnchor = null;
    const escaped = typeof CSS !== 'undefined' && CSS.escape ? CSS.escape(anchorId)
        : anchorId.replace(/["\\]/g, '\\$&');
    const local = container.querySelector(`[id="${escaped}"], [name="${escaped}"]`);
    // 还在等沙箱的静态副本马上要撤掉，跳到它上面等于没跳：留给沙箱（__fushiArticlePendingAnchor）。
    if (local && !__dictSandboxIsPending(local)) {
        window.__fushiArticlePendingAnchor = null;
        if (!__fushiArticleRevealElement(local) && typeof local.scrollIntoView === 'function') {
            __fushiBeginReadingJump();
            local.scrollIntoView({ block: 'start', inline: 'start' });
            __fushiAnchorJumpTarget(local);
        }
        return true;
    }
    window.__fushiArticlePendingAnchor = anchorId;
    container.querySelectorAll('iframe.dict-script-sandbox').forEach(
        (frame) => __fushiArticleAskFrameForAnchor(frame, anchorId));
    return false;
};

// ── 「翻阅」桥：查词结果里每本可翻阅词典的分组头部「在 X 中翻阅 ↗」、底部「本词典还有」──
//
// 宿主（只有查词页结果区）推 __fushiSetBrowseBridge({dicts, labels})，渲染完成后与候选到达时
// 调 __fushiDecorateBrowseBridges() 幂等地补上按钮；候选由宿主在渲染之后单独检索再推
// （__fushiSetBrowseCandidates），绝不拖慢查词本身。没推过桥（弹窗、扩展）时什么都不画。
window.__fushiSetBrowseBridge = function (bridge) {
    window.__fushiBrowseBridge = bridge && typeof bridge === 'object' && Array.isArray(bridge.dicts)
        ? bridge : null;
    window.__fushiBrowseCandidates = {};
    window.__fushiDecorateBrowseBridges();
};

window.__fushiSetBrowseCandidates = function (candidates) {
    window.__fushiBrowseCandidates = candidates && typeof candidates === 'object' ? candidates : {};
    window.__fushiDecorateBrowseBridges();
};

function __fushiBrowseLabel(template, values) {
    return `${template || ''}`.replace(/\{(\w+)\}/g, (_, name) =>
        Object.prototype.hasOwnProperty.call(values, name) ? `${values[name]}` : '');
}

function __fushiBrowseOpen(event, dict, key) {
    if (event) {
        event.preventDefault();
        event.stopPropagation();
    }
    if (typeof window.flutter_inappwebview?.callHandler === 'function') {
        __fushiPopupBridge.callHandler('openInBrowse', dict, key);
    }
}

function __fushiBrowseCandidateKey(expression, dict) {
    return `${expression}\u0000${dict}`;
}

window.__fushiDecorateBrowseBridges = function () {
    const bridge = window.__fushiBrowseBridge;
    const container = __fushiContainer();
    if (!container) return 0;
    if (!bridge) {
        container.querySelectorAll('.fushi-browse-open, .fushi-browse-more').forEach((n) => n.remove());
        container.querySelectorAll('.fushi-browse-header').forEach((n) => n.classList.remove('fushi-browse-header'));
        return 0;
    }
    const dicts = new Set(bridge.dicts.map((d) => `${d}`));
    const labels = bridge.labels && typeof bridge.labels === 'object' ? bridge.labels : {};
    const names = bridge.displayNames && typeof bridge.displayNames === 'object'
        ? bridge.displayNames : {};
    const entries = Array.isArray(window.lookupEntries) ? window.lookupEntries : [];
    const domIndex = Array.isArray(window._entryDomIndex) ? window._entryDomIndex : [];
    const entryEls = Array.from(container.children || []).filter(
        (node) => node.classList && node.classList.contains('entry'));
    const candidates = window.__fushiBrowseCandidates || {};
    let decorated = 0;
    for (let i = 0; i < entries.length; i++) {
        const dom = domIndex[i];
        const entryEl = typeof dom === 'number' && dom >= 0 ? entryEls[dom] : null;
        const expression = entries[i] && entries[i].expression;
        if (!entryEl || !expression) continue;
        entryEl.querySelectorAll('details.glossary-group').forEach((group) => {
            const summary = group.querySelector('summary.dict-label');
            const wrapper = group.querySelector('[data-dictionary]');
            const dict = wrapper ? wrapper.getAttribute('data-dictionary') : '';
            if (!summary || !wrapper || !dict || !dicts.has(dict)) return;
            if (!summary.querySelector('.fushi-browse-open')) {
                const name = names[dict] || dict;
                const button = el('button', {
                    className: 'fushi-browse-open',
                    type: 'button',
                    title: __fushiBrowseLabel(labels.open, { name }),
                });
                button.setAttribute('data-dict', dict);
                button.setAttribute('aria-label', __fushiBrowseLabel(labels.open, { name }));
                button.appendChild(el('span', {
                    className: 'fushi-browse-open-long',
                    textContent: __fushiBrowseLabel(labels.open, { name }),
                }));
                button.appendChild(el('span', {
                    className: 'fushi-browse-open-short',
                    textContent: `${labels.openShort || ''}`,
                }));
                button.appendChild(el('span', { className: 'fushi-browse-arrow', textContent: '↗' }));
                button.addEventListener('mousedown', (e) => e.preventDefault());
                button.addEventListener('click', (e) => __fushiBrowseOpen(e, dict, expression));
                summary.appendChild(button);
                summary.classList.add('fushi-browse-header');
                decorated++;
            }
            const info = candidates[__fushiBrowseCandidateKey(expression, dict)];
            let existing = null;
            for (const child of Array.from(wrapper.children || [])) {
                if (child.classList && child.classList.contains('fushi-browse-more')) existing = child;
            }
            if (!info || !Array.isArray(info.rows) || (!info.rows.length && !info.more)) {
                if (existing) existing.remove();
                return;
            }
            if (existing && existing.getAttribute('data-for') === expression) return;
            if (existing) existing.remove();
            const more = el('div', { className: 'fushi-browse-more' });
            more.setAttribute('data-for', expression);
            more.appendChild(el('span', {
                className: 'fushi-browse-more-label',
                textContent: `${labels.alsoHere || ''}`,
            }));
            info.rows.forEach((row) => {
                const key = `${row}`;
                const chip = el('button', { className: 'fushi-browse-chip', type: 'button', textContent: key });
                chip.addEventListener('mousedown', (e) => e.preventDefault());
                chip.addEventListener('click', (e) => __fushiBrowseOpen(e, dict, key));
                more.appendChild(chip);
            });
            const total = Number(info.more) || 0;
            if (total > 0) {
                const chip = el('button', {
                    className: 'fushi-browse-chip fushi-browse-chip-more',
                    type: 'button',
                    textContent: __fushiBrowseLabel(labels.more, { count: total }),
                });
                chip.addEventListener('mousedown', (e) => e.preventDefault());
                chip.addEventListener('click', (e) => __fushiBrowseOpen(e, dict, expression));
                more.appendChild(chip);
            }
            wrapper.appendChild(more);
            decorated++;
        });
    }
    __fushiEnsureBrowseBridgeStyle();
    return decorated;
};

function __fushiEnsureBrowseBridgeStyle() {
    if (document.getElementById('fushi-browse-bridge-style')) return;
    const style = document.createElement('style');
    style.id = 'fushi-browse-bridge-style';
    // 标题行的宽度由词典名优先使用（反馈 talmDnUqLO）：多列时卡片只有视口的几分之一宽，
    // 按钮带着完整词典名又不收缩，词典名会被挤成一字一行。所以长短文案按标题行自己的宽度选
    // （容器是 summary），长文案放不下先省略按钮、不挤词典名；窄到连短文案都要抢词典名的
    // 宽度时只留 ↗（title / aria-label 仍是完整说明）。@media 那条只给不认容器查询的旧内核。
    style.textContent = `
summary.dict-label.fushi-browse-header { container-type: inline-size; }
summary.dict-label .fushi-browse-open {
    margin-inline-start: 8px; display: inline-flex; align-items: center; gap: 4px;
    box-sizing: border-box; flex: 0 1000 auto; min-width: 7em; max-width: calc(100% - 8px); overflow: hidden;
    height: 28px; padding: 0 12px; border: 0; border-radius: 14px; cursor: pointer;
    font-family: inherit; font-size: 12px; line-height: 1; white-space: nowrap;
    background: var(--md-sys-color-secondary-container, rgba(127,127,127,.18));
    color: var(--md-sys-color-on-secondary-container, inherit);
}
html.fushi-m3e summary.dict-label .fushi-browse-open { margin-inline-start: auto; }
summary.dict-label .fushi-browse-open-long { min-width: 0; overflow: hidden; text-overflow: ellipsis; line-height: 1.5; }
summary.dict-label .fushi-browse-open-short { display: none; }
summary.dict-label .fushi-browse-arrow { flex: none; }
@media (max-width: 480px) {
    summary.dict-label .fushi-browse-open { flex-shrink: 0; min-width: 0; }
    summary.dict-label .fushi-browse-open-long { display: none; }
    summary.dict-label .fushi-browse-open-short { display: inline; }
}
@container (max-width: 480px) {
    summary.dict-label .fushi-browse-open { flex-shrink: 0; min-width: 0; }
    summary.dict-label .fushi-browse-open-long { display: none; }
    summary.dict-label .fushi-browse-open-short { display: inline; }
}
@container (max-width: 240px) {
    summary.dict-label .fushi-browse-open { padding: 0 8px; }
    summary.dict-label .fushi-browse-open-short { display: none; }
}
.fushi-browse-more { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; margin: 10px 0 4px; }
.fushi-browse-more-label { opacity: .7; font-size: .85em; }
.fushi-browse-chip {
    height: 28px; padding: 0 10px; border-radius: 14px; cursor: pointer; font: inherit; font-size: .85em;
    border: 1px solid var(--md-sys-color-outline-variant, rgba(127,127,127,.4));
    background: transparent; color: inherit;
}
.fushi-browse-chip-more { color: var(--md-sys-color-primary, inherit); }
`;
    (document.head || document.documentElement).appendChild(style);
}
// ===== 词条头一行 + 「⋯」菜单（查词弹窗重设计第一批，A 排法）=====
// 弹窗只有一排按钮：词条头第一行 = [后退] 词头 读音 发音 … 常驻按钮 制卡 ⋯ 关闭。它自己就是顶栏，
// 吸在滚动区顶上（popup.css position:sticky），宿主不再另画一条。
//   · 每个词条的头都露出自己的整排按钮，按钮留在自己的 .entry 里，作用于哪个词条是结构保证的。
//     后退 / 关闭管的是整个弹窗，只画在正在看的那个词条（.is-active）上；别的词条不给关闭留空位，
//     按钮贴着右缘，滚到它时让出一格（.is-taking-over）。放得下什么仍按「有关闭」算，交接不改排布。
//   · 吸住时挂 .is-stuck：词头变小、读音跟在后面。第一行高度恒定（--fushi-head-height），第二行
//     （.entry-header-meta）是它下面的普通内容、随正文滚走，所以收缩不改布局高度、不会跳动。
//   · 按钮三档（常驻 / 更多 / 隐藏）由宿主注入的 window.__fushiHeaderButtons 定；「更多」与放不下的
//     常驻按钮留在 DOM 里停驻（.is-parked），从「⋯」的网格里点到的就是它们本身。用户也可以选
//     「放不下时换第二排」（window.popupHeaderOverflowWrap）：放不下的那几颗挪进词条头下面的
//     .head-overflow，它与第二行一样是普通内容，每个词条都画着，换到哪个词条高度都不变。
//   · 宿主动作（关闭、后退、收藏句子、重播……）由宿主经 fushiSetHostChrome 声明有什么、什么状态，
//     点了走 popupHostAction 桥；没有这根桥的表面（扩展、应用外查词窗、样式预览）一颗都不画。

const FUSHI_HEAD_DEFAULT_PINNED = ['favorite'];
// 固定显示、不分档的槽位。
const FUSHI_HEAD_FIXED_SLOTS = ['audio', 'mine'];
// 一行挤时词头先缩到这个字号（与吸住后同大），还放不下才把常驻按钮收走。
const FUSHI_HEADWORD_COMPACT_PX = 20;
// 吸住后词头旁边至少剩这么宽才露出读音（间距 + 两个 13px 假名）。
const FUSHI_HEAD_READING_MIN_PX = 34;
// 宿主没注入文案时的兜底（浏览器扩展由 i18n.js 装同名表）。
const FUSHI_HEAD_LABELS = {
    favorite: 'Favorite', srs: 'Review status', openAnki: 'Open in Anki', copySentence: 'Copy sentence',
    crossAppAudio: 'Adjust audio', sentenceEdit: 'Edit sentence', advanced: 'Advanced', toc: 'Contents',
    find: 'Find', more: 'More', close: 'Close', back: 'Back', forward: 'Forward', settings: 'Popup settings',
    font: 'Text size', fontDown: 'Smaller text', fontUp: 'Larger text',
    mineTo: 'Make this card in',
};

function __fushiHeadLabel(name) {
    const labels = window.__fushiHeaderLabels;
    const own = labels && typeof labels[name] === 'string' ? labels[name] : '';
    return own || FUSHI_HEAD_LABELS[name] || '';
}

function __fushiHeadTierOf(slot) {
    const config = window.__fushiHeaderButtons || {};
    if (Array.isArray(config.hidden) && config.hidden.includes(slot)) return 'hidden';
    if (FUSHI_HEAD_FIXED_SLOTS.includes(slot)) return 'pinned';
    const pinned = Array.isArray(config.pinned) ? config.pinned : FUSHI_HEAD_DEFAULT_PINNED;
    return pinned.includes(slot) ? 'pinned' : 'more';
}

// 按用户排的顺序；没提到的（宿主没注入 / 新加的按钮）按登记顺序跟在后面。
function __fushiHeadOrdered(slots) {
    const config = window.__fushiHeaderButtons;
    const order = config && Array.isArray(config.order) ? config.order : [];
    const rank = (slot) => { const i = order.indexOf(slot); return i < 0 ? order.length : i; };
    return slots.map((entry, i) => ({ entry, i }))
        .sort((a, b) => rank(a.entry.slot) - rank(b.entry.slot) || a.i - b.i)
        .map((x) => x.entry);
}

// ---------- 宿主声明的动作与状态 ----------
// {close, back, forward, settings: bool, actions: [{slot, icon, label, active, enabled}]}
function __fushiHostChromeState() {
    const state = window.__fushiHostChrome;
    return state && typeof state === 'object' && fushiHasBridge('popupHostAction') ? state : null;
}

window.fushiSetHostChrome = function (state) {
    window.__fushiHostChrome = state && typeof state === 'object' ? state : null;
    for (const header of __fushiEntryHeads()) __fushiArrangeEntryHead(header);
    if (__fushiMoreMenu) __fushiRenderMoreMenu();
};

function __fushiCallHostAction(action, anchor) {
    const rect = anchor && typeof anchor.getBoundingClientRect === 'function'
        ? anchor.getBoundingClientRect() : { left: 0, top: 0, width: 0, height: 0 };
    return __fushiPopupBridge.callHandler('popupHostAction',
        { action, x: rect.left, y: rect.top, width: rect.width, height: rect.height });
}

function __fushiHeadControl(name, icon, onclick) {
    const button = el('button', {
        className: 'inline-action-button head-control head-' + name, type: 'button',
        onclick: (e) => { if (e) e.stopPropagation(); onclick(button); },
    });
    setButtonIcon(button, icon);
    setInlineButtonTip(button, __fushiHeadLabel(name));
    return button;
}

function buildFindButton() {
    const button = el('button', {
        className: 'inline-action-button find-button', type: 'button',
        onclick: (e) => { if (e) e.stopPropagation(); window.fushiPopupOpenFind(); },
    });
    setButtonIcon(button, 'search');
    setInlineButtonTip(button, __fushiHeadLabel('find'));
    return button;
}

function __fushiHostActionNode(head, action) {
    let node = head.hostNodes.get(action.slot);
    if (!node) {
        node = el('button', {
            className: 'inline-action-button head-host-action', type: 'button',
            onclick: (e) => {
                if (e) e.stopPropagation();
                __fushiCallHostAction(action.slot, __fushiHeadAnchorOf(node));
            },
        });
        node.dataset.hostSlot = action.slot;
        head.hostNodes.set(action.slot, node);
    }
    if (node.dataset.icon !== action.icon) setButtonIcon(node, action.icon);
    const label = action.label || __fushiHeadLabel(action.slot);
    if (node.dataset.fushiTip !== label) setInlineButtonTip(node, label);
    node.disabled = action.enabled === false;
    node.classList.toggle('is-on', action.active === true);
    return node;
}

// ---------- 组装 ----------
function fushiAssembleEntryHead(header, parts) {
    const group = el('div', { className: 'header-buttons' });
    const head = {
        audio: parts.audio || null, slots: parts.slots, group, hostNodes: new Map(), signature: null,
        back: null, close: null, overflow: null, meta: null, metaInline: false, restWidth: 0, compact: 1,
        more: __fushiHeadControl('more', 'navMore', () => __fushiToggleMoreMenu(header)),
    };
    head.more.setAttribute('aria-haspopup', 'dialog');
    head.more.setAttribute('aria-expanded', 'false');
    header.__fushiHead = head;
    if (head.audio) {
        if (__fushiHeadTierOf('audio') === 'hidden') head.audio.classList.add('fushi-user-hidden');
        header.appendChild(head.audio);
    }
    header.appendChild(group);
    __fushiArrangeEntryHead(header);
}

// 把按钮按排布挂进按钮组。宿主状态变了也走这里：槽位没增减时只就地更新图标与可用态，不重挂 DOM
// （焦点、悬停提示不丢）。
function __fushiArrangeEntryHead(header) {
    const head = header && header.__fushiHead;
    if (!head) return;
    const chrome = __fushiHostChromeState();
    const syncControl = (name, wanted, icon, mount) => {
        if (wanted && !head[name]) {
            head[name] = __fushiHeadControl(name, icon, (b) => __fushiCallHostAction(name, b));
            mount(head[name]);
        } else if (!wanted && head[name]) {
            head[name].remove();
            head[name] = null;
        }
    };
    syncControl('back', !!(chrome && chrome.back), 'back', (b) => header.insertBefore(b, header.firstChild));
    const own = head.slots.filter((s) => s.slot !== 'mine');
    const mine = head.slots.find((s) => s.slot === 'mine');
    const host = (chrome && Array.isArray(chrome.actions) ? chrome.actions : [])
        .filter((a) => a && typeof a.slot === 'string' && !own.some((s) => s.slot === a.slot))
        .map((a) => ({ slot: a.slot, nodes: [__fushiHostActionNode(head, a)] }));
    // 前进只在能前进时出现，固定在「⋯」里。
    if (chrome && chrome.forward) {
        host.push({ slot: 'forward', tier: 'more', nodes: [__fushiHostActionNode(head, { slot: 'forward', icon: 'forward' })] });
    }
    const placed = __fushiHeadOrdered(own.concat(host))
        .map((s) => ({ slot: s.slot, nodes: s.nodes, tier: s.tier || __fushiHeadTierOf(s.slot) }));
    const signature = placed.map((s) => s.slot + ':' + s.tier).join('|') + '#' + !!(chrome && chrome.close);
    if (signature !== head.signature) {
        head.signature = signature;
        for (const child of Array.from(head.group.children)) head.group.removeChild(child);
        if (head.overflow) head.overflow.textContent = '';
        if (mine) placed.push({ slot: 'mine', nodes: mine.nodes, tier: __fushiHeadTierOf('mine') });
        for (const s of placed) {
            for (const node of s.nodes) {
                if (!node) continue;
                node.dataset.headSlot = s.slot;
                node.classList.toggle('fushi-user-hidden', s.tier === 'hidden');
                node.classList.toggle('is-in-more', s.tier === 'more');
                head.group.appendChild(node);
            }
        }
        head.group.appendChild(head.more);
        if (chrome && chrome.close) {
            head.close = head.close || __fushiHeadControl('close', 'close', (b) => __fushiCallHostAction('close', b));
            head.group.appendChild(head.close);
        } else {
            head.close = null;
        }
    }
    // 没有词头可挂的状态（只有汉字卡 / 词条全被过滤 / 空结果）：宿主给不出控件就整条不画。
    if (header.classList.contains('is-bare')) header.classList.toggle('is-empty', !chrome);
    __fushiScheduleHeadLayout(header);
}

// 没有词条头的结果（只有汉字卡、词条全被隐藏词典过滤、空结果）仍要能关、能返回。
function __fushiMountBareHead(container) {
    const header = el('div', { className: 'entry-header is-bare is-active' });
    fushiAssembleEntryHead(header, { audio: null, slots: [] });
    container.insertBefore(header, container.firstChild);
    __fushiLayoutEntryHeads([header]);
}

// 第一个真渲染出来的词条：它的头当场露出全部控件并同步排一次版，首帧就是最终样子。
function __fushiMountFirstEntryHead(entry) {
    const header = entry.firstElementChild;
    header.classList.add('is-active');
    __fushiLayoutEntryHeads([header]);
}

// 汉字卡住进第一个词条里（第二行之后、词典之前），词条头才始终在最上面。
function __fushiAdoptKanjiSection(entry, section) {
    if (!section) return;
    const glossary = Array.from(entry.children).find((c) => c.classList.contains('glossary-section'));
    entry.insertBefore(section, glossary || null);
}

function __fushiEntryHeads() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return [];
    return Array.from(container.querySelectorAll('.entry-header')).filter((h) => !!h.__fushiHead);
}

// 这颗按钮此刻有没有东西可点（已制卡才有的 ↗、录到声音才有的「调整音频」……）。
function __fushiHeadSlotAvailable(node) {
    if (!node || node.hidden || (node.style && node.style.display === 'none')) return false;
    const off = (n, ...names) => names.some((c) => n.classList.contains(c));
    if (off(node, 'fushi-user-hidden', 'open-anki-hidden', 'srs-status-hidden')) return false;
    if (off(node, 'open-anki-srs-owned')) {
        // 复习状态标记可见时由它接管 ↗，两颗去的是同一张笔记。
        const head = (__fushiHeaderOf(node) || {}).__fushiHead;
        const badge = head && __fushiHeadSlotNodes(head).find((n) => n.classList.contains('srs-status-badge'));
        if (badge && !off(badge, 'srs-status-hidden', 'fushi-user-hidden')) return false;
    }
    return true;
}

// 提示 / 面板 / 宿主菜单锚在哪：按钮停驻在「⋯」里时锚在「⋯」上。
function __fushiHeadAnchorOf(button) {
    const header = __fushiHeaderOf(button);
    const head = header && header.__fushiHead;
    if (!head || !(button.classList.contains('is-parked') || button.classList.contains('is-in-more'))) return button;
    return head.more;
}

// 节点所在词条的头：换到第二排的按钮、没并进第一行的第二行都不在 .entry-header 里面。
function __fushiHeaderOf(node) {
    if (!node || typeof node.closest !== 'function') return null;
    const own = node.closest('.entry-header');
    if (own) return own;
    const row = node.closest('.head-overflow, .entry-header-meta');
    return row ? row.__fushiHeader : null;
}

// 这一头的全部按钮（第一行里的 + 换到第二排的），按排布顺序。
function __fushiHeadSlotNodes(head) {
    return Array.from(head.group.children).concat(head.overflow ? Array.from(head.overflow.children) : [])
        .filter((n) => n.dataset.headSlot);
}

function __fushiHeadParkedNodes(head) {
    return Array.from(head.group.children).filter((n) => n.dataset.headSlot &&
        (n.classList.contains('is-in-more') || n.classList.contains('is-parked')) && __fushiHeadSlotAvailable(n));
}

// ---------- 一行放得下什么（常驻按钮 / 第二行并进第一行）----------
// 按「全部控件都露出」算，与此刻是不是 .is-active / .is-stuck 无关：滚动中不会改排布，也就不改高度。
var __fushiHeadObserver = null;
var __fushiHeadDirty = new Set();
var __fushiHeadRaf = 0;

function __fushiMeasureEntryHead(header) {
    const head = header.__fushiHead;
    if (!head || !header.isConnected) return null;
    const width = header.clientWidth;
    if (!width) return null;
    const px = (v) => parseFloat(v) || 0;
    const cs = getComputedStyle(header);
    const gap = px(cs.columnGap);
    const groupGap = px(getComputedStyle(head.group).columnGap);
    const row = width - px(cs.paddingLeft) - px(cs.paddingRight);
    const stuck = header.classList.contains('is-stuck');
    const headword = header.querySelector('.expression-scroll');
    if (headword && (!stuck || !head.restWidth)) {
        // 折回没缩过字号时的宽；缩过之后取整有零点几 px 的出入，差得不多就沿用旧值，免得来回重排。
        const rest = headword.scrollWidth / __fushiHeadwordScale(headword);
        if (!head.restWidth || Math.abs(rest - head.restWidth) > head.restWidth * 0.03) head.restWidth = rest;
        head.compact = Math.min(1, FUSHI_HEADWORD_COMPACT_PX / (__fushiHeadwordBaseSize(headword) || FUSHI_HEADWORD_COMPACT_PX));
    }
    const natural = headword ? head.restWidth : 0;
    const w = (node, g) => (node && node.parentNode && !node.classList.contains('fushi-user-hidden')
        ? node.offsetWidth + g : 0);
    const hasExtras = __fushiMoreMenuHasExtras();
    const optional = __fushiHeadSlotNodes(head).filter((n) => n.dataset.headSlot !== 'mine');
    const pinned = optional.filter((n) => !n.classList.contains('is-in-more') && __fushiHeadSlotAvailable(n));
    let more = hasExtras || optional.some((n) => n.classList.contains('is-in-more') && __fushiHeadSlotAvailable(n));
    const mine = Array.from(head.group.children).find((n) => n.dataset.headSlot === 'mine');
    // 按钮组与词头之间还有一道行间距；词头那一块自己的外边距也不归词头用。按钮各带一道组内间距
    // 来加，n 颗只有 n-1 道，多出的一道减掉。
    const main = header.querySelector('.entry-header-main');
    const mainStyle = main ? getComputedStyle(main) : null;
    const mainMargin = mainStyle ? px(mainStyle.marginLeft) + px(mainStyle.marginRight) : 0;
    const fixed = gap + mainMargin - groupGap + w(head.back, gap) + w(head.audio, gap) + w(mine, groupGap) + w(head.close, groupGap);
    const moreWidth = w(head.more, groupGap);
    const reserve = Math.min(natural * head.compact, Math.max(96, row * 0.42));
    const fits = (budget) => {
        const parked = [];
        let left = budget;
        for (const node of pinned) {
            const need = node.offsetWidth + groupGap;
            if (parked.length === 0 && need <= left) left -= need; else parked.push(node);
        }
        return { parked, left };
    };
    const wrap = window.popupHeaderOverflowWrap === true;
    let plan = fits(row - fixed - reserve - (more ? moreWidth : 0));
    if (!more && !wrap && plan.parked.length) {
        more = true;
        plan = fits(row - fixed - reserve - moreWidth);
    }
    let inline = head.metaInline;
    if (head.meta && !stuck) {
        const need = __fushiHeadMetaWidth(head.meta);
        inline = need > 0 && need + gap * 2 <= plan.left + reserve - natural;
    }
    // 词头放不下就缩字号（下限在 .expression 的样式里），到下限还放不下才横滚。
    const room = Math.max(0, plan.left + reserve);
    const raw = natural > room ? Math.floor((room / natural) * 50) / 50 : 1;
    // 上次按实际排版收过、算出来的又没变，就沿用收好的，不再试一遍。
    const settled = head.settled && head.settled.raw === raw && head.settled.natural === natural ? head.settled : null;
    const fit = settled ? settled.fit : raw;
    return { header, head, headword, parked: new Set(plan.parked), pinned: optional, wrap, more, inline, fit,
        raw, natural, settled, binding: natural * 1.03 > room, stuckFit: Math.min(1, fit / head.compact),
        tight: room - natural * Math.min(head.compact, fit) < FUSHI_HEAD_READING_MIN_PX };
}

// 放不下的常驻按钮挪进第二排 / 挪回第一行；第二排空了就摘掉。只搬位置变了的，焦点不丢。
function __fushiSyncHeadOverflow(header, head, wrapped) {
    if (wrapped.length && !head.overflow) {
        head.overflow = el('div', { className: 'header-buttons head-overflow' });
        head.overflow.__fushiHeader = header;
    }
    const row = head.overflow;
    if (!row) return;
    const mine = Array.from(head.group.children).find((n) => n.dataset.headSlot === 'mine') || head.more;
    for (const node of Array.from(row.children)) if (!wrapped.includes(node)) head.group.insertBefore(node, mine);
    wrapped.forEach((node, i) => { if (row.children[i] !== node) row.insertBefore(node, row.children[i] || null); });
    if (!wrapped.length) row.remove();
    else if (header.nextSibling !== row) header.parentNode.insertBefore(row, header.nextSibling);
}

function __fushiHeadwordBaseSize(headword) {
    return parseFloat(getComputedStyle(headword).getPropertyValue('--fushi-headword-size')) || 0;
}

// 词头此刻的字号相对它本来字号（--fushi-headword-size）的倍数。
function __fushiHeadwordScale(headword) {
    const expression = headword.querySelector('.expression');
    if (!expression) return 1;
    const base = __fushiHeadwordBaseSize(headword);
    const now = parseFloat(getComputedStyle(expression).fontSize);
    return base > 0 && now > 0 ? now / base : 1;
}

// 字宽不随字号严格等比（字形微调、取整），按比例算出的字号可能还宽出一两像素：词头占满这一行时按
// 实际排出来的宽再收，一次一档，直到放得下或到了样式里的字号下限。吸住时字号另有一份，不在这里量。
function __fushiSettleHeadwordFit({ header, head, headword, fit, raw, natural, settled, binding }) {
    if (!binding || (settled && settled.floor) || header.classList.contains('is-stuck')) return;
    const write = (value) => headword.style.setProperty('--fushi-headword-fit', String(value));
    let now = fit;
    let scale = __fushiHeadwordScale(headword);
    let floor = false;
    while (headword.scrollWidth > headword.clientWidth) {
        const next = (Math.round(now * 50) - 1) / 50;
        write(next);
        const smaller = __fushiHeadwordScale(headword);
        if (smaller >= scale) {
            write(now);
            floor = true;
            break;
        }
        now = next;
        scale = smaller;
    }
    head.settled = { raw, natural, fit: now, floor };
    if (now === fit) return;
    head.fit = now;
    head.stuckFit = Math.min(1, now / head.compact);
    headword.style.setProperty('--fushi-headword-stuck-fit', String(head.stuckFit));
}

// 右边还有没露出来的字时边缘淡出，提示可以横滚；滚到头就不淡。
function __fushiMarkHeadwordClip(headword) {
    headword.classList.toggle('is-clipped',
        headword.scrollWidth - headword.clientWidth - Math.abs(headword.scrollLeft) > 1);
}

// 第二行排成一行的固有宽（只读），与它此刻在哪、折没折行无关。
function __fushiHeadMetaWidth(meta) {
    const gap = parseFloat(getComputedStyle(meta).columnGap) || 0;
    let sum = 0;
    let count = 0;
    for (const child of Array.from(meta.children || [])) {
        const w = metaSectionRowWidth(child);
        if (w <= 0) continue;
        sum += w;
        count++;
    }
    return count ? Math.ceil(sum + gap * (count - 1)) : 0;
}

// 先全部量、再统一写（一次回流）。写发生在 ResizeObserver 投递之外（BUG-4106）。
function __fushiLayoutEntryHeads(headers) {
    const plans = [];
    headers.forEach((header) => { const p = __fushiMeasureEntryHead(header); if (p) plans.push(p); });
    for (const { header, head, headword, parked, pinned, wrap, more, inline, fit, stuckFit, tight } of plans) {
        header.classList.toggle('is-tight', tight);
        if (headword && fit !== (head.fit || 1)) {
            head.fit = fit;
            headword.style.setProperty('--fushi-headword-fit', String(fit));
        }
        if (headword && stuckFit !== head.stuckFit) {
            head.stuckFit = stuckFit;
            headword.style.setProperty('--fushi-headword-stuck-fit', String(stuckFit));
        }
        for (const node of pinned) node.classList.toggle('is-parked', !wrap && parked.has(node));
        head.more.classList.toggle('is-unavailable', !more);
        if (head.meta && inline !== head.metaInline) {
            head.metaInline = inline;
            head.meta.classList.toggle('is-inline', inline);
            if (inline) header.insertBefore(head.meta, head.group);
            else header.parentNode.insertBefore(head.meta, header.nextSibling);
        }
        __fushiSyncHeadOverflow(header, head, wrap ? pinned.filter((node) => parked.has(node)) : []);
    }
    for (const plan of plans) {
        if (!plan.headword) continue;
        __fushiSettleHeadwordFit(plan);
        __fushiMarkHeadwordClip(plan.headword);
    }
}

function __fushiScheduleHeadLayout(node) {
    const header = __fushiHeaderOf(node);
    if (!header || typeof requestAnimationFrame !== 'function') return;
    __fushiHeadDirty.add(header);
    if (__fushiHeadRaf) return;
    __fushiHeadRaf = requestAnimationFrame(() => {
        __fushiHeadRaf = 0;
        const headers = __fushiHeadDirty;
        __fushiHeadDirty = new Set();
        __fushiLayoutEntryHeads(headers);
    });
}

function __fushiObserveEntryHead(header) {
    if (!header.__fushiHead || typeof ResizeObserver !== 'function') return;
    if (!__fushiHeadObserver) {
        __fushiHeadObserver = new ResizeObserver((records) => {
            records.forEach((record) => __fushiScheduleHeadLayout(record.target));
        });
    }
    __fushiHeadObserver.observe(header);
    const headword = header.querySelector('.expression-scroll');
    if (headword) headword.addEventListener('scroll', () => __fushiMarkHeadwordClip(headword), { passive: true });
    // 词头字体晚到会改它的宽度而不改这一行的宽。
    const expression = header.querySelector('.expression');
    if (expression) __fushiHeadObserver.observe(expression);
    // 第二行的内容会就地变（词频平均值 ⇄ 各本、音调来源名单展开）：要的宽变了就重算它还放不放得进
    // 第一行。量的是各分区而不是整行——整行在第二行时占满宽，内容变窄了它自己的尺寸不变。
    const meta = header.__fushiHead.meta;
    if (meta) for (const section of Array.from(meta.children)) __fushiHeadObserver.observe(section);
}

function __fushiResetEntryHeads() {
    if (__fushiHeadObserver) {
        try { __fushiHeadObserver.disconnect(); } catch (_) { /* no-op */ }
    }
    __fushiHeadDirty.clear();
    __fushiHeadNavNode = null;
    __fushiCloseMoreMenu(true);
    __fushiMoreSentence = null;
}

// ---------- 正在看哪个词条 ----------
// 粘顶线（不含词条头自己）：滚动容器可见区顶边，搜索条开着时再让到它下面。
function __fushiHeadLine() {
    const scroller = __fushiPopupScroller();
    const top = __fushiIsDocScroller(scroller) ? 0 : __fushiClientRect(scroller).top;
    return top + __fushiTopBarsHeight() * __fushiPopupContentZoom();
}

// 吸顶词条头占的高（屏幕坐标）；没有词条头（整条阅读）时是 0。
function __fushiHeadHeight() {
    const container = __fushiContainer();
    const header = container && typeof container.querySelector === 'function'
        ? container.querySelector('.entry-header.is-active') : null;
    return header && typeof header.getBoundingClientRect === 'function'
        ? __fushiClientRect(header).height || 0 : 0;
}

// 最后一个「头已经顶到第一行位置」的词条就是正在看的。后一个词条的头一碰到第一行就接手，所以
// 屏上总有一整排完整的按钮（含关闭），不会在两个词条交接时半截出屏。
function __fushiUpdateEntryHeads() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    const entries = Array.from(container.querySelectorAll(':scope > .entry'))
        .filter((e) => e.firstElementChild && e.firstElementChild.__fushiHead);
    if (!entries.length) return;
    const line = __fushiHeadLine();
    const reach = line + __fushiHeadHeight() - 1;
    let active = 0;
    const stuck = [];
    for (let i = 0; i < entries.length; i++) {
        const rect = __fushiClientRect(entries[i]);
        if (i > 0 && rect.top <= reach) active = i;
        stuck.push(rect.top < line - 1 && rect.bottom > line);
        if (rect.top > reach) { stuck.length = i + 1; break; }
    }
    entries.forEach((entry, i) => {
        const header = entry.firstElementChild;
        const wasStuck = header.classList.contains('is-stuck');
        const on = i === active;
        if (header.classList.contains('is-active') !== on) {
            header.classList.toggle('is-active', on);
            header.classList.toggle('is-taking-over', on && !!header.__fushiHead.close);
            if (!on && __fushiMoreMenu && __fushiMoreMenu.header === header) __fushiCloseMoreMenu();
        }
        if (wasStuck !== (stuck[i] === true)) {
            header.classList.toggle('is-stuck', stuck[i] === true);
            if (wasStuck) __fushiScheduleHeadLayout(header);
        }
    });
    __fushiFollowMoreMenu();
}

// ---------- 「⋯」菜单 ----------
var __fushiMoreMenu = null; // { menu, header, onDocPointerDown, anchorTop }
var __fushiMoreSentence = null; // { text, promise }：本次查词所在的句子

// 本次查词所在的句子：宿主直接给的 / 源文本条 / 问宿主。拿不到是空串。目录的「和原句有关」同一个来源。
function __fushiFetchLookupSentence() {
    if (typeof window.__fushiLookupSentence === 'string' && window.__fushiLookupSentence) {
        return Promise.resolve(window.__fushiLookupSentence);
    }
    const strip = window.__fushiSourceStrip;
    if (strip && Array.isArray(strip.chars) && strip.chars.length) return Promise.resolve(strip.chars.join(''));
    if (window.__fushiLookupSentenceHost === true && fushiHasBridge('lookupSentence')) {
        return Promise.resolve(__fushiPopupBridge.callHandler('lookupSentence'))
            .then((text) => (typeof text === 'string' ? text : ''), () => '');
    }
    return Promise.resolve('');
}

function __fushiPrimeMoreSentence() {
    if (__fushiMoreSentence) return __fushiMoreSentence;
    const state = { text: '', promise: null };
    __fushiMoreSentence = state;
    state.promise = __fushiFetchLookupSentence().then((text) => {
        state.text = String(text || '').trim();
        if (state.text && __fushiMoreSentence === state && __fushiMoreMenu) __fushiRenderMoreMenu();
    });
    return state;
}

function __fushiMoreHasContext() {
    return window.sentenceDraftEnabled && fushiHasBridge('setSentenceContext') && fushiHasBridge('mineEntry') &&
        window.__fushiMiningEnabled !== false && __fushiHeadTierOf('context') !== 'hidden';
}

// 字号步进：app 内就地改 zoom（与 Ctrl+滚轮同一个入口），应用外查词窗交给宿主改设置重渲。
function __fushiMoreFontStep() {
    if (typeof window.__fushiPopupZoomStep === 'function' && fushiHasBridge('popupZoomFont')) {
        return (dir) => window.__fushiPopupZoomStep(dir);
    }
    if (fushiHasBridge('popupZoomFontStep')) {
        return (dir) => __fushiPopupBridge.callHandler('popupZoomFontStep', dir);
    }
    return null;
}

function __fushiMoreMenuHasExtras() {
    const chrome = __fushiHostChromeState();
    return !!(__fushiMoreHasContext() || __fushiMoreFontStep() || (chrome && chrome.settings) ||
        __fushiSettingsHostKind() === 'embed');
}

function __fushiToggleMoreMenu(header) {
    if (__fushiMoreMenu && __fushiMoreMenu.header === header) __fushiCloseMoreMenu();
    else __fushiOpenMoreMenu(header);
}

function __fushiMoreQuote(header) {
    const text = __fushiPrimeMoreSentence().text;
    if (!text) return null;
    const quote = el('div', { className: 'fushi-more-quote' });
    if (window.__fushiLookupLanguage) quote.setAttribute('lang', window.__fushiLookupLanguage);
    const entryDiv = header.closest('.entry');
    const entry = entryDiv && window.lookupEntries
        ? window.lookupEntries[Number(entryDiv.dataset.fushiEntryIdx)] : null;
    const word = entry ? [entry.matched, entry.expression].find((w) => w && text.includes(w)) : '';
    const at = word ? text.indexOf(word) : -1;
    if (at < 0) {
        quote.textContent = text;
    } else {
        quote.append(text.slice(0, at), el('mark', { textContent: word }), text.slice(at + word.length));
    }
    return quote;
}

function __fushiMoreFontStepper(step) {
    const row = el('div', { className: 'context-row fushi-more-font' });
    row.appendChild(uiText(el('span', { className: 'context-label', textContent: __fushiHeadLabel('font') })));
    const value = el('span', { className: 'context-count' });
    const show = () => {
        const size = Number(window.__fushiPopupFontSize);
        value.textContent = size > 0 ? String(Math.round(size)) : '';
    };
    const button = (dir, icon, name) => {
        const b = el('button', {
            className: 'inline-action-button context-stepper-btn', type: 'button',
            onclick: () => { step(dir); show(); __fushiPlaceMoreMenu(); },
        });
        setButtonIcon(b, icon);
        b.setAttribute('aria-label', __fushiHeadLabel(name));
        return b;
    };
    show();
    row.append(button(-1, 'remove', 'fontDown'), value, button(1, 'add', 'fontUp'));
    return row;
}

function __fushiMoreClearButton() {
    const button = el('button', {
        className: 'inline-action-button clear-draft-button', type: 'button',
        onclick: async () => {
            if (button.dataset.busy === '1') return;
            button.dataset.busy = '1';
            button.disabled = true;
            try {
                await clearSentenceDraftOnHost();
            } finally {
                button.dataset.busy = '';
                button.disabled = false;
            }
        },
    });
    setButtonIcon(button, 'close');
    refreshClearDraftButton(button);
    return button;
}

function __fushiMoreTile(node) {
    const slot = node.dataset.headSlot;
    const scheme = node.dataset.mineSchemeLabel;
    const label = scheme !== undefined ? scheme
        : (node.dataset.hostSlot ? node.dataset.fushiTip : '') || __fushiHeadLabel(slot) || node.dataset.fushiTip || '';
    const tile = el('button', {
        className: 'fushi-more-tile', type: 'button',
        // 点网格 = 点那颗按钮本身：选区快照、单飞、状态全在它自己的处理器里。
        onpointerdown: () => { snapshotSelection(); },
        onclick: () => { __fushiCloseMoreMenu(); node.click(); },
    });
    const glyph = node.dataset.icon || { mined: 'mined', latest: 'mined' }[node.dataset.mineGlyph] || 'add';
    const icon = el('span', { className: 'fushi-more-icon' });
    icon.innerHTML = iconSvg(glyph);
    const text = el('span', { className: 'fushi-more-label', textContent: label });
    tile.append(icon, scheme !== undefined ? text : uiText(text));
    tile.dataset.headSlot = slot;
    tile.disabled = node.disabled === true || node.classList.contains('audio-unavailable');
    tile.classList.toggle('is-on', ['favorited', 'is-on', 'duplicate', 'latest'].some((c) => node.classList.contains(c)));
    return tile;
}

// 从上到下：原句 → 前后文加减句 + 字号 → 按钮网格 → 弹窗设置。没有分组标题。
function __fushiRenderMoreMenu() {
    const state = __fushiMoreMenu;
    if (!state) return;
    const { menu, header } = state;
    const active = menu.contains(__fushiActiveElementIn(menu)) ? __fushiMoreItems(menu).indexOf(__fushiActiveElementIn(menu)) : -1;
    menu.textContent = '';
    const quote = __fushiMoreQuote(header);
    if (quote) menu.appendChild(quote);
    const step = __fushiMoreFontStep();
    const context = __fushiMoreHasContext();
    if (context || step) {
        const adjust = el('div', { className: 'fushi-more-adjust' });
        if (context) {
            const picker = buildSentenceContextPicker();
            refreshSentenceContextPicker(picker);
            adjust.appendChild(picker);
            if (fushiHasBridge('clearSentenceDraft')) adjust.appendChild(__fushiMoreClearButton());
        }
        if (step) adjust.appendChild(__fushiMoreFontStepper(step));
        menu.appendChild(adjust);
    }
    const parked = __fushiHeadParkedNodes(header.__fushiHead);
    if (parked.length) {
        const grid = el('div', { className: 'fushi-more-grid' });
        for (const node of parked) grid.appendChild(__fushiMoreTile(node));
        menu.appendChild(grid);
    }
    const chrome = __fushiHostChromeState();
    const embed = __fushiSettingsHostKind() === 'embed';
    if (embed || (chrome && chrome.settings)) {
        const settings = el('button', {
            className: 'fushi-more-settings', type: 'button',
            onclick: () => {
                __fushiCloseMoreMenu();
                const more = header.__fushiHead.more;
                if (embed) __fushiOpenSettings(more); else __fushiCallHostAction('settings', more);
            },
        });
        const chevron = el('span', { className: 'fushi-more-chevron' });
        chevron.innerHTML = iconSvg('forward');
        settings.append(uiText(el('span', { textContent: __fushiHeadLabel('settings') })), chevron);
        menu.appendChild(settings);
    }
    __fushiPlaceMoreMenu();
    if (active >= 0) __fushiFocusMoreItem(menu, __fushiMoreItems(menu)[active]);
}

function __fushiPlaceMoreMenu() {
    if (__fushiMoreMenu) __fushiTocPositionMenu(__fushiMoreMenu.menu, __fushiMoreMenu.header.__fushiHead.more, 320);
}

// 没吸顶的词条头会随正文滚动：菜单跟着自己的「⋯」走，「⋯」滚出可见区就收起。
function __fushiFollowMoreMenu() {
    const state = __fushiMoreMenu;
    if (!state) return;
    const rect = state.header.__fushiHead.more.getBoundingClientRect();
    if (Math.abs(rect.top - state.anchorTop) < 1) return;
    const scroller = __fushiPopupScroller();
    const bottom = __fushiIsDocScroller(scroller) ? window.innerHeight : scroller.getBoundingClientRect().bottom;
    if (rect.bottom <= __fushiHeadLine() || rect.top >= bottom) {
        __fushiCloseMoreMenu();
        return;
    }
    state.anchorTop = rect.top;
    __fushiPlaceMoreMenu();
}

function __fushiOpenMoreMenu(header) {
    const head = header.__fushiHead;
    __fushiCloseMoreMenu(true);
    __fushiTocCloseMenu();
    if (typeof closeAudioSourceMenu === 'function') closeAudioSourceMenu(false);
    __fushiHideButtonTip({ pinned: true });
    __fushiPrimeMoreSentence();
    const menu = el('div', { className: 'fushi-more-menu' });
    menu.setAttribute('role', 'dialog');
    menu.setAttribute('aria-label', __fushiHeadLabel('more'));
    applyAudioMenuTheme(menu);
    __fushiTocSkinOf(menu);
    menu.addEventListener('click', (e) => e.stopPropagation());
    menu.addEventListener('contextmenu', (e) => { e.preventDefault(); e.stopPropagation(); });
    menu.addEventListener('keydown', __fushiMoreMenuKeyDown);
    __fushiAudioMenuMount().appendChild(menu);
    const onDocPointerDown = (e) => {
        const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
        if (path.includes(menu) || path.includes(head.more)) return;
        __fushiCloseMoreMenu();
    };
    document.addEventListener('pointerdown', onDocPointerDown, true);
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    head.more.setAttribute('aria-expanded', 'true');
    window.addEventListener('resize', __fushiPlaceMoreMenu);
    __fushiMoreMenu = { menu, header, onDocPointerDown, anchorTop: head.more.getBoundingClientRect().top };
    __fushiRenderMoreMenu();
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => menu.classList.add('visible'));
    else menu.classList.add('visible');
    __fushiFocusMoreItem(menu, __fushiMoreItems(menu)[0]);
}

function __fushiCloseMoreMenu(instant) {
    const state = __fushiMoreMenu;
    if (!state) return;
    __fushiMoreMenu = null;
    __fushiReserveMenuRoom(0);
    window.removeEventListener('resize', __fushiPlaceMoreMenu);
    const { menu, header } = state;
    const hadFocus = menu.contains(__fushiActiveElementIn(menu));
    document.removeEventListener('pointerdown', state.onDocPointerDown, true);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    const more = header.__fushiHead.more;
    more.setAttribute('aria-expanded', 'false');
    menu.classList.remove('visible');
    const drop = () => { if (menu.parentNode) menu.parentNode.removeChild(menu); };
    if (instant || menu.classList.contains('no-motion')) drop(); else setTimeout(drop, 180);
    if (!instant && hadFocus && more.isConnected) {
        try { more.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
        __fushiHideButtonTip({ pinned: true });
    }
    if (__fushiHeadNavNode) __fushiMarkHeadNav(more);
}

function __fushiActiveElementIn(node) {
    const root = node && typeof node.getRootNode === 'function' ? node.getRootNode() : document;
    return (root && root.activeElement) || null;
}

function __fushiMoreItems(menu) {
    return Array.from(menu.querySelectorAll('button')).filter((b) => !b.disabled && !b.hidden);
}

function __fushiFocusMoreItem(menu, item) {
    if (!item) return;
    try { item.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    const box = menu.getBoundingClientRect();
    const rect = item.getBoundingClientRect();
    const scale = menu.offsetHeight ? box.height / menu.offsetHeight : 1;
    if (rect.top < box.top + 8) menu.scrollTop -= (box.top + 8 - rect.top) / scale;
    else if (rect.bottom > box.bottom - 8) menu.scrollTop += (rect.bottom - box.bottom + 8) / scale;
    if (__fushiHeadNavNode) __fushiMarkHeadNav(item);
}

// 网格里按方位走：该方向上最近的一颗。
function __fushiMoreNeighbor(menu, from, dir) {
    const items = __fushiMoreItems(menu);
    if (!from || !items.includes(from)) return items[0] || null;
    const a = from.getBoundingClientRect();
    const [ax, ay] = [a.left + a.width / 2, a.top + a.height / 2];
    let best = null;
    let score = Infinity;
    for (const item of items) {
        if (item === from) continue;
        const r = item.getBoundingClientRect();
        const dx = r.left + r.width / 2 - ax;
        const dy = r.top + r.height / 2 - ay;
        const main = { left: -dx, right: dx, up: -dy, down: dy }[dir];
        const cross = Math.abs(dir === 'left' || dir === 'right' ? dy : dx);
        const reach = dir === 'left' || dir === 'right' ? r.height / 2 : 0;
        if (main <= 4 || (reach && cross > reach)) continue;
        const s = main * 3 + cross;
        if (s < score) { score = s; best = item; }
    }
    return best;
}

function __fushiMoreMenuKeyDown(e) {
    const state = __fushiMoreMenu;
    if (!state) return;
    const dir = { ArrowLeft: 'left', ArrowRight: 'right', ArrowUp: 'up', ArrowDown: 'down' }[e.key];
    if (dir) {
        __fushiFocusMoreItem(state.menu, __fushiMoreNeighbor(state.menu, __fushiActiveElementIn(state.menu), dir));
    } else if (e.key === 'Escape' || e.key === 'Esc') {
        __fushiCloseMoreMenu();
    } else if (e.key === 'Enter' || e.key === ' ') {
        // 回车 / 空格是按钮自己的激活；只拦住弹窗的快捷键表。
        e.stopPropagation();
        return;
    } else {
        return;
    }
    e.preventDefault();
    e.stopPropagation();
}

// ---------- 宿主驱动的焦点（手柄 / 键盘光标从正文向上走到这一行）----------
// 键盘焦点在宿主那一侧，WebView 的 :focus-visible 不一定画，所以单独挂 .is-nav-focus。
var __fushiHeadNavNode = null;

function __fushiMarkHeadNav(node) {
    if (__fushiHeadNavNode && __fushiHeadNavNode.classList) __fushiHeadNavNode.classList.remove('is-nav-focus');
    __fushiHeadNavNode = node || null;
    if (node) node.classList.add('is-nav-focus');
}

function __fushiHeadNavItems() {
    const container = __fushiContainer();
    const header = container && container.querySelector('.entry-header.is-active');
    if (!header || !header.__fushiHead) return [];
    const overflow = header.__fushiHead.overflow;
    return Array.from(header.querySelectorAll('button')).concat(overflow && overflow.isConnected
        ? Array.from(overflow.querySelectorAll('button')) : []).filter((b) => !b.disabled &&
        (b.classList.contains('head-control') || __fushiHeadSlotAvailable(b)) &&
        !b.classList.contains('is-in-more') && !b.classList.contains('is-parked') &&
        !b.classList.contains('is-unavailable') && !b.closest('.entry-header-meta'));
}

// 返回 'head'（焦点仍在这一行或菜单里）/ 'content'（该回正文）/ 'blocked'（没有可停的按钮）。
window.fushiPopupHeadNav = function (command) {
    const menu = __fushiMoreMenu && __fushiMoreMenu.menu;
    if (command === 'exit') {
        __fushiCloseMoreMenu();
        __fushiMarkHeadNav(null);
        return 'content';
    }
    if (command === 'enter') {
        const items = __fushiHeadNavItems();
        const mine = items.find((b) => b.dataset.headSlot === 'mine');
        if (!items.length) return 'blocked';
        __fushiMarkHeadNav(mine || items[0]);
        return 'head';
    }
    if (menu) {
        if (command === 'back') { __fushiCloseMoreMenu(); return 'head'; }
        const at = menu.contains(__fushiHeadNavNode) ? __fushiHeadNavNode : null;
        if (command === 'activate') {
            if (at) at.click();
            return 'head';
        }
        const next = __fushiMoreNeighbor(menu, at, command);
        if (next) { __fushiHeadNavNode = __fushiHeadNavNode || next; __fushiFocusMoreItem(menu, next); }
        else if (command === 'up') __fushiCloseMoreMenu();
        return 'head';
    }
    if (command === 'down' || command === 'back') {
        __fushiMarkHeadNav(null);
        return 'content';
    }
    const items = __fushiHeadNavItems();
    if (!items.length) return 'blocked';
    const index = Math.max(0, items.indexOf(__fushiHeadNavNode));
    if (command === 'activate') {
        items[index].click();
        if (__fushiMoreMenu) __fushiMarkHeadNav(__fushiMoreItems(__fushiMoreMenu.menu)[0]);
        return 'head';
    }
    if (command === 'left' || command === 'right') {
        __fushiMarkHeadNav(items[Math.max(0, Math.min(items.length - 1, index + (command === 'right' ? 1 : -1)))]);
    }
    return 'head';
};

// 测试取菜单节点（扩展里它挂在独立的 shadow 宿主，页面查不到）。
window.__fushiEntryHeadDebug = { menu: () => (__fushiMoreMenu ? __fushiMoreMenu.menu : null), layout: () => __fushiLayoutEntryHeads(__fushiEntryHeads()) };
// ===== 长按 / 右键「＋」的菜单（查词弹窗重设计第二批）=====
// 还没制过卡时，长按 / 右键 / 菜单键打开它，三段都是「换个方式制这一张」：
//   · 牌组：把这张卡制到点的那个牌组，只管这一张，不改平时用的牌组（切换牌组是「⋯」里的另一颗）；
//   · 制卡方案：等于点那颗「+名字」按钮，它收在「⋯」里也能从这里点到；
//   · 高级制卡。
// 宿主给不出的段不出现，三段都没有就不拦原生菜单。制过卡（✓）时这个手势仍是覆写 / 新增 / 查看，
// 见 bindMinedCardManageTriggers。
var __fushiMiningDecks = null; // { decks: [名字], current: 名字 }；上次问到的，开菜单先用它再刷新
var __fushiMiningDecksPending = null;

function __fushiRefreshMiningDecks() {
    if (!fushiHasBridge('miningDecks')) return Promise.resolve();
    if (!__fushiMiningDecksPending) {
        __fushiMiningDecksPending = Promise.resolve(__fushiPopupBridge.callHandler('miningDecks')).then((reply) => {
            const decks = reply && Array.isArray(reply.decks) ? reply.decks.filter((d) => typeof d === 'string' && d) : [];
            __fushiMiningDecks = { decks, current: reply && typeof reply.current === 'string' ? reply.current : '' };
        }, (e) => {
            window.__fushiReportCaughtError('miningDecks', e);
        }).finally(() => { __fushiMiningDecksPending = null; });
    }
    return __fushiMiningDecksPending;
}

function __fushiMineMenuSchemes(button) {
    const entry = button.closest('.entry');
    return entry ? Array.from(entry.querySelectorAll('.mine-scheme-button'))
        .filter((b) => !b.classList.contains('fushi-user-hidden')) : [];
}

// 此刻有没有东西可列。牌组没问过（null）时按有算：问回来是空的，下一次就不再拦。
function __fushiMineMenuAvailable(button) {
    if (button.dataset.mining === '1' || button.dataset.queued === '1') return false;
    const decks = fushiHasBridge('miningDecks') && (!__fushiMiningDecks || __fushiMiningDecks.decks.length > 0);
    return decks || typeof button.__fushiOpenAdvanced === 'function' || __fushiMineMenuSchemes(button).length > 0;
}

// 宿主自己的右键菜单按这个标记让位（dictionary_popup_webview 的 kPopupOwnedContextMenuSelector）。
function __fushiMarkMineMenu(button) {
    button.dataset.mineMenu = __fushiMineMenuAvailable(button) ? '1' : '';
}

function __fushiMineMenuIsOpen(button) {
    return !!(__fushiTocMenu && __fushiTocMenu.kind === 'mine' && __fushiTocMenu.anchor === button);
}

async function __fushiOpenMineMenu(button) {
    const stale = !!__fushiMiningDecks;
    const fresh = __fushiRefreshMiningDecks();
    if (!stale) await fresh;
    if (!button.isConnected) return;
    const known = __fushiMiningDecks || { decks: [], current: '' };
    const pick = (action) => () => { __fushiTocCloseMenu(); action(); };
    const entry = button.closest('.entry');
    const index = entry ? Array.from(entry.parentNode.querySelectorAll(':scope > .entry')).indexOf(entry) : 0;
    const decks = known.decks.map((name) => ({
        kind: 'item', label: name, current: name === known.current,
        onActivate: pick(() => window.fushiPopupMineEntryByIndex(index, { deck: name })),
    }));
    const others = __fushiMineMenuSchemes(button).map((node) => ({
        kind: 'action', icon: node.dataset.mined === '1' ? 'mined' : 'add', label: node.dataset.mineSchemeLabel || '',
        onActivate: pick(() => node.click()),
    }));
    if (typeof button.__fushiOpenAdvanced === 'function') {
        others.push({
            kind: 'action', icon: 'tune', label: __fushiHeadLabel('advanced'),
            onActivate: pick(button.__fushiOpenAdvanced),
        });
    }
    for (const b of (window.__fushiRoot || document).querySelectorAll('.mine-button')) __fushiMarkMineMenu(b);
    if (!decks.length && !others.length) return;
    // 牌组可能很多，自己滚；方案与高级制卡固定在下面，一眼看得到。
    __fushiTocOpenMenu(button, {
        kind: 'mine',
        title: decks.length ? __fushiHeadLabel('mineTo') : '',
        ariaLabel: __fushiHeadLabel('mineTo'),
        rows: decks.length ? decks : others,
        footer: decks.length ? others : null,
    });
}
// ===== 弹窗里的「弹窗设置」面板（查词弹窗重设计第二批）=====
// 应用外查词窗和浏览器扩展画不到窗口外面，面板就在弹窗里整页打开；应用内弹窗的面板由 Flutter 画，
// 这里只剩写值的出口（拖侧边把手存位置）。
//
// 每一行是什么控件、叫什么、能选什么、现在是多少，全由宿主从设置页那一份读出来给（popupSettings
// 桥，契约见 lookup_popup_settings_port.dart），这里不认识任何一项设置，也不另存。写完宿主回一份
// 新的面板，弹窗按新设置重画。
//
// 面板开着时词条仍在底下（藏起来、不销毁）：关掉就回到原来的词、原来的滚动位置。
// { node, data, page, scrollTop, anchor, pending, holds, reply, refused }：
//   data    画着的面板。控件一动就先改这里，连着点第二下从新值算起；
//   pending 还没回来的写入；holds 正按着的滑杆 / 正拖着的按钮和圆点。两样都没有了才按宿主最后
//           一次的回包整块重画——中途重画会退回旧值，或者把手底下的控件换掉。
var __fushiSettings = null;
var __fushiSettingsWrites = Promise.resolve();

// 'embed' = 面板由这里画；'app' = 只接写值；其它 = 这个宿主改不了设置。
function __fushiSettingsHostKind() {
    return fushiHasBridge('popupSettings') ? window.__fushiPopupSettingsHost || '' : '';
}

// 在这个节点上起手的拖动归它自己：不传给「顶部下拉 / 横滑关弹窗」（popup_swipe_close_script.dart 在
// window 上听）。
function __fushiOwnDrags(node) {
    for (const type of ['pointerdown', 'touchstart']) {
        node.addEventListener(type, (e) => e.stopPropagation(), { passive: true });
    }
}

function __fushiSettingsIsOpen() {
    return !!__fushiSettings;
}

// 预览要的「屏幕」：扩展是网页视口，应用外查词窗是显示器工作区（弹窗自己的视口只有弹窗那么大）。
function __fushiSettingsScreen() {
    const embeddedInPage = !!window.__fushiRoot;
    const s = window.screen || {};
    return embeddedInPage
        ? { width: window.innerWidth, height: window.innerHeight }
        : { width: s.availWidth || window.innerWidth, height: s.availHeight || window.innerHeight };
}

function __fushiAskSettings(request) {
    // scale：扩展弹窗整个按 CSS zoom 放大，偏好里的一个像素画出来是 scale 个；应用外查词窗的比例
    // 宿主自己知道。
    return Promise.resolve(__fushiPopupBridge.callHandler('popupSettings',
        Object.assign({ screen: __fushiSettingsScreen() },
            window.__fushiRoot ? { scale: __fushiPopupContentZoom() } : null, request)));
}

// 改一项。按先后顺序写，回来的面板总是最后一次写入之后的样子。
function __fushiWritePopupSetting(id, value) {
    const state = __fushiSettings;
    if (state) state.pending++;
    __fushiSettingsWrites = __fushiSettingsWrites
        .then(() => __fushiAskSettings({ op: 'write', id, value }))
        .catch((e) => {
            window.__fushiReportCaughtError('popupSettings', e);
            return null;
        })
        .then((reply) => {
            if (!state || __fushiSettings !== state) return undefined;
            state.pending--;
            if (reply && reply.pages) state.reply = reply;
            else state.refused = true;
            return __fushiSettleSettings();
        });
    return __fushiSettingsWrites;
}

// 写入都回来了、手也松开了：按宿主最后说的样子重画。有写不进去的（宿主回 null）先重读一份，
// 控件回到真正生效的值。
async function __fushiSettleSettings() {
    const state = __fushiSettings;
    const idle = () => __fushiSettings === state && !state.pending && !state.holds;
    if (!state || !idle() || !(state.reply || state.refused)) return;
    if (state.refused) {
        state.refused = false;
        const fresh = await __fushiAskSettings({ op: 'read' }).catch((e) => {
            window.__fushiReportCaughtError('popupSettings', e);
            return null;
        });
        if (fresh && fresh.pages) state.reply = fresh;
        if (!idle() || !state.reply) return;
    }
    state.data = state.reply;
    state.reply = null;
    __fushiRenderSettings();
}

// 手按在控件上的这段时间不重画；返回松手。
function __fushiHoldSettings() {
    const state = __fushiSettings;
    let held = true;
    state.holds++;
    return () => {
        if (!held) return;
        held = false;
        state.holds--;
        void __fushiSettleSettings();
    };
}

// 宿主改过设置之后调（三个宿主同一条路）：[contentChanged] = 词条本身要换样子（按钮、折叠、词频……），
// 当前查词原样重画；否则只重排列数和跳转按钮。
window.fushiSettingsChanged = function (contentChanged) {
    if (!contentChanged) {
        window.fushiRelayoutDictionaries();
        __fushiNavUpdate();
    } else {
        __fushiRerenderKeepingView();
    }
    // 缩小图照弹窗此刻的列数、跳转条画；还有写入没回来的由 __fushiSettleSettings 一起画。
    if (__fushiSettings && !__fushiSettings.pending && !__fushiSettings.holds) __fushiRenderSettings();
};

// ---------- 开关 ----------
async function __fushiOpenSettings(anchor) {
    if (__fushiSettings) return;
    let data = null;
    try {
        data = await __fushiAskSettings({ op: 'read' });
    } catch (e) {
        window.__fushiReportCaughtError('popupSettings', e);
    }
    const container = __fushiContainer();
    if (__fushiSettings || !data || !Array.isArray(data.pages) || !container) return;
    const node = el('div', { className: 'fushi-settings' });
    node.setAttribute('role', 'dialog');
    node.setAttribute('aria-label', data.title);
    applyAudioMenuTheme(node);
    __fushiTocSkinOf(node);
    node.addEventListener('click', (e) => e.stopPropagation());
    __fushiOwnDrags(node);
    node.addEventListener('keydown', (e) => {
        if (e.key !== 'Escape') return;
        e.preventDefault();
        e.stopPropagation();
        __fushiCloseSettings();
    });
    const scroller = __fushiPopupScroller();
    __fushiSettings = { node, data, page: 'buttons',
        scrollTop: window.__fushiPendingScrollTop || scroller.scrollTop, anchor,
        pending: 0, holds: 0, reply: null, refused: false };
    window.__fushiPendingScrollTop = 0;
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    container.parentNode.insertBefore(node, container);
    container.classList.add('fushi-settings-open');
    __fushiRenderSettings();
    scroller.scrollTop = 0;
    __fushiNavUpdate();
    const first = node.querySelector('button');
    if (first) first.focus({ preventScroll: true });
}

function __fushiCloseSettings() {
    const state = __fushiSettings;
    if (!state) return;
    __fushiSettings = null;
    __fushiTocCloseMenu();
    __fushiReserveMenuRoom(0);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    if (state.node.parentNode) state.node.parentNode.removeChild(state.node);
    const container = __fushiContainer();
    if (container) container.classList.remove('fushi-settings-open');
    window.fushiRelayoutDictionaries();
    __fushiNavUpdate();
    __fushiPopupScroller().scrollTop = state.scrollTop;
    // 改完设置的词条还没全画出来，此刻可能不够高：画够了再回到这里。
    if (window._renderInProgress) window.__fushiPendingScrollTop = state.scrollTop;
    if (state.anchor && state.anchor.isConnected) {
        try { state.anchor.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
        __fushiHideButtonTip({ pinned: true });
    }
}
window.__fushiCloseSettings = __fushiCloseSettings;

// ---------- 画面板 ----------
function __fushiSettingsText(tag, className, text) {
    return uiText(el(tag, { className, textContent: text || '' }));
}

function __fushiSettingsIconButton(icon, label, onclick) {
    const button = el('button', { className: 'inline-action-button', type: 'button', onclick });
    setButtonIcon(button, icon);
    button.setAttribute('aria-label', label);
    return button;
}

function __fushiRenderSettings() {
    const { node, data } = __fushiSettings;
    const page = data.pages.find((p) => p.id === __fushiSettings.page) || data.pages[0];
    const active = __fushiActiveElementIn(node);
    const focusKey = active && node.contains(active) ? active.dataset.focusKey : '';
    node.textContent = '';

    const head = el('div', { className: 'fushi-settings-head' });
    const back = __fushiSettingsIconButton('back', __fushiHeadLabel('back'), __fushiCloseSettings);
    back.dataset.focusKey = 'back';
    head.append(back, __fushiSettingsText('span', 'fushi-settings-title', data.title));
    node.appendChild(head);

    const tabs = el('div', { className: 'fushi-settings-seg fushi-settings-tabs' });
    tabs.setAttribute('role', 'tablist');
    for (const p of data.pages) {
        const tab = __fushiSettingsText('button', 'fushi-settings-opt', p.label);
        tab.type = 'button';
        tab.setAttribute('role', 'tab');
        tab.setAttribute('aria-selected', p === page ? 'true' : 'false');
        tab.dataset.focusKey = 'tab-' + p.id;
        tab.addEventListener('click', () => {
            __fushiSettings.page = p.id;
            __fushiRenderSettings();
            __fushiPopupScroller().scrollTop = 0;
        });
        tabs.appendChild(tab);
    }
    __fushiSettingsArrowKeys(tabs);
    node.appendChild(tabs);

    // 缩小图只在调大小的那一页出现，不在每一页常驻。
    if (page.items.some((item) => item.id === data.size.widthId)) node.appendChild(__fushiSettingsPreview(data));
    if (page.zones) node.appendChild(__fushiSettingsZones(page.zones));
    for (const item of page.items) node.appendChild(__fushiSettingsRow(item));

    const all = el('button', { className: 'fushi-more-settings', type: 'button' });
    const chevron = el('span', { className: 'fushi-more-chevron' });
    chevron.innerHTML = iconSvg('forward');
    all.append(__fushiSettingsText('span', '', data.all), chevron);
    all.dataset.focusKey = 'all';
    all.addEventListener('click', () => { __fushiAskSettings({ op: 'all' }); });
    node.appendChild(all);

    if (focusKey) {
        const again = Array.from(node.querySelectorAll('[data-focus-key]')).find((n) => n.dataset.focusKey === focusKey);
        if (again) again.focus({ preventScroll: true });
    }
    __fushiSettingsFit();
}

// 短释义的弹窗很矮：和菜单一样，垫高内容让宿主把弹窗长高（面板开着期间的底线见
// __fushiReserveMenuRoom）。
function __fushiSettingsFit() {
    __fushiReserveMenuRoom(__fushiSettingsRoom());
}

function __fushiSettingsRoom() {
    return __fushiSettings ? __fushiSettings.node.offsetHeight : 0;
}

// 单选组：左右键换选项（与设置页的分段控件一致）。
function __fushiSettingsArrowKeys(group) {
    group.addEventListener('keydown', (e) => {
        const step = { ArrowLeft: -1, ArrowUp: -1, ArrowRight: 1, ArrowDown: 1 }[e.key];
        if (!step) return;
        const options = Array.from(group.querySelectorAll('button'));
        const next = options[options.indexOf(__fushiActiveElementIn(group)) + step];
        e.preventDefault();
        e.stopPropagation();
        if (next) { next.focus({ preventScroll: true }); next.click(); }
    });
}

function __fushiSettingsRow(item) {
    const row = el('div', { className: 'fushi-settings-row' });
    row.dataset.settingId = item.id;
    const text = el('div', { className: 'fushi-settings-label' });
    text.appendChild(__fushiSettingsText('span', '', item.title));
    if (item.hint) text.appendChild(__fushiSettingsText('span', 'fushi-settings-hint', item.hint));
    row.appendChild(text);
    const build = {
        switch: __fushiSettingsSwitch, choice: __fushiSettingsChoice,
        slider: __fushiSettingsSlider, stepper: __fushiSettingsStepper,
    }[item.type];
    row.classList.add('is-' + item.type);
    row.append(...build(item, text));
    return row;
}

function __fushiSettingsSwitch(item) {
    const button = el('button', { className: 'fushi-settings-switch', type: 'button' });
    button.setAttribute('role', 'switch');
    button.setAttribute('aria-checked', item.value ? 'true' : 'false');
    button.setAttribute('aria-label', item.title);
    button.dataset.focusKey = item.id;
    button.addEventListener('click', () => {
        const next = button.getAttribute('aria-checked') !== 'true';
        button.setAttribute('aria-checked', next ? 'true' : 'false');
        item.value = next;
        __fushiWritePopupSetting(item.id, next);
    });
    return [button];
}

function __fushiSettingsChoice(item) {
    const group = el('div', { className: 'fushi-settings-seg' });
    group.setAttribute('role', 'radiogroup');
    group.setAttribute('aria-label', item.title);
    for (const option of item.options) {
        const button = __fushiSettingsText('button', 'fushi-settings-opt', option.label);
        button.type = 'button';
        button.setAttribute('role', 'radio');
        button.setAttribute('aria-checked', option.value === item.value ? 'true' : 'false');
        button.dataset.focusKey = item.id + '=' + option.value;
        button.addEventListener('click', () => {
            for (const other of group.children) other.setAttribute('aria-checked', other === button ? 'true' : 'false');
            item.value = option.value;
            __fushiWritePopupSetting(item.id, option.value);
        });
        group.appendChild(button);
    }
    __fushiSettingsArrowKeys(group);
    return [group];
}

function __fushiSettingsSlider(item, text) {
    const range = el('input', { type: 'range', className: 'fushi-settings-range' });
    range.min = String(item.min);
    range.max = String(item.max);
    range.step = String(item.step);
    range.value = String(item.value);
    range.setAttribute('aria-label', item.title);
    range.dataset.focusKey = item.id;
    const readout = el('span', { className: 'fushi-settings-value' });
    const show = () => {
        const label = item.labels[Math.round((Number(range.value) - item.min) / item.step)] || range.value;
        readout.textContent = label;
        range.setAttribute('aria-valuetext', label);
        const span = item.max - item.min;
        range.style.setProperty('--fill', (span > 0 ? (Number(range.value) - item.min) / span * 100 : 0) + '%');
    };
    range.addEventListener('input', show);
    // 松手才写：拖动途中每一格都重画弹窗没有意义。
    let release = null;
    let pointerId = null;
    let pressed = null;
    const letGo = () => {
        window.removeEventListener('pointerup', up, true);
        window.removeEventListener('pointercancel', up, true);
        if (release) release();
        release = null;
        pointerId = null;
    };
    range.addEventListener('change', () => {
        item.value = Number(range.value);
        __fushiWritePopupSetting(item.id, item.value);
        letGo();
    });
    // change 排在 pointerup 之后：滑块动过就等它来放手，没动过不会有 change。与按下那一刻的滑块比，
    // 不与 item.value 比：真值可以不在档位上（拖把手 / 拖圆点写任意整数），滑块画的是吸附后的那一档。
    const up = (event) => {
        if (event.pointerId !== pointerId) return;
        // 手势被系统取消时可能没有 change，撤销未提交的拖动并释放面板刷新。
        if (event.type === 'pointercancel') {
            range.value = String(item.value);
            show();
            letGo();
        } else if (range.value === pressed) {
            letGo();
        }
    };
    range.addEventListener('pointerdown', (event) => {
        if (release) return;
        pointerId = event.pointerId;
        pressed = range.value;
        release = __fushiHoldSettings();
        window.addEventListener('pointerup', up, true);
        window.addEventListener('pointercancel', up, true);
    });
    show();
    text.classList.add('has-value');
    text.insertBefore(readout, text.children[1] || null);
    return [range];
}

function __fushiSettingsStepper(item) {
    const box = el('div', { className: 'fushi-settings-stepper' });
    const step = (dir) => () => {
        let next = Number(item.value) + dir;
        if (item.min !== undefined) next = Math.max(Math.max(1, item.min), next);
        if (item.max !== undefined) next = Math.min(item.max, next);
        item.value = next;
        show();
        __fushiWritePopupSetting(item.id, next);
    };
    const less = __fushiSettingsIconButton('remove', item.title + ' −', step(-1));
    const more = __fushiSettingsIconButton('add', item.title + ' +', step(1));
    less.dataset.focusKey = item.id + '-';
    more.dataset.focusKey = item.id + '+';
    const readout = el('span', { className: 'fushi-settings-value' });
    const show = () => {
        readout.textContent = String(Math.round(Number(item.value) * 100) / 100) + (item.suffix ? ' ' + item.suffix : '');
    };
    show();
    box.append(less, readout, more);
    return [box];
}

// ---------- 按钮三区 ----------
// 拖动换档 / 排序；键盘左右排序、上下换档；点一下弹出菜单选档。
function __fushiSettingsZones(zones) {
    const box = el('div', { className: 'fushi-settings-zones' });
    for (const zone of zones) {
        const node = el('div', { className: 'fushi-settings-zone' });
        node.dataset.tier = zone.tier;
        node.appendChild(__fushiSettingsText('div', 'fushi-settings-zone-name', zone.label));
        const chips = el('div', { className: 'fushi-settings-chips' });
        for (const button of zone.buttons) chips.appendChild(__fushiSettingsChip(button, zone, zones));
        node.appendChild(chips);
        box.appendChild(node);
    }
    return box;
}

function __fushiPlaceHeadButton(slot, tier, before) {
    const { zones } = __fushiSettings.data.pages.find((p) => p.zones);
    const from = zones.find((z) => z.buttons.some((b) => b.slot === slot));
    const [button] = from.buttons.splice(from.buttons.findIndex((b) => b.slot === slot), 1);
    const to = zones.find((z) => z.tier === tier).buttons;
    const at = before ? to.findIndex((b) => b.slot === before) : -1;
    to.splice(at < 0 ? to.length : at, 0, button);
    __fushiRenderSettings();
    __fushiWritePopupSetting('card_creation.popup_buttons.list', { slot, tier, before: before || null });
}

function __fushiSettingsChip(button, zone, zones) {
    const chip = __fushiSettingsText('button', 'fushi-settings-chip', button.label);
    chip.type = 'button';
    chip.dataset.slot = button.slot;
    chip.dataset.focusKey = 'chip-' + button.slot;
    const slots = zone.buttons.map((b) => b.slot);
    const at = slots.indexOf(button.slot);
    const shift = (step) => {
        if (at + step < 0 || at + step >= slots.length) return;
        __fushiPlaceHeadButton(button.slot, zone.tier, step < 0 ? slots[at - 1] : slots[at + 2]);
    };
    const tiers = zones.filter((z) => z.tier === zone.tier || button.tiers.includes(z.tier));
    chip.addEventListener('keydown', (e) => {
        const sideways = { ArrowLeft: -1, ArrowRight: 1 }[e.key];
        const updown = { ArrowUp: -1, ArrowDown: 1 }[e.key];
        if (!sideways && !updown) return;
        e.preventDefault();
        e.stopPropagation();
        if (sideways) { shift(sideways); return; }
        const target = tiers[tiers.indexOf(zone) + updown];
        if (target) __fushiPlaceHeadButton(button.slot, target.tier, null);
    });
    chip.addEventListener('click', () => {
        if (chip.dataset.dragged === '1') { chip.dataset.dragged = ''; return; }
        __fushiTocOpenMenu(chip, {
            kind: 'headTier',
            ariaLabel: button.label,
            rows: tiers.map((z) => ({
                kind: 'item', label: z.label, current: z.tier === zone.tier,
                onActivate: () => {
                    __fushiTocCloseMenu();
                    if (z.tier !== zone.tier) __fushiPlaceHeadButton(button.slot, z.tier, null);
                },
            })),
        });
    });
    chip.addEventListener('pointerdown', (e) => __fushiSettingsDragChip(e, chip, tiers.map((z) => z.tier)));
    return chip;
}

function __fushiSettingsDragChip(e, chip, tiers) {
    if (e.button > 0) return;
    const { clientX, clientY, pointerId } = e;
    const node = __fushiSettings.node;
    let target = null;
    const release = __fushiHoldSettings();
    const mark = el('span', { className: 'fushi-settings-drop' });
    const move = (ev) => {
        if (ev.pointerId !== pointerId) return;
        const dx = ev.clientX - clientX;
        const dy = ev.clientY - clientY;
        if (chip.dataset.dragged !== '1') {
            if (Math.hypot(dx, dy) < NAV_DRAG_SLOP) return;
            chip.dataset.dragged = '1';
            chip.classList.add('is-dragging');
        }
        ev.preventDefault();
        const zoom = __fushiPopupContentZoom();
        chip.style.transform = `translate(${dx / zoom}px, ${dy / zoom}px)`;
        target = __fushiSettingsDropTarget(node, chip, tiers, ev.clientX, ev.clientY);
        if (target) target.chips.insertBefore(mark, target.before);
        else mark.remove();
    };
    const end = (ev) => {
        if (ev.pointerId !== pointerId) return;
        window.removeEventListener('pointermove', move, true);
        window.removeEventListener('pointerup', end, true);
        window.removeEventListener('pointercancel', end, true);
        chip.classList.remove('is-dragging');
        chip.style.transform = '';
        mark.remove();
        if (chip.dataset.dragged === '1') {
            // 紧随其后的 click 不算点按；它没来（松手在别处）也别把下一次点按吃掉。
            setTimeout(() => { chip.dataset.dragged = ''; }, 0);
            if (ev.type === 'pointerup' && target) {
                __fushiPlaceHeadButton(chip.dataset.slot, target.tier, target.before ? target.before.dataset.slot : null);
            }
        }
        release();
    };
    window.addEventListener('pointermove', move, true);
    window.addEventListener('pointerup', end, true);
    window.addEventListener('pointercancel', end, true);
}

// 指针落在哪一档、插在哪颗前面。那一档不收这颗（固定显示的按钮等）时没有落点。
function __fushiSettingsDropTarget(node, chip, tiers, x, y) {
    for (const zone of node.querySelectorAll('.fushi-settings-zone')) {
        const r = zone.getBoundingClientRect();
        if (y < r.top || y > r.bottom) continue;
        if (!tiers.includes(zone.dataset.tier)) return null;
        const chips = zone.querySelector('.fushi-settings-chips');
        const others = Array.from(chips.querySelectorAll('.fushi-settings-chip')).filter((c) => c !== chip);
        const before = others.find((c) => {
            const b = c.getBoundingClientRect();
            return y < b.bottom && (y < b.top || x < b.left + b.width / 2);
        }) || null;
        return { tier: zone.dataset.tier, chips, before };
    }
    return null;
}

// ---------- 缩小图 ----------
// 屏幕、被查的词、弹窗落点全由宿主按真弹窗同一套几何算好，这里只按比例画；右下角圆点拖着改最大宽高。
function __fushiSettingsPreview(data) {
    const wrap = el('div', { className: 'fushi-settings-preview' });
    const frame = el('div', { className: 'fushi-settings-screen' });
    const word = el('div', { className: 'fushi-settings-word' });
    const popup = el('div', { className: 'fushi-settings-mini' });
    const caption = __fushiSettingsText('div', 'fushi-settings-hint', '');
    __fushiSettingsMiniPopup(popup);
    const grip = el('button', { className: 'fushi-settings-grip', type: 'button' });
    grip.setAttribute('aria-hidden', 'true');
    grip.tabIndex = -1; // 键盘用「大小」页的两条滑杆
    popup.appendChild(grip);
    frame.append(word, popup);
    wrap.append(frame, caption);
    let scale = 1;
    const place = (p) => {
        scale = Math.min(280 / p.screen.width, 150 / p.screen.height);
        const put = (n, box) => {
            n.style.left = box.left * scale + 'px';
            n.style.top = box.top * scale + 'px';
            n.style.width = box.width * scale + 'px';
            n.style.height = box.height * scale + 'px';
        };
        frame.style.width = p.screen.width * scale + 'px';
        frame.style.height = p.screen.height * scale + 'px';
        put(word, p.word);
        put(popup, p.popup);
        // 弹窗缩窄到放不下那么多列时，真弹窗会减列，图里也跟着减。
        const fits = Math.max(1, Math.floor(p.popup.width / __fushiPopupContentZoom() / __fushiDictColumnFloor()));
        popup.querySelectorAll('.fushi-settings-mini-body > span').forEach((column, i) => {
            column.style.display = i < fits ? '' : 'none';
        });
        caption.textContent = p.caption;
    };
    place(data.preview);
    grip.addEventListener('pointerdown', (e) => __fushiSettingsDragSize(e, data, () => scale, place));
    return wrap;
}

// 拖出来的大小按画出来的像素交给宿主：换成设置里的数、夹到设置行的上下限、量落点都在宿主那边，和真
// 弹窗同一套。只动真正拖过的那一维——上限可能比屏幕还大，只上下拖时不能顺手把宽度改成此刻画出来的宽。
function __fushiSettingsDragSize(e, data, scaleOf, place) {
    if (e.button > 0) return;
    e.preventDefault();
    const start = data.preview;
    const zoom = __fushiPopupContentZoom();
    const release = __fushiHoldSettings();
    const want = {};
    let wide = false;
    let tall = false;
    let shown = start;
    let asking = null;
    let asked = '';
    const ask = async () => {
        while (JSON.stringify(want) !== asked) {
            asked = JSON.stringify(want);
            const reply = await __fushiAskSettings(Object.assign({ op: 'preview' }, want));
            if (reply && reply.preview) {
                shown = reply.preview;
                place(shown);
            }
        }
        asking = null;
    };
    const move = (ev) => {
        const dx = ev.clientX - e.clientX;
        const dy = ev.clientY - e.clientY;
        wide = wide || Math.abs(dx) >= NAV_DRAG_SLOP;
        tall = tall || Math.abs(dy) >= NAV_DRAG_SLOP;
        const k = scaleOf() * zoom;
        // 从画出来的大小起拖：拖动要立刻看得到变化。
        if (wide) want.width = start.popup.width + dx / k;
        if (tall) want.height = start.popup.height + dy / k;
        if ((wide || tall) && !asking) asking = ask();
    };
    const end = async (ev) => {
        window.removeEventListener('pointermove', move, true);
        window.removeEventListener('pointerup', end, true);
        window.removeEventListener('pointercancel', end, true);
        try {
            await asking;
            if (ev.type !== 'pointerup') { place(start); return; }
            if (wide) __fushiWritePopupSetting(data.size.widthId, shown.maxWidth);
            if (tall) __fushiWritePopupSetting(data.size.heightId, shown.maxHeight);
        } catch (err) {
            window.__fushiReportCaughtError('popupSettings', err);
            place(start);
        } finally {
            release();
        }
    };
    window.addEventListener('pointermove', move, true);
    window.addEventListener('pointerup', end, true);
    window.addEventListener('pointercancel', end, true);
}

// 词头行、常驻按钮、列数、外侧的跳转条都照弹窗此刻的设置画。
function __fushiSettingsMiniPopup(popup) {
    const head = el('div', { className: 'fushi-settings-mini-head' });
    head.appendChild(el('i', { className: 'is-word' }));
    const pinned = __fushiSettings.data.pages[0].zones.find((z) => z.tier === 'pinned');
    const count = Math.min(5, pinned ? pinned.buttons.length : 0);
    for (let i = 0; i < count; i++) head.appendChild(el('i', { className: 'is-button' }));
    popup.appendChild(head);
    const columns = Math.max(1, Math.min(4, parseInt(
        getComputedStyle(document.documentElement).getPropertyValue('--dict-columns'), 10) || 1));
    const body = el('div', { className: 'fushi-settings-mini-body' });
    for (let c = 0; c < columns; c++) {
        const column = el('span');
        for (let i = 0; i < 4; i++) column.appendChild(el('i'));
        body.appendChild(column);
    }
    popup.appendChild(body);
    if (window.popupNavButtons === true) {
        const nav = el('span', { className: 'fushi-settings-mini-nav' });
        if (window.popupNavTabs === true) nav.classList.add('is-tabs');
        if (window.popupNavLeft === true) nav.classList.add('is-left');
        for (let i = 0; i < (window.popupNavTabs === true ? 5 : 1); i++) nav.appendChild(el('b'));
        nav.style.top = 21 + __fushiNavRatio() * 58 + '%';
        popup.appendChild(nav);
    }
}
// =====================================================================
// 查词弹窗目录 + 内容内搜索（设计稿 fushi/build/popup_index_design，参照物书堂「目录下拉 +
// 内容を検索」）。词典正文的排版一个字不改，只在外面加导航：
//   · 每本词典的标题行（summary.dict-label）粘顶，右侧是「这本词典现在滚到哪」的位置条，
//     点它打开这一本的目录；
//   · 总目录（词条头 ☰ / 宿主顶栏按钮 / 键 T）列出全部词条 × 词典，展开看子目录；
//   · 内容内搜索（Ctrl+F / 目录里的入口）：n / m 计数、上一处 / 下一处、「全部 / 只看命中」、
//     三档范围（整个弹窗 / 某词条 / 某词条某词典）；
//
// 目录从哪来（按顺序，前者没结果才用后者，菜单里标出来源）：
//   ① 结构化词条（Yomitan）的 definitionTags 词性；
//   ② 词典正文自带的锚点：内部链接（#id / entry://#id）指向的 id / name；
//   ③ 排版推测：成串「编号 + 加粗 / 彩色短标签」、独立成行的小标题、方括号 / 全大写标签。
// 推不出来就只有词典名这一级，绝不硬造；判据里没有任何按词典名分支的代码。
//
// 「和原句有关」（黄点）只用确定性规则：变形链的英文原文说明（sourceDescription，宿主随
// deinflectionTrace 下发）给出原形的词性，与目录节点的词性比对；原句与正文加粗短语做子串
// 比对（词头那一段同时认 matched 的屈折形）。不涉及 AI、分词器、词形表。
//
// 性能：目录在首屏渲染完成（_firePopupRendered 非 stillRendering）之后空闲时一本一本地建，
// 滚动只在 rAF 里读几何；长释义切块（content-visibility）不影响结构扫描（样式照算、不排版）。
// =====================================================================

const FUSHI_TOC_LABEL_MAX = 42;
const FUSHI_TOC_MAX_NODES = 400;
const FUSHI_TOC_MAX_BLOCK_SCAN = 6000;
const FUSHI_TOC_SKIP_TAGS = new Set(['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT', 'RT', 'RP', 'IFRAME', 'SVG', 'svg', 'IMG', 'AUDIO', 'VIDEO', 'CANVAS', 'BUTTON', 'INPUT', 'SELECT', 'TEXTAREA']);
const FUSHI_TOC_SKIP_CLASSES = ['ruby-rt', 'ruby-reserve', 'dict-script-sandbox', 'fushi-find-fold'];
// 没有计算样式可读时（node 单测的假 DOM）按标签判块级。
const FUSHI_TOC_BLOCK_TAGS = new Set(['DIV', 'P', 'LI', 'UL', 'OL', 'DL', 'DT', 'DD', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6',
    'SECTION', 'ARTICLE', 'BLOCKQUOTE', 'TABLE', 'TBODY', 'THEAD', 'TR', 'HEADER', 'FOOTER', 'ASIDE', 'NAV', 'DETAILS', 'SUMMARY', 'HR', 'PRE', 'FIGURE']);
const FUSHI_TOC_HEADING_TAGS = new Set(['H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'DT']);

// 词性词表（数据，不是代码分支）：词典标签 / 小标题 / 变形说明里出现这些字样就归到对应词性。
// adv / adj 排在 verb 前：「形動」「adverb」里也含「動」「verb」。
const FUSHI_TOC_POS_RULES = [
    { pos: 'adv', re: /\badv(?:erbs?|\.)?(?![A-Za-z])|副詞|副词/i },
    { pos: 'adj', re: /\badj(?:ectives?|\.)?(?![A-Za-z])|形容[詞词动動]|形動/i },
    { pos: 'verb', re: /\bverbs?\b|\bvb\b|^v$|\bv[it]\.?(?![A-Za-z])|\bv\.(?=\s|$)|\bv-[a-z]+|動詞|动词|[［\[〔【(（]動|^動/i },
    { pos: 'noun', re: /\bnouns?\b|\bn\.(?=\s|$)|\bn-[a-z]+|名詞|名词|[［\[〔【(（]名|^名/i },
];
// 英文原文变形说明（Yomitan transforms 的 description）里「… of a verb」这类写法给出原形词性。
const FUSHI_TOC_TRACE_POS = { noun: 'noun', verb: 'verb', adjective: 'adj', adverb: 'adv' };

// 短语里的占位成分：sb / sth / ～ / 括号里的可选部分等，比对原句时当作「任意内容」。
const FUSHI_TOC_PHRASE_GAP = /\b(?:sb|sth|sb's|sth's|someone|someone's|something|somebody|somebody's|one's|oneself|somewhere)\b|[～〜~…—–―/]|\([^)]*\)|（[^）]*）|\[[^\]]*\]/gi;

function __fushiTocText(name, fallback, params) {
    let s = typeof window !== 'undefined' ? window['i18nToc' + name] : null;
    if (typeof s !== 'string' || !s) s = fallback;
    if (params) {
        for (const key of Object.keys(params)) s = s.split('{' + key + '}').join(String(params[key]));
    }
    return s;
}

// 目录 / 搜索键的显示：宿主按注册表注入（window.__fushiPopupTocKeys，改键 / 清空后跟着变，
// 清空 = 空串）；没注入（浏览器扩展）用本文件键盘监听的内置默认 T / Ctrl F（Mac ⌘F）。
function __fushiTocKeyHint(action) {
    const injected = window.__fushiPopupTocKeys;
    if (injected && typeof injected[action] === 'string') return injected[action];
    if (action === 'toc') return 'T';
    const mac = typeof navigator !== 'undefined' &&
        /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent || '');
    return mac ? '⌘F' : 'Ctrl F';
}

// 「目录（{key}）」：没有键时连同括号一起去掉，不写一个按了没反应的键。
function __fushiTocTipWithKey(template, key) {
    const text = String(template || '');
    if (key) return text.split('{key}').join(key);
    return text.replace(/\s*[(（]\{key\}[)）]/g, '').split('{key}').join('').trim();
}

function __fushiTocPosOf(text) {
    const s = String(text || '');
    if (!s) return '';
    for (const rule of FUSHI_TOC_POS_RULES) {
        if (rule.re.test(s)) return rule.pos;
    }
    return '';
}

// Yomitan 词性标签（JMdict 的 v1 / v5k / vs / adj-i / n …，以及英文词典直接写的 verb / noun）。
// 不是词性的标签返回 ''；是词性但不属于四大类的返回 'other'（照样参与分组）。
function __fushiTocPosOfTag(tag) {
    const t = String(tag || '').trim();
    if (!t) return '';
    const lower = t.toLowerCase();
    if (lower === 'vulg' || lower === 'vet') return '';
    if (isPartOfSpeech(lower) || /^(?:v\d|v[sktzir](?:-|$)|vs-|adj-|adv(?:-|$)|n(?:-|$)|pn$|prt$|conj$|int$|aux(?:-|$)|exp$|ctr$|pref$|suf$)/.test(lower)) {
        if (lower.startsWith('adv')) return 'adv';
        if (lower.startsWith('adj')) return 'adj';
        if (lower.startsWith('v')) return 'verb';
        if (lower === 'n' || lower.startsWith('n-')) return 'noun';
        return 'other';
    }
    // 不属于四大类、但确实是词性的（介词、连词、代词……）：照样用它的名字当组名。
    if (/^(?:prep(?:osition)?|conj(?:unction)?|pron(?:oun)?|det(?:erminer)?|art(?:icle)?|int(?:erj(?:ection)?)?|excl(?:amation)?|num(?:ber|eral)?|part(?:icle)?|abbr(?:eviation)?|pref(?:ix)?|suf(?:f(?:ix)?)?|phr(?:ase)?|contraction|介詞|介词|前置詞|接続詞|连词|代名詞|代词|感動詞|助詞|助動詞|連体詞)\.?$/i.test(t)) return 'other';
    return __fushiTocPosOf(t);
}

// 本次查词原形的词性（只在真的经过变形时才有，没变形的 place 既可能是名词也可能是动词）。
function __fushiTocLookupPos(entry) {
    const trace = entry && Array.isArray(entry.deinflectionTrace) ? entry.deinflectionTrace : [];
    for (const step of trace) {
        if (!step) continue;
        const src = String(step.sourceDescription || step.description || '');
        const m = /\bof an? (noun|verb|adjective|adverb)s?\b/i.exec(src);
        if (m) return FUSHI_TOC_TRACE_POS[m[1].toLowerCase()] || '';
    }
    return '';
}

function __fushiTocNorm(text) {
    return String(text || '').replace(/[​­]/g, '').replace(/\s+/g, ' ').trim();
}

function __fushiTocClip(text, max) {
    const s = __fushiTocNorm(text);
    const limit = max || FUSHI_TOC_LABEL_MAX;
    return s.length > limit ? s.slice(0, limit - 1).trimEnd() + '…' : s;
}

function __fushiTocHasClass(node, names) {
    const cl = node && node.classList;
    if (!cl || typeof cl.contains !== 'function') return false;
    for (const n of names) if (cl.contains(n)) return true;
    return false;
}

function __fushiTocSkipped(node) {
    return !!node && node.nodeType === 1 &&
        (FUSHI_TOC_SKIP_TAGS.has(node.tagName) || __fushiTocHasClass(node, FUSHI_TOC_SKIP_CLASSES));
}

function __fushiTocContains(outer, inner) {
    for (let n = inner; n; n = n.parentNode) if (n === outer) return true;
    return false;
}

// 计算样式（每次构建一张表，块级 / 加粗 / 颜色都从这里读）。没有 getComputedStyle 时按标签猜。
function __fushiTocStyleReader() {
    const cache = new Map();
    const read = (node) => {
        let st = cache.get(node);
        if (st) return st;
        let cs = null;
        try { cs = typeof getComputedStyle === 'function' ? getComputedStyle(node) : null; } catch (_) { cs = null; }
        const tag = node.tagName;
        const display = cs && cs.display ? String(cs.display) : (FUSHI_TOC_BLOCK_TAGS.has(tag) ? 'block' : 'inline');
        const weightRaw = cs && cs.fontWeight ? String(cs.fontWeight) : '';
        const weight = weightRaw === 'bold' || weightRaw === 'bolder' ? 700
            : (parseInt(weightRaw, 10) || ((tag === 'B' || tag === 'STRONG' || /^H[1-6]$/.test(tag)) ? 700 : 400));
        st = {
            block: !/^(?:inline|inline-block|inline-flex|inline-grid|inline-table|contents|ruby|ruby-text|ruby-base|none)$/.test(display),
            hidden: display === 'none',
            bold: weight >= 600,
            size: cs ? parseFloat(cs.fontSize) || 0 : 0,
            color: cs && cs.color ? String(cs.color) : '',
        };
        cache.set(node, st);
        return st;
    };
    return read;
}

// 结构扫描：按文档顺序走一遍词典正文，每个块级元素记一条「行首」——从块开头到第一个块级
// 子元素之前的行内内容（文字 + 行内元素及其加粗 / 着色）。排版推测与短语比对都吃这份记录。
// 返回可分步推进的扫描器：step(timeLeft) 至少走一块，timeLeft() 为假就停在块边界上，
// 全部走完返回 true。大词典一本就要上百毫秒，只能在本与本之间让出的话照样卡帧。
function __fushiTocScanner(body) {
    const style = __fushiTocStyleReader();
    const records = [];
    const order = new Map();
    let counter = 0;
    let scanned = 0;
    const blockColor = (node) => style(node).color;
    // 待走的块（栈，出栈顺序 = 文档顺序）。
    const todo = [body];
    // 全靠 <br> 换行的词典（整条释义是一个元素）：一行一条记录，跳转目标是行首那个 <br>。
    const splitLines = (rec, breaks) => {
        const lines = [];
        [{ at: 0, el: rec.el }, ...breaks].forEach((b, i) => {
            const end = i < breaks.length ? breaks[i].at : rec.text.length;
            const text = rec.text.slice(b.at, end);
            const norm = __fushiTocNorm(text);
            if (!norm) return;
            const inlines = rec.inlines.filter((x) => x.start >= b.at && x.start + x.text.length <= end)
                .map((x) => Object.assign({}, x, { start: x.start - b.at }));
            lines.push({ el: b.el, text, norm, inlines, bold: rec.bold, index: i ? order.get(b.el) : rec.index });
        });
        return lines;
    };
    const walk = (block) => {
        if (block.run) { // 排在开头那个子块后面的行内文字（见下），轮到它的文档位置了
            block.index = counter++;
            for (const inl of block.inlines) order.set(inl.el, block.index);
            records.push(block);
            return;
        }
        if (scanned++ > FUSHI_TOC_MAX_BLOCK_SCAN) return;
        order.set(block, counter++);
        const rec = { el: block, text: '', inlines: [], index: order.get(block), bold: style(block).bold, size: style(block).size };
        const baseColor = blockColor(block);
        let headOpen = true;
        const childBlocks = [];
        const breaks = [];
        // 夹在子块之间的行内文字各记一条。lead = 行首就是子块（编号自成一块）、它是后面第一段
        // 文字：「[1] move 移动」的小标题；其余的可能是短语名（释义块之间的加粗「take a bow」）。
        let run = null;
        let sawText = false;
        const takeRun = (el, st) => {
            const start = run.text.length;
            for (const c of el.childNodes || []) {
                if (c.nodeType === 3) run.text += c.nodeValue != null ? c.nodeValue : (c.textContent || '');
                else if (c.nodeType === 1 && !__fushiTocSkipped(c) && !style(c).hidden) takeRun(c, style(c));
            }
            const text = run.text.slice(start);
            if (text.trim()) run.inlines.push({ el, text, start, bold: st.bold, colored: !!st.color && !!baseColor && st.color !== baseColor, tag: el.tagName });
        };
        const takeInline = (node, depth) => {
            for (const child of node.childNodes || []) {
                if (child.nodeType === 3) {
                    const target = headOpen ? rec : run;
                    if (target) target.text += child.nodeValue != null ? child.nodeValue : (child.textContent || '');
                    continue;
                }
                if (child.nodeType !== 1 || __fushiTocSkipped(child)) continue;
                const st = style(child);
                if (st.hidden) continue;
                // 折叠块（「2 examples」）即使排成行内，也不是这一行的文字。
                if (st.block || child.tagName === 'DETAILS') {
                    headOpen = false;
                    childBlocks.push(child);
                    // 块可能藏在一层行内元素里（大辞泉：编号块与释义同在一个 span）：后面的文字一样要记。
                    sawText = sawText || !!rec.text.trim() || !!(run && run.text.trim());
                    run = { run: true, lead: !sawText, el: block, text: '', inlines: [], index: 0 };
                    childBlocks.push(run);
                    continue;
                }
                order.set(child, counter++);
                if (child.tagName === 'BR') {
                    const target = headOpen ? rec : run;
                    if (target) target.text += '\n';
                    if (headOpen) breaks.push({ at: rec.text.length, el: child });
                    continue;
                }
                if (headOpen && child.tagName === 'SUP' && /^\s*\d{1,2}\s*$/.test(child.textContent || '')) {
                    // 同形词编号（place<sup>2</sup>）：记成上标数字，目录里读作「place²」而不是「place2」。
                    rec.text += String(child.textContent).trim().replace(/\d/g, (d) => '⁰¹²³⁴⁵⁶⁷⁸⁹'[d]);
                    continue;
                }
                if (headOpen) {
                    const start = rec.text.length;
                    takeInline(child, depth + 1);
                    const text = rec.text.slice(start);
                    if (text.trim()) {
                        rec.inlines.push({
                            el: child,
                            text: text,
                            start: start,
                            bold: st.bold,
                            colored: !!st.color && !!baseColor && st.color !== baseColor,
                            tag: child.tagName,
                        });
                    }
                } else {
                    // 行首之后的行内元素里若藏着块（不规范但常见）：整个当一块继续扫，它自己的文字也不丢。
                    if (!Array.from(child.children || []).some((c) => !__fushiTocSkipped(c) && style(c).block)) takeRun(child, st);
                    else { childBlocks.push(child); run = { run: true, lead: false, el: block, text: '', inlines: [], index: 0 }; childBlocks.push(run); }
                }
            }
        };
        takeInline(block, 0);
        rec.norm = __fushiTocNorm(rec.text);
        // 顶层有序列表（不在别的列表项里）的第 N 项，至少三项才算成串的义项。
        if (block.tagName === 'LI' && block.parentElement && block.parentElement.tagName === 'OL') {
            const ol = block.parentElement;
            let nested = false;
            // 弹窗自己给多条释义套的 <ol><li> 在 .glossary-content 外面，不算「在别的列表项里」。
            for (let n = ol.parentElement; n && n !== body && !__fushiTocHasClass(n, ['glossary-content']); n = n.parentElement) if (n.tagName === 'LI') { nested = true; break; }
            const items = (ol.children || []).filter ? ol.children.filter((c) => c.tagName === 'LI') : Array.from(ol.children || []).filter((c) => c.tagName === 'LI');
            if (!nested && items.length >= 3) rec.implicitNo = items.indexOf(block) + 1;
        }
        if (!rec.norm && rec.implicitNo) {
            // 列表项的字都在子块里（结构化词条的「标签行 + 释义」）：释义到子块里取。
            rec.norm = String(rec.implicitNo);
        }
        if (breaks.length >= 3) records.push(...splitLines(rec, breaks));
        else if (rec.norm) records.push(rec);
        for (let i = childBlocks.length - 1; i >= 0; i--) {
            const child = childBlocks[i];
            if (child.run) { child.norm = __fushiTocNorm(child.text); if (!child.norm) continue; }
            todo.push(child);
        }
    };
    const step = (timeLeft) => {
        while (todo.length) {
            walk(todo.pop());
            if (timeLeft && !timeLeft()) break;
        }
        return !todo.length;
    };
    return { step, result: { records, order, style } };
}

// ---------- 来源 ①：结构化词条的词性 ----------
// 一条释义的标签：一个块（<li>）一段，用「; 」隔开；直接取 textContent 会粘成「to taketo pick up」。
function __fushiTocGlossLabel(content, scan) {
    const parts = [];
    let length = 0;
    for (const rec of scan ? scan.records : []) {
        if (length > 36) break;
        if (!__fushiTocContains(content, rec.el)) continue;
        // 折叠的词源 / 例句、整行都是链接的出处不是释义。
        let folded = false;
        for (let n = rec.el; n && n !== content; n = n.parentNode) if (n.tagName === 'DETAILS') folded = true;
        if (folded || rec.inlines.some((x) => x.tag === 'A' && x.start === 0)) continue;
        const text = __fushiTocNorm(__fushiTocMeaning(rec, 0));
        if (!text) continue;
        parts.push(text);
        length += text.length + 2;
    }
    return __fushiTocClip(parts.join('; ') || content.textContent, 36);
}

function __fushiTocFromTags(body, scan) {
    const items = body && body.__fushiTocItems;
    if (!Array.isArray(items) || items.length < 2) return null;
    const contents = body.querySelectorAll ? body.querySelectorAll('.glossary-content') : [];
    const byGloss = new Map();
    for (const c of contents) {
        const gi = c.dataset ? c.dataset.fushiGloss : c.getAttribute && c.getAttribute('data-fushi-gloss');
        if (gi != null && !byGloss.has(String(gi))) byGloss.set(String(gi), c);
    }
    const groups = [];
    let current = null;
    let senseNo = 0;
    let sawPos = false;
    for (const item of items) {
        const content = byGloss.get(String(item.glossaryIndex));
        if (!content) continue;
        const target = content.parentElement || content;
        if (target.hasAttribute && target.hasAttribute('data-fushi-empty-record')) continue;
        const tags = parseTags(item.definitionTags).filter((tag) => !NUMERIC_TAG.test(tag));
        const posTags = tags.filter((tag) => __fushiTocPosOfTag(tag));
        const key = posTags.join(' ');
        if (key) sawPos = true;
        if (!current || (key && key !== current.key)) {
            let pos = '';
            for (const tag of posTags) {
                const p = __fushiTocPosOfTag(tag);
                if (p && p !== 'other') { pos = p; break; }
            }
            current = { key, label: key, el: target, pos, children: [] };
            groups.push(current);
        }
        senseNo++;
        current.children.push({ label: senseNo + '. ' + __fushiTocGlossLabel(content, scan), el: target, pos: current.pos });
    }
    if (!sawPos) return null;
    // 一条记录 = 一个词性、义项都排在正文里（牛津）：只列「verb」「noun」没有用，把正文的义项挂上来。
    if (scan) {
        const { senses } = __fushiTocCollect(scan);
        for (const g of groups) {
            const inner = senses.filter((s) => __fushiTocContains(g.el, s.el));
            if (inner.length > g.children.length) g.children = inner.map((s) => ({ label: s.label, el: s.el, pos: g.pos }));
        }
    }
    const nodes = groups.map((g) => ({
        // 只有一条义项的词性：直接把释义写在这一行，不写「1 项」。
        label: g.children.length === 1 ? __fushiTocClip((g.label || '') + ' ' + g.children[0].label.replace(/^\d+\. /, '')) : (g.label || '—'),
        el: g.el,
        pos: g.pos,
        count: g.children.length > 1 ? g.children.length : 0,
        children: g.children.length > 1 ? g.children : [],
    }));
    const total = nodes.reduce((n, g) => n + 1 + g.children.length, 0);
    return total >= 2 ? nodes : null;
}

// ---------- 来源 ②：词典自带锚点 ----------
function __fushiTocFromAnchors(body, scan) {
    if (!body || typeof body.querySelectorAll !== 'function') return null;
    const anchorById = new Map();
    for (const node of body.querySelectorAll('[id], a[name]')) {
        if (__fushiTocSkipped(node)) continue;
        const id = node.getAttribute('id') || node.getAttribute('name');
        if (id && !anchorById.has(id)) anchorById.set(id, node);
    }
    if (!anchorById.size) return null;
    const linkLabel = new Map();
    for (const a of body.querySelectorAll('a[href]')) {
        const fragment = dictFragmentOf(String(a.getAttribute('href') || '').trim());
        if (fragment === null || !anchorById.has(fragment) || linkLabel.has(fragment)) continue;
        linkLabel.set(fragment, __fushiTocNorm(a.textContent));
    }
    const orderOf = (node) => {
        for (let n = node; n; n = n.parentNode) {
            if (scan.order.has(n)) return scan.order.get(n);
        }
        return Number.MAX_SAFE_INTEGER;
    };
    const headOf = (node) => {
        // 空锚点（<a name>）没有字：取它所在块的行首，再不行取后面的兄弟。
        const own = __fushiTocNorm(node.textContent);
        if (own) return own;
        const rec = scan.records.find((r) => r.el === node || __fushiTocContains(r.el, node));
        if (rec) return rec.norm;
        const next = node.nextElementSibling || node.nextSibling;
        return next ? __fushiTocNorm(next.textContent) : '';
    };
    const nodes = [];
    const seen = new Set();
    const push = (id, label) => {
        const target = anchorById.get(id);
        if (!target || seen.has(target)) return;
        seen.add(target);
        let text = label || '';
        if (text.length < 3) text = __fushiTocNorm((text ? text + ' ' : '') + headOf(target));
        if (!text) return;
        nodes.push({ label: __fushiTocClip(text), el: target, pos: __fushiTocPosOf(text), children: [] });
    };
    for (const [id, label] of linkLabel) push(id, label);
    if (nodes.length < 2) {
        // 没有内部链接时只认 <a name> 空锚点（id 太常见，很多词典给每个 span 都编号）。
        nodes.length = 0;
        seen.clear();
        for (const [id, node] of anchorById) {
            if (node.tagName === 'A' && node.getAttribute('name') && !__fushiTocNorm(node.textContent)) push(id, '');
        }
    }
    if (nodes.length < 2) return null;
    nodes.sort((a, b) => orderOf(a.el) - orderOf(b.el));
    return nodes.slice(0, FUSHI_TOC_MAX_NODES);
}

// ---------- 来源 ③：排版推测 ----------
const FUSHI_TOC_NUMBER = /^\s*(?:[(（]\s*(\d{1,3})\s*[)）]|(\d{1,3})(?=[.)）．、:：\s]|$)|([①-⑳㉑-㉟❶-❿➀-➉⑴-⒇㊀-㊉]))[.)）．、:：]?\s*/;
const FUSHI_TOC_BRACKET = /^\s*([[【［〔〈《]([^\]】］〕〉》]{1,14})[\]】］〕〉》])\s*/;
// 全大写语法标签（N-COUNT / V-T / PHRASE / ADJ-GRADED）：单字母段也要认（N-、V-），总字母数在用处再卡 ≥3。
const FUSHI_TOC_CAPS = /^\s*([A-Z]+(?:[-‐][A-Z]+)*(?: (?!CEFR)[A-Z]{4,})*)(?=[\s,;:.]|$)\s*/;

// 词性词整段匹配（词头行、「━ vt.」这类分组行、义项前的「[transitive]」）。
const FUSHI_TOC_POS_WORD = /^(?:(?:ambi|in)?transitive(?: verb)?|(?:(?:phrasal|modal|auxiliary|linking|plural|proper|count|noncount|uncountable|countable|combining|indefinite|definite) )*(?:noun|verb|adjective|adverb|preposition|conjunction|pronoun|determiner|interjection|exclamation|article|prefix|suffix|abbreviation|number|form)s?|n|v|vb|vt|vi|v\.?[it]|adj|adv|prep|conj|pron|int|interj|det|abbr|pref|suf|aux|(?:自|他|自他)?動(?:詞|[一-龠]{0,3})?|名詞?|代名?詞?|形容?動?詞?|副詞?|連体詞?|接続?詞?|感動?詞?|助動?詞?|前置?詞?|冠詞?|名\s*[・･]\s*自?他?スル)\.?$/i;
// 语法 / 语域标注整段匹配：「informal 非正式用语」「no passive」「chiefly US」不是释义。
const FUSHI_TOC_NOTE_WORD = /^(?:(?:chiefly|especially|mainly|usually|often|also|sometimes|very|not|no|never|only) )*(?:informal|formal|spoken|written|literary|old-fashioned|old use|dated|archaic|obsolete|rare|slang|humorous|disapproving|approving|technical|figurative|singular|plural|countable|uncountable|count|noncount|passive|progressive|before noun|US|British|American|Australian|Scottish|North American|(?:American|British|Australian) English)$/i;
const FUSHI_TOC_DECOR = /^[\s━─—–\-・･•■□◆◇●○▶►▸★☆|│:：;；,，、.．]+/;
// 释义前面的说明：方括号语法 / 语域标注、CEFR 等级、及物性。
const FUSHI_TOC_LEAD_NOTE = /^(?:\[[^\]]{1,60}\]|［[^］]{1,40}］|〔[^〕]{1,40}〕|[(（](?:in)?transitive[^)）]{0,20}[)）]|(?:CEFR[-‐ ]?)[ABC][12]?(?![A-Za-z0-9])|[ABC][12](?=\s|$)|(?:不?及物|不?可数|[单單][数數]|[复複][数數]|[常通]?[常用]于[^\s,，;；\[]{1,10})(?=[\s,，;；\[]|$)|(?:often |usually |also |not |only |never )+(?:passive|singular|plural|progressive|before noun|transitive|intransitive)(?![A-Za-z]))/i;
const FUSHI_TOC_PICTOGRAPH = /^[\p{Extended_Pictographic}\uFE0F\u200D]+/u;
const FUSHI_TOC_SUBNUMBER = /^(?:[(（]\s*(?:\d{1,2}|[a-z])\s*[)）]|\d{1,2}\s*[)）]|[a-z][.)）](?=\s|$))/;

function __fushiTocIsPosWord(text) {
    const t = __fushiTocNorm(text).replace(FUSHI_TOC_DECOR, '').replace(/^[［\[〔【(（]\s*|\s*[］\]〕】)）]$/g, '').trim();
    return !!t && FUSHI_TOC_POS_WORD.test(t);
}

// 释义前的标注（词性 / 语法 / 语域），双语词典在英文后面跟着译名：「transitive 及物」。
function __fushiTocIsNote(text) {
    const t = __fushiTocNorm(text).replace(FUSHI_TOC_DECOR, '').replace(/^\[\s*|\s*\]$/g, '').trim();
    const latin = /^[A-Za-z]/.test(t) ? t.replace(/[\s]*[一-鿿][一-鿿，、；（）\s]*$/, '') : t;
    return !!latin && (FUSHI_TOC_NOTE_WORD.test(latin) || FUSHI_TOC_POS_WORD.test(latin));
}

// 行首的小标签（领域 / 语域色块）与后面的释义之间没有空格，靠样式隔开：「FINANCE|the amount」。
function __fushiTocIsChip(rec, inl) {
    const t = inl.text.trim();
    const next = rec.text[inl.start + inl.text.length] || '';
    // 全大写主题标签（牛津「OPINION AND ARGUMENT (C2)」）。
    if (/^[A-Z][A-Z ,]{3,40}(?:\([ABC][12]\))?$/.test(t)) return rec.text.length > inl.start + inl.text.length;
    return t.length >= 2 && t.length <= 20 && /[A-Za-z]$/.test(inl.text) && /[A-Za-z]/.test(next) &&
        (/^[A-Z][A-Z ]+$/.test(t) || /[a-z]$/.test(t) && /[A-Z]/.test(next));
}

// 编号的写法：(1) 'p'、1 'd'、① 'c'、❶ 'b'。同一本词典里不同写法是不同层级。
function __fushiTocNumberKind(raw) {
    if (/[(（)）⑴-⒇]/.test(raw)) return 'p';
    if (/[❶-❿➀-➉]/.test(raw)) return 'b';
    if (/[㊀-㊉]/.test(raw)) return 'k';
    return /[①-⑳㉑-㉟]/.test(raw) ? 'c' : 'd';
}

const FUSHI_TOC_KANJI_DIGITS = '一二三四五六七八九十';

// 编号的数值：判断「又从 1 数起」要用，写法不限（1、①、❶、㊀）。
function __fushiTocNumberValue(num) {
    if (/^\d+$/.test(num)) return Number(num);
    const code = num.codePointAt(0);
    for (const [first, last, base] of [[0x2460, 0x2473, 1], [0x3251, 0x325F, 21], [0x2776, 0x277F, 1], [0x2780, 0x2789, 1], [0x2474, 0x2487, 1], [0x3280, 0x3289, 1]]) {
        if (code >= first && code <= last) return code - first + base;
    }
    return NaN;
}

// 「一 自分のものとして持つ。」「二 …」：汉字数字排成一串的是义项上面那一层分组。
function __fushiTocKanjiGroups(records) {
    const groups = [];
    let run = [];
    const flush = () => { if (run.length >= 2) groups.push(...run); run = []; };
    for (const rec of records) {
        const m = rec.run ? null : /^[■［\[(（]?([一二三四五六七八九十])[■］\])）]?(?=[\s(（〔［【〘①-⑳㊀-㊉]|$)/.exec(rec.norm);
        if (!m) continue;
        const value = FUSHI_TOC_KANJI_DIGITS.indexOf(m[1]) + 1;
        if (value === 1) flush(); else if (value !== run.length + 1) continue;
        run.push({ label: __fushiTocClip(rec.norm), el: rec.el, index: rec.index });
    }
    flush();
    return groups;
}

// 编号又从 1 数起 = 上面还有一层（另一个词头、另一个词性），那一行却不一定加粗。
// 取装着这一串、又不含上一串的最外层元素，它开头的那一行就是组名。
function __fushiTocRestartHeadings(records, senses, headings, inDetails) {
    const starts = senses.filter((s, i) => !i || __fushiTocNumberValue(s.num) === 1);
    if (starts.length < 2) return [];
    const usable = (rec) => rec && !rec.run && !/^\d+\s*[）)．.、]/.test(rec.norm) && rec.norm.length <= 60 && /\p{L}/u.test(rec.norm) && !/^[「『・•＊*]|[。.]$/.test(rec.norm) && !inDetails(rec.el);
    const out = [];
    starts.forEach((s, i) => {
        const before = senses[senses.indexOf(s) - 1];
        const from = before ? before.index : -1;
        const other = before || starts[i + 1];
        let scope = null;
        for (let n = s.el; n && !__fushiTocContains(n, other.el); n = n.parentNode) scope = n;
        // 这一串自己的范围里已有小标题就用它；范围外的（上一个词头末尾的「地名」「子見出し」）不算。
        if (headings.some((h) => h.index > from && h.index <= s.index && (!scope || (h.posLine && !__fushiTocIsPosWord(h.label)) || (!h.posLine && __fushiTocContains(scope, h.el))))) return;
        let title = null;
        // 只写词性的行（「〔名〕」）在的话，词头必在它前面。
        const pos = headings.find((h) => h.index > from && h.index <= s.index && h.posLine);
        for (let k = before ? before.at + 1 : 0; scope && k < s.at && !title && (!pos || records[k].index < pos.index); k++) {
            if (__fushiTocContains(scope, records[k].el) && usable(records[k])) title = records[k];
        }
        if (!title && !pos && s.at > (before ? before.at + 1 : 0) && usable(records[s.at - 1])) title = records[s.at - 1];
        if (title && !headings.some((h) => h.index === title.index)) out.push({ label: __fushiTocClip(title.norm), el: title.el, index: title.index });
    });
    // 只找到个别几组的名字：后面没名字的几串会全堆进前一组，不如不分。
    return out.length >= 2 || headings.length ? out : [];
}

// 行内 [from] 之后真正的释义文字：剥掉语法 / 等级标注、子编号（a、(1)）、词性词与冒号。
function __fushiTocMeaning(rec, from) {
    let at = from;
    let afterNote = false;
    for (let guard = 0; guard < 20; guard++) {
        const rest = rec.text.slice(at);
        const m = /^\s+/.exec(rest) || FUSHI_TOC_DECOR.exec(rest) || FUSHI_TOC_LEAD_NOTE.exec(rest) || FUSHI_TOC_SUBNUMBER.exec(rest) || FUSHI_TOC_PICTOGRAPH.exec(rest);
        if (m) { at += m[0].length; continue; }
        // 单字母子编号与词性词只在自成一个行内元素时才剥：「a person who」的 a 是冠词。
        const inl = rec.inlines.find((x) => x.start <= at && x.start + x.text.length > at && rec.text.slice(x.start, at).trim() === '' &&
            ((/^\s*[a-z]\s*$/.test(x.text) && (x.bold || x.colored)) || __fushiTocIsNote(x.text) || __fushiTocIsChip(rec, x)));
        if (!inl) {
            // 双语词典里英文标注后面单独成段的译名：「transitive|及物」。
            const zh = afterNote && rec.inlines.find((x) => x.start === at && x.text.length <= 12 && /^[一-鿿，、；（）\s]+$/.test(x.text));
            if (!zh) break;
            at = zh.start + zh.text.length;
            continue;
        }
        afterNote = true;
        at = inl.start + inl.text.length;
    }
    return rec.text.slice(at);
}

// 义项标签：行首的加粗或着色短语（LDOCE 的 signpost「1 position …」），没有就取释义开头。
// 正文句子中间加粗的词头（「A place is …」）不是标签。
function __fushiTocLabelOf(rec, from, category) {
    // 释义后面跟着的全大写主题标签（牛津「… 奔跑 HEALTH AND FITNESS (A1)」）不进标签。
    const meaning = __fushiTocNorm(__fushiTocMeaning(rec, from)).replace(/(\S)\s+[A-Z][A-Z ]{4,}(?:\([ABC][12]\))?$/, '$1');
    let label = '';
    for (const inl of rec.inlines) {
        if (inl.start + inl.text.length <= from || !(inl.bold || inl.colored)) continue;
        const t = __fushiTocNorm(inl.text);
        if (t.length < 2 || t === category || t.length > FUSHI_TOC_LABEL_MAX || !meaning.startsWith(t) || __fushiTocIsNote(t)) continue;
        if (/^[A-Z][A-Z-]+$/.test(t) && t.length <= 14) continue;
        // 同一处开头的嵌套元素取最外层：「carry/lead 携带；带领」不只取前半。
        if (t.length > label.length) label = t;
    }
    return { label: label || __fushiTocClip(meaning, 36), meaning: __fushiTocClip(meaning, 36) };
}

function __fushiTocSenseOf(rec) {
    const text = rec.text;
    let m = FUSHI_TOC_NUMBER.exec(text);
    let numText = '';
    if (m) {
        numText = (m[1] || m[2] || m[3] || '').trim();
    } else {
        // 编号单独放在行首第一个行内元素里、紧贴后文（<span class=num>1</span>area）。
        const first = rec.inlines[0];
        const lead = first && text.slice(0, first.start).trim() === '' ? first.text.trim() : '';
        if (/^(?:\d{1,3}|[①-⑳㉑-㉟❶-❿➀-➉㊀-㊉])$/.test(lead)) {
            numText = lead;
            m = { 0: text.slice(0, first.start + first.text.length) };
            const close = /^\s*[)）]/.exec(text.slice(m[0].length));
            if (close) m = { 0: m[0] + close[0] };
        }
    }
    const kind = __fushiTocNumberKind(m && numText ? m[0] : '');
    if (!numText && rec.el.tagName === 'LI' && rec.implicitNo) {
        // 有序列表的项（编号由 CSS 画、不在文字里）：按项序编号。
        numText = String(rec.implicitNo);
        m = { 0: '' };
    }
    if (!numText) return null;
    // 「8 画」「3 年」「2 級」是数量，不是编号。
    if (/^\s*(?:画|年|月|日|級|级|世紀|世纪|回|個|个)(?![぀-ゟ])/.test(text.slice(m[0].length))) return null;
    const restStart = m[0].length;
    const rest = text.slice(restStart);
    let category = '';
    let tailStart = restStart;
    const caps = FUSHI_TOC_CAPS.exec(rest);
    const bracket = FUSHI_TOC_BRACKET.exec(rest);
    if (bracket && __fushiTocBracketIsTitle(bracket)) { category = bracket[1]; tailStart = restStart + bracket[0].length; }
    else if (caps && caps[1].replace(/[-‐ ]/g, '').length >= 3 && caps[1] !== 'CEFR') { category = caps[1]; tailStart = restStart + caps[0].length; }
    const { label, meaning } = __fushiTocLabelOf(rec, tailStart, category);
    return {
        num: numText, kind, labelled: !!label, category, el: rec.el, name: label, meaning,
        label: __fushiTocClip(numText + ' ' + label),
        // 大类行（「② OTHER USES 其他用法」）整行都是名字，不拆分类标签。
        title: __fushiTocClip(numText + ' ' + rest),
    };
}

// 方括号小标题（【文法】［名］）。ASCII 方括号里的拉丁文是语法说明（[+ object]），不是标题。
function __fushiTocBracketIsTitle(match) {
    return !(/^\s*\[/.test(match[0]) && !/[぀-ヿ一-鿿가-힯]/.test(match[2]));
}

// 词头行 / 词性分组行：「take /teɪk/ verb」「transitive verb」「━ vt.」「━━ 動 （takes …）」。
function __fushiTocPosLineOf(rec) {
    for (const inl of rec.inlines) {
        if (inl.start > 60) break;
        if (!__fushiTocIsPosWord(inl.text)) continue;
        const before = rec.text.slice(0, inl.start);
        const rawHead = __fushiTocNorm(before.replace(/\/[^/]{1,40}\/|\\[^\\]{1,40}\\|[●○♦◆★☆]+|\b[SW][123]\b/g, ' ')).replace(FUSHI_TOC_DECOR, '')
            .replace(/[\s━─—–［\[〔【(（]+$/, '');
        if (rawHead) {
            // 前面只能是加粗 / 着色的词头，不能是普通正文。
            if (rawHead.length > 30 || !rec.inlines.some((x) => (x.bold || x.colored) && x.start < inl.start && __fushiTocNorm(x.text).startsWith(rawHead))) return null;
            if (/^\d{1,3}\W*$/.test(rawHead) || /^[①-⑳❶-❿]/.test(rawHead)) return null;
        }
        // 同形词编号贴在词头前后（¹take、take1）：写成上标放到后面，与「place²」同一种读法。
        const head = rawHead.replace(/^(\d{1,2})\s*(?=[^\d\s])(.*)$/, '$2$1').replace(/([^\d\s])(\d{1,2})$/, (_, w, n) => w + n.replace(/\d/g, (d) => '⁰¹²³⁴⁵⁶⁷⁸⁹'[d]));
        const pos = __fushiTocNorm(inl.text).replace(FUSHI_TOC_DECOR, '');
        return { label: __fushiTocClip(head ? head + ' ' + pos : pos), el: rec.el, pos: __fushiTocPosOf(pos) || __fushiTocPosOf('［' + pos),
            tail: __fushiTocClip(__fushiTocMeaning(rec, inl.start + inl.text.length), 36), posLine: true };
    }
    return null;
}

function __fushiTocHeadingOf(rec) {
    const text = rec.norm;
    if (!text || text.length > FUSHI_TOC_LABEL_MAX + 18) return null;
    // 双语对照的语言标（中 / EN）和没有字的装饰（➮、【】）、参见箭头行都不是小标题。
    if (/^(?:中|日|英|EN|JP|CN|ZH|JA)$/.test(text) || /^[→⇒➡]/.test(text) || !/\p{L}/u.test(text)) return null;
    if (/[.。!?！？]$/.test(text) && !/\.\.\.$/.test(text)) return null;
    const tag = rec.el.tagName;
    if (FUSHI_TOC_HEADING_TAGS.has(tag)) return { label: __fushiTocClip(text), el: rec.el };
    const bracket = FUSHI_TOC_BRACKET.exec(text);
    if (bracket && !__fushiTocBracketIsTitle(bracket)) return null;
    if (bracket && bracket[0].trim().length >= text.length - 2) return { label: __fushiTocClip(text), el: rec.el, bracket: true };
    // 加粗为主的短行：行首第一个行内元素就是加粗的，且加粗部分占非空字符的一半以上。
    const first = rec.inlines[0];
    // 字号比前后正文都大的短行（不加粗、只放大的小标题）。
    if (rec.large && !rec.run) return { label: __fushiTocClip(text), el: rec.el };
    if (rec.bold && !rec.run && tag !== 'TH' && tag !== 'TD') return { label: __fushiTocClip(text), el: rec.el };
    if (!first || !first.bold || rec.text.slice(0, first.start).trim()) return null;
    let boldChars = 0;
    for (const inl of rec.inlines) if (inl.bold) boldChars += inl.text.replace(/\s+/g, '').length;
    const all = text.replace(/\s+/g, '').length;
    if (all === 0 || boldChars / all < 0.5) return null;
    return { label: __fushiTocClip(text), el: rec.el };
}

// 义项的范围：与相邻义项的最近公共祖先下、装着它的那个子元素（编号常常单独成块，释义在旁边）。
function __fushiTocSenseContainers(senses) {
    const childUnderCommon = (a, b) => {
        const up = new Set();
        for (let n = b; n; n = n.parentNode) up.add(n);
        let child = a;
        while (child.parentNode && !up.has(child.parentNode)) child = child.parentNode;
        return up.has(child) ? null : child;
    };
    const depth = (n) => { let d = 0; for (; n; n = n.parentNode) d++; return d; };
    return new Set(senses.map((s, i) => {
        let best = s.el;
        let bestDepth = -1;
        for (const other of [senses[i - 1], senses[i + 1]]) {
            const c = other && childUnderCommon(s.el, other.el);
            const d = c ? depth(c) : -1;
            if (d > bestDepth) { best = c; bestDepth = d; }
        }
        return best;
    }));
}

// 释义块之间整段加粗的短文字：短语 / 派生词的名字。
function __fushiTocPhraseHeadingOf(rec) {
    const text = rec.norm;
    if (text.length < 3 || text.length > FUSHI_TOC_LABEL_MAX || /[.。!?！？:：]$/.test(text)) return null;
    const bold = rec.inlines.filter((x) => x.bold);
    const chars = (t) => t.replace(/\s+/g, '').length;
    if (!bold.length || bold.reduce((n, x) => n + chars(x.text), 0) < chars(rec.text) * 0.9) return null;
    return { label: text, el: bold[0].el };
}

function __fushiTocCollect(scan) {
    let senses = [];
    let headings = [];
    const records = scan.records;
    const inDetails = (el) => {
        for (let n = el; n && !__fushiTocHasClass(n, ['glossary-content']); n = n.parentNode) {
            if (n.tagName === 'DETAILS') return true;
        }
        return false;
    };
    const found = records.map((rec) => {
        if (rec.run) return {}; // 只当前面那个编号的标签，或自己就是短语名
        const line = __fushiTocPosLineOf(rec);
        return line ? { line } : { sense: __fushiTocSenseOf(rec) };
    });
    // 正文字号取字数最多的那一档；整行都大一号的才算放大的标题。
    const sizes = new Map();
    for (const rec of records) if (rec.size && !inDetails(rec.el)) sizes.set(rec.size, (sizes.get(rec.size) || 0) + rec.norm.length);
    const bodySize = [...sizes].sort((a, b) => b[1] - a[1])[0];
    if (bodySize) for (const rec of records) rec.large = rec.size >= bodySize[0] * 1.04 && rec.norm.length <= 40;
    let senseEl = null;
    records.forEach((rec, i) => {
        if (rec.run) {
            const phrase = rec.lead ? null : __fushiTocPhraseHeadingOf(rec);
            if (phrase) headings.push(Object.assign(phrase, { index: rec.index, folded: inDetails(rec.el) }));
            return;
        }
        const { line, sense } = found[i];
        if (sense) {
            // 编号自成一块：释义在后面的块里，取到下一个编号为止的第一处文字。
            for (let k = i + 1; !sense.labelled && k < records.length && k <= i + 6 && !found[k].sense; k++) {
                if (found[k].line && !__fushiTocContains(rec.el, records[k].el)) break;
                if (records[k].run && !records[k].lead) continue;
                const { label, meaning } = __fushiTocLabelOf(records[k], 0, '');
                if (!label) continue;
                Object.assign(sense, { labelled: true, name: label, meaning, label: __fushiTocClip(sense.num + ' ' + label) });
            }
            senses.push(Object.assign(sense, { at: i, index: rec.index, folded: inDetails(rec.el) }));
            senseEl = rec.el;
            return;
        }
        if (!line && senseEl && __fushiTocContains(senseEl, rec.el)) return;
        const heading = line || __fushiTocHeadingOf(rec);
        if (heading) headings.push(Object.assign(heading, { index: rec.index, folded: inDetails(rec.el) }));
    });
    // 折叠面板（词族、例句）里的编号与小标题不是词条结构；整条都在折叠里的词典除外。
    if (senses.filter((s) => !s.folded).length >= 2) {
        senses = senses.filter((s) => !s.folded);
        headings = headings.filter((h) => !h.folded);
    }
    // 只有编号、后面也找不到释义的（交叉引用、重复画的编号）：点了也不知道是什么，不列。
    senses = senses.filter((s) => s.labelled);
    // 同一个编号紧挨着出现两次（标题行一次、释义行一次）是同一条义项。
    // 其中一条是整行加粗的标题（文型词典：先列一行「1. いい a. … b. …」的索引，再是标题「1. いい」）就留标题。
    senses = senses.filter((s, i) => {
        const same = (o) => o && o.kind === s.kind && o.num === s.num;
        const bold = (o) => records[o.at].bold === true;
        if (same(senses[i + 1]) && bold(senses[i + 1]) && !bold(s)) return false;
        // 词条开头的索引（「1. いい」「2. …がいい」）在正文里还有同名的标题：只留标题。
        if (!bold(s) && senses.some((o, k) => k > i && same(o) && o.name === s.name && bold(o))) return false;
        return !same(senses[i - 1]) || (bold(s) && !bold(senses[i - 1]));
    });
    // 几条义项的标签一模一样（「Good means …」「Good is …」开头加粗的都是词头）：改用释义。
    const names = new Map();
    for (const s of senses) names.set(s.name, (names.get(s.name) || 0) + 1);
    const meanings = new Map();
    for (const s of senses) meanings.set(s.meaning, (meanings.get(s.meaning) || 0) + 1);
    for (const s of senses) {
        if (names.get(s.name) < 2) continue;
        let text = s.meaning;
        if (meanings.get(s.meaning) > 1) {
            // 连释义开头都一样（每条都写「comparative of good」）：再往后取一处不同的文字。
            for (let k = s.at + 1; k < records.length && k <= s.at + 6 && !found[k].sense; k++) {
                const { meaning } = __fushiTocLabelOf(records[k], 0, '');
                if (meaning && !meanings.has(meaning)) { text = meaning; break; }
            }
        }
        s.label = __fushiTocClip(s.num + ' ' + text);
    }
    // 编号写法不同 = 层级不同：第一种是主义项，后出现的是它的子项。① 下面挂 1、2、3 的是「大类 + 义项」。
    let sections = [];
    const kinds = [...new Set(senses.map((s) => s.kind))];
    if (kinds.length > 1) {
        const top = senses.filter((s) => s.kind === kinds[0]);
        const sub = senses.filter((s) => s.kind === kinds[1]);
        // 子编号在每一大类里从头数起；只数了一遍的（释义前的「1）…2）…」摘要）不是大类。
        const restarts = sub.filter((s) => s.num === '1').length >= 2;
        if ((kinds[0] === 'c' || kinds[0] === 'b') && kinds[1] === 'd' && top.length >= 2 && restarts) {
            sections = top;
            senses = sub;
        } else if (kinds[0] === 'p' && sub.length >= 2) {
            senses = sub;
        } else if (top.length >= 2) {
            senses = top;
        }
    }
    if (senses.length >= 2) {
        // 义项里面的加粗短行（搭配、子义项字母）属于那条义项，不是词典的小标题。
        const containers = __fushiTocSenseContainers(senses);
        const inside = (el) => { for (let n = el; n; n = n.parentNode) if (containers.has(n)) return true; return false; };
        headings = headings.filter((h) => h.posLine ? !senses.some((s) => __fushiTocContains(s.el, h.el)) : !inside(h.el));
    }
    if (sections.length) {
        // 大类之后仍有自己的小标题（短语动词逐条列在后面）：照样分组，不全堆进最后一个大类。
        const first = sections[0].index;
        headings = [...sections.map((s) => ({ label: s.title, el: s.el, index: s.index })),
            ...headings.filter((h) => !h.posLine && h.index > first && !sections.some((s) => __fushiTocContains(s.el, h.el)))];
    }
    // 编号下面还有整行加粗的「a. …」「b. …」：编号当组名，字母行当组员。
    const lettered = sections.length ? [] : records.filter((rec) => !rec.run && rec.bold && /^[a-z][.．]\s*\S/.test(rec.norm) && rec.norm.length <= 60 && !inDetails(rec.el));
    if (lettered.length >= 2 && senses.length >= 1 && senses.every((s) => records[s.at].bold)) {
        const groups = senses.map((s) => ({ label: s.title, el: s.el, index: s.index }));
        senses = lettered.map((rec) => ({ label: __fushiTocClip(rec.norm), el: rec.el, index: rec.index, category: '' }));
        return { senses, headings: groups };
    }
    if (!sections.length && senses.length >= 2) {
        const kanji = __fushiTocKanjiGroups(records);
        headings = headings.filter((h) => !kanji.some((k) => k.index === h.index)).concat(kanji);
        headings = headings.concat(__fushiTocRestartHeadings(records, senses, headings, inDetails));
    }
    return { senses, headings };
}

function __fushiTocFromLayout(scan) {
    const collected = __fushiTocCollect(scan);
    const senses = collected.senses;
    let headings = collected.headings;
    // 搭配词典：全大写行（VERB + RUN、PREPOSITION）是组名，下面的加粗行是组员。
    const isCaps = (h) => /^[A-Z][A-Z +/.,…-]{2,}$/.test(h.label);
    const capsCount = headings.filter(isCaps).length;
    if (capsCount >= 2 && headings.length > capsCount * 1.5 && senses.length < headings.length) {
        const nodes = [];
        let group = null;
        for (const h of [...headings, ...senses].sort((a, b) => a.index - b.index)) {
            const node = { label: h.label, el: h.el, pos: h.pos || __fushiTocPosOf(h.label), children: [] };
            const top = isCaps(h) || h.posLine || !!h.num;
            if (top || !group) nodes.push(node); else { group.children.push(node); group.count = group.children.length; }
            if (top) group = isCaps(h) ? node : null;
        }
        return nodes.slice(0, FUSHI_TOC_MAX_NODES);
    }
    const leaf = (s) => ({ label: s.label, el: s.el, pos: __fushiTocPosOf(s.category || ''), children: [] });
    if (senses.length >= 2) {
        const withCategory = senses.filter((s) => s.category);
        const categories = [...new Set(withCategory.map((s) => s.category))];
        if (!headings.length && categories.length >= 2 && withCategory.length >= senses.length * 0.6) {
            // 按出现的标签归组并计数（N-COUNT / PHRASE / VERB、[類語] 这类）。
            const groups = new Map();
            let last = '';
            for (const s of senses) {
                const cat = s.category || last || categories[0];
                last = cat;
                if (!groups.has(cat)) groups.set(cat, []);
                groups.get(cat).push(s);
            }
            return [...groups].map(([cat, list]) => ({
                label: cat,
                el: list[0].el,
                pos: __fushiTocPosOf(cat),
                count: list.length,
                category: true,
                children: list.map(leaf),
            })).slice(0, FUSHI_TOC_MAX_NODES);
        }
        if (headings.length) {
            const nodes = [];
            const all = [...senses.map((s) => ({ s, index: s.index })), ...headings.map((h) => ({ h, index: h.index }))]
                .sort((a, b) => a.index - b.index);
            let group = null;
            for (const item of all) {
                if (item.h) {
                    // 「こと【琴・箏】」下一行才是「〔名〕」：词头行自己没有义项，两行合成一组。
                    if (group && !group.children.length && !group.line && item.h.posLine && __fushiTocIsPosWord(item.h.label.replace(/^[〔［(（【]|[〕］)）】]$/g, ''))) {
                        group.label = __fushiTocClip(group.label + ' ' + item.h.label);
                        group.pos = item.h.pos || group.pos;
                        continue;
                    }
                    group = { label: item.h.label, el: item.h.el, pos: item.h.pos || __fushiTocPosOf(item.h.label), children: [], line: item.h.posLine === true, group: true };
                    nodes.push(group);
                } else if (group) {
                    group.children.push(leaf(item.s));
                } else {
                    nodes.push(leaf(item.s));
                }
            }
            for (const n of nodes) if (n.children.length) n.count = n.children.length;
            // 词头行 / 总词性行下面紧跟更细的词性分组，自己一条义项也没有：不占一行。
            const firstFilled = nodes.findIndex((n) => n.children.length);
            return nodes.filter((n, i) => n.children.length || !n.group || !(n.line || i < firstFilled)).slice(0, FUSHI_TOC_MAX_NODES);
        }
        return senses.map(leaf).slice(0, FUSHI_TOC_MAX_NODES);
    }
    // 只写了词性、没有词头也没有释义的行（派生词的「noun」）：点了也不知道是什么。
    const named = headings.filter((h) => !(h.posLine && !h.tail && __fushiTocIsPosWord(h.label)));
    if (named.length >= 2) headings = named;
    if (headings.length < 2) {
        // 正文全折叠起来的词典：折叠条的标题就是目录。
        const folds = scan.records.filter((r) => r.el.tagName === 'SUMMARY' && r.norm && !/^\d+\s*(?:examples?|quotations?|件|例)$/i.test(r.norm));
        if (folds.length >= 2) return folds.slice(0, FUSHI_TOC_MAX_NODES).map((r) => ({ label: __fushiTocClip(r.norm), el: r.el, pos: __fushiTocPosOf(r.norm), children: [] }));
    }
    if (headings.length >= 2) {
        // 没有编号的词典（「vt. 拿, 取」一行一个词性）：只写词性等于没写，带上释义。
        return headings.map((h) => ({ label: h.tail ? __fushiTocClip(h.label + ' ' + h.tail) : h.label, el: h.el, pos: __fushiTocPosOf(h.label), children: [] }))
            .slice(0, FUSHI_TOC_MAX_NODES);
    }
    return null;
}

// 一本词典的目录：{ source: 'tags' | 'anchors' | 'layout' | '', nodes, flat, scan }。
function __fushiTocBuildBody(body, scanner) {
    const scanning = scanner || __fushiTocScanner(body);
    scanning.step();
    const scan = scanning.result;
    let source = '';
    let nodes = __fushiTocFromTags(body, scan);
    if (nodes) source = 'tags';
    if (!nodes) {
        nodes = __fushiTocFromAnchors(body, scan);
        if (nodes) source = 'anchors';
    }
    if (!nodes) {
        nodes = __fushiTocFromLayout(scan);
        if (nodes) source = 'layout';
    }
    nodes = nodes || [];
    const flat = [];
    const orderOf = (node) => {
        for (let n = node; n; n = n.parentNode) {
            if (scan.order.has(n)) return scan.order.get(n);
        }
        return Number.MAX_SAFE_INTEGER;
    };
    let id = 0;
    for (const n of nodes) {
        n.id = id++;
        n.parent = null;
        n.ctx = false;
        n.order = orderOf(n.el);
        flat.push(n);
        for (const c of n.children) {
            c.id = id++;
            c.parent = n;
            c.ctx = false;
            c.children = c.children || [];
            c.order = orderOf(c.el);
            flat.push(c);
        }
    }
    flat.sort((a, b) => a.order - b.order || (a.parent ? 1 : 0) - (b.parent ? 1 : 0));
    return { source, nodes, flat, scan };
}

// 短语与原句比对：短语按占位成分（sb / sth / ～ / 括号）切段，各段按顺序出现在原句里即算。
// 拉丁文按词边界找，词头那一段同时认本次查词的屈折形（matched，如 places）；短语至少两个词
// （拉丁文）或两个字（CJK），且不能就是词头本身。
function __fushiTocPhraseMatches(phrase, sentence, forms) {
    const p = String(phrase || '').toLowerCase().replace(/[‘’`]/g, "'").trim();
    if (!p || p.length > 80 || !sentence) return false;
    const parts = p.replace(FUSHI_TOC_PHRASE_GAP, '\u0000').split('\u0000')
        .map((s) => s.replace(/[\s,.;:!?"“”・·]+/g, ' ').trim())
        .filter(Boolean);
    if (!parts.length) return false;
    const joined = parts.join(' ');
    const latin = /[a-z]/.test(joined);
    const words = joined.split(/\s+/).filter(Boolean);
    if (latin ? words.length < 2 : joined.replace(/\s/g, '').length < 2) return false;
    const headForms = (forms || []).map((f) => String(f || '').toLowerCase()).filter(Boolean);
    if (headForms.includes(joined)) return false;
    const findWord = (needle, from) => {
        let at = sentence.indexOf(needle, from);
        while (at >= 0) {
            const before = at > 0 ? sentence[at - 1] : ' ';
            const after = sentence[at + needle.length] || ' ';
            if (!/[a-z0-9]/.test(before) && !/[a-z0-9]/.test(after)) return at;
            at = sentence.indexOf(needle, at + 1);
        }
        return -1;
    };
    let from = 0;
    for (const part of parts) {
        if (!latin) {
            const at = sentence.indexOf(part.replace(/\s+/g, ''), from);
            if (at < 0) return false;
            from = at + part.replace(/\s+/g, '').length;
            continue;
        }
        // 拉丁文：段内逐词找，词头那个词也认屈折形。
        for (const word of part.split(/\s+/)) {
            const candidates = headForms.includes(word) ? headForms : [word];
            let best = -1;
            let bestLen = 0;
            for (const c of candidates) {
                const at = findWord(c, from);
                if (at >= 0 && (best < 0 || at < best)) { best = at; bestLen = c.length; }
            }
            if (best < 0) return false;
            from = best + bestLen;
        }
    }
    return true;
}

// 黄点：节点词性 = 本次查词原形的词性，或节点范围内的加粗短语出现在原句里。
function __fushiTocApplyContext(toc, context) {
    if (!toc || !toc.flat.length) return;
    for (const n of toc.flat) { n.ctx = false; n.ctxReason = ''; }
    const pos = context && context.pos;
    const sentence = context && context.sentence;
    if (pos) {
        for (const n of toc.flat) {
            if (n.pos && n.pos === pos) { n.ctx = true; n.ctxReason = 'pos'; }
        }
    }
    if (sentence && toc.scan) {
        const ordered = toc.flat.slice().sort((a, b) => a.order - b.order);
        let k = -1;
        for (const rec of toc.scan.records) {
            while (k + 1 < ordered.length && ordered[k + 1].order <= rec.index) k++;
            if (k < 0) continue;
            for (const inl of rec.inlines) {
                if (!inl.bold) continue;
                if (__fushiTocPhraseMatches(inl.text, sentence, context.forms)) {
                    // 归到最深的那个节点（同一位置上叶子排在组后面）。
                    const node = ordered[k];
                    node.ctx = true;
                    node.ctxReason = 'phrase';
                    break;
                }
            }
        }
    }
    for (const n of toc.nodes) {
        if (n.children.some((c) => c.ctx)) n.ctxChild = true;
        else n.ctxChild = false;
    }
}

// 默认选中：与原句有关的节点里，短语命中优先于词性命中（更具体）；都没有就是当前位置。
function __fushiTocDefaultNode(toc) {
    if (!toc) return null;
    return toc.flat.find((n) => n.ctx && n.ctxReason === 'phrase') ||
        toc.flat.find((n) => n.ctx) || null;
}

// ---------- 词典块登记 ----------
var __fushiTocState = null;

function __fushiTocBlocks() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return [];
    const blocks = [];
    const entries = container.querySelectorAll('.entry');
    let entryOrdinal = 0;
    for (const entryEl of entries) {
        const rawIdx = entryEl.dataset ? entryEl.dataset.fushiEntryIdx : null;
        const entryIdx = rawIdx != null && rawIdx !== '' ? Number(rawIdx) : entryOrdinal;
        entryOrdinal++;
        const entry = window.lookupEntries && window.lookupEntries[entryIdx];
        const groups = entryEl.querySelectorAll('.glossary-section > .category-body > .glossary-group');
        for (const groupEl of groups) {
            const bodyEl = groupEl.querySelector('[data-dictionary]');
            const summaryEl = groupEl.querySelector('summary');
            if (!bodyEl || !summaryEl) continue;
            const dictName = bodyEl.getAttribute('data-dictionary') || '';
            blocks.push({
                key: entryIdx + '\u0000' + dictName,
                entryIdx,
                entryEl,
                entry,
                term: entry ? String(entry.expression || '') : '',
                dictName,
                displayName: __fushiDictDisplayName(dictName),
                groupEl,
                summaryEl,
                bodyEl,
            });
        }
    }
    return blocks;
}

function __fushiTocContextOf(block) {
    const entry = block.entry;
    const state = __fushiTocState;
    return {
        pos: __fushiTocLookupPos(entry),
        sentence: state && state.sentence ? state.sentence : '',
        forms: entry ? [entry.expression, entry.matched, entry.reading].filter(Boolean) : [],
    };
}

// 只读 DOM；位置条由调用方在一批都读完之后再写（__fushiTocDecorate）。
function __fushiTocBuild(block, scanner) {
    let toc;
    try {
        toc = __fushiTocBuildBody(block.bodyEl, scanner);
    } catch (e) {
        if (typeof window.__fushiReportCaughtError === 'function') window.__fushiReportCaughtError('toc.build', e);
        toc = { source: '', nodes: [], flat: [], scan: null };
    }
    __fushiTocApplyContext(toc, __fushiTocContextOf(block));
    block.groupEl.__fushiToc = toc;
    return toc;
}

function __fushiTocOf(block) {
    if (!block) return null;
    if (block.groupEl.__fushiToc) return block.groupEl.__fushiToc;
    const toc = __fushiTocBuild(block);
    __fushiTocDecorate(block, toc);
    return toc;
}

// 查词弹窗目录 + 内容内搜索总开关（BUG-6244：暂时隐藏，避免首次打开遍历 DOM 建目录卡顿与滚动粘顶错位）。
// 默认关闭；单测如需验证内部逻辑可显式置 window.__fushiTocFeatureEnabled = true。
// 注意函数名不可与 window.__fushiTocFeatureEnabled 同名，否则浏览器顶层作用域下赋值会覆盖函数自身。
function __fushiIsTocFeatureEnabled() {
    return window.__fushiTocFeatureEnabled === true;
}

// 样式表按 <html> 上的这个类给「范围外变暗」挂过渡。必须在正文进 DOM 之前挂好（renderPopup 开头）：
// 正文在场时再加，祖先选择器让整页几万个节点重算一次样式（实测约 1 秒）。
function __fushiTocSyncEnabledClass() {
    const root = document.documentElement;
    if (root && root.classList) root.classList.toggle('fushi-toc-enabled', __fushiIsTocFeatureEnabled());
}

// 原句：宿主声明接得出当前句时问一次（与「复制当前句」同一来源，不写剪贴板）；应用外查词窗
// 的源文本条直接有字。拿不到就只有词性规则。
function __fushiTocLoadSentence(generation) {
    const state = __fushiTocState;
    if (!state || state.sentenceRequested) return;
    state.sentenceRequested = true;
    const apply = (text) => {
        if (!__fushiTocState || __fushiTocState.generation !== generation) return;
        const s = String(text || '').toLowerCase().replace(/[‘’`]/g, "'").replace(/\s+/g, ' ').trim();
        if (!s) return;
        __fushiTocState.sentence = s;
        for (const block of __fushiTocBlocks()) {
            const toc = block.groupEl.__fushiToc;
            if (!toc) continue;
            __fushiTocApplyContext(toc, __fushiTocContextOf(block));
        }
    };
    __fushiFetchLookupSentence().then(apply);
}

// 首屏渲染完成后空闲时建：每个空闲片最多扫 8 ms（requestIdleCallback 给的剩余时间更短就按
// 它），超时就让出，下一片从停下的那一块接着扫（一本之内也能停）。位置条等全部扫完
// 再一次写进去。
const FUSHI_TOC_IDLE_BUDGET_MS = 8;

function __fushiTocSchedule() {
    if (!__fushiIsTocFeatureEnabled()) return;
    __fushiTocSyncEnabledClass();
    const generation = window._renderGeneration;
    if (!__fushiTocState || __fushiTocState.generation !== generation) {
        __fushiTocState = { generation, sentence: '', sentenceRequested: false };
    }
    __fushiTocWatchScroll();
    __fushiTocLoadSentence(generation);
    // 搜索条在长词条分块渲染期间就开了：后续块（含往已有词典块里追加的分块）到齐后，
    // 文字流缓存作废、按新正文重算命中，停在原来那处。
    const find = __fushiFind;
    if (find) {
        find.flowGen++;
        if (find.query) {
            __fushiFindRun({ keepIndex: true });
        } else {
            find.blocks = __fushiTocBlocks();
            __fushiFindUpdateBar();
        }
    }
    __fushiTocState.blocks = null;
    if (__fushiTocState.pending) return;
    __fushiTocState.pending = true;
    const whenIdle = typeof requestIdleCallback === 'function'
        ? (fn) => requestIdleCallback(fn, { timeout: 800 })
        : (fn) => setTimeout(fn, 48);
    // 总目录菜单开着、还有行在等：不等空闲时段，让出一次主线程就接着扫（渲染尾批还没完时
    // 没有可扫的，照旧等空闲）。菜单刚打开时由 kick 改排，先前排下的那次作废。
    let ticket = 0;
    const next = () => {
        const mine = ++ticket;
        const run = (deadline) => { if (mine === ticket) step(deadline); };
        if (__fushiTocMenuWaiting() && !window._renderInProgress) scheduleRenderTail(run);
        else whenIdle(run);
    };
    __fushiTocState.kick = next;
    const now = () => (typeof performance !== 'undefined' && performance.now ? performance.now() : Date.now());
    let queue = [];
    let scanner = null;
    const built = [];
    const step = (deadline) => {
        const state = __fushiTocState;
        if (!state || state.generation !== generation || generation !== window._renderGeneration) return;
        if (window._renderInProgress) { next(); return; }
        const menuWaiting = __fushiTocMenuWaiting();
        // 用户正在双指/滚轮滑动且总目录菜单未打开时让出主线程，绝不在 144Hz 滚动帧里扫整树 getComputedStyle。
        if (!menuWaiting &&
            typeof window.__fushiIsUserScrollingNow === 'function' &&
            window.__fushiIsUserScrollingNow()) {
            setTimeout(next, 200);
            return;
        }
        const until = now() + FUSHI_TOC_IDLE_BUDGET_MS;
        // 空闲额度最多 50 ms，全用掉的话这期间的点按 / 滚动要等：两个上限取小的。
        const timeLeft = deadline && typeof deadline.timeRemaining === 'function' && !deadline.didTimeout
            ? () => now() < until && deadline.timeRemaining() > 1
            : () => now() < until;
        // 本片建好的，片末一次写进开着的菜单（片内只读不写）。
        const fresh = [];
        const flushed = [];
        const flushBuilt = () => {
            while (built.length) {
                const b = built.shift();
                __fushiTocDecorate(b, b.groupEl.__fushiToc);
                flushed.push(b);
            }
            if (flushed.length) {
                state.blocks = __fushiTocBlocks();
                __fushiTocUpdateCrumbs();
            }
        };
        const pause = () => { __fushiTocMenuFill(fresh); next(); };
        for (;;) {
            if (!queue.length) {
                const unbuilt = __fushiTocBlocks().filter((b) => !b.groupEl.__fushiToc);
                if (!unbuilt.length) break;
                // 目录菜单未打开时只扫已渲染词条，不碰 content-visibility:auto 跳过中的屏外词条
                // （否则 getComputedStyle 会把几万个屏外节点强行算样式，击穿 BUG-3274 按需渲染）。
                // 屏外词条滚进视口或空闲预热解冻时经 __fushiTocNotifyEntryRendered 续扫；用户点开总目录时
                // menuWaiting 为真，经 kick 立即全量扫完。
                queue = menuWaiting
                    ? unbuilt
                    : unbuilt.filter((b) => !(b.entryEl && b.entryEl.__fushiRenderSkipped === true));
                if (!queue.length) {
                    flushBuilt();
                    __fushiTocMenuFill(fresh);
                    state.pending = false;
                    state.deferredLazy = true;
                    return;
                }
            }
            const block = queue[0];
            // 目录菜单先开的话这一本可能已经建好了。
            if (!block.groupEl.__fushiToc) {
                if (!scanner) scanner = __fushiTocScanner(block.bodyEl);
                if (!scanner.step(timeLeft)) { pause(); return; }
                __fushiTocBuild(block, scanner);
                built.push(block);
                fresh.push(block);
            }
            scanner = null;
            queue.shift();
            if (!timeLeft()) { pause(); return; }
        }
        for (const block of built) __fushiTocDecorate(block, block.groupEl.__fushiToc);
        __fushiTocMenuFill(fresh);
        state.pending = false;
        state.deferredLazy = false;
        state.blocks = __fushiTocBlocks();
        __fushiTocUpdateCrumbs();
    };
    next();
}

window.__fushiTocNotifyEntryRendered = function () {
    const state = __fushiTocState;
    if (!state || state.generation !== window._renderGeneration) return;
    if (!state.pending && state.deferredLazy) {
        state.deferredLazy = false;
        __fushiTocSchedule();
    }
};

// 换词（renderPopup）：菜单、搜索条属于上一轮结果，一律收掉。
function __fushiTocReset() {
    __fushiLemma = null;
    __fushiTocCloseMenu();
    __fushiFindClose({ keepPosition: false });
    __fushiTocState = null;
}

// ---------- 标题行位置条 ----------
function __fushiTocNodePath(node) {
    if (!node) return '';
    return node.parent ? node.parent.label + ' › ' + node.label : node.label;
}

function __fushiTocDecorate(block, toc) {
    const summary = block.summaryEl;
    let crumb = summary.__fushiTocCrumb ||
        (summary.querySelector ? summary.querySelector('.fushi-toc-crumb') : null);
    if (!toc.flat.length) {
        if (crumb) crumb.remove();
        summary.__fushiTocCrumb = null;
        return;
    }
    // 标题行多了位置条：词典名不再折行挤成几截，由位置条先让（见 popup.css）。
    if (summary.classList) summary.classList.add('fushi-toc-labelled');
    if (!crumb) {
        crumb = el('span', { className: 'fushi-toc-crumb' });
        crumb.setAttribute('role', 'button');
        crumb.setAttribute('aria-haspopup', 'menu');
        crumb.setAttribute('aria-expanded', 'false');
        crumb.title = __fushiTocText('DictMenuTitle', 'Contents of {name}', { name: block.displayName });
        crumb.appendChild(el('span', { className: 'fushi-toc-crumb-text' }));
        crumb.appendChild(el('span', { className: 'fushi-toc-crumb-caret', 'aria-hidden': 'true' }));
        // 不让按下进入 <summary> 的长按选词典 / 开合，也不让节点拿鼠标焦点（BUG-2447）。
        const swallow = (e) => { if (e) e.stopPropagation(); };
        crumb.addEventListener('mousedown', (e) => { swallow(e); if (e && e.button === 0) e.preventDefault(); });
        crumb.addEventListener('touchstart', swallow, { passive: true });
        crumb.addEventListener('touchend', swallow);
        crumb.addEventListener('click', (e) => {
            if (e) { e.preventDefault(); e.stopPropagation(); }
            const fresh = __fushiTocBlocks().find((b) => b.groupEl === block.groupEl) || block;
            __fushiTocOpenDictMenu(fresh, crumb);
        });
        const name = summary.querySelector('.dict-name');
        if (name && name.nextSibling) summary.insertBefore(crumb, name.nextSibling);
        else summary.appendChild(crumb);
        if (__fushiPopupReducedMotion()) crumb.classList.add('no-motion');
    }
    summary.__fushiTocCrumb = crumb;
    crumb.__fushiTocCurrent = null;
    __fushiTocSetCrumb(crumb, toc.flat[0]);
}

function __fushiTocSetCrumb(crumb, node) {
    if (!crumb || crumb.__fushiTocCurrent === node) return;
    crumb.__fushiTocCurrent = node;
    const text = crumb.querySelector('.fushi-toc-crumb-text');
    if (text) text.textContent = __fushiTocNodePath(node);
}

// 滚动容器的可见区（getBoundingClientRect 空间）。文档滚动时底边按宿主注入的可见高度与
// visualViewport（手机软键盘弹起）收缩，免得把目标滚到键盘下面。
function __fushiTocViewport(scroller) {
    let top = 0;
    let bottom = __fushiVisibleViewportHeight();
    if (!__fushiIsDocScroller(scroller) && typeof scroller.getBoundingClientRect === 'function') {
        const r = __fushiClientRect(scroller);
        top = r.top;
        bottom = r.bottom;
    }
    const vv = window.visualViewport;
    if (vv && vv.height > 0) bottom = Math.min(bottom, (vv.offsetTop || 0) + vv.height);
    return { top, bottom };
}

// 滚动量（scrollTop / scrollBy / scrollHeight）的 1 单位 = 几个客户区（视觉）px：文档
// 自己滚时视口滚动框就按视觉 px 计；扩展里滚的是带 zoom 的 shadow 宿主，按未乘 zoom 的
// layout px 计（Chromium 实测）。
function __fushiTocScrollUnit(scroller) {
    return __fushiIsDocScroller(scroller) ? 1 : __fushiPopupContentZoom();
}

// 吸顶词条头的高（layout px）。
function __fushiTocHeadOffset() {
    return __fushiHeadHeight() / (__fushiPopupContentZoom() || 1);
}

// 词条头上面粘着的条的总高（layout px）：跳转条那一行（画在网页里时）+ 搜索条（开着时）。
function __fushiTopBarsHeight() {
    const bar = __fushiFind && __fushiFind.bar;
    return __fushiNavRowHeight() + (bar && bar.isConnected ? __fushiElementLayoutHeight(bar) : 0);
}

// 词条头之外粘着的层的总高（layout px）：上面那些条 + 本词典的标题行。
function __fushiTocStickyOffset(block) {
    const barH = __fushiTopBarsHeight();
    const head = block && block.summaryEl ? (block.summaryEl.offsetHeight || 0) : 0;
    return barH + head;
}

function __fushiTocUpdateCrumbs(fromScroll) {
    // 每个滚动帧都来：建完目录后的登记表直接复用（有新块到达时 __fushiTocSchedule 作废它）。
    const blocks = (__fushiTocState && __fushiTocState.blocks) || __fushiTocBlocks();
    if (!blocks.length) return;
    const scroller = __fushiPopupScroller();
    const view = __fushiTocViewport(scroller);
    const z = __fushiPopupContentZoom();
    // 滚动事件已由 __fushiOnStickyScroll 在同一 rAF 帧内调过 __fushiUpdateStuckHeaders，不重复扫第二遍。
    if (!fromScroll) __fushiUpdateStuckHeaders();
    // 先读完全部几何再改文字：边读边写会让每张卡都重新排版一次。
    // 严禁对 content-visibility:auto 仍处于 skipped 的屏外词条读 getBoundingClientRect，否则每帧都会
    // 强制整页几万个节点同步排版（BUG-3274 回归点）；并先按外层 .entry 整块剔除视口外的词条。
    const updates = [];
    let lastEntryEl = null;
    let lastEntryVisible = true;
    for (const block of blocks) {
        const entryEl = block.entryEl;
        if (entryEl && entryEl.__fushiRenderSkipped === true) continue;
        const toc = block.groupEl.__fushiToc;
        if (!toc || !toc.flat.length || !block.groupEl.open) continue;
        const crumb = block.summaryEl.__fushiTocCrumb ||
            (block.summaryEl.querySelector ? block.summaryEl.querySelector('.fushi-toc-crumb') : null);
        if (!crumb) continue;
        block.summaryEl.__fushiTocCrumb = crumb;
        if (entryEl && entryEl !== lastEntryEl) {
            lastEntryEl = entryEl;
            const er = typeof entryEl.getBoundingClientRect === 'function'
                ? __fushiClientRect(entryEl)
                : null;
            lastEntryVisible = !er || (er.top === 0 && er.bottom === 0) ||
                (er.bottom >= view.top && er.top <= view.bottom);
        }
        if (!lastEntryVisible) continue;
        const g = __fushiClientRect(block.groupEl);
        if (g.bottom < view.top || g.top > view.bottom) continue;
        const line = Math.max(view.top, g.top) + (__fushiTocHeadOffset() + __fushiTocStickyOffset(block)) * z + 2 * z;
        const flat = toc.flat;
        // 节点按文档序排，同一张卡里纵坐标单调：二分找最后一个起点在线上方的节点。
        let lo = 0;
        let hi = flat.length - 1;
        let found = 0;
        while (lo <= hi) {
            const mid = (lo + hi) >> 1;
            const r = __fushiClientRect(flat[mid].el);
            if (r.top <= line) { found = mid; lo = mid + 1; } else hi = mid - 1;
        }
        updates.push([crumb, flat[found]]);
    }
    for (const [crumb, node] of updates) __fushiTocSetCrumb(crumb, node);
}

var __fushiTocScrollRaf = 0;
function __fushiTocOnScroll(e) {
    if (__fushiTocMenu && e && e.target && __fushiTocMenu.menu &&
        (e.target === __fushiTocMenu.menu || __fushiTocContains(__fushiTocMenu.menu, e.target))) return;
    if (__fushiTocMenu && !__fushiTocMenu.keepOnScroll) __fushiTocCloseMenu();
    if (__fushiTocScrollRaf || typeof requestAnimationFrame !== 'function') return;
    __fushiTocScrollRaf = requestAnimationFrame(() => {
        __fushiTocScrollRaf = 0;
        __fushiTocUpdateCrumbs(true);
    });
}

function __fushiTocWatchScroll() {
    if (typeof window.addEventListener === 'function' && !window.__fushiTocScrollWatched) {
        window.__fushiTocScrollWatched = true;
        window.addEventListener('scroll', __fushiTocOnScroll, { capture: true, passive: true });
        window.addEventListener('resize', () => __fushiTocCloseMenu());
        if (window.visualViewport && typeof window.visualViewport.addEventListener === 'function') {
            window.visualViewport.addEventListener('resize', __fushiFindKeepCurrentVisible);
        }
        // 展开 / 收起一本词典：位置条跟着重算（toggle 不冒泡，捕获阶段收）。
        if (typeof document.addEventListener === 'function') {
            document.addEventListener('toggle', __fushiTocOnToggle, true);
        }
    }
    const rootNode = __fushiRootNode();
    if (rootNode && rootNode !== document && !rootNode.__fushiTocScrollWatched &&
        typeof rootNode.addEventListener === 'function') {
        rootNode.__fushiTocScrollWatched = true;
        rootNode.addEventListener('scroll', __fushiTocOnScroll, { capture: true, passive: true });
        rootNode.addEventListener('toggle', __fushiTocOnToggle, true);
    }
}

function __fushiTocOnToggle(e) {
    const t = e && e.target;
    if (!t || !t.classList || !t.classList.contains('glossary-group')) return;
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(__fushiTocUpdateCrumbs);
}

// ---------- 跳转 ----------
function __fushiTocEnsureVisible(target) {
    // 折起的词典先展开；按需渲染的切块 / 尾批词条先转回普通渲染，免得按预估高度跳偏。
    for (let n = target; n; n = n.parentElement) {
        if (n.tagName === 'DETAILS' && !n.open) n.open = true;
        if (n.classList && n.classList.contains('fushi-lazy-chunk')) __fushiReleaseLazyChunk(n);
        if (n.classList && n.classList.contains('fushi-lazy-entry')) __fushiUnlazyEntry(n);
        if (n.classList && n.classList.contains('fushi-find-folded')) __fushiFindUnfoldEl(n);
    }
}

function __fushiTocScrollTo(target, offset, opts) {
    if (!target || typeof target.getBoundingClientRect !== 'function') return;
    const scroller = __fushiPopupScroller();
    const view = __fushiTocViewport(scroller);
    const rect = __fushiClientRect(target);
    // 词条头总粘在最上面，落点一律再让开它（跳到词条本身时它就是词条的头，不让）。
    const headOffset = target.classList && target.classList.contains('entry') ? 0 : __fushiTocHeadOffset();
    const top = ((offset || 0) + headOffset) * __fushiPopupContentZoom();
    const align = opts && opts.align === 'center';
    let delta = rect.top - view.top - top - 6;
    if (align) delta = rect.top - view.top - Math.max(top, (view.bottom - view.top) / 3);
    delta /= __fushiTocScrollUnit(scroller);
    if (Math.abs(delta) < 1) return;
    __fushiBeginReadingJump();
    // 改宽后的守位期里，途中的内容一滚到就从占位换成真实高度，平滑滚动走完的是旧距离、停不到
    // 目标上：这时瞬时跳到，再以目标为阅读位置守住。
    const instant = __fushiRelazySettling || __fushiPopupReducedMotion() || !!(opts && opts.instant);
    const host = __fushiIsDocScroller(scroller) ? window : scroller;
    try {
        host.scrollBy({ top: delta, behavior: instant ? 'instant' : 'smooth' });
    } catch (_) {
        scroller.scrollTop += delta;
    }
    if (instant) __fushiAnchorJumpTarget((opts && opts.anchorEl) || target);
}

function __fushiTocFlash(target) {
    let box = target;
    // 空锚点没有盒子：闪它所在的块。
    while (box && box.parentElement && typeof box.getBoundingClientRect === 'function') {
        const r = box.getBoundingClientRect();
        if (r.height > 0 && r.width > 0) break;
        box = box.parentElement;
    }
    if (!box || !box.classList || __fushiPopupReducedMotion()) return;
    box.classList.remove('fushi-toc-flash');
    void box.offsetWidth;
    box.classList.add('fushi-toc-flash');
    setTimeout(() => { if (box.classList) box.classList.remove('fushi-toc-flash'); }, 1300);
}

function __fushiTocJump(block, node) {
    const target = node ? node.el : block.groupEl;
    __fushiTocEnsureVisible(target);
    const go = () => {
        __fushiTocScrollTo(target, node ? __fushiTocStickyOffset(block) : __fushiTopBarsHeight());
        __fushiTocFlash(node ? target : block.groupEl);
        const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
        if (crumb && node) __fushiTocSetCrumb(crumb, node);
    };
    // 展开 / 转回普通渲染后的几何下一帧才准。
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => requestAnimationFrame(go));
    else go();
}

// ---------- 菜单（单本目录 / 总目录 / 搜索范围共用） ----------
var __fushiTocMenu = null;

function __fushiTocSkinOf(node) {
    const html = document.documentElement;
    const container = __fushiContainer();
    const has = (cls) => (html && html.classList && html.classList.contains(cls)) ||
        !!(container && container.classList && container.classList.contains(cls));
    if (has('eink')) node.classList.add('is-eink');
    else if (has('fushi-apple')) node.classList.add('is-apple');
    else if (has('fushi-m3e')) node.classList.add('is-m3e');
    if (has('fushi-touch')) node.classList.add('is-touch');
    if (__fushiPopupReducedMotion()) node.classList.add('no-motion');
}

function __fushiTocCloseMenu() {
    const state = __fushiTocMenu;
    if (!state) return;
    __fushiTocMenu = null;
    __fushiReserveMenuRoom(0);
    document.removeEventListener('pointerdown', state.onDocPointerDown, true);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    if (state.anchor && state.anchor.setAttribute) state.anchor.setAttribute('aria-expanded', 'false');
    const menu = state.menu;
    menu.classList.remove('visible');
    setTimeout(() => { if (menu.parentNode) menu.parentNode.removeChild(menu); }, 180);
}

// 弹窗可见高度变了：开着的菜单按新的空间重摆。
function __fushiReplaceOpenMenu() {
    if (__fushiTocMenu) __fushiTocPositionMenu(__fushiTocMenu.menu, __fushiTocMenu.anchor);
    else __fushiPlaceMoreMenu();
}

function __fushiTocMenuItems(menu) {
    return Array.from(menu.querySelectorAll('.fushi-toc-row[data-focusable="1"]'));
}

function __fushiTocMenuFocus(menu, row) {
    if (!row) return;
    for (const r of __fushiTocMenuItems(menu)) r.setAttribute('tabindex', r === row ? '0' : '-1');
    try { row.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    // 只滚菜单自身，不带动背后的弹窗。
    const list = menu.querySelector('.fushi-toc-list') || menu;
    if (typeof row.offsetTop === 'number' && list.clientHeight) {
        const top = row.offsetTop - list.offsetTop;
        if (top < list.scrollTop) list.scrollTop = top - 8;
        else if (top + row.offsetHeight > list.scrollTop + list.clientHeight) list.scrollTop = top + row.offsetHeight - list.clientHeight + 8;
    }
    if (__fushiTocMenu) __fushiTocMenu.focused = row;
}

function __fushiTocMenuMove(step) {
    const state = __fushiTocMenu;
    if (!state) return false;
    const items = __fushiTocMenuItems(state.menu);
    if (!items.length) return false;
    const at = items.indexOf(state.focused);
    const next = items[at < 0 ? (step > 0 ? 0 : items.length - 1) : Math.max(0, Math.min(items.length - 1, at + step))];
    __fushiTocMenuFocus(state.menu, next);
    return true;
}

function __fushiTocMenuKeyDown(e) {
    const state = __fushiTocMenu;
    if (!state) return;
    const items = __fushiTocMenuItems(state.menu);
    const at = items.indexOf(state.focused);
    const row = at >= 0 ? items[at] : null;
    switch (e.key) {
        case 'ArrowDown': __fushiTocMenuMove(1); break;
        case 'ArrowUp': __fushiTocMenuMove(-1); break;
        case 'Home': __fushiTocMenuFocus(state.menu, items[0]); break;
        case 'End': __fushiTocMenuFocus(state.menu, items[items.length - 1]); break;
        case 'ArrowRight':
            if (row && row.__fushiToggle && row.getAttribute('aria-expanded') === 'false') row.__fushiToggle(true);
            break;
        case 'ArrowLeft':
            if (row && row.__fushiToggle && row.getAttribute('aria-expanded') === 'true') row.__fushiToggle(false);
            else if (row && row.__fushiParentRow) __fushiTocMenuFocus(state.menu, row.__fushiParentRow);
            break;
        case 'Enter':
        case ' ':
            if (row && row.__fushiActivate) row.__fushiActivate();
            break;
        case 'Escape':
        case 'Esc':
        case 'Tab':
            __fushiTocCloseMenu();
            break;
        default:
            return;
    }
    e.preventDefault();
    e.stopPropagation();
}

// 菜单行：{ kind: 'header' | 'item' | 'action' | 'sep', label, level, meta, chip, chipGuess,
//          ctx, current, expandable, expanded, onActivate, onToggle, kbd, children }
function __fushiTocRenderRows(list, rows, parentRow) {
    for (const spec of rows) {
        if (spec.kind === 'sep') {
            list.appendChild(el('div', { className: 'fushi-toc-sep', role: 'separator' }));
            continue;
        }
        const row = el('div', { className: 'fushi-toc-row fushi-toc-' + spec.kind });
        if (spec.kind === 'header') {
            row.setAttribute('role', 'presentation');
        } else {
            row.setAttribute('role', 'menuitem');
            row.setAttribute('data-focusable', '1');
            row.setAttribute('tabindex', '-1');
        }
        if (spec.level) row.classList.add('level-' + spec.level);
        if (spec.ctx) row.classList.add('is-ctx');
        if (spec.ctxChild) row.classList.add('has-ctx');
        if (spec.current) { row.classList.add('is-current'); row.setAttribute('aria-current', 'true'); }
        if (spec.dim) row.classList.add('is-dim');
        if (spec.icon) row.appendChild(el('span', { className: 'fushi-toc-icon', innerHTML: iconSvg(spec.icon) }));
        if (spec.kind !== 'header') row.appendChild(el('span', { className: 'fushi-toc-dot', 'aria-hidden': 'true' }));
        row.appendChild(el('span', { className: 'fushi-toc-label', textContent: spec.label }));
        if (spec.chip) {
            const chip = el('span', { className: 'fushi-toc-chip' + (spec.chipGuess ? ' is-guess' : ''), textContent: spec.chip });
            row.appendChild(chip);
        }
        if (spec.meta) row.appendChild(el('span', { className: 'fushi-toc-meta', textContent: spec.meta }));
        if (spec.kbd && !document.documentElement.classList.contains('fushi-touch')) {
            row.appendChild(el('kbd', { className: 'fushi-toc-kbd', textContent: spec.kbd }));
        }
        if (spec.ctx) row.title = __fushiTocText('ContextHint', 'Related to the sentence');
        let childBox = null;
        if (spec.expandable) {
            const caret = el('span', { className: 'fushi-toc-expander', 'aria-hidden': 'true' });
            row.appendChild(caret);
            row.setAttribute('aria-expanded', spec.expanded ? 'true' : 'false');
            childBox = el('div', { className: 'fushi-toc-children', role: 'group' });
            const fill = () => {
                if (childBox.__filled) return;
                childBox.__filled = true;
                __fushiTocRenderRows(childBox, typeof spec.children === 'function' ? spec.children() : (spec.children || []), row);
            };
            row.__fushiToggle = (open) => {
                const want = open === undefined ? row.getAttribute('aria-expanded') !== 'true' : !!open;
                if (want) fill();
                row.setAttribute('aria-expanded', want ? 'true' : 'false');
                childBox.classList.toggle('is-open', want);
            };
            caret.addEventListener('click', (e) => { e.stopPropagation(); row.__fushiToggle(); });
            if (spec.expanded) { fill(); childBox.classList.add('is-open'); }
        }
        if (spec.onActivate || spec.expandable) {
            row.__fushiActivate = () => {
                if (spec.onActivate) spec.onActivate();
                else row.__fushiToggle();
            };
            row.addEventListener('click', (e) => { e.stopPropagation(); row.__fushiActivate(); });
        }
        row.__fushiParentRow = parentRow || null;
        row.__fushiSpec = spec;
        list.appendChild(row);
        if (childBox) list.appendChild(childBox);
    }
}

function __fushiTocPositionMenu(menu, anchor, maxWidth = 400) {
    const s = menu.style;
    __fushiMenuHoldStill(menu);
    s.maxHeight = '';
    s.right = 'auto';
    s.bottom = 'auto';
    s.left = '0px';
    s.top = '0px';
    const origin = menu.getBoundingClientRect();
    s.left = '100px';
    s.top = '100px';
    const probe = menu.getBoundingClientRect();
    const sx = (probe.left - origin.left) / 100 || 1;
    const sy = (probe.top - origin.top) / 100 || 1;
    s.left = '0px';
    s.top = '0px';
    const bounds = audioMenuBounds(menu, origin);
    const margin = 8;
    s.maxWidth = Math.max(200, Math.min(maxWidth * sx, bounds.right - bounds.left - margin * 2) / sx) + 'px';
    const size = menu.getBoundingClientRect();
    const a = anchor && typeof anchor.getBoundingClientRect === 'function'
        ? anchor.getBoundingClientRect()
        : { left: bounds.left + margin, right: bounds.right - margin, top: bounds.top, bottom: bounds.top + 4 };
    const place = computeAudioMenuPlacement(a, size.width, size.height, bounds, 6, margin);
    const container = __fushiContainer();
    if (size.height > place.maxHeight + 0.5 && container) {
        __fushiReserveMenuRoom((a.bottom + 6 + size.height + margin - container.getBoundingClientRect().top) / sy);
    }
    s.maxHeight = (place.maxHeight / sy) + 'px';
    s.left = ((place.left - origin.left) / sx) + 'px';
    s.top = ((place.top - origin.top) / sy) + 'px';
    s.transformOrigin = (place.originX / sx) + 'px ' + (place.placement === 'below' ? '0' : '100%');
    __fushiMenuRelease(menu);
    menu.dataset.placement = place.placement;
}

function __fushiTocOpenMenu(anchor, spec) {
    __fushiTocCloseMenu();
    if (typeof __fushiHideButtonTip === 'function') __fushiHideButtonTip();
    const menu = el('div', { className: 'fushi-toc-menu' });
    menu.setAttribute('role', 'menu');
    if (spec.ariaLabel) menu.setAttribute('aria-label', spec.ariaLabel);
    applyAudioMenuTheme(menu);
    __fushiTocSkinOf(menu);
    if (spec.title) {
        const head = el('div', { className: 'fushi-toc-title' });
        head.appendChild(el('span', { className: 'fushi-toc-title-text', textContent: spec.title }));
        if (spec.titleChip) head.appendChild(el('span', { className: 'fushi-toc-chip' + (spec.titleChipGuess ? ' is-guess' : ''), textContent: spec.titleChip }));
        menu.appendChild(head);
    }
    const list = el('div', { className: 'fushi-toc-list' });
    menu.appendChild(list);
    __fushiTocRenderRows(list, spec.rows, null);
    if (spec.footer && spec.footer.length) {
        menu.appendChild(el('div', { className: 'fushi-toc-sep', role: 'separator' }));
        const foot = el('div', { className: 'fushi-toc-foot' });
        __fushiTocRenderRows(foot, spec.footer, null);
        menu.appendChild(foot);
    }
    menu.addEventListener('keydown', __fushiTocMenuKeyDown);
    menu.addEventListener('click', (e) => e.stopPropagation());
    menu.addEventListener('contextmenu', (e) => { e.preventDefault(); e.stopPropagation(); });
    menu.addEventListener('focusin', (e) => {
        const row = e.target && e.target.closest ? e.target.closest('.fushi-toc-row[data-focusable="1"]') : null;
        if (row && __fushiTocMenu) __fushiTocMenu.focused = row;
    });
    __fushiAudioMenuMount().appendChild(menu);
    const onDocPointerDown = (e) => {
        const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
        if (path.includes(menu) || (anchor && path.includes(anchor)) || (__fushiTocMenu && path.includes(__fushiTocMenu.owner)) || __fushiTocContains(menu, e.target)) return;
        __fushiTocCloseMenu();
    };
    document.addEventListener('pointerdown', onDocPointerDown, true);
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    __fushiTocMenu = { menu, anchor, onDocPointerDown, focused: null, keepOnScroll: false, kind: spec.kind };
    if (anchor && anchor.setAttribute) anchor.setAttribute('aria-expanded', 'true');
    __fushiTocPositionMenu(menu, anchor);
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => menu.classList.add('visible'));
    else menu.classList.add('visible');
    const rows = __fushiTocMenuItems(menu);
    const initial = rows.find((r) => r.__fushiSpec && r.__fushiSpec.focus) || rows.find((r) => r.classList.contains('is-current')) || rows[0];
    __fushiTocMenuFocus(menu, initial);
    return menu;
}

function __fushiTocNodeRows(block, toc, current, onPick) {
    const rows = [];
    const counted = (n) => n.count && n.children.length
        ? __fushiTocText('ItemCount', '{count} items', { count: n.count }) : '';
    const def = __fushiTocDefaultNode(toc);
    for (const n of toc.nodes) {
        rows.push({
            kind: 'item', level: 1, label: n.label, meta: counted(n), ctx: n.ctx, ctxChild: n.ctxChild,
            current: n === current, focus: n === def,
            onActivate: () => onPick(n),
        });
        for (const c of n.children) {
            rows.push({
                kind: 'item', level: 2, label: c.label, ctx: c.ctx,
                current: c === current, focus: c === def,
                onActivate: () => onPick(c),
            });
        }
    }
    return rows;
}

function __fushiTocSourceLabel(source) {
    if (source === 'tags') return __fushiTocText('SourceTags', 'Dictionary tags');
    if (source === 'anchors') return __fushiTocText('SourceAnchors', 'Built-in structure');
    if (source === 'layout') return __fushiTocText('SourceLayout', 'Inferred from layout');
    return '';
}

function __fushiTocOpenDictMenu(block, anchor) {
    const toc = __fushiTocOf(block);
    if (!toc || !toc.flat.length) return false;
    const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
    const current = crumb ? crumb.__fushiTocCurrent : null;
    const pick = (node) => { __fushiTocCloseMenu(); __fushiTocJump(block, node); };
    __fushiTocOpenMenu(anchor || crumb || block.summaryEl, {
        kind: 'dict',
        title: __fushiTocText('DictMenuTitle', 'Contents of {name}', { name: block.displayName }),
        titleChip: __fushiTocSourceLabel(toc.source),
        titleChipGuess: toc.source === 'layout',
        ariaLabel: block.displayName,
        rows: __fushiTocNodeRows(block, toc, current, pick),
        footer: [{
            kind: 'action', icon: 'search',
            label: __fushiTocText('SearchInDict', 'Search in this dictionary…'),
            onActivate: () => {
                __fushiTocCloseMenu();
                __fushiFindOpen({ kind: 'dict', entryIdx: block.entryIdx, dictName: block.dictName });
            },
        }],
    });
    return true;
}

// 总目录里一本词典的一行。目录还没建好（block.groupEl.__fushiToc 不在）时先只有词典名，
// 点它照样能跳过去；建好后由 __fushiTocMenuFill 换成完整的一行。
function __fushiTocDictRow(block, expanded) {
    const toc = block.groupEl.__fushiToc;
    const jump = () => { __fushiTocCloseMenu(); __fushiTocJump(block, null); };
    if (!toc) {
        return { kind: 'item', level: 1, label: block.displayName, meta: '…', pendingGroup: block.groupEl, onActivate: jump };
    }
    const hasNodes = toc.flat.length > 0;
    return {
        kind: 'item', level: 1, label: block.displayName,
        meta: hasNodes ? String(toc.nodes.length) : __fushiTocText('NoStructure', 'No structure'),
        // 每本词典的目录从哪来（词典标签 / 自带结构 / 排版推测），推测的用另一种底色。
        chip: hasNodes ? __fushiTocSourceLabel(toc.source) : '',
        chipGuess: toc.source === 'layout',
        dim: !hasNodes,
        ctxChild: !!__fushiTocDefaultNode(toc),
        expandable: hasNodes,
        expanded,
        onActivate: jump,
        children: hasNodes ? () => {
            const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
            return __fushiTocNodeRows(block, toc, crumb ? crumb.__fushiTocCurrent : null,
                (node) => { __fushiTocCloseMenu(); __fushiTocJump(block, node); })
                .map((r) => Object.assign(r, { level: r.level + 1, focus: expanded && r.focus }));
        } : null,
    };
}

function __fushiTocHasDefault(block) {
    const toc = block.groupEl.__fushiToc;
    return !!(toc && __fushiTocDefaultNode(toc));
}

// 菜单立即打开，不等目录建完：大词条全部建完要一两秒（逐元素读计算样式），同步补建就是
// 点一下卡一两秒。没建好的行先占位，后台加急补。
function __fushiTocOpenAllMenu(anchor) {
    if (!__fushiIsTocFeatureEnabled()) return false;
    __fushiTocSyncEnabledClass();
    const blocks = __fushiTocBlocks();
    if (!blocks.length) return false;
    const multiEntry = new Set(blocks.map((b) => b.entryIdx)).size > 1;
    const rows = [{
        kind: 'action', icon: 'search',
        kbd: __fushiTocKeyHint('find'),
        label: __fushiTocText('SearchInContent', 'Search in content…'),
        onActivate: () => { __fushiTocCloseMenu(); __fushiFindOpen({ kind: 'all' }); },
    }, { kind: 'sep' }];
    let lastEntry = null;
    const waiting = new Map();
    // 默认展开第一本有「当前义项」的；它前面还有没建好的时先不展开，等补建时再定。
    const firstOpen = blocks.find((b) => !b.groupEl.__fushiToc || __fushiTocHasDefault(b));
    for (const block of blocks) {
        if (multiEntry && block.entryIdx !== lastEntry) {
            rows.push({ kind: 'header', label: block.term || '—' });
        }
        lastEntry = block.entryIdx;
        if (!block.groupEl.__fushiToc) waiting.set(block.groupEl, block);
        rows.push(__fushiTocDictRow(block, block === firstOpen && __fushiTocHasDefault(block)));
    }
    const menu = __fushiTocOpenMenu(anchor, {
        kind: 'all',
        title: __fushiTocText('AllMenuTitle', 'Contents'),
        ariaLabel: __fushiTocText('AllMenuTitle', 'Contents'),
        rows,
    });
    if (!waiting.size) return true;
    const state = __fushiTocMenu;
    state.waiting = waiting;
    state.initialFocus = state.focused;
    state.autoExpand = !!firstOpen && !firstOpen.groupEl.__fushiToc;
    state.blocks = blocks;
    // 用户已经在菜单里操作了，就不再替他展开、挪焦点。
    const touched = () => { state.autoExpand = false; };
    menu.addEventListener('pointerdown', touched, true);
    menu.addEventListener('wheel', touched, { capture: true, passive: true });
    menu.addEventListener('keydown', touched, true);
    if (__fushiTocState && __fushiTocState.pending) __fushiTocState.kick();
    else if (!window._renderInProgress) __fushiTocSchedule();
    return true;
}

function __fushiTocMenuWaiting() {
    return !!(__fushiTocMenu && __fushiTocMenu.waiting && __fushiTocMenu.waiting.size);
}

// 刚建好的几本写进开着的总目录菜单：整行替换，焦点与滚动位置不动。
function __fushiTocMenuFill(built) {
    if (!built.length || !__fushiTocMenuWaiting()) return;
    const state = __fushiTocMenu;
    const rowOf = new Map();
    for (const row of __fushiTocMenuItems(state.menu)) {
        if (row.__fushiSpec && row.__fushiSpec.pendingGroup) rowOf.set(row.__fushiSpec.pendingGroup, row);
    }
    let expandedRow = null;
    for (const { groupEl } of built) {
        const block = state.waiting.get(groupEl);
        const old = rowOf.get(groupEl);
        state.waiting.delete(groupEl);
        if (!block || !old) continue;
        const first = state.autoExpand
            ? state.blocks.find((b) => !b.groupEl.__fushiToc || __fushiTocHasDefault(b)) : null;
        const expand = first === block && __fushiTocHasDefault(block);
        const holder = el('div', {});
        __fushiTocRenderRows(holder, [__fushiTocDictRow(block, expand)], old.__fushiParentRow);
        const row = holder.children[0];
        for (const node of Array.from(holder.children)) old.parentNode.insertBefore(node, old);
        old.remove();
        if (state.focused === old) __fushiTocMenuFocus(state.menu, row);
        if (expand) { state.autoExpand = false; expandedRow = row; }
    }
    if (expandedRow) {
        __fushiTocPositionMenu(state.menu, state.anchor);
        if (state.focused === state.initialFocus) {
            const target = __fushiTocMenuItems(state.menu).find((r) => r.__fushiSpec && r.__fushiSpec.focus);
            __fushiTocMenuFocus(state.menu, target);
        }
    }
}

// 宿主顶栏按钮 / 词条头 ☰ / 弹窗动作 toc（默认 T、手柄 Select）：开关总目录。
window.fushiPopupToggleToc = function (anchor) {
    if (!__fushiIsTocFeatureEnabled()) return false;
    if (__fushiTocMenu && __fushiTocMenu.kind === 'all') { __fushiTocCloseMenu(); return true; }
    let a = anchor || null;
    if (!a) {
        const container = __fushiContainer();
        const button = container && container.querySelector
            ? container.querySelector('.entry-header.is-active .toc-button') : null;
        a = button ? __fushiHeadAnchorOf(button) : null;
        if (a && typeof a.getBoundingClientRect === 'function') {
            const r = a.getBoundingClientRect();
            if (!(r.width > 0)) a = null;
        }
    }
    return __fushiTocOpenAllMenu(a);
};

function buildTocButton() {
    const button = el('button', {
        className: 'inline-action-button ctx-adjust-button toc-button',
        onclick: (e) => {
            if (e) e.stopPropagation();
            window.fushiPopupToggleToc(__fushiHeadAnchorOf(button));
        },
    });
    button.setAttribute('aria-haspopup', 'menu');
    setButtonIcon(button, 'toc');
    if (__fushiPopupReducedMotion()) button.classList.add('no-motion');
    setInlineButtonTip(button, __fushiTocTipWithKey(__fushiTocText('ButtonTip', 'Contents ({key})', { key: '{key}' }), __fushiTocKeyHint('toc')));
    return button;
}

// ---------- 内容内搜索 ----------
var __fushiFind = null;
const FUSHI_FIND_HL = 'fushi-find';
const FUSHI_FIND_HL_CURRENT = 'fushi-find-current';

function __fushiFindHighlightsSupported() {
    return typeof CSS !== 'undefined' && !!CSS.highlights && typeof Highlight === 'function' &&
        typeof document.createRange === 'function';
}

// 一本词典的文字流：文本节点按序拼接（跳过注音、脚本、搜索自己插的占位行），带回指。
function __fushiFindFlow(block) {
    if (block.bodyEl.__fushiFindFlow && block.bodyEl.__fushiFindFlowGen === __fushiFind.flowGen) return block.bodyEl.__fushiFindFlow;
    const segs = [];
    let text = '';
    const walk = (node) => {
        for (const child of node.childNodes || []) {
            if (child.nodeType === 3) {
                const v = child.nodeValue != null ? child.nodeValue : (child.textContent || '');
                if (!v) continue;
                segs.push({ node: child, start: text.length, end: text.length + v.length });
                text += v;
            } else if (child.nodeType === 1 && !__fushiTocSkipped(child)) {
                walk(child);
            }
        }
    };
    walk(block.bodyEl);
    let lower = '';
    for (const ch of text) {
        const l = ch.toLowerCase();
        lower += l.length === ch.length ? l : ch;
    }
    const flow = { text, lower, segs };
    block.bodyEl.__fushiFindFlow = flow;
    block.bodyEl.__fushiFindFlowGen = __fushiFind.flowGen;
    return flow;
}

// [start, end) → 落在哪些文本节点的哪一段。
function __fushiFindPieces(flow, start, end) {
    const pieces = [];
    let lo = 0;
    let hi = flow.segs.length - 1;
    while (lo < hi) {
        const mid = (lo + hi) >> 1;
        if (flow.segs[mid].end <= start) lo = mid + 1; else hi = mid;
    }
    for (let i = lo; i < flow.segs.length && flow.segs[i].start < end; i++) {
        const s = flow.segs[i];
        const from = Math.max(start, s.start) - s.start;
        const to = Math.min(end, s.end) - s.start;
        if (to > from) pieces.push({ node: s.node, start: from, end: to });
    }
    return pieces;
}

// ---------- 变形匹配（搜 take 命中 took / taken，搜 する 命中 した）----------
// 词形还原不在 JS 里另写一份：正文按「词」（字母 / 数字连续段，CJK 连续段整段）切成单元、
// 去重后一批交给宿主（popupLemmas 桥：app 内 / 应用外覆盖窗走本机词典引擎，浏览器扩展经
// /api/lookup/lemmas 问 app 或服务端），回每个单元的词元（UTF-16 区间 + 全部候选原形，
// saw → {saw, see}）。查询词按同一规则切单元、同样交宿主还原成词元序列；命中判据：正文里
// 连续的词元（相邻两个之间只隔空白 / 连字符这类非词字符）逐位与查询词元的候选原形集合有
// 交集——单词查询（序列长 1）即「查询原形集合 ∩ 正文词元原形集合」，短语查询（take place）
// 命中 took place，高亮从首词起点到末词终点。结果按单元缓存到本次弹窗；分块渲染后到的
// 新块、新查询词只补问缺的那部分。宿主给不出（预览、旧 app、没装词典）就只做子串匹配。
const FUSHI_LEMMA_UNIT = /[\p{L}\p{M}\p{N}]+/gu;
const FUSHI_LEMMA_WORD_CHAR = /[\p{L}\p{M}\p{N}]/u;
const FUSHI_LEMMA_BATCH_TEXTS = 5000;
const FUSHI_LEMMA_BATCH_CHARS = 150000;
var __fushiLemma = null;

function __fushiLemmaState() {
    const generation = window._renderGeneration;
    if (!__fushiLemma || __fushiLemma.generation !== generation) {
        __fushiLemma = { generation, off: false, tokens: new Map(), pending: new Set() };
    }
    return __fushiLemma;
}

// 业务调用一律经能力闸门 __fushiPopupBridge：宿主没声明 popupLemmas（预览、旧宿主清单
// 里为 false）就视为没有变形匹配，只做子串匹配。
function __fushiLemmaBridgeAvailable() {
    const bridge = window.flutter_inappwebview;
    return fushiHasBridge('popupLemmas') && !!bridge && typeof bridge.callHandler === 'function';
}

function __fushiLemmaUnits(text) {
    const units = [];
    FUSHI_LEMMA_UNIT.lastIndex = 0;
    let m;
    while ((m = FUSHI_LEMMA_UNIT.exec(text)) !== null) units.push({ text: m[0], start: m.index });
    return units;
}

// 缺的单元一批（超上限再分几批）问宿主；回来后存进缓存并重跑当前搜索。
function __fushiLemmaRequest(texts) {
    const state = __fushiLemmaState();
    if (state.off || !__fushiLemmaBridgeAvailable()) { state.off = true; return; }
    const missing = [];
    for (const t of texts) {
        if (!state.tokens.has(t) && !state.pending.has(t)) { state.pending.add(t); missing.push(t); }
    }
    let batch = [];
    let chars = 0;
    const flush = () => {
        if (!batch.length) return;
        const sent = batch;
        batch = [];
        chars = 0;
        const done = (reply) => {
            if (__fushiLemma !== state) return;
            for (const t of sent) state.pending.delete(t);
            const tokens = reply && Array.isArray(reply.tokens) ? reply.tokens : null;
            if (!tokens || tokens.length !== sent.length) { state.off = true; return; }
            for (let i = 0; i < sent.length; i++) {
                const list = Array.isArray(tokens[i]) ? tokens[i] : [];
                // 第三项是候选原形数组；BUG-6363 之前的宿主每个词元只回一个原形字符串。
                state.tokens.set(sent[i], list.filter((t) => Array.isArray(t) && t.length === 3)
                    .map((t) => ({
                        start: t[0] | 0,
                        length: t[1] | 0,
                        lemmas: new Set((Array.isArray(t[2]) ? t[2] : [t[2]]).map((l) => String(l).toLowerCase())),
                    }))
                    .filter((t) => t.lemmas.size));
            }
            if (__fushiFind && __fushiFind.query) __fushiFindRun({ keepIndex: true });
        };
        try {
            Promise.resolve(__fushiPopupBridge.callHandler('popupLemmas', { texts: sent }))
                .then(done, () => done(null));
        } catch (_) {
            done(null);
        }
    };
    for (const t of missing) {
        if (batch.length >= FUSHI_LEMMA_BATCH_TEXTS || chars + t.length > FUSHI_LEMMA_BATCH_CHARS) flush();
        batch.push(t);
        chars += t.length;
    }
    flush();
}

// 查询词的词元序列（每项一个候选原形集合）：查询按单元切开，每个单元必须被宿主的词元
// 首尾相接完整覆盖，且查询首尾不带非词字符；否则（或宿主给不出）为 null，只做子串匹配。
// 有单元还没问到原形时返回 { missing: [单元…] }。
function __fushiLemmaQuerySeq(query) {
    const state = __fushiLemmaState();
    if (state.off) return null;
    const q = String(query || '').trim();
    if (!q) return null;
    const units = __fushiLemmaUnits(q);
    if (!units.length || units[0].start !== 0) return null;
    const last = units[units.length - 1];
    if (last.start + last.text.length !== q.length) return null;
    const missing = units.filter((u) => !state.tokens.has(u.text)).map((u) => u.text);
    if (missing.length) return { missing };
    const seq = [];
    for (const unit of units) {
        let at = 0;
        for (const t of state.tokens.get(unit.text)) {
            if (t.start !== at || t.length <= 0) return null;
            seq.push(t.lemmas);
            at += t.length;
        }
        if (at !== unit.text.length) return null;
    }
    return seq.length ? seq : null;
}

// 正文 [flow] 里与查询词元序列 [seq] 逐位相交的连续词元段 → 命中区间。没问到原形的单元
// 记进 [ask] 并断开序列（不跨它拼短语）。
function __fushiLemmaMatches(flow, seq, state, ask) {
    const found = [];
    let run = [];
    const scan = () => {
        for (let i = 0; i + seq.length <= run.length;) {
            let ok = true;
            for (let j = 0; ok && j < seq.length; j++) {
                const t = run[i + j];
                if (j > 0 && FUSHI_LEMMA_WORD_CHAR.test(flow.text.slice(run[i + j - 1].end, t.start))) ok = false;
                if (ok) {
                    let meet = false;
                    for (const l of t.lemmas) if (seq[j].has(l)) { meet = true; break; }
                    ok = meet;
                }
            }
            if (ok) {
                found.push({ start: run[i].start, end: run[i + seq.length - 1].end });
                i += seq.length;
            } else {
                i += 1;
            }
        }
        run = [];
    };
    for (const unit of __fushiLemmaUnits(flow.text)) {
        const tokens = state.tokens.get(unit.text);
        if (!tokens) { ask.push(unit.text); scan(); continue; }
        for (const t of tokens) {
            const start = unit.start + t.start;
            run.push({ start, end: start + t.length, lemmas: t.lemmas });
        }
    }
    scan();
    return found;
}

function __fushiFindCollect(blocks, query) {
    const q = String(query || '');
    const hits = [];
    let needle = '';
    for (const ch of q) {
        const l = ch.toLowerCase();
        needle += l.length === ch.length ? l : ch;
    }
    needle = needle.trim() ? needle : '';
    const state = needle ? __fushiLemmaState() : null;
    // { missing } = 查询词的原形还在路上（先出子串结果，回来再重跑）；null = 不做变形匹配。
    let seq = needle ? __fushiLemmaQuerySeq(q) : null;
    const ask = [];
    if (seq && !Array.isArray(seq)) { ask.push(...seq.missing); seq = null; }
    for (const block of blocks) {
        block.hitCount = 0;
        if (!needle) continue;
        const flow = __fushiFindFlow(block);
        let found = [];
        if (seq) {
            found = __fushiLemmaMatches(flow, seq, state, ask);
        } else if (state && !state.off && ask.length) {
            // 查询词的原形回来之前，顺手把正文单元一起问掉（同一批跨边界）。
            for (const unit of __fushiLemmaUnits(flow.text)) if (!state.tokens.has(unit.text)) ask.push(unit.text);
        }
        // 子串命中：与变形命中重叠的让位给变形命中（高亮落在真实词形 took / taking 整词上）。
        // 两边都按起点升序，游标一起往前走。
        const lemmaCount = found.length;
        let next = 0;
        let at = flow.lower.indexOf(needle);
        while (at >= 0) {
            const end = at + needle.length;
            while (next < lemmaCount && found[next].end <= at) next++;
            if (next >= lemmaCount || found[next].start >= end) found.push({ start: at, end });
            at = flow.lower.indexOf(needle, at + Math.max(1, needle.length));
        }
        found.sort((a, b) => a.start - b.start);
        for (const h of found) {
            hits.push({ block, start: h.start, end: h.end, pieces: __fushiFindPieces(flow, h.start, h.end) });
            block.hitCount++;
        }
    }
    if (ask.length && state && !state.off) __fushiLemmaRequest(Array.from(new Set(ask)));
    return hits;
}

function __fushiFindInScope(block) {
    const find = __fushiFind;
    if (!find || !block) return false;
    const scope = find.scope;
    if (scope.kind === 'entry') return block.entryIdx === scope.entryIdx;
    if (scope.kind === 'dict') return block.entryIdx === scope.entryIdx && block.dictName === scope.dictName;
    return true;
}

function __fushiFindScopedHits() {
    const find = __fushiFind;
    if (!find) return [];
    return find.hits.map((h, i) => i).filter((i) => __fushiFindInScope(find.hits[i].block));
}

// 画高亮用的区间。优先 StaticRange：活的 Range 每次改 DOM 都要逐个维护，命中上万处时
// 插一个徽章都要好几秒；命中区间在正文变动后本来就整批重算，用不着跟着动。
function __fushiFindRange(hit) {
    if (!hit.pieces.length) return null;
    const first = hit.pieces[0];
    const last = hit.pieces[hit.pieces.length - 1];
    if (typeof StaticRange === 'function') {
        return new StaticRange({
            startContainer: first.node, startOffset: first.start,
            endContainer: last.node, endOffset: last.end,
        });
    }
    return __fushiFindLiveRange(hit, null);
}

function __fushiFindLiveRange(hit, reuse) {
    if (!hit.pieces.length || typeof document.createRange !== 'function') return null;
    const range = reuse || document.createRange();
    const first = hit.pieces[0];
    const last = hit.pieces[hit.pieces.length - 1];
    range.setStart(first.node, first.start);
    range.setEnd(last.node, last.end);
    return range;
}

function __fushiFindHitRect(hit) {
    if (!hit) return null;
    if (hit.marks && hit.marks.length) {
        const r = hit.marks[0].getBoundingClientRect();
        return r && (r.width || r.height) ? r : null;
    }
    // 量几何只用一个活 Range 反复挪。
    const find = __fushiFind;
    const range = __fushiFindLiveRange(hit, find && find.measure);
    if (find) find.measure = range;
    if (!range || typeof range.getBoundingClientRect !== 'function') return null;
    const r = range.getBoundingClientRect();
    return r && (r.width || r.height) ? r : null;
}

// WebKit 不画 user-select:none 文字上的 ::highlight（BUG-2607）：任一片段落在
// user-select:none 之下就整体退回包 <mark>。[seen] 是本次绘制里按父元素记下的结论。
function __fushiFindNeedsMark(hit, seen) {
    if (!hit || !hit.pieces || !hit.pieces.length) return false;
    return hit.pieces.some((p) => {
        const parent = p && p.node && p.node.parentElement;
        if (!parent) return false;
        let none = seen.get(parent);
        if (none === undefined) {
            try {
                const cs = getComputedStyle(parent);
                none = !!cs && (cs.userSelect || cs.webkitUserSelect) === 'none';
            } catch (_) {
                none = false;
            }
            seen.set(parent, none);
        }
        return none;
    });
}

// 找命中所在的宿主元素：start === 0 包 <mark> 后原文本节点会被移进 <mark.fushi-find-mark>
// 里，直接读 node.parentElement 会拿到即将被摘掉的 <mark>；往上爬出包装层保证拆包后仍连通。
function __fushiFindAnchorElement(hit) {
    if (!hit || !hit.pieces || !hit.pieces.length) return null;
    let el = hit.pieces[0].node && hit.pieces[0].node.parentElement;
    while (el && el.classList && el.classList.contains('fushi-find-mark')) {
        el = el.parentElement;
    }
    return el || null;
}

function __fushiFindClearPaint() {
    const find = __fushiFind;
    if (__fushiFindHighlightsSupported()) {
        try { CSS.highlights.delete(FUSHI_FIND_HL); CSS.highlights.delete(FUSHI_FIND_HL_CURRENT); } catch (_) { /* no-op */ }
    }
    if (!find) return;
    let unwrapped = false;
    for (const hit of find.hits || []) {
        if (!hit.marks) continue;
        for (const mark of hit.marks) {
            const parent = mark.parentNode;
            if (!parent) continue;
            while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
            parent.removeChild(mark);
            if (typeof parent.normalize === 'function') parent.normalize();
            unwrapped = true;
        }
        hit.marks = null;
    }
    // 包过 <mark> 文本节点就被切开了：文字流作废，下次重算。
    if (unwrapped) find.flowGen++;
}

function __fushiFindPaint() {
    const find = __fushiFind;
    if (!find) return;
    const useHighlights = __fushiFindHighlightsSupported();
    const markedNodes = new Set();
    const selectNone = new Map();
    const needsMark = find.hits.map((hit) => {
        if (!hit.pieces.length) return false;
        const yes = !useHighlights || !!hit.marks || __fushiFindNeedsMark(hit, selectNone);
        if (yes) for (const p of hit.pieces) markedNodes.add(p.node);
        return yes;
    });
    // 同一文本节点只要有一处退回 <mark>，同节点上的其他命中也一并走 <mark>：
    // splitText 会切分该文本节点，不能让同节点上的 ::highlight Range 引用到失效偏移。
    if (useHighlights && markedNodes.size) {
        let changed = true;
        while (changed) {
            changed = false;
            find.hits.forEach((hit, i) => {
                if (needsMark[i] || !hit.pieces.length) return;
                if (hit.pieces.some((p) => markedNodes.has(p.node))) {
                    needsMark[i] = true;
                    for (const p of hit.pieces) markedNodes.add(p.node);
                    changed = true;
                }
            });
        }
    }
    const piecesByNode = new Map();
    const newlyMarked = [];
    find.hits.forEach((hit, i) => {
        if (!needsMark[i] || !hit.pieces.length || hit.marks) return;
        hit.marks = new Array(hit.pieces.length);
        newlyMarked.push(hit);
        hit.pieces.forEach((p, pieceIdx) => {
            let bucket = piecesByNode.get(p.node);
            if (!bucket) {
                bucket = [];
                piecesByNode.set(p.node, bucket);
            }
            bucket.push({
                start: p.start,
                end: p.end,
                onWrap: (mark) => { hit.marks[pieceIdx] = mark; },
            });
        });
    });
    if (piecesByNode.size) {
        __fushiWrapTextNodePieces(piecesByNode, () => {
            const mark = document.createElement('mark');
            mark.className = 'fushi-find-mark';
            return mark;
        });
        for (const hit of newlyMarked) hit.marks = hit.marks.filter(Boolean);
    }
    const all = [];
    let current = null;
    find.hits.forEach((hit, i) => {
        if (!hit.pieces.length) return;
        if (needsMark[i]) {
            for (const m of hit.marks || []) m.classList.toggle('is-current', i === find.index);
            return;
        }
        const range = __fushiFindRange(hit);
        if (!range) return;
        if (i === find.index) current = range;
        else all.push(range);
    });
    if (useHighlights) {
        try {
            CSS.highlights.set(FUSHI_FIND_HL, new Highlight(...all));
            if (current) {
                const h = new Highlight(current);
                h.priority = 1;
                CSS.highlights.set(FUSHI_FIND_HL_CURRENT, h);
            } else {
                CSS.highlights.delete(FUSHI_FIND_HL_CURRENT);
            }
        } catch (_) { /* 不支持就只剩计数与跳转 */ }
    }
}

// 「只看命中」：范围内每本词典里，没命中的块折成一行虚线提示（点开恢复）。只在全是块级
// 子元素的那一层折（混着文字的段落不拆）；命中所在的块往下一层继续折。字太少的一串（词性
// 标签、标题行）不折。
function __fushiFindFold(container, hitEls, depth, folds, style) {
    if (!container || depth > 8) return;
    const kids = [];
    for (const child of container.childNodes || []) {
        if (child.nodeType === 3) {
            if (/\S/.test(child.nodeValue || '')) return;
            continue;
        }
        if (child.nodeType !== 1 || __fushiTocHasClass(child, ['fushi-find-fold'])) continue;
        if (__fushiTocSkipped(child)) continue;
        const st = style(child);
        if (st.hidden) continue;
        if (!st.block) return;
        kids.push(child);
    }
    if (!kids.length) return;
    if (kids.length === 1) {
        if (hitEls.has(kids[0])) __fushiFindFold(kids[0], hitEls, depth + 1, folds, style);
        return;
    }
    let run = [];
    const flush = () => {
        const list = run;
        run = [];
        if (!list.length) return;
        const chars = list.reduce((n, k) => n + __fushiTocNorm(k.textContent).length, 0);
        if (chars < 60) return;
        const fold = el('div', { className: 'fushi-find-fold' });
        fold.setAttribute('role', 'button');
        fold.setAttribute('tabindex', '0');
        fold.textContent = __fushiTocText('FoldedCount', '{count} sections without matches', { count: list.length });
        const record = { placeholder: fold, els: list };
        const open = (e) => {
            if (e) { e.preventDefault(); e.stopPropagation(); }
            __fushiFindUnfold(record);
        };
        fold.addEventListener('click', open);
        fold.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') open(e); });
        container.insertBefore(fold, list[0]);
        for (const k of list) k.classList.add('fushi-find-folded');
        folds.push(record);
    };
    for (const k of kids) {
        if (hitEls.has(k)) {
            flush();
            __fushiFindFold(k, hitEls, depth + 1, folds, style);
        } else {
            run.push(k);
        }
    }
    flush();
}

function __fushiFindUnfold(record) {
    if (!record || record.open) return;
    record.open = true;
    for (const k of record.els) k.classList.remove('fushi-find-folded');
    if (record.placeholder.parentNode) record.placeholder.parentNode.removeChild(record.placeholder);
}

function __fushiFindUnfoldEl(node) {
    const find = __fushiFind;
    if (!find || !find.folds) return;
    const record = find.folds.find((f) => f.els.includes(node));
    if (record) __fushiFindUnfold(record);
}

function __fushiFindClearFolds() {
    const find = __fushiFind;
    if (!find || !find.folds) return;
    for (const record of find.folds) __fushiFindUnfold(record);
    find.folds = [];
}

function __fushiFindApplyFolds() {
    const find = __fushiFind;
    __fushiFindClearFolds();
    for (const block of find.blocks) {
        const inScope = __fushiFindInScope(block);
        block.groupEl.classList.toggle('fushi-find-out', !inScope);
    }
    if (find.mode !== 'hits') return;
    const hitsOf = new Map();
    for (const hit of find.hits) {
        const list = hitsOf.get(hit.block);
        if (list) list.push(hit); else hitsOf.set(hit.block, [hit]);
    }
    const style = __fushiTocStyleReader();
    for (const block of find.blocks) {
        if (!__fushiFindInScope(block)) continue;
        const hitEls = new Set();
        for (const hit of hitsOf.get(block) || []) {
            for (const p of hit.pieces) {
                // 祖先已经记过就不用再往上爬。
                for (let n = p.node.parentNode; n && n !== block.bodyEl && !hitEls.has(n); n = n.parentNode) hitEls.add(n);
            }
        }
        __fushiFindFold(block.bodyEl, hitEls, 0, find.folds, style);
    }
}

function __fushiFindDecorateCounts() {
    const find = __fushiFind;
    for (const block of find.blocks) {
        let badge = block.summaryEl.querySelector('.fushi-find-count');
        if (!badge) {
            badge = el('span', { className: 'fushi-find-count' });
            const crumb = block.summaryEl.querySelector('.fushi-toc-crumb');
            const name = block.summaryEl.querySelector('.dict-name');
            const before = crumb || (name ? name.nextSibling : null);
            if (before) block.summaryEl.insertBefore(badge, before);
            else block.summaryEl.appendChild(badge);
        }
        if (block.summaryEl.classList) block.summaryEl.classList.add('fushi-toc-labelled');
        const hits = __fushiTocText('HitCount', '{count} matches', { count: block.hitCount || 0 });
        const inScope = __fushiFindInScope(block);
        // 范围外：前缀「不在范围内 ·」单独一段，窄屏（触屏）由 CSS 收起只留命中数，变暗已经说明了。
        while (badge.firstChild) badge.removeChild(badge.firstChild);
        if (!inScope) badge.appendChild(el('span', { className: 'fushi-find-count-scope', textContent: __fushiTocText('OutOfScope', 'Not in scope') + ' · ' }));
        badge.appendChild(document.createTextNode(hits));
        badge.title = inScope ? hits : __fushiTocText('OutOfScope', 'Not in scope') + ' · ' + hits;
        badge.classList.toggle('is-zero', !block.hitCount);
    }
}

function __fushiFindRemoveCounts() {
    for (const block of __fushiTocBlocks()) {
        const badge = block.summaryEl.querySelector('.fushi-find-count');
        if (badge) badge.remove();
        block.groupEl.classList.remove('fushi-find-out');
    }
}

function __fushiFindScopeLabel(scope) {
    const find = __fushiFind;
    if (scope.kind === 'all') return __fushiTocText('ScopeAll', 'Whole popup');
    const block = find.blocks.find((b) => b.entryIdx === scope.entryIdx);
    const term = block ? block.term : '';
    if (scope.kind === 'entry') return __fushiTocText('ScopeEntry', 'All dictionaries of {term}', { term });
    return term + ' › ' + __fushiDictDisplayName(scope.dictName);
}

function __fushiFindScopeCount(scope) {
    const find = __fushiFind;
    let n = 0;
    for (const block of find.blocks) {
        if (scope.kind === 'entry' && block.entryIdx !== scope.entryIdx) continue;
        if (scope.kind === 'dict' && (block.entryIdx !== scope.entryIdx || block.dictName !== scope.dictName)) continue;
        n += block.hitCount || 0;
    }
    return n;
}

// 粘顶偏移只写在要粘的标题上。自定义属性会继承：写在词条容器上，开 / 关一次搜索就让
// 整页节点重算样式（实测约 1 秒）。
const FUSHI_STICKY_HEADERS = '.entry-header, .glossary-section > .category-body > .glossary-group > .dict-label';
function __fushiFindSyncStickyTop(find, force) {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    const top = find ? (__fushiElementLayoutHeight(find.bar) || 0) + 'px' : '';
    // 高度没变、词典块也没有新到的：不用再走一遍（每跳一处命中都会来）。
    if (find && !force && find.stickyTop === top && find.stickyBlocks === find.blocks) return;
    if (find) { find.stickyTop = top; find.stickyBlocks = find.blocks; }
    for (const head of container.querySelectorAll(FUSHI_STICKY_HEADERS)) {
        if (!head.style) continue;
        if (top) head.style.setProperty('--fushi-sticky-top', top);
        else if (typeof head.style.removeProperty === 'function') head.style.removeProperty('--fushi-sticky-top');
    }
    if (typeof container.getBoundingClientRect === 'function' && typeof __fushiUpdateStuckHeaders === 'function') {
        __fushiUpdateStuckHeaders();
    }
}

function __fushiFindUpdateBar() {
    const find = __fushiFind;
    if (!find || !find.bar) return;
    const scoped = __fushiFindScopedHits();
    const pos = scoped.indexOf(find.index);
    find.countEl.textContent = find.query
        ? (scoped.length ? (pos + 1 > 0 ? pos + 1 : 0) + ' / ' + scoped.length : __fushiTocText('NoMatches', 'No matches'))
        : '';
    find.bar.classList.toggle('is-empty', !!find.query && !scoped.length);
    find.prevBtn.disabled = !scoped.length;
    find.nextBtn.disabled = !scoped.length;
    find.scopeBtn.querySelector('.fushi-find-scope-text').textContent = __fushiFindScopeLabel(find.scope);
    for (const b of find.modeBtns) b.setAttribute('aria-pressed', b.dataset.mode === find.mode ? 'true' : 'false');
    // 标题行的粘顶线让到搜索条下面：必须在写完计数与范围文案之后再量高，窄窗折行后的高度才准（#6278）。
    __fushiFindSyncStickyTop(find);
}

function __fushiFindRun(opts) {
    const find = __fushiFind;
    if (!find) return;
    __fushiFindClearPaint();
    __fushiFindClearFolds();
    const prev = opts && opts.keepIndex && find.index >= 0 ? find.hits[find.index] : null;
    find.blocks = __fushiTocBlocks();
    find.hits = __fushiFindCollect(find.blocks, find.query);
    const scoped = __fushiFindScopedHits();
    find.index = scoped.length ? scoped[0] : -1;
    // 变形结果晚到的重跑：停在原来那处（或它所在位置之后的第一处），不把用户拽走。
    const kept = prev ? scoped.find((i) => find.hits[i].block === prev.block && find.hits[i].end > prev.start) : undefined;
    if (kept !== undefined) {
        find.index = kept;
    } else if (scoped.length && !(opts && opts.fromStart)) {
        // 从当前位置往下找第一处（视口里已经在看的那处优先），不总是跳回开头。
        const scroller = __fushiPopupScroller();
        const view = __fushiTocViewport(scroller);
        const line = view.top + __fushiTopBarsHeight();
        // 收起的、整张都在线上方的词典一次跳过，不逐处量。
        const skip = new Map();
        for (const i of scoped) {
            const block = find.hits[i].block;
            let above = skip.get(block);
            if (above === undefined) {
                above = block.groupEl.open === false || __fushiClientRect(block.groupEl).bottom < line;
                skip.set(block, above);
            }
            if (above) continue;
            const r = __fushiFindHitRect(find.hits[i]);
            if (r && r.bottom >= line) { find.index = i; break; }
        }
    }
    __fushiFindApplyFolds();
    __fushiFindPaint();
    __fushiFindDecorateCounts();
    __fushiFindUpdateBar();
    if (find.index >= 0) __fushiFindReveal(find.hits[find.index]);
}

function __fushiFindReveal(hit) {
    if (!hit || !hit.pieces.length) return;
    const host = __fushiFindAnchorElement(hit);
    __fushiTocEnsureVisible(host);
    const go = () => {
        const rect = __fushiFindHitRect(hit);
        if (!rect) return;
        const scroller = __fushiPopupScroller();
        const view = __fushiTocViewport(scroller);
        const top = view.top + (__fushiTocHeadOffset() + __fushiTocStickyOffset(hit.block)) * __fushiPopupContentZoom() + 8;
        if (rect.top >= top && rect.bottom <= view.bottom - 8) return;
        const fake = { getBoundingClientRect: () => rect };
        __fushiTocScrollTo(fake, __fushiTocStickyOffset(hit.block), { align: 'center', anchorEl: host });
    };
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(go);
    else go();
}

function __fushiFindGo(index) {
    const find = __fushiFind;
    if (!find || index < 0 || index >= find.hits.length) return false;
    find.index = index;
    __fushiFindPaint();
    __fushiFindUpdateBar();
    __fushiFindReveal(find.hits[index]);
    return true;
}

function __fushiFindStep(step) {
    const find = __fushiFind;
    if (!find) return false;
    const scoped = __fushiFindScopedHits();
    if (!scoped.length) return false;
    let at = scoped.indexOf(find.index);
    at = at < 0 ? (step > 0 ? 0 : scoped.length - 1) : (at + step + scoped.length) % scoped.length;
    return __fushiFindGo(scoped[at]);
}

// 软键盘弹起（visualViewport 变矮）：把当前命中挪回看得见的地方。
function __fushiFindKeepCurrentVisible() {
    const find = __fushiFind;
    if (!find || find.index < 0) return;
    __fushiFindReveal(find.hits[find.index]);
}

function __fushiFindSetScope(scope) {
    const find = __fushiFind;
    if (!find) return;
    find.scope = scope;
    __fushiFindRun({ fromStart: true });
}

function __fushiFindOpenScopeMenu() {
    const find = __fushiFind;
    if (!find) return;
    const rows = [];
    const same = (a, b) => a.kind === b.kind && a.entryIdx === b.entryIdx && a.dictName === b.dictName;
    const push = (scope, level) => rows.push({
        kind: 'item', level, label: __fushiFindScopeLabel(scope),
        meta: String(__fushiFindScopeCount(scope)),
        current: same(scope, find.scope), focus: same(scope, find.scope),
        onActivate: () => { __fushiTocCloseMenu(); __fushiFindSetScope(scope); },
    });
    push({ kind: 'all' }, 1);
    const focusEntry = find.scope.kind === 'all' ? (find.blocks[0] ? find.blocks[0].entryIdx : 0) : find.scope.entryIdx;
    const seen = new Set();
    for (const block of find.blocks) {
        if (!seen.has(block.entryIdx)) {
            seen.add(block.entryIdx);
            push({ kind: 'entry', entryIdx: block.entryIdx }, 1);
        }
        if (block.entryIdx === focusEntry) push({ kind: 'dict', entryIdx: block.entryIdx, dictName: block.dictName }, 2);
    }
    __fushiTocOpenMenu(find.scopeBtn, { kind: 'scope', title: __fushiTocText('ScopeTitle', 'Search scope'), rows });
}

function __fushiFindBuildBar() {
    const bar = el('div', { className: 'fushi-find-bar' });
    bar.setAttribute('role', 'search');
    __fushiTocSkinOf(bar);
    const scopeBtn = el('button', { className: 'fushi-find-scope', type: 'button' });
    scopeBtn.setAttribute('aria-haspopup', 'menu');
    scopeBtn.appendChild(el('span', { className: 'fushi-find-scope-text' }));
    scopeBtn.appendChild(el('span', { className: 'fushi-toc-crumb-caret', 'aria-hidden': 'true' }));
    scopeBtn.addEventListener('click', (e) => { e.stopPropagation(); __fushiFindOpenScopeMenu(); });
    const field = el('label', { className: 'fushi-find-field' });
    field.appendChild(el('span', { className: 'fushi-find-glass', innerHTML: iconSvg('search') }));
    const input = el('input', { className: 'fushi-find-input', type: 'search' });
    input.setAttribute('placeholder', __fushiTocText('FindPlaceholder', 'Search in definitions'));
    input.setAttribute('enterkeyhint', 'search');
    input.setAttribute('autocomplete', 'off');
    input.setAttribute('spellcheck', 'false');
    field.appendChild(input);
    const countEl = el('span', { className: 'fushi-find-counter' });
    countEl.setAttribute('aria-live', 'polite');
    field.appendChild(countEl);
    const mkBtn = (cls, icon, tip, fn) => {
        const b = el('button', { className: 'fushi-find-btn ' + cls, type: 'button' });
        b.innerHTML = iconSvg(icon);
        b.setAttribute('aria-label', tip);
        b.title = tip;
        b.addEventListener('mousedown', (e) => e.preventDefault());
        b.addEventListener('click', (e) => { e.stopPropagation(); fn(); });
        return b;
    };
    const prevBtn = mkBtn('is-prev', 'chevronUp', __fushiTocText('FindPrev', 'Previous match'), () => __fushiFindStep(-1));
    const nextBtn = mkBtn('is-next', 'chevronDown', __fushiTocText('FindNext', 'Next match'), () => __fushiFindStep(1));
    const seg = el('div', { className: 'fushi-find-seg' });
    seg.setAttribute('role', 'group');
    const modeBtns = [['all', __fushiTocText('ModeAll', 'All')], ['hits', __fushiTocText('ModeHits', 'Matches only')]]
        .map(([mode, label]) => {
            const b = el('button', { className: 'fushi-find-mode', type: 'button', textContent: label });
            b.dataset.mode = mode;
            b.addEventListener('mousedown', (e) => e.preventDefault());
            b.addEventListener('click', (e) => {
                e.stopPropagation();
                if (!__fushiFind || __fushiFind.mode === mode) return;
                __fushiFind.mode = mode;
                __fushiFindApplyFolds();
                __fushiFindUpdateBar();
                if (__fushiFind.index >= 0) __fushiFindReveal(__fushiFind.hits[__fushiFind.index]);
            });
            seg.appendChild(b);
            return b;
        });
    const closeBtn = mkBtn('is-close', 'close', __fushiTocText('FindClose', 'Close search'), () => __fushiFindClose({ keepPosition: true }));
    bar.appendChild(scopeBtn);
    bar.appendChild(field);
    bar.appendChild(prevBtn);
    bar.appendChild(nextBtn);
    bar.appendChild(seg);
    bar.appendChild(closeBtn);
    let timer = 0;
    input.addEventListener('input', () => {
        clearTimeout(timer);
        timer = setTimeout(() => {
            if (!__fushiFind) return;
            __fushiFind.query = input.value;
            __fushiFindRun();
        }, 140);
    });
    input.addEventListener('keydown', (e) => {
        if (e.isComposing) return;
        if (e.key === 'Enter') {
            e.preventDefault();
            e.stopPropagation();
            if (__fushiFind && __fushiFind.query !== input.value) {
                clearTimeout(timer);
                __fushiFind.query = input.value;
                __fushiFindRun();
                return;
            }
            __fushiFindStep(e.shiftKey ? -1 : 1);
        } else if (e.key === 'Escape' || e.key === 'Esc') {
            e.preventDefault();
            e.stopPropagation();
            __fushiFindClose({ keepPosition: true });
        }
    });
    bar.addEventListener('click', (e) => e.stopPropagation());
    return { bar, input, countEl, prevBtn, nextBtn, scopeBtn, modeBtns };
}

// 粘在滚动容器顶上的一行（跳转条 / 搜索条）放到词条前面；跳转条恒在搜索条上面。
function __fushiMountTopBar(bar) {
    const container = __fushiContainer();
    const scroller = __fushiPopupScroller();
    if (!container) return;
    let parent = container.parentNode;
    let before = container;
    if (scroller === container) {
        parent = container;
        before = container.firstChild;
    } else if (!__fushiIsDocScroller(scroller)) {
        // 容器的某个祖先在滚：条放在滚动容器里、容器前面，才能粘在它顶上。扩展里滚的是 shadow 宿主，
        // 放在 shadow root 里即可。
        while (parent && parent !== scroller && !parent.host && parent.parentNode) {
            before = parent;
            parent = parent.parentNode;
        }
    }
    const find = __fushiFind && __fushiFind.bar;
    if (bar === __fushiNavBar) {
        if (bar.parentNode === parent) return;
        if (find && find.parentNode === parent) before = find;
    } else if (__fushiNavBar && __fushiNavBar.parentNode === parent) {
        before = __fushiNavBar.nextSibling;
        bar.style.setProperty('--fushi-nav-row', __fushiNavBar.style.height);
    }
    parent.insertBefore(bar, before);
}

// scope：{kind:'all'} | {kind:'entry', entryIdx} | {kind:'dict', entryIdx, dictName}
function __fushiFindOpen(scope) {
    const container = __fushiContainer();
    if (!container || !container.querySelector('.entry')) return false;
    __fushiTocCloseMenu();
    const wanted = scope || { kind: 'all' };
    if (__fushiFind) {
        __fushiFind.scope = wanted;
        try { __fushiFind.input.focus(); __fushiFind.input.select(); } catch (_) { /* no-op */ }
        __fushiFindRun({ fromStart: true });
        return true;
    }
    const parts = __fushiFindBuildBar();
    const touch = document.documentElement.classList.contains('fushi-touch');
    __fushiFind = Object.assign(parts, {
        scope: wanted,
        mode: touch ? 'hits' : 'all',
        query: '',
        hits: [],
        index: -1,
        blocks: __fushiTocBlocks(),
        folds: [],
        flowGen: 1,
    });
    __fushiMountTopBar(parts.bar);
    if (typeof ResizeObserver === 'function') {
        let barResizeRaf = 0;
        const barObserver = new ResizeObserver(() => {
            if (barResizeRaf || !__fushiFind || __fushiFind.bar !== parts.bar) return;
            const sync = () => {
                barResizeRaf = 0;
                if (__fushiFind && __fushiFind.bar === parts.bar) __fushiFindSyncStickyTop(__fushiFind);
            };
            if (typeof requestAnimationFrame === 'function') barResizeRaf = requestAnimationFrame(sync);
            else sync();
        });
        barObserver.observe(parts.bar);
        __fushiFind.barObserverCancel = () => {
            if (barResizeRaf && typeof cancelAnimationFrame === 'function') cancelAnimationFrame(barResizeRaf);
            barResizeRaf = 0;
            try { barObserver.disconnect(); } catch (_) { /* no-op */ }
        };
    }
    document.documentElement.classList.add('fushi-find-open');
    window.__fushiPopupModalDepth = (window.__fushiPopupModalDepth || 0) + 1;
    __fushiFindUpdateBar();
    __fushiScheduleContentResizeReport();
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => parts.bar.classList.add('visible'));
    else parts.bar.classList.add('visible');
    try { parts.input.focus({ preventScroll: true }); } catch (_) { /* no-op */ }
    return true;
}

function __fushiFindClose(opts) {
    const find = __fushiFind;
    if (!find) return;
    if (typeof find.barObserverCancel === 'function') find.barObserverCancel();
    const anchorHit = opts && opts.keepPosition && find.index >= 0 ? find.hits[find.index] : null;
    const anchorEl = __fushiFindAnchorElement(anchorHit);
    __fushiFindClearPaint();
    __fushiFindClearFolds();
    __fushiFindRemoveCounts();
    __fushiFind = null;
    try { find.input.blur(); } catch (_) { /* no-op */ }
    if (find.bar.parentNode) find.bar.parentNode.removeChild(find.bar);
    document.documentElement.classList.remove('fushi-find-open');
    __fushiFindSyncStickyTop(null);
    window.__fushiPopupModalDepth = Math.max(0, (window.__fushiPopupModalDepth || 1) - 1);
    __fushiScheduleContentResizeReport();
    if (anchorEl && anchorEl.isConnected) {
        const block = find.blocks.find((b) => b === anchorHit.block);
        __fushiTocScrollTo(anchorEl, block ? __fushiTocStickyOffset(block) : 0, { align: 'center', instant: true });
    }
}

window.fushiPopupOpenFind = function () {
    if (!__fushiIsTocFeatureEnabled()) return false;
    return __fushiFindOpen({ kind: 'all' });
};

// 弹窗动作执行体（fushiPopupRunAction）的前置挂钩：目录菜单开着时上 / 下一个词条的键
// （手柄十字键）改为在菜单里移动；搜索条开着且有命中时跳上 / 下一处命中。没接返回 undefined。
window.__fushiTocRouteAction = function (action) {
    if (action !== 'next' && action !== 'prev') return undefined;
    const step = action === 'next' ? 1 : -1;
    if (__fushiTocMenu) return __fushiTocMenuMove(step);
    if (__fushiFind && __fushiFind.hits.length) return __fushiFindStep(step);
    return undefined;
};

// 目录 / 内容内搜索的键（默认 T / Ctrl+F）是弹窗 scope 的两个动作（toc / find），与制卡等
// 同一个键盘监听（__fushiPopupKeyListener）、同一张注入表：app 内注入 null 由 Dart 派发
// （同一次按键不会让 JS 与 Flutter 各开关一次目录），app 外查词窗吃注入的绑定，扩展吃内置
// 默认。扩展里监听挂在宿主页 document 上，只认来自弹窗内部的按键。
function __fushiTocEventInPopup(e) {
    const root = window.__fushiRoot;
    if (!root) return true;
    const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
    return path.includes(root) || (root.host && path.includes(root.host));
}

window.__fushiTocAcceptsKey = function (e) {
    return !__fushiTocMenu && __fushiTocEventInPopup(e);
};

// ===== 跳转条（反馈 MDu3nqGVHc；2027-01-01 从弹窗里的小把手搬到弹窗外侧）=====
// 上 / 下一本词典、上 / 下一个词条、到顶 / 到底，以及直接选词典。app 内弹窗、查词页、app 外查词窗与
// 浏览器扩展共用这一份的状态与动作；四个动作（dictprev / dictnext / top / bottom）也是快捷键的执行体，
// 不依赖跳转条开着。设置（window.popupNav*，扩展经 theme 的 --fushi-popup-nav*）：
//   · popupNavButtons：要不要；popupNavTabs：竖条（默认）还是词典书签；
//   · popupNavSize：大小，百分比，默认 100；触屏点按区不小于默认，放不下时缩回放得下的大小；
//   · popupNavLeft：先放左边；popupNavPosition：上下位置，0（最上）～ 100（最下），按住拖着改，松手经
//     popupSettings 桥存回去；
//   · popupNavHiddenGroups：不要的组（dictionary / entry / end）。只管按钮，快捷键照常。
const NAV_GLYPHS = {
    dictprev: 'chevronUp',
    dictnext: 'chevronDown',
    prev: 'navEntryPrev',
    next: 'navEntryNext',
    top: 'navTop',
    bottom: 'navBottom',
};
const NAV_GROUPS = [['dictionary', ['dictprev', 'dictnext']], ['entry', ['prev', 'next']], ['end', ['top', 'bottom']]];
// 按住移动超过这么多视觉 px 才算拖，之内算点。
const NAV_DRAG_SLOP = 6;
const NAV_POSITION_SETTING = 'lookup.popup_nav_position';
var __fushiNavDragging = false;
var __fushiNavBar = null;
var __fushiNavSpacer = null;
// 跳转后的显式落点 {entry, block}：末尾的词条 / 词典滚不到顶边，按滚动位置反推会一直停在
// 前一个，连点就走不动。用户自己滚动 / 点别处后作废，改按滚动位置推。
var __fushiNavCursor = null;
var __fushiNavFollowBottom = false;
var __fushiNavRaf = 0;
var __fushiNavObserver = null;
var __fushiNavObserved = null;

function __fushiNavLabel(action) {
    switch (action) {
        case 'dictprev': return __fushiTocText('NavPrevDictionary', 'Previous dictionary');
        case 'dictnext': return __fushiTocText('NavNextDictionary', 'Next dictionary');
        case 'prev': return __fushiTocText('NavPrevEntry', 'Previous entry');
        case 'next': return __fushiTocText('NavNextEntry', 'Next entry');
        case 'top': return __fushiTocText('NavTop', 'To top');
        case 'bottom': return __fushiTocText('NavBottom', 'To bottom');
        default: return __fushiTocText('NavMore', 'More jump buttons');
    }
}

function __fushiNavGroups() {
    const hidden = Array.isArray(window.popupNavHiddenGroups) ? window.popupNavHiddenGroups : [];
    return NAV_GROUPS.filter(([name]) => !hidden.includes(name));
}

// 上下位置，0 ～ 1；宿主没给按居中。
function __fushiNavRatio() {
    const value = Number(window.popupNavPosition);
    return Number.isFinite(value) && window.popupNavPosition !== undefined && window.popupNavPosition !== null
        ? Math.min(1, Math.max(0, value / 100)) : 0.5;
}

function __fushiNavEntries() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return [];
    return Array.from(container.querySelectorAll(':scope > .entry'));
}

function __fushiNavBlocksOf(entry) {
    return entry ? Array.from(entry.querySelectorAll(
        '.glossary-section > .category-body > .glossary-group')) : [];
}

// 滚动几何，单位是滚动容器自己的滚动单位。
function __fushiNavMetrics(scroller) {
    const max = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    return { top: scroller.scrollTop, max };
}

// 正文放不放得下。app 内外壳会长到 innerHeight 为止，所以文档宿主拿 innerHeight 比。
function __fushiNavOverflows(scroller) {
    // 跳转条自己那一行不算正文：算进去会「因为有它才放不下」，来回闪。
    const row = __fushiNavRowHeight();
    if (__fushiIsDocScroller(scroller)) {
        const spacer = __fushiNavSpacer && __fushiNavSpacer.isConnected ? __fushiNavSpacer.offsetHeight || 0 : 0;
        return (__fushiScrollHeight() - spacer - row) * __fushiPopupContentZoom()
            > (window.innerHeight || 0) - (window.__fushiBottomCoverPx || 0) + 8;
    }
    return scroller.scrollHeight - row > scroller.clientHeight + 8;
}

function __fushiNavWanted(scroller) {
    if (window.popupNavButtons !== true || __fushiSettingsIsOpen() || __fushiArticleState() || !__fushiNavGroups().length) return false;
    const rendered = __fushiNavEntries().length;
    if (!rendered) return false;
    // 尾批词条还在建时按查询结果的条数判，免得首帧没有、建完又冒出来。
    const total = window._renderInProgress && Array.isArray(window.lookupEntries)
        ? Math.max(rendered, window.lookupEntries.length) : rendered;
    return total > 1 || __fushiNavOverflows(scroller);
}

// ---------- 当前位置 ----------
// 可见区顶边压着的词条 / 词典。词条在一列里纵坐标单调，二分；多列时同一词条的词典并排，
// 取文档序里第一个还没滚过去的。
function __fushiNavPosition() {
    const entries = __fushiNavEntries();
    if (!entries.length) return { entries, entry: -1, blocks: [], block: -1, reached: false };
    if (__fushiNavCursor && __fushiNavCursor.entry < entries.length) {
        const blocks = __fushiNavBlocksOf(entries[__fushiNavCursor.entry]);
        return {
            entries, entry: __fushiNavCursor.entry, blocks,
            block: Math.min(__fushiNavCursor.block, blocks.length - 1), reached: true,
        };
    }
    const line = __fushiStickyLine() + 12;
    let lo = 0;
    let hi = entries.length - 1;
    let entry = 0;
    while (lo <= hi) {
        const mid = (lo + hi) >> 1;
        if (__fushiClientRect(entries[mid]).top <= line) { entry = mid; lo = mid + 1; } else hi = mid - 1;
    }
    const blocks = __fushiNavBlocksOf(entries[entry]);
    let block = blocks.length - 1;
    let reached = true;
    for (let i = 0; i < blocks.length; i++) {
        const rect = __fushiClientRect(blocks[i]);
        if (rect.bottom <= line) continue;
        block = i;
        // 标题还在下半屏：算没读到这一本，「下一个词典」先停在它这里。
        reached = rect.top - line < __fushiVisibleViewportHeight() / 2;
        break;
    }
    return { entries, entry, blocks, block, reached };
}

// 下一步落到哪本词典：{entry, block}，到头返回 null。没有词典块的词条（只有释义列表）跳过。
function __fushiNavDictTarget(step) {
    const at = __fushiNavPosition();
    if (at.entry < 0) return null;
    const inEntry = at.block + (step > 0 && !at.reached ? 0 : step);
    if (inEntry >= 0 && inEntry < at.blocks.length) return { entry: at.entry, block: inEntry };
    for (let i = at.entry + step; i >= 0 && i < at.entries.length; i += step) {
        const count = __fushiNavBlocksOf(at.entries[i]).length;
        if (count) return { entry: i, block: step > 0 ? 0 : count - 1 };
    }
    return null;
}

function __fushiNavAtTop(scroller) {
    return __fushiNavMetrics(scroller).top <= 1;
}

// 每个方向还走不走得动（到头的按钮变淡、不可点）。上一个词典 / 词条在第一个上时，只要没在
// 最顶，仍可回到结果开头。
function __fushiNavAvailability(scroller) {
    const at = __fushiNavPosition();
    const m = __fushiNavMetrics(scroller);
    const scrolled = m.top > 1;
    return {
        dictprev: scrolled || !!__fushiNavDictTarget(-1),
        dictnext: !!__fushiNavDictTarget(1),
        prev: scrolled || at.entry > 0,
        next: at.entry >= 0 && at.entry < at.entries.length - 1,
        top: scrolled,
        bottom: m.top < m.max - 1,
    };
}

// ---------- 动作 ----------
function __fushiNavScrollTo(scroller, top, instant) {
    __fushiBeginReadingJump();
    const host = __fushiIsDocScroller(scroller) ? window : scroller;
    try {
        host.scrollTo({ top, behavior: instant || __fushiPopupReducedMotion() ? 'instant' : 'smooth' });
    } catch (_) {
        scroller.scrollTop = top;
    }
}

function __fushiNavGoDictionary(step) {
    const target = __fushiNavDictTarget(step);
    if (!target) {
        // 已在第一本：没停在最顶就回到结果开头。
        return step < 0 && __fushiNavGoTop();
    }
    return __fushiNavGoTo(target);
}

function __fushiNavGoTo(target) {
    const entry = __fushiNavEntries()[target.entry];
    const block = __fushiNavBlocksOf(entry)[target.block];
    if (!block) return false;
    __fushiNavFollowBottom = false;
    __fushiNavCursor = target;
    // 蓝三角跟着走，制卡 / 发音快捷键才落在看着的词条上。
    if (typeof window.__fushiMarkDictionaryEntry === 'function') window.__fushiMarkDictionaryEntry(target.entry);
    // 只把按需渲染的占位转回真实高度；折起的词典保持折起（与目录跳转不同）。
    if (entry.classList.contains('fushi-lazy-entry')) __fushiUnlazyEntry(entry);
    const go = () => {
        if (!block.isConnected) return;
        __fushiTocScrollTo(block, __fushiTopBarsHeight());
        __fushiTocFlash(block);
    };
    if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => requestAnimationFrame(go));
    else go();
    __fushiNavScheduleState();
    return true;
}

// 上 / 下一个词条。按钮从看着的词条起步；与快捷键共用同一个落点（fushiFocusDictionaryEntry）。
function __fushiNavGoEntry(step) {
    const at = __fushiNavPosition();
    if (at.entry < 0) return false;
    const target = at.entry + step;
    if (target >= at.entries.length) return false;
    if (target < 0) return __fushiNavGoTop();
    return window.fushiFocusDictionaryEntry(target) === 'moved';
}

function __fushiNavGoTop() {
    const scroller = __fushiPopupScroller();
    if (!__fushiNavEntries().length || __fushiNavAtTop(scroller)) return false;
    __fushiNavFollowBottom = false;
    __fushiNavCursor = { entry: 0, block: 0 };
    __fushiNavScrollTo(scroller, 0, false);
    __fushiNavScheduleState();
    return true;
}

// 到底 = 到「全部结果」的底：尾批词条、按需渲染的占位、触底才加载的后续结果都还可能把底边往下
// 推，所以先贴住底边，每次内容变高再跟过去，直到用户自己滚动 / 点别处 / 按别的跳转。
function __fushiNavGoBottom() {
    const entries = __fushiNavEntries();
    if (!entries.length) return false;
    const scroller = __fushiPopupScroller();
    const m = __fushiNavMetrics(scroller);
    if (m.top >= m.max - 1 && !window._renderInProgress) return false;
    const lazy = entries.filter((e) => e.classList.contains('fushi-lazy-entry'));
    for (const e of lazy) __fushiUnlazyEntry(e);
    __fushiNavFollowBottom = true;
    __fushiNavStickBottom(lazy.length > 0 || !!window._renderInProgress);
    __fushiNavScheduleState();
    return true;
}

function __fushiNavStickBottom(instant) {
    if (!__fushiNavFollowBottom) return;
    const scroller = __fushiPopupScroller();
    const entries = __fushiNavEntries();
    if (!entries.length) return;
    const last = entries.length - 1;
    __fushiNavCursor = { entry: last, block: Math.max(0, __fushiNavBlocksOf(entries[last]).length - 1) };
    const m = __fushiNavMetrics(scroller);
    if (m.top < m.max - 1) __fushiNavScrollTo(scroller, m.max, instant);
}

// 弹窗动作执行体（fushiPopupRunAction）按 id 分派到这里；到头返回 false，这一下交还给页面。
window.fushiPopupJump = function (action) {
    if (__fushiArticleState()) return false;
    __fushiNavWatch();
    switch (action) {
        case 'dictprev': return __fushiNavGoDictionary(-1);
        case 'dictnext': return __fushiNavGoDictionary(1);
        case 'prev': return __fushiNavGoEntry(-1);
        case 'next': return __fushiNavGoEntry(1);
        case 'top': return __fushiNavGoTop();
        case 'bottom': return __fushiNavGoBottom();
        default: return false;
    }
};

// ---------- 跳转条：画什么 ----------
// 按钮不盖正文：画在弹窗卡片外面。三种画法共用一份状态（__fushiNavState）：
//   · app 内弹窗：网页画不出 WebView，由 Flutter 画（popupNavState 报状态，宿主调 fushiPopupJump /
//     fushiPopupJumpToDictionary 跳）；
//   · 应用外查词窗、浏览器扩展：宿主给出卡片与可用区域（fushiNavOutside.sync），这里把跳转条画在
//     宿主文档里、卡片旁边；
//   · 外面没地方、或整页查词没有「外面」：画在网页里，在正文上方单独占一行，正文往下让。
// 样式两种：竖条（默认）与词典书签（popupNavTabs）。
const NAV_SIZE_MIN = 70;
const NAV_SIZE_MAX = 200;
const RAIL_GAP = 8;
const RAIL_EDGE = 4;
const RAIL_PAD = 4;
const RAIL_SEP = 11;
const RAIL_SIZES = {
    mouse: { bar: 44, button: 36, min: 24, label: 34, tab: 30, tabs: 72, entry: 78 },
    touch: { bar: 48, button: 48, min: 32, label: 36, tab: 44, tabs: 76, entry: 104 },
};
const RAIL_HOLD_MS = 420;
const RAIL_REPEAT_MS = 170;
const RAIL_WHEEL_MS = 250;
// 词典多过这个数，列表里给一个筛选框。
const RAIL_FILTER_FROM = 9;
var __fushiNavPlacement = 'inline';
var __fushiNavCtx = null; // 宿主最近一次 sync 给的 { parent, card, area, avoid, hidden, onChange }
var __fushiNavSizeKey = '';
var __fushiNavSent = '';
var __fushiNavOuter = null; // 外侧跳转条
var __fushiNavInner = null; // 网页里的跳转条

function __fushiNavBlockName(block) {
    const body = block && block.querySelector('[data-dictionary]');
    const name = body ? body.getAttribute('data-dictionary') || '' : '';
    return name ? String(__fushiDictDisplayName(name) || name) : '';
}

// 跳转条要画的全部内容。字段与 app 的 popupNavState 契约一致。
function __fushiNavState(scroller) {
    const none = { visible: false, dictIndex: -1, dictTotal: 0, entryIndex: 0, entryTotal: 0,
        can: {}, dicts: [], prevDict: null, nextDict: null };
    if (!scroller || !__fushiNavWanted(scroller)) return none;
    const at = __fushiNavPosition();
    const line = __fushiStickyLine();
    const bottom = __fushiNavViewBottom(scroller);
    const named = (target) => target
        ? __fushiNavBlockName(__fushiNavBlocksOf(at.entries[target.entry])[target.block]) || null : null;
    return {
        visible: true,
        dictIndex: at.block,
        dictTotal: at.blocks.length,
        entryIndex: Math.max(0, at.entry),
        entryTotal: at.entries.length,
        can: __fushiNavAvailability(scroller),
        dicts: at.blocks.map((block) => {
            const rect = __fushiClientRect(block);
            return { name: __fushiNavBlockName(block), onScreen: rect.bottom > line + 1 && rect.top < bottom - 1 };
        }),
        prevDict: named(__fushiNavDictTarget(-1)),
        nextDict: named(__fushiNavDictTarget(1)),
    };
}

function __fushiNavViewBottom(scroller) {
    if (__fushiIsDocScroller(scroller)) return __fushiVisibleViewportHeight();
    return __fushiClientRect(scroller).bottom;
}

// 直接跳到当前词条的第 [index] 本。
window.fushiPopupJumpToDictionary = function (index) {
    if (__fushiArticleState()) return false;
    __fushiNavWatch();
    const at = __fushiNavPosition();
    if (at.entry < 0 || !(index >= 0) || index >= at.blocks.length) return false;
    return __fushiNavGoTo({ entry: at.entry, block: Math.floor(index) });
};

// ---------- 跳转条：多大、放哪 ----------
// 大小倍率（popupNavSize，百分比）；宿主没给（旧 app 配新扩展）按默认。触屏的点按区不跟着缩。
function __fushiNavScale(touch) {
    const value = Number(window.popupNavSize);
    const scale = Number.isFinite(value) && value > 0
        ? Math.min(NAV_SIZE_MAX, Math.max(NAV_SIZE_MIN, value)) / 100 : 1;
    return touch ? Math.max(1, scale) : scale;
}

// 按 [scale] 排；调大到哪面都放不下就逐档缩回 100%，再放不下才是 null。
function __fushiRailFit(touch, place) {
    for (let scale = __fushiNavScale(touch); ; scale = Math.max(1, scale - 0.1)) {
        const placed = place(scale);
        if (placed || scale <= 1) return placed;
    }
}

function __fushiNavTouch() {
    return document.documentElement.classList.contains('fushi-touch') || isCoarsePointerType();
}

// 这一刻有哪几段。
function __fushiRailParts(state) {
    const groups = __fushiNavGroups().map(([name]) => name);
    return {
        dictionary: groups.includes('dictionary') && state.dictTotal > 0,
        entry: groups.includes('entry') && state.entryTotal > 1,
        end: groups.includes('end'),
    };
}

// 一种样式在一个方向上、最长 [max] 时的尺寸；放不下返回 null。
function __fushiRailPlan(style, vertical, max, parts, count, touch, scale) {
    // 尺寸表都是 100% 时的：先按它排，画的时候整条缩放。
    const plan = __fushiRailPlanBase(style, vertical, max / scale, parts, count, touch);
    return plan && Object.assign(plan, { width: plan.width * scale, height: plan.height * scale, scale });
}

function __fushiRailPlanBase(style, vertical, max, parts, count, touch) {
    const size = touch ? RAIL_SIZES.touch : RAIL_SIZES.mouse;
    if (style === 'tabs' && parts.dictionary) {
        const entry = parts.entry ? (vertical ? size.entry : 116) + 4 : 0;
        const end = parts.end ? (vertical ? size.tab : 40) : 0;
        const wanted = entry + end + count * ((vertical ? size.tab : size.tabs) + 4);
        const least = entry + end + 2 * ((vertical ? size.tab : size.tabs) + 4);
        if (max < Math.min(wanted, least)) return null;
        const length = Math.min(wanted, max);
        return { style, vertical, width: vertical ? size.tabs : length, height: vertical ? length : size.tab + 6, button: size.tab, labels: true };
    }
    const segments = [parts.dictionary, parts.entry].filter(Boolean).length;
    // 两段都没有（都关了）时只剩到顶 / 到底两颗。
    const buttons = segments ? segments * 2 : parts.end ? 2 : 0;
    if (!buttons) return null;
    const label = vertical ? size.label : 68;
    const fixed = RAIL_PAD * 2 + Math.max(0, segments - 1) * RAIL_SEP;
    for (const labels of [true, false]) {
        const extra = fixed + (labels ? segments * label : 0);
        const button = Math.min(size.button, Math.floor((max - extra) / buttons));
        if (button < size.min || (labels && button < Math.min(28, size.button))) continue;
        const length = extra + buttons * button;
        return { style: 'bar', vertical, width: vertical ? size.bar : length, height: vertical ? length : size.bar, button, labels };
    }
    return null;
}

function __fushiRailHits(a, b) {
    return !!b && a.left < b.left + b.width && a.left + a.width > b.left &&
        a.top < b.top + b.height && a.top + a.height > b.top;
}

// 卡片外侧的落点：先用户选的那一侧，再另一侧，再上沿外、下沿外；不出 [area]、不盖 [avoid]（被查
// 的词）。四面都没地方返回 null。全部同一坐标系。
function __fushiRailPlace({ card, area, avoid, left, ratio, plan }) {
    const right = area.left + area.width - RAIL_EDGE;
    const bottom = area.top + area.height - RAIL_EDGE;
    const clampY = (y, h) => Math.max(area.top + RAIL_EDGE, Math.min(bottom - h, y));
    for (const onLeft of left ? [true, false] : [false, true]) {
        const size = plan(true, Math.min(area.height - RAIL_EDGE * 2, Math.max(card.height, 300)));
        if (!size) continue;
        const x = onLeft ? card.left - RAIL_GAP - size.width : card.left + card.width + RAIL_GAP;
        if (x < area.left + RAIL_EDGE || x + size.width > right) continue;
        const slack = card.height - size.height;
        const y = clampY(card.top + (slack > 0 ? slack * ratio : slack / 2), size.height);
        const tries = [y];
        if (avoid) tries.push(avoid.top + avoid.height + 2, avoid.top - size.height - 2);
        for (const top of tries) {
            const box = { left: x, top, width: size.width, height: size.height };
            if (top !== clampY(top, size.height) || __fushiRailHits(box, avoid)) continue;
            return Object.assign(box, { side: onLeft ? 'left' : 'right', slack: Math.max(0, slack), plan: size });
        }
    }
    const size = plan(false, Math.min(card.width, area.width - RAIL_EDGE * 2));
    if (!size) return null;
    for (const side of ['top', 'bottom']) {
        const top = side === 'top' ? card.top - RAIL_GAP - size.height : card.top + card.height + RAIL_GAP;
        if (top < area.top + RAIL_EDGE || top + size.height > bottom) continue;
        const ends = [card.left, card.left + card.width - size.width];
        for (const x of left ? ends : ends.reverse()) {
            const box = { left: Math.max(area.left + RAIL_EDGE, Math.min(right - size.width, x)), top,
                width: size.width, height: size.height };
            if (!__fushiRailHits(box, avoid)) return Object.assign(box, { side, slack: 0, plan: size });
        }
    }
    return null;
}

// ---------- 跳转条：画 ----------
// 自带 shadow root 与样式：它可能落在宿主网页或查词窗的外层文档里，那边没有 popup.css。颜色从弹窗根
// 上读算好的值（__fushiRailColors）。Fushi = 实色胶囊，Apple = 玻璃，墨水屏 = 黑白实线、无动画。
const RAIL_CSS = `
:host{all:initial;display:block;box-sizing:border-box;font-family:inherit;direction:ltr;-webkit-user-select:none;user-select:none;touch-action:manipulation;cursor:default}
*{box-sizing:border-box}
button{all:unset;box-sizing:border-box;display:flex;align-items:center;justify-content:center;flex:none;cursor:pointer;position:relative;color:inherit;-webkit-tap-highlight-color:transparent}
button>svg{width:22px;height:22px;fill:currentColor;pointer-events:none;transition:transform .18s cubic-bezier(.2,0,0,1)}
button:active>svg{transform:scale(.82)}
button[aria-disabled="true"]{opacity:.34;cursor:default}
button[aria-disabled="true"]>svg{transform:none}
.rail{position:relative;width:100%;height:100%;display:flex;align-items:center;color:var(--r-fg);font-size:11px;line-height:1.3;animation:in .26s cubic-bezier(.2,0,0,1)}
.v{flex-direction:column}
@keyframes in{from{opacity:0;transform:scale(.92)}}
.bar{background:var(--r-bg);border-radius:var(--r-radius,22px);box-shadow:var(--r-shadow);justify-content:center;overflow:hidden}
.bar.v{padding:4px 0}.bar.h{padding:0 4px}
.bar .btn{border-radius:999px}
.bar.v .btn{width:100%;height:var(--r-btn)}.bar.h .btn{height:100%;width:var(--r-btn)}
.btn::before,.label::before{content:"";position:absolute;inset:2px 4px;border-radius:999px;transition:background-color .15s ease}
.label::before{border-radius:12px}
button:not([aria-disabled="true"]):hover::before{background:color-mix(in srgb,currentColor 12%,transparent)}
button:focus-visible::before{box-shadow:inset 0 0 0 2px currentColor}
.label{flex-direction:column;text-align:center;font-variant-numeric:tabular-nums;white-space:nowrap}
.bar.v .label{width:100%;height:var(--r-label)}.bar.h .label{width:68px;height:100%}
.label span{position:relative;max-width:100%;overflow:hidden;text-overflow:ellipsis}
.label.pending{color:var(--r-accent)}
.sep{flex:none;background:currentColor;opacity:.25}
.v>.sep{width:20px;height:1px;margin:5px 0}.h>.sep{width:1px;height:20px;margin:0 5px}
.tabs{gap:4px;color:var(--r-low-fg)}
.tabs.v{align-items:stretch}
.entry{flex:none;display:flex;align-items:center;justify-content:center;background:var(--r-bg);color:var(--r-fg);box-shadow:var(--r-shadow);overflow:hidden}
.v>.entry{flex-direction:column;width:60px;height:var(--r-entry);border-radius:4px 14px 14px 4px}
.h>.entry{width:116px;height:var(--r-tab);border-radius:14px 14px 4px 4px;align-self:flex-end}
.v>.entry .btn{width:100%;flex:1}.h>.entry .btn{height:100%;width:28px}
.v>.entry .label{width:100%;height:30px}.h>.entry .label{flex:1;height:100%}
.list{flex:1 1 auto;min-width:0;min-height:0;display:flex;gap:4px;overflow:auto;scrollbar-width:none;overscroll-behavior:contain}
.list::-webkit-scrollbar{display:none}
.v>.list{flex-direction:column;align-items:flex-start}.h>.list{align-items:flex-end}
.tab{display:block;text-align:center;padding:0 8px;font-size:12px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;background:linear-gradient(var(--r-low),var(--r-low)),var(--r-back);color:var(--r-low-fg);line-height:var(--r-tab);height:var(--r-tab);transition:width .2s cubic-bezier(.2,0,0,1),background-color .15s ease}
.v .tab{width:64px;border-radius:4px 10px 10px 4px}.h .tab{width:72px;border-radius:10px 10px 4px 4px}
.left .tab{align-self:flex-end;border-radius:10px 4px 4px 10px}.left>.entry{align-self:flex-end;border-radius:14px 4px 4px 14px}
.below .tab{border-radius:4px 4px 10px 10px}.below>.list,.below>.entry{align-items:flex-start;align-self:flex-start}
.backed.tabs{background:linear-gradient(var(--r-low),var(--r-low)),var(--r-back);border-radius:var(--r-radius);overflow:hidden}
.tab.seen{background:var(--r-bg);color:var(--r-fg)}
.tab.now{background:var(--r-accent);color:var(--r-on-accent)}
.v .tab.now{width:72px}
.tab:focus-visible{outline:2px solid var(--r-accent);outline-offset:-2px}
.end{background:linear-gradient(var(--r-low),var(--r-low)),var(--r-back);border-radius:10px;height:var(--r-tab);width:40px}
.left>.end{align-self:flex-end}
.tip{position:absolute;z-index:1;pointer-events:none;white-space:nowrap;max-width:260px;overflow:hidden;text-overflow:ellipsis;padding:4px 10px;border-radius:8px;font-size:12px;background:var(--r-tip);color:var(--r-tip-fg);opacity:0;transition:opacity .12s ease}
.tip.on{opacity:1}
.apple .tab.seen{background:color-mix(in srgb,var(--r-accent) 16%,var(--r-back))}
.apple .tab.now{background:var(--r-accent)}
.apple.bar{background:color-mix(in srgb,var(--r-bg) 72%,transparent);-webkit-backdrop-filter:blur(24px) saturate(1.8);backdrop-filter:blur(24px) saturate(1.8)}
.solid.bar{background:var(--r-bg);-webkit-backdrop-filter:none;backdrop-filter:none}
.eink,.eink *,.still,.still *{animation:none!important;transition:none!important}
.eink button:active>svg,.still button:active>svg{transform:none}
.eink.bar,.eink .entry,.eink .tab,.eink .end{border:1px solid var(--r-fg);box-shadow:none}
.eink .tab.seen{border-width:2px}
.eink button:not([aria-disabled="true"]):active{background:var(--r-fg);color:var(--r-bg)}
`;

function __fushiRailSkin() {
    const probe = el('div', {});
    __fushiTocSkinOf(probe);
    const has = (name) => probe.classList.contains(name);
    return { eink: has('is-eink'), apple: has('is-apple'), still: has('no-motion'),
        solid: document.documentElement.classList.contains('fushi-solid-backdrop') };
}

function __fushiRailColors(skin) {
    const container = __fushiContainer();
    const style = getComputedStyle(container || document.documentElement);
    const pick = (fallback, ...names) => {
        for (const name of names) {
            const value = style.getPropertyValue(name).trim();
            if (value) return value;
        }
        return fallback;
    };
    const text = pick('#222', '--text-color');
    const back = pick('#fff', '--background-color');
    if (skin.eink) {
        return { bg: back, fg: text, low: back, 'low-fg': text, accent: text, 'on-accent': back, tip: text, 'tip-fg': back, shadow: 'none' };
    }
    const accent = pick('#4a66ac', '--fa-accent', '--md-sys-color-primary', '--md-primary');
    const shadow = '0 1px 3px rgba(0,0,0,.3),0 4px 12px rgba(0,0,0,.18)';
    const surface = pick(back, '--md-surface-container-high', '--surface-container-high');
    if (skin.apple) {
        return { bg: back, fg: accent, low: surface, 'low-fg': text, accent, 'on-accent': pick('#fff', '--md-on-primary'), tip: text, 'tip-fg': back, shadow };
    }
    return {
        bg: pick(surface, '--md-sys-color-secondary-container', '--md-secondary-container'),
        fg: pick(text, '--md-sys-color-on-secondary-container', '--md-on-secondary-container'),
        low: surface, 'low-fg': text, accent,
        'on-accent': pick('#fff', '--md-sys-color-on-primary', '--md-on-primary'),
        tip: text, 'tip-fg': back, shadow,
    };
}

function __fushiRailCount(dict, current, total) {
    return dict ? __fushiTocText('NavDictionaryCount', 'Dict. {current}/{total}', { current, total })
        : __fushiTocText('NavEntryCount', 'Entry {current}/{total}', { current, total });
}

// 一根跳转条。[doc] 是它落在的文档。
function __fushiRailCreate(doc) {
    const host = doc.createElement('div');
    host.className = 'fushi-nav-rail';
    host.setAttribute('role', 'toolbar');
    const root = host.attachShadow({ mode: 'open' });
    const css = doc.createElement('style');
    css.textContent = RAIL_CSS;
    const body = doc.createElement('div');
    const tip = doc.createElement('div');
    tip.className = 'tip';
    root.append(css, body, tip);
    const rail = { host, root, body, tip, key: '', box: null, state: null, pending: -1, timer: 0, parts: {} };
    // 不抢正文 / 网页的焦点与选区，也不让宿主把这一下当成「点弹窗外面」。
    host.addEventListener('mousedown', (e) => e.preventDefault());
    for (const type of ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click', 'dblclick', 'touchstart', 'touchend', 'contextmenu']) {
        host.addEventListener(type, (e) => e.stopPropagation());
    }
    host.addEventListener('pointerdown', (e) => __fushiRailDragStart(rail, e));
    return rail;
}

function __fushiRailButton(rail, cls, action, icon, run) {
    const doc = rail.host.ownerDocument;
    const button = doc.createElement('button');
    button.className = cls;
    button.type = 'button';
    button.dataset.nav = action;
    if (icon) button.innerHTML = iconSvg(icon);
    let repeat = 0;
    let repeated = false;
    const stop = () => { clearTimeout(repeat); repeat = 0; };
    if (action === 'dictprev' || action === 'dictnext') {
        // 按住连着走。
        button.addEventListener('pointerdown', (e) => {
            if (e.button > 0) return;
            repeated = false;
            stop();
            rail.stopHold = stop; // 拖起来就不再连走
            const step = () => {
                repeated = true;
                if (run()) repeat = setTimeout(step, RAIL_REPEAT_MS);
            };
            repeat = setTimeout(step, RAIL_HOLD_MS);
        });
        for (const type of ['pointerup', 'pointerleave', 'pointercancel']) button.addEventListener(type, stop);
    }
    button.addEventListener('click', (e) => {
        e.preventDefault();
        if (rail.dragged || repeated || button.getAttribute('aria-disabled') === 'true') { repeated = false; return; }
        run();
    });
    button.addEventListener('pointerenter', (e) => { if (e.pointerType !== 'touch') __fushiRailTip(rail, button); });
    button.addEventListener('focus', () => { if (button.matches(':focus-visible')) __fushiRailTip(rail, button); });
    for (const type of ['pointerleave', 'pointerdown', 'blur']) button.addEventListener(type, () => __fushiRailTip(rail, null));
    return button;
}

function __fushiRailLabelNode(rail, kind) {
    const button = __fushiRailButton(rail, 'label', kind, null,
        () => (kind === 'dictionaries' ? __fushiRailDictMenu(rail, button) : __fushiRailEndMenu(rail, button)));
    button.setAttribute('aria-haspopup', 'menu');
    const doc = rail.host.ownerDocument;
    button.append(doc.createElement('span'), doc.createElement('span'));
    if (kind === 'dictionaries') {
        // 滚轮只预选，停下来才跳：中间不一路乱滚。
        button.addEventListener('wheel', (e) => {
            const total = rail.state ? rail.state.dictTotal : 0;
            if (!total || !e.deltaY) return;
            e.preventDefault();
            e.stopPropagation();
            const from = rail.pending >= 0 ? rail.pending : Math.max(0, rail.state.dictIndex);
            rail.pending = Math.max(0, Math.min(total - 1, from + (e.deltaY > 0 ? 1 : -1)));
            __fushiRailPaint(rail);
            __fushiRailTip(rail, button);
            clearTimeout(rail.timer);
            rail.timer = setTimeout(() => {
                const index = rail.pending;
                rail.pending = -1;
                window.fushiPopupJumpToDictionary(index);
                __fushiRailPaint(rail);
            }, RAIL_WHEEL_MS);
        }, { passive: false });
    }
    return button;
}

function __fushiRailTipText(rail, action) {
    const state = rail.state;
    if (action === 'dictionaries') {
        const index = rail.pending >= 0 ? rail.pending : state.dictIndex;
        return state.dicts[index] ? state.dicts[index].name : __fushiTocText('NavChooseDictionary', 'Choose dictionary');
    }
    if (action === 'dictprev' && state.prevDict) {
        return __fushiTocText('NavPrevDictionaryNamed', 'Previous: {name}', { name: state.prevDict });
    }
    if (action === 'dictnext' && state.nextDict) {
        return __fushiTocText('NavNextDictionaryNamed', 'Next: {name}', { name: state.nextDict });
    }
    if (/^dict:/.test(action)) return state.dicts[Number(action.slice(5))].name;
    return __fushiNavLabel(action === 'ends' ? 'more' : action);
}

// 提示画在卡片那一侧。查词窗只有卡片和跳转条两块区域看得见，提示得画进卡片里（rail.tipIn）。
function __fushiRailTip(rail, button) {
    if (!button || !rail.state) {
        rail.tip.classList.remove('on');
        return;
    }
    const text = __fushiRailTipText(rail, button.dataset.nav);
    const inside = rail.host.ownerDocument !== document;
    const parent = inside ? document.body : rail.root;
    if (rail.tip.ownerDocument !== document && inside) {
        rail.tip = el('div', { className: 'fushi-nav-tip' });
    }
    if (rail.tip.parentNode !== parent) parent.appendChild(rail.tip);
    rail.tip.textContent = text;
    const at = button.getBoundingClientRect();
    const own = rail.host.getBoundingClientRect();
    const s = rail.tip.style;
    s.left = s.right = s.top = s.bottom = 'auto';
    const side = rail.box ? rail.box.side : 'right';
    if (inside) {
        const zoom = __fushiPopupContentZoom();
        const card = __fushiNavCtx ? __fushiNavCtx.card : { left: 0, top: 0 };
        const box = rail.box || { left: 0, top: 0 };
        const x = box.left - card.left + (at.left - own.left);
        const y = box.top - card.top + (at.top - own.top) + at.height / 2 - 13;
        if (side === 'left') s.left = '8px'; else if (side === 'right') s.right = '8px'; else s.left = Math.max(8, x) / zoom + 'px';
        s.top = (side === 'top' ? 8 : Math.max(8, Math.min(window.innerHeight - 34, y))) / zoom + 'px';
    } else {
        const scale = own.width / (rail.host.offsetWidth || own.width) || 1;
        if (side === 'left') s.left = 'calc(100% + 6px)';
        else if (side === 'right') s.right = 'calc(100% + 6px)';
        else s.left = (at.left - own.left) / scale + 'px';
        if (side === 'top') s.top = 'calc(100% + 6px)';
        else if (side === 'bottom') s.bottom = 'calc(100% + 6px)';
        else s.top = ((at.top + at.height / 2 - own.top) / scale - 13) + 'px';
    }
    rail.tip.classList.add('on');
}

// 菜单开在弹窗里、挨着跳转条。跳转条在卡片外时锚在卡片靠它的那条边上；[tall]（词典列表）从卡片顶上
// 开始，整张卡片的高都用得上。
function __fushiRailAnchor(rail, button, tall) {
    if (rail !== __fushiNavOuter) return button;
    const rect = () => {
        const at = button.getBoundingClientRect();
        const card = __fushiNavCtx.card;
        const own = rail.host.getBoundingClientRect();
        // 弹窗在 iframe 里时，坐标从外层文档换算到弹窗里。
        const foreign = rail.host.ownerDocument !== document;
        const dx = foreign ? rail.box.left - card.left - own.left : 0;
        const dy = foreign ? rail.box.top - card.top - own.top : 0;
        const left = foreign ? 0 : card.left;
        const top = foreign ? 0 : card.top;
        const clamp = (v, lo, size) => Math.max(lo + 8, Math.min(lo + size - 12, v));
        const x = clamp(at.left + dx, left, card.width);
        const y = tall ? top + 4 : clamp(at.top + dy, top, card.height);
        return { left: x, right: x + 4, top: y, bottom: y + 4, width: 4, height: 4, x, y };
    };
    return { getBoundingClientRect: rect };
}

function __fushiRailToggleMenu(rail, button, spec) {
    if (__fushiTocMenu && __fushiTocMenu.kind === 'nav' && __fushiTocMenu.owner === button) {
        __fushiTocCloseMenu();
        return true;
    }
    __fushiRailTip(rail, null);
    const menu = __fushiTocOpenMenu(__fushiRailAnchor(rail, button, 'filter' in spec), Object.assign({ kind: 'nav' }, spec));
    __fushiTocMenu.owner = button;
    if (spec.filter) __fushiRailFilter(menu, spec.filter);
    return true;
}

function __fushiRailEndRows(rail) {
    return ['top', 'bottom'].map((action) => ({
        kind: 'item', label: __fushiNavLabel(action), icon: NAV_GLYPHS[action], dim: !rail.state.can[action],
        onActivate: () => { __fushiTocCloseMenu(); window.fushiPopupJump(action); },
    }));
}

function __fushiRailEndMenu(rail, button) {
    return __fushiRailToggleMenu(rail, button, { ariaLabel: __fushiNavLabel('more'), rows: __fushiRailEndRows(rail) });
}

function __fushiRailDictMenu(rail, button) {
    const parts = __fushiRailParts(rail.state);
    return __fushiRailToggleMenu(rail, button, {
        ariaLabel: __fushiTocText('NavChooseDictionary', 'Choose dictionary'),
        filter: rail.state.dicts.length >= RAIL_FILTER_FROM
            ? __fushiTocText('NavDictionaryFilter', 'Filter dictionaries') : '',
        rows: rail.state.dicts.map((dict, index) => ({
            kind: 'item', label: dict.name, current: index === rail.state.dictIndex, ctx: false,
            onActivate: () => { __fushiTocCloseMenu(); window.fushiPopupJumpToDictionary(index); },
        })),
        footer: parts.end ? __fushiRailEndRows(rail) : null,
    });
}

// 词典多：列表排成多列，上面一个筛选框，边打边筛，回车跳第一个。
function __fushiRailFilter(menu, label) {
    menu.classList.add('is-nav-dicts');
    const input = el('input', { className: 'fushi-nav-filter', type: 'text', placeholder: label });
    input.setAttribute('aria-label', label);
    input.setAttribute('autocomplete', 'off');
    const rows = Array.from(menu.querySelectorAll('.fushi-toc-list > .fushi-toc-row'));
    input.addEventListener('input', () => {
        const want = __fushiTocNorm(input.value).toLowerCase();
        for (const row of rows) {
            row.hidden = !!want && !__fushiTocNorm(row.textContent).toLowerCase().includes(want);
            if (row.hidden) row.removeAttribute('data-focusable'); else row.setAttribute('data-focusable', '1');
        }
    });
    input.addEventListener('keydown', (e) => {
        if (e.key === 'Escape' || e.key === 'ArrowDown' || e.key === 'Tab') return;
        e.stopPropagation();
        const first = e.key === 'Enter' && !e.isComposing && rows.find((row) => !row.hidden);
        if (first) { e.preventDefault(); first.__fushiActivate(); }
    });
    menu.insertBefore(input, menu.firstChild);
    __fushiTocPositionMenu(menu, __fushiTocMenu.anchor, 560);
    __fushiTocMenuFocus(menu, rows.find((row) => row.classList.contains('is-current')) || rows[0]);
    if (!__fushiNavTouch()) input.focus({ preventScroll: true });
}

// 结构（样式 / 方向 / 有哪几段 / 词典名）变了才重建，其余只改文字和状态。
function __fushiRailUpdate(rail, state, box) {
    const plan = box.plan;
    const parts = __fushiRailParts(state);
    const skin = __fushiRailSkin();
    const touch = __fushiNavTouch();
    const size = touch ? RAIL_SIZES.touch : RAIL_SIZES.mouse;
    rail.state = state;
    rail.box = box;
    if (rail.pending >= state.dictTotal) rail.pending = -1;
    const key = JSON.stringify([plan.style, plan.vertical, plan.labels, parts, skin.apple,
        plan.style === 'tabs' ? state.dicts.map((d) => d.name) : 0]);
    if (key !== rail.key) {
        rail.key = key;
        __fushiRailBuild(rail, plan, parts);
    }
    rail.body.className = ['rail', plan.style, plan.vertical ? 'v' : 'h', box.side === 'left' ? 'left' : '',
        box.side === 'bottom' ? 'below' : '', skin.eink ? 'eink' : skin.apple ? 'apple' : '',
        skin.still ? 'still' : '', rail.backed ? 'backed' : '', skin.solid ? 'solid' : ''].filter(Boolean).join(' ');
    const colors = Object.assign({ back: getComputedStyle(__fushiContainer()).getPropertyValue('--background-color').trim() || '#fff' }, __fushiRailColors(skin));
    for (const name of Object.keys(colors)) rail.host.style.setProperty('--r-' + name, colors[name]);
    const px = { btn: plan.button, label: size.label, tab: size.tab, entry: size.entry };
    for (const name of Object.keys(px)) rail.host.style.setProperty('--r-' + name, px[name] + 'px');
    const parentZoom = box.parentZoom > 0 ? box.parentZoom : 1;
    rail.host.style.zoom = String(plan.scale / parentZoom);
    rail.host.style.width = box.width / plan.scale + 'px';
    rail.host.style.height = box.height / plan.scale + 'px';
    rail.host.setAttribute('aria-label', __fushiTocText('NavButtons', 'Jump buttons'));
    __fushiRailPaint(rail);
}

function __fushiRailBuild(rail, plan, parts) {
    const doc = rail.host.ownerDocument;
    const nodes = [];
    const jump = (action) => __fushiRailButton(rail, 'btn', action, NAV_GLYPHS[action], () => window.fushiPopupJump(action));
    const segment = (prev, kind, next) => [jump(prev), ...(plan.labels ? [__fushiRailLabelNode(rail, kind)] : []), jump(next)];
    if (plan.style === 'tabs') {
        if (parts.entry) {
            const entry = doc.createElement('div');
            entry.className = 'entry';
            entry.append(...segment('prev', 'ends', 'next'));
            nodes.push(entry);
        }
        const list = doc.createElement('div');
        list.className = 'list';
        rail.state.dicts.forEach((dict, index) => {
            const tab = __fushiRailButton(rail, 'tab', 'dict:' + index, null, () => window.fushiPopupJumpToDictionary(index));
            tab.textContent = dict.name;
            list.appendChild(tab);
        });
        list.addEventListener('wheel', (e) => {
            e.stopPropagation();
            if (!plan.vertical) { list.scrollLeft += e.deltaY; e.preventDefault(); }
        }, { passive: false });
        nodes.push(list);
        if (parts.end) {
            const end = __fushiRailButton(rail, 'end', 'ends', 'navMore', () => __fushiRailEndMenu(rail, end));
            nodes.push(end);
        }
    } else if (!parts.dictionary && !parts.entry) {
        nodes.push(jump('top'), jump('bottom'));
    } else {
        if (parts.dictionary) nodes.push(...segment('dictprev', 'dictionaries', 'dictnext'));
        if (parts.dictionary && parts.entry) {
            const sep = doc.createElement('span');
            sep.className = 'sep';
            nodes.push(sep);
        }
        if (parts.entry) nodes.push(...segment('prev', 'ends', 'next'));
    }
    rail.body.replaceChildren(...nodes);
    rail.now = null;
}

function __fushiRailPaint(rail) {
    const state = rail.state;
    const set = (node, name, value) => { if (node.getAttribute(name) !== value) node.setAttribute(name, value); };
    rail.body.querySelectorAll('button').forEach((button) => {
        const action = button.dataset.nav;
        if (action in state.can) set(button, 'aria-disabled', state.can[action] ? 'false' : 'true');
        set(button, 'aria-label', __fushiRailTipText(rail, action));
        if (action === 'dictionaries' || (action === 'ends' && button.classList.contains('label'))) {
            const dict = action === 'dictionaries';
            const index = dict ? (rail.pending >= 0 ? rail.pending : state.dictIndex) : state.entryIndex;
            const total = dict ? state.dictTotal : state.entryTotal;
            const text = __fushiRailCount(dict, index + 1, total);
            // 「词典 2/8」竖着分两行：数字前面是名字，后面是数。
            const split = text.search(/\s*\d/);
            const [name, number] = button.children;
            const lines = split > 0 ? [text.slice(0, split).trim(), text.slice(split).trim()] : ['', text];
            if (name.textContent !== lines[0]) name.textContent = lines[0];
            if (number.textContent !== lines[1]) number.textContent = lines[1];
            button.classList.toggle('pending', dict && rail.pending >= 0);
            set(button, 'aria-label', text);
        } else if (button.classList.contains('tab')) {
            const index = Number(action.slice(5));
            const now = index === state.dictIndex;
            button.classList.toggle('now', now);
            button.classList.toggle('seen', !now && state.dicts[index].onScreen);
            set(button, 'aria-current', now ? 'true' : 'false');
            if (now && rail.now !== index) {
                rail.now = index;
                const list = button.parentNode;
                list.scrollTop = button.offsetTop - list.offsetTop - (list.clientHeight - button.offsetHeight) / 2;
                list.scrollLeft = button.offsetLeft - list.offsetLeft - (list.clientWidth - button.offsetWidth) / 2;
            }
        }
    });
}

function __fushiRailRemove(rail) {
    if (!rail) return;
    clearTimeout(rail.timer);
    rail.pending = -1;
    if (rail.tip.parentNode && rail.tip.parentNode !== rail.root) rail.tip.remove();
    rail.tip.classList.remove('on');
    if (rail.host.parentNode) rail.host.remove();
}

// ---------- 按住上下拖 ----------
// 宿主存不了（没有写设置的桥）就不给拖：松手又弹回去比不能拖更糟。
function __fushiRailDragStart(rail, e) {
    const slack = rail.box ? rail.box.slack : 0;
    rail.dragged = false;
    if (!(slack > 0) || e.button > 0 || !__fushiSettingsHostKind()) return;
    const view = rail.host.ownerDocument.defaultView;
    const start = { y: e.screenY, ratio: __fushiNavRatio(), id: e.pointerId };
    const move = (ev) => {
        if (ev.pointerId !== start.id) return;
        const dy = ev.screenY - start.y;
        if (!rail.dragged && Math.abs(dy) < NAV_DRAG_SLOP) return;
        rail.dragged = true;
        __fushiNavDragging = true;
        if (rail.stopHold) rail.stopHold();
        __fushiRailTip(rail, null);
        ev.preventDefault();
        window.popupNavPosition = Math.min(1, Math.max(0, start.ratio + dy / slack)) * 100;
        __fushiNavReposition();
    };
    const end = (ev) => {
        if (ev.pointerId !== start.id) return;
        view.removeEventListener('pointermove', move, true);
        view.removeEventListener('pointerup', end, true);
        view.removeEventListener('pointercancel', end, true);
        if (!rail.dragged) return;
        __fushiNavDragging = false;
        // 松手后浏览器还会补一次 click：等它过去再认点按。
        setTimeout(() => { rail.dragged = false; }, 0);
        window.popupNavPosition = Math.round(window.popupNavPosition);
        __fushiWritePopupSetting(NAV_POSITION_SETTING, window.popupNavPosition);
    };
    view.addEventListener('pointermove', move, true);
    view.addEventListener('pointerup', end, true);
    view.addEventListener('pointercancel', end, true);
}

function __fushiNavReposition() {
    if (__fushiNavCtx && __fushiNavPlacement === 'outside') __fushiNavCtx.onChange();
    else __fushiNavUpdate();
}

// ---------- 画在外面 ----------
// 宿主量过四周，告诉网页画不画得出去。
window.fushiNavSetPlacement = function (placement) {
    const next = placement === 'outside' ? 'outside' : 'inline';
    if (next === __fushiNavPlacement) return false;
    __fushiNavPlacement = next;
    __fushiNavUpdate();
    return true;
};

// 应用外查词窗与浏览器扩展：宿主摆好卡片后调，返回跳转条占的矩形（没画返回 null）。
window.fushiNavOutside = {
    sync(ctx) {
        __fushiNavCtx = ctx;
        const scroller = __fushiPopupScroller();
        const state = ctx.hidden ? { visible: false } : __fushiNavState(scroller);
        __fushiNavSizeKey = __fushiNavKeyOf(state);
        if (!state.visible) {
            __fushiRailRemove(__fushiNavOuter);
            return null;
        }
        const parts = __fushiRailParts(state);
        const touch = __fushiNavTouch();
        const style = window.popupNavTabs === true ? 'tabs' : 'bar';
        const box = __fushiRailFit(touch, (scale) => __fushiRailPlace({
            card: ctx.card, area: ctx.area, avoid: ctx.avoid,
            left: window.popupNavLeft === true, ratio: __fushiNavRatio(),
            plan: (vertical, max) => __fushiRailPlan(style, vertical, max, parts, state.dictTotal, touch, scale),
        }));
        window.fushiNavSetPlacement(box ? 'outside' : 'inline');
        if (!box) {
            __fushiRailRemove(__fushiNavOuter);
            return null;
        }
        const doc = ctx.parent.ownerDocument;
        if (!__fushiNavOuter || __fushiNavOuter.host.ownerDocument !== doc) {
            __fushiRailRemove(__fushiNavOuter);
            __fushiNavOuter = __fushiRailCreate(doc);
        }
        const rail = __fushiNavOuter;
        rail.backed = !!ctx.radius;
        __fushiRailUpdate(rail, state, box);
        const s = rail.host.style;
        s.position = ctx.fixed ? 'fixed' : 'absolute';
        // zoom 也乘自己的 left / top。
        s.left = box.left / box.plan.scale + 'px';
        s.top = box.top / box.plan.scale + 'px';
        s.zIndex = '2147483647';
        if (ctx.radius) { s.setProperty('--r-radius', `calc(${ctx.radius} / ${box.plan.scale})`); s.setProperty('--r-shadow', 'none'); }
        if (rail.host.parentNode !== ctx.parent) ctx.parent.appendChild(rail.host);
        return { left: box.left, top: box.top, width: box.width, height: box.height };
    },
    remove() {
        __fushiNavCtx = null;
        __fushiRailRemove(__fushiNavOuter);
        __fushiNavOuter = null;
        __fushiNavPlacement = 'inline';
    },
    host: () => (__fushiNavOuter && __fushiNavOuter.host.isConnected ? __fushiNavOuter.host : null),
};

// 决定跳转条多大的几样：变了要宿主重摆。
function __fushiNavKeyOf(state) {
    return state.visible ? JSON.stringify([state.dictTotal, state.entryTotal, window.popupNavTabs === true,
        window.popupNavLeft === true, __fushiNavGroups().map(([name]) => name), window.popupNavPosition, window.popupNavSize]) : '';
}

// ---------- 画在网页里 ----------
// 正文上方单独一行，与内容内搜索条同一种粘顶：词条头、词典标题的粘顶线让到它下面（--fushi-nav-row）。
function __fushiNavRowHeight() {
    return __fushiNavBar && __fushiNavBar.isConnected ? __fushiElementLayoutHeight(__fushiNavBar) : 0;
}

function __fushiNavLayoutInline(scroller, state) {
    const container = __fushiContainer();
    const zoom = __fushiPopupContentZoom();
    const width = (__fushiIsDocScroller(scroller) ? document.documentElement.clientWidth : scroller.clientWidth * zoom);
    const style = window.popupNavTabs === true ? 'tabs' : 'bar';
    const touch = __fushiNavTouch();
    const plan = __fushiRailFit(touch, (scale) =>
        __fushiRailPlan(style, false, width - 16, __fushiRailParts(state), state.dictTotal, touch, scale));
    if (!plan) return false;
    if (!__fushiNavBar) {
        __fushiNavBar = el('div', {});
        __fushiNavInner = __fushiRailCreate(document);
        __fushiNavBar.appendChild(__fushiNavInner.host);
        __fushiOwnDrags(__fushiNavBar);
    }
    const bar = __fushiNavBar;
    bar.className = 'fushi-nav' + (window.popupNavLeft === true ? ' is-left' : '');
    // 按钮大小按视觉 px 定，不随弹窗缩放：parentZoom 记在 box 里，滚动刷态重进 __fushiRailUpdate
    // 时沿用同一换算，不再把 / zoom 冲回 plan.scale 导致按钮排向下溢出盖住吸顶头（#6278）。
    __fushiRailUpdate(__fushiNavInner, state,
        { left: 0, top: 0, width: plan.width, height: plan.height, side: 'top', slack: 0, plan, parentZoom: zoom });
    const rowHeight = (plan.height + 8) / zoom + 'px';
    bar.style.height = rowHeight;
    __fushiMountTopBar(bar);
    __fushiNavSetRow(container, rowHeight);
    return true;
}

// 只在挂上 / 摘下那一刻写：自定义属性会继承，改一次整页节点都要重算样式。
function __fushiNavSetRow(container, height) {
    const nodes = [container, __fushiFind && __fushiFind.bar];
    for (const node of nodes) {
        const style = node && node.style;
        if (!style || typeof style.setProperty !== 'function' || style.getPropertyValue('--fushi-nav-row') === height) continue;
        if (height) style.setProperty('--fushi-nav-row', height); else style.removeProperty('--fushi-nav-row');
    }
}

// 文档宿主：容器后面垫出宿主悬浮控件占的高度，正文末尾才滚得到它上边。
function __fushiNavSyncSpacer(scroller) {
    const container = __fushiContainer();
    const cover = (window.__fushiBottomCoverPx || 0) / __fushiPopupContentZoom();
    const height = __fushiNavEntries().length ? cover : 0;
    if (!(height > 0) || !container.parentNode || !__fushiIsDocScroller(scroller)) {
        if (__fushiNavSpacer && __fushiNavSpacer.parentNode) __fushiNavSpacer.parentNode.removeChild(__fushiNavSpacer);
        return;
    }
    if (!__fushiNavSpacer) __fushiNavSpacer = el('div', { className: 'fushi-nav-spacer', 'aria-hidden': 'true' });
    __fushiNavSpacer.style.height = height + 'px';
    if (container.nextSibling !== __fushiNavSpacer) {
        container.parentNode.insertBefore(__fushiNavSpacer, container.nextSibling);
    }
}

function __fushiNavUnmount() {
    if (__fushiNavBar && __fushiNavBar.parentNode) __fushiNavBar.parentNode.removeChild(__fushiNavBar);
    __fushiNavSetRow(__fushiContainer(), '');
}

// 该有就画、不该有就摘，并重算尺寸与可点状态。幂等：渲染、增量追加、改宽、内容变高都调它。
function __fushiNavUpdate() {
    const container = __fushiContainer();
    if (!container || typeof container.querySelectorAll !== 'function') return;
    const scroller = __fushiPopupScroller();
    if (scroller) {
        const state = __fushiNavState(scroller);
        if (!state.visible && __fushiTocMenu && __fushiTocMenu.kind === 'nav') __fushiTocCloseMenu();
        if (!(state.visible && __fushiNavPlacement === 'inline' && __fushiNavLayoutInline(scroller, state))) {
            __fushiNavUnmount();
        }
        __fushiNavPublish(state);
        if (window.popupNavButtons === true || __fushiNavSpacer || window.__fushiBottomCoverPx) __fushiNavSyncSpacer(scroller);
    }
    if (window.popupNavButtons === true) __fushiNavObserve(container);
    __fushiNavStickBottom(true);
}
window.__fushiNavUpdate = __fushiNavUpdate;

// 状态交给画在外面的那一根：尺寸变了请宿主重摆，否则就地改；app 则报给 Flutter。
function __fushiNavPublish(state) {
    if (__fushiNavCtx) {
        if (__fushiNavCtx.hidden) return;
        if (__fushiNavKeyOf(state) !== __fushiNavSizeKey) __fushiNavCtx.onChange();
        else if (__fushiNavOuter && __fushiNavOuter.host.isConnected && state.visible) {
            __fushiRailUpdate(__fushiNavOuter, state, __fushiNavOuter.box);
        }
        return;
    }
    if (window.__fushiRoot || !fushiHasBridge('popupNavState') || !window.flutter_inappwebview) return;
    const sent = JSON.stringify(state);
    if (sent === __fushiNavSent) return;
    __fushiNavSent = sent;
    __fushiPopupBridge.callHandler('popupNavState', state);
}

window.__fushiNavRefreshIcons = function () {
    for (const rail of [__fushiNavInner, __fushiNavOuter]) if (rail) rail.key = '';
    __fushiNavUpdate();
};

function __fushiNavRefreshState() {
    const scroller = __fushiPopupScroller();
    if (!scroller) return;
    const state = __fushiNavState(scroller);
    if (__fushiNavBar && __fushiNavBar.isConnected && state.visible) {
        if (!__fushiNavInner.box || __fushiNavInner.box.parentZoom !== __fushiPopupContentZoom()) {
            __fushiNavLayoutInline(scroller, state);
        } else {
            __fushiRailUpdate(__fushiNavInner, state, __fushiNavInner.box);
        }
    }
    __fushiNavPublish(state);
}

function __fushiNavScheduleState() {
    if (__fushiNavRaf || window.popupNavButtons !== true || typeof requestAnimationFrame !== 'function') return;
    __fushiNavRaf = requestAnimationFrame(() => {
        __fushiNavRaf = 0;
        __fushiNavRefreshState();
    });
}

var __fushiNavUpdateRaf = 0;
function __fushiNavScheduleUpdate() {
    if (__fushiNavUpdateRaf || typeof requestAnimationFrame !== 'function') return;
    __fushiNavUpdateRaf = requestAnimationFrame(() => {
        __fushiNavUpdateRaf = 0;
        __fushiNavUpdate();
    });
}

// 新一轮查词：落点、贴底都属于上一轮。
function __fushiNavReset() {
    __fushiNavCursor = null;
    __fushiNavFollowBottom = false;
    __fushiRailRemove(__fushiNavOuter);
    __fushiNavSizeKey = '';
    __fushiNavUnmount();
}

// 用户自己动了滚动位置：落点作废、不再贴底。点跳转条（或它的菜单）里面不算。
function __fushiNavReleaseCursor(e) {
    if (__fushiNavDragging || (!__fushiNavCursor && !__fushiNavFollowBottom)) return;
    const path = e && typeof e.composedPath === 'function' ? e.composedPath() : [];
    const rails = [__fushiNavInner, __fushiNavOuter].filter(Boolean);
    if (rails.some((rail) => path.includes(rail.host)) && (!e || e.type === 'pointerdown' || e.type === 'keydown')) return;
    if (__fushiTocMenu && __fushiTocMenu.kind === 'nav' && path.includes(__fushiTocMenu.menu)) return;
    __fushiNavCursor = null;
    __fushiNavFollowBottom = false;
    __fushiNavScheduleState();
}

const NAV_SCROLL_KEYS = ['ArrowUp', 'ArrowDown', 'PageUp', 'PageDown', 'Home', 'End', ' '];

// 正文高度变了（展开词典、图片载入、尾批词条转回真实高度）就重算。
function __fushiNavObserve(container) {
    __fushiNavWatch();
    if (typeof ResizeObserver !== 'function' || __fushiNavObserved === container) return;
    if (__fushiNavObserver) __fushiNavObserver.disconnect();
    __fushiNavObserver = new ResizeObserver(__fushiNavScheduleUpdate);
    __fushiNavObserver.observe(container);
    __fushiNavObserved = container;
}

function __fushiNavWatch() {
    if (window.__fushiNavWatched || typeof window.addEventListener !== 'function') return;
    window.__fushiNavWatched = true;
    const opts = { capture: true, passive: true };
    window.addEventListener('scroll', __fushiNavScheduleState, opts);
    window.addEventListener('resize', () => { if (window.popupNavButtons === true) __fushiNavScheduleUpdate(); });
    for (const type of ['wheel', 'touchmove', 'pointerdown']) window.addEventListener(type, __fushiNavReleaseCursor, opts);
    window.addEventListener('keydown', (e) => {
        if (NAV_SCROLL_KEYS.includes(e.key)) __fushiNavReleaseCursor(e);
    }, opts);
}

// 词条焦点的唯一落点（fushiFocusDictionaryEntry / …Move 的 applyCurrent）每次移动都报到这里：
// 用快捷键切词条之后，按钮从同一个词条接着走。
window.__fushiNavNoteEntry = function (index) {
    __fushiNavWatch();
    __fushiNavFollowBottom = false;
    __fushiNavCursor = { entry: index, block: 0 };
    __fushiNavScheduleState();
};

// 测试钩子（node 单测经 window.__test 取不到闭包里的 let，这里挂只读入口）。
window.__fushiTocDebug = {
    blocks: () => __fushiTocBlocks(),
    tocOf: (b) => __fushiTocOf(b),
    find: () => __fushiFind,
    menu: () => __fushiTocMenu,
};
