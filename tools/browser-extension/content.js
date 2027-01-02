// 取词扫描 + 弹窗注入。修饰键默认 Shift。普通 DOM（popup.js 依赖顶层 #entries-container）。
// 样式经 content.css 注入，全部作用域到 #entries-container，不污染宿主页（TODO-1090）。
// 版本标记：加载后在 Console 打一行，用户可据此确认加载的是**新版**扩展（排查缓存旧版）。
console.log('[Fushi] content script v48 loaded (BUG-688: popup Shadow DOM isolation + theme single-sourced from app; TODO-1219/1363: subtitle cue replay + universal subtitle-list providers; TODO-1391: hide Netflix start-of-episode maturity/age-rating overlay; BUG-2170: play past that overlay before batch capture; BUG-2260: Netflix advisories-container selector drift)');
// 诊断标记：写进 <html> 的 data-*，页面 Console（主世界）可读，用来隔空排查划词为何不触发
// （隔离世界的全局变量在页面 console 里看不到，故用 DOM 属性桥接）。
try { document.documentElement.setAttribute('data-fushi-cs', 'v48'); } catch (_) {}
// 开关的缺省值只在 settings-manifest.js 写一次（manifest.json 先于本文件装入它）；本文件读开关
// 一律经 FUSHI_CS_SETTINGS.toggle / toggleDefault，不写字面回落（架构重构 M3）。
const FUSHI_CS_SETTINGS = globalThis.FUSHI_SETTINGS_MANIFEST;
// TODO-1190：网页源文里高亮被查的词。selection.js 默认走 CSS Custom Highlight API
// （CSS.highlights.set('fushi-selection', …) + content.css 的 ::highlight(fushi-selection)）。
// 但 content script 跑在**隔离世界**：在隔离世界注册的 highlight 不会被页面渲染引擎绘制
// （用户报「浏览器还是没高亮」的根因——1150 只补了调用，没绕开这条平台限制）。故在扩展里
// 强制 selection.js 回落到 **DOM 包裹**路径（<span class="fushi-dict-highlight"> 直接改共享 DOM，
// 页面渲染引擎必然绘制，与世界隔离无关；关窗时 clearSelection→clearHighlightWrappers 还原）。
// selection.js 先于本脚本加载，这里覆盖它探测出的 true。app 内查词 selection.js 跑在主世界，
// 不加载 content.js，CSS 高亮照常，互不影响。
window.__fushiCssHighlightsSupported = false;
// TODO-1218①：标记「本页由扩展注入」。popup.js 的页面级 selectText 监听器本为 app 内嵌套弹窗
// 设计，注入宿主页后宿主页自身 hover/click 会误触 selectText→clearSelection，拆掉刚画的划词高亮；
// popup.js 读此 flag 后只处理落在 #entries-container 内的事件（content.js 与 popup.js 同隔离世界共享 window）。
window.__fushiExtension = true;
// BUG-5485：交给引擎的取词文本上限，不是扫描窗口。窗口长度由 app 的「扫描长度」设置
// （FushiDicts.scanLength，出厂 16、上限 32）在引擎侧切；这里只要给足文本，与 app 阅读器 /
// 内置浏览器调 selectText 传的 400 同值。旧值 12 在发出前就把超过 12 个字母的英文词拦腰
// 截断（procrastination → procrastinat，引擎查无此词、弹窗不出），也让用户调大的扫描长度
// 在扩展里不生效。
const FUSHI_MAX_LEN = 400;
let fushiContainer = null;
// BUG-688：弹窗渲染进 Shadow DOM，宿主网页 CSS 无法穿透 shadow 边界（ruby/行距/定位等
// 与 in-app WebView 弹窗一致）。fushiHost 是挂在宿主页的 shadow 宿主元素（负责 fixed 定位），
// #entries-container 及全部弹窗内容在其 shadow root 内；window.__fushiRoot 暴露给 popup.js。
let fushiHost = null;
// 界面文案统一走 i18n.js（fushiT）；测试壳没装 i18n 时退回键名，不崩。
function fushiTr(key, params) {
  return (typeof window.fushiT === 'function') ? window.fushiT(key, params) : key;
}
// 弹窗样式同步注入（「CSS 要渲染一下才正常」的修复）：shadow 里的 content.css 原本经
// <link> 加载——异步，而 host 每次查词重建、首帧 rAF 立刻「量尺寸 → 落点」。慢设备
// （手机冷启动首查最典型）样式应用赶不上测量：落点按未加样式的「裸」布局算出，样式
// 到达后只有改变盒尺寸的规则会触发 ResizeObserver 复算，纯视觉规则（颜色/字体/圆角）
// 永远不自愈——用户看到的就是弹窗样式/位置错一帧起，滚动或再渲染一次才正常。
// 修法两层：①启动即预取 CSS 文本，就绪后以同步 <style> 注入（首帧测量必见最终布局，
// 零竞态）；②预取尚未就绪（页面刚加载的第一发查词，或该内核禁 content script fetch
// 扩展资源）退回 <link>，并登记 fushiCssLink 门控——place 照旧落点，但「显示」扣到
// 样式表 load/error/800ms 超时之后，落地时先按最终布局复算一次落点再放行。
// 表现层的承诺从「快一帧但可能裸奔」换成「最多晚一帧，绝不无样式上屏」。
let fushiPopupCssText = '';
try {
  fetch(chrome.runtime.getURL('vendor/content.css'))
      .then((r) => (r && r.ok ? r.text() : ''))
      .then((t) => { if (typeof t === 'string' && t) fushiPopupCssText = t; })
      .catch(() => { /* 预取失败：永远走 link 回落路径 */ });
} catch (_) { /* 无 fetch：同上，link 回落 */ }
// link 回落路径的在途账本：当前弹窗样式表尚未应用完时挂在这里，place 把「显示」挂到
// 它身后——根治「字先出、CSS 后渲染」（FOUC）：宁晚一帧出场，也不裸奔上屏。
// 同步 <style> 路径恒为 null（样式即时生效，无需扣显）。
let fushiCssLink = null;
// BUG-530 性能：划词监听器原来对每次 mousemove 都发查词请求 → 一直按 Shift 移动会把服务器
// 刷爆、UI 卡顿。用「位移阈值 + 同词去重 + 在途请求闸」三重节流：只在移到**不同词**上才查。
//
// 「同词」= 同一个查词身份 [fushiLookupKey]（词 + 原文振假名）：同样写作「忙しい」，一处
// ruby 标「せわ」、一处没有 / 标别的读音，引擎排出的候选顺序不同，必须当作两次不同的查词。
let fushiLastLookupKey = '';
let fushiLastAutoLookupKey = '';
// 当前在场弹窗渲染的是哪个查词身份（fushiRender 成功后置、关窗清空）。与 fushiLastLookupKey
// 分开：后者在**发起**时就写、失败也不回退，拿它判「已经显示着」会把上一次失败的词当成在场。
let fushiShownLookupKey = '';
let fushiLastX = -1;
let fushiLastY = -1;
let fushiPending = false;
let fushiLookupPerfSequence = 0;
let fushiLookupPerfContext = null;
// BUG-1024：在途闸不能只用裸 bool——MV3 background service worker 若在查词消息在途时
// 被系统终止，chrome.runtime.sendMessage 的回调会永不触发，fushiPending 永久卡在 true，
// 此后所有 Shift 悬停被在途闸整条吞掉（弹窗越来越不敏感）。记发起时刻，超过此截止时间
// 就当上一次已废弃、放行新查词（回调仍会正常复位，此值只是「回调永不来」的安全兜底）。
let fushiPendingSince = 0;
const FUSHI_PENDING_TIMEOUT_MS = 1500;
function fushiLookupInFlight() {
  return fushiPending && Date.now() - fushiPendingSince < FUSHI_PENDING_TIMEOUT_MS;
}
// 在途闸吞掉的**最后一次**悬停取词（Shift 悬停 / 悬浮字幕自动查词）：{auto, x, y, cueWindow}。
// 闸只防洪，不该丢掉指针最终停下的那个词——否则上一笔还在途时滑到下一个词停住，弹窗就一直
// 显示上一个词，直到用户再晃一下鼠标。在途结果回来后按它补查一次（fushiReplayDeferredScan）。
let fushiDeferredScan = null;

function fushiReportLookupPerf(entry) {
  try {
    chrome.runtime.sendMessage({ type: 'lookupPerf', entry }, () => {
      try { void chrome.runtime.lastError; } catch (_) {}
    });
  } catch (_) { /* 扩展重载/页面卸载时静默 */ }
}

function fushiBindPopupPerfContext(ctx) {
  // popup.js 捕获本函数后才异步发 IPC；闭包固定本轮 ctx，换词/关窗后的
  // cancelled/error 终态不会串到新查询。
  window.__fushiOnPopupPerf = function (metrics) {
    if (!ctx) return;
    fushiReportLookupPerf({
      id: ctx.id,
      surface: 'page-popup',
      stage: 'popup-' + String(metrics && metrics.phase || 'unknown'),
      term: ctx.term,
      maximumTerms: ctx.maximumTerms,
      sinceRequestMs: Number((performance.now() - ctx.clientStartedAt).toFixed(1)),
      ...(metrics || {}),
    });
  };
}
fushiBindPopupPerfContext(null);

function fushiReportVisibleAfterPaint(ctx, container) {
  if (!ctx || ctx.visibleReported || ctx.visibleReportScheduled) return;
  ctx.visibleReportScheduled = true;
  // 调用点本身在 place() 的 rAF；再等一帧，浏览器至少有一次 paint 机会。
  requestAnimationFrame(() => {
    if (!fushiHost || !fushiHost.isConnected || !container ||
        container.style.visibility !== 'visible') return;
    ctx.visibleReported = true;
    fushiReportLookupPerf({
      id: ctx.id,
      surface: 'page-popup',
      stage: 'visible-after-paint',
      term: ctx.term,
      maximumTerms: ctx.maximumTerms,
      sinceRequestMs: Number((performance.now() - ctx.clientStartedAt).toFixed(1)),
    });
  });
}

// 「查词时暂停」取代旧的「悬停字幕时暂停」。新键显式值优先；旧
// subtitleHoverPause 只作升级兼容读取，避免用户更新扩展后原选择突然丢失。
// 默认**开启**，对齐 app 侧 pauseOnLookup 默认 true（TODO-1108）；从未做过选择的用户
// 查词即暂停、关窗即恢复（恢复侧见 fushiRemoveContainer）。
let fushiPauseOnLookup = FUSHI_CS_SETTINGS.toggleDefault('subtitlePauseOnLookup');
let fushiHasPauseOnLookupPref = false;
// 「离开查词即继续播放」（对齐 app 侧 resume_on_lookup_leave 默认开）：悬停发起的查词会话里
// 指针离开字幕与弹窗即自动关窗续播，见下方 fushiShouldAutoResumeOnHoverLeave。
let fushiResumeOnLookupLeave = FUSHI_CS_SETTINGS.toggleDefault('subtitleResumeOnLookupLeave');
function fushiApplyPauseOnLookupPrefs(saved) {
  saved = saved || {};
  fushiResumeOnLookupLeave = FUSHI_CS_SETTINGS.toggle(saved, 'subtitleResumeOnLookupLeave');
  fushiHasPauseOnLookupPref = typeof saved.subtitlePauseOnLookup === 'boolean';
  fushiPauseOnLookup = fushiHasPauseOnLookupPref
    ? saved.subtitlePauseOnLookup
    : (typeof saved.subtitleHoverPause === 'boolean'
        ? saved.subtitleHoverPause
        : FUSHI_CS_SETTINGS.toggleDefault('subtitlePauseOnLookup'));
}
// 因查词被**我们**暂停的那个 <video>；null=没有。它是恢复侧唯一真相源（对齐 app 的
// _pausedForLookup 不变式）：用户自己暂停的视频绝不因关弹窗被播起来。
let fushiPausedForLookup = null;
// 「用户手动按下播放」的一次性监听：手动播放 = 收回控制权 + 「我看完了，继续看片」——
// ①清掉 fushiPausedForLookup（此后关窗/失败路径绝不把用户的暂停顶掉）；②把查词浮层
// （页面弹窗 + Side Panel 查词面板）一并关掉。我们自己的恢复（fushiResumePausedForLookup）
// 会先解除武装再 play，不会误触发。
let fushiPlayDismissTarget = null;
function fushiArmPlayDismiss(v) {
  if (!v || fushiPlayDismissTarget === v) return; // 同一视频已挂过监听，别叠加
  fushiPlayDismissTarget = v;
  try {
    v.addEventListener('play', function () {
      if (fushiPlayDismissTarget !== v) return; // 已解除武装（我们自己的恢复）
      fushiPlayDismissTarget = null;
      if (fushiPausedForLookup === v) fushiPausedForLookup = null;
      fushiDismissLookupOnPlay();
    }, { once: true });
  } catch (_) {}
}
// 本轮页面弹窗是不是侧栏（side panel）交过来的词。侧栏只知道自己把词递出去了，弹窗何时被关
// （点页面空白、Esc、手动播放）只有这边知道；关窗时定向回一条 fushiSidePanelLookupGone，侧栏
// 据此复位扫词去重键——否则鼠标停在同一个字上就永远重查不了。定向：页面自身 Shift 查词关窗
// 不发这条，侧栏自己那份面板内弹窗不受影响。
let fushiLookupFromSidePanel = false;

// 宿主适配口（Fushi app 内浏览器）。扩展本身没有这个绑定：内容脚本跑在隔离世界，
// `__fushiHostAdapter` 解析到隔离世界的全局 → undefined，下面恒返回 null，扩展行为逐字不变。
// app 内浏览器把整栈拼进一个闭包注入网页，闭包里声明了同名局部变量（宿主运行时
// fushi/assets/web_browser/extension_host_runtime.js），于是这里拿到它：查词不发 runtime 消息、
// 不画页内 popup.js 弹窗，词交给 app 自己的查词弹窗；暂停 / 续播 / 高亮时序仍由本文件管。
// 适配器形状：lookup(req, onMatched)、dismiss()；关窗由宿主调本文件登记的 onClosed。
function fushiHostAdapter() {
  try {
    // eslint-disable-next-line no-undef
    return (typeof __fushiHostAdapter === 'object' && __fushiHostAdapter) ? __fushiHostAdapter : null;
  } catch (_) {
    return null;
  }
}
// 宿主弹窗在场的镜像（扩展里的 fushiHost 在宿主模式下恒为 null：弹窗不在这个页面里）。
let fushiHostLookupOpen = false;
let fushiHostLookupSeq = 0;
// 宿主关窗是不是由我们自己发起（手动播放 / 新查词顶掉）：此时不必再回头叫宿主关。
let fushiHostClosing = false;
// 例句兜底：查词来自字幕时用那一句，否则按 fushiMineContext 的同一套优先级取（当前字幕行 / 页面所在句）。
function fushiHostLookupSentence(cueWindow) {
  if (cueWindow && typeof cueWindow.text === 'string' && cueWindow.text) return cueWindow.text;
  try {
    const ctx = typeof window.fushiMineContext === 'function' ? window.fushiMineContext() : null;
    if (ctx) return (ctx.window && ctx.window.text) || ctx.pageSentence || '';
  } catch (_) { /* 取不到例句：宿主照常查词 */ }
  return '';
}
// 宿主回报命中字数：只高亮真正匹配的词（与 fushiRender 同一套覆盖层高亮）。
function fushiHostHighlight(matched) {
  const n = Number(matched);
  if (!(n > 0)) return;
  try {
    const hl = fushiSelectionRects(n);
    if (hl.rects.length) {
      fushiDrawHighlightOverlay(hl.rects);
      fushiHighlightTermLen = n;
    }
  } catch (_) { /* 选区已失效：不高亮 */ }
}
// 宿主弹窗关掉了（点外面、Esc、关闭按钮）：走与页面弹窗同一个关窗汇聚点——续播、撤高亮、清选区。
function fushiHostLookupClosed() {
  if (!fushiHostLookupOpen) return false;
  fushiHostLookupOpen = false;
  fushiHostClosing = true;
  try { fushiRemoveContainer(); } finally { fushiHostClosing = false; }
  return true;
}
(function fushiBindHostAdapter() {
  const adapter = fushiHostAdapter();
  if (adapter) adapter.onClosed = fushiHostLookupClosed;
})();

function fushiNotifySidePanelLookupGone() {
  if (!fushiLookupFromSidePanel) return;
  fushiLookupFromSidePanel = false;
  if (!fushiExtAlive()) return;
  try {
    chrome.runtime.sendMessage({ type: 'fushiSidePanelLookupGone' }, function () {
      try { void chrome.runtime.lastError; } catch (_) {}
    });
  } catch (_) { /* 扩展重载中：侧栏也随之重建，无需回执 */ }
}

// 查词结束了，却没有弹窗在场（服务没开 / 空响应 / 上下文失效 / SW 被回收）。
//
// 这个出口有**两件**必须做的事，历史上只做了第一件：
//   ① 被查词暂停的视频要有出口；
//   ② 侧栏必须知道「那份页面弹窗没出现」—— 否则它的 pageLookupOpen 永远停在 true，
//      side-panel.js 的扫词去重闸会把同一个词的再次点击一并吞掉，用户在侧栏点那个词
//      既不查词也不跳转，零反馈（首次装扩展、查词服务没开时必然撞上）。
// 「bool 镜像只有成功路径复位」是本仓反复出现的形状；收成一个原语而不是在四个失败
// 出口各抄两行，以后再加出口也只有这一个地方要记。
function fushiAbandonLookupWithoutPopup() {
  if (fushiHost || fushiHostLookupOpen) return;
  fushiResumePausedForLookup();
  fushiNotifySidePanelLookupGone();
}

// 手动播放 → 关掉两处查词浮层。页面弹窗直接关（fushiRemoveContainer 幂等；其恢复步骤
// 因标记已清而为 no-op）；Side Panel 是独立扩展页，发一条 runtime 消息让它自关。
function fushiDismissLookupOnPlay() {
  try { fushiRemoveContainer(); } catch (_) {}
  if (fushiExtAlive()) {
    try {
      chrome.runtime.sendMessage({ type: 'fushiLookupDismiss', reason: 'play' }, function () {
        try { void chrome.runtime.lastError; } catch (_) {}
      });
    } catch (_) {}
  }
}
// 记「被我们暂停」：恢复真相源 + 顺带武装 play 监听。
function fushiMarkPausedForLookup(v) {
  if (fushiPausedForLookup === v) return;
  fushiPausedForLookup = v;
  fushiArmPlayDismiss(v);
}
// 恢复侧唯一实现（对齐 app 的 shouldResumeAfterLookupDismiss）：只恢复确实由查词暂停的
// 那个视频；用户已手动继续播放的不重复 play（v.paused 守卫）。除关窗汇聚点外，查词失败/
// 扩展失效等「弹窗根本没建出来」的路径也必须走它——否则视频被停住却没有任何关窗动作可触发恢复。
function fushiResumePausedForLookup() {
  if (!fushiPausedForLookup) return;
  const pausedVideo = fushiPausedForLookup;
  fushiPausedForLookup = null;
  fushiPlayDismissTarget = null; // 我们自己的恢复不算「用户手动播放」，先解除武装
  try {
    if (pausedVideo.isConnected !== false && pausedVideo.paused) {
      const played = pausedVideo.play();
      if (played && typeof played.catch === 'function') played.catch(() => {});
    }
  } catch (_) { /* autoplay 拦截等：保持暂停即可 */ }
}

// 悬停查词离开即续播（对齐 app PR #1582 VideoFushiPage.shouldAutoResumeOnHoverLeave）。
// 「查词时暂停」把视频停住后，恢复播放的唯一出口是关弹窗（fushiRemoveContainer），而悬停发起的
// 查词（Shift 悬停 / 悬浮字幕自动查词）本身不会关窗——用户每查一个词都得再点一下空白才能继续
// 看片。改为：悬停会话里指针离开「查词区」（命中的字幕容器）与弹窗即自动关窗，关窗汇聚点顺带
// 续播，不另起一套恢复逻辑。点击发起的查词（面板行 / 覆盖层点击 / 侧栏交回）是显式的「停在
// 这儿看」，鼠标随手移开不关，既有行为不变。
//
// 离开判定不能零延迟：弹窗锚在被查词旁边，指针从字幕移向弹窗必然横穿一段空白，立刻关窗会打断
// 「去弹窗翻词条」。先记 320ms 意图确认，到期后按当时的全部门控复核一遍才动手。
const FUSHI_HOVER_LEAVE_GRACE_MS = 320;
const FUSHI_HOVER_LEAVE_THRESHOLD_PX = 4;
let fushiLookupOpenedByHover = false; // 本次查词会话由悬停发起（写入点只有 fushiBeginLookupSession）
let fushiHoverLeaveSourceEl = null; // 悬停命中的字幕容器：指针还在它上面 = 换词，不是离开
let fushiPointerOverPopup = false; // host mouseenter/mouseleave 回报（host 截住 mousemove，document 侧看不到）
let fushiHoverLeaveTimer = 0;
let fushiHoverPointerX = -1;
let fushiHoverPointerY = -1;
let fushiHoverLeaveCheckedX = -1;
let fushiHoverLeaveCheckedY = -1;
// 指针已移出整个文档（documentElement mouseleave）：最后已知坐标可能还落在贴着窗口边缘的
// 字幕框 / 弹窗框里，几何判定要让位给这条事实。任何 mousemove / 进弹窗都把它清回 false。
let fushiPointerOutsideDocument = false;
function fushiRectContains(rect, x, y) {
  return !!rect && rect.width > 0 && rect.height > 0 &&
    x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;
}
function fushiNodeWithin(container, target) {
  if (!container || !target) return false;
  if (container === target) return true;
  try { return typeof container.contains === 'function' && container.contains(target); } catch (_) { return false; }
}
// 查词会话的「顶层在页宿主」归属判据（fWIaHFV1qD）。查词会话由多个挂在 documentElement /
// fullscreenElement 下的兄弟宿主组成：弹窗本体 fushiHost、缩放把手、「调整上下文」模态、
// popup.js 的音频源菜单宿主（#fushi-audio-menu-host，为逃出弹窗宿主的 backdrop-filter 包含块
// 而另建）……以后还可能更多。旧实现在外部点击判据里逐个点名豁免，菜单宿主挪出 fushiHost 时
// 漏改，右键音频菜单一点就被当成外部点击关窗、点击还被吞掉。现在归属只认一个属性：凡属于
// 查词会话的顶层宿主，创建时打 data-fushi-session-host；外部点击 / 悬停离开等判据只问
// 「事件路径上有没有带这个属性的节点」。路径取 composedPath()（穿透 open/closed shadow 的
// retarget），没有时沿 parentNode / shadow host 上溯。
const FUSHI_SESSION_HOST_ATTR = 'data-fushi-session-host';
function fushiMarkSessionHost(el) {
  try { if (el && typeof el.setAttribute === 'function') el.setAttribute(FUSHI_SESSION_HOST_ATTR, ''); } catch (_) {}
  return el;
}
function fushiIsSessionHostNode(node) {
  try {
    return !!(node && typeof node.hasAttribute === 'function' && node.hasAttribute(FUSHI_SESSION_HOST_ATTR));
  } catch (_) {
    return false;
  }
}
// e：DOM 事件（优先用 composedPath）；也接受裸节点（沿父链 / shadow host 上溯）。
function fushiIsLookupSessionTarget(e) {
  if (!e) return false;
  let path = null;
  try { path = typeof e.composedPath === 'function' ? e.composedPath() : null; } catch (_) { path = null; }
  if (path && path.length) {
    for (const node of path) if (fushiIsSessionHostNode(node)) return true;
    return false;
  }
  let node = (e && typeof e === 'object' && 'target' in e) ? e.target : e;
  for (let guard = 0; node && guard < 512; guard++) {
    if (fushiIsSessionHostNode(node)) return true;
    node = node.parentNode || node.host || null;
  }
  return false;
}
// 「查词区」= 命中字符所在的字幕容器（扩展覆盖层 / 站点字幕容器），都不是就退回命中字符的
// 父元素——普通网页正文里 Shift 悬停时那就是所在段落，指针在段落里挪动不算离开。
function fushiHoverSourceFor(hit) {
  const node = hit && hit.node;
  const el = node ? (node.nodeType === 1 ? node : node.parentElement) : null;
  if (!el) return null;
  try {
    const sub = typeof el.closest === 'function'
      ? el.closest(['#fushi-subtitle-overlay'].concat(FUSHI_SUBTITLE_SELECTORS).join(','))
      : null;
    if (sub) return sub;
  } catch (_) { /* 选择器在个别宿主上不合法：退回父元素 */ }
  return el;
}
function fushiPointerOverHoverSource(x, y) {
  const el = fushiHoverLeaveSourceEl;
  if (!el || el.isConnected === false) return false;
  try { return fushiRectContains(el.getBoundingClientRect(), x, y); } catch (_) { return false; }
}
// 纯函数判据，逐条门控缺一不可（挂 window 供 node 测试逐条否决）：
// - enabled：偏好 subtitleResumeOnLookupLeave；
// - openedByHover：点击会话永不自动关；
// - hasVisiblePopup：没有弹窗在场就没有可关的；
// - pausedForLookup：只有确实由查词暂停、且仍停着的视频才谈得上「续播」——纯文本页 / 用户
//   自己暂停的视频上，悬停弹窗仍保持既有的「点空白才关」；
// - pointerOverPopup：指针在弹窗（含缩放把手、拖拽中）上 = 正在读词条；
// - overSubtitle：指针仍在查词区里 = 换词不是离开；
// - nestedPopupOpen：递归查词的子层是独立 iframe，指针进去后顶层文档收不到任何事件，不能当离开；
// - modalOpen：「调整上下文」等对话框期间不关栈（否则清掉草稿还偷偷续播）。
window.fushiShouldAutoResumeOnHoverLeave = function (s) {
  return !!(s && s.enabled && s.openedByHover && s.hasVisiblePopup && s.pausedForLookup &&
    !s.pointerOverPopup && !s.overSubtitle && !s.nestedPopupOpen && !s.modalOpen);
};
function fushiHoverLeaveState() {
  const x = fushiHoverPointerX;
  const y = fushiHoverPointerY;
  const outside = fushiPointerOutsideDocument;
  let overPopup = !outside && (fushiPointerOverPopup || !!fushiResizeDrag);
  if (!overPopup && !outside && fushiHost) {
    // 弹窗刚渲染在静止的指针底下时 host 还没收到 mouseenter：几何兜底。
    try { overPopup = fushiRectContains(fushiHost.getBoundingClientRect(), x, y); } catch (_) {}
  }
  if (!overPopup && !outside && fushiResizeGrip) {
    try { overPopup = fushiRectContains(fushiResizeGrip.getBoundingClientRect(), x, y); } catch (_) {}
  }
  const rail = fushiNavRailHost();
  if (!overPopup && !outside && rail) {
    try { overPopup = fushiRectContains(rail.getBoundingClientRect(), x, y); } catch (_) {}
  }
  let nested = false;
  try {
    nested = !!(window.fushiNestedPopups && typeof window.fushiNestedPopups.active === 'function' &&
      window.fushiNestedPopups.active());
  } catch (_) {}
  return {
    enabled: fushiResumeOnLookupLeave,
    openedByHover: fushiLookupOpenedByHover,
    hasVisiblePopup: !!fushiHost,
    pausedForLookup: !!(fushiPausedForLookup && fushiPausedForLookup.paused),
    pointerOverPopup: overPopup,
    overSubtitle: !outside && fushiPointerOverHoverSource(x, y),
    nestedPopupOpen: nested,
    modalOpen: !!fushiCtxModalHost,
  };
}
function fushiCancelHoverLeave() {
  if (!fushiHoverLeaveTimer) return;
  try { clearTimeout(fushiHoverLeaveTimer); } catch (_) {}
  fushiHoverLeaveTimer = 0;
}
function fushiScheduleHoverLeave() {
  if (fushiHoverLeaveTimer) return;
  if (!fushiLookupOpenedByHover || !fushiHost) return;
  try {
    fushiHoverLeaveTimer = setTimeout(fushiFireHoverLeave, FUSHI_HOVER_LEAVE_GRACE_MS);
  } catch (_) { fushiHoverLeaveTimer = 0; }
}
function fushiFireHoverLeave() {
  fushiHoverLeaveTimer = 0;
  // 查词还在途 = 指针刚扫过别的词、结果马上换上来（会话来源在发请求时已换成新词）。此刻关窗
  // 只会先关旧弹窗、续播，紧接着在途结果又弹出一个新窗——而它已不再是悬停会话，永远不会自动关，
  // 视频也不再由查词暂停。等在途结束再按当时的状态复核（BUG-1024 的截止时间保证不会无限顺延）。
  if (fushiLookupInFlight()) {
    fushiScheduleHoverLeave();
    return;
  }
  if (!window.fushiShouldAutoResumeOnHoverLeave(fushiHoverLeaveState())) return;
  try { fushiRemoveContainer(); } catch (_) {}
}
// 每次真正发出查词时登记会话来源；关窗汇聚点复位。
function fushiBeginLookupSession(openedByHover, hit) {
  fushiCancelHoverLeave();
  fushiLookupOpenedByHover = openedByHover === true;
  fushiHoverLeaveSourceEl = fushiLookupOpenedByHover ? fushiHoverSourceFor(hit) : null;
}
// 会话中途显式点了词 = 「停在这儿看」：降级成点击会话，之后不再自动关。
function fushiHoldLookupSession() {
  fushiCancelHoverLeave();
  fushiLookupOpenedByHover = false;
  fushiHoverLeaveSourceEl = null;
}
function fushiResetHoverLeaveSession() {
  fushiCancelHoverLeave();
  fushiLookupOpenedByHover = false;
  fushiHoverLeaveSourceEl = null;
  fushiPointerOverPopup = false;
}
// 弹窗渲染完成时指针可能早已离开查词区（响应回来前就移开了）：此时不会再有 mousemove 触发
// 判定，补一次调度；到期复核会用几何兜底识别「弹窗正好画在指针底下」。
function fushiArmHoverLeaveAfterRender() {
  if (!fushiLookupOpenedByHover || fushiHoverPointerX < 0) return;
  if (fushiPointerOverHoverSource(fushiHoverPointerX, fushiHoverPointerY)) return;
  fushiScheduleHoverLeave();
}
// 找「正在播放」的视频：没有在播的就没有可暂停的（也就无需恢复）。顶层文档快路径优先
// （高频 Shift 悬停查词不能每次全树扫描）；顶层没有才穿透 open shadow root 与**同源**
// iframe 深搜（跨域 iframe 拿不到 contentDocument，静默跳过——嵌入式第三方播放器暂不覆盖）。
// 深搜结果为空时记 2s TTL 负缓存：纯文本页/无在播视频的页面上，高频扫词不反复全树扫描。
let fushiNoPlayingVideoUntil = 0;
function fushiFindPlayingVideo() {
  const playing = (root) => {
    let vids;
    try { vids = root.querySelectorAll('video'); } catch (_) { return null; }
    for (const v of vids) {
      if (!v.paused && !v.ended) return v;
    }
    return null;
  };
  const top = playing(document);
  if (top) return top;
  if (Date.now() < fushiNoPlayingVideoUntil) return null; // 负缓存命中：跳过深搜
  const deep = (root, depth) => {
    if (!root || depth > 3) return null;
    let all;
    try { all = root.querySelectorAll('*'); } catch (_) { return null; }
    for (const el of all) {
      let sub = null;
      if (el.shadowRoot) {
        sub = playing(el.shadowRoot) || deep(el.shadowRoot, depth + 1);
      } else if (el.tagName === 'IFRAME') {
        try {
          if (el.contentDocument) {
            sub = playing(el.contentDocument) || deep(el.contentDocument, depth + 1);
          }
        } catch (_) { /* 跨域 iframe */ }
      }
      if (sub) return sub;
    }
    return null;
  };
  const found = deep(document, 0);
  if (!found) fushiNoPlayingVideoUntil = Date.now() + 2000;
  return found;
}
try {
  const fushiPausePrefsPromise = chrome.storage.local.get(
    ['subtitlePauseOnLookup', 'subtitleHoverPause', 'subtitleResumeOnLookupLeave'],
    fushiApplyPauseOnLookupPrefs,
  );
  if (fushiPausePrefsPromise &&
      typeof fushiPausePrefsPromise.then === 'function') {
    fushiPausePrefsPromise.then(fushiApplyPauseOnLookupPrefs, () => {});
  }
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== 'local' || !changes) return;
    if (changes.subtitleResumeOnLookupLeave) {
      fushiResumeOnLookupLeave = FUSHI_CS_SETTINGS.toggle(
        { subtitleResumeOnLookupLeave: changes.subtitleResumeOnLookupLeave.newValue },
        'subtitleResumeOnLookupLeave',
      );
    }
    if (changes.subtitlePauseOnLookup) {
      fushiHasPauseOnLookupPref = true;
      fushiPauseOnLookup = FUSHI_CS_SETTINGS.toggle(
        { subtitlePauseOnLookup: changes.subtitlePauseOnLookup.newValue },
        'subtitlePauseOnLookup',
      );
    } else if (changes.subtitleHoverPause && !fushiHasPauseOnLookupPref) {
      fushiPauseOnLookup = changes.subtitleHoverPause.newValue === true;
    }
  });
} catch (_) {}

// YouTube 自动字幕分句整合（反馈 97pds8EODm，storage.subtitleMergeAsrSentences，默认关）：
// 只读开关、转给 subtitle-providers.js 的 fushiSetAsrSentenceMerge，那里持有原始行 cue、
// 负责重算 store 并通知面板；切换实时生效，不重新取轨。
try {
  const fushiApplyAsrMergePref = (s) => {
    if (typeof window.fushiSetAsrSentenceMerge === 'function') {
      window.fushiSetAsrSentenceMerge(FUSHI_CS_SETTINGS.toggle(s, 'subtitleMergeAsrSentences'));
    }
  };
  const fushiAsrMergePrefPromise = chrome.storage.local.get(['subtitleMergeAsrSentences'], fushiApplyAsrMergePref);
  if (fushiAsrMergePrefPromise && typeof fushiAsrMergePrefPromise.then === 'function') {
    fushiAsrMergePrefPromise.then(fushiApplyAsrMergePref, () => {});
  }
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== 'local' || !changes || !changes.subtitleMergeAsrSentences) return;
    fushiApplyAsrMergePref({ subtitleMergeAsrSentences: changes.subtitleMergeAsrSentences.newValue });
  });
} catch (_) {}

// 「按住 Shift 悬停查词」总开关（storage.shiftHoverLookup，默认开）。Shift 在不少站点/输入场景
// 另有用途（选区扩展、站点快捷键），用户可以关掉这条入口，只留点击 / 悬浮字幕自动查词等
// 其余入口。只认显式 false；storage.onChanged 实时生效。
let fushiShiftHoverLookup = FUSHI_CS_SETTINGS.toggleDefault('shiftHoverLookup');
// 悬停查词的触发键（反馈 ulS75hVkAK，对齐 Yomitan 的 scan modifier）：storage.scanModifier，
// shift（默认，旧行为）/ ctrl / alt / meta（⌘ / Win）/ none（不按键，指针停在字上即查）；未知值回落 shift。
// 变量 / 函数名里的 "Shift" 是历史名，语义已是「悬停查词触发键」。side-panel.js 的字幕行
// 悬停用同名函数的副本（扩展页不装 content.js），scan-modifier.test.js 逐例交叉比对两份。
let fushiScanModifier = 'shift';
const FUSHI_SCAN_MODIFIER_KEYS = Object.freeze({ shift: 'Shift', ctrl: 'Control', alt: 'Alt', meta: 'Meta' });
function fushiNormalizeScanModifier(value) {
  return value === 'none' || Object.prototype.hasOwnProperty.call(FUSHI_SCAN_MODIFIER_KEYS, value) ? value : 'shift';
}
// 事件发生时触发键是否按着（mousemove / pointermove / mousedown 都带这四个布尔位）。
function fushiScanModifierHeld(event, modifier) {
  if (!event) return false;
  const mod = fushiNormalizeScanModifier(modifier);
  if (mod === 'none') return true;
  return event[mod + 'Key'] === true;
}
// 「指针静止时按下触发键立即查」：只认触发键本身首次按下，且没同按别的修饰键（Ctrl+Shift 之类
// 是快捷键组合，不是查词）。none 无键可按，恒 false。
function fushiScanModifierKeydown(event, modifier) {
  if (!event || event.repeat) return false;
  const mod = fushiNormalizeScanModifier(modifier);
  if (mod === 'none' || event.key !== FUSHI_SCAN_MODIFIER_KEYS[mod]) return false;
  for (const other of Object.keys(FUSHI_SCAN_MODIFIER_KEYS)) {
    if (other !== mod && event[other + 'Key'] === true) return false;
  }
  return true;
}
// 松开触发键：复位同词去重与待补查。
function fushiScanModifierKeyup(event, modifier) {
  const mod = fushiNormalizeScanModifier(modifier);
  return !!(event && mod !== 'none' && event.key === FUSHI_SCAN_MODIFIER_KEYS[mod]);
}
// 悬停扫描延迟（反馈 L4Vhk0hOjM，对齐 Yomitan 的 Scan delay）：storage.scanDelay，毫秒整数 0–2000，
// 缺省 / 非法值 = 0（立即查，旧行为）。只在触发键为 none 时生效——按键模式下按住键本身就是明确手势，
// 不再等；none 模式指针一划过就查太灵敏，指针停稳 scanDelay 毫秒不再动才扫，期间每次 mousemove
// 重新计时并换成最新坐标。side-panel.js 字幕行悬停用同名函数副本，shift-hover.test.js 交叉比对。
let fushiScanDelayMs = 0;
let fushiScanDelayTimer = null;
const FUSHI_SCAN_DELAY_MAX_MS = 2000;
function fushiNormalizeScanDelay(value) {
  if (typeof value !== 'number' || !isFinite(value)) return 0;
  const ms = Math.round(value);
  return ms <= 0 ? 0 : Math.min(FUSHI_SCAN_DELAY_MAX_MS, ms);
}
// 当前设置下悬停扫描要等多久：触发键不是 none 一律 0。
function fushiEffectiveScanDelay(modifier, delay) {
  return fushiNormalizeScanModifier(modifier) === 'none' ? fushiNormalizeScanDelay(delay) : 0;
}
function fushiCancelScanDelay() {
  if (fushiScanDelayTimer === null) return;
  try { clearTimeout(fushiScanDelayTimer); } catch (_) {}
  fushiScanDelayTimer = null;
}
function fushiApplyShiftHoverLookupPref(saved) {
  if (saved && typeof saved.shiftHoverLookup === 'boolean') {
    fushiShiftHoverLookup = saved.shiftHoverLookup;
  }
  if (saved && typeof saved.scanModifier === 'string') {
    fushiScanModifier = fushiNormalizeScanModifier(saved.scanModifier);
  }
  if (saved && Object.prototype.hasOwnProperty.call(saved, 'scanDelay')) {
    fushiScanDelayMs = fushiNormalizeScanDelay(saved.scanDelay);
  }
}
// 弹窗内嵌套查词（vendor/popup.js，与 app 共用）经这个钩子认同一个触发键；app 内无此钩子时它退回 Shift。
window.__fushiScanModifierHeld = (e) => fushiScanModifierHeld(e, fushiScanModifier);
// 弹窗内悬停也认同一个扫描延迟（反馈 r4tpeIzVuD）：与网页侧同一判据，popup.js 停稳后才扫。
window.__fushiScanDelayMs = () => fushiEffectiveScanDelay(fushiScanModifier, fushiScanDelayMs);
try {
  const fushiShiftPrefPromise = chrome.storage.local.get(
    ['shiftHoverLookup', 'scanModifier', 'scanDelay'],
    fushiApplyShiftHoverLookupPref,
  );
  if (fushiShiftPrefPromise && typeof fushiShiftPrefPromise.then === 'function') {
    fushiShiftPrefPromise.then(fushiApplyShiftHoverLookupPref, () => {});
  }
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== 'local' || !changes) return;
    if (changes.shiftHoverLookup) {
      fushiShiftHoverLookup = FUSHI_CS_SETTINGS.toggle(
        { shiftHoverLookup: changes.shiftHoverLookup.newValue },
        'shiftHoverLookup',
      );
    }
    if (changes.scanModifier) fushiScanModifier = fushiNormalizeScanModifier(changes.scanModifier.newValue);
    if (changes.scanDelay) fushiScanDelayMs = fushiNormalizeScanDelay(changes.scanDelay.newValue);
    // 换了触发键或延迟：按旧设置排着的那次扫描作废，下次 mousemove 按新设置走。
    if (changes.scanModifier || changes.scanDelay) fushiCancelScanDelay();
  });
} catch (_) {}

// 弹窗尺寸精细化 Phase D：拖拽调整扩展弹窗尺寸。
// fushiResizeGrip：右下角拖拽把手（顶层 position:fixed overlay，与高亮层同父挂在
//   fullscreenElement||body；不放进 host 的 shadow，避开 host 的 zoom 建立包含块干扰 fixed）。
// fushiResizeBox：place() 每次落点后存的夹取上下文——弹窗视口左上角 + 视口可用空间右/下边界
//   （已内含 BUG-767「拖大也不许遮住被查词」约束）+ 当前 zoom，供拖拽把「视口位移」折回基准尺度。
// fushiResizeDrag：一次拖拽的起始快照 {startX,startY,baseW,baseH,zoom,bounds}；null=未在拖。
let fushiResizeGrip = null;
let fushiResizeBox = null;
let fushiResizeDrag = null;

// BUG-1726：弹窗渲染中 popup.js 逐宏任务追加词典块会把弹窗持续撑高，而 place() 只在
// fushiRenderEntries 后的一帧 rAF 量过一次尺寸——首帧只有首词条+第 1 个词典块，高度被低估，
// fushiComputePlacement 误判「下方放得下」且不夹高；随后弹窗长到全高溢出视口无人复算（词在
// 视口底部时最痛：Netflix 底部字幕查词，弹窗下缘直接被屏幕截断）。
// fushiPlaceObserver：观察 host + 容器尺寸变化（容器 overflow:visible，host 被 maxHeight 夹住
//   后 rect 不再长高，容器仍如实反映内容自然高度），变化即用同一份锚点重跑落点。
// fushiPlaceAnchor：本次弹窗的落点锚点（被查词 bbox；null=回落鼠标坐标）。
// fushiHostBaseMaxHeight / fushiThemeMaxHeightPx：theme 下发的原始 maxHeight（CSS 串 / px 数）；
//   复算写 maxHeight 时恒与其取 min——侧空间夹取只缩不放，绝不放大用户配置的弹窗上限。
// fushiUserResizedPopup：Phase D 拖拽把手动过尺寸后停止自动复位（手动优先，避免打架）。
let fushiPlaceObserver = null;
let fushiPlaceAnchor = null;
// BUG-2773：弹窗「落词上方 / 下方」的选边。fushiPlacedSide 是最近一次落点实际用的一侧；
// 弹窗一显示（reveal）就把它锁进 fushiPlaceSide，此后渲染长高的复算只在同侧夹高，不再翻边——
// 否则首帧按「首词条 + 1 块」的矮高度判下方放得下、显示出来，尾批长高后又翻到上方，
// 用户看到的就是弹窗先往下弹一下再跳上去。
let fushiPlaceSide = null;
let fushiPlacedSide = null;
let fushiHostBaseMaxHeight = '';
let fushiThemeMaxHeightPx = 0;
let fushiUserResizedPopup = false;

// 扩展重载/更新/禁用后，已注入到**已打开标签**里的旧 content script 会「上下文失效」：
// chrome.runtime 变 undefined / 访问抛异常 → 再调 chrome.runtime.sendMessage 就报
// 「Cannot read properties of undefined (reading 'sendMessage')」。守卫掉：失效即静默停手，
// 不再抛错刷 Console；用户重载该页面会注入带有效上下文的新脚本，划词恢复。
function fushiExtAlive() {
  try {
    return !!(typeof chrome !== 'undefined' && chrome.runtime && chrome.runtime.id);
  } catch (_) {
    return false;
  }
}

// 轻量页面 toast：制卡全程反馈（开始/成功/失败）+ 解释「为什么这张卡只有截图/没音频」。
// 挂 window 上供 bridge-shim.js（制卡回调）调用。sticky=true 时常驻不自动消失（「制卡中…」要
// 一直显示到出结果），后续用非 sticky 的成功/失败提示替换它并 5s 后淡出。
let fushiToastTimer = null;
// [openSettings] 为真时整条 toast 可点击 → 打开扩展设置页。存在的理由：连接类报错的文案一直在
// 让用户「去扩展设置核对 API key / 恢复自动配置」，但产品里通往设置页的路本身极难找（工具栏图标
// 被 default_popup 占用、options_page 只在 chrome://extensions 深处）——只指路不给路，等于没说。
window.fushiToast = function (text, sticky, openSettings) {
  try {
    let t = document.getElementById('fushi-toast');
    if (!t) {
      t = document.createElement('div');
      t.id = 'fushi-toast';
      t.style.cssText =
        'position:fixed;left:50%;bottom:64px;transform:translateX(-50%);z-index:2147483647;' +
        'max-width:70vw;pointer-events:none;white-space:pre-line;text-align:center;';
      // 外观全在 content.css 的 #fushi-toast：缺省 M3E snackbar（inverse-surface 实色 + 弹簧入场），
      // 液态玻璃（data-style="glass"）是玻璃胶囊 + 减少透明度 / 不支持模糊时的实色回落。字号 / 内边距 /
      // 淡入淡出也交给 CSS（两套风格各自的字阶与动效），这里只留定位与可点态。
      (document.fullscreenElement || document.body).appendChild(t);
    } else if (t.parentNode !== (document.fullscreenElement || document.body)) {
      (document.fullscreenElement || document.body).appendChild(t); // 全屏切换时迁到正确父节点
    }
    if (typeof t.setAttribute === 'function') {
      t.setAttribute('data-theme', fushiResolveTheme());
      t.setAttribute('data-style', fushiExtensionStyle());
      if (window.fushiTheme && typeof window.fushiTheme.stampStyle === 'function') window.fushiTheme.stampStyle(t);
    }
    t.textContent = openSettings ? text + '\n' + fushiTr('toast_open_settings_hint') : text;
    // toast 是复用的同一个节点：每次都要把可点态显式设成本次该有的值，否则上一条可点的报错
    // 会把 pointer-events 留给下一条普通提示，让它凭空吞掉页面点击。
    t.style.pointerEvents = openSettings ? 'auto' : 'none';
    t.style.cursor = openSettings ? 'pointer' : '';
    t.onclick = openSettings
      ? function () { try { chrome.runtime.sendMessage({ type: 'openOptions' }); } catch (_) {} }
      : null;
    t.style.opacity = '1';
    // data-visible 驱动 CSS 的入场 / 退场（M3E 弹簧上浮；减弱动态效果时只剩瞬时显隐）。
    if (typeof t.setAttribute === 'function') t.setAttribute('data-visible', '1');
    if (fushiToastTimer) clearTimeout(fushiToastTimer);
    if (!sticky) {
      fushiToastTimer = setTimeout(() => {
        if (!t) return;
        t.style.opacity = '0';
        if (typeof t.setAttribute === 'function') t.setAttribute('data-visible', '0');
      }, 5000);
    }
  } catch (_) { /* DOM 不可用：忽略 */ }
};

// TODO-1219 P3：面板行「精确窗」制卡——从字幕面板行查词时带上该行整集拦截的精确 [startMs,endMs]
// 窗（胜过 fushiCurrentCueWindowV 的 DOM 采样窗，DOM 采样在暂停/回放/字幕未渲染时不稳）。契约：
// 每次查词都刷新此变量——面板行查词（fushiLookupAtPoint 带 cueWindow）设精确窗；Shift 悬停站点
// 原生字幕时设被悬停那一行的整轨窗（fushiCaptionLineCueWindowAt）；其余 mousemove 划词
// （无 cueWindow）清成 null 回落 DOM 采样。制卡入口 fushiEnqueue 优先消费它。null 表示无精确窗。
let fushiPendingCueWindow = null;

// 页面正文的「所在句子」——普通网页（没有字幕轨、没有视频）上制卡时例句的来源。
//
// 用户报「浏览器扩展查词不取所在句子」：制卡例句过去只有四级来源，全都绑在**字幕**上
// （多句合一草稿 / Netflix 字幕 DOM / 当前字幕行 / 弹窗内选区）。在一篇普通文章上查词，
// 前三级恒空、弹窗内又没选任何东西 → 卡上一句例句都没有。而句子明明就在页面 DOM 里：
// `vendor/selection.js` 有一份与 app 阅读器同源的 `getSentence(node, offset)`（跨文本节点
// 扩句、跳振假名/ruby-reserve、括号配平），扩展装了它却从来没有人调用过一次。
//
// 契约：查词命中的 (文本节点, 字符偏移) 在这里存成锚点，**不当场算句**——Shift 悬停是每几
// 像素一次的高频路径，而 getSentence 要逐节点查计算样式找块边界。真正要句子的只有
// 「点制卡」那一下，所以下面 fushiPageSentence() 惰性算一次并缓存到下次查词。
let fushiPendingLookupAnchor = null; // { node, offset }；null = 本次查词没有页面锚点（侧栏路径）
let fushiPendingPageSentence = null; // 惰性缓存：null = 还没算过；字符串 = 已算（含空串）
// 无句末标点的长块会让 getSentence 一路拼到块尾。与其把整块塞进 Anki 例句字段，不如判定
// 「这里没有可用的句子」退回旧行为。以句末标点收尾的是真句子：英文长句超过 200 字符很常见，
// 不能按同一条线丢掉（BUG-6393），只留一条防失控的上限。
const FUSHI_PAGE_SENTENCE_MAX = 200;
const FUSHI_PAGE_SENTENCE_PUNCTUATED_MAX = 1000;
const FUSHI_PAGE_SENTENCE_END = /[。！？.!?।॥][。、！？…‥」』）)】〉》〕｝}］\]"'”’»›।॥]*$/;
// YouTube 聊天栏里命中点所在的那一条消息（不含时间、用户名、徽章），不在消息正文里回 ''。
// 一行聊天里时间 / 用户名 / 正文全是行内元素，按渲染块取句会把三者拼成一句；而一条消息本身就是
// 完整的上下文，直接取整条。表情是 <img>：普通 emoji 用 alt 还原，频道自定义表情没有文字，略过。
function fushiLiveChatMessageText(node) {
  if (typeof fushiIsYoutubeLiveChat !== 'function' || !fushiIsYoutubeLiveChat()) return '';
  const el = node.nodeType === 1 ? node : node.parentElement;
  const message = el && typeof el.closest === 'function' ? el.closest('#message') : null;
  if (!message) return '';
  const read = (n) => {
    if (n.nodeType === 3) return n.textContent;
    if (n.nodeType !== 1) return '';
    if (n.tagName === 'IMG') {
      const alt = String(n.alt || '');
      return /\p{Extended_Pictographic}/u.test(alt) ? alt : '';
    }
    return Array.from(n.childNodes, read).join('');
  };
  return read(message).replace(/\s+/g, ' ').trim();
}
function fushiPageSentence() {
  if (typeof fushiPendingPageSentence === 'string') return fushiPendingPageSentence;
  fushiPendingPageSentence = '';
  const anchor = fushiPendingLookupAnchor;
  const sel = window.fushiSelection;
  if (!anchor || !anchor.node || !sel || typeof sel.getSentence !== 'function') {
    return fushiPendingPageSentence;
  }
  const chat = fushiLiveChatMessageText(anchor.node);
  if (chat) {
    fushiPendingPageSentence = chat;
    return chat;
  }
  try {
    const sentence = String(sel.getSentence(anchor.node, anchor.offset) || '').trim();
    const max = FUSHI_PAGE_SENTENCE_END.test(sentence)
      ? FUSHI_PAGE_SENTENCE_PUNCTUATED_MAX : FUSHI_PAGE_SENTENCE_MAX;
    if (sentence && sentence.length <= max) {
      fushiPendingPageSentence = sentence;
    }
  } catch (_) { /* 节点已从 DOM 摘除 / 跨 shadow：无句子，退旧行为 */ }
  return fushiPendingPageSentence;
}
window.fushiPageSentence = fushiPageSentence;

// 本次查词是不是「词在页面正文里」（YouTube 评论区、网页文章），而不是在字幕里。
//
// 用户报（YouTube 评论区取词制卡，例句成了视频字幕）：制卡上下文的 window / 例句来源按「此刻
// 播放到哪一句」取，与词在哪儿无关——有视频的页面上，评论区里的词也配上了当前字幕行。判据是
// 命中点的区域：精确窗（面板行 / 悬停原生字幕行 / 悬停覆盖层行）非空 = 字幕；命中点落在原生字幕
// 区域或自绘覆盖层里（整轨对不上那一行，退 DOM 采样）= 仍是字幕；其余有页面锚点的命中 = 页面正文。
// 侧栏直发词（无锚点）不是页面命中，保持旧行为。
function fushiLookupIsPageOrigin() {
  if (fushiPendingCueWindow) return false;
  const anchor = fushiPendingLookupAnchor;
  if (!anchor || !anchor.node) return false;
  try {
    if (typeof window.fushiSubtitleOverlayContainsNode === 'function' &&
        window.fushiSubtitleOverlayContainsNode(anchor.node)) return false;
    if (fushiNodeInNativeSubtitleLayer(anchor.node)) return false;
  } catch (_) { return false; /* 判不了区域：按字幕处理，保持旧行为 */ }
  return true;
}

// 本次查词的「来源」三件套（精确窗 / 页面锚点 / 页面句缓存）只经这里整体刷新：每个查词 / 制卡
// 入口（页面命中、面板行、Side Panel）都必须同时重置三者。精确窗与锚点是 fushiLookupIsPageOrigin
// 的两条判据，只刷新其中一个（旧的 Side Panel 入口只设精确窗）会让上一次页面查词的锚点跟到
// Side Panel 的这一次上，把字幕制卡误判成页面正文、例句换成上一个词的页面句。
function fushiSetLookupSource(cueWindow, lookupAnchor, pageSentence) {
  if (typeof window.fushiResetRegion === 'function') window.fushiResetRegion();
  fushiPendingCueWindow = cueWindow || null;
  fushiPendingLookupAnchor = lookupAnchor && lookupAnchor.node ? lookupAnchor : null;
  fushiPendingPageSentence = typeof pageSentence === 'string' ? pageSentence : null;
}

let fushiYtCaptionsFetchedFor = null; // 已请求过的 videoId（防重复请求；SPA 切视频后 id 变即重取）
let fushiYtDirectBridgeStartedAt = 0;
let fushiYtDirectBridgeVideoId = null;
function fushiMaybeFetchYoutubeCaptions() {
  if (fushiSite() !== 'youtube') return;
  const id = fushiYoutubeId();
  if (!id || fushiYtCaptionsFetchedFor === id) return;
  if (fushiYtDirectBridgeVideoId !== id) {
    fushiYtDirectBridgeVideoId = id;
    fushiYtDirectBridgeStartedAt = Date.now();
  }
  const directKeyPrefix = 'yt-' + id + '|';
  if (Object.keys(fushiEpisodeCues).some((key) =>
    key.indexOf(directKeyPrefix) === 0 && key !== directKeyPrefix + FUSHI_LIVE_LANG)) {
    fushiYtCaptionsFetchedFor = id;
    return;
  }
  // asbplayer 式 MAIN-world bridge 优先：播放器运行态 URL 含 POT，最完整也最快。本地 server
  // 仅在 bridge 8 秒仍拿不到整轨时兜底，避免同时请求产生重复语言轨。
  if (Date.now() - fushiYtDirectBridgeStartedAt < 8000) return;
  fushiYtCaptionsFetchedFor = id;
  try {
    chrome.runtime.sendMessage({ type: 'youtubeCaptions', videoId: id }, (resp) => {
      try {
        if (chrome.runtime.lastError) { fushiYtCaptionsFetchedFor = null; return; } // 允许下轮重试
        if (fushiYoutubeId() !== id) return; // SPA 已切视频，绝不把旧响应写进新视频 store
        if (!fushiApplyYoutubeServerCaptions(resp)) fushiYtCaptionsFetchedFor = null; // 空→可重试
      } catch (_) {}
    });
  } catch (_) { fushiYtCaptionsFetchedFor = null; }
}
try { setInterval(fushiMaybeFetchYoutubeCaptions, 1500); } catch (_) {}

// ── 制卡队列（持久化：chrome.storage.local，跨刷新/跨剧集/跨会话累积，随时点击生成）──
// 内存镜像 fushiQueue 只供**读**（按钮「已在队列」、Netflix 回放挑本集项），storage.onChanged
// 让多标签/重载后它跟上；**写**一律经 fushiQueueMutate 对 storage 现值读-改-写。
//
// 反馈 heMh1hn8n4（「网页制卡提示加入成功，统一生成时少了很多，十几条以后全丢」）：入队曾是
// 「push 进镜像 → fire-and-forget 写整份镜像 → 按镜像长度报成功」。镜像会被迟到的 onChanged
// 旧值拉回，下一次入队把旧镜像整份写回、冲掉前一条或别处（图标 popup / background）刚写的；
// 写入被拒（配额、扩展更新后旧 content script 的 context invalidated）也照样报成功。
let fushiQueue = [];
// 本标签内的队列写入严格串行：两次快速入队各自读到同一份旧队列再写，后写的会冲掉先写的。
let fushiQueueWriteChain = Promise.resolve();
/**
 * 对 storage 里的 fushiQueue 做一次串行读-改-写。
 * [mutate] 拿到 storage 现值，返回 `{ queue, result }`：queue 为数组则写回（await 落盘），
 * 为 null 表示不写。返回的 Promise 只在写入真正成功后以 result 兑现；读/写失败（含扩展上下文
 * 失效时的同步抛）一律 reject，交给调用方如实上报。
 * @param {(fresh: object[]) => { queue: object[]|null, result: * }} mutate
 * @returns {Promise<*>}
 */
function fushiQueueMutate(mutate) {
  const run = fushiQueueWriteChain.then(async () => {
    const got = await chrome.storage.local.get(['fushiQueue']);
    const fresh = Array.isArray(got && got.fushiQueue) ? got.fushiQueue : [];
    const r = mutate(fresh);
    if (Array.isArray(r.queue)) {
      await chrome.storage.local.set({ fushiQueue: r.queue });
      fushiQueue = r.queue;
    } else {
      fushiQueue = fresh;
    }
    return r.result;
  });
  // 链只负责排队，不传播上一次的失败。
  fushiQueueWriteChain = run.then(() => undefined, () => undefined);
  return run;
}
/** 扩展被更新/重载后，旧 content script 的 chrome.runtime.id 变成 undefined。 @returns {boolean} */
function fushiExtensionContextAlive() {
  try { return !!(chrome.runtime && chrome.runtime.id); } catch (_) { return false; }
}
// 移除已成功生成的项：storage 读-改-写，跨标签安全。
// 生成过程中别的标签/别集入队都不会被这一步误删（只按 id 剔除本次成功的）。
async function fushiRemoveQueued(okIds) {
  if (!okIds || !okIds.length) return;
  try {
    await fushiQueueMutate((fresh) => ({
      queue: fresh.filter((q) => okIds.indexOf(q.id) < 0), result: null,
    }));
  } catch (_) {}
}
// 把一次失败记到队列项上（判据 mine-outcome.js fushiQueueAfterMineFailure，与 background 的
// YouTube 批量同一份）：永久失败 / 反复失败的项进失败分组，不再参与下次生成（EMI05fe8RJ）。
async function fushiRecordQueuedFailure(id, outcome) {
  try {
    await fushiQueueMutate((fresh) => ({
      queue: window.fushiQueueAfterMineFailure(fresh, id, outcome).queue, result: null,
    }));
  } catch (_) {}
}
// 制卡结果分类：判据住在 mine-outcome.js（与 background 的 YouTube 批量制卡共用同一份），
// 这里只负责把 notice 弹成页面 toast（Netflix 回放录制在本页里跑），返回完整分类结果。
function fushiClassifyMineResp(resp) {
  const o = window.fushiMineOutcome(resp, fushiTr);
  if (o.notice && typeof window.fushiToast === 'function') {
    try { window.fushiToast(o.notice, false, o.settingsFixable); } catch (_) {}
  }
  return o;
}
function fushiQueueLoad() {
  try {
    chrome.storage.local.get(['fushiQueue'], (r) => {
      fushiQueue = Array.isArray(r && r.fushiQueue) ? r.fushiQueue : [];
    });
  } catch (_) {}
}
// ── YouTube 队列项随身带的页面媒体 ──
// 主世界的 youtube-media-tap.js 留着播放点附近的媒体分片；这里把队列项那一句的音画取来，存进
// storage 的 `fushiPageClip:<队列项 id>`，生成时 background 随请求发给 Fushi 裁，不必再让 Fushi
// 匿名向 YouTube 取流（会被判 bot）。入队时那句多半已经播过；从字幕面板制的、还没播到的句子，
// 以及以前入队失败的项，等播放到那里时由下面的定时检查补上。
const FUSHI_PAGE_CLIP_KEY = 'fushiPageClip:';
let fushiPageClipBusy = false;
async function fushiAttachPageClips() {
  if (fushiPageClipBusy || !fushiQueue.length || fushiSite() !== 'youtube') return;
  const clip = typeof fushiClipSource === 'function' ? fushiClipSource() : null;
  const videoId = clip && clip.kind === 'youtube' ? clip.id : null;
  if (!videoId) return;
  const items = fushiQueue.filter((q) => q && q.id && q.youtubeId === videoId && q.pageClip !== true);
  if (!items.length) return;
  fushiPageClipBusy = true;
  try {
    const clips = await fushiRequestPageClips(videoId,
      items.map((q) => ({ key: q.id, startMs: q.startV, endMs: q.endV })));
    for (const c of clips) {
      const key = FUSHI_PAGE_CLIP_KEY + c.key;
      await chrome.storage.local.set({ [key]: await fushiPageClipJson(c) });
      const kept = await fushiQueueMutate((fresh) => {
        const hit = fresh.some((q) => q && q.id === c.key);
        return {
          queue: hit ? fresh.map((q) => (q && q.id === c.key ? { ...q, pageClip: true } : q)) : null,
          result: hit,
        };
      });
      // 取的这会儿那一项已经生成完 / 被删：素材没有主人了。
      if (!kept) await chrome.storage.local.remove([key]);
    }
  } catch (_) {
    // 存不下 / 扩展刚更新：这一项没有随身素材，生成时仍由 Fushi 自己取流。
  } finally {
    fushiPageClipBusy = false;
  }
}
try { setInterval(fushiAttachPageClips, 2000); } catch (_) {}
// TODO-1222：队列去重唯一键 = 词 + 句 + 站点 + 视频ID（同一字幕行重复点「制卡」视为同一条）。
function fushiQueueKey(q) {
  const word = (q && q.fields && (q.fields.expression || q.fields.word || q.fields.term)) || '';
  const sent = (q && q.sentence) || '';
  const site = (q && q.site) || '';
  const vid = (q && (q.youtubeId || q.netflixId)) || '';
  return String(word) + '\0' + String(sent) + '\0' + String(site) + '\0' + String(vid)
    + '\0' + (q && q.fields && q.fields.miningOverrides || '') + '\0' + (q && q.secondarySubtitle || '')
    + '\0' + (q && q.overwriteNote ? q.overwriteNote.noteId : '');
}
// ── 多句合一制卡（与 app 内 MiningSentenceDraft 同一模型：上 N 句 / 下 N 句整体替换）──
// 状态只有两个标量；句子文本、时间窗并集每次按整轨现算（fushiComposeCueContext，纯函数，
// 与 Dart joinMinedSentences / mergeMiningAudioRanges 逐字对齐）。制卡成功即归零（一次性
// 草稿，与 app 内 _miningDraft.clear() 同事件）；换词重渲染也归零。
//
// 草稿是**可变对象**，每层弹窗一份：`fushiSentenceCtx` 指向「此刻这段代码替哪一层办事」的那份
// （第一层恒为 fushiRootSentenceDraft；嵌套层由 nested-popup-host.js 在同步调用期间换上）。
// 写草稿只有 fushiWriteSentenceDraft 一个口，写完就把句数推给画着它的那一层，「⋯」菜单里的
// 数字因此总等于真正写进卡片的句数。异步动作（入队 / 立即制卡）先记下自己那份草稿，落定后
// 归零的才是它，不是恰好轮到的别层。
function fushiCreateSentenceDraft(mirror) {
  return { prev: 0, next: 0, mirror: mirror };
}
const fushiRootSentenceDraft = fushiCreateSentenceDraft(function (prev, next) {
  if (typeof window.setSentenceContextMirror === 'function') window.setSentenceContextMirror(prev, next);
});
let fushiSentenceCtx = fushiRootSentenceDraft;
window.fushiCurrentSentenceDraft = function () { return fushiSentenceCtx; };
// 整体替换 draft 的内容；value 不带 edited 即丢掉手改的句子。
function fushiWriteSentenceDraft(draft, value) {
  draft.prev = fushiCtxCount(value && value.prev);
  draft.next = fushiCtxCount(value && value.next);
  if (value && typeof value.edited === 'string') draft.edited = value.edited;
  else delete draft.edited;
  draft.mirror(draft.prev, draft.next);
}
// popup.js 的句子上下文弹层文案表（app 内由 Dart 按 app 语言注入 window.i18nCtx；扩展里每次
// 渲染按当前扩展语言现取，切语言即生效）。
function fushiCtxI18n() {
  return {
    adjust: fushiTr('ctx_adjust'),
    title: fushiTr('ctx_title'),
    tabSentence: fushiTr('ctx_tab_sentence'),
    tabFields: fushiTr('ctx_tab_fields'),
    preview: fushiTr('ctx_preview'),
    fieldsHint: fushiTr('ctx_fields_hint'),
    fieldsGenerated: fushiTr('ctx_fields_generated'),
    fieldsPick: fushiTr('ctx_fields_pick'),
    fieldsLoading: fushiTr('ctx_fields_loading'),
    fieldsFailed: fushiTr('ctx_fields_failed'),
    fieldsUnmapped: fushiTr('ctx_fields_unmapped'),
    fieldsUnavailable: fushiTr('ctx_fields_unavailable'),
    prevMinus: fushiTr('ctx_prev_minus'),
    prevPlus: fushiTr('ctx_prev_plus'),
    nextMinus: fushiTr('ctx_next_minus'),
    nextPlus: fushiTr('ctx_next_plus'),
    confirm: fushiTr('ctx_confirm'),
    cancel: fushiTr('ctx_cancel'),
  };
}
function fushiCtxCount(n) {
  const v = Math.floor(Number(n));
  return isFinite(v) && v > 0 ? v : 0;
}
// 当前句在整轨里的位置（{cues, idx}）。面板行精确窗优先（按起止匹配），否则按播放时刻；
// 只有 DOM 采样窗（live 伪轨）时 null——没有整轨就没有「上一句/下一句」可言。
function fushiCurrentCueLocation() {
  // 页面正文里的词没有「当前句 / 上一句 / 下一句」字幕可言（调整上下文也据此得空）。
  if (fushiLookupIsPageOrigin()) return null;
  const cw = fushiPendingCueWindow;
  if (cw) {
    return typeof fushiFullTrackCueMatching === 'function'
      ? fushiFullTrackCueMatching(cw.startMs, cw.endMs) : null;
  }
  return typeof fushiFullTrackCueAt === 'function' ? fushiFullTrackCueAt() : null;
}
// 当前草稿按整轨合成的上下文；未选上下文、或定位不到整轨 → null。
function fushiComposedContext() {
  if (fushiSentenceCtx.prev <= 0 && fushiSentenceCtx.next <= 0) return null;
  const loc = fushiCurrentCueLocation();
  if (!loc || typeof fushiComposeCueContext !== 'function') return null;
  return fushiComposeCueContext(loc.cues, loc.idx, fushiSentenceCtx.prev, fushiSentenceCtx.next);
}
// popup.js `setSentenceContext` 契约：整体替换「上 prev / 下 next」，回传实际拿到的上下文
// 句总数。记下的也是封顶后的句数：到了轨首/轨尾（或没有整轨）加不上，显示的数字就不动。
window.fushiSetSentenceContext = function (prev, next) {
  const loc = fushiCurrentCueLocation();
  const c = loc && typeof fushiComposeCueContext === 'function'
    ? fushiComposeCueContext(loc.cues, loc.idx, fushiCtxCount(prev), fushiCtxCount(next)) : null;
  fushiWriteSentenceDraft(fushiSentenceCtx,
    { prev: c ? c.prev.length : 0, next: c ? c.next.length : 0 });
  return c ? c.prev.length + c.next.length : 0;
};
// draft：异步制卡落定后归零自己那份（fushiCurrentSentenceDraft 事先取的）；不传即当前这份。
window.fushiClearSentenceDraft = function (draft) {
  if (typeof window.fushiResetRegion === 'function') window.fushiResetRegion();
  fushiWriteSentenceDraft(draft || fushiSentenceCtx, null);
  return 0;
};
// 与 app 内 `onSentenceContextPreview*` 同形：{prev:[str], current, currentOffset, next:[str], total}
// + 扩展自己用的 prevAtMax/nextAtMax（到轨首/轨尾时禁用对应「+」，诚实反馈）。
window.fushiSentenceContextPreview = function (args) {
  const loc = fushiCurrentCueLocation();
  if (!loc || typeof fushiComposeCueContext !== 'function') return {};
  const c = fushiComposeCueContext(loc.cues, loc.idx, fushiSentenceCtx.prev, fushiSentenceCtx.next);
  if (!c) return {};
  const matched = args && typeof args.matched === 'string' ? args.matched : '';
  const off = matched ? c.current.indexOf(matched) : -1;
  return {
    prev: c.prev,
    current: c.current,
    currentOffset: off >= 0 ? off : null,
    next: c.next,
    total: c.prev.length + c.next.length,
    prevAtMax: c.prevAtMax,
    nextAtMax: c.nextAtMax,
  };
};

// BUG-763/766 的扩展版：「调整上下文」模态画在**宿主页顶层**（独立 shadow host，不在查词
// 弹窗容器内），不受弹窗表面尺寸/半透明约束——与 app 内改成原生顶层对话框是同一个决定。
// 两页（拍板台 w64VNcTngq-ui 方案 b），窗口高度固定，切页与字段多少都不改变它：
//   · 「例句」：改句子 + 四个 ±，下面是成卡例句（高亮所查词）；
//   · 「卡片字段」：挑哪些字段显示、改这一张卡的值（fushiCtxFieldsPage）。
// 取消还原开窗时的快照；确认制卡回点该词条的制卡按钮（fushiPopupMineEntryByIndex，复用全部
// 制卡逻辑），改过的字段作这一笔的覆盖项带过去。
let fushiCtxModalHost = null;
let fushiCtxModalOnClose = null;
// M3E 版「调整上下文」对话框（扩展缺省风格；用户 2026-10-06「浏览器扩展也统一成 m3e」）：
// surface-container-high 实色面 + extra-large(28px) 圆角 + level3 投影，headline-small 标题；
// 四个 ± 是一条 M3E 连体按钮组（内侧小圆角、两端全圆、按下形变），取消 = 文字按钮、确认 = 填充按钮；
// 入场是 M3E 弹簧（缩放 + 淡入），系统「减弱动态效果」时一律关掉。颜色 / 形状 / 字阶 / 动效全读
// content.css 重根到 #fushi-ctx-modal-host 上的 --md-sys-*（经 shadow 继承），缺席时用 c 里的
// --fushi-* 同色系兜底。
//
// 两种外观共用的骨架：卡片高度固定，标题 / 分页 / 底部按钮不动，只有中间一页滚动；窗口矮时整体跟着收，
// 底部按钮始终看得见。
const FUSHI_CTX_CARD_LAYOUT = 'display:flex;flex-direction:column;height:min(620px,88vh);overflow:hidden;';
const FUSHI_CTX_PAGES_LAYOUT =
  '[hidden]{display:none!important}' +
  '.eyebrow,.title{flex:none}' +
  '.title{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}' +
  '.pages{flex:1;min-height:0;overflow:auto;padding:0 2px 4px;margin:0 -2px;scrollbar-width:thin}' +
  '.chips{display:flex;flex-wrap:wrap;gap:8px;margin:16px 0 8px}' +
  '.auto{display:flex;gap:12px;padding:10px 4px;margin-top:12px}' +
  '.auto b{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis}' +
  '.hint{margin:12px 4px 0;font-size:13px}';
function fushiCtxModalM3eCss(dark, c) {
  const sys = function (name, fallback) { return 'var(--md-sys-' + name + ',' + fallback + ')'; };
  const mix = function (col, pct) { return 'color-mix(in oklch,' + col + ' ' + pct + ',transparent)'; };
  const surfaceHigh = sys('color-surface-container-high', c.surface);
  const surfaceHighest = sys('color-surface-container-highest', mix(c.text, dark ? '12%' : '8%'));
  const onSurface = sys('color-on-surface', c.text);
  const onVariant = sys('color-on-surface-variant', c.muted);
  const primary = sys('color-primary', c.primary);
  const onPrimary = sys('color-on-primary', c.onPrimary);
  const primaryC = sys('color-primary-container', c.primarySoft);
  const onPrimaryC = sys('color-on-primary-container', c.text);
  const secondaryC = sys('color-secondary-container', c.primarySoft);
  const onSecondaryC = sys('color-on-secondary-container', c.text);
  const full = sys('shape-corner-full', '999px');
  const small = sys('shape-corner-small', '8px');
  const xsmall = sys('shape-corner-extra-small', '4px');
  const springSpatial = sys('motion-spring-default-spatial-duration', '500ms') + ' ' +
    sys('motion-spring-default-spatial', 'cubic-bezier(0.38,1.21,0.22,1)');
  const springFast = sys('motion-spring-fast-spatial-duration', '350ms') + ' ' +
    sys('motion-spring-fast-spatial', 'cubic-bezier(0.42,1.67,0.21,0.9)');
  const effects = sys('motion-spring-default-effects-duration', '200ms') + ' ' +
    sys('motion-spring-default-effects', 'cubic-bezier(0.34,0.8,0.34,1)');
  const labelLarge = 'font-size:' + sys('typescale-label-large-size', '14px') + ';line-height:' +
    sys('typescale-label-large-line-height', '20px') + ';font-weight:' + sys('typescale-weight-medium', '500') + ';';
  return ':host{all:initial}' +
    '*{box-sizing:border-box}' +
    '@keyframes fushi-ctx-scrim-in{from{opacity:0}}' +
    '@keyframes fushi-ctx-dialog-in{from{opacity:0;transform:scale(.86)}}' +
    '.bg{position:fixed;inset:0;padding:16px;background:rgba(0,0,0,' + (dark ? '.5' : '.32') + ');' +
      'display:flex;align-items:center;justify-content:center;' +
      'font-family:' + sys('typescale-font', 'system-ui,"Hiragino Sans","Yu Gothic UI",sans-serif') + ';' +
      'font-size:14px;line-height:20px;color-scheme:' + (dark ? 'dark' : 'light') + ';' +
      'animation:fushi-ctx-scrim-in ' + effects + ' both}' +
    '@keyframes fushi-ctx-page-in{from{opacity:0;transform:translateY(8px)}}' +
    '.card{width:min(560px,100%);' + FUSHI_CTX_CARD_LAYOUT + 'padding:24px;' +
      'border-radius:' + sys('shape-corner-extra-large', '28px') + ';color:' + onSurface + ';background:' + surfaceHigh + ';' +
      'box-shadow:' + sys('elevation-level3', '0 1px 3px rgba(0,0,0,.2),0 4px 8px 3px rgba(0,0,0,.1)') + ';' +
      'animation:fushi-ctx-dialog-in ' + springSpatial + ' both}' +
    '.eyebrow{' + labelLarge + 'color:' + primary + '}' +
    '.title{font-size:' + sys('typescale-headline-small-size', '24px') + ';line-height:' +
      sys('typescale-headline-small-line-height', '32px') + ';font-weight:' + sys('typescale-weight-regular', '400') + ';margin:4px 0}' +
    FUSHI_CTX_PAGES_LAYOUT +
    '.tabs{display:flex;flex:none;margin-top:8px;border-bottom:1px solid ' + sys('color-outline-variant', mix(c.text, '16%')) + '}' +
    '.tabs button{flex:1;min-height:44px;padding:0 8px;border-radius:0;color:' + onVariant + ';box-shadow:inset 0 0 ' + primary + '}' +
    '.tabs button:hover{background:' + mix(onSurface, '8%') + '}' +
    '.tabs button[aria-selected=true]{color:' + primary + ';box-shadow:inset 0 -3px ' + primary + '}' +
    '.tabs button:focus-visible{outline-offset:-3px}' +
    '.page{animation:fushi-ctx-page-in ' + effects + ' both}' +
    '.chips button{min-height:32px;padding:0 14px;border-radius:' + small + ';box-shadow:inset 0 0 0 1px ' + sys('color-outline', mix(c.text, '40%')) + '}' +
    '.chips button:hover{background:' + mix(onSurface, '8%') + '}' +
    '.chips button[aria-pressed=true]{color:' + onSecondaryC + ';background:' + secondaryC + ';box-shadow:none}' +
    '.auto{color:' + onVariant + ';border-top:1px solid ' + sys('color-outline-variant', mix(c.text, '16%')) + '}' +
    '.auto b{color:' + onSurface + ';font-weight:inherit}' +
    '.hint{color:' + onVariant + '}' +
    '.label{' + labelLarge + 'color:' + onVariant + ';margin:16px 4px 6px}' +
    '.box{margin:0;padding:12px 16px;border-radius:' + sys('shape-corner-large', '16px') + ';min-height:48px;' +
      'font-size:' + sys('typescale-body-large-size', '16px') + ';line-height:' + sys('typescale-body-large-line-height', '24px') + ';' +
      'white-space:pre-wrap;word-break:break-word;background:' + surfaceHighest + '}' +
    '.box.cur{background:' + primaryC + ';color:' + onPrimaryC + '}' +
    'textarea.box{display:block;width:100%;font-family:inherit;border:0;color:inherit;resize:vertical;outline:none}' +
    'textarea.box:focus-visible{outline:3px solid ' + primary + ';outline-offset:-3px}' +
    'mark{background:' + primary + ';color:' + onPrimary + ';border-radius:' + xsmall + ';padding:0 3px}' +
    'button{font:inherit;' + labelLarge + 'min-height:40px;padding:0 24px;border:0;border-radius:' + full + ';' +
      'color:inherit;background:transparent;cursor:pointer;outline:none;' +
      'transition:background-color ' + effects + ',box-shadow ' + effects + ',border-radius ' + springFast + '}' +
    'button:focus-visible{outline:3px solid ' + primary + ';outline-offset:2px}' +
    'button:disabled{cursor:default;color:' + mix(onSurface, '38%') + ';background:' + mix(onSurface, '12%') + ';box-shadow:none}' +
    // M3E 连体按钮组：四段 tonal 按钮，内侧小圆角、两端全圆；按下时这一段圆角收紧（形变反馈）。
    '.row{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:2px;margin-top:16px}' +
    '.row button{padding:0 8px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;' +
      'color:' + onSecondaryC + ';background:' + secondaryC + ';border-radius:' + small + '}' +
    '.row button:first-child{border-radius:' + full + ' ' + small + ' ' + small + ' ' + full + '}' +
    '.row button:last-child{border-radius:' + small + ' ' + full + ' ' + full + ' ' + small + '}' +
    '.row button:hover:not(:disabled){background:color-mix(in oklch,' + onSecondaryC + ' 8%,' + secondaryC + ')}' +
    '.row button:active:not(:disabled){border-radius:' + xsmall + ';background:color-mix(in oklch,' + onSecondaryC + ' 10%,' + secondaryC + ')}' +
    '.row button:disabled{background:' + mix(onSurface, '12%') + '}' +
    '.foot{display:flex;flex:none;justify-content:flex-end;gap:8px;margin-top:16px}' +
    // 文字按钮（取消）/ 填充按钮（确认）。
    '.ghost{color:' + primary + ';padding:0 12px}' +
    '.ghost:hover:not(:disabled){background:' + mix(primary, '8%') + '}' +
    '.ghost:active:not(:disabled){background:' + mix(primary, '10%') + ';border-radius:' + small + '}' +
    '.primary{color:' + onPrimary + ';background:' + primary + '}' +
    '.primary:hover:not(:disabled){background:color-mix(in oklch,' + onPrimary + ' 8%,' + primary + ');' +
      'box-shadow:' + sys('elevation-level1', '0 1px 2px rgba(0,0,0,.18),0 1px 3px 1px rgba(0,0,0,.08)') + '}' +
    '.primary:active:not(:disabled){background:color-mix(in oklch,' + onPrimary + ' 10%,' + primary + ');border-radius:' + small + '}' +
    '@media (prefers-reduced-motion:reduce){.bg,.card,.page{animation:none}button{transition:none}}';
}
function fushiCloseSentenceContextModal() {
  if (fushiCtxModalHost) {
    try { fushiCtxModalHost.remove(); } catch (_) {}
    fushiCtxModalHost = null;
  }
  const onClose = fushiCtxModalOnClose;
  fushiCtxModalOnClose = null;
  if (onClose) onClose();
}
// 「调整制卡」的「卡片字段」页。有哪些字段、照映射会填什么都由主机给（POST /api/mine/preview，与落卡
// 同一条渲染管线、按卡真正落进的那一处的映射），扩展不存映射。第一次翻到这页才问；回「例句」页改了
// 句子再翻回来会重问，已改的字段保留。
// 取值规则与应用内「高级制卡」一致（AdvancedMiningController.editedFieldValues）：只带显示着、能改、
// 且与自动内容不同的字段；清空 = 回到自动填。
const FUSHI_CTX_FIELDS_KEY = 'fushiCtxVisibleFields';
function fushiCtxFieldsPage(o) {
  const el = o.el;
  const t = o.t;
  const status = el('div', 'hint');
  status.setAttribute('role', 'status');
  const chips = el('div', 'chips');
  const list = el('div');
  const hint = el('div', 'hint', t.fieldsHint);
  for (const node of [status, chips, list, hint]) o.page.appendChild(node);
  let rows = [];
  let loadedFor = null;
  let request = 0;
  function say(text) { status.textContent = text; status.hidden = !text; }
  function refresh() {
    const any = rows.some(function (r) { return r.shown; });
    for (const r of rows) {
      r.chip.setAttribute('aria-pressed', String(r.shown));
      r.node.hidden = !r.shown;
    }
    chips.hidden = !rows.length;
    hint.hidden = !rows.length || !any;
    if (rows.length) say(any ? '' : t.fieldsPick);
  }
  function build(fields, remembered) {
    chips.textContent = '';
    list.textContent = '';
    rows = fields.map(function (f) {
      const r = { name: f.name, auto: f.value, input: null,
        shown: Array.isArray(remembered) ? remembered.indexOf(f.name) >= 0 : f.suggested === true };
      r.chip = el('button', '', f.name);
      r.chip.onclick = function () {
        r.shown = !r.shown;
        refresh();
        const patch = {};
        patch[FUSHI_CTX_FIELDS_KEY] = rows.filter(function (x) { return x.shown; }).map(function (x) { return x.name; });
        void chrome.storage.local.set(patch);
      };
      chips.appendChild(r.chip);
      if (f.generatedAtMining === true) {
        r.node = el('div', 'auto');
        r.node.appendChild(el('b', '', f.name));
        r.node.appendChild(el('span', '', t.fieldsGenerated));
      } else {
        r.node = el('div');
        r.node.appendChild(el('div', 'label', f.name));
        r.input = el('textarea', 'box');
        r.input.rows = Math.min(6, Math.max(1, Math.ceil(f.value.length / 44)));
        r.input.setAttribute('dir', 'auto');
        r.input.setAttribute('aria-label', f.name);
        r.input.value = f.value;
        r.node.appendChild(r.input);
      }
      list.appendChild(r.node);
      return r;
    });
    refresh();
  }
  // 同一组字段只换自动内容：没改过的跟着变，改过的留着，输入框不重建。
  function update(fields) {
    for (let i = 0; i < rows.length; i++) {
      const r = rows[i];
      if (r.input && r.input.value === r.auto) r.input.value = fields[i].value;
      r.auto = fields[i].value;
    }
  }
  async function ask(sentence) {
    // 先同步取完这一层弹窗的语境：回包到的时候当前草稿可能已经换了层。
    const ctx = window.fushiMineContext();
    const payload = await o.buildPayload();
    if (!payload) return null;
    return chrome.runtime.sendMessage({
      type: 'minePreview', fields: payload, sentence: sentence,
      primarySubtitle: ctx.primarySubtitle, secondarySubtitle: ctx.secondarySubtitle,
    });
  }
  return {
    async show(sentence) {
      if (loadedFor === sentence) return;
      const mine = ++request;
      if (!rows.length) { refresh(); say(t.fieldsLoading); }
      let resp = null;
      let stored = null;
      try {
        resp = await ask(sentence);
        stored = await chrome.storage.local.get([FUSHI_CTX_FIELDS_KEY]);
      } catch (_) { /* 扩展刚更新 / 通道断开：按没取到处理 */ }
      if (mine !== request) return;
      const fields = resp && resp.ok && resp.data ? resp.data.fields : null;
      if (!Array.isArray(fields)) {
        // 已经列出来的字段（和改了一半的内容）不收走；下次翻到这页再问。
        if (!rows.length) say(window.FUSHI_CONNECTION && window.FUSHI_CONNECTION.endpointMissing(resp) ? t.fieldsUnavailable : t.fieldsFailed);
        return;
      }
      loadedFor = sentence;
      const same = rows.length === fields.length && rows.every(function (r, i) { return r.name === fields[i].name && !r.input === (fields[i].generatedAtMining === true); });
      if (same && rows.length) update(fields);
      else build(fields, stored ? stored[FUSHI_CTX_FIELDS_KEY] : null);
      if (!fields.length) say(t.fieldsUnmapped);
    },
    overrides() {
      const values = {};
      for (const r of rows) {
        if (r.shown && r.input && r.input.value.trim() && r.input.value.trim() !== r.auto.trim()) values[r.name] = r.input.value;
      }
      return Object.keys(values).length ? { fields: values } : null;
    },
  };
}
window.fushiOpenSentenceContextModal = function (args) {
  const entryIndex = args && typeof args.entryIndex === 'number' ? args.entryIndex : 0;
  const matched = args && typeof args.matched === 'string' ? args.matched : '';
  const t = fushiCtxI18n();
  fushiCloseSentenceContextModal();
  fushiCtxModalOnClose = args && typeof args.onClose === 'function' ? args.onClose : null;
  const draft = fushiSentenceCtx;
  const snap = { prev: draft.prev, next: draft.next, edited: draft.edited };
  const dark = fushiResolveTheme() === 'dark';
  const host = document.createElement('div');
  host.id = 'fushi-ctx-modal-host';
  fushiMarkSessionHost(host);
  host.style.cssText = 'position:fixed;inset:0;z-index:2147483647;';
  // 明暗跟扩展主题；--fushi-* token 由 content.css 重根到本宿主（theme.js IN_PAGE_HOSTS 同一份
  // 清单，预设 / 自定义调色板也落到这里），shadow 内经继承读到；缺席时用下面的同色系兜底。
  host.setAttribute('data-theme', dark ? 'dark' : 'light');
  // 外观风格：缺省 M3E 对话框，液态玻璃保留原来的玻璃面板（content.css 重根的 token 按 data-style 分流）。
  const glass = fushiExtensionStyle() === 'glass';
  host.setAttribute('data-style', glass ? 'glass' : 'm3e');
  if (window.fushiTheme && typeof window.fushiTheme.stampStyle === 'function') window.fushiTheme.stampStyle(host);
  const shadow = host.attachShadow({ mode: 'open' });
  const style = document.createElement('style');
  // 液态玻璃（与查词弹窗 glass 变体、扩展设置页同一套材质）：面板 = 半透明填充 + 背景模糊 +
  // 顶缘高光 + 柔和投影；字段 = 面内的无描边填充胶囊；四个 ± 是一条连体分段胶囊；取消 = 透明
  // 玻璃胶囊、确认 = 主色胶囊；焦点一律主色光晕。不支持 backdrop-filter / 减少透明度 → 实色。
  const hl = dark ? 'rgba(255,255,255,.14)' : 'rgba(255,255,255,.75)';
  const sheen = dark ? 'rgba(255,255,255,.05)' : 'rgba(255,255,255,.35)';
  const edge = dark ? 'rgba(255,255,255,.1)' : 'rgba(0,0,0,.07)';
  const tok = function (name, light, darkV) { return 'var(--fushi-' + name + ',' + (dark ? darkV : light) + ')'; };
  const surface = tok('surface', '#fbfcfa', '#202422');
  const text = tok('text', '#1d221f', '#e8ece9');
  const muted = tok('muted', '#5f6862', '#a9b2ac');
  const primary = tok('primary', '#2f6f4f', '#8fd0ad');
  const onPrimary = tok('on-primary', '#ffffff', '#10241a');
  const primarySoft = tok('primary-soft', '#d3ecdc', '#21402f');
  const mix = function (c, pct) { return 'color-mix(in oklch,' + c + ' ' + pct + ',transparent)'; };
  const ring = mix(primary, '34%');
  style.textContent = !glass ? fushiCtxModalM3eCss(dark, { surface, text, muted, primary, onPrimary, primarySoft }) : (
    ':host{all:initial}' +
    '*{box-sizing:border-box}' +
    '.bg{position:fixed;inset:0;padding:16px;background:rgba(0,0,0,' + (dark ? '.42' : '.26') + ');' +
      'display:flex;align-items:center;justify-content:center;' +
      'font:14px/1.55 system-ui,"Hiragino Sans","Yu Gothic UI","Noto Sans CJK JP",sans-serif;' +
      'color-scheme:' + (dark ? 'dark' : 'light') + '}' +
    '@keyframes fushi-ctx-page-in{from{opacity:0;transform:translateY(8px)}}' +
    '.card{width:min(560px,100%);' + FUSHI_CTX_CARD_LAYOUT + 'padding:22px 22px 18px;border-radius:24px;' +
      'color:' + text + ';border:1px solid ' + edge + ';' +
      'background-color:' + mix(surface, dark ? '66%' : '72%') + ';' +
      'background-image:linear-gradient(180deg,' + sheen + ',transparent 38%);' +
      'box-shadow:inset 0 1px 0 ' + hl + ',0 1px 2px rgba(0,0,0,.08),0 24px 60px -18px rgba(0,0,0,' + (dark ? '.7' : '.38') + ');' +
      '-webkit-backdrop-filter:blur(28px) saturate(1.8);backdrop-filter:blur(28px) saturate(1.8)}' +
    '.eyebrow{font-size:12px;font-weight:600;letter-spacing:.04em;color:' + primary + '}' +
    '.title{font-size:19px;font-weight:700;line-height:1.3;margin:2px 0}' +
    FUSHI_CTX_PAGES_LAYOUT +
    // 分页：与四个 ± 同一种槽，选中的那段浮起一层玻璃。
    '.tabs{display:flex;flex:none;gap:2px;margin-top:10px;padding:3px;border-radius:999px;background:' + mix(text, dark ? '9%' : '6%') + '}' +
    '.tabs button{flex:1;min-height:38px;padding:0 8px;color:' + muted + '}' +
    '.tabs button[aria-selected=true]{color:' + text + ';background:' + mix(surface, dark ? '60%' : '92%') + ';' +
      'box-shadow:inset 0 1px 0 ' + hl + ',0 1px 3px rgba(0,0,0,.14)}' +
    '.tabs button:focus-visible{box-shadow:0 0 0 3px ' + ring + '}' +
    '.page{animation:fushi-ctx-page-in .2s ease both}' +
    '.chips button{min-height:32px;padding:0 13px;background:' + mix(text, dark ? '9%' : '6%') + '}' +
    '.chips button[aria-pressed=true]{color:' + onPrimary + ';background:' + primary + '}' +
    '.auto{color:' + muted + ';border-top:1px solid ' + edge + '}' +
    '.auto b{color:' + text + ';font-weight:inherit}' +
    '.hint{color:' + muted + '}' +
    '.label{font-size:12px;font-weight:600;color:' + muted + ';margin:12px 4px 5px}' +
    '.box{margin:0;padding:10px 14px;border-radius:16px;min-height:42px;' +
      'white-space:pre-wrap;word-break:break-word;background:' + mix(text, dark ? '9%' : '5.5%') + '}' +
    '.box.cur{background:' + mix(primarySoft, dark ? '78%' : '70%') + ';' +
      'box-shadow:inset 0 0 0 1px ' + mix(primary, '28%') + ',0 0 0 3px ' + mix(primary, '12%') + '}' +
    'textarea.box{display:block;width:100%;font:inherit;border:0;color:inherit;resize:vertical;outline:none}' +
    'textarea.box:focus-visible{box-shadow:0 0 0 3px ' + ring + '}' +
    'mark{background:' + mix(primary, '26%') + ';color:inherit;border-radius:5px;padding:0 2px;' +
      'box-shadow:inset 0 -2px 0 ' + mix(primary, '70%') + '}' +
    'button{font:inherit;font-size:13px;font-weight:600;min-height:38px;padding:0 16px;border:0;border-radius:999px;' +
      'color:inherit;background:transparent;cursor:pointer;outline:none;' +
      'transition:background-color .15s ease,box-shadow .15s ease,opacity .15s ease,transform .12s ease}' +
    'button:active:not(:disabled){transform:scale(.97)}' +
    'button:focus-visible{box-shadow:0 0 0 3px ' + ring + '}' +
    'button:disabled{opacity:.38;cursor:default}' +
    // 四个 ± 是一条连体分段胶囊：槽是面内更深一层的填充，段是透明胶囊，悬停浮起一层玻璃。
    '.row{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:2px;margin-top:14px;padding:3px;' +
      'border-radius:999px;background:' + mix(text, dark ? '9%' : '6%') + '}' +
    '.row button{min-height:34px;padding:0 6px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}' +
    '.row button:hover:not(:disabled){background:' + mix(surface, dark ? '55%' : '88%') + ';' +
      'box-shadow:inset 0 1px 0 ' + hl + ',0 1px 3px rgba(0,0,0,.12)}' +
    '.row button:focus-visible{box-shadow:0 0 0 3px ' + ring + '}' +
    '.foot{display:flex;flex:none;justify-content:flex-end;gap:10px;margin-top:14px}' +
    '.ghost{background:' + mix(surface, dark ? '30%' : '50%') + ';box-shadow:inset 0 1px 0 ' + hl + ',inset 0 0 0 1px ' + edge + '}' +
    '.ghost:hover:not(:disabled){background:' + mix(surface, dark ? '50%' : '84%') + '}' +
    '.ghost:focus-visible{box-shadow:inset 0 1px 0 ' + hl + ',0 0 0 3px ' + ring + '}' +
    '.primary{padding:0 20px;color:' + onPrimary + ';background-color:' + primary + ';' +
      'background-image:linear-gradient(180deg,rgba(255,255,255,.22),transparent 60%);' +
      'box-shadow:inset 0 1px 0 rgba(255,255,255,.35),0 8px 20px -8px ' + mix(primary, '80%') + '}' +
    '.primary:hover:not(:disabled){filter:brightness(1.06)}' +
    '.primary:focus-visible{box-shadow:inset 0 1px 0 rgba(255,255,255,.35),0 0 0 3px ' + ring + '}' +
    '@supports not ((backdrop-filter:blur(1px)) or (-webkit-backdrop-filter:blur(1px))){.card{background-color:' + surface + '}}' +
    '@media (prefers-reduced-transparency:reduce){.card{background-color:' + surface + ';background-image:none;' +
      '-webkit-backdrop-filter:none;backdrop-filter:none}.bg{background:rgba(0,0,0,.55)}}' +
    '@media (prefers-reduced-motion:reduce){.page{animation:none}button{transition:none}button:active:not(:disabled){transform:none}}'
  );
  shadow.appendChild(style);
  const bg = document.createElement('div');
  bg.className = 'bg';
  const card = document.createElement('div');
  card.className = 'card';
  bg.appendChild(card);
  shadow.appendChild(bg);

  // 上下文弹层属于查词会话；按钮/遮罩的点击只交给弹层处理，不能冒泡成站点的播放切换。
  for (const type of ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click', 'dblclick', 'touchstart', 'touchend']) {
    host.addEventListener(type, function (e) { e.stopPropagation(); });
  }

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text !== undefined) e.textContent = text;
    return e;
  }
  function renderCurrent(box, text) {
    box.textContent = '';
    const i = matched ? text.indexOf(matched) : -1;
    if (i < 0) { box.textContent = text; return; }
    box.appendChild(document.createTextNode(text.slice(0, i)));
    box.appendChild(el('mark', '', matched));
    box.appendChild(document.createTextNode(text.slice(i + matched.length)));
  }
  let busy = false;
  // 保留弹层骨架和操作按钮：加减只更新预览，不能清空 card 后重建焦点所在按钮。
  card.appendChild(el('div', 'eyebrow', t.adjust));
  card.appendChild(el('div', 'title', matched || t.title));
  const tabs = el('div', 'tabs');
  tabs.setAttribute('role', 'tablist');
  card.appendChild(tabs);
  const pages = el('div', 'pages');
  card.appendChild(pages);
  const mkPage = function (id, label) {
    const tab = el('button', '', label);
    tab.id = id + '-tab';
    tab.setAttribute('role', 'tab');
    tab.setAttribute('aria-controls', id);
    const page = el('div', 'page');
    page.id = id;
    page.setAttribute('role', 'tabpanel');
    page.setAttribute('aria-labelledby', tab.id);
    tabs.appendChild(tab);
    pages.appendChild(page);
    return { tab: tab, page: page };
  };
  const sentencePage = mkPage('fushi-ctx-sentence', t.tabSentence);
  const fieldsPage = mkPage('fushi-ctx-fields', t.tabFields);
  const both = [sentencePage, fieldsPage];
  const fields = fushiCtxFieldsPage({ page: fieldsPage.page, el: el, t: t, buildPayload: function () {
    if (args && typeof args.buildPayload === 'function') return args.buildPayload(entryIndex);
    return typeof window.fushiPopupBuildMinePayloadByIndex === 'function'
      ? window.fushiPopupBuildMinePayloadByIndex(entryIndex) : null;
  } });
  const select = function (chosen) {
    for (const p of both) {
      const on = p === chosen;
      p.page.hidden = !on;
      p.tab.setAttribute('aria-selected', String(on));
      p.tab.tabIndex = on ? 0 : -1;
    }
    pages.scrollTop = 0;
    if (chosen === fieldsPage) void fields.show(preview.textContent);
  };
  for (const p of both) p.tab.onclick = function () { select(p); };
  tabs.addEventListener('keydown', function (e) {
    if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
    const other = sentencePage.page.hidden ? sentencePage : fieldsPage;
    select(other);
    other.tab.focus();
  });
  const row = el('div', 'row');
  const mk = function (label, dPrev, dNext) {
    const b = el('button', '', label);
    b.onclick = function () {
      if (busy) return;
      busy = true;
      try {
        window.fushiSetSentenceContext(
          Math.max(0, draft.prev + dPrev), Math.max(0, draft.next + dNext));
      } finally { busy = false; }
      render();
    };
    row.appendChild(b);
    return b;
  };
  const prevPlus = mk(t.prevPlus, 1, 0);
  const prevMinus = mk(t.prevMinus, -1, 0);
  const nextPlus = mk(t.nextPlus, 0, 1);
  const nextMinus = mk(t.nextMinus, 0, -1);

  // Keep manual edits separate from the original cue used for clip timing.
  const editor = el('textarea', 'box');
  editor.rows = 3;
  editor.setAttribute('dir', 'auto');
  editor.setAttribute('aria-label', t.tabSentence);
  const preview = el('div', 'box cur');
  preview.setAttribute('aria-live', 'polite');
  sentencePage.page.appendChild(el('div', 'label', t.tabSentence));
  sentencePage.page.appendChild(editor);
  sentencePage.page.appendChild(row);
  sentencePage.page.appendChild(el('div', 'label', t.preview));
  sentencePage.page.appendChild(preview);
  let edited = typeof snap.edited === 'string' ? snap.edited : null;
  editor.oninput = () => { edited = editor.value; render(); };

  const foot = el('div', 'foot');
  const cancel = el('button', 'ghost', t.cancel);
  cancel.onclick = function () {
    fushiWriteSentenceDraft(draft, snap);
    fushiCloseSentenceContextModal();
  };
  const confirm = el('button', 'primary', t.confirm);
  confirm.onclick = function () {
    if (confirm.disabled) return;
    if (edited !== null) fushiWriteSentenceDraft(draft, { prev: draft.prev, next: draft.next, edited });
    // 改过的字段只随这一笔：popup.js 把它放进这张卡的 miningOverrides，主机落卡时整段替换。
    const overrides = fields.overrides();
    fushiCloseSentenceContextModal();
    if (args && typeof args.onConfirm === 'function') args.onConfirm(entryIndex, overrides);
    else if (typeof window.fushiPopupMineEntryByIndex === 'function') window.fushiPopupMineEntryByIndex(entryIndex, overrides);
  };
  foot.appendChild(cancel);
  foot.appendChild(confirm);
  card.appendChild(foot);

  function render() {
    const p = window.fushiSentenceContextPreview({ matched: matched });
    const prev = Array.isArray(p.prev) ? p.prev : [];
    const next = Array.isArray(p.next) ? p.next : [];
    const original = typeof p.current === 'string' ? p.current : fushiPageSentence();
    const value = edited === null ? original : edited;
    if (editor.value !== value) editor.value = value;
    renderCurrent(preview, window.fushiMiningDraft.compose(prev, value, next));
    confirm.disabled = !value.trim();
    row.hidden = typeof p.current !== 'string';
    prevPlus.disabled = row.hidden || p.prevAtMax === true;
    prevMinus.disabled = prev.length <= 0;
    nextPlus.disabled = row.hidden || p.nextAtMax === true;
    nextMinus.disabled = next.length <= 0;
  }
  bg.addEventListener('click', function (e) { if (e.target === bg) { fushiWriteSentenceDraft(draft, snap); fushiCloseSentenceContextModal(); } });
  // 模态开着时按键不能漏给宿主页：Netflix/YouTube 把空格/方向键/数字键都绑成播放快捷键，
  // 用户在模态里按 Esc/空格本意是操作模态，不是让视频跳进度。host 在 shadow 之外、
  // document 之前的冒泡路径上，这里截住即可（宿主页 capture 阶段的监听截不住，接受）。
  for (const type of ['keydown', 'keyup', 'keypress']) {
    host.addEventListener(type, function (e) {
      e.stopPropagation();
      if (type === 'keydown' && e.key === 'Escape') {
        fushiWriteSentenceDraft(draft, snap);
        fushiCloseSentenceContextModal();
      }
    });
  }
  host.tabIndex = -1;
  render();
  select(sentencePage);
  (document.fullscreenElement || document.body).appendChild(host);
  fushiCtxModalHost = host;
  try { host.focus(); } catch (_) {}
};

// 制卡上下文的**唯一**解析口：当前字幕行 + 制卡那一刻 + 可裁原始流的身份。
//
// 两个消费者共用这一份：「入队」（`fushiEnqueue`，回放/批量路）与「立即制卡」
// （`bridge-shim.js` 的非队列路）。此前后者自己抄了一份简版——只读 Netflix 的字幕 DOM，
// 读不到就退回**弹窗内选区**。于是任何非 Netflix 的字幕轨（用户外挂字幕、`textTracks`
// 收割、整集拦截）在立即制卡这条路上一律取不到例句：轨明明在 `fushiActiveFullTrack()` 里、
// 面板和覆盖层都在用它，制卡的时候却没人去问。用户在 B 站挂了外挂字幕、制出来的卡没有句子，
// 根因就是这处「同一件事两处各解析一遍，其中一处解析得不对」。
//
// 制卡句附近每一句字幕的起止（视频时间毫秒，已含用户调的时轴偏移），供 `{subtitle-timings}`。
// 前后各放宽一分钟：片段最终区间由录制 / app 端定，那一端再裁。没有整轨时只有当前这一句。
const FUSHI_SUBTITLE_CUE_MARGIN_MS = 60000;
function fushiSubtitleCuesAround(startV, endV, current) {
  const track = typeof window.fushiActiveFullTrack === 'function' ? window.fushiActiveFullTrack() : null;
  const cues = track && Array.isArray(track.cues) && track.cues.length
    ? track.cues : [{ text: current.text, startMs: current.startV, endMs: current.endV }];
  return cues.filter((c) => c && typeof c.text === 'string' && c.text.trim() && c.endMs > c.startMs
      && c.startMs < endV + FUSHI_SUBTITLE_CUE_MARGIN_MS && c.endMs > startV - FUSHI_SUBTITLE_CUE_MARGIN_MS)
    .map((c) => ({ text: c.text.trim(), startMs: Math.round(c.startMs), endMs: Math.round(c.endMs) }));
}

// 返回 `window` 为 null 表示此页此刻没有当前字幕行（普通网页、字幕尚未采到、播放到间隙）。
window.fushiMineContext = function () {
  // TODO-1219 P3：若本次查词来自字幕面板行（fushiPendingCueWindow 非空），用该行整集拦截的精确
  // [startMs,endMs] 窗（稳过 DOM 采样）；否则回落 fushiCurrentCueWindowV 的 DOM 采样窗。
  const cw = fushiPendingCueWindow;
  const pageOrigin = fushiLookupIsPageOrigin();
  // 面板行查词带来的精确窗最强（用户显式点了那一行）；否则按当前播放时间到整轨里查
  // ——此前这里直接回落 DOM 采样窗，整轨明明已在内存里却没人查，画面上直接查词制卡
  // 拿到的一直是抖动窗。整轨查不中（间隙/未到达）才退 DOM 采样。
  // 页面正文里的词（pageOrigin）：没有当前字幕行——例句取页面所在句，不借用此刻的字幕。
  const w = pageOrigin ? null : cw
      ? { text: cw.text || '', startV: cw.startMs, endV: cw.endMs }
      : (fushiFullTrackWindowAt() || fushiCurrentCueWindowV());
  // BUG-1416：**制卡那一刻**的视频时间就地采样并随队列项持久化。用户拍板「按制卡时候的时间来」，
  // 而这是唯一还知道那一刻的地方——之后的回放录制只知道句首，再也拿不回这个时刻。
  // 只在它确实落在本句 cue 窗内才记：面板行查词（fushiPendingCueWindow）可能停在别的句上，
  // 那种时刻不在将要录的片段里，记下来只会让下游取到夹取后的边界帧。null → 下游退句首。
  const nowV = fushiVideoTimeMs();
  const mineAtV =
      (w && nowV !== null && nowV >= w.startV && nowV <= w.endV) ? nowV : null;
  const site = fushiSite();
  const clip = typeof fushiClipSource === 'function' ? fushiClipSource() : null;
  // BUG-676（TODO-1361 ③）：入队即抓当前网飞剧名（此刻在正确剧集页），随卡持久化 → 生成时发给
  // 服务端当 documentTitle（Anki 视频名字段）。YouTube 走服务端解析标题，无需在此抓。
  const documentTitle =
      site === 'netflix' && typeof fushiCardSourceTitle === 'function'
          ? fushiCardSourceTitle()
          : '';
  // 多句合一：草稿选了上下文且整轨能定位当前句 → 合成句（'\n' 连接）+ 时间窗并集。
  // `window`（当前句）保持不变：cueStartMs / mineAtMs / {clip-timestamp} 仍指当前句。
  const composed = fushiComposedContext();
  return {
    // 卡片来源网址：点击那一刻的地址，随队列项冻结（批量生成时早已离开这页）。
    sourceUrl: typeof fushiCardSourceUrl === 'function' ? fushiCardSourceUrl() : '',
    window: w,
    // 主字幕原文（`{primary-subtitle}`，拍板台 design-di6Ket2Np7-web-queue）：这里保留主
    // 字幕流，它就是主字幕；取制卡句时间窗内这条流的原文——多句合一时是合成句，否则是当前
    // 字幕行。没有当前字幕行（普通网页 / 间隙）为空串。副字幕按同一时间窗取交集。
    secondarySubtitle: !pageOrigin && w && typeof window.fushiSecondarySubtitle === 'function'
      ? window.fushiSecondarySubtitle(composed || w) : '',
    primarySubtitle: composed ? composed.sentence : (w ? (w.text || '') : ''),
    subtitleCues: w ? fushiSubtitleCuesAround((composed || w).startV, (composed || w).endV, w) : [],
    site: site,
    clip: clip,
    youtubeId: clip && clip.kind === 'youtube' ? clip.id : null,
    netflixId: clip && clip.kind === 'netflix' ? clip.id : null,
    mineAtV: mineAtV,
    documentTitle: documentTitle,
    contextSentence: typeof fushiSentenceCtx.edited === 'string'
      ? window.fushiMiningDraft.compose(composed ? composed.prev : [], fushiSentenceCtx.edited, composed ? composed.next : [])
      : composed ? composed.sentence : null,
    contextWindow: composed ? { startV: composed.startV, endV: composed.endV } : null,
    // 普通网页的所在句（惰性算，见 fushiPageSentence）。字幕来源都空时才轮到它，
    // 所以有字幕的页面行为逐字不变。
    pageSentence: fushiPageSentence(),
    // 词在页面正文里：bridge-shim 据此让页面句压过字幕来源，且不带字幕剪辑 / 视频帧。
    pageOrigin: pageOrigin,
  };
};
// 上下文草稿入队即清空，按钮状态按当前句身份查询真实队列，不能再用草稿合成句回查。
window.fushiIsEntryQueued = function (fields) {
  if (!fushiQueue.length) return false;
  const ctx = window.fushiMineContext();
  if (!ctx.window) return false;
  const word = fields && (fields.expression || fields.word || fields.term) || '';
  return fushiQueue.some(function (item) {
    const queuedWord = item.fields && (item.fields.expression || item.fields.word || item.fields.term) || '';
    return String(queuedWord) === String(word) && item.site === ctx.site &&
      (item.youtubeId || null) === (ctx.youtubeId || null) &&
      (item.netflixId || null) === (ctx.netflixId || null) &&
      item.cueStartV === ctx.window.startV;
  });
};
// 返回 Promise：只有队列真的写进 chrome.storage.local 才兑现 ok:true（count = 落盘后的长度）；
// 写不进去兑现 { ok:false, reason:'persist-failed' | 'context-invalidated' }。上下文在 await 之前
// 同步取，保证记下的是点击那一刻的句子与时间。
// overwriteNote 非空 = 生成时覆写那张已有的卡，而不是新建。
window.fushiEnqueue = async function (fields, sentence, overwriteNote) {
  const draft = fushiSentenceCtx;
  const ctx = window.fushiMineContext();
  const w = ctx.window;
  if (!w) return { ok: false, reason: 'no-cue' };
  const mineAtV = ctx.mineAtV;
  const site = ctx.site;
  const youtubeId = ctx.youtubeId;
  const netflixId = ctx.netflixId;
  const documentTitle = ctx.documentTitle;
  // 隐身窗口：队列写在磁盘上、之后可能在别的窗口生成，记下来源是隐身的，生成时照样不带标题 /
  // 网址 / 统计身份，也不让 app 按视频 id 查回标题。
  const privateSource = typeof fushiIsPrivateWindow === 'function' && fushiIsPrivateWindow();
  // 统计身份在点击那一刻冻结：批量生成时早已离开这页（反馈 PtsjrnVmH9）。
  let study = null;
  try {
    const tracker = privateSource ? null : window.fushiStudyTracker;
    study = tracker && typeof tracker.identity === 'function' ? tracker.identity() : null;
  } catch (_) { study = null; }
  // 边距与「立即出卡」那条路同源（`fushiClipWindowWithMargin`）——两条路裁的是同一句话，
  // 边距不同步就会出现「B 站点一下的卡开头被切、YouTube 批量的卡不切」。
  // 多句合一：裁切窗取上下文并集（首句起→末句止），句子用合成句；与 app 内
  // `_resolveVideoMiningRange` 同一对换法。
  const clipBase = ctx.contextWindow || w;
  const clipWin = fushiClipWindowWithMargin(clipBase.startV, clipBase.endV);
  const item = {
    id: Date.now() + '-' + Math.random().toString(36).slice(2),
    fields: fields, sentence: ctx.contextSentence || sentence || w.text || '',
    startV: clipWin.startMs, endV: clipWin.endMs,
    // BUG-1416：startV 带了录制头部提前量，不是真句首；静态帧「字幕开头」要的是真句首。
    // BUG-2080：cueEndV 与 cueStartV 成对存下——卡面 `{clip-timestamp}` 要显示的是**字幕窗**，
    // 不是带录制余量的 startV/endV（clipWin）。老队列项没有本字段，发送侧按 null 处理。
    cueStartV: w.startV,
    cueEndV: w.endV,
    mineAtV: mineAtV,
    site: site,
    youtubeId: youtubeId,
    netflixId: netflixId,
    documentTitle: documentTitle,
    ...(ctx.sourceUrl ? { sourceUrl: ctx.sourceUrl } : {}),
    ...(privateSource ? { privateSource: true } : {}),
    // 入队那一刻冻结的主字幕原文（生成时随 /api/mine 的 subtitleTracks 发出）。
    secondarySubtitle: ctx.secondarySubtitle || '',
    primarySubtitle: ctx.primarySubtitle || '',
    subtitleCues: ctx.subtitleCues || [],
    ...(study ? { study: study } : {}),
    ...(overwriteNote ? { overwriteNote: overwriteNote } : {}),
  };
  // TODO-1222：已在队列（同词同句同片）→ 不重复入队，返回 duplicate 让弹窗提示「已在队列中」。
  // 判重同样以 storage 现值为准（镜像可能落后）。
  const key = fushiQueueKey(item);
  let res;
  try {
    res = await fushiQueueMutate((fresh) => {
      if (fresh.some((q) => fushiQueueKey(q) === key)) {
        return { queue: null, result: { ok: true, count: fresh.length, duplicate: true } };
      }
      const next = fresh.concat([item]);
      return { queue: next, result: { ok: true, count: next.length } };
    });
  } catch (e) {
    return {
      ok: false,
      reason: fushiExtensionContextAlive() ? 'persist-failed' : 'context-invalidated',
      error: String((e && e.message) || e),
    };
  }
  void fushiAttachPageClips();
  // 一次性草稿：入队落盘才归零（与 app 内制卡成功后 _miningDraft.clear() 同事件）。
  if (!res.duplicate) fushiWriteSentenceDraft(draft, null);
  return res;
};
// 跨标签/重载同步：storage 变了就刷新内存镜像 + 计数。
try {
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && changes.fushiQueue) {
      fushiQueue = Array.isArray(changes.fushiQueue.newValue) ? changes.fushiQueue.newValue : [];
    }
  });
} catch (_) {}

// TODO-1221：页面右下角制卡队列 chip 已删——队列 UI 统一到浏览器工具栏图标 popup（vendor/action-popup.html）。
// 队列数据仍以 chrome.storage.local 的 fushiQueue 为单一真相源，供图标 popup 读取/删除/生成。
try { fushiQueueLoad(); } catch (_) {}

/**
 * 跟随宿主页配色返回弹窗主题名。
 * @returns {'dark'|'light'}
 */
// 明暗决议统一走 theme.js（扩展设置 extensionTheme：auto 跟随系统 / 显式 light、dark）；
// theme.js 缺席（旧测试壳）退回系统偏好。
function fushiResolveTheme(fallback) {
  if (window.fushiTheme && typeof window.fushiTheme.resolve === 'function') {
    return window.fushiTheme.resolve(fallback);
  }
  if (fallback === 'dark' || fallback === 'light') return fallback;
  return (window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches)
    ? 'dark'
    : 'light';
}

// 外观风格（theme.js extensionStyle：液态玻璃 / M3E）。theme.js 缺席（vm 测试、旧注入顺序）按玻璃。
// 页内 Fushi 浮层（查词弹窗宿主 / toast）据此写 data-style，content.css 里两套外观按它分流。
function fushiExtensionStyle() {
  const t = window.fushiTheme;
  // 缺省 M3E（用户 2026-10-06「浏览器扩展也统一成 m3e」）；只有显式选了液态玻璃才走玻璃。
  return t && t.style === 'glass' ? 'glass' : 'm3e';
}

// ── Netflix 回放录制（DRM）：由 content 驱动，capture 经 background/offscreen（beginClip/endClip）──
let fushiNfBatchRunning = false;

// 生成本剧集的项：逐句 seek 到句首 → 播放到字幕变化(=本句结束) → 停录 → 送服务端整段裁 [0,时长]
// 转 GIF+音频。整场用注入 CSS 藏字幕轨(GIF 不烧字幕，且能扛 Netflix 换节点)+藏鼠标。不停录屏
// （跨集续用，由 nfFinish 收尾）。只移除成功的本集项。
async function fushiRunNetflixBatch(introGate) {
  const nfId = fushiNetflixId();
  // TODO-1217：按视频时间升序，逐句 seek 单调前进（乱序会往回跳，放大抖动）。filter 已产生新数组，
  // sort 不影响作为跨标签真相源的 fushiQueue。
  const items = fushiQueue
    .filter((q) => q.site === 'netflix' && q.netflixId === nfId && window.fushiQueueItemPending(q))
    .sort((a, b) => (a.startV || 0) - (b.startV || 0));
  if (!items.length) return;
  // BUG-2170：片头分级提示窗内的句直接放弃（理由见 fushiSplitNetflixIntroOverlayItems）。
  const introSplit = fushiSplitNetflixIntroOverlayItems(items, introGate);
  const recordable = introSplit.recordable;
  const introSkipped = introSplit.skipped.length;
  if (!recordable.length) { fushiToastNetflixIntroSkipped(introSkipped); return; }
  const v = document.querySelector('video');
  if (!v) return;
  // TODO-1175：记录批量前的播放位置/态，批量结束（成功或异常）后都回到这里、恢复原播放/暂停态。
  const resumeAt = v.currentTime;
  const wasPlaying = !v.paused;
  const hideStyle = document.createElement('style');
  hideStyle.id = 'fushi-nf-hide-sub';
  // TODO-1216：藏字幕轨（GIF 不烧字幕）+ 藏 Netflix 控制/进度条——逐句 seek 与结尾 pause 会强制
  // Netflix 显控制条，落在录制窗会被录进 clip。多选择器兜底 Netflix 改类名（同下方字幕兜底策略）。
  hideStyle.textContent =
    // 原生 Side Panel 不属于标签页录制画面；这里只隐藏仍位于网页内的字幕覆盖层与拖放提示。
    // TODO-1270 Bug B：Fushi 自己的「生成中」浮层(#fushi-toast)也在被 tabCapture 录进 GIF
    // （用户报「底部生成中条送给了网飞」）→ 整场批量期间一并隐藏，进度改由扩展图标红点徽标传达。
    '.player-timedtext,#fushi-subtitle-overlay,#fushi-subtitle-drop-hint,#fushi-toast{visibility:hidden!important}' +
    // TODO-1270 Bug B：Netflix 自己的返回按钮(左上)+举报旗帜(右上)是顶部控制层，逐句 seek/pause
    // 会强制其显示 → 落进录制窗。底部控制条之外再隐藏顶部返回/举报容器（多选择器兜底改类名）。
    '.watch-video--bottom-controls-container,.PlayerControlsNeo__layout,' +
    '.watch-video--back-container,[data-uia="control-back"],[data-uia="back-to-browse"],' +
    // 举报旗帜的真实容器 = .watch-video--flag-container（见本文件取词兜底覆盖层清单）。
    '.watch-video--flag-container,[data-uia="player-report-a-problem"],[data-uia="report-a-problem-link"],' +
    '[data-uia="controls-standard"]{opacity:0!important;visibility:hidden!important}' +
    // BUG-2170：片头年龄分级/成熟度 overlay 也必须在**录制作用域**藏。常驻隐藏（TODO-1391）
    // 受用户开关 netflixHideNextEpisode 门控——用户为了留住 Netflix 的「下一集」按钮把它关掉时，
    // 分级提示就会照录进卡片。录制期无条件藏，用户可见作用域仍归那个开关管。与本 style 同策
    // 用 visibility/opacity（不用 display:none，理由见本文件字幕隐藏那节）。
    // BUG-2260：2026-09-08 实测 Netflix 当前 DOM 是 .watch-video--advisories-container
    // （见 fushiNetflixNextEpisodeSelectors 注释），旧 evidence/maturity 选择器全部失配。
    '.watch-video--advisories-container,[class*="watch-video--advisories"],' +
    '.watch-video--evidence-overlay-container,' +
    '[class*="watch-video--maturity-rating"],.watch-video [data-uia*="maturity"],' +
    '.watch-video [class*="maturity-rating"]{opacity:0!important;visibility:hidden!important}';
  try { document.head.appendChild(hideStyle); } catch (_) {}
  // TODO-1219 P3：撤销字幕面板对播放器的推挤（video 恢复全宽），否则录制画面右侧带面板留出的
  // 黑边。面板此刻已被 hideStyle 隐藏；这里只还原播放器宽度。finally 里 hideStyle.remove() 后重挂。
  try { if (typeof window.fushiSubtitlePanelSuspendPush === 'function') window.fushiSubtitlePanelSuspendPush(); } catch (_) {}
  const prevCursor = document.body.style.cursor;
  document.body.style.cursor = 'none';
  // 放弃的句按失败计入总账（BUG-675 的教训：跳过必须可见可清点，不能静默消失）。
  let done = 0, fail = introSkipped, unconfigured = 0;
  let unconfiguredNotice = null;
  const okIds = [];
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const seekTo = (sec) => new Promise((resolve) => {
    const ms = Math.max(0, Math.round(sec * 1000));
    let settled = false;
    const finish = () => {
      if (settled) return; settled = true;
      try { v.removeEventListener('seeked', onSeeked); } catch (_) {}
      try { window.removeEventListener('message', onMsg); } catch (_) {}
      resolve();
    };
    // TODO-1217：落点接近目标才算完成，避免上一次滞后的 seeked 事件提前满足本次 seek。
    const onSeeked = () => { if (Math.abs(v.currentTime * 1000 - ms) < 400) finish(); };
    const onMsg = (e) => { if (e.source === window && e.data && e.data.__fushiNf === 'seekDone') finish(); };
    v.addEventListener('seeked', onSeeked);
    window.addEventListener('message', onMsg);
    // 走 Netflix 官方播放器 API seek（主世界 netflix-bridge.js 执行），不改 currentTime → 不触发 M7375。
    try { window.postMessage({ __fushiNf: 'seek', ms: ms }, '/'); } catch (_) {}
    setTimeout(finish, 5000); // 兜底：seeked / seekDone 都不来也继续
  });
  try {
    for (const q of recordable) {
      let began = false; // beginClip 是否成功（决定 finally 是否需要收口 recorder）
      let cls = 'retry';
      let outcome = null; // 服务端答复后的完整分类（录制环节失败时为 null，不计入该项）
      try {
        const targetSec = Math.max(0, q.startV / 1000);
        await seekTo(targetSec);
        // TODO-1361 ⑤（BUG-685 seek-in-then-out 跳卡根因）：seek 落点后先确认 seek 真落到 <video>
        // 元素层再开录。bridge 的 seekDone 只据 Netflix 播放器 API getCurrentTime 判定，MSE 下
        // <video> 元素可能仍在 seeking / 停在旧位；不确认就 pause/play 会停在旧位、录错内容或空录。
        // 暂停态等落定不推进 currentTime、不吃入队预留的 200ms 头部提前量（seek 目标本就是 cueStart-200）。
        try { v.pause(); } catch (_) {}
        await fushiWaitForSeekSettled(v, targetSec, 4000);
        // TODO-1335 ④：落点后**先等缓冲就绪再开录**（readyState>=HAVE_FUTURE_DATA=3），暂停态等不推进
        // currentTime → 不吃头部提前量，也不把 stall 冻结帧录进 clip（offscreen 墙钟时长照走 → 虚长）。
        await fushiWaitForBuffered(v, 3000);
        // TODO-1361 ⑤（BUG-685）：以「currentTime 真正前进」为唯一判据有界等视频开录，期间反复补 play()。
        // 旧实现只在固定 480ms（8×60ms）后单看一次 v.paused 就判跳——但 v.paused===false 不等于在播
        // （可能仍 seeking 冻结），且 Netflix seek→恢复播放耗时多变，480ms 常不够 → 本可录的句被误判
        // 「暂停」立即 seek 走（用户报「跳转过去以后马上跳转走了、根本没制卡」根因）。改为轮询到视频真
        // 前进才开录；到 4s 上界仍推不动才按失败计（真 DRM/网络/自动播放失败，留队可重试，BUG-675 清点
        // 不变），不再因 seek→播放时序把本可录的句误跳。
        const advancing = await fushiWaitForPlaying(v, 4000);
        if (!advancing) { fail++; window.fushiToast(fushiTr('gen_progress', { done: done + fail, total: items.length }), true); continue; }
        // BUG-1416：实测片段的**时间基锚点**（clip t=0 对应的视频时间）。绝不能假设它等于
        // 本句 seek 目标——上面的 waitForSeekSettled/waitForBuffered/waitForPlaying（40ms 轮询、
        // 要求 currentTime 真前进 20ms 以上）加这一次 IPC 往返，都在推进视频时间。
        // recorder.start() 必落在「发消息」与「收到 ack」之间，故真锚点必在 [before, after] 内：
        // 取中点，误差上界 = 半个区间，随请求下发供服务端写进诊断日志（可观测，不靠猜）。
        const anchorBeforeV = fushiVideoTimeMs(v);
        const beginResp = await chrome.runtime.sendMessage({ target: 'offscreen', type: 'beginClip' });
        const anchorAfterV = fushiVideoTimeMs(v);
        began = !!(beginResp && beginResp.ok);
        if (!began) { fail++; window.fushiToast(fushiTr('gen_progress', { done: done + fail, total: items.length }), true); continue; }
        // BUG-2192：录制那一刻可见视频画面占视口的比例矩形（null = 铺满/算不出 → 服务端不裁）。
        // 必须在**这一刻**算：批量回放期间用户可能改窗口大小/进出全屏，片段是此刻的视口。
        const clipCrop = (typeof fushiVideoCropFraction === 'function')
          ? fushiVideoCropFraction(v, window.innerWidth, window.innerHeight) : null;
        const anchorV = (anchorBeforeV === null || anchorAfterV === null)
          ? null
          : Math.round((anchorBeforeV + anchorAfterV) / 2);
        const anchorUncertaintyMs = (anchorBeforeV === null || anchorAfterV === null)
          ? null
          : Math.round(Math.abs(anchorAfterV - anchorBeforeV) / 2);
        // 本句结束判据：字幕文本变成别的/清空（≠ 这一句），且已过句首 0.4s。refText 用入队时存的整句
        // 文本，比「播放时现采样」稳（避免字幕还没渲染时采到空 → 判据失效整段录到超时）。
        // seek 后字幕要零点几秒才重新渲染：**先等本句字幕真正出现**（过句首 0.3s 后第一段非空字幕
        // 作参照 ref），**再**录到字幕变成别句(=本句结束)才停。不能一开始就比 refText——seek 后先采到
        // 的是残留/空字幕，会被误判成「已结束」→ 录一瞬就停（用户报「一下就停了」根因）。
        // hardEnd 只是字幕检测失效（字幕关/相邻同文本）时的安全上限。
        // TODO-1364：字幕清空/变句 = Netflix 字幕 **display end**，常早于本句 **语音 end**；且入队窗
        // 的 200ms 尾部预留（q.endV = cueEnd+200）在回放录制侧从未被消费（见 fushiCurrentCueWindowV
        // 注释「Netflix 回放时会按字幕变化重新定 end」），录制侧只保头部 200ms、从不补尾 → 检测到句末
        // 就立即 pause+endClip 会截掉尾段音频（用户报「音频少了后面一段」根因）。修复：检测到句末后不
        // 立即停，再多录一段尾部余量（与 200ms 头部提前量对称、略放宽以覆盖字幕清空后的残余语音）再停。
        const startSec = Math.max(0, q.startV) / 1000;
        const hardEnd = startSec + 12; // 12s 硬上限
        const deadline = Date.now() + 16000;
        const kNfClipTailPadSec = 0.35; // 句末尾部余量（秒）：覆盖字幕 display end 之后的残余语音，防截尾
        let ref = '';
        let endAtSec = 0; // 检测到句末后的目标停录视频时间（= 句末视频时间 + 尾部余量）；0 = 尚未到句末
        while (v.currentTime < hardEnd && Date.now() < deadline) {
          await sleep(120);
          const nowText = fushiSubtitleTextNow();
          if (!ref) {
            if (nowText && v.currentTime > startSec + 0.3) ref = nowText; // 抓到本句字幕作参照
            continue;
          }
          if (!endAtSec) {
            if (nowText !== ref) endAtSec = v.currentTime + kNfClipTailPadSec; // 句末：再录一段尾部余量
            continue;
          }
          if (v.currentTime >= endAtSec) break; // 尾部余量录满 → 停录（尾段音频完整）
        }
        try { v.pause(); } catch (_) {}
        const clip = await chrome.runtime.sendMessage({ target: 'offscreen', type: 'endClip' });
        began = false; // 已正常收口，finally 不再重复 endClip
        if (clip && clip.ok && clip.clipBase64) {
          outcome = await new Promise((resolve) => {
            chrome.runtime.sendMessage(
              // BUG-676（TODO-1361 ③）：带上入队时抓的剧名；旧队列项无则录制时现抓（此刻正在目标集页）。
              { type: 'mineClip', fields: q.fields, sentence: q.sentence, clipBase64: clip.clipBase64, clipDurationMs: clip.clipDurationMs,
                // BUG-2192：可见画面比例矩形，服务端据此裁掉播放器黑边。
                clipCrop: clipCrop,
                // BUG-1416：静态帧模式要「制卡那一刻」的帧，服务端据这三个视频时间换算片段内偏移。
                clipAnchorMs: anchorV, clipAnchorUncertaintyMs: anchorUncertaintyMs,
                cueStartMs: (typeof q.cueStartV === 'number' ? q.cueStartV : null),
                // BUG-2080：卡面时间窗（字幕窗，非录制余量窗）。老队列项缺 cueEndV → null，
                // 服务端 `?? 0` 回落成 0/0，`formatClipTimestamp` 渲染成空串（旧行为）。
                clipStartMs: (typeof q.cueStartV === 'number' ? q.cueStartV : null),
                clipEndMs: (typeof q.cueEndV === 'number' ? q.cueEndV : null),
                mineAtMs: (typeof q.mineAtV === 'number' ? q.mineAtV : null),
                // 入队时冻结的主字幕原文（旧队列项没有 → 不发）。
                secondarySubtitle: q.secondarySubtitle || '',
                primarySubtitle: q.primarySubtitle || '',
                subtitleCues: q.subtitleCues || [],
                // 入队时冻结的统计身份；旧队列项没有 → background 按本标签页正在统计的视频认。
                ...(q.study ? { study: q.study } : {}),
                ...(q.overwriteNote ? { overwriteNote: q.overwriteNote } : {}),
                ...(q.sourceUrl ? { sourceUrl: q.sourceUrl } : {}),
                privateSource: q.privateSource === true,
                documentTitle: q.documentTitle || (typeof fushiCardSourceTitle === 'function' ? fushiCardSourceTitle() : '') },
              (resp) => {
                try { if (chrome.runtime.lastError) return resolve(null); } catch (_) { return resolve(null); }
                resolve(fushiClassifyMineResp(resp));
              });
          });
          if (outcome) cls = outcome.cls;
        }
      } catch (_) {
        // 录制期异常：不吞进「下一句」，交给 finally 收口 recorder，本句按失败计（下方 else fail++）。
      } finally {
        // V16#2/#3：beginClip 成功但正常路径未走到 endClip（异常/中途 return）→ 这里必收口，
        // 否则 offscreen 录制器泄漏，下一句 beginClip 覆盖 recorder → 旧 MediaRecorder 成孤儿仍占流（状态叠加根因）。
        if (began) {
          try { v.pause(); } catch (_) {}
          try { await chrome.runtime.sendMessage({ target: 'offscreen', type: 'endClip' }); } catch (_) {}
        }
      }
      if (cls === 'done') { done++; okIds.push(q.id); }
      else {
        fail++;
        // 自带说明的（fushi_server）收尾时按它的说明报，不套「去 Fushi 里配 Anki」。
        if (cls === 'unconfigured' && outcome.notice) unconfiguredNotice = outcome.notice;
        else if (cls === 'unconfigured') unconfigured++;
        else if (outcome) await fushiRecordQueuedFailure(q.id, outcome);
      }
      window.fushiToast(fushiTr('gen_progress', { done: done + fail, total: items.length }), true);
    }
  } finally {
    // V16#3：无论批量循环正常结束还是中途抛错，都必还原隐藏字幕的样式 + 光标，绝不把
    // cursor:none / 藏字幕样式泄漏到用户可见界面（循环外抛异常留可见副作用的根因）。
    try { hideStyle.remove(); } catch (_) {}
    // TODO-1219 P3：录制结束（成功或异常）后重挂面板推挤，播放器回到收窄态、面板重新贴右显示。
    try { if (typeof window.fushiSubtitlePanelResumePush === 'function') window.fushiSubtitlePanelResumePush(); } catch (_) {}
    document.body.style.cursor = prevCursor;
    // TODO-1175/1217：仅当批量前正在播放时才回原位并续播（暂停态制卡不回跳，消除「跳过去又秒挑
    // 回来」的刺眼跳动）；批量前是暂停态则停在当前句、不回跳。
    if (wasPlaying) {
      try { await seekTo(resumeAt); } catch (_) {}
      try { await v.play(); } catch (_) {}
    }
  }
  await fushiRemoveQueued(okIds);
  fushiToastNetflixIntroSkipped(introSkipped);
  if (unconfigured > 0 && typeof window.fushiToast === 'function') {
    window.fushiToast(fushiTr('gen_partial_anki_unconfigured_kept', { kept: fail }));
  } else if (unconfiguredNotice && typeof window.fushiToast === 'function') {
    window.fushiToast(unconfiguredNotice);
  }
}

// TODO-1335 ④：等 video 在当前播放点缓冲就绪（readyState>=HAVE_FUTURE_DATA=3，可从该点顺畅
// 前进）。用于 seek 后、开录前的缓冲门（暂停态调用 → currentTime 不推进 → 不吃头部提前量）。
// maxMs 上界兜底：弱网/受阻迟迟不就绪时也继续（退化到旧行为，绝不无限等卡死批量）。
function fushiWaitForBuffered(v, maxMs) {
  return new Promise((resolve) => {
    if (!v || v.readyState >= 3) { resolve(); return; }
    const deadline = Date.now() + (maxMs || 3000);
    const tick = () => {
      if (!v || v.readyState >= 3 || Date.now() >= deadline) { resolve(); return; }
      setTimeout(tick, 80);
    };
    setTimeout(tick, 80);
  });
}

// TODO-1361 ⑤（BUG-685）：有界等 <video> 元素层 seek 真正落定——currentTime 逼近目标且不再
// seeking。bridge 的 seekDone 只据 Netflix 播放器 API getCurrentTime 判定，MSE 下 <video> 元素可能滞后
// （仍 seeking / 停在旧位）；不等它落定就 pause/play 会停在旧位、录错内容或空录。maxMs 上界兜底：
// 迟迟不落定也继续（退化到旧行为，绝不无限等卡死批量）。
function fushiWaitForSeekSettled(v, targetSec, maxMs) {
  return new Promise((resolve) => {
    if (!v) { resolve(); return; }
    const deadline = Date.now() + (maxMs || 4000);
    const tick = () => {
      if (!v || Date.now() >= deadline) { resolve(); return; }
      // seeking 结束且 currentTime 落在目标 0.5s 内 = <video> 层已真正重定位到本句起点。
      if (!v.seeking && Math.abs(v.currentTime - targetSec) < 0.5) { resolve(); return; }
      setTimeout(tick, 80);
    };
    tick(); // 已落定则同步返回，正常句零额外延迟
  });
}

// TODO-1361 ⑤（BUG-685）：有界等 video 真正在播放并前进（currentTime 相对开录基线单调增长），
// 期间反复补发 play() 抵抗自动播放拦截 / Netflix 播放器状态机暂态回暂停。返回 true=已前进、可录；
// false=到 maxMs 上界仍推不动（真失败，交调用方按失败计、留队重试）。判据用「currentTime 是否前进」
// 而非「v.paused」——v.paused===false 不等于在播（seek 后可能仍 seeking 冻结），这是旧 480ms 单快照
// gate 把本可录的句误跳的根因。
function fushiWaitForPlaying(v, maxMs) {
  return new Promise((resolve) => {
    if (!v) { resolve(false); return; }
    const deadline = Date.now() + (maxMs || 4000);
    const base = v.currentTime; // 开录基线（此刻暂停在 seek 落点）
    const tick = async () => {
      if (!v) { resolve(false); return; }
      if (v.paused) { try { await v.play(); } catch (_) {} }
      if (!v.paused && v.currentTime > base + 0.02) { resolve(true); return; } // 真前进了 → 可录
      if (Date.now() >= deadline) { resolve(false); return; }
      setTimeout(tick, 40);
    };
    tick();
  });
}

// ── BUG-2170：站点开头的年龄分级/成熟度提示窗 ────────────────────────────────
// Netflix 每集开播时会在画面左上角显示数秒年龄分级 overlay（"RATED 13+ / 暴力, 自杀"）。
// 批量制卡录的是 tabCapture 的**合成后标签页画面**，落在这一窗内的 clip 会把提示烧进卡片
// （用户报「切集后的卡片图是分级提示」）。
//
// 第一道防线是常驻 CSS 隐藏（TODO-1391，style id fushi-nf-hide-next），但它 ① 受用户开关
// netflixHideNextEpisode 门控——想留住 Netflix 的「下一集」按钮就会把分级 overlay 一起放出来；
// ② 选择器按 Netflix 类名匹配，站点改哈希类名就整条静默失效。录制侧不能拿它当保证，故这里
// 再加一道**与选择器无关**的时间门：不把这一窗播过去就不开录。
//
// kNfIntroOverlaySec 是本模块唯一的经验值（提示实测存活数秒，取整留余量）：调大更保守
// （更多片头句被放弃），调小则提示可能又被录进卡片。
const kNfIntroOverlaySec = 8;

// 有界等：让本集真正**向前播过**分级提示窗再返回。两点讲究：
//   · 判据是**播放推进量**而不是墙钟——提示随本集开播出现，只有真把这段播过去才过期，
//     暂停干等不算；
//   · 用「相对开始等待时的推进量」而不是绝对位置——Netflix 从中途续播时提示照样在开播那几秒
//     出现，只看绝对位置会让续播集直接放行。
// 期间反复补 play() 抵抗自动播放拦截 / 播放器状态机暂态回暂停（与 fushiWaitForPlaying 同策）。
// 返回 true=已播过窗；false=到 maxMs 上界仍没播过（真 DRM/弱网推不动），调用方按旧行为继续，
// 绝不无限等卡死批量。
function fushiWaitPastNetflixIntroOverlay(v, maxMs) {
  return new Promise((resolve) => {
    const base = v ? v.currentTime : 0;
    if (!v) { resolve({ ok: false, ran: false, base: base }); return; }
    const deadline = Date.now() + (maxMs || 20000);
    const tick = () => {
      if (!v) { resolve({ ok: false, ran: true, base: base }); return; }
      if (v.currentTime - base >= kNfIntroOverlaySec) {
        resolve({ ok: true, ran: true, base: base });
        return;
      }
      if (Date.now() >= deadline) {
        resolve({ ok: false, ran: true, base: base });
        return;
      }
      // 绝不对 play() 的返回值使用 await：媒体永远不就绪时（DRM 授权卡住、弱网 stall）它返回的
      // promise 可以无限期 pending，既不 resolve 也不 reject。await 一挂，tick 链
      // 就断了，setTimeout 永不排期，外层 Promise 永不 settle —— 上界形同虚设，
      // 整批批量卡死在这里，fushiNfBatchRunning 连 finally 都到不了，此后任何图标
      // 点击都被重入锁挡掉，只能刷页面。上界只能由 setTimeout 链决定。
      if (v.paused) {
        try {
          const played = v.play();
          if (played && typeof played.catch === 'function') {
            played.catch(() => {});
          }
        } catch (_) {}
      }
      setTimeout(tick, 120);
    };
    tick();
  });
}

// 落在提示窗内的队列项没有「先播过去再回来录」的余地——回跳就跳回窗内，提示照录。故按用户
// 决策**放弃**这些句：不 seek、不录、也不从队列删（用户排的卡不静默丢，仍可手动制卡），
// 结尾单独告知。纯函数，与 DOM / 录制无关，可直接单测。
function fushiSplitNetflixIntroOverlayItems(items, gate) {
  const all = items || [];
  // 门没跑（fromLoad=false，页面早已开播多时、提示不在），或门确认已经把提示播过去
  // 了 —— 两种情况都一张不放弃。
  //
  // 原实现无条件按**绝对位置** [0, 8s) 砍，与门自己的模型直接冲突：门等的是「相对
  // 开始等待时的推进量」，理由写在门上方——「Netflix 从中途续播时提示同样在开播那
  // 几秒出现，只看绝对位置会让续播集直接放行」。两个模型只可能对一个：
  //   · 按门的模型（提示绑开播、会话级），门播过去之后提示已过期，一张都不该丢；
  //   · 按绝对位置模型，从 600s 续播时提示窗在 [600,608]，而名单砍的是 [0,8]，
  //     砍的区间和它没有任何交集——既没保护到什么，又确定性丢卡。
  // 更糟的是原实现跑在 fromLoad=false 上（门明确不挂那条路径）：用户在片头 5 秒处
  // 排了卡、看到一半点图标就地生成，那些卡会被反复放弃、永远生成不出来，而结尾还
  // 告诉他「可再点生成重试」——一个永远兑现不了的承诺。
  //
  // 现在只保留唯一站得住的一档：门跑了、但到上界仍没把提示播过去（DRM/弱网推不动），
  // 此时无法确认提示已消失，才按门实际观察到的窗口 [base, base+窗) 保守放弃。
  if (!gate || !gate.ran || gate.ok) {
    return { skipped: [], recordable: all.slice() };
  }
  const introMs = kNfIntroOverlaySec * 1000;
  const from = (gate.base || 0) * 1000;
  const to = from + introMs;
  const skipped = [];
  const recordable = [];
  for (const q of all) {
    const at = (q && q.startV) || 0;
    if (at >= from && at < to) skipped.push(q);
    else recordable.push(q);
  }
  return { skipped: skipped, recordable: recordable };
}

function fushiToastNetflixIntroSkipped(n) {
  if (!n || typeof window.fushiToast !== 'function') return;
  window.fushiToast('✗ ' + fushiTr('gen_nf_intro_skipped', { n, sec: kNfIntroOverlaySec }));
}

// 等 Netflix 播放器就绪（切集后 video 需时间加载）。
async function fushiWaitForPlayer(timeoutMs) {
  const deadline = Date.now() + (timeoutMs || 20000);
  while (Date.now() < deadline) {
    const v = document.querySelector('video');
    if (v && v.readyState >= 2) return v;
    await new Promise((r) => setTimeout(r, 300));
  }
  return document.querySelector('video');
}

// 跨剧集批量状态机：每次页面(重)注入或状态变 active 后检查——当前是目标集就「等就绪→开录→回放本集
// →停录→跳下一集」；不是目标集(切集重载后)就导航过去。**开录只在到位后**、**跳集前先停录** →
// 录屏绝不在「播放器全新加载」那一刻活着 → 避开 M7375。状态在 storage，跨导航/SW 休眠都存活。防重入。
async function fushiMaybeResumeNetflixBatch(fromLoad) {
  if (fushiNfBatchRunning) return;
  fushiNfBatchRunning = true; // 同步置位（任何 await 前）：堵 setTimeout 与 storage 事件的重入 TOCTOU
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  try {
    if (!fushiExtAlive() || fushiSite() !== 'netflix') return;
    let st;
    try { st = (await chrome.storage.local.get(['fushiNfBatch'])).fushiNfBatch; } catch (_) { return; }
    if (!st || !st.active) return;
    if (!st.episodes || !st.episodes.length) { // 旧格式残留 → 清
      try { chrome.runtime.sendMessage({ type: 'nfFinish' }); } catch (_) {}
      return;
    }
    const target = st.episodes[st.idx];
    if (fushiNetflixId() !== target) {
      // 还没到目标集：只有真实页面加载(fromLoad)才驱动导航+计数（storage 变化触发的不导航，免风暴）。
      // 连 4 次真实加载都到不了目标集 → 放弃收尾，绝不无限重载。
      if (!fromLoad) return;
      const attempts = (st.navAttempts || 0) + 1;
      if (attempts > 4) {
        window.fushiToast('✗ ' + fushiTr('gen_nf_episode_unreachable', { id: target }));
        try { chrome.runtime.sendMessage({ type: 'nfFinish', originalUrl: st.originalUrl }); } catch (_) {}
        return;
      }
      try { await chrome.storage.local.set({ fushiNfBatch: { active: true, episodes: st.episodes, idx: st.idx, originalUrl: st.originalUrl, navAttempts: attempts } }); } catch (_) {}
      try { chrome.runtime.sendMessage({ type: 'nfNavigate', url: 'https://www.netflix.com/watch/' + target }); } catch (_) {}
      return;
    }
    // 到了目标集：等播放器就绪 → 稳一下 → 开录（此时才开，避开加载中录屏）→ 回放本集队列项 → 停录。
    window.fushiToast(fushiTr('gen_nf_auto_progress', { index: st.idx + 1, total: st.episodes.length }), true);
    await fushiWaitForPlayer(20000);
    if (!document.querySelector('video')) {
      try { chrome.runtime.sendMessage({ type: 'nfFinish', originalUrl: st.originalUrl }); } catch (_) {}
      window.fushiToast('✗ ' + fushiTr('gen_nf_player_not_ready'));
      return;
    }
    await sleep(800); // 给播放器/DRM 授权稳一下再开录
    // BUG-2170：只有真实页面加载（切集 / 首次打开该集）才会撞上片头分级 overlay——就地续跑
    // （fromLoad=false，用户看到一半点生成）时页面早已开播多时、提示不在，白等还会把用户的
    // 播放位置往前推。故这道门只挂在 fromLoad 上，且必须排在 nfEnsureCapture **之前**：
    // 录制器根本不在提示窗内开着。
    const introGate = fromLoad
      ? await fushiWaitPastNetflixIntroOverlay(document.querySelector('video'), 20000)
      : null;
    try { await chrome.runtime.sendMessage({ type: 'nfEnsureCapture' }); } catch (_) {}
    await fushiRunNetflixBatch(introGate); // v34 就地 API-seek 回放本集队列项（内部按当前 netflixId 过滤 + 移除成功）
    try { await chrome.runtime.sendMessage({ type: 'nfStopCapture' }); } catch (_) {} // 跳集前必停录
    const next = st.idx + 1;
    if (next < st.episodes.length) {
      // 前进下一集：新对象不带 navAttempts → 下一集从 0 计数。
      try { await chrome.storage.local.set({ fushiNfBatch: { active: true, episodes: st.episodes, idx: next, originalUrl: st.originalUrl } }); } catch (_) {}
      try { chrome.runtime.sendMessage({ type: 'nfNavigate', url: 'https://www.netflix.com/watch/' + st.episodes[next] }); } catch (_) {}
    } else {
      try { chrome.runtime.sendMessage({ type: 'nfFinish', originalUrl: st.originalUrl }); } catch (_) {}
      // BUG-675（TODO-1361 ②）：录制失败的卡片留在队列（未丢失），但旧实现一律报「✓ 全部完成」
      // 掩盖了被跳过的卡，用户以为都生成了。批量结束时清点本次剧集仍残留的网飞待生成项，>0 就明确
      // 告知「N 张录制失败未生成，可再点生成重试」，把静默跳过变成可见可重试。
      let fushiRemainingNf = 0;
      try {
        const fushiGot = await chrome.storage.local.get(['fushiQueue']);
        const fushiQ = Array.isArray(fushiGot.fushiQueue) ? fushiGot.fushiQueue : [];
        fushiRemainingNf = fushiQ.filter(
            (it) => it && it.site === 'netflix' && st.episodes.indexOf(it.netflixId) >= 0 &&
              window.fushiQueueItemPending(it)).length;
      } catch (_) {}
      if (fushiRemainingNf > 0) {
        window.fushiToast('✓ ' + fushiTr('gen_nf_done_with_failures', { n: fushiRemainingNf }));
      } else {
        window.fushiToast('✓ ' + fushiTr('gen_nf_all_done'));
      }
    }
  } finally {
    // V16 遗留缺口：跳集前停录（第 449 行）在正常路径；若 fushiRunNetflixBatch 抛错
    // 向上传播，该行被跳过 → offscreen 的 MediaStream 不释放、继续录，随后切集导航就
    // 变成「加载中录屏」(M7375) + 流泄漏。故在 finally 里兜底停录（stopTabCapture 幂等，
    // 正常路径已停时重复调用无害）。
    try { await chrome.runtime.sendMessage({ type: 'nfStopCapture' }); } catch (_) {}
    fushiNfBatchRunning = false;
  }
}

chrome.runtime.onMessage.addListener((msg) => {
  if (!msg) return;
  // background 推来的提示（YouTube 批量制卡进度/结果在 service worker 里跑，借当前页显示）。
  if (msg.type === 'fushiToastMsg' && typeof window.fushiToast === 'function') {
    window.fushiToast(msg.text, !!msg.sticky, !!msg.openSettings);
  }
});
// 图标点击设 fushiNfBatch(active) → storage 变化触发就地续跑(本页无重载,fromLoad=false 不导航);
// 切集重载后由 setTimeout(fromLoad=true) 驱动导航到目标集。
try {
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && changes.fushiNfBatch) {
      const nv = changes.fushiNfBatch.newValue;
      if (nv && nv.active) fushiMaybeResumeNetflixBatch(false);
    }
  });
} catch (_) {}
try { setTimeout(function () { fushiMaybeResumeNetflixBatch(true); }, 1500); } catch (_) {}

// ── BUG-674（TODO-1361 ①）+ BUG-702（TODO-1391）：隐藏网飞自己的干扰性播放器 UI ──
// 纯视觉：只注入 CSS 隐藏 Netflix 自己的 seamless「下一集」按钮 + 剧末续播卡 + 剧集开头左上角的
// 年龄分级/成熟度评级 overlay（TODO-1391：制卡录制会把它录进卡片截图/gif），绝不碰 DRM/seek/自动
// 切集计时器（不改变播放行为）。由 options 开关 netflixHideNextEpisode 门控——缺省=隐藏（用户诉求），
// 仅在显式存 false 时才显示；storage.onChanged 实时生效。CSS 规则常驻，Netflix 重建元素也照样命中。
const FUSHI_NF_HIDE_NEXT_ID = 'fushi-nf-hide-next';
function fushiNetflixNextEpisodeSelectors() {
  return [
    '[data-uia="next-episode-seamless-button"]',
    '[data-uia="next-episode-seamless-button-draining"]',
    '[data-uia="watch-video-post-play-back-to-browse"]',
    '.watch-video--evidence-overlay-container',
    '.nfp.PostPlay',
    // TODO-1391 / BUG-702：剧集开头左上角短暂显示的年龄分级/成熟度评级 overlay。
    // 播放器作用域（watch-video--maturity-rating 前缀 + .watch-video 后代），不误伤浏览页评级角标；
    // class*= / data-uia*= 子串匹配兜住 Netflix 的哈希类名变体。
    '[class*="watch-video--maturity-rating"]',
    '.watch-video [data-uia*="maturity"]',
    '.watch-video [class*="maturity-rating"]',
    // BUG-2260：2026-09-08 登录态 WebView2 探针实测，Netflix 当前分级提示 DOM 为
    //   div.watch-video--advisories-container > div.advisory-container > div.advisory >
    //   [data-uia="advisory-content"] > h4.advisory-header("RATED 7+")
    // 上面 evidence/maturity 三组选择器一个都不再命中（静默失效，用户截图「RATED 13+ / 暴力, 自杀」
    // 照旧出现）。子串匹配兜住哈希类名变体；旧选择器保留作 Netflix 回滚时的兜底。
    '.watch-video--advisories-container',
    '[class*="watch-video--advisories"]',
  ];
}
function fushiApplyNetflixNextEpisodeHiding(hide) {
  if (fushiSite() !== 'netflix') return;
  const existing = document.getElementById(FUSHI_NF_HIDE_NEXT_ID);
  if (!hide) { if (existing) { try { existing.remove(); } catch (_) {} } return; }
  if (existing) return;
  const style = document.createElement('style');
  style.id = FUSHI_NF_HIDE_NEXT_ID;
  style.textContent =
      fushiNetflixNextEpisodeSelectors().join(',') + '{display:none!important}';
  try { (document.head || document.documentElement).appendChild(style); } catch (_) {}
}
function fushiReadNextEpisodeHide() {
  try {
    chrome.storage.local.get(['netflixHideNextEpisode'], (r) => {
      fushiApplyNetflixNextEpisodeHiding(FUSHI_CS_SETTINGS.toggle(r, 'netflixHideNextEpisode'));
    });
  } catch (_) {
    fushiApplyNetflixNextEpisodeHiding(FUSHI_CS_SETTINGS.toggleDefault('netflixHideNextEpisode'));
  }
}
try {
  fushiReadNextEpisodeHide();
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && changes.netflixHideNextEpisode) {
      fushiApplyNetflixNextEpisodeHiding(FUSHI_CS_SETTINGS.toggle(
        { netflixHideNextEpisode: changes.netflixHideNextEpisode.newValue },
        'netflixHideNextEpisode',
      ));
    }
  });
} catch (_) {}

// ── 隐藏字幕（用户诉求：浏览器侧对齐 app 的 videoToggleSubtitleHide）──
// app 内视频页早有「字幕遮蔽三态（不遮蔽/模糊/隐藏）」，扩展侧此前**只有**作用于自绘覆盖层
// 的防剧透模糊（subtitleOverlayBlur，且悬停即恢复清晰），站点原生字幕从不被遮 → 想「先听后看」
// 的用户在浏览器里无解。这里补上真正的隐藏：站点原生字幕 + 扩展自绘覆盖层一起藏。
//
// 关键约束：**只能用 visibility/opacity，绝不能用 display:none 或删节点**——扩展的取词
// (fushiSubtitleTextNow)、逐句制卡、caret 兜底命中(fushiSubtitleCaretAtPoint) 全靠读这些
// 字幕节点的 textContent / getBoundingClientRect。display:none 会把它们从布局里摘掉，
// 隐藏字幕就等于同时废掉制卡，那是把功能做成 bug。Netflix 批量录制路径 (fushiRunNetflixBatch)
// 用的也是 visibility:hidden，此处与之同策。
//
// 所有权：本模块是**字幕遮蔽**的唯一持有者（读 storage、注入 style、翻转、toast）。
// subtitle-panel.js 只是把快捷键转发过来——因为面板整体受 netflixSubtitlePanel 门控且默认关，
// 状态若放在面板里，用户没开面板时隐藏字幕就会失效。
//
// 遮蔽有**两个互不相干的来源**，故状态是「原因集合」而不是一个 bool：
//   'manual'  = 用户主动隐藏字幕（Shift+H / options 开关，storage.subtitleHidden）→ 站点原生
//               字幕和扩展自绘覆盖层**一起**藏（用户就是想什么都别看，先听后看）。
//   'replace' = 「用 Fushi 字幕替代站点原生字幕」生效中（subtitle-panel.js 判定并推过来）→
//               只藏站点原生字幕，**必须保留**自绘覆盖层，否则替代模式等于把字幕全关了。
// 两者同时成立时取并集（manual 更强，全藏）。用 bool + 特例分支会立刻长出
// 「谁把 style 摘掉了」的竞态，原因集合让「谁要求藏什么」变成可直接读的数据。
const FUSHI_HIDE_SUBS_ID = 'fushi-hide-subs';
let fushiSubtitleHidden = FUSHI_CS_SETTINGS.toggleDefault('subtitleHidden');                       // 'manual' 原因的镜像（storage 同步用）
const fushiSubtitleHideReasons = new Set();

// 站点原生字幕渲染层。制卡取词（fushiSubtitleTextNow / fushiSubtitleCaretAtPoint）要读这些
// 节点的 textContent 和 rect，所以只能 visibility 不能 display:none（见上）。
function fushiNativeSubtitleSelectors() {
  return [
    '.player-timedtext',             // Netflix
    '.ytp-caption-window-container', // YouTube
    '.captions-text',                // 通用（部分播放器）
    '.libassjs-canvas-parent',       // ASS/SSA 渲染层
    '.bilibili-player-video-subtitle', // B站网页播放器的自绘字幕层
  ];
}
// 节点是否落在站点原生字幕渲染层里（只判区域，不要求整轨对得上那一行）。制卡取句据此区分
// 「词在字幕里」与「词在页面正文里」（YouTube 评论区、网页文章，fushiLookupIsPageOrigin）。
// 区域判据只认上面这一份渲染层登记：遮蔽字幕与判「词在不在字幕里」是同一个问题，另立一份
// 选择器表会漏站点（B 站自绘字幕层不在 DOM 采样表里，悬停它制卡会被误判成页面正文）。
function fushiNodeInNativeSubtitleLayer(node) {
  let el = node || null;
  if (el && el.nodeType !== 1) el = el.parentElement || el.parentNode || null;
  if (!el || typeof el.closest !== 'function') return false;
  return fushiNativeSubtitleSelectors().some((sel) => !!el.closest(sel));
}
// 扩展自绘覆盖层（subtitle-panel.js 的 #fushi-subtitle-overlay）。
function fushiOwnSubtitleSelectors() {
  return ['#fushi-subtitle-overlay'];
}
// 兼容旧调用点/测试：默认（manual 语义）= 原生 + 自绘全藏。
function fushiSubtitleHideSelectors() {
  return fushiNativeSubtitleSelectors().concat(fushiOwnSubtitleSelectors());
}

// 按当前原因集合重算注入样式。样式内容随原因变化，所以「已存在就 return」是错的——
// manual→replace 的降级必须真的把自绘覆盖层从选择器里摘掉，否则替代模式下一片空白。
function fushiApplySubtitleHiding() {
  const existing = document.getElementById(FUSHI_HIDE_SUBS_ID);
  if (!fushiSubtitleHideReasons.size) {
    if (existing) { try { existing.remove(); } catch (_) {} }
    return;
  }
  const manual = fushiSubtitleHideReasons.has('manual');
  const selectors = manual ? fushiSubtitleHideSelectors() : fushiNativeSubtitleSelectors();
  // ::cue（原生 <track> 字幕的 cue 伪元素）与 ::-webkit-media-text-track-container
  // （Blink 原生 track 渲染层本体——TVer/B站/一堆用 <track> 出字的站点全靠它）必须各自
  // 单独成规则：它们只接受受限属性集，且与普通选择器并列时若被浏览器判为无效会**整条规则**
  // 失效，连带把上面的站点字幕也藏不掉（历史上就是这么翻的车，别再并排写）。
  const css = selectors.join(',') + '{visibility:hidden!important}' +
      'video::cue{visibility:hidden!important}' +
      'video::-webkit-media-text-track-container{visibility:hidden!important}';
  const style = existing || document.createElement('style');
  style.id = FUSHI_HIDE_SUBS_ID;
  if (style.textContent !== css) style.textContent = css;
  if (!existing) {
    try { (document.head || document.documentElement).appendChild(style); } catch (_) {}
  }
}

// 置位/清除一个遮蔽原因。幂等；变化才重算样式。
function fushiSetSubtitleHideReason(reason, on) {
  const had = fushiSubtitleHideReasons.has(reason);
  if (!!on === had) return;
  if (on) fushiSubtitleHideReasons.add(reason);
  else fushiSubtitleHideReasons.delete(reason);
  fushiApplySubtitleHiding();
}

// 「用 Fushi 字幕替代站点原生字幕」的执行端。判定在 subtitle-panel.js（它才知道当前活动轨
// 是不是真的整集轨、有没有 cue）；这里只负责按结果藏/放站点原生字幕。判定方一旦发现
// 「整轨没到 / 用户关了替代 / 切了视频」就会推 false，绝不会让用户落到「原生藏了、自绘也没有」。
window.fushiSetNativeSubtitleReplaced = function (on) {
  fushiSetSubtitleHideReason('replace', on === true);
};

// 快捷键执行端（subtitle-panel.js 的 fushiSubtitleShortcut 转发过来）。翻转 → 立即生效 →
// 落 storage（options 页的开关与之双向同步）→ toast 反馈。返回 true 表示已接管这次按键。
window.fushiToggleSubtitleHiding = function () {
  fushiSubtitleHidden = !fushiSubtitleHidden;
  fushiSetSubtitleHideReason('manual', fushiSubtitleHidden);
  try { chrome.storage.local.set({ subtitleHidden: fushiSubtitleHidden }); } catch (_) {}
  try {
    if (typeof window.fushiToast === 'function') {
      window.fushiToast(fushiTr(fushiSubtitleHidden ? 'subtitle_hidden_on' : 'subtitle_hidden_off'));
    }
  } catch (_) {}
  return true;
};

// 只读查询：用户此刻是否主动隐藏了字幕（'manual' 原因）。video-shortcuts.js 据此把「隐藏」
// 当作「字幕已关」，←/→ 放回站点（BUG-4053）。状态仍只由本模块持有，调用方不另读 storage。
window.fushiSubtitleManuallyHidden = function () {
  return fushiSubtitleHidden === true;
};

function fushiReadSubtitleHidden() {
  try {
    chrome.storage.local.get(['subtitleHidden'], (r) => {
      fushiSubtitleHidden = FUSHI_CS_SETTINGS.toggle(r, 'subtitleHidden');
      fushiSetSubtitleHideReason('manual', fushiSubtitleHidden);
    });
  } catch (_) {}
}
try {
  fushiReadSubtitleHidden();
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && changes.subtitleHidden) {
      fushiSubtitleHidden = FUSHI_CS_SETTINGS.toggle(
        { subtitleHidden: changes.subtitleHidden.newValue },
        'subtitleHidden',
      );
      fushiSetSubtitleHideReason('manual', fushiSubtitleHidden);
    }
  });
} catch (_) {}

// 「滑动关闭查词弹窗」——app 的 enableSwipeToClose 偏好经查词响应 theme 的
// --fushi-swipe-close（'1'/'0'）下发；in-app 走 Flutter 手势层 / WebView topPullReleased，
// 扩展的浮动弹窗是纯 DOM，这里在弹窗宿主上装同语义的**水平拖关**手势（设置项文案即「水平
// 滑动关闭查词弹窗」）。默认 Windows/Linux 关（鼠标框选正文与拖手势同形易误触），跟随 app 偏好。
let fushiSwipeCloseEnabled = false;
let fushiSwipeStart = null;
// 水平拖过此像素即关（固定阈值；in-app 的灵敏度滑块暂不移植，待真机再定是否需要）。
const FUSHI_SWIPE_CLOSE_THRESHOLD = 64;

// 在弹窗宿主 [host] 上装水平拖关手势（每个 host 只装一次）。监听始终挂上，是否真正关窗由
// fushiSwipeCloseEnabled 门控（theme 到达后置位）→ 关时纯 no-op，开时水平主导且过阈才关。
// pointer 路径只接 mouse/pen（touch 由 touch 家族处理，避免同一次拖动双触发）；全部 passive。
function fushiInstallSwipeClose(host) {
  if (!host || host.__fushiSwipeHooked) return;
  host.__fushiSwipeHooked = true;
  const start = (x, y) => { fushiSwipeStart = { x: x, y: y }; };
  const move = (x, y) => {
    if (!fushiSwipeCloseEnabled || !fushiSwipeStart) return;
    const dx = x - fushiSwipeStart.x;
    const dy = y - fushiSwipeStart.y;
    // 水平主导（|dx| > 1.5·|dy|，避开竖向滚动/选竖排）且过阈 → 关。
    if (Math.abs(dx) > FUSHI_SWIPE_CLOSE_THRESHOLD &&
        Math.abs(dx) > Math.abs(dy) * 1.5) {
      fushiSwipeStart = null;
      fushiRemoveContainer();
    }
  };
  const end = () => { fushiSwipeStart = null; };
  host.addEventListener('pointerdown', (e) => {
    if (e.pointerType === 'touch') return;
    if (e.button !== undefined && e.button !== 0) return;
    start(e.clientX, e.clientY);
  }, { passive: true });
  host.addEventListener('pointermove', (e) => {
    if (e.pointerType === 'touch') return;
    move(e.clientX, e.clientY);
  }, { passive: true });
  host.addEventListener('pointerup', (e) => {
    if (e.pointerType === 'touch') return;
    end();
  }, { passive: true });
  host.addEventListener('pointercancel', (e) => {
    if (e.pointerType === 'touch') return;
    end();
  }, { passive: true });
  host.addEventListener('touchstart', (e) => {
    if (!e.touches || e.touches.length !== 1) return;
    start(e.touches[0].clientX, e.touches[0].clientY);
  }, { passive: true });
  host.addEventListener('touchmove', (e) => {
    if (!e.touches || e.touches.length !== 1) return;
    move(e.touches[0].clientX, e.touches[0].clientY);
  }, { passive: true });
  host.addEventListener('touchend', end, { passive: true });
}

function fushiEnsureContainer() {
  // BUG-530：全屏时（Netflix 看片常全屏）挂在 document.body 上的弹窗会被全屏元素盖住看不见
  // （浏览器全屏只渲染 fullscreenElement 及其后代）→ shift 划词其实触发了但弹窗不可见=「没反应」。
  // 故挂到当前 fullscreenElement（无则 body），并用 position:fixed + 视口坐标，全屏/普通页都对。
  // BUG-530：全屏时挂到 fullscreenElement（无则 body），position:fixed 全屏/普通页都可见。
  const parent = document.fullscreenElement || document.body;
  if (fushiHost && fushiHost.parentNode === parent && fushiContainer) {
    return fushiContainer;
  }
  if (!fushiHost) {
    // BUG-688：shadow 宿主元素只负责 fixed 定位 + 层级；弹窗内容全在其 shadow root 内，
    // 宿主页 CSS 无法穿透 → 与 in-app 弹窗渲染一致（不再被宿主站点 line-height/ruby 等污染）。
    fushiHost = document.createElement('div');
    fushiHost.id = 'fushi-popup-host';
    fushiMarkSessionHost(fushiHost);
    // BUG-688：尺寸盒 + zoom 落在 host（视口坐标系，确定宽度），弹窗内容尺寸不再受
    // 「CSS zoom × 100vw × shadow shrink-to-fit」相互作用干扰。host 宽/高/zoom 由 fushiRender
    // 按查词响应下发的 --fushi-popup-* 设置；#entries-container 在 shadow 内中和为 width:100%。
    // 新宿主一出生就 visibility:hidden，由 fushiRender 的 reveal 与内容同帧放出来（见
    // fushiSetPopupShown）：玻璃（宿主自己的 backdrop-filter）/ M3E 投影都画在宿主上，宿主先上屏
    // 就是一块没有内容的空模糊底板。
    fushiHost.style.cssText =
        'position:fixed;top:0;left:0;z-index:2147483647;overflow-x:hidden;overflow-y:auto;' +
        'visibility:hidden;';
    fushiInstallSwipeClose(fushiHost); // 水平拖关手势（是否生效由 fushiSwipeCloseEnabled 门控）
    // 悬停查词离开即续播：指针在弹窗上 = 正在读词条，绝不关。host 会把 mousemove 截在自己这里
    // （见下方 stopPropagation 列表），document 侧收不到「进了弹窗」，只能由 host 自己回报。
    fushiHost.addEventListener('mouseenter', function () {
      fushiPointerOverPopup = true;
      fushiPointerOutsideDocument = false;
      fushiCancelHoverLeave();
      // 扫描延迟（反馈 r4tpeIzVuD）：指针已从网页进了弹窗，网页侧排着的待扫作废——host 截住
      // mousemove，document 侧不会再收到移动来重新计时，不撤的话到点会替一个已在弹窗里的
      // 指针查弹窗边上的网页词，把正在读的词条换掉。弹窗内的扫词由 popup.js 自己按延迟管。
      fushiCancelScanDelay();
    });
    fushiHost.addEventListener('mouseleave', function () {
      fushiPointerOverPopup = false;
      fushiScheduleHoverLeave();
    });
    const shadow = fushiHost.attachShadow({ mode: 'open' });
    // 中和 content.css 里 #entries-container 自带的尺寸盒/zoom（那套是给「容器自身即 fixed 元素」
    // 的旧模型用的）；现在 host 才是尺寸/缩放/定位主体，容器只做 100% 透传。
    const norm = document.createElement('style');
    norm.textContent =
        '#entries-container{width:100%!important;max-width:none!important;' +
        'max-height:none!important;overflow:visible!important;zoom:1!important;}';
    shadow.appendChild(norm);
    // 把弹窗样式注入 shadow：content.css 是扩展资源（web_accessible_resources）。
    // 其中宿主页级选择器（高亮层等）在 shadow 内无对应元素、天然失效；
    // 弹窗选择器（#entries-container/.glossary-group/ruby…）在 shadow 内生效。
    // 首选预取到的文本走同步 <style>（消除「异步 link vs 首帧测量」竞态，见上方
    // fushiPopupCssText 注释）；预取尚未就绪时回落 <link>，并在其 load 后补算一次落点。
    if (fushiPopupCssText) {
      fushiCssLink = null;
      const css = document.createElement('style');
      css.textContent = fushiPopupCssText;
      shadow.appendChild(css);
    } else {
      const link = document.createElement('link');
      link.rel = 'stylesheet';
      link.href = chrome.runtime.getURL('vendor/content.css');
      // 「样式落地」门控：place 的显示回调排队等 load/error/超时兜底——样式没到宁可
      // 弹窗晚一帧出场，绝不裸奔上屏（FOUC）。落地后先按最终布局复算落点再放行显示。
      const waiters = [];
      let settled = false;
      const settle = () => {
        if (settled) return;
        settled = true;
        try {
          if (fushiHost && fushiContainer && fushiHost.isConnected) fushiApplyPlacement();
        } catch (_) { /* 弹窗已销毁 */ }
        if (fushiCssLink === link) fushiCssLink = null;
        while (waiters.length) {
          const fn = waiters.shift();
          try { fn(); } catch (_) { /* 单个回调异常不吞其余 */ }
        }
      };
      link.__fushiCssGate = {
        // add 返回 true = 已入队（调用方不得自行显示）；false = 样式已落地，立即显示。
        add: (fn) => { if (settled) return false; waiters.push(fn); return true; },
      };
      link.addEventListener('load', settle);
      link.addEventListener('error', settle);
      setTimeout(settle, 800); // 个别内核不派发 load/error：超时兜底放行，绝不永久藏窗
      shadow.appendChild(link);
      fushiCssLink = link;
    }
    const c = document.createElement('div');
    c.id = 'entries-container';
    // 主题落在弹窗根 #entries-container 上（content.css 作用域 #entries-container[data-theme]）；
    // --md-* / --fushi-popup-* 由 fushiRender 直接 setProperty 到该元素，shadow 内可读。
    c.setAttribute('data-theme', fushiResolveTheme());
    shadow.appendChild(c);
    fushiContainer = c;
    window.__fushiRoot = shadow; // popup.js 的 DOM 查询/浮层/选区都相对它解析
    // 词典字体链挂在弹窗根上：根是每次开窗新建的，建好这里补挂一次（见 dict-media.js）。
    if (typeof fushiRetryDictionaryFont === 'function') fushiRetryDictionaryFont();
    // 先在 ShadowRoot 消费共享查词交互，再截住向站点冒泡的事件。document 委托太晚：
    // 播放器可能先把正文点击当成播放，再由 play 监听关闭整个查词会话。
    if (typeof window.__fushiBindPopupInteractions === 'function') {
      window.__fushiBindPopupInteractions(shadow);
    }
    for (const type of ['mousedown', 'mouseup', 'click', 'dblclick', 'mousemove',
      'pointerdown', 'pointerup', 'touchstart', 'touchend']) {
      fushiHost.addEventListener(type, function (e) { e.stopPropagation(); });
    }
    // BUG-1718：词条 HTML 里的图片/样式表在扩展环境下被 rewriteDictLinks 降级成占位属性
    // （不把 sync token 写进宿主页 DOM），这里装上兑现方——否则 mdx 词典的插图恒为裂图。
    installDictMediaPlaceholderResolver(shadow);
    // BUG-1078：弹窗滚轮监听懒装——popup.js 在扩展上下文里不再常驻 document（常驻的
    // 非 passive wheel 监听会让浏览器在所有网页放弃合成器快速滚动路径），而是把监听
    // 暴露为 window.__fushiPopupWheelListener，由这里在弹窗 host 创建时挂到 shadow
    // host 上（非 passive 只影响弹窗内滚轮），fushiRemoveContainer 销毁时卸载。
    if (typeof window.__fushiPopupWheelListener === 'function') {
      fushiHost.addEventListener('wheel', window.__fushiPopupWheelListener,
          { passive: false });
    }
  }
  if (fushiHost.parentNode !== parent) parent.appendChild(fushiHost); // 进/出全屏迁父节点
  return fushiContainer;
}

// TODO-1272：被查词高亮的覆盖层（扩展自绘、不改宿主页 DOM）。null=未画。
let fushiHighlightLayer = null;

// 撤掉覆盖层高亮。弹窗关闭 / 切到新词重画前调用。宿主页事件碰不到它，只有这里主动撤。
function fushiClearHighlightOverlay() {
  if (fushiHighlightLayer) {
    try { fushiHighlightLayer.remove(); } catch (_) { /* 已脱离文档 */ }
    fushiHighlightLayer = null;
  }
}

// 当前原生选区是否落在宿主页可编辑区（input/textarea/contenteditable）里。用户在编辑器里
// 选中/放好 caret 通常是为了输入或粘贴——那不是我们的选区，绝不能清。contenteditable 的选区
// 走 window.getSelection()（input/textarea 的不走，天然幸免），富文本框架（Lexical/ProseMirror
// 等）靠 selectionchange 维护内部态，被 removeAllRanges 抹掉后粘贴会静默丢弃。
function fushiNodeInEditable(node) {
  try {
    if (!node) return false;
    let el = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
    while (el) {
      const tag = el.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA') return true;
      if (el.isContentEditable === true) return true;
      if (typeof el.getAttribute === 'function') {
        const ce = el.getAttribute('contenteditable');
        if (ce === '' || ce === 'true') return true;
      }
      el = el.parentElement;
    }
  } catch (_) {}
  return false;
}
function fushiSelectionInEditable() {
  try {
    const sel = window.getSelection && window.getSelection();
    return fushiNodeInEditable(sel && sel.anchorNode);
  } catch (_) { return false; }
}

// TODO-1279：清掉浏览器原生文本选区（window.getSelection 的蓝色高亮）。只动原生 DOM Selection，
// 不碰我们自绘的 #fushi-highlight-overlay 覆盖层（独立 <div>，与原生选区无关），也不碰
// fushiSelection.selection（纯 JS 取词状态，覆盖层就从它的 ranges 只读取几何）。塌缩/空选区时
// no-op：避免无谓清掉输入框 caret 或没有可见蓝色时反复调用。落在可编辑区的选区也 no-op：
// 那是用户为输入/粘贴准备的（Ctrl+Shift+V 的 Shift 会触发本清理路径——用户报「开着插件
// 有时无法粘贴」的主根因）。
function fushiClearNativeSelection() {
  try {
    const sel = window.getSelection && window.getSelection();
    if (!sel || !(sel.rangeCount > 0) || sel.isCollapsed) return;
    if (fushiSelectionInEditable()) return;
    sel.removeAllRanges();
  } catch (_) { /* 某些跨域/detached 上下文 getSelection 可能抛：静默 */ }
}

// canvas 抓图取词这一窗的字框（视口坐标，从被查的字起逐字）；null = 本次查词来自 DOM 文本。
// 每次查词由 fushiSendLookup 刷新，绝不让上一个 OCR 词的框跟到下一个 DOM 词上。
let fushiOcrHighlightRects = null;
function fushiOcrRectsOf(all, charCount) {
  const rects = all.slice(0, Math.max(0, charCount)).filter((r) => r && r.width > 0 && r.height > 0);
  let bx = null;
  for (const r of rects) {
    if (!bx) bx = { left: r.left, top: r.top, right: r.left + r.width, bottom: r.top + r.height };
    else {
      bx.left = Math.min(bx.left, r.left);
      bx.top = Math.min(bx.top, r.top);
      bx.right = Math.max(bx.right, r.left + r.width);
      bx.bottom = Math.max(bx.bottom, r.top + r.height);
    }
  }
  return {
    rects,
    bounds: bx ? { x: bx.left, y: bx.top, width: bx.right - bx.left, height: bx.bottom - bx.top } : null,
  };
}

// 从 fushiSelection.selection.ranges 取前 charCount 个「码点」的视口系 client rects（只读
// Range.getClientRects，**不改宿主页 DOM**），并算出整体 bbox 作弹窗锚点。返回 {rects, bounds}。
// 与 selection.js highlightSelection 的裁词逻辑同构，但不做 DOM 包裹。
function fushiSelectionRects(charCount) {
  // canvas 抓图取词：词不在 DOM 里，高亮框是 OCR 交回的字框（fushiCanvasOcrScanAt 存下）。
  if (fushiOcrHighlightRects) return fushiOcrRectsOf(fushiOcrHighlightRects, charCount);
  const rects = [];
  let bx = null;
  const sel = window.fushiSelection && window.fushiSelection.selection;
  if (!sel || !Array.isArray(sel.ranges) || !sel.ranges.length) return { rects, bounds: null };
  let remaining = charCount;
  for (const r of sel.ranges) {
    if (remaining <= 0) break;
    const content = (r.node && r.node.textContent) || '';
    let end = r.start;
    while (end < r.end && remaining > 0) {
      end += String.fromCodePoint(content.codePointAt(end)).length;
      remaining--;
    }
    try {
      const range = document.createRange();
      range.setStart(r.node, r.start);
      range.setEnd(r.node, end);
      for (const cr of range.getClientRects()) {
        if (!cr.width || !cr.height) continue;
        rects.push({ left: cr.left, top: cr.top, width: cr.width, height: cr.height });
        if (!bx) bx = { left: cr.left, top: cr.top, right: cr.right, bottom: cr.bottom };
        else {
          if (cr.left < bx.left) bx.left = cr.left;
          if (cr.top < bx.top) bx.top = cr.top;
          if (cr.right > bx.right) bx.right = cr.right;
          if (cr.bottom > bx.bottom) bx.bottom = cr.bottom;
        }
      }
    } catch (_) { /* 跨节点 range 失败：跳过该段 */ }
  }
  const bounds = bx
    ? { x: bx.left, y: bx.top, width: bx.right - bx.left, height: bx.bottom - bx.top }
    : null;
  return { rects, bounds };
}

// 画覆盖层高亮：给每个 client rect 一个 position:fixed 的透明色块，装进扩展自有的顶层容器
// （挂在 fullscreenElement||body，与弹窗同父，全屏也可见）。不写进宿主页文本节点 → 宿主页
// 框架重渲染 / MutationObserver / 鼠标移动都动不了它，保持到 fushiClearHighlightOverlay。
function fushiDrawHighlightOverlay(rects) {
  fushiClearHighlightOverlay();
  if (!rects || !rects.length) return;
  const parent = document.fullscreenElement || document.body;
  if (!parent) return;
  const layer = document.createElement('div');
  layer.id = 'fushi-highlight-overlay';
  // 穿透点击、不进宿主页布局；z-index 比弹窗(2147483647)低 1 → 永远在宿主页之上、弹窗之下。
  layer.style.cssText =
    'position:fixed;left:0;top:0;width:0;height:0;margin:0;padding:0;border:0;' +
    'z-index:2147483646;pointer-events:none;';
  // 高亮色跟随弹窗主题（--fushi-primary-highlight 落在 #entries-container 上）；取不到用 content.css 同款兜底。
  let color = 'rgba(160, 160, 160, 0.4)';
  try {
    if (fushiContainer) {
      const v = getComputedStyle(fushiContainer).getPropertyValue('--fushi-primary-highlight').trim();
      if (v) color = v;
    }
  } catch (_) { /* getComputedStyle 不可用：用兜底色 */ }
  for (const r of rects) {
    const box = document.createElement('div');
    box.style.cssText =
      'position:fixed;pointer-events:none;border-radius:2px;background-color:' + color + ';' +
      'left:' + r.left + 'px;top:' + r.top + 'px;width:' + r.width + 'px;height:' + r.height + 'px;';
    layer.appendChild(box);
  }
  parent.appendChild(layer);
  fushiHighlightLayer = layer;
}

// BUG-3336：查词后滚动页面（或任何内部可滚动容器），高亮与弹窗都是 position:fixed 的视口
// 坐标，原地不动——词滚走了，它们还停在旧位置。统一处理：document 上 capture 监听 scroll
// （scroll 不冒泡，只有 capture 才收得到内部容器的滚动；弹窗自己 shadow 里的滚动不 composed，
// 天然收不到），每帧最多复算一次：从同一份取词 ranges 重量 rects——
//   · 词还在视口内：高亮重画到新位置，弹窗按词的位移整体平移（尺寸 / 选边都不动，等于把弹窗
//     钉在词旁边，像文档里的内容一样跟着滚）；
//   · 词整个滚出视口：关窗（高亮随之撤）——弹窗指着一个看不见的词没有意义；
//   · 量不到 rects（宿主页重渲染换掉了文本节点）：无从跟随，撤掉会错位的高亮，弹窗留在原处。
// 只跟随「从宿主页选区取到 rects 的那一窗」（fushiHighlightTermLen>0）；侧栏交来的权威锚点 /
// 鼠标坐标兜底没有可重量的词，不动。监听是 passive 的，不影响合成器快速滚动路径。
let fushiHighlightTermLen = 0;
let fushiScrollFollowPending = false;

function fushiOnPageScroll() {
  if (!fushiHost || !(fushiHighlightTermLen > 0) || fushiScrollFollowPending) return;
  fushiScrollFollowPending = true;
  requestAnimationFrame(() => {
    fushiScrollFollowPending = false;
    fushiFollowLookupAnchor();
  });
}

function fushiFollowLookupAnchor() {
  if (!fushiHost || !fushiPlaceAnchor || !(fushiHighlightTermLen > 0)) return;
  // OCR 字框是识别那一刻的视口坐标，滚动后无从重量（画面里的字已经挪了）：同「量不到 rects」，
  // 撤掉会错位的高亮，弹窗留在原处。
  if (fushiOcrHighlightRects) {
    fushiHighlightTermLen = 0;
    fushiClearHighlightOverlay();
    return;
  }
  const hl = fushiSelectionRects(fushiHighlightTermLen);
  const b = hl.bounds;
  if (!b) {
    fushiHighlightTermLen = 0;
    fushiClearHighlightOverlay();
    return;
  }
  if (b.y + b.height <= 0 || b.y >= window.innerHeight ||
      b.x + b.width <= 0 || b.x >= window.innerWidth) {
    fushiRemoveContainer();
    return;
  }
  const dx = b.x - fushiPlaceAnchor.x;
  const dy = b.y - fushiPlaceAnchor.y;
  if (!dx && !dy) return;
  fushiDrawHighlightOverlay(hl.rects);
  fushiPlaceAnchor = b;
  fushiShiftPopupBy(dx, dy);
}

// 弹窗整体平移 (dx, dy) 视口 px：host 的 left/top（带 zoom，写入前除以 zoom）、拖拽把手、
// 拖拽调尺寸的夹取上下文一起挪，弹窗尺寸与手动尺寸都不动。
function fushiShiftPopupBy(dx, dy) {
  const zoom = parseFloat(fushiHost.style.zoom) || 1;
  fushiHost.style.left = ((parseFloat(fushiHost.style.left) || 0) + dx / zoom) + 'px';
  fushiHost.style.top = ((parseFloat(fushiHost.style.top) || 0) + dy / zoom) + 'px';
  if (fushiResizeBox) {
    fushiResizeBox.left += dx;
    fushiResizeBox.top += dy;
    if (fushiResizeBox.aboveWord) fushiResizeBox.maxBottom += dy;
  }
  fushiPositionResizeGrip();
}

document.addEventListener('scroll', fushiOnPageScroll, { capture: true, passive: true });

function fushiRemoveContainer() {
  if (window.fushiNestedPopups) window.fushiNestedPopups.clear();
  // 音频源菜单挂在独立宿主上，不随弹窗 shadow host 一起移除；不收会残留在页面上并卡住模态计数。
  if (typeof window.fushiCloseAudioSourceMenu === 'function') window.fushiCloseAudioSourceMenu(false);
  // 上层草稿依赖底层词条，底层真正关闭时同步撤掉，不能留下失去制卡目标的弹层。
  if (typeof window.fushiResetRegion === 'function') window.fushiResetRegion();
  fushiCloseSentenceContextModal();
  // BUG-688：移除 shadow 宿主即连带整个 shadow root（弹窗内容）；清 __fushiRoot 让 popup.js
  // 的 helper 回落到 document（下次开窗 fushiEnsureContainer 会重建）。host 引用即刻置空，
  // 让并发 re-lookup 重建新 host；旧节点与高亮/选区都立即撤掉。
  if (window.fushiNavOutside) window.fushiNavOutside.remove();
  const dying = fushiHost;
  // popup.js 的尾部词条按宏任务逐条补建；关窗推进 generation，旧批次下一跳立即取消，
  // 避免在已脱离 DOM 的 ShadowRoot 上继续消耗主线程。
  if (Number.isInteger(window._renderGeneration)) window._renderGeneration += 1;
  window._renderInProgress = false;
  fushiLookupPerfContext = null;
  fushiBindPopupPerfContext(null);
  fushiCancelPendingReveal();
  fushiHost = null;
  fushiContainer = null;
  fushiShownLookupKey = '';
  // Shift 悬停的同词去重只在「那个词的弹窗还开着」时成立。关窗后按住 Shift 回到同一个词必须能
  // 再查（再暂停）——否则悬停离开续播之后，指针回到刚才那个词上毫无反应，只能松开 Shift 重按。
  // 在途期间被吞的那次取词也随关窗作废：关窗是用户的意图，别再补查弹出来。
  fushiLastLookupKey = '';
  fushiDeferredScan = null;
  // 在途 link 门控随窗作废：waiters 里的 reveal 绑的是被销毁的容器，留引用只会在
  // settle 时对孤儿节点写 visibility（无害但无意义）；置 null 让新弹窗登记新门。
  fushiCssLink = null;
  window.__fushiRoot = null;
  // TODO-1272：关窗即撤覆盖层高亮（被查词高亮跟随弹窗生命周期，弹窗在则在、弹窗关则撤）。
  fushiClearHighlightOverlay();
  // 关窗即作废在途的自动朗读：弹窗都没了还响一声是纯噪音。
  if (typeof window.fushiCancelAutoRead === 'function') window.fushiCancelAutoRead();
  // 「查词时暂停」的恢复侧：关窗即恢复（实现与不变式见 fushiResumePausedForLookup）。
  // 子层退出只裁子栈，不经此处；只有根层关掉才恢复播放。
  fushiResetHoverLeaveSession(); // 悬停会话随窗结束：在途的离开判定作废
  fushiResumePausedForLookup();
  // TODO-1150（yomitan 式）：关窗即撤 selection 状态与任何 DOM 包裹高亮（嵌套查词用）。fushiSelection 未加载/无选区时是 no-op。
  // 例外：当前原生选区/caret 落在宿主可编辑区时不清——那是用户点进输入框准备输入/粘贴放的
  // caret（本 mousedown 关窗恰好发生在那一击上），clearSelection 的 removeAllRanges 会把
  // 富文本编辑器刚放好的插入点抹掉 → 粘贴静默失效（用户报「开着插件有时无法粘贴」）。
  try {
    if (!fushiSelectionInEditable() &&
        window.fushiSelection && typeof window.fushiSelection.clearSelection === 'function') {
      window.fushiSelection.clearSelection();
    }
  } catch (_) { /* no-op */ }
  // Yomitan 式直接撤掉旧 host：不保留 200ms 淡出节点，也不让下一次查词与旧过渡
  // 重叠。高亮/选区已在上面同步清理。
  if (dying) {
    // BUG-1078：随弹窗卸载滚轮监听（挂载见 fushiEnsureContainer）。这里显式卸载
    // 把契约钉死：弹窗不在场 ⇒
    // 页面上不存在任何非 passive wheel 监听。
    if (typeof window.__fushiPopupWheelListener === 'function') {
      dying.removeEventListener('wheel', window.__fushiPopupWheelListener);
    }
    try { dying.remove(); } catch (_) { /* 已脱离文档 */ }
  }
  // Phase D：关窗即撤拖拽把手 + 清尺寸拖拽状态（把手随弹窗生命周期，下次开窗 place() 重建）。
  if (fushiResizeGrip) {
    try { fushiResizeGrip.remove(); } catch (_) { /* 已脱离文档 */ }
    fushiResizeGrip = null;
  }
  fushiResizeDrag = null;
  fushiResizeBox = null;
  // BUG-1726：关窗撤落点观察器与落点会话状态（观察器对象保留复用，只断开目标）。
  if (fushiPlaceObserver) {
    try { fushiPlaceObserver.disconnect(); } catch (_) { /* no-op */ }
  }
  fushiPlaceAnchor = null;
  fushiPlaceSide = null;
  fushiPlacedSide = null;
  fushiUserResizedPopup = false;
  fushiHighlightTermLen = 0;
  // 宿主模式：关窗由这边发起（手动播放、跟随滚出视口）时，把宿主那份弹窗一并关掉；
  // 由宿主回调进来的关窗（fushiHostLookupClosed）不再回头叫。
  if (fushiHostLookupOpen) {
    fushiHostLookupOpen = false;
    if (!fushiHostClosing) {
      const adapter = fushiHostAdapter();
      try { if (adapter && typeof adapter.dismiss === 'function') adapter.dismiss(); } catch (_) {}
    }
  }
  fushiNotifySidePanelLookupGone();
}

// 流媒体字幕的取词兜底：Netflix 等在字幕**上面**盖了视频覆盖层（如 .watch-video--flag-container），
// 会把 caretRangeFromPoint 截走 → fushiSelection.getCharacterAtPoint 命中空覆盖层而非字幕文字。这里
// 绕开命中测试：找到包含光标的字幕容器，遍历其文本节点、逐字符用 Range.getBoundingClientRect 找出
// 光标 (x,y) 落在哪个字上，返回该字所在的 Range（供 fushiSelection.selectFromPosition 展开成词）。
// 只在 getCharacterAtPoint 失败时兜底。
const FUSHI_SUBTITLE_SELECTORS = [
  '.player-timedtext-text-container', // Netflix
  '.player-timedtext',
  '[class*="timedtext"]',
  '.libassjs-canvas-parent', // 某些播放器
  '[class*="subtitle"] [lang]',
];

function fushiSubtitleCaretAtPoint(x, y) {
  let container = null;
  for (const sel of FUSHI_SUBTITLE_SELECTORS) {
    for (const el of document.querySelectorAll(sel)) {
      const r = el.getBoundingClientRect();
      if (r.width && r.height && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) {
        container = el;
        break;
      }
    }
    if (container) break;
  }
  if (!container) return null;
  const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT);
  let node;
  while ((node = walker.nextNode())) {
    const text = node.textContent || '';
    if (!text.trim()) continue;
    for (let i = 0; i < text.length; i++) {
      const r = document.createRange();
      r.setStart(node, i);
      r.setEnd(node, i + 1);
      const rects = r.getClientRects();
      for (const rect of rects) {
        if (x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom) {
          const out = document.createRange();
          out.setStart(node, i);
          out.setEnd(node, i);
          return out;
        }
      }
    }
  }
  return null;
}

document.addEventListener('mousemove', (e) => {
  if (fushiNfBatchRunning) return; // 批量回放录制中：不查词、不自动暂停，免误触把当前句录制截断
  // 松开 Shift 复位，下次可重查同词；在途期间被吞的那次取词也随之作废（用户已不在扫词）。
  if (!fushiScanModifierHeld(e, fushiScanModifier)) { fushiLastLookupKey = ''; fushiDeferShiftScan(null); fushiCancelScanDelay(); return; }
  // 扫描延迟（反馈 L4Vhk0hOjM，仅 none 模式）：重新计时，停稳到点再按这次的坐标扫；0 = 立即扫。
  const delay = fushiEffectiveScanDelay(fushiScanModifier, fushiScanDelayMs);
  fushiCancelScanDelay();
  if (delay > 0) {
    const x = e.clientX;
    const y = e.clientY;
    const target = e.target;
    const clearNativeSelection = e.buttons === 0;
    fushiScanDelayTimer = setTimeout(() => {
      fushiScanDelayTimer = null;
      // 到点前指针已移出窗口：不替一个不在页面上的指针查词。
      if (fushiPointerOutsideDocument || fushiNfBatchRunning) return;
      fushiShiftHoverAt(x, y, target, clearNativeSelection, false);
    }, delay);
    return;
  }
  fushiShiftHoverAt(e.clientX, e.clientY, e.target, e.buttons === 0, false);
});
// Shift 悬停的共同入口：mousemove（指针在动）与 keydown（指针静止时按下 Shift）都走这里。
// keydown 入口没有新的指针位移，bypassMoveThreshold=true 跳过 4px 位移阈值——否则鼠标停在词上
// 按 Shift 永远被「几乎没动」挡掉（反馈 pBDjgW3T4v，对齐 Yomitan / Hachidori）。
function fushiShiftHoverAt(x, y, target, clearNativeSelection, bypassMoveThreshold) {
  // 宿主模式：网页正文的 Shift 悬停由宿主自己的取词脚本负责（两边都扫会弹两次），这里只管
  // 扩展自绘的字幕覆盖层。
  // canvas 阅读器例外：宿主的取词脚本只认文本节点，canvas 上的字只有这里的抓图取词能查。
  if (fushiHostAdapter() && !fushiOwnPageUiTarget(target) &&
      !(typeof fushiCanvasOcrTargetAt === 'function' && fushiCanvasOcrTargetAt(document, x, y))) return;
  // 用户关掉了 Shift 悬停查词：整条入口不动，连原生选区清理也不做（Shift+拖选照常是浏览器的）。
  if (!fushiShiftHoverLookup) { fushiLastLookupKey = ''; fushiDeferShiftScan(null); return; }
  // TODO-1279：Shift 悬停取词是「纯悬停扫描」——浏览器会在 Shift 按住+指针移动时把原生文本选区从
  // 既有 caret 扩到指针，与我们自绘的覆盖层高亮叠出一条多余的蓝色原生选区（用户报「一个我们的选区、
  // 一个浏览器自带的蓝色选区」）。纯悬停（无鼠标键按下，e.buttons===0）时清掉原生选区，只留覆盖层
  // 高亮；用户手动按住键拖拽划选复制（e.buttons!==0）不清，保住其复制能力。
  if (clearNativeSelection) fushiClearNativeSelection();
  // 位移阈值：几乎没动就跳过（同一像素反复 mousemove 不重复取词）。
  if (!bypassMoveThreshold && Math.abs(x - fushiLastX) < 4 && Math.abs(y - fushiLastY) < 4) return;
  fushiLastX = x;
  fushiLastY = y;
  // 在途闸：上一次查词还没回来就不发新请求（防洪）。BUG-1024：带截止时间——超时视为
  // 上一次已废弃（回调被杀死的 worker 吞掉），放行本次，避免永久卡死。被吞的这一次记下来，
  // 在途结果回来后补查（fushiReplayDeferredScan）——闸只防洪，不能丢掉指针最终停下的词。
  if (fushiLookupInFlight()) {
    fushiDeferShiftScan({ auto: false, x, y });
    return;
  }
  fushiDeferShiftScan(null);
  fushiShiftScanAt(x, y);
}
// 鼠标静止时按下 Shift：用最后已知的指针位置（window 捕获阶段 mousemove 记下的
// fushiHoverPointerX/Y）立即扫一次。边界：
// - 只认首次按下（e.repeat 的自动连发不重复扫）；组合键里的 Shift（Ctrl/Alt/Meta 同按）不算查词；
// - 焦点在输入框 / contenteditable 里：Shift 是在打大写或扩选，不查词；
// - 还没见过指针、或指针已移出文档：没有可信坐标，不扫；
// - 不清原生选区：单按 Shift 不会扩选（那要指针移动），清了反而毁掉用户正要 Shift+点击 / Shift+方向键扩的选区；
// - 其余门控（批量录制、宿主模式、总开关、在途闸、同词去重）与 mousemove 入口完全相同。
document.addEventListener('keydown', (e) => {
  // 触发键本身首次按下、且没有同按别的修饰键（scan.js fushiScanModifierKeydown）；none 模式无键可按。
  if (!fushiScanModifierKeydown(e, fushiScanModifier)) return;
  if (fushiNfBatchRunning) return;
  if (fushiHoverPointerX < 0 || fushiHoverPointerY < 0 || fushiPointerOutsideDocument) return;
  if (fushiNodeInEditable(e.target) || fushiNodeInEditable(document.activeElement)) return;
  let target = null;
  try {
    target = typeof document.elementFromPoint === 'function'
      ? document.elementFromPoint(fushiHoverPointerX, fushiHoverPointerY)
      : null;
  } catch (_) { target = null; }
  fushiShiftHoverAt(fushiHoverPointerX, fushiHoverPointerY, target, false, true);
}, true);
// 松开 Shift：与「不按 Shift 的 mousemove」同样复位同词去重与待补查——否则鼠标不动、松开再按
// Shift 查同一个词会被去重吞掉。
document.addEventListener('keyup', (e) => {
  if (!fushiScanModifierKeyup(e, fushiScanModifier)) return;
  fushiLastLookupKey = '';
  fushiDeferShiftScan(null);
}, true);
// Shift 悬停只改写「Shift 那一路」的待补查；悬浮字幕自动查词那一路由覆盖层自己的进出管。
function fushiDeferShiftScan(scan) {
  if (scan || (fushiDeferredScan && !fushiDeferredScan.auto)) fushiDeferredScan = scan;
}
function fushiShiftScanAt(x, y) {
  // 取词：复用 Flutter app 同款 window.fushiSelection（vendor/selection.js，manifest 里先于本脚本加载）——
  // 统一处理 furigana/ruby、词边界、跨文本节点扩词，取词一致性与阅读器/视频查词同源（TODO-1150）。
  if (!window.fushiSelection || typeof window.fushiSelection.getCharacterAtPoint !== 'function') return;
  let hit = window.fushiSelection.getCharacterAtPoint(x, y);
  // getCharacterAtPoint 命中失败（多为流媒体字幕上盖了视频覆盖层截走了 caret）→ 字幕逐字兜底绕开覆盖层。
  if (!hit) {
    const subRange = fushiSubtitleCaretAtPoint(x, y);
    if (subRange && subRange.startContainer.nodeType === Node.TEXT_NODE) {
      hit = { node: subRange.startContainer, offset: subRange.startOffset };
    }
  }
  // 诊断：记录本次 shift 划词命中了什么（页面 Console 读 document.documentElement.dataset）。
  try {
    const d = document.documentElement.dataset;
    d.fushiMove = x + ',' + y;
    d.fushiCaret = hit
      ? String(hit.node.textContent || '').slice(hit.offset, hit.offset + 12)
      : 'null';
  } catch (_) {}
  // 取不到文本节点：指针下若是 canvas 渲染的阅读器正文（BookWalker 等），走抓图取词。
  if (!hit) { fushiCanvasOcrScanAt(x, y, true); return; }
  // selectFromPosition 向左扩到词首、向右扫最多 MAX_LEN 字（跨节点收 ranges）并存进 fushiSelection.selection，
  // 供随后 highlightSelection 高亮 + 取 bbox；内部 fire 的 textSelected 经 bridge-shim 进 __fushiOnLinkClick，
  // 那里按选区不在弹窗 ShadowRoot 内丢弃（页面选词不是递归查词）。
  const term = window.fushiSelection.selectFromPosition(hit.node, hit.offset, FUSHI_MAX_LEN, x, y);
  const termRuby = fushiSelectionRuby(term);
  // TODO-1218②：立刻快照被查词的锚点几何（selection.js getSelectionRect）。不能等响应回来才量——
  // 那时并发的 selectText 可能已清掉 fushiSelection.selection → highlightSelection 返回 null → 锚点
  // 退回鼠标坐标（弹窗比词底高半行）。随响应传给 fushiRender 作回退锚点。
  let fushiAnchorRect = null;
  try {
    if (window.fushiSelection && typeof window.fushiSelection.getSelectionRect === 'function') {
      fushiAnchorRect = window.fushiSelection.getSelectionRect(x, y);
    }
  } catch (_) { fushiAnchorRect = null; }
  try { document.documentElement.dataset.fushiTerm = term || ''; } catch (_) {}
  if (!term || !term.trim()) return;
  // 同词去重：还在同一个词（连同原文振假名）上就不重复查/重渲染。
  const lookupKey = fushiLookupKey(term, termRuby);
  if (lookupKey === fushiLastLookupKey) return;
  fushiLastLookupKey = lookupKey;
  // 反馈 #RvwGCEtAsd：命中站点原生字幕时带上**被悬停那一行**的整轨精确窗。YouTube 滚动自动字幕
  // 屏上同时有上下两行，按播放时刻只能取到下面那行；不带窗，悬停上一行的词就会配上下一行的
  // 例句与片段。不在原生字幕里 / 整轨对不上该行 → null，制卡照旧按播放时刻取整轨。
  // BUG-4719：命中扩展自绘覆盖层时同理——时间重叠的 cue 会多行同屏，带被悬停那一行的 cue 窗。
  const overlayWindow = typeof window.fushiSubtitleOverlayCueWindowAt === 'function'
    ? window.fushiSubtitleOverlayCueWindowAt(hit.node) : null;
  const cueWindow = overlayWindow || (typeof fushiCaptionLineCueWindowAt === 'function'
    ? fushiCaptionLineCueWindowAt(hit.node) : null);
  fushiSendLookup(term, fushiAnchorRect, cueWindow, false, hit, true, termRuby);
}
// ── canvas 阅读器抓图取词（canvas-ocr.js）────────────────────────────────────────────
let fushiCanvasOcr = null;
let fushiLastCanvasOcrHintAt = 0;
function fushiCanvasOcrSession() {
  if (fushiCanvasOcr || typeof fushiCreateCanvasOcrSession !== 'function') return fushiCanvasOcr;
  fushiCanvasOcr = fushiCreateCanvasOcrSession({
    doc: document,
    win: window,
    sendMessage: (msg) => new Promise((resolve) => {
      try {
        chrome.runtime.sendMessage(msg, (resp) => {
          try { if (chrome.runtime.lastError) { resolve(null); return; } } catch (_) { resolve(null); return; }
          resolve(resp || null);
        });
      } catch (_) { resolve(null); }
    }),
    loadImage: (url) => new Promise((resolve, reject) => {
      const img = new Image();
      img.onload = () => resolve(img);
      img.onerror = () => reject(new Error('screenshot decode failed'));
      img.src = url;
    }),
    // 截屏路截的是屏幕像素：先收起扩展自己的弹窗与高亮，等浏览器把撤掉后的画面合成出来
    // （两帧：第一帧提交样式，第二帧上屏）再截，免得把上一页的词条识别成正文。
    beforeScreenshot: () => {
      if (fushiHost) fushiRemoveContainer();
      fushiClearHighlightOverlay();
      return new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    },
  });
  // 翻页类输入：canvas 上的画面可能已经换了，缓存的识别结果作废，下一次悬停重新识别。
  // 只按住扫词修饰键（Shift 等）不算翻页；落在扩展自己界面（查词弹窗 / 字幕覆盖层等，
  // 弹窗 ShadowRoot 里的事件在这里已被重定向到宿主元素）上的滚动 / 点按也不算——那是在看词条，
  // 页面没翻；否则下一次悬停走截屏路时会先把正在看的弹窗收起来。
  const invalidate = (e) => {
    if (fushiCanvasOcrOwnUiEvent(e)) return;
    if (fushiCanvasOcr) fushiCanvasOcr.invalidate();
  };
  document.addEventListener('pointerdown', invalidate, true);
  window.addEventListener('wheel', invalidate, { capture: true, passive: true });
  window.addEventListener('resize', invalidate, { passive: true });
  document.addEventListener('scroll', invalidate, { capture: true, passive: true });
  document.addEventListener('keydown', (e) => {
    const k = e && e.key;
    if (k === 'Shift' || k === 'Control' || k === 'Alt' || k === 'Meta') return;
    invalidate(e);
  }, true);
  // 失败结果会留在缓存里（同一画面不反复请求）：用户切去 app 装好引擎 / 开好 API、或切回这个
  // 标签页时作废，回来后的第一次悬停重新识别。
  window.addEventListener('focus', invalidate);
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible') invalidate(null);
  });
  return fushiCanvasOcr;
}
// 事件是否落在扩展自己的页内界面上：id 以 fushi- 开头的（查词弹窗宿主、字幕覆盖层、播放器菜单……）
// 与递归查词子层（data-fushi-session-host）。
function fushiCanvasOcrOwnUiEvent(e) {
  const t = e && e.target;
  try {
    return !!(t && typeof t.closest === 'function' && t.closest('[id^="fushi-"], [data-fushi-session-host]'));
  } catch (_) {
    return false;
  }
}
function fushiReportCanvasOcrError(r) {
  if (r.repeat) return; // 同一次失败（缓存结果）已经提示过
  if (r.error === 'request') { fushiShowConnectionFailure(r.resp); return; }
  const now = Date.now();
  if (now - fushiLastCanvasOcrHintAt < 8000) return; // 悬停连发时只提醒一次
  fushiLastCanvasOcrHintAt = now;
  const noEngine = r.error === 'noEngine' || r.error === 'lensDeclined' || r.error === 'unsupported';
  try { window.fushiToast('⚠ ' + fushiTr(noEngine ? 'canvas_ocr_no_engine' : 'canvas_ocr_failed')); } catch (_) {}
}
// 指针 (x, y) 下的 canvas 阅读器正文：识别（一页一次）→ 命中字 → 既有查词弹窗。
// openedByHover：Shift 悬停 = true（同词去重、悬停会话），点按 = false（同词且弹窗在场 = 停在这儿看）。
function fushiCanvasOcrScanAt(x, y, openedByHover) {
  const session = fushiCanvasOcrSession();
  if (!session) return;
  session.lookupAt(x, y, FUSHI_MAX_LEN).then((r) => {
    if (!r) return;
    if (r.status === 'error') { fushiReportCanvasOcrError(r); return; }
    if (r.status !== 'hit') return;
    const lookup = r.lookup;
    if (!lookup.term || !lookup.term.trim()) return;
    const lookupKey = fushiLookupKey(lookup.term, null);
    if (openedByHover) {
      if (lookupKey === fushiLastLookupKey) return;
    } else if ((fushiHost || fushiHostLookupOpen) && lookupKey === fushiShownLookupKey) {
      fushiHoldLookupSession();
      return;
    }
    fushiLastLookupKey = lookupKey;
    // 页面锚点取 canvas 本身：悬停会话的「查词区」就是整块 canvas，指针在页面上挪动不算离开。
    fushiSendLookup(lookup.term, lookup.anchorRect, null, false, { node: r.canvas, offset: 0 },
      openedByHover, null, lookup.sentence, lookup.rects);
  }, () => { /* lookupAt 内部已把异常收成 error 结果 */ });
}

// 在途结果回来后补查被在途闸吞掉的最后一次悬停取词。补查照走各自入口的全部门控（Shift 总开关、
// 同词去重、悬浮字幕的 cue 去重），指针停在已显示的那个词上时就是 no-op。
function fushiReplayDeferredScan() {
  const scan = fushiDeferredScan;
  fushiDeferredScan = null;
  if (!scan || fushiLookupInFlight()) return;
  try {
    if (scan.auto) window.fushiLookupAtPoint(scan.x, scan.y, scan.cueWindow, { auto: true });
    else if (fushiShiftHoverLookup && !fushiNfBatchRunning) fushiShiftScanAt(scan.x, scan.y);
  } catch (_) { /* 补查失败不影响已渲染的弹窗 */ }
}

// 悬停查词离开判定的驱动：记指针位置；悬停会话在场时按 4px 阈值判「还在查词区 / 已离开」。
// 挂在 window 的**捕获**阶段：站点播放器的控制层常在冒泡阶段 stopPropagation 掉 mousemove，
// document 冒泡监听收不到，指针移到画面上就再也不判离开、视频一直停着（用户报「移出去还是暂停」）；
// 捕获阶段先于站点监听，页面拦不住。弹窗 host 截住的 mousemove 也照样先到这里（target 已重定向
// 为 host），指针在弹窗上 = 正在读词条，直接撤销；坐标也不再停在进弹窗前的那一点。
// 非悬停会话时只剩三次赋值 + 一次早退，对页面无感。
window.addEventListener('mousemove', (e) => {
  fushiHoverPointerX = e.clientX;
  fushiHoverPointerY = e.clientY;
  fushiPointerOutsideDocument = false;
  if (!fushiLookupOpenedByHover || !fushiHost) return;
  if (Math.abs(e.clientX - fushiHoverLeaveCheckedX) < FUSHI_HOVER_LEAVE_THRESHOLD_PX &&
      Math.abs(e.clientY - fushiHoverLeaveCheckedY) < FUSHI_HOVER_LEAVE_THRESHOLD_PX) return;
  fushiHoverLeaveCheckedX = e.clientX;
  fushiHoverLeaveCheckedY = e.clientY;
  // 查词会话的任一顶层宿主（弹窗本体、「调整上下文」对话框、缩放把手、音频源菜单……）：指针在它们上面同样算在弹窗上。
  if (fushiIsLookupSessionTarget(e)) {
    fushiCancelHoverLeave();
    return;
  }
  if (fushiPointerOverHoverSource(e.clientX, e.clientY)) {
    fushiCancelHoverLeave();
    return;
  }
  fushiScheduleHoverLeave();
}, { capture: true, passive: true });
// 指针移出整个窗口：documentElement 的 mouseleave 只在离开文档根时触发（进递归查词的 iframe
// 仍在根之内，不会误报）。
try {
  document.documentElement.addEventListener('mouseleave', () => {
    fushiPointerOutsideDocument = true;
    fushiCancelScanDelay();
    if (!fushiLookupOpenedByHover || !fushiHost) return;
    fushiPointerOverPopup = false;
    fushiScheduleHoverLeave();
  });
} catch (_) { /* 极简宿主没有 documentElement 监听能力：少这一路兜底而已 */ }

let fushiLastConnectionHintAt = 0;
function fushiShowConnectionFailure(resp) {
  const now = Date.now();
  if (now - fushiLastConnectionHintAt < 8000) return; // hover 连发时只提醒一次，避免刷屏
  fushiLastConnectionHintAt = now;
  // 哪种失败说哪句、解法在不在扩展设置页（可点直达），判据全在 connection-diagnostics.js。诊断说服务
  // 明明在时（超时后又恢复之类）如实说「请求失败」，不冤枉成「API 未开启」。
  const f = window.FUSHI_CONNECTION.failure(resp);
  const message = f ? f.text : fushiTr(resp && resp.connection ? 'conn_request_failed' : 'conn_api_off');
  const settingsFixable = !!f && f.settings;
  try { window.fushiToast('⚠ ' + message, false, settingsFixable); } catch (_) {}
}

// 发查词请求 + 渲染弹窗的共享收尾（Shift 悬停、面板行点击、悬浮字幕自动查词同源）。
// 用户开启「查词时暂停」后，仅在确实发起了非空查词请求时暂停正在播放的视频，并记下
// fushiPausedForLookup；关闭查词弹窗时自动恢复（fushiRemoveContainer）。关闭该设置时
// 任何站点都不因查词被暂停。
// 原文自带振假名随查词带给 app（app 让引擎把读音吻合的同长度候选排前面；只用来源自带的
// 读音，绝不推断读音）。selection.js 在 selectFromPosition 之后把 `[{s,e,r}]` 放进
// fushiSelection.selection.rubyReadings，坐标是选出的原文 selection.text 的 UTF-16 偏移。
// 真正发出去的 term 若被裁过句首空白 / 截短，这里按同样的偏移平移，越界 / 被截断的段丢弃；
// term 根本不是 raw 去句首空白后的前缀（调用方改写过词）就整份不用——宁缺不错配。
function fushiAlignLookupRuby(raw, term, ruby) {
  if (!Array.isArray(ruby) || !ruby.length) return null;
  const source = String(raw == null ? '' : raw);
  const value = String(term == null ? '' : term);
  if (!value) return null;
  const lead = source.length - source.replace(/^\s+/, '').length;
  if (source.substr(lead, value.length) !== value) return null;
  const out = [];
  for (const span of ruby) {
    if (!span || typeof span.r !== 'string' || !span.r.trim()) continue;
    const s = Number(span.s);
    const e = Number(span.e);
    if (!Number.isInteger(s) || !Number.isInteger(e) || e <= s) continue;
    if (s < lead || e > lead + value.length) continue;
    out.push({ s: s - lead, e: e - lead, r: span.r.trim() });
  }
  return out.length ? out : null;
}
window.fushiAlignLookupRuby = fushiAlignLookupRuby;
// 查词身份：词 + 已对齐到它的原文振假名。只用来源自带的 ruby 做区分，不推断读音。
function fushiLookupKey(term, ruby) {
  const base = String(term || '');
  if (!Array.isArray(ruby) || !ruby.length) return base;
  return base + '\u0000' + ruby.map(function (span) {
    return String(span.s) + ',' + String(span.e) + ',' + String(span.r);
  }).join(';');
}
window.fushiLookupKey = fushiLookupKey;
// 刚由 selectFromPosition 选出的词的原文振假名（对齐到 [term]）；没有 / 结构异常 → null。
// 必须紧跟 selectFromPosition 同步读：之后并发的 selectText / clearSelection 会换掉 selection。
function fushiSelectionRuby(term) {
  try {
    const sel = window.fushiSelection && window.fushiSelection.selection;
    if (!sel || !Array.isArray(sel.rubyReadings)) return null;
    return fushiAlignLookupRuby(typeof sel.text === 'string' ? sel.text : term, term, sel.rubyReadings);
  } catch (_) {
    return null;
  }
}
// pageSentence / ocrRects：canvas 抓图取词专用——词不在 DOM 里，例句是 OCR 识别出的整块文字，
// 高亮框是 OCR 字框。其余入口不传（例句照旧惰性从页面锚点算，高亮照旧量 DOM 选区）。
function fushiSendLookup(term, anchorRect, cueWindow, fromSidePanel, lookupAnchor, openedByHover, ruby, pageSentence, ocrRects) {
  if (window.fushiNestedPopups) window.fushiNestedPopups.clear();
  // TODO-1219 P3：每次查词刷新精确窗——面板行查词传 cueWindow（该行精确 [startMs,endMs]），
  // mousemove 划词不传则清空，使后续制卡回落 DOM 采样窗（live 视频 hover 取当前句）。
  fushiSetLookupSource(cueWindow || null, lookupAnchor, pageSentence);
  fushiOcrHighlightRects = Array.isArray(ocrRects) && ocrRects.length ? ocrRects : null;
  fushiLookupFromSidePanel = fromSidePanel === true; // 关窗回执只发给真正的侧栏路径
  if (!term || !term.trim()) return;
  if (!fushiExtAlive()) return; // 扩展已重载/失效：静默停手（重载页面恢复）
  // 会话来源记账：悬停入口（Shift 悬停 / 悬浮字幕自动查词）置 true，其余入口默认 false。
  fushiBeginLookupSession(openedByHover, lookupAnchor);
  // 已因查词暂停且视频仍停着：重复查词不必再扫（fushiFindPlayingVideo 也不会命中）。
  if (fushiPauseOnLookup && !(fushiPausedForLookup && fushiPausedForLookup.paused)) {
    try { const _v = fushiFindPlayingVideo(); if (_v) { _v.pause(); fushiMarkPausedForLookup(_v); } } catch (_) {}
  }
  // 即使这次没有可暂停的（视频早已是暂停态，含用户自己暂停的），也武装「手动播放即关浮层」：
  // 用户按下播放就是「继续看片」，查词浮层不该留着挡画面。
  if (fushiPauseOnLookup) {
    try { fushiArmPlayDismiss(fushiPausedForLookup || document.querySelector('video')); } catch (_) {}
  }
  // 宿主模式：词交给 app 的查词弹窗。悬停离开自动续播依赖页内弹窗几何（指针在不在弹窗上），
  // 宿主弹窗不在这个页面里量不到，所以宿主模式下一律按点击会话处理——关窗才续播。
  const hostAdapter = fushiHostAdapter();
  if (hostAdapter) {
    fushiPending = false;
    fushiLookupOpenedByHover = false;
    fushiHostLookupOpen = true;
    fushiShownLookupKey = fushiLookupKey(term, ruby);
    fushiHighlightTermLen = 0;
    fushiClearHighlightOverlay(); // 换词：上一个词的高亮等新词命中再画
    const seq = ++fushiHostLookupSeq;
    const rect = anchorRect ? {
      x: Number(anchorRect.x !== undefined ? anchorRect.x : anchorRect.left) || 0,
      y: Number(anchorRect.y !== undefined ? anchorRect.y : anchorRect.top) || 0,
      width: Number(anchorRect.width) || 0,
      height: Number(anchorRect.height) || 0,
    } : null;
    try {
      hostAdapter.lookup({
        term: term,
        sentence: fushiHostLookupSentence(cueWindow),
        rect: rect,
        fromHover: openedByHover === true,
        fromSidePanel: fromSidePanel === true,
        // 原文振假名（已按 term 对齐）：宿主 app 的引擎据此让读音吻合的候选排前。
        ruby: Array.isArray(ruby) && ruby.length ? ruby : null,
      }, function (matched) {
        if (seq !== fushiHostLookupSeq || !fushiHostLookupOpen) return;
        fushiHostHighlight(matched);
      });
    } catch (_) {
      fushiHostLookupOpen = false;
      fushiShownLookupKey = '';
      fushiAbandonLookupWithoutPopup();
    }
    return;
  }
  fushiPending = true;
  fushiPendingSince = Date.now(); // BUG-1024：记发起时刻，供在途闸超时兜底
  // SW 在消息在途时被回收（BUG-1024）：回调永不触发，下面的失败恢复路径也到不了。兜底：
  // 12s 后仍是同一笔在途且没有弹窗在场，就恢复被查词暂停的视频（正常有响应时无操作）。
  const fushiLookupIssuedAt = fushiPendingSince;
  try {
    setTimeout(() => {
      if (fushiPending && fushiPendingSince === fushiLookupIssuedAt) {
        fushiAbandonLookupWithoutPopup();
      }
    }, 12000);
  } catch (_) {}
  const clientStartedAt = performance.now();
  const clientSentEpochMs = performance.timeOrigin + clientStartedAt;
  try {
    // 原文振假名只在非空时带（空 / 无 = 旧消息形态逐字不变）。
    const hasRuby = Array.isArray(ruby) && ruby.length > 0;
    // 词典图片 / 字体的配置还没拿到（页面加载时 Fushi 没开）：与查词并行再问一次，赶在渲染之前。
    if (typeof window.__fushiEnsureDictMedia === 'function') window.__fushiEnsureDictMedia();
    chrome.runtime.sendMessage({ type: 'lookup', term, clientSentEpochMs, ...(hasRuby ? { ruby } : {}) }, (resp) => {
      fushiPending = false;
      const responseAt = performance.now();
      const responseEpochMs = performance.timeOrigin + responseAt;
      // 回调期间上下文可能已失效：安全读 lastError（读它本身可能抛），有错就静默丢弃。
      try {
        if (chrome.runtime.lastError) return;
      } catch (_) {
        return;
      }
      if (!resp || !resp.ok) {
        const failedPerf = resp && resp.lookupPerf || {};
        fushiReportLookupPerf({
          id: failedPerf.id || 'page-error-' + Date.now().toString(36) + '-' + (++fushiLookupPerfSequence).toString(36),
          surface: 'page-popup',
          stage: 'client-error',
          term,
          maximumTerms: failedPerf.maximumTerms || 10,
          messageRoundTripMs: Number((responseAt - clientStartedAt).toFixed(1)),
          ...(typeof failedPerf.responseReadyEpochMs === 'number' ? {
            deliveryAfterReadyMs: Number(
              Math.max(0, responseEpochMs - failedPerf.responseReadyEpochMs).toFixed(1)),
          } : {}),
          error: String(resp && resp.error || 'empty lookup response'),
        });
        fushiShowConnectionFailure(resp);
        // 失败且没有在场弹窗：不会有任何「关窗」动作可触发恢复——直接恢复被查词暂停的
        // 视频，否则服务未启动时 Shift 划词=视频被停住+只剩一条 toast、暂停无出口。
        fushiAbandonLookupWithoutPopup();
        fushiReplayDeferredScan();
        return;
      }
      if (!resp.data || typeof resp.data.popupJson !== 'string') {
        fushiReportLookupPerf({
          id: resp.lookupPerf && resp.lookupPerf.id || 'page-empty-' + Date.now().toString(36),
          surface: 'page-popup',
          stage: 'client-error',
          term,
          error: 'missing popupJson',
        });
        fushiAbandonLookupWithoutPopup();
        fushiReplayDeferredScan();
        return;
      }
      const servicePerf = resp.lookupPerf || {};
      fushiLookupPerfContext = {
        id: servicePerf.id || 'page-' + Date.now().toString(36) + '-' + (++fushiLookupPerfSequence).toString(36),
        term,
        maximumTerms: servicePerf.maximumTerms || 10,
        clientStartedAt,
        visibleReported: false,
        visibleReportScheduled: false,
      };
      fushiReportLookupPerf({
        id: fushiLookupPerfContext.id,
        surface: 'page-popup',
        stage: 'client-response',
        term,
        maximumTerms: fushiLookupPerfContext.maximumTerms,
        messageRoundTripMs: Number((responseAt - clientStartedAt).toFixed(1)),
        ...(typeof servicePerf.responseReadyEpochMs === 'number' ? {
          deliveryAfterReadyMs: Number(
            Math.max(0, responseEpochMs - servicePerf.responseReadyEpochMs).toFixed(1)),
        } : {}),
        responseChars: servicePerf.responseChars || resp.data.popupJson.length,
      });
      // TODO-1150（yomitan 式）：弹窗钉在被查词旁 + 高亮词。匹配长度取服务端 result.bestLength（日语=
      // 去屈折后命中的词长，与 app 阅读器 lookupHighlightCharCount → result.bestLength 同源），只高亮真正
      // 匹配的词而非整段取词文本；缺失/为 0 时回落取词文本长度 term.length。
      const best = resp.data.result && typeof resp.data.result.bestLength === 'number'
        ? resp.data.result.bestLength
        : 0;
      const termLen = best > 0 ? best : term.length;
      // 单词音频：查词响应带回 app 已启用的音频源（enabledAudioSources），非空时 popup.js
      // 的 createEntryHeader 才渲染 ♪ 按钮（与 app 内 window.audioSources 注入一致）。
      window.audioSources = Array.isArray(resp.data.audioSources) ? resp.data.audioSources : [];
      window.needsAudio = true;
      // BUG-1718：词典自带 CSS + 用户自定义 CSS（app 内弹窗由 Dart 注入的同名三件套）落到
      // popup.js 读取的全局上——不落这一步 mdx 词典的自带样式在扩展里全失效。
      applyFushiPopupCss(resp.data);
      window.__fushiHeaderButtons = resp.data.headerButtons || null;
      fushiRender(resp.data.popupJson, termLen, resp.data.theme, anchorRect);
      fushiShownLookupKey = fushiLookupKey(term, ruby);
      fushiArmHoverLeaveAfterRender();
      // 查词后自动朗读：开关是 app 的全局偏好（随响应下发），解析与播放都走点 ♪ 的同一条
      // 路径。扩展曾是唯一没接这条线的表面（app 内弹窗 / app 外浮窗 / 剪贴板面板都有）。
      if (typeof window.fushiAutoReadFirstEntry === 'function') {
        window.fushiAutoReadFirstEntry(window.lookupEntries, {
          enabled: resp.data.autoReadOnLookup === true,
          audioSources: window.audioSources,
        });
      }
      // 这一笔在途期间指针又挪到了别的词上：补查指针最终停下的那个词。
      fushiReplayDeferredScan();
    });
  } catch (_) {
    fushiPending = false; // 「Extension context invalidated」：静默，等用户重载页面
    fushiAbandonLookupWithoutPopup(); // 暂停不能没有出口，侧栏也不能被吊死
  }
}

// TODO-1219 P2：面板行内文本「显式点击查词」的入口（供 subtitle-panel.js 调用）。点击命中的
// (clientX,clientY) 复用与 mousemove 划词同一套 fushiSelection 取词（含流媒体字幕覆盖层兜底），
// 选中后走 fushiSendLookup 发查词 + 渲染弹窗，取词/高亮/锚点与全局划词完全一致。
window.fushiLookupAtPoint = function (clientX, clientY, cueWindow, options) {
  if (!window.fushiSelection || typeof window.fushiSelection.getCharacterAtPoint !== 'function') return;
  const autoLookup = !!(options && options.auto === true);
  // 悬浮字幕自动查词随指针连发：在途时只记下最后一次、结果回来后补查（fushiDeferredScan），
  // 先于取词早退——被吞的这一次不该改写选区。
  if (autoLookup) {
    if (fushiLookupInFlight()) {
      fushiDeferredScan = { auto: true, x: clientX, y: clientY, cueWindow: cueWindow || null };
      return;
    }
    if (fushiDeferredScan && fushiDeferredScan.auto) fushiDeferredScan = null;
  }
  let hit = window.fushiSelection.getCharacterAtPoint(clientX, clientY);
  if (!hit) {
    const subRange = fushiSubtitleCaretAtPoint(clientX, clientY);
    if (subRange && subRange.startContainer.nodeType === Node.TEXT_NODE) {
      hit = { node: subRange.startContainer, offset: subRange.startOffset };
    }
  }
  if (!hit) {
    // 点按 / 长按落在 canvas 阅读器正文上：抓图取词（悬浮字幕自动查词不会落在 canvas 上，不走）。
    if (!autoLookup) fushiCanvasOcrScanAt(clientX, clientY, false);
    return;
  }
  const term = window.fushiSelection.selectFromPosition(hit.node, hit.offset, FUSHI_MAX_LEN, clientX, clientY);
  const termRuby = fushiSelectionRuby(term);
  fushiClearNativeSelection(); // TODO-1279：显式点击查词同样清掉浏览器原生蓝色选区，只留覆盖层高亮
  let anchorRect = null;
  try {
    if (window.fushiSelection && typeof window.fushiSelection.getSelectionRect === 'function') {
      anchorRect = window.fushiSelection.getSelectionRect(clientX, clientY);
    }
  } catch (_) { anchorRect = null; }
  // 重复查词（用户报）：弹窗已经开着、显示的就是这个词——再点它一次（Shift 悬停后顺手点、
  // 悬浮字幕自动查词后点、面板行连点）不该重发请求重渲染：弹窗闪一下、「查词时暂停」再
  // 走一轮、词典服务白跑一趟。同词且弹窗在场 = no-op；同词还在途也不再发第二笔。弹窗关了
  // 或换了词照常查。
  const lookupKey = fushiLookupKey(term, termRuby);
  if (term && (fushiHost || fushiHostLookupOpen) && lookupKey === fushiShownLookupKey) {
    // 悬停会话里显式点了同一个词 = 「停在这儿看」：降级成点击会话，之后不再自动关窗续播。
    if (!autoLookup) fushiHoldLookupSession();
    return;
  }
  if (term && fushiPending && lookupKey === fushiLastLookupKey &&
      Date.now() - fushiPendingSince < FUSHI_PENDING_TIMEOUT_MS) return;
  if (autoLookup) {
    const cueKey = cueWindow
      ? String(cueWindow.startMs) + ':' + String(cueWindow.endMs) + ':' + String(cueWindow.text || '')
      : '';
    const autoKey = lookupKey + '\0' + cueKey;
    if (autoKey === fushiLastAutoLookupKey) return;
    fushiLastAutoLookupKey = autoKey;
  }
  fushiLastLookupKey = term ? lookupKey : ''; // 与 mousemove 去重状态对齐，避免点后立刻 hover 同词重查
  fushiSendLookup(term, anchorRect, cueWindow, false, hit, autoLookup, termRuby); // TODO-1219 P3：面板行传入精确窗；auto=悬浮字幕自动查词=悬停会话
};
// 原生 Side Panel 自己请求并渲染词典，视频页只保留精确 cue 窗（制卡媒体）以及可选的
// “查词时暂停”。这里不创建弹窗、不读/写宿主 Selection，也不修改任何宿主文本节点。
window.fushiPrepareLookupFromSidePanel = function (cueWindow) {
  fushiSetLookupSource(cueWindow && typeof cueWindow === 'object' ? cueWindow : null, null);
  if (fushiPauseOnLookup) {
    // Side Panel 现在有关闭回调（fushiSubtitleSidePanelLookupClosed → fushiLookupClosedFromSidePanel），
    // 与页面弹窗同语义：暂停并记录，面板关闭即恢复；手动播放（fushiArmPlayDismiss）即关浮层。
    try { const video = fushiFindPlayingVideo(); if (video) { video.pause(); fushiMarkPausedForLookup(video); } } catch (_) {}
    try { fushiArmPlayDismiss(fushiPausedForLookup || document.querySelector('video')); } catch (_) {}
  }
  return true;
};
// 侧栏查词「跨出面板」（用户报：面板里的弹窗被那 ~400px 宽的面板夹住）。Chrome 的 side panel
// 是浏览器自己的一份 web contents，面板内的 DOM 不管怎么定位都画不出面板边界——这是浏览器
// 边界，不是我们的落点逻辑能绕开的。要更大的空间只有一条真路径：把词交回宿主页，由页面弹窗
// （Shadow host）渲染，于是嵌套查词、发音、查重、制卡全部沿用页面既有链路，与 Shift 划词同源。
// 取词发生在侧栏，宿主页这边并没有对应选区：先清掉上一轮的选区与高亮覆盖层，否则 fushiRender
// 会拿上一个词的 rects 当锚点、并把那处词重新点亮。锚点给视口右上角的零宽矩形，经落点夹取后
// 弹窗贴右缘展开——紧邻侧栏、也不压住底部字幕。
window.fushiShowLookupFromSidePanel = function (term, cueWindow, anchorRatio, ruby) {
  const value = String(term || '').trim();
  if (!value) return false;
  // 侧栏取词时的原文振假名以侧栏发来的 term 为坐标系，裁掉首尾空白后照样平移。
  const valueRuby = fushiAlignLookupRuby(term, value, ruby);
  try {
    if (window.fushiSelection && typeof window.fushiSelection.clearSelection === 'function') {
      window.fushiSelection.clearSelection();
    }
  } catch (_) { /* selection 结构异常：继续，锚点回落到下面构造的 anchorRect */ }
  fushiClearHighlightOverlay();
  const margin = 8;
  const edge = Math.max(margin, window.innerWidth - margin);
  // 纵向跟随侧栏里被点的那一行（anchorRatio 是它在侧栏视口中的比例——两个视口高度不同，只有
  // 比例可搬），横向贴右缘紧邻侧栏。固定糊在右上角的话，弹窗会压住画面里正在读的那段文字。
  const ratio = typeof anchorRatio === 'number' && isFinite(anchorRatio)
    ? Math.min(1, Math.max(0, anchorRatio))
    : 0;
  const y = Math.max(margin, Math.min(
    Math.max(margin, window.innerHeight - margin), Math.round(window.innerHeight * ratio)));
  const anchorRect = {
    x: edge, y: y, width: 0, height: 0,
    left: edge, top: y, right: edge, bottom: y,
    authoritative: true, // 宿主页上没有对应选区，锚点以这份为准（见 fushiRender）
  };
  fushiSendLookup(value, anchorRect, cueWindow, true, undefined, undefined, valueRuby);
  return true;
};
// 侧栏按 Esc 时关掉页面上的这份弹窗（面板内那份由侧栏自己关）。fushiRemoveContainer 幂等，
// 且会把「查词时暂停」的视频恢复、并回一条 fushiSidePanelLookupGone。
window.fushiCloseLookupFromSidePanel = function () {
  try { fushiRemoveContainer(); } catch (_) { return false; }
  return true;
};
// Side Panel 查词面板真正关闭时由 subtitle-panel.js 转发到这里：恢复由查词暂停的视频。
// 「手动播放→dismiss 消息→面板 close→这里」的环路安全：那时标记已被 play 监听清掉，恢复是 no-op。
window.fushiLookupClosedFromSidePanel = function () {
  fushiResumePausedForLookup();
  return true;
};
window.fushiMineFromSidePanel = function (fields, cueWindow, overwriteNote) {
  fushiSetLookupSource(cueWindow && typeof cueWindow === 'object' ? cueWindow : null, null);
  const sentence = fushiPendingCueWindow ? String(fushiPendingCueWindow.text || '') : '';
  return typeof window.fushiEnqueue === 'function'
    ? window.fushiEnqueue(fields || {}, sentence, overwriteNote || null)
    : { ok: false, reason: 'no-queue' };
};
window.fushiResetAutoLookupDedupe = function () {
  fushiLastAutoLookupKey = '';
  // 指针离开了悬浮字幕：在途期间被吞的那次自动查词随之作废，别在人走后再补查弹出来。
  if (fushiDeferredScan && fushiDeferredScan.auto) fushiDeferredScan = null;
};

// 选区是否落在页面弹窗的 ShadowRoot 里（沿 parentNode 上溯；shadow 顶层节点的 parentNode
// 就是 ShadowRoot 本身）。
function fushiSelectionInsidePopup() {
  const root = window.__fushiRoot;
  const sel = window.fushiSelection && window.fushiSelection.selection;
  let node = sel && sel.startNode;
  for (let guard = 0; root && node && guard < 10000; guard++) {
    if (node === root) return true;
    node = node.parentNode;
  }
  return false;
}
// 嵌套查词保留父层，由独立子 realm 承接结果；每层拥有自己的选区和制卡状态。
//
// highlight=true ⇔ 经 bridge-shim 的 textSelected 进来。app 里 textSelected 只可能来自弹窗
// WebView 自身（整个 document 就是弹窗），扩展里页面与弹窗却共用同一个 window.fushiSelection：
// 页面 Shift 悬停扫描 / 悬浮字幕自动查词调 selectFromPosition 时同样会发 textSelected。只有
// 选区落在弹窗 ShadowRoot 里才是「弹窗内选词 → 递归查词」；页面上的选词若也照开子层，根弹窗
// 在场时按住 Shift 在同一个词上挪几像素就会叠出一层同词子层（每次还白发一笔查词请求），
// 而子层在场会让悬停离开判定永远否决——视频一直停着（用户报「移出去还是暂停」）。
window.__fushiOnLinkClick = function (query, anchor, highlight, ruby) {
  if (highlight === true && !fushiSelectionInsidePopup()) return;
  if (window.fushiNestedPopups) window.fushiNestedPopups.open(query, anchor, highlight, ruby);
};

// BUG-767：计算查词弹窗落点，保证**永不覆盖被查词**。纯函数（不碰 DOM），便于单测。
// anchor：被查词的视口矩形 {x, y, height}（x/y=左上角，height=词高，均视口坐标系）。
// size：弹窗自然尺寸 {width, height}（已按主题 max-height 夹住的可见尺寸）。
// viewport：{width, height}。返回 {left, top, maxHeight}；maxHeight!=null 表示上下两侧
// 都放不下整只弹窗，需把弹窗高度夹到所选一侧的可用空间（内部滚动），故渲染后不会压到词上。
// 旧实现只把 top 夹到边距 8，弹窗高时（词典结果多）会从 8 往下铺开盖住上半屏的词——本函数修掉。
// side（可选，'below' | 'above'）：BUG-2773 强制落在指定一侧（弹窗已显示后锁边复算用）；
// 该侧放不下整只时照样夹高，仍永不覆盖被查词。返回值多带 side = 实际所落一侧。
function fushiComputePlacement(anchor, size, viewport, side) {
  const M = 8; // 视口边距
  const G = 4; // 词与弹窗之间的间隙
  const vw = viewport.width;
  const vh = viewport.height;
  const ax = anchor.x;
  const ay = anchor.y;
  const ah = anchor.height || 0;
  const pw = size.width;
  const ph = size.height;
  // 横向：左对齐词左缘，右/左溢出各自贴边（原行为，未变）。
  let left = ax;
  if (left + pw > vw - M) left = Math.max(M, vw - pw - M);
  if (left < M) left = M;
  // 纵向：词下方 / 上方各自的可用高度（含留出的视口边距）。
  const belowSpace = vh - (ay + ah) - M; // 词底 → 视口底
  const aboveSpace = ay - M;             // 视口顶 → 词顶
  let top;
  let maxHeight = null;
  if (side === 'below') {
    top = ay + ah + G;
    if (ph + G > belowSpace) maxHeight = Math.max(64, belowSpace - G);
    return { left, top, maxHeight, side };
  }
  if (side === 'above') {
    if (ph + G <= aboveSpace) {
      top = ay - G - ph;
    } else {
      maxHeight = Math.max(64, aboveSpace - G);
      top = Math.max(M, ay - G - maxHeight);
    }
    return { left, top, maxHeight, side };
  }
  if (ph + G <= belowSpace) {
    top = ay + ah + G;                   // 下方放得下整只弹窗：落词下方
  } else if (ph + G <= aboveSpace) {
    top = ay - G - ph;                   // 上方放得下整只弹窗：落词上方
  } else if (belowSpace >= aboveSpace) {
    top = ay + ah + G;                   // 两侧都放不下、下方空间更大：贴词下方并夹高度
    maxHeight = Math.max(64, belowSpace - G);
  } else {
    maxHeight = Math.max(64, aboveSpace - G); // 上方空间更大：夹高度使弹窗底恰落词顶之上
    top = Math.max(M, ay - G - maxHeight);
  }
  return { left, top, maxHeight, side: top >= ay + ah ? 'below' : 'above' };
}

// BUG-1726 纯函数：按 fushiComputePlacement 的落点结果算「所选一侧的可用空间上限」（视口 px）。
// 弹窗高度是渲染中的活值（popup.js 逐宏任务追加词典块），落点后仍会长高——调用方把 maxHeight
// 恒夹到该值（并与 theme 上限取 min），任何时序下弹窗都不出视口、不压被查词。
// pos.maxHeight 非空（两侧都放不下）时它本身就是该侧空间，直接用；为空时按落点方向补算。
function fushiPlacementSideMax(pos, anchor, viewport) {
  if (pos.maxHeight != null) return pos.maxHeight;
  const M = 8; // 与 fushiComputePlacement 同源：视口边距
  const G = 4; // 词与弹窗间隙
  const ah = anchor.height || 0;
  const placedBelow = pos.top >= anchor.y + ah; // 落词下方（含无锚点 ah=0 贴鼠标坐标）
  return placedBelow
      ? Math.max(64, viewport.height - pos.top - M) // 弹窗顶 → 视口底（留边距）
      : Math.max(64, anchor.y - G - pos.top);       // 弹窗顶 → 词顶（长高也不压词）
}

// 弹窗尺寸精细化 Phase D：拖拽右下角把手把「起始基准最大宽高 + 本次累计位移」折算成新的基准
// （未缩放）最大宽高并 clamp。纯函数（不碰 DOM），便于单测。
// start：拖拽开始时的基准 {width, height}（= host.style.width / 渲染高÷zoom，未乘 zoom）。
// delta：指针在视口(**已缩放**)坐标系里的累计位移 {dx, dy}；除以 zoom 折回基准尺度
//   （与 place() 里 `pos.left / zoom` 折算同源——host 带 zoom，视口位移 = 基准位移 × zoom）。
// bounds：{minW, minH, maxW, maxH}（基准尺度上下限；maxW/maxH 由视口可用空间÷zoom 得来，已内含
//   BUG-767「不遮词」约束）。zoom<=0 按 1 兜底（不除零）。clamp 上界恒 >= 下界（视口过小也不倒挂）。
function fushiComputeResizedSize(start, delta, zoom, bounds) {
  const z = zoom > 0 ? zoom : 1;
  const clamp = (v, lo, hi) => Math.min(Math.max(v, lo), Math.max(lo, hi));
  const width = clamp(start.width + delta.dx / z, bounds.minW, bounds.maxW);
  const height = clamp(start.height + delta.dy / z, bounds.minH, bounds.maxH);
  return { width: width, height: height };
}

// 基准最大宽/高的允许范围（逻辑像素）定义在 popup-size.js（FUSHI_POPUP_MIN_WIDTH /
// FUSHI_POPUP_MIN_HEIGHT，manifest 里排在本文件之前）。与 app 设置页两滑杆 + Dart 侧
// effective_lookup_size.dart 的 kLookupPopupMin/MaxWidth/Height 单一同源——拖拽把手、
// 扩展「查词框大小」覆盖、滑杆写的是同一个真值，故边界必须一致，否则某条路径能写出别的
// 路径写不出的越界值（app 侧仍会再 clamp 一次兜底）。这里不再复制这两个数字。
const FUSHI_RESIZE_GRIP_SIZE = 18;

// 跳转条画在弹窗外面（popup.js fushiNavOutside 算落点、画）：与把手同一时机跟着弹窗走，挂在同一个
// 父节点上，不进弹窗的滚动区、不盖正文。四周没地方时弹窗让出一条（fushiNavYield = 让掉的高，视口 px）。
let fushiNavYield = 0;
function fushiSyncNavRail() {
  const nav = window.fushiNavOutside;
  if (!fushiHost || !nav) return;
  const r = fushiHost.getBoundingClientRect();
  const word = fushiPlaceAnchor;
  nav.sync({
    parent: document.fullscreenElement || document.body,
    fixed: true,
    card: { left: r.left, top: r.top, width: r.width, height: r.height },
    area: { left: 0, top: 0, width: window.innerWidth, height: window.innerHeight },
    avoid: word ? { left: word.x, top: word.y, width: word.width || 0, height: word.height || 0 } : null,
    // 让过位的先按没让位的高度重新落点，再决定还要不要让。
    onChange: () => { if (fushiNavYield > 0 && !fushiUserResizedPopup) fushiApplyPlacement(); else fushiSyncNavRail(); },
    onYield: (card) => {
      const zoom = parseFloat(fushiHost.style.zoom) || 1;
      fushiNavYield += r.height - card.height;
      fushiHost.style.maxHeight = (card.height / zoom) + 'px';
      fushiHost.style.top = (card.top / zoom) + 'px';
    },
  });
  const rail = fushiNavRailHost();
  if (!rail) return;
  rail.style.visibility = fushiHost.style.visibility;
  if (rail.__fushiRailHooked) return;
  rail.__fushiRailHooked = true;
  fushiMarkSessionHost(rail);
  // 指针在跳转条上 = 还在用这个弹窗（悬停查词离开即续播不算离开）。
  rail.addEventListener('mouseenter', () => {
    fushiPointerOverPopup = true;
    fushiPointerOutsideDocument = false;
    fushiCancelHoverLeave();
    fushiCancelScanDelay();
  });
  rail.addEventListener('mouseleave', () => {
    fushiPointerOverPopup = false;
    fushiScheduleHoverLeave();
  });
}
function fushiNavRailHost() {
  return window.fushiNavOutside ? window.fushiNavOutside.host() : null;
}

// 把拖拽把手移到弹窗当前渲染矩形的右下角（视口坐标；host 是 fixed，坐标即视口系）。
function fushiPositionResizeGrip() {
  fushiSyncNavRail();
  if (!fushiResizeGrip || !fushiHost) return;
  const r = fushiHost.getBoundingClientRect();
  const s = FUSHI_RESIZE_GRIP_SIZE;
  fushiResizeGrip.style.left = (r.right - s) + 'px';
  fushiResizeGrip.style.top = (r.bottom - s) + 'px';
}

// Phase D：把拖出来的最终基准最大宽高经 background → app（POST /api/extension/popup-size）。
// app 侧 clamp(250-2000/200-1600) + 「拖即解锁」extensionPopupIndependentSize=true + 写扩展键，
// 下一次查词 browserExtensionThemeColors 读新 extensionPopupEffectiveSize 即以新尺寸下发（闭环）。
function fushiSendPopupSize(maxWidth, maxHeight) {
  try {
    chrome.runtime.sendMessage(
      { type: 'popupSize', maxWidth: Math.round(maxWidth), maxHeight: Math.round(maxHeight) },
      () => { void chrome.runtime.lastError; });
  } catch (_) { /* 扩展上下文失效：静默（尺寸只是没落库，不崩查词） */ }
}

// BUG-3142：拖右下角改了弹窗宽度后当前词条不重排，要重新查词才对。popup.js 的多列 masonry
// 把每张词典卡的宽度 / 位置写成 inline px（列宽按铺排那一刻的容器宽算），只在 window resize /
// 卡片自身高度变化时重铺；扩展弹窗是宿主页里一个可调宽的 host，宿主页 window 根本没变，
// 于是卡片停在旧列宽上（拖窄被裁、拖宽留白）。改宽就是这份布局的输入变了：直接调 popup.js
// 对宿主开放的重铺入口（in-app 改列数也走它），拖动中按帧合并、松手再落实一次。
function fushiRelayoutPopupContent() {
  if (!fushiHost) return;
  try {
    if (typeof window.fushiRelayoutDictionaries === 'function') window.fushiRelayoutDictionaries();
  } catch (_) { /* 弹窗已销毁 */ }
}
let fushiRelayoutRaf = 0;
function fushiScheduleRelayoutPopupContent() {
  if (fushiRelayoutRaf) return;
  if (typeof requestAnimationFrame !== 'function') { fushiRelayoutPopupContent(); return; }
  fushiRelayoutRaf = requestAnimationFrame(() => {
    fushiRelayoutRaf = 0;
    fushiRelayoutPopupContent();
  });
}

// 在把手上装拖拽逻辑（每个 grip 只装一次）。pointerdown 快照起始基准 + 视口可用空间夹取上界，
// pointermove 经纯函数 fushiComputeResizedSize 实时改 host 的 width/maxHeight（place() 只在查词当
// 帧跑一次、无 rAF 循环，故手动尺寸不会被每帧覆盖回去），pointerup 落库并经 bridge 回写 app。
function fushiInstallResizeDrag(grip) {
  if (!grip || grip.__fushiResizeHooked) return;
  grip.__fushiResizeHooked = true;
  const down = (x, y) => {
    if (!fushiHost || !fushiResizeBox) return;
    const box = fushiResizeBox;
    const z = box.zoom > 0 ? box.zoom : 1;
    const baseW = parseFloat(fushiHost.style.width) || 0;
    // 当前基准高度：host 渲染高÷zoom（style.maxHeight 可能是 min()/px/未设 → 用真实 rect 最稳）。
    // 给跳转条让掉的那一截也是用户的尺寸，要算回来。
    const baseH = (fushiHost.getBoundingClientRect().height + fushiNavYield) / z;
    fushiResizeDrag = {
      startX: x, startY: y, baseW: baseW, baseH: baseH, zoom: z,
      moved: false,
      bounds: {
        minW: FUSHI_POPUP_MIN_WIDTH, minH: FUSHI_POPUP_MIN_HEIGHT,
        // 视口可用空间（右/下边界 − 弹窗左上角）÷zoom = 基准尺度上界；不撑出视口、不遮被查词。
        maxW: (box.maxRight - box.left) / z,
        maxH: (box.maxBottom - box.top) / z,
      },
    };
  };
  const move = (x, y) => {
    if (!fushiResizeDrag || !fushiHost) return;
    const d = fushiResizeDrag;
    // 位移超阈值才算真拖拽（区分纯点击与拖动，见 up() 的「拖即解锁」门控）。
    if (!d.moved && Math.abs(x - d.startX) + Math.abs(y - d.startY) > 3) {
      d.moved = true;
      // BUG-1726：真拖动即停自动复位——手动尺寸从此优先，落点 ResizeObserver 不再改写几何
      //（否则拖大一格就被复算按内容高度收回去，与用户打架）。
      fushiUserResizedPopup = true;
    }
    const size = fushiComputeResizedSize(
      { width: d.baseW, height: d.baseH },
      { dx: x - d.startX, dy: y - d.startY },
      d.zoom, d.bounds);
    fushiHost.style.width = size.width + 'px';
    d.height = size.height;
    fushiHost.style.maxHeight = size.height + 'px';
    fushiHost.style.top = (fushiResizeBox.top / d.zoom) + 'px';
    fushiNavYield = 0;
    fushiPositionResizeGrip();
    fushiScheduleRelayoutPopupContent();
  };
  const up = () => {
    const d = fushiResizeDrag;
    fushiResizeDrag = null;
    // 拖即解锁：仅当本次确实拖动过（位移超阈值）才回写尺寸 + 翻 independent；
    // 纯点击（把手盖住的内容点击）不脱钩「跟随 app 内尺寸」（BUG review LOW）。
    if (!d || !fushiHost || !d.moved) return;
    // 松手再铺一次（拖动中按帧合并的那次可能还没跑，最终宽度必须落实）。
    fushiRelayoutPopupContent();
    const w = parseFloat(fushiHost.style.width);
    const h = d.height;
    if (w > 0 && h > 0) fushiSendPopupSize(w, h);
  };
  grip.addEventListener('pointerdown', (e) => {
    if (e.button !== undefined && e.button !== 0) return;
    e.preventDefault();
    e.stopPropagation();
    try { grip.setPointerCapture(e.pointerId); } catch (_) { /* 某些上下文无指针捕获 */ }
    down(e.clientX, e.clientY);
  });
  grip.addEventListener('pointermove', (e) => {
    if (!fushiResizeDrag) return;
    e.preventDefault();
    move(e.clientX, e.clientY);
  });
  grip.addEventListener('pointerup', (e) => {
    e.preventDefault();
    e.stopPropagation();
    try { grip.releasePointerCapture(e.pointerId); } catch (_) { /* 同上 */ }
    up();
  });
  grip.addEventListener('pointercancel', () => { up(); });
}

// 确保拖拽把手已创建并挂到弹窗同父节点（fullscreenElement||body，与高亮层同源，全屏也可见）。
function fushiEnsureResizeGrip() {
  const parent = document.fullscreenElement || document.body;
  if (!parent) return;
  if (!fushiResizeGrip) {
    const g = document.createElement('div');
    g.id = 'fushi-popup-resize-grip';
    fushiMarkSessionHost(g);
    // 顶层 fixed；z-index 与 host 齐平（同值时 DOM 靠后者胜出 → 把手可点）；斜纹视觉暗示可拖。
    g.style.cssText =
      'position:fixed;left:0;top:0;width:' + FUSHI_RESIZE_GRIP_SIZE + 'px;height:' +
      FUSHI_RESIZE_GRIP_SIZE + 'px;z-index:2147483647;cursor:nwse-resize;' +
      'pointer-events:auto;touch-action:none;' +
      'background:linear-gradient(135deg,transparent 0 46%,rgba(128,128,128,0.75) 46% 54%,' +
      'transparent 54% 66%,rgba(128,128,128,0.75) 66% 74%,transparent 74%);' +
      // 与弹窗同显隐（fushiSetPopupShown）：弹窗还藏着时新建的把手不能先露出来。
      'visibility:' + (fushiHost && fushiHost.style.visibility === 'hidden' ? 'hidden' : 'visible') + ';';
    fushiInstallResizeDrag(g);
    fushiResizeGrip = g;
  }
  if (fushiResizeGrip.parentNode !== parent) parent.appendChild(fushiResizeGrip);
}

// 根层内容渲染；嵌套查词由 nested-popup-host 创建独立 realm，不重渲染父层。
function fushiRenderEntries(popupJson) {
  const parseStartedAt = performance.now();
  let parseError = null;
  try { window.lookupEntries = JSON.parse(popupJson); }
  catch (error) {
    window.lookupEntries = [];
    parseError = String(error && error.message || error);
  }
  const parseMs = performance.now() - parseStartedAt;
  if (fushiLookupPerfContext) {
    fushiReportLookupPerf({
      id: fushiLookupPerfContext.id,
      surface: 'page-popup',
      stage: 'inner-json-parse',
      term: fushiLookupPerfContext.term,
      maximumTerms: fushiLookupPerfContext.maximumTerms,
      innerJsonParseMs: Number(parseMs.toFixed(1)),
      parsedEntryCount: Array.isArray(window.lookupEntries) ? window.lookupEntries.length : 0,
      ...(parseError ? { error: 'inner JSON parse: ' + parseError } : {}),
    });
  }
  if (parseError) {
    if (fushiContainer) {
      fushiContainer.innerHTML = '<div class="no-results">' + fushiTr('lookup_parse_failed') + '</div>';
    }
    return false;
  }
  window._noResultsMessage = 'No results';
  window.__fushiOnTapOutside = function () {
    if (window.fushiNestedPopups) window.fushiNestedPopups.dismissChildren();
  };
  // BUG-2190：与 app 内 popup_settings_injection 同值——外字/词典插图登记进 fields.dictionaryMedia
  // 并导出成 <img src="fushi_dict_N.ext">，服务端 /api/mine 落缓存后嵌进卡片。不设它时
  // popup.js 只能把外字退化成 alt 文本（用户卡片上「［参考］」压正文的来源之一）。
  window.embedMedia = true;
  // 多句合一制卡：换词即新草稿（宿主计数 + popup.js 镜像同时归零，与 app 内换词注入同步）；
  // 「调整上下文」按钮只在整轨能定位当前句时渲染（DOM 采样伪轨没有上一句/下一句）。
  fushiWriteSentenceDraft(fushiRootSentenceDraft, null);
  window.sentenceContextPreviewEnabled = fushiLookupIsPageOrigin() || !!fushiCurrentCueLocation();
  window.i18nCtx = fushiCtxI18n();
  fushiBindPopupPerfContext(fushiLookupPerfContext);
  if (typeof window.renderPopup === 'function') window.renderPopup();
  return true;
}

// 把 app 下发的弹窗尺寸镜像进 storage，供扩展设置页回显「当前多大」（它拿不到查词响应）。
// 只写变化值（storage.set 会触发 onChanged，无脑写会让设置页每次查词都闪一下）。
let fushiMirroredPopupSize = null;
function fushiMirrorPopupSize(width, height) {
  const w = Math.round(width);
  const h = Math.round(height);
  if (fushiMirroredPopupSize &&
      fushiMirroredPopupSize.width === w && fushiMirroredPopupSize.height === h) {
    return;
  }
  fushiMirroredPopupSize = { width: w, height: h };
  try { chrome.storage.local.set({ popupSizeFromApp: fushiMirroredPopupSize }); } catch (_) {}
}

// 把查词响应下发的主题变量套到弹窗上。applyBox=false 时只套颜色/行为类变量，**不碰 host 的
// 尺寸盒**（width/maxWidth/maxHeight/zoom），保留当前落点计算出来的 maxHeight。
// 查词弹窗外观（样式在 content-css-overlay.css）。风格 = 扩展设置 extensionStyle：
// · 液态玻璃（@supports 段，取不到 backdrop-filter 的内核整段不生效、卡片保持不透明）：弹窗根 c 挂
//   .fushi-glass = 半透明填充；c 所在 shadow root 的宿主（#fushi-popup-host，固定尺寸、内部滚动的
//   那只卡）挂 data-fushi-glass="light|dark" = 背景模糊 + 圆角 + 细描边。
// · M3E：不挂玻璃钩子，宿主挂 data-style="m3e" = 实色卡 + 大圆角 + MD3 投影。
// 圆角变量 --fushi-radius-card 原本只 setProperty 在 c 上，宿主是 c 的父级读不到，这里同值补到
// 宿主。玻璃关时（墨水屏 / M3E）两个玻璃钩子一并摘掉（同一宿主上即时复原）。
function fushiApplyGlass(c, enabled, radius) {
  if (!c) return;
  const root = typeof c.getRootNode === 'function' ? c.getRootNode() : null;
  const host = (root && root.host) || null;
  if (c.classList) {
    if (enabled) c.classList.add('fushi-glass');
    else c.classList.remove('fushi-glass');
  }
  if (!host) return;
  host.setAttribute('data-style', fushiExtensionStyle());
  if (typeof radius === 'string' && radius) {
    host.style.setProperty('--fushi-radius-card', radius);
  }
  if (enabled) {
    const dark = c.getAttribute && c.getAttribute('data-theme') === 'dark';
    host.setAttribute('data-fushi-glass', dark ? 'dark' : 'light');
  } else {
    host.removeAttribute('data-fushi-glass');
  }
}

// 最近一次建立尺寸盒用的主题（扩展字号覆盖变化时就地重算 zoom，不必重新查词）。
let fushiLastBoxTheme = null;
if (typeof fushiOnPopupFontSizeChange === 'function') {
  fushiOnPopupFontSizeChange(function () {
    if (!fushiHost || !fushiContainer || !fushiLastBoxTheme) return;
    const box = fushiResolvePopupBox(fushiLastBoxTheme, null);
    fushiHost.style.zoom = String(box.zoom);
    try { fushiApplyPlacement(); } catch (_) { /* 弹窗已销毁 */ }
    fushiPositionResizeGrip();
    fushiRelayoutPopupContent();
  });
}

// 弹窗里改了设置（bridge-shim.js popupSettings）：换上新主题变量，尺寸盒重算落点；动到词条本身的才重画。
window.__fushiOnPopupSettings = function (data) {
  if (!fushiHost || !fushiContainer) return;
  const contentChanged = fushiPopupContentChanged(
    fushiLastBoxTheme && { headerButtons: window.__fushiHeaderButtons, theme: fushiLastBoxTheme }, data);
  window.__fushiHeaderButtons = data.headerButtons || null;
  fushiApplyTheme(fushiContainer, data.theme, true);
  try { fushiApplyPlacement(); } catch (_) { /* 弹窗已销毁 */ }
  fushiPositionResizeGrip();
  if (typeof window.fushiSettingsChanged === 'function') window.fushiSettingsChanged(contentChanged);
};

function fushiApplyTheme(c, theme, applyBox) {
  if (!theme || typeof theme !== 'object') return;
  for (const k in theme) {
    if (typeof theme[k] === 'string') c.style.setProperty(k, theme[k]);
  }
  // BUG-688：data-theme 也跟 app 主题（--fushi-color-scheme），覆盖 fushiEnsureContainer
  // 里基于宿主页 prefers-color-scheme 的初值。否则 app 浅色 + 宿主页深色时，content.css 的
  // [data-theme="dark"] 块给黑底/白字，却套上 app 浅色的 --md-* 米白 surface = 主题分裂
  // （用户报「和 app 内完全不一样」：黑底 + 米卡 + 灰字）。主题单一来源于 app，与 in-app 一致。
  // 扩展主题显式 light/dark 时压过 app 的值（background.js 已把同一个值作为 colorScheme
  // 提示带进查词请求，app 按它生成 --md-*，两边一致）；auto 时照旧跟 app。
  const cs = theme['--fushi-color-scheme'];
  const effective = fushiResolveTheme(cs);
  if (effective === 'dark' || effective === 'light') c.setAttribute('data-theme', effective);
  // 扩展选了预设 / 自定义调色板（theme.js extensionPalette 非 fushi/app）时，弹窗的 --md-* 等
  // 颜色项按同一款调色板覆盖，与设置页 / 侧边栏 / 字幕覆盖层同色；跟随 Fushi 时照旧吃 app 的。
  if (window.fushiTheme && typeof window.fushiTheme.applyPopupPalette === 'function') {
    window.fushiTheme.applyPopupPalette(c, effective, theme);
  }
  // 多列词典（masonry）根因修：popup.js 的 dictColumns() 与 updateEffectiveDictColumns()
  // 都从 document.documentElement 读 --dict-columns（in-app 时 documentElement 就是弹窗自身
  // 文档，注入在那里）。扩展里弹窗挂在宿主页的 shadow root，上面把 --dict-columns 连同其它
  // theme 变量 setProperty 到 #entries-container（c）——masonry 读 documentElement 读不到 →
  // 恒 1 列，且 updateEffectiveDictColumns 把 --dict-columns-effective 算成 1 写回
  // documentElement 又继承进 grid，连 CSS grid 兜底也塌成单列（用户报「浏览器多列不生效」）。
  // 这里把列数额外落到宿主页 documentElement（与 in-app dictionary_popup_webview 同源、整数
  // 字符串），让 masonry 读数、effective 收敛、grid 继承三条路径全部命中。命名空间自定义属性，
  // 宿主页 CSS 不消费，无副作用。
  const dictCols = theme['--dict-columns'];
  if (typeof dictCols === 'string' && dictCols) {
    try {
      document.documentElement.style.setProperty('--dict-columns', dictCols);
    } catch (_) { /* 宿主页禁写 style 时静默：多列退化为单列，不崩查词 */ }
  }
  // 「滑动关闭」偏好（app enableSwipeToClose）随 theme 下发（'1'/'0'）；置位后弹窗宿主上已挂的
  // 水平拖关手势才真正关窗（缺该 key = 旧 app，保持关闭，向后兼容）。
  fushiSwipeCloseEnabled = theme['--fushi-swipe-close'] === '1';
  // BUG-1026：查词弹窗滚轮速度倍率随 theme 下发（app popupWheelSpeed）→ 设同名全局供
  // popup.js 的 wheel 监听器读（content/popup 同隔离世界共享 window）。非法/缺失 → 1.0。
  {
    const ws = parseFloat(theme['--fushi-wheel-speed']);
    window.__fushiPopupWheelSpeed = (isFinite(ws) && ws > 0) ? ws : 1;
  }
  // BUG-2284：墨水屏「瞬时滚动」随 theme 下发（app popupInstantScroll）→ 设同名全局供
  // popup.js 的 wheel 监听器读（滚轮改成每次跳固定距离）。缺该 key = 旧 app，保持关闭。
  window.__fushiPopupInstantScroll = theme['--fushi-instant-scroll'] === '1';
  // 瞬时滚动的滚轮步长（占视口比例）随 theme 下发（app popupInstantScrollWheelStep）→
  // 设同名全局；popup.js 侧非法/缺失回退到自己的常量（缺该 key = 旧 app，行为不变）。
  {
    const step = parseFloat(theme['--fushi-instant-scroll-wheel-step']);
    window.__fushiPopupInstantScrollWheelStep = (isFinite(step) && step > 0) ? step : undefined;
  }
  // BUG-2397 / BUG-4935：弹窗显示偏好（音调去重、词频聚合、自动展开行数、折叠开关与逐本
  // 折叠 / 展开名单……）随 theme 下发 → 落到 popup.js 读的同名全局（content/popup 同隔离世界
  // 共享 window）。解码收口在 vendor/dict-media.js，侧边栏 / 嵌套层走同一个函数。
  applyFushiPopupDisplayPrefs(theme);
  // 「⋯」里的「弹窗设置」与拖侧边把手：app 说得出设置才给（旧 app / 无头服务端不下发这个键）。
  window.__fushiPopupSettingsHost = theme['--fushi-popup-settings'] === '1' ? 'embed' : null;
  // 玻璃只在扩展风格 = 液态玻璃时上（与 app 设计系统选什么无关）；app 开墨水屏时随 theme 下发
  // --fushi-glass: '0'，两种风格都保持不透明；缺该 key（旧 app）按风格走。减少透明度 /
  // 不支持 backdrop-filter 的回落由 content.css 自己的 @media / @supports 负责。
  fushiApplyGlass(c, theme['--fushi-glass'] !== '0' && fushiExtensionStyle() === 'glass',
    theme['--fushi-radius-card']);
  // M3E 视觉层（popup.css html.fushi-m3e → content.css :where(#entries-container).fushi-m3e）：与 app
  // 内弹窗同一套 M3E 卡片 / 标签 / 按钮；墨水屏不挂。
  if (window.fushiTheme && typeof window.fushiTheme.applyPopupStyle === 'function') {
    window.fushiTheme.applyPopupStyle(c, theme['--fushi-glass'] === '0');
  }
  // BUG-688：尺寸盒 + zoom 落到 host（视口坐标，确定宽度 → header 满宽、按钮右推、不再全屏铺开）。
  if (applyBox && fushiHost) {
    // 尺寸真相源是 app 下发的 theme（扩展设置页「查词框大小」写的也是它，经
    // POST /api/extension/popup-size）。视口夹取交给下面 fushiPlacePopup 的既有逻辑
    // （它还要额外满足「不遮住被查词」），这里只解析出基准尺度的宽/高/zoom，不传 viewport。
    fushiLastBoxTheme = theme;
    const box = fushiResolvePopupBox(theme, null);
    // 设置页要显示「当前多大」，但它读不到查词响应。这里把下发值镜像进 storage 供其回显。
    // 只是镜像，不参与任何决策——真相源仍是 app。
    fushiMirrorPopupSize(box.width, box.maxHeight);
    fushiHost.style.width = box.width + 'px';
    const boxZoom = (box.zoom > 0 && isFinite(box.zoom)) ? box.zoom : 1;
    // CSS zoom multiplies max-width too; divide viewport budget by zoom so
    // zoomed extension popups never overflow narrow viewports.
    fushiHost.style.maxWidth = window.innerWidth > 0
      ? Math.max(120, (window.innerWidth - 16) / boxZoom) + 'px'
      : 'calc(100vw - 16px)';
    // BUG-1726：记住原始 maxHeight（CSS 串 + px 数）。落点/复算写 maxHeight 时把
    // 「所选一侧可用空间」与它取 min 写回——夹取只缩不放，不放大用户配置的弹窗上限。
    fushiHostBaseMaxHeight = 'min(' + box.maxHeight + 'px, 80vh)';
    fushiThemeMaxHeightPx = box.maxHeight;
    fushiHost.style.maxHeight = fushiHostBaseMaxHeight;
    fushiHost.style.zoom = String(box.zoom);
  }
  // 右侧滚动条那一列与卡片同色（用户群 10-09「右侧条」）：卡片底色画在 shadow 里的
  // #entries-container 上，而它的宽度不含宿主滚动条那一列——那一列此前透出网页底色，深色弹窗
  // 贴在浅色网页上就是一条白边。明暗 / 液态玻璃 / 调色板都已落到卡片上，此刻量到的底色就是
  // 那一列该有的颜色；content.css 的 #fushi-popup-host 规则用它只画最右一列（见那里的说明）。
  fushiPaintHostGutter(fushiHost, c);
}

function fushiPaintHostGutter(host, c) {
  if (!host || !host.style || typeof host.style.setProperty !== 'function') return;
  let bg = '';
  try { bg = typeof getComputedStyle === 'function' && c ? getComputedStyle(c).backgroundColor : ''; } catch (_) { bg = ''; }
  if (!bg || bg === 'transparent' || /^rgba\([^)]*,\s*0\)$/.test(bg)) host.style.removeProperty('--fushi-host-gutter');
  else host.style.setProperty('--fushi-host-gutter', bg);
}

function fushiRender(popupJson, termLen, theme, anchorRect) {
  const c = fushiEnsureContainer();
  // 换了词：上一个词开着的「弹窗设置」不留到这个词上。
  if (window.__fushiCloseSettings) window.__fushiCloseSettings();
  // BUG-530：查词响应带回当前 app 主题色（--md-*），套到弹窗容器上，弹窗实时跟随用户主题
  // （改主题下次查词即变）。无 theme 时用 popup.css 里的深色兜底。首次查词要建立弹窗几何，
  // 故连尺寸盒一并套上（applyBox=true）；嵌套查词走 fushiRenderNested，不碰尺寸盒。
  fushiApplyTheme(c, theme, true);
  // TODO-1272：被查词高亮改为「扩展自绘覆盖层」，取词的视口 rects 也一并作弹窗锚点（不再贴鼠标坐标）。
  // 旧实现走 selection.js highlightSelection 的 DOM 包裹路径（<span class="fushi-dict-highlight">
  // 直接改宿主页文本节点）：动态站点（React/Vue/视频字幕逐帧重渲染）框架 diff / MutationObserver
  // 会在下一帧把这个凭空多出的 span revert 掉 → 高亮闪一下就没（用户报「非常容易消失」）。改画
  // 扩展自有的顶层 fixed 覆盖层：宿主页重绘/事件都碰不到它，保持到弹窗关闭。高亮前 termLen 个字。
  // authoritative 锚点=调用方明确知道宿主页上没有对应选区（侧栏交来的词）：跳过整段选区
  // 探测。不跳的话，下面 highlightSelection 的无选区兜底会把**上一轮**查词的 bbox 当锚点，
  // 弹窗落到上一个词旁边，还可能把那处重新点亮。
  let wordRect = anchorRect && anchorRect.authoritative === true ? anchorRect : null;
  // BUG-3336：只有从宿主页选区量到 rects 的这一窗才能随滚动重量、跟随（见 fushiOnPageScroll）。
  fushiHighlightTermLen = 0;
  if (!wordRect) try {
    const hl = fushiSelectionRects(termLen);
    if (hl.rects.length) {
      fushiDrawHighlightOverlay(hl.rects); // 覆盖层高亮：宿主页 DOM 重绘/事件冲不掉它
      wordRect = hl.bounds;
      fushiHighlightTermLen = termLen;
    } else if (window.fushiSelection && typeof window.fushiSelection.highlightSelection === 'function' &&
        !(window.fushiSelection.selection && window.fushiSelection.selection.ranges &&
          window.fushiSelection.selection.ranges[0] &&
          fushiNodeInEditable(window.fushiSelection.selection.ranges[0].startContainer))) {
      // 兜底：selection 结构异常（无 ranges）时退回旧的 bbox 计算，只为拿锚点，不画 DOM 包裹高亮。
      // 被查词落在宿主可编辑区时跳过——扩展里 highlightSelection 走 DOM 包裹路径
      // （__fushiCssHighlightsSupported=false），改写编辑器文本节点会打散其内部模型与 caret。
      wordRect = window.fushiSelection.highlightSelection(termLen);
    }
  } catch (_) { wordRect = null; }
  // TODO-1218②：取词 rects 拿不到（并发 selectText 清了 selection）时用查词时快照的锚点，避免退回鼠标坐标。
  if (!wordRect && anchorRect) wordRect = anchorRect;
  // 弹窗已开着时换词（悬停扫词）不重播入场动画，只在新开的那一下播。
  const freshOpen = c.style.visibility !== 'visible';
  // 先隐藏放到左上角渲染，量出真实尺寸后再夹取到视口内显示——否则词在屏幕底/右时，
  // 弹窗直接放词处会溢出到浏览器窗口外/被裁（用户报「弹窗进到浏览器外面」）。
  // 外框（宿主：玻璃模糊 / 投影 / 描边）与内容一起藏、一起放——只藏内容的话，等落点与尾批
  // （rAF + 最多 FUSHI_REVEAL_WAIT_MS + 首查的样式门）期间宿主照样上屏，用户先看到一块空的
  // 毛玻璃底板，内容过一会儿才出来。
  fushiSetPopupShown(c, false);
  if (fushiHost) { fushiHost.style.left = '0px'; fushiHost.style.top = '0px'; }
  // BUG-1726：新一次查词重置落点会话——锚点重记、手动尺寸标记清零（applyBox 刚把宽高从
  // theme 重写，上一窗的手动尺寸本就随新查词失效，自动复算恢复接管）。
  fushiPlaceAnchor = wordRect || null;
  fushiPlaceSide = null;
  fushiPlacedSide = null;
  fushiUserResizedPopup = false;
  fushiRenderEntries(popupJson);
  const reveal = () => {
    // BUG-2773：显示即锁边——此后尾批长高只在这一侧夹高/伸展，不再上下翻。
    fushiPlaceSide = fushiPlacedSide;
    // 外框与内容同一任务里放出，入场动画加在同一个宿主上：模糊层与内容同帧出现、同一条
    // opacity/transform 曲线进场。
    fushiSetPopupShown(c, true);
    if (freshOpen) fushiPlayPopupEnter(fushiHost, fushiPlaceSide);
    fushiReportVisibleAfterPaint(fushiLookupPerfContext, c);
  };
  const place = () => {
    // BUG-688/BUG-767/BUG-1726：量实测尺寸 → 纯函数落点 → 写回 host + 记录 Phase D 夹取
    // 上下文，全部收进 fushiApplyPlacement（首帧与 ResizeObserver 复算共用同一份实现/锚点）。
    fushiApplyPlacement();
    // BUG-1726：popup.js 此刻还在逐宏任务追加词典块（弹窗会继续长高），挂观察器随尺寸复算。
    fushiObservePopupResize();
    // 样式表走 <link> 且尚未应用（预取没赶上的首查）：把「显示」扣到样式落地之后——
    // 落点已按当前布局尽力算过，settle 里还会按最终样式再复算一次。同步 <style> 路径
    // fushiCssLink 恒为 null，直接放行，不多等一帧。
    const gate = fushiCssLink && fushiCssLink.__fushiCssGate;
    const revealWhenComplete = () => fushiRevealWhenRenderComplete(freshOpen, reveal);
    if (!(gate && gate.add(revealWhenComplete))) revealWhenComplete();
  };
  requestAnimationFrame(place);
}

// 查词弹窗整体显隐：内容根 c、shadow 宿主（玻璃 backdrop-filter / M3E 投影 / 描边都画在它上面）
// 与右下角拖拽把手一起切。visibility 不影响布局，落点测量照常；隐藏期间三者都不画。
// 只藏 c 不藏宿主 = 先露一块空模糊底板（嵌套子层 nested-popup-host.js 一直是整框一起藏）。
function fushiSetPopupShown(c, shown) {
  const v = shown ? 'visible' : 'hidden';
  if (c) c.style.visibility = v;
  if (fushiHost) fushiHost.style.visibility = v;
  if (fushiResizeGrip) fushiResizeGrip.style.visibility = v;
  const rail = fushiNavRailHost();
  if (rail) rail.style.visibility = v;
}

// 2026-10-04 22:56 录屏（子层同款，见 nested-popup-host.js reveal）：popup.js 首词条同步渲染、
// 尾批在宏任务里补建（_renderInProgress=true）。新开的弹窗若此刻就显示，用户先看到一条只有
// 首词条的矮卡，尾批建完再「啪」地长到全高。新开时等尾批完成（popupRendered 终发经
// bridge-shim 调 window.__fushiOnRendered）再显示，最多等 FUSHI_REVEAL_WAIT_MS；弹窗已开着
// 换词（悬停扫词）不等，保持即时。
const FUSHI_REVEAL_WAIT_MS = 260;
let fushiPendingReveal = null;
function fushiCancelPendingReveal() {
  if (!fushiPendingReveal) return;
  clearTimeout(fushiPendingReveal.timer);
  fushiPendingReveal = null;
}
function fushiRevealWhenRenderComplete(freshOpen, reveal) {
  fushiCancelPendingReveal();
  if (!freshOpen || window._renderInProgress !== true) { reveal(); return; }
  const pending = { reveal, timer: 0 };
  const fire = () => {
    if (fushiPendingReveal !== pending) return;
    fushiPendingReveal = null;
    clearTimeout(pending.timer);
    // 尾批期间高度在变：显示前按终高再落一次点（同一锚点、同一纯函数）。
    fushiApplyPlacement();
    reveal();
  };
  pending.fire = fire;
  pending.timer = setTimeout(fire, FUSHI_REVEAL_WAIT_MS);
  fushiPendingReveal = pending;
}
window.__fushiOnRendered = function () {
  if (typeof window.fushiOfferRegion === 'function') window.fushiOfferRegion();
  if (fushiPendingReveal && window._renderInProgress !== true) fushiPendingReveal.fire();
};

// 查词弹窗入场：落点已算好、锁边之后才播，只动 opacity + 轻微位移/缩放（合成器线程），
// 原点在贴词的那条边上——像从被查词处长出来。玻璃（宿主的 backdrop-filter）第一帧就在；
// 系统要求减少动态效果时不播。嵌套子层同一套参数（nested-popup-host.js playEnter）。
function fushiPlayPopupEnter(host, side) {
  if (!host || typeof host.animate !== 'function') return;
  try {
    if (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  } catch (_) { /* matchMedia 不可用：照常播 */ }
  const above = side === 'above';
  host.style.transformOrigin = above ? '50% 100%' : '50% 0%';
  try {
    host.animate([
      { opacity: 0, transform: 'translateY(' + (above ? 6 : -6) + 'px) scale(0.97)' },
      { opacity: 1, transform: 'none' },
    ], { duration: 180, easing: 'cubic-bezier(0.2, 0, 0, 1)' });
  } catch (_) { /* WAAPI 不可用：直接显示 */ }
}

// BUG-1726：用当前实测尺寸 + 记录的锚点（fushiPlaceAnchor）跑一次落点并写回 host。
// fushiRender 的首帧 place 与 ResizeObserver 复算共用这一份——同一锚点、同一纯函数，弹窗
// 长高只会在「不压词、不出视口」的约束内翻边/夹高，不会重找锚点。
function fushiApplyPlacement() {
  const c = fushiContainer;
  if (!fushiHost || !c) return;
  const wordRect = fushiPlaceAnchor;
  // BUG-688：host 带 zoom，fixed 坐标/夹高/maxWidth 写入前除以 zoom；zoom 缺省 1 时零影响。
  const zoom = parseFloat(fushiHost.style.zoom) || 1;
  if (window.innerWidth > 0) {
    fushiHost.style.maxWidth = Math.max(120, (window.innerWidth - 16) / zoom) + 'px';
  }
  // BUG-688：量 host 的 rect（被 max-height 夹住=可见尺寸）作宽度与首选高度。
  const hostRect = fushiHost.getBoundingClientRect();
  // BUG-1726：高度取「容器内容自然高度」与 host 可见高的较大者——host 被 maxHeight 夹住后
  // rect 不再长高，容器（overflow:visible）仍如实反映内容还想要多高（否则上一轮夹高会把复算
  // 卡死在旧高度）；再按 theme 上限封顶，不让超长内容按一个永远渲染不出的高度去翻边。
  let height = hostRect.height;
  try {
    const contentH = c.getBoundingClientRect().height;
    if (contentH > height) height = contentH;
  } catch (_) { /* 容器 rect 不可量：用 host 可见高 */ }
  // CSS zoom 下 px 长度渲染值 ×zoom、vh 不随 zoom 缩放——与 fushiApplyTheme 写入的
  // min(<theme px>, 80vh) 的真实渲染上限对齐。
  const themeCap = fushiThemeMaxHeightPx > 0
      ? Math.min(fushiThemeMaxHeightPx * zoom, 0.8 * window.innerHeight)
      : 0;
  if (themeCap > 0 && height > themeCap) height = themeCap;
  // 锚点=被查词的视口坐标。容器 position:fixed（BUG-530 全屏可见），坐标即视口系，故**不加**
  // scrollX/Y（加了反而在滚动页面上错位）。拿不到 bbox → 回落最后鼠标视口坐标。
  const ax = wordRect ? wordRect.x : fushiLastX;
  const ay = wordRect ? wordRect.y : fushiLastY;
  const ah = wordRect ? wordRect.height : 0;
  const anchor = { x: ax, y: ay, height: ah };
  const viewport = { width: window.innerWidth, height: window.innerHeight };
  // BUG-2773：选边。已显示的弹窗沿用锁定的一侧；未锁时若 popup.js 尾批仍在追加词典块
  // （_renderInProgress），此刻的高度只是首词条，按它选边必然「先落下方、长高后翻上去」——
  // 改按弹窗最终可能长到的高度（theme 上限）选边，位置仍按当前实测高度算，贴词不留空。
  let side = fushiPlaceSide;
  if (!side) {
    const planHeight = (window._renderInProgress && themeCap > height) ? themeCap : height;
    side = fushiComputePlacement(
      anchor, { width: hostRect.width, height: planHeight }, viewport).side;
  }
  // BUG-767：落点交给纯函数算，保证永不覆盖被查词（旧逻辑翻到词上方时会被夹到边距 8 → 盖住词）。
  const pos = fushiComputePlacement(
    anchor, { width: hostRect.width, height: height }, viewport, side);
  fushiPlacedSide = pos.side;
  // BUG-767/BUG-1726：maxHeight 恒夹到所选一侧可用空间（两侧都放不下时 pos.maxHeight 本身就是
  // 该值），并与 theme 原始上限取 min——即使此刻放得下，渲染继续把弹窗撑高时任何时序下都不出
  // 视口、不压词（ResizeObserver 不可用的老 WebView 也被这一层兜住）。
  const sideMax = fushiPlacementSideMax(pos, anchor, viewport);
  fushiHost.style.maxHeight = fushiHostBaseMaxHeight
      ? 'min(' + fushiHostBaseMaxHeight + ', ' + (sideMax / zoom) + 'px)'
      : (sideMax / zoom) + 'px';
  fushiNavYield = 0;
  fushiHost.style.left = (pos.left / zoom) + 'px';
  fushiHost.style.top = (pos.top / zoom) + 'px';
  // Phase D：记录本次落点的视口可用空间夹取上下文（视口坐标；host fixed，pos.* 即视口系），
  // 供拖拽把手把视口位移折回基准并夹取——不撑出视口、且拖大也不遮被查词（BUG-767 延续）。
  // 弹窗落在词上方(pos.top<ay)时弹窗底不得越过词顶(ay-G)；否则(落词下方/无锚点)可长到视口底。
  const resizeGap = 4;
  const maxBottom = (wordRect && pos.top < ay)
      ? (ay - resizeGap)
      : (window.innerHeight - 8);
  fushiResizeBox = {
    left: pos.left,
    top: pos.top,
    maxRight: window.innerWidth - 8,
    maxBottom: maxBottom,
    // BUG-3336：弹窗在词上方时 maxBottom 跟着词走（滚动平移时同步挪），否则是视口底、不动。
    aboveWord: !!(wordRect && pos.top < ay),
    zoom: zoom,
  };
  fushiEnsureResizeGrip();
  fushiPositionResizeGrip();
}

// BUG-1726：host/容器尺寸一变（popup.js 逐宏任务追加词典块、图片/字体异步加载、嵌套查词换
// 内容）就用同一份锚点重跑落点。拖拽调尺寸期间与用户手动拖过尺寸后不复算（Phase D 手动
// 优先）；复算只写 host 的 top/left/maxHeight，不改变容器内容高度，不会自触发观察循环。
function fushiObservePopupResize() {
  if (typeof ResizeObserver !== 'function') return; // 老 WebView：无观察器时靠落点侧夹兜底
  if (!fushiPlaceObserver) {
    fushiPlaceObserver = new ResizeObserver(() => {
      if (!fushiHost || !fushiContainer) return;
      if (fushiResizeDrag || fushiUserResizedPopup) return;
      fushiApplyPlacement();
    });
  }
  fushiPlaceObserver.disconnect(); // 只观察当前弹窗实例（host 每次开窗重建）
  fushiPlaceObserver.observe(fushiHost);
  fushiPlaceObserver.observe(fushiContainer);
}

// 关窗的那一击不再传给站点：Netflix 等把「点画面」当播放/暂停切换，用户点旁边只是想关掉
// 弹窗，却连带把视频停了/放了。只吞紧随本次 mousedown 的那一个 click（capture 阶段截住，站点
// 的 document/元素监听都收不到），不 preventDefault——聚焦、选区这些浏览器默认行为要留着。
// 没产生 click（拖拽出界）时由定时器撤掉监听，不会误吞后面无关的点击。
// 这一击落在扩展自绘的在页 UI 上吗？（字幕覆盖层等）
//
// 缺了这个判据，document capture 阶段的 stopImmediatePropagation 会把整条派发链
// 掐断——**包括目标元素自身的 target-phase 监听**，也就是我们自己的覆盖层。
function fushiOwnPageUiTarget(target) {
  try {
    return !!(target && target.closest && target.closest('#fushi-subtitle-overlay'));
  } catch (_) {
    return false;
  }
}

function fushiSwallowClosingClick() {
  const swallow = (ev) => {
    ev.stopPropagation();
    ev.stopImmediatePropagation();
  };
  try {
    document.addEventListener('click', swallow, { capture: true, once: true });
    setTimeout(() => {
      try { document.removeEventListener('click', swallow, true); } catch (_) {}
    }, 700);
  } catch (_) { /* 老浏览器不支持 once：不吞就是旧行为，不影响关窗 */ }
}

document.addEventListener('mousedown', (e) => {
  // 外部点击 = 事件路径上没有任何查词会话宿主（fushiIsLookupSessionTarget）。弹窗本体、缩放把手
  // （避开 host 的 zoom 包含块的顶层兄弟）、「调整上下文」模态、音频源菜单宿主都是会话的一部分：
  // capture 阶段必须先认领，否则按钮 / 菜单项尚未收到点击，底层已被当作外部点击关闭并恢复视频、
  // 吞掉随后的 click（fWIaHFV1qD：右键音频菜单选项一点就关窗、不播放）。
  if (!fushiHost) return;
  if (fushiIsLookupSessionTarget(e)) return;
  fushiRemoveContainer();
  // 「关窗」和「吞击」在这里必须分开取值：点扩展自绘的在页 UI（字幕覆盖层）是
  // 「用扩展做下一件事」——旧弹窗该让位，但那一击必须送达我们自己的监听，否则
  // 「看一句字幕连着查两三个词」每个词都要点两次（覆盖层的 click 走
  // subtitle-panel.js 的 fushiLookupAtPoint）。只有站点自己的元素才需要挡，
  // 那才是 BUG-1940 要防的（Netflix 点画面 = 播放/暂停）。
  if (!fushiOwnPageUiTarget(e.target)) fushiSwallowClosingClick();
}, true);

// Esc 关弹窗（此前页面弹窗根本不认 Esc：全屏看片时按 Esc 只会退出全屏，弹窗还留在那）。
// capture 阶段先关掉并截住这一次按键，站点自己的 Esc 处理（退出播放器等）不再同时发生。
//
// 全屏下的 Esc（用户报「按 Esc 关查词框会连全屏一起退掉」）：Fullscreen API 全屏时浏览器进程
// 在渲染器之前就用 Esc 退全屏，页面上 stopPropagation/preventDefault 都拦不住。唯一的正规出口
// 是 Keyboard Lock API：进全屏时 `navigator.keyboard.lock(['Escape'])`，浏览器随即把单按 Esc
// 交给页面、只有长按 Esc 才退全屏。于是 Esc 的分工由我们定：有弹窗 → 只关弹窗；没弹窗 →
// 我们代为 exitFullscreen()，单按退全屏的体感不变。只在有 <video> 的页面锁（只有视频页有
// 查词框压在全屏画面上的场景），其它站点的全屏一概不碰。锁只在真全屏时生效，退全屏即解锁。
let fushiEscapeLocked = false;
function fushiSyncEscapeLock() {
  let kb = null;
  try { kb = navigator.keyboard; } catch (_) { kb = null; }
  if (!kb || typeof kb.lock !== 'function') return;
  const want = !!document.fullscreenElement && !!document.querySelector('video');
  if (want === fushiEscapeLocked) return;
  fushiEscapeLocked = want;
  try {
    if (want) {
      const p = kb.lock(['Escape']);
      if (p && typeof p.catch === 'function') p.catch(() => { fushiEscapeLocked = false; });
    } else if (typeof kb.unlock === 'function') {
      kb.unlock();
    }
  } catch (_) { fushiEscapeLocked = false; }
}
document.addEventListener('fullscreenchange', fushiSyncEscapeLock);
fushiSyncEscapeLock();

document.addEventListener('keydown', (e) => {
  // Esc 先交给上层取消草稿；不能在 capture 阶段关掉底层并恢复播放。
  if (fushiCtxModalHost) return;
  if (e.key !== 'Escape' || e.defaultPrevented) return;
  // popup.js 的制卡操作单 / 多卡选择面板开着（BUG-1269 的模态计数）：Esc 归它们，关面板
  // 而不是关整个查词窗。它们的 capture 监听注册得比这里晚，这里不让就轮不到它们。
  if ((window.__fushiPopupModalDepth || 0) > 0) return;
  if (fushiHost) {
    if (!(window.fushiNestedPopups && window.fushiNestedPopups.pop())) fushiRemoveContainer();
    try { if (typeof e.preventDefault === 'function') e.preventDefault(); } catch (_) {}
    e.stopPropagation();
    e.stopImmediatePropagation();
    return;
  }
  // 没弹窗、且 Esc 被我们锁着：单按退全屏由我们代劳（浏览器此刻不会自己退）。
  if (fushiEscapeLocked && document.fullscreenElement) {
    try {
      const p = document.exitFullscreen();
      if (p && typeof p.catch === 'function') p.catch(() => {});
    } catch (_) {}
  }
}, true);


// A crop belongs to one page lookup, never to a later lookup or the video queue.
// The page gets neither the full capture nor the preview (closed shadow tree).
(function installManualRegion() {
  let selection = null;
  let cancel = null;
  let button = null;
  function update() {
    if (button) button.textContent = fushiT(selection ? 'mine_remove_region' : 'mine_select_region');
  }
  window.fushiResetRegion = function () {
    if (cancel) cancel();
    selection = null;
    if (button && !button.isConnected) button = null;
    update();
  };
  window.fushiConfirmedRegion = function () {
    return selection && selection.owner === fushiContainer && fushiContainer.isConnected &&
      selection.anchor === fushiPendingLookupAnchor && fushiLookupIsPageOrigin() ? selection.image : null;
  };
  window.fushiOfferRegion = function () {
    if (!fushiContainer || !fushiContainer.isConnected || window.top !== window ||
        !fushiLookupIsPageOrigin() || typeof fushiT !== 'function') return;
    if (!fushiContainer.querySelector('.mine-button,.mine-scheme-button')) return;
    if (button && button.parentNode === fushiContainer) { update(); return; }
    button = document.createElement('button');
    button.type = 'button';
    button.style.cssText = 'display:block;margin:8px auto;padding:6px 12px;cursor:pointer;' +
      'color:inherit;background:transparent;border:1px solid currentColor;border-radius:16px';
    button.onclick = function (e) {
      if (!e.isTrusted || cancel || fushiCtxModalHost || !fushiLookupIsPageOrigin()) return;
      if (selection) window.fushiResetRegion();
      else selectRegion();
    };
    update();
    fushiContainer.prepend(button);
  };

  function selectRegion() {
    const owner = fushiContainer;
    const anchor = fushiPendingLookupAnchor;
    const host = document.createElement('div');
    host.style.cssText = 'all:initial;position:fixed;inset:0;z-index:2147483647;touch-action:none;cursor:crosshair';
    fushiMarkSessionHost(host);
    for (const type of ['mousedown', 'mouseup', 'click', 'dblclick', 'pointerdown', 'pointerup', 'pointermove']) {
      host.addEventListener(type, e => e.stopPropagation());
    }
    const root = host.attachShadow({ mode: 'closed' });
    const rect = document.createElement('div');
    rect.style.cssText = 'position:absolute;pointer-events:none;outline:2px solid white;box-shadow:0 0 0 200vmax #0007';
    const panel = document.createElement('div');
    panel.style.cssText = 'position:absolute;left:50%;top:12px;transform:translateX(-50%);padding:12px;' +
      'font:14px system-ui;background:Canvas;color:CanvasText;border-radius:12px;cursor:auto;text-align:center';
    const hint = document.createElement('div');
    hint.textContent = fushiT('mine_select_region');
    const close = document.createElement('button');
    close.textContent = fushiT('ctx_cancel');
    const attach = document.createElement('button');
    attach.textContent = fushiT('mine_attach_region');
    attach.hidden = true;
    panel.append(hint, close, attach);
    root.append(rect, panel);
    let start = null;
    let busy = false;
    function finish() {
      if (cancel !== finish) return;
      cancel = null;
      host.remove();
      window.removeEventListener('resize', finish);
      window.removeEventListener('pagehide', finish);
      if (fushiCtxModalHost === host) fushiCtxModalHost = null;
      if (fushiCtxModalOnClose === finish) fushiCtxModalOnClose = null;
      if (owner === fushiContainer && owner.isConnected) fushiSetPopupShown(owner, true);
    }
    cancel = finish;
    close.onclick = finish;
    host.onkeydown = function (e) {
      e.stopPropagation();
      if (e.key === 'Escape') finish();
    };
    function box(e) {
      const x = Math.min(innerWidth, Math.max(0, e.clientX));
      const y = Math.min(innerHeight, Math.max(0, e.clientY));
      return { left: Math.min(x, start.x), top: Math.min(y, start.y),
        width: Math.abs(x - start.x), height: Math.abs(y - start.y) };
    }
    host.onpointerdown = function (e) {
      if (!e.isTrusted || busy || !e.isPrimary || e.button !== 0 || e.target !== host) return;
      start = { x: e.clientX, y: e.clientY };
      host.setPointerCapture(e.pointerId);
    };
    panel.onpointerdown = function (e) { e.stopPropagation(); };
    host.onpointercancel = finish;
    host.onpointermove = function (e) {
      if (!start || !e.isPrimary) return;
      const b = box(e);
      for (const k of Object.keys(b)) rect.style[k] = b[k] + 'px';
    };
    host.onpointerup = async function (e) {
      if (!start || !e.isTrusted || !e.isPrimary || busy) return;
      const b = box(e);
      start = null;
      if (b.width < 4 || b.height < 4) return;
      busy = true;
      panel.hidden = rect.hidden = true;
      try {
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        if (cancel !== finish || !host.isConnected) return;
        const cap = await chrome.runtime.sendMessage({ type: 'canvasOcrCapture' });
        if (cancel !== finish) return;
        if (!cap || !cap.ok) throw new Error('capture unavailable');
        const shot = await fushiCanvasOcrCropScreenshot(document, cap.dataUrl, b, innerWidth, async url => {
          const img = new Image();
          img.src = url;
          await img.decode();
          return img;
        });
        if (cancel !== finish) return;
        if (!shot || !shot.image) throw new Error('empty crop');
        const preview = document.createElement('img');
        preview.style.cssText = 'display:block;max-width:75vw;max-height:65vh;margin:0 auto 12px';
        preview.src = 'data:image/png;base64,' + shot.image;
        hint.replaceWith(preview);
        attach.onclick = function (click) {
          if (!click.isTrusted || cancel !== finish || owner !== fushiContainer || anchor !== fushiPendingLookupAnchor) return;
          selection = { owner, anchor, image: shot.image };
          update();
          finish();
        };
        panel.hidden = attach.hidden = false;
        close.focus();
      } catch (_) {
        if (cancel === finish) {
          finish();
          window.fushiToast(fushiT('mine_region_failed'));
        }
      }
    };
    fushiCancelHoverLeave();
    fushiCtxModalHost = host;
    fushiCtxModalOnClose = finish;
    fushiSetPopupShown(owner, false);
    host.tabIndex = -1;
    (document.fullscreenElement || document.body).appendChild(host);
    host.focus();
    window.addEventListener('resize', finish);
    window.addEventListener('pagehide', finish);
  }
})();
