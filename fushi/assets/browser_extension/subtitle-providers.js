// 字幕 provider（站点无关的 store + 写入者）。从 content.js 抽出，原因：这一段**不依赖 chrome.* 也不依赖隔离世界**，
// 扩展（隔离世界、manifest 顺序在 content.js 之前）与 Fushi app 内置网页播放器（WebView2 主世界 document-start 注入，
// 资产镜像 assets/browser_extension/）共用同一份文件。数据契约：window.fushiEpisodeCues[`${videoKey}|${lang}`] =
// [{startMs,endMs,text}]（按 startMs 有序），新数据到达即调 window.fushiSubtitlePanelOnCues(key)；window.fushiVideoKey()
// 是当前视频身份。依赖 subtitle-adapters.js 的解析器（parseWebVtt / parseTtml / parseBilibiliJson / stripCueTags /
// netflixVideoIdFromPath）先于本文件加载。主世界 bridge（netflix-bridge / stream-bridge / youtube-bridge）的 postMessage
// 在这里接收；两个宿主唯一的差别是谁消费 store（扩展：subtitle-panel.js；app：web_video_glue.js → Dart）。

// ── 站点 + 视频时间字幕追踪（批量制卡：入队时记这一句的视频时间窗，末尾统一裁）──
// YouTube 直播聊天 / 聊天回放页（页面右侧的 iframe，或「弹出式聊天」的独立窗口）。它是一页文字，
// 不是视频页：网址里的 v 参数只说明聊天属于哪个视频，拿它当本页视频会去取那个视频的字幕、把聊天词
// 送进视频制卡队列（BUG-6479）。所以站点 / 视频身份在这里就判成「不是视频站」，下游（剪辑来源、
// 字幕、队列）不必各自认识聊天页。frame-gate.js 有同一条判据的内联副本。
function fushiIsYoutubeLiveChat() {
  return /(^|\.)youtube\.com$/.test(String(location.hostname || '')) &&
    /^\/live_chat(_replay)?\/?$/.test(String(location.pathname || ''));
}
function fushiSite() {
  const h = location.hostname;
  if (fushiIsYoutubeLiveChat()) return 'other';
  if (h.endsWith('netflix.com')) return 'netflix';
  if (h.endsWith('youtube.com') || h === 'youtu.be') return 'youtube';
  // bilibili.com（大陆站）。注意与 bilibili.tv（国际站）不同域：两者都由 stream-bridge 抓字幕，
  // 但接口、字幕来源和制卡能力都不一样，别合成一个判定。
  if (h === 'bilibili.com' || h.endsWith('.bilibili.com')) return 'bilibili';
  return 'other';
}
function fushiYoutubeId() {
  if (fushiIsYoutubeLiveChat()) return null;
  try {
    const u = new URL(location.href);
    if (u.hostname === 'youtu.be') return u.pathname.slice(1) || null;
    return u.searchParams.get('v');
  } catch (_) { return null; }
}
function fushiNetflixId() {
  const m = location.pathname.match(/\/watch\/(\d+)/);
  return m ? m[1] : null;
}
// 制卡裁切窗的边距（毫秒）：句首/句尾各外扩这么多。
//
// 两条制卡路裁的是**同一句话**，边距必须同源：
//   · 入队批量剪辑（`content.js` 的 `fushiEnqueue`）——过去写死 `startV - 200 / endV + 200`；
//   · 立即出卡（`bridge-shim.js` 的 mine 消息）——过去发的是**裸 cue 窗**，一点边距都没有。
// 于是同一个用户在 B 站点一下出的卡，句子音频开头容易被切掉一点，而 YouTube 批量那条不会。
//
// 200ms 的来源是**字幕采样粒度**：当前字幕行是轮询 DOM 发现的，`startV` 最坏比真句首晚一个
// 采样周期；再叠上音频编码器的起始帧对齐，不外扩就会吃掉句子开头的辅音。
//
// 注意 `cueStartMs`（静态帧「字幕开头」档要的时刻）必须仍是**真句首**，不带这个边距——
// 边距是给「裁音频/动图」用的，不是给「定位那一帧」用的。
const FUSHI_CLIP_WINDOW_MARGIN_MS = 200;

// 纯函数：把 cue 的 [startV, endV] 外扩成制卡裁切窗。start 夹到 >= 0（句首在 0 附近时不越界）。
// 入参非有限数 → null，调用方据此判「这一句没有可用的时间窗」。
function fushiClipWindowWithMargin(startV, endV, marginMs) {
  const s = Number(startV);
  const e = Number(endV);
  if (!isFinite(s) || !isFinite(e)) return null;
  // `m` 是唯一会被重新赋值的（非法/负边距回落默认值），所以只有它是 let。
  let m = Number(marginMs);
  if (!isFinite(m) || m < 0) m = FUSHI_CLIP_WINDOW_MARGIN_MS;
  return { startMs: Math.max(0, s - m), endMs: e + m };
}

// 「本页的原始媒体能不能被服务端按时间窗裁出句子音频/动图」——制卡该走批量剪辑队列、还是
// 立即出卡，判据是**它**，不是站点名枚举。
//
// 起因：`bridge-shim.js` 过去写的是 `site !== 'youtube' && site !== 'netflix'`，把三件互相
// 正交的能力绑死在一个枚举上：① 有没有可裁的原始流 ② 有没有当前字幕行 ③ 能不能取当前解码帧。
// 于是 bilibili.com（②③ 俱全、只缺①）整个落进「普通网页」分支，制卡既没有例句也没有封面。
// 每加一个站点就得改一处 if，正是那种应该被数据结构消掉的特殊情况。
//
// `mode` 区分两种可裁法，**不是**画质差别而是交互差别：
//   'queue'     — 必须先回放/逐条解析才能拿到媒体，只适合「看完一集统一生成」。Netflix 是
//                 DRM 只能录制回放；YouTube 是既有批量行为，保持原样不动。
//   'immediate' — 服务端拿 {id, 时间窗} 就能直接从原始流裁，点一下即出卡，不必攒队列。
// 返回 null = 本页没有可裁的原始流；此时仍然出卡，只是媒体只有「当前解码帧」那一张图。
//
// 加新站点 = 这里加一行 + 服务端加一个对应的 clip miner，别处不用改。
function fushiClipSource() {
  const site = fushiSite();
  if (site === 'youtube') {
    const id = fushiYoutubeId();
    return id ? { kind: 'youtube', id: id, mode: 'queue' } : null;
  }
  if (site === 'netflix') {
    const id = fushiNetflixId();
    return id ? { kind: 'netflix', id: id, mode: 'queue' } : null;
  }
  if (site === 'bilibili') {
    const b = fushiBilibiliRef();
    if (!b) return null;
    // 非 DRM，服务端拿 {id, 时间窗} 就能从原始 DASH 音轨直接裁 → 点一下即出卡。
    // 稿件与番剧（PGC）是两种 kind，因为音轨的来路不同，见 `fushiBilibiliRef`。
    const src = { kind: b.kind, id: b.id, mode: 'immediate' };
    // 分 P 号只有稿件页有；番剧的「分集」就是 ep_id 本身，不该再发一个 part。
    if (typeof b.page === 'number') src.part = b.page;
    return src;
  }
  return null;
}
// ── YouTube 页面媒体（主世界 youtube-media-tap.js 留着的播放点附近的分片）──
// 扩展的队列、app 内浏览器（弹窗制卡 / 手机遥控）与 app 网页视频页都从这里取：制卡用浏览器已经
// 拿到的音画，不让 Fushi 匿名向 YouTube 取流（会被判 bot）。
let fushiPageClipSeq = 0;
function fushiRequestPageClips(videoId, windows) {
  return new Promise((resolve) => {
    const id = 'c' + (++fushiPageClipSeq) + '-' + Date.now();
    const done = (clips) => {
      clearTimeout(timer);
      window.removeEventListener('message', onMessage);
      resolve(clips);
    };
    const onMessage = (ev) => {
      if (ev.origin !== location.origin || ev.source !== window) return;
      const m = ev.data;
      if (m && m.__fushiYoutubeMedia === 'response' && m.id === id) done(Array.isArray(m.clips) ? m.clips : []);
    };
    const timer = setTimeout(() => done([]), 3000);
    window.addEventListener('message', onMessage);
    // 自投一律用 targetOrigin '/'（BUG-769，同 netflix-bridge.js）。
    window.postMessage({ __fushiYoutubeMedia: 'request', id: id, videoId: videoId, windows: windows }, '/');
  });
}
function fushiBufferToBase64(buffer) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result).split(',')[1] || '');
    reader.onerror = () => reject(reader.error);
    reader.readAsDataURL(new Blob([buffer]));
  });
}
// 分片 → 制卡请求的 `pageClip` 字段（Dart 侧 PageMediaClip.fromJson）。
async function fushiPageClipJson(c) {
  return {
    audioBase64: await fushiBufferToBase64(c.audio),
    videoBase64: await fushiBufferToBase64(c.video),
    mediaStartMs: c.mediaStartMs,
  };
}
// 立即出卡用：取一个时间窗的素材；没缓冲到 / 正在放广告 / 换了视频 → null（由 Fushi 自己取流）。
async function fushiPageClipFor(videoId, startMs, endMs) {
  if (!videoId || !(endMs > startMs)) return null;
  try {
    const clips = await fushiRequestPageClips(videoId, [{ key: 'now', startMs: startMs, endMs: endMs }]);
    return clips.length ? await fushiPageClipJson(clips[0]) : null;
  } catch (_) {
    return null;
  }
}
// bilibili.com 的可裁身份：稿件页给 `BVxxxxxxxxxx` + 分 P 号，PGC（番剧/影视）页给 ep_id。
// 纯 URL 解析，不读页面内部变量（`__INITIAL_STATE__` 那类全局在隔离世界里本来也读不到，
// 且随站点改版就会碎）。cid 由服务端用 bvid 现查（`x/web-interface/view`），扩展不必知道它。
//
// 两类页面两个 kind，因为**音轨的来路根本不同**：
//   'bilibili'     — `/video/BV...` 稿件：`x/player/playurl` 未登录也拿得到最高档音轨，但服务端
//                    的匿名请求会被 B 站风控 HTTP 412（海外 / 代理出口），所以 background 同样先在
//                    页面主世界里取（`fushiResolveBilibiliUgcPlayurl`），取不到才由服务端自己解析。
//   'bilibili-pgc' — `/bangumi/play/ep<id>` 番剧/影视：走 `pgc/player/web/playurl`（epid→cid），
//                    大会员内容**必须带 SESSDATA**；而该接口的 CORS 只放行
//                    `https://www.bilibili.com`（实测 `Access-Control-Allow-Origin` 就是这一个
//                    源 + `Access-Control-Allow-Credentials: true`）→ 服务端匿名请求拿不到，
//                    扩展 SW 是 chrome-extension 源也读不到响应。故由 background 在**页面主
//                    世界**里解析，只回传响应体，凭据不出浏览器（见 `fushiResolveBilibiliPgc
//                    Playurl`）。
// `/bangumi/play/ss<id>` 季页的 URL 里没有 ep_id（当前集只存在于页面内部变量里，隔离世界读
// 不到）→ 返回 null，维持现状：照常出「解码帧 + 例句」的卡，只是没有句子音频。
function fushiBilibiliRef() {
  const m = location.pathname.match(/\/video\/(BV[0-9A-Za-z]{10})/);
  if (m) {
    let page = 1;
    try {
      const p = parseInt(new URL(location.href).searchParams.get('p') || '1', 10);
      if (Number.isFinite(p) && p >= 1) page = p;
    } catch (_) { /* 畸形 URL：按第 1 P */ }
    return { kind: 'bilibili', id: m[1], page: page };
  }
  const ep = location.pathname.match(/\/bangumi\/play\/ep(\d+)/);
  if (ep) return { kind: 'bilibili-pgc', id: ep[1] };
  return null;
}
function fushiVideoTimeMs(video) {
  const v = video || document.querySelector('video');
  return v && typeof v.currentTime === 'number' && Number.isFinite(v.currentTime)
    ? Math.round(v.currentTime * 1000)
    : null;
}
// 把字幕 DOM 切成「正文段 + 可选读音」。`textContent` 会把 <rt> 的读音直接拼进正文
// （`<ruby>熱<rt>ねつ</rt></ruby>さまし` → `熱ねつさまし`），于是列表里读音与正文并排成同级
// 文字，查词、制卡 sentence 一起被污染——这正是 app 侧 strip_html_tags.dart 修过的 BUG-1161
// 在 DOM 采样这一侧的孪生。`<rp>` 是给不支持 ruby 的渲染器看的回退括号，同样不是正文。
function fushiCollectCueSegments(node, out) {
  for (const child of node.childNodes || []) {
    if (child.nodeType === 3) {
      const value = child.nodeValue || '';
      if (value) out.push({ text: value, reading: '' });
      continue;
    }
    if (child.nodeType !== 1) continue;
    const tag = (child.tagName || '').toLowerCase();
    if (tag === 'rt' || tag === 'rp' || tag === 'rtc') continue; // 读音/回退括号不是正文
    if (tag === 'ruby') {
      let base = '';
      let reading = '';
      for (const part of child.childNodes || []) {
        if (part.nodeType === 3) { base += part.nodeValue || ''; continue; }
        if (part.nodeType !== 1) continue;
        const partTag = (part.tagName || '').toLowerCase();
        if (partTag === 'rt') { reading += part.textContent || ''; continue; }
        if (partTag === 'rp') continue;
        if (partTag === 'rtc') {
          // <rtc> 是读音容器，其中的 <rt> 才是读音本身。
          for (const inner of part.querySelectorAll ? part.querySelectorAll('rt') : []) {
            reading += inner.textContent || '';
          }
          continue;
        }
        base += part.textContent || ''; // <rb> 等 base 侧容器
      }
      if (base) out.push({ text: base, reading: reading });
      continue;
    }
    fushiCollectCueSegments(child, out);
  }
  return out;
}

// 站点原生字幕的采样选择器（按优先级）。Netflix: .player-timedtext；YouTube: .ytp-caption-segment /
// .captions-text。屏上文本采样（fushiSubtitleSegmentsNow）与悬停行定位（fushiCaptionLineTextAt）共用。
const FUSHI_CAPTION_SAMPLE_SELECTORS = ['.player-timedtext', '.ytp-caption-segment', '.captions-text'];

// 屏上字幕按「行」分组：YouTube 自绘字幕每个 .caption-visual-line 是一行（一行里可能有多个
// .ytp-caption-segment）；滚动自动字幕上下两行是**两句**，必须分开采，拼成一句的话每条 cue 都
// 带着上一行，回拖后又对不上历史，live 轨只增不删地越叠越多。Netflix 的 .player-timedtext 是
// 站点整句替换的一块，整块算一行（多行排版也是同一句）。
function fushiCaptionLineGroups(sel, nodes) {
  const list = Array.from(nodes);
  if (sel === '.player-timedtext') return [list];
  if (sel !== '.ytp-caption-segment') return list.map((n) => [n]);
  const groups = [];
  let lastLine = null;
  for (const n of list) {
    const line = typeof n.closest === 'function' ? n.closest('.caption-visual-line') : null;
    if (line && line === lastLine) groups[groups.length - 1].push(n);
    else groups.push([n]);
    lastLine = line;
  }
  return groups;
}

// 当前屏幕上的字幕：{ text: 正文（不含读音，全部行拼接）, ruby: 段序列, lines: 每行 {text, ruby} }。
// text / ruby 给制卡取词等「屏上现在是什么」的消费者；live 采样只看 lines（见 fushiSamplerView）。
function fushiSubtitleSegmentsNow() {
  for (const sel of FUSHI_CAPTION_SAMPLE_SELECTORS) {
    const nodes = document.querySelectorAll(sel);
    if (!nodes.length) continue;
    const segments = [];
    const lines = [];
    for (const group of fushiCaptionLineGroups(sel, nodes)) {
      const lineSegments = [];
      for (const n of group) fushiCollectCueSegments(n, lineSegments);
      for (const seg of lineSegments) segments.push(seg);
      const lineText = lineSegments.map((seg) => seg.text).join('').trim();
      if (lineText) lines.push({ text: lineText, ruby: lineSegments });
    }
    const text = segments.map((seg) => seg.text).join('');
    if (text.trim()) return { text: text.trim(), ruby: segments, lines: lines };
  }
  return { text: '', ruby: [], lines: [] };
}

function fushiSubtitleTextNow() {
  return fushiSubtitleSegmentsNow().text;
}

// 查词命中点（通常是文本节点）所在的站点原生字幕**那一行**的正文（不含读音）；不在原生字幕里
// 返回 ''。分行规则与 live 采样是同一份（fushiCaptionLineGroups）：YouTube 滚动自动字幕上下两行
// 是两句，Shift 悬停查的是哪一行，制卡就该取哪一行（反馈 #RvwGCEtAsd）。
/**
 * @param {Node|null|undefined} node
 * @returns {string}
 */
function fushiCaptionLineTextAt(node) {
  let el = node || null;
  if (el && el.nodeType !== 1) el = el.parentElement || el.parentNode || null;
  if (!el || typeof el.closest !== 'function') return '';
  for (const sel of FUSHI_CAPTION_SAMPLE_SELECTORS) {
    if (!el.closest(sel)) continue;
    for (const group of fushiCaptionLineGroups(sel, document.querySelectorAll(sel))) {
      if (!group.some((n) => n && typeof n.contains === 'function' && n.contains(el))) continue;
      const segments = [];
      for (const n of group) fushiCollectCueSegments(n, segments);
      return segments.map((seg) => seg.text).join('').trim();
    }
    return '';
  }
  return '';
}
const FUSHI_LIVE_CUE_MAX_MS = 12000;
const FUSHI_LIVE_LANG = 'live';
// 最近定格过的行文本（滚动字幕里它们会挪到上一行继续留在屏上）只记这么多条。
const FUSHI_RECENT_LINES_MAX = 4;
let fushiSamplerGeneration = 0;
let fushiSamplerState = null;

function fushiNewSamplerState(video, key, replayPending) {
  return {
    video: video,
    key: key,
    generation: ++fushiSamplerGeneration,
    lastDomText: '',
    curText: '',
    curStartV: 0,
    lastSampleV: 0,
    cueHist: [],
    liveCue: null,
    // liveCue 接手时已定格的终点：命中历史的那条只增不减，新句为它的起点。
    liveCueBaseEnd: 0,
    justEndedCue: null,
    lastSegments: null,
    recentLines: [],
    replayPending: !!replayPending,
    // 本代还没接受过任何快照：第一份快照与 seek 后一样从最后一行起采（打开页面 / 开字幕时
    // 滚动字幕可能已经是两行，上面那行的起点不在这里）。
    awaitingFirstSnapshot: true,
    // seek 那一刻屏上的字幕：seek 后 DOM 要过一会儿才换成目标位置的字幕，这段时间里的快照
    // 是旧位置的残留，按新时间入轨就是错位的一句（见 fushiSampleCue 的 replay 门）。
    seekStaleText: '',
    seeking: false,
    onSeeking: null,
    onSeeked: null,
  };
}

// 最近若干句 {text, startV, endV}（视频时间）只属于当前视频元素代际，避免
// SPA 换视频或播放器 remount 后按旧视频文本回取时间窗。
function fushiPushCueV(state, text, startV, endV) {
  if (!text || endV <= startV) return;
  state.cueHist.push({ text: text, startV: startV, endV: endV });
  if (state.cueHist.length > 80) state.cueHist.shift();
}
function fushiIsProgressiveCueUpdate(previousText, nextText) {
  if (!previousText || !nextText || nextText.length <= previousText.length) return false;
  // YouTube 自绘自动字幕会在同一个 DOM 节点里逐字扩长。完整前缀不变说明这是同一句的
  // 新快照，不是新 cue；否则列表会留下「NVIDIA / NVIDIAの / NVIDIAのCEO…」一整串。
  return nextText.indexOf(previousText) === 0;
}
function fushiRememberLine(state, text) {
  if (!text) return;
  const i = state.recentLines.indexOf(text);
  if (i >= 0) state.recentLines.splice(i, 1);
  state.recentLines.push(text);
  if (state.recentLines.length > FUSHI_RECENT_LINES_MAX) state.recentLines.shift();
}

// 采样视图：去掉屏幕顶部「已经采过、只是滚到上一行」的行，剩下的才是正在出现的这一句。
// 判据是行文本等于刚定格 / 正在采的那一行（滚动字幕），所以 pop-on 的两行一句（两行都是新的）
// 照旧整块成句。最后一行永远保留。顶上那行若是正在采的那一行又长了几个字（YouTube 在换行
// 那一帧把末尾补齐），用 extendTo 交回去先补进当前句，再处理下面的新行。
function fushiSamplerView(state, snapshot) {
  const lines = snapshot.lines || [];
  let i = 0;
  let extendTo = '';
  while (i < lines.length - 1) {
    const t = lines[i].text;
    if (t === state.lastDomText || state.recentLines.indexOf(t) >= 0) { i++; continue; }
    if (fushiIsProgressiveCueUpdate(state.lastDomText, t)) { extendTo = t; i++; continue; }
    break;
  }
  const rest = lines.slice(i);
  const ruby = [];
  for (const line of rest) for (const seg of line.ruby) ruby.push(seg);
  return { text: rest.map((line) => line.text).join(''), ruby: ruby, extendTo: extendTo };
}

function fushiFinishSamplerCue(state, endV) {
  if (!state) return;
  if (state.curText && typeof endV === 'number' && endV > state.curStartV) {
    fushiPushCueV(state, state.curText, state.curStartV, endV);
  }
  fushiLiveCueEnd(state, endV);
  state.lastDomText = '';
  state.curText = '';
  state.curStartV = 0;
}

// 进入 seek：定格旧句、记下此刻屏上的字幕（残留判据）、清掉滚动行记忆（目标位置的上一行
// 与这里无关），等 seek 后第一份真实快照。
function fushiEnterSeek(state) {
  if (!state.seeking) {
    state.seekStaleText = fushiSubtitleSegmentsNow().text;
    fushiFinishSamplerCue(state, state.lastSampleV);
    state.recentLines = [];
  }
  state.seeking = true;
  state.replayPending = true;
}

function fushiDetachSamplerVideo(state) {
  if (!state || !state.video || typeof state.video.removeEventListener !== 'function') return;
  try { state.video.removeEventListener('seeking', state.onSeeking); } catch (_) {}
  try { state.video.removeEventListener('seeked', state.onSeeked); } catch (_) {}
}

function fushiBindSamplerVideo(state) {
  if (!state || !state.video || typeof state.video.addEventListener !== 'function') return;
  state.onSeeking = function () {
    if (fushiSamplerState !== state) return;
    fushiEnterSeek(state);
  };
  state.onSeeked = function () {
    if (fushiSamplerState !== state) return;
    // 某些播放器会在 content script 绑定较晚时只被我们观察到 seeked；仍须用
    // 最后一个真实采样时间定格旧 cue，不能把目标时间当旧句 end。
    fushiEnterSeek(state);
    state.seeking = false;
  };
  try { state.video.addEventListener('seeking', state.onSeeking); } catch (_) {}
  try { state.video.addEventListener('seeked', state.onSeeked); } catch (_) {}
}

function fushiHasRecordedLiveTrack(key) {
  const track = fushiEpisodeCues[key + '|' + FUSHI_LIVE_LANG];
  return !!(track && track.length);
}

function fushiSyncSamplerLifecycle() {
  const video = document.querySelector('video');
  if (!video) {
    // player 销毁后只用最后一个真实视频时间定格；绝不把缺失播放器映射成 t=0。
    if (fushiSamplerState) {
      fushiFinishSamplerCue(fushiSamplerState, fushiSamplerState.lastSampleV);
      fushiDetachSamplerVideo(fushiSamplerState);
      fushiSamplerState = null;
    }
    return null;
  }
  const key = fushiVideoKey();
  if (!fushiSamplerState ||
      fushiSamplerState.video !== video ||
      fushiSamplerState.key !== key) {
    const previous = fushiSamplerState;
    const replayKnownTrack =
      !!(previous && previous.key === key) ||
      fushiHasRecordedLiveTrack(key);
    if (previous) {
      fushiFinishSamplerCue(previous, previous.lastSampleV);
      fushiDetachSamplerVideo(previous);
    }
    // 同 key remount，或 A→B→A 回到已有 live 轨时，首个真实快照按 replay
    // 对照旧轨；真正未见过的 key 则建立新轨，不能复用旧代引用。
    fushiSamplerState = fushiNewSamplerState(video, key, replayKnownTrack);
    fushiBindSamplerVideo(fushiSamplerState);
  }
  return fushiSamplerState;
}

// 采样视图里「正在出现的这一句」变了：逐字扩长并进当前句，否则定格旧句、开新句。
function fushiSamplerApplyText(state, text, nowV) {
  if (text === state.lastDomText) return;
  if (fushiIsProgressiveCueUpdate(state.lastDomText, text)) {
    const addedText = text.slice(state.lastDomText.length);
    state.lastDomText = text;
    // YouTube 自动字幕在同一 DOM 节点中逐字扩长；12 秒内追加到当前行。
    if (state.curText && nowV - state.curStartV < FUSHI_LIVE_CUE_MAX_MS) {
      state.curText += addedText;
      fushiLiveCueAppend(state, nowV);
      return;
    }
    // DOM 长时间不换节点时，按新增后缀切成下一行，避免整段视频被吞进一个超长 cue。
    if (state.curText) {
      fushiPushCueV(state, state.curText, state.curStartV, nowV);
      fushiLiveCueEnd(state, nowV);
    }
    state.curText = addedText.replace(/^\s+/, '');
    state.curStartV = state.curText ? nowV : 0;
    if (state.curText) fushiLiveCueStart(state, state.curText, nowV);
    return;
  }
  if (state.curText) {
    fushiPushCueV(state, state.curText, state.curStartV, nowV); // 上一句定格
    fushiLiveCueEnd(state, nowV); // TODO-1363：live 轨同句定格真实 end
  }
  fushiRememberLine(state, state.lastDomText);
  state.lastDomText = text;
  state.curText = text;
  state.curStartV = text ? nowV : 0;
  if (text) fushiLiveCueStart(state, text, nowV); // TODO-1363：新句出现即入 live 轨（暂定 end）
}

function fushiSampleCue() {
  const state = fushiSyncSamplerLifecycle();
  if (!state) return;
  state.justEndedCue = null; // 只在本次采样内有效（见 fushiLiveCueEnd）
  const nowV = fushiVideoTimeMs(state.video);
  if (nowV === null) return;

  // seek 只认播放器生命周期信号。采样停顿/后台节流造成的正向时间间隔不是 seek，
  // 不能把正常逐字后缀扔进 replay。
  if (state.video.seeking === true) {
    fushiEnterSeek(state);
    return;
  }
  if (state.seeking) {
    state.seeking = false;
    state.replayPending = true;
  }
  state.lastSampleV = nowV;
  const snapshot = fushiSubtitleSegmentsNow();

  if (state.replayPending || state.awaitingFirstSnapshot) {
    // seek/remount 后字幕 DOM 可能短暂为空，也可能还挂着 seek 前那一句：等第一份**在 seek 之后
    // 变过**的真实快照再消费 replay 门，否则旧位置的句子会按新时间入轨。
    if (!snapshot.text) return;
    if (state.seekStaleText && snapshot.text === state.seekStaleText) return;
    state.seekStaleText = '';
    state.replayPending = false;
    state.awaitingFirstSnapshot = false;
    // 落点上屏上可能已有两行（滚动字幕）：上面的行是更早的句子，起点不在这里，只记成「已见过」，
    // 采样从最后一行起（pop-on 两行一句只采到后半句时，写入端按包含关系并回完整的那条）。
    const lines = snapshot.lines;
    const last = lines[lines.length - 1];
    state.recentLines = [];
    for (let i = 0; i < lines.length - 1; i++) fushiRememberLine(state, lines[i].text);
    state.lastSegments = last.ruby;
    state.lastDomText = last.text;
    state.curText = last.text;
    state.curStartV = nowV;
    fushiLiveCueStart(state, last.text, nowV);
    return;
  }
  const view = fushiSamplerView(state, snapshot);
  if (view.extendTo) {
    state.lastSegments = null;
    fushiSamplerApplyText(state, view.extendTo, nowV);
  }
  state.lastSegments = view.ruby;
  fushiSamplerApplyText(state, view.text, nowV);
}
// 当前句的视频时间窗：命中历史（倒退回看过的句）用其完整 [startV,endV]；否则用当前 start +
// 现在的视频时间作暂定 end（Netflix 回放时会按字幕变化重新定 end；YouTube 用此窗即可）。
function fushiCurrentCueWindowV() {
  const state = fushiSamplerState;
  if (!state) return null;
  if (!state.curText) {
    const last = state.cueHist[state.cueHist.length - 1];
    return last ? { text: last.text, startV: last.startV, endV: last.endV } : null;
  }
  for (let i = state.cueHist.length - 1; i >= 0; i--) {
    if (state.cueHist[i].text === state.curText) return { text: state.cueHist[i].text, startV: state.cueHist[i].startV, endV: state.cueHist[i].endV };
  }
  const nowV = fushiVideoTimeMs(state.video);
  const endV = Math.max(state.curStartV + 1200, nowV === null ? state.curStartV : nowV);
  return { text: state.curText, startV: state.curStartV, endV: endV };
}
try { setInterval(fushiSampleCue, 200); } catch (_) {}
// ── TODO-1219 P1：整集字幕（主世界 netflix-bridge.js 抓清单 timedtext → 这里解析存档）──
// P1 仅存档 + console 验证；P2 面板消费 fushiEpisodeCues。DOM 采样 fushiCueHist 仍作回退不删。
// 解析器 parseWebVtt / parseTtml 定义在 subtitle-adapters.js（同隔离世界、先于 content.js 加载）。
const fushiEpisodeCues = Object.create(null); // key: `${videoId}|${lang}` -> [{startMs,endMs,text}]
// TODO-1219 P2：把整集字幕存档暴露到 window，供隔离世界内后加载的 subtitle-panel.js 消费
// （面板只依赖 window.fushiEpisodeCues 这一个契约，不跨文件依赖 const 词法作用域）。同一对象
// 引用，后续 fushiOnFullEpisodeCues 就地写入即对面板可见。
window.fushiEpisodeCues = fushiEpisodeCues;

// ── 整轨优先仲裁（TODO-1219 收口）──
// 整集拦截轨是主路径，DOM 实时采样只是兜底。判据与选轨逻辑收在 subtitle-adapters.js
// 的共享纯函数里（findCueIndexAt / pickPrimaryCueTrack），面板与此处共用同一份。

// 面板在场时以它暴露的活动轨为准——那份已应用用户设的时轴偏移，语言也与用户正在读的
// 一致；面板未加载或未开启时自取第一条非 live 轨（偏移默认 0，不影响正确性）。
// 认领结果缓存：`videoKey -> lang`。认领一次就钉住，避免每次查词重扫几十条轨。
let fushiClaimedTrackKey = null;
let fushiClaimedTrackLang = null;

// 用**屏幕上正在显示的那句**去认领「哪条整轨是用户在读的那条」。
//
// 为什么必须有这一步：netflix-bridge 对 manifest 里的 timedtexttracks **全量**
// fetchCues，textTracks 收割还会把 disabled 轨临时升 hidden——一集下来 store 里
// 躺着几十种语言，每条都覆盖整条时间轴。没有这道门时选轨兜底是 `lang` **字典序**，
// 与「用户在读哪条」毫无关系：开日文字幕看片，查词制卡的句子会取自 `ar`/`cs`。
// 那是把「拿到了某条轨」当成了「拿到了用户那条轨」，比阶段推断更隐蔽。
//
// 认不上就返回 null —— 调用方回落 DOM 采样，也就是本次改造前的行为。这道门只会
// **收窄**整轨的适用面，不会让任何原本能工作的路径变差。
// 在 nowV 时刻，哪条整轨的当前 cue 与屏幕上这句对得上。对不上返回 null。
function fushiMatchFullTrackLangAt(videoKey, nowV, onScreenText) {
  const prefix = String(videoKey) + '|';
  for (const key in fushiEpisodeCues) {
    if (key.indexOf(prefix) !== 0) continue;
    const lang = key.slice(prefix.length);
    if (lang === FUSHI_LIVE_LANG) continue;
    const cues = fushiEpisodeCues[key];
    if (!cues || !cues.length) continue;
    const idx = findCueIndexAt(cues, nowV);
    if (idx < 0) continue;
    const cue = cues[idx];
    if (!cue || !cue.text) continue;
    if (fushiCueTextRelated(String(cue.text), String(onScreenText))) return lang;
  }
  return null;
}

function fushiClaimFullTrackLang() {
  const videoKey = fushiVideoKey();
  if (!videoKey) return null;
  if (fushiClaimedTrackKey !== videoKey) {
    fushiClaimedTrackKey = null;
    fushiClaimedTrackLang = null;
  }
  const onScreen = fushiCurrentCueWindowV();
  const nowV = fushiVideoTimeMs();
  // 屏幕上没有字可比（静音段 / 字幕未渲染）：不改判，沿用已认领的那条。
  if (!onScreen || !onScreen.text || nowV === null) return fushiClaimedTrackLang;
  const matched = fushiMatchFullTrackLangAt(videoKey, nowV, String(onScreen.text));
  if (matched) {
    fushiClaimedTrackKey = videoKey;
    fushiClaimedTrackLang = matched;
    return matched;
  }
  // 屏幕上明明有字、却没有一条整轨对得上 —— 之前那次认领已经失效（用户中途换了
  // 字幕语言）。**这里必须作废**：只在成功路径写、失败路径不复位，就是本仓
  // 「bool 镜像只有成功路径复位」那个反复出现的坑。作废后回落 DOM 采样。
  fushiClaimedTrackKey = null;
  fushiClaimedTrackLang = null;
  return null;
}

function fushiActiveFullTrackCues() {
  try {
    if (typeof window.fushiActiveFullTrack === 'function') {
      const t = window.fushiActiveFullTrack();
      if (t && t.cues && t.cues.length) return t.cues;
    }
  } catch (_) {}
  // 面板不在场时，只有**被认领**的那条轨才够格当主路径。
  const claimed = fushiClaimFullTrackLang();
  if (!claimed) return null;
  const picked = pickPrimaryCueTrack(
    fushiEpisodeCues, fushiVideoKey(), FUSHI_LIVE_LANG, claimed);
  return picked && picked.lang === claimed ? picked.cues : null;
}

// 该视频是否已有**可用**的整轨（live 伪轨不算，认领不上的也不算）。
//
// live 采样据此降级（见 fushiLiveCueStart）。判据必须是「有一条对得上屏幕的轨」而
// 不是「有任意一条非 live 轨」：后者会被一条只有 1 句的分片轨（HLS/Shaka 渐进加载，
// 轨只增不减）或几十条看不懂的语言轨满足，把唯一跟屏幕一致的 live 轨永久掐掉。
function fushiHasFullEpisodeTrack(videoKey) {
  const claimed = fushiClaimFullTrackLang();
  if (!claimed) return false;
  return !!pickPrimaryCueTrack(fushiEpisodeCues, videoKey, FUSHI_LIVE_LANG, claimed);
}

/**
 * 当前播放时刻在整轨中的精确 [startMs,endMs] 窗。整轨缺席、或当前时刻落在字幕间隙
 * （静音段）时返回 null，交由调用方回落 DOM 采样窗。
 * @returns {{text:string,startV:number,endV:number}|null}
 */
function fushiFullTrackWindowAt() {
  const hit = fushiFullTrackCueAt();
  if (!hit) return null;
  const cue = hit.cues[hit.idx];
  return { text: cue.text || '', startV: cue.startMs, endV: cue.endMs };
}
/**
 * 当前播放时刻命中的整轨 cue：整轨 + 下标。多句合一制卡要的就是 cues[idx±n]，此前
 * fushiFullTrackWindowAt 算过 idx 却只回一条窗、把整轨和下标丢了。
 * @returns {{cues:Array<{startMs:number,endMs:number,text:string}>, idx:number}|null}
 */
function fushiFullTrackCueAt() {
  const cues = fushiActiveFullTrackCues();
  if (!cues) return null;
  const nowV = fushiVideoTimeMs();
  if (nowV === null) return null;
  const idx = findCueIndexAt(cues, nowV);
  if (idx < 0) return null;
  return { cues: cues, idx: idx };
}
/**
 * 面板行查词带来的精确窗（{startMs,endMs}）在整轨里的位置——按起止时间精确匹配。
 * 找不到（该行来自 live 伪轨/别的轨）→ null，上下文功能对这一句不可用。
 * @returns {{cues:Array, idx:number}|null}
 */
function fushiFullTrackCueMatching(startMs, endMs) {
  const cues = fushiActiveFullTrackCues();
  if (!cues) return null;
  for (let i = 0; i < cues.length; i++) {
    if (cues[i].startMs === startMs && cues[i].endMs === endMs) return { cues: cues, idx: i };
  }
  return null;
}
/** @param {unknown} s @returns {string} 折叠空白（cue 文本可能带 '\n'，屏上同句按行排版）。 */
function fushiCaptionTextNormalize(s) {
  return String(s || '').replace(/\s+/g, ' ').trim();
}
/**
 * 站点原生字幕上被悬停的那一行在整轨里对应的 cue，与字幕面板行同形 {text,startMs,endMs}。
 *
 * 反馈 #RvwGCEtAsd：YouTube 滚动自动字幕屏上同时留着上一行 A 与当前行 B，ASR 轨截断后
 * A.endMs == B.startMs；按播放时刻查整轨（fushiFullTrackCueAt）只会命中 B，而用户悬停的是 A。
 * 屏上还留着的行一定是刚放过的句，所以只在起点不晚于当前时刻的最近 FUSHI_RECENT_LINES_MAX 条里
 * 由近到远找：先认全文相等，再认文本相关（人工字幕一条 cue 折成两行显示时，每行是 cue 的一段）。
 * 整轨缺席 / 行文本为空 / 对不上 → null，调用方保持按播放时刻取整轨的原行为。
 * @param {string} lineText
 * @returns {{text:string,startMs:number,endMs:number}|null}
 */
function fushiFullTrackCueForCaptionLine(lineText) {
  const line = fushiCaptionTextNormalize(lineText);
  if (!line) return null;
  const cues = fushiActiveFullTrackCues();
  if (!cues) return null;
  const nowV = fushiVideoTimeMs();
  if (nowV === null) return null;
  let lo = 0;
  let hi = cues.length - 1;
  let last = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (cues[mid].startMs <= nowV) { last = mid; lo = mid + 1; } else { hi = mid - 1; }
  }
  if (last < 0) return null;
  const floor = Math.max(0, last - FUSHI_RECENT_LINES_MAX + 1);
  const pick = (related) => {
    for (let i = last; i >= floor; i--) {
      const text = fushiCaptionTextNormalize(cues[i].text);
      if (related ? fushiCueTextRelated(text, line) : text === line) return cues[i];
    }
    return null;
  };
  const cue = pick(false) || pick(true);
  return cue ? { text: cue.text || '', startMs: cue.startMs, endMs: cue.endMs } : null;
}
/**
 * 查词命中点若在站点原生字幕里：该行的整轨精确窗；否则 null。
 * @param {Node|null|undefined} node
 * @returns {{text:string,startMs:number,endMs:number}|null}
 */
function fushiCaptionLineCueWindowAt(node) {
  return fushiFullTrackCueForCaptionLine(fushiCaptionLineTextAt(node));
}
// 整轨 key 的语言段：Netflix 同一语言常有普通字幕与 CC / SDH 两条轨，只按语言会互相覆盖——带了
// trackId（netflix-bridge）就拼成 `lang~trackId`，消费端按第一个 `~` 拆回语言与轨 id。
function fushiFullTrackLangSegment(msg) {
  const lang = String(msg.lang || 'und');
  return msg.trackId ? lang + '~' + String(msg.trackId) : lang;
}
// 轨的站点显示名（「English [CC]」）：key → 名字。面板列轨时优先显示它，裸语言段只作兜底。
const fushiTrackLabels = Object.create(null);
window.fushiTrackLabels = fushiTrackLabels;
// 轨的语言码：key → `en` / `ja`。key 的语言段是站点显示名时（youtube-bridge：同语言人工轨与
// ASR 轨靠名字区分）语言偏好匹配认不出它，桥随消息带上 languageCode 记在这里，消费端
// （app 的 glue）据此上报语言。没有记录 = 语言段本身就是语言码。
const fushiTrackLangCodes = Object.create(null);
window.fushiTrackLangCodes = fushiTrackLangCodes;
// 桥带了语言码的轨：语言段就是显示名，记进 fushiTrackLabels 供消费端显示。
function fushiNoteStreamTrackLang(key, lang, languageCode) {
  const code = String(languageCode || '').replace(/\|/g, '_');
  if (!code) return;
  fushiTrackLangCodes[key] = code;
  if (!fushiTrackLabels[key]) fushiTrackLabels[key] = lang;
}
function fushiOnFullEpisodeCuesFailed(msg) {
  try {
    const vid = String(msg.videoId || netflixVideoIdFromPath(location.pathname) || '');
    const key = vid + '|' + fushiFullTrackLangSegment(msg);
    if (typeof window.fushiSubtitlePanelOnTrackFailed === 'function') {
      window.fushiSubtitlePanelOnTrackFailed(key, String(msg.err || ''));
    }
  } catch (_) {}
}
function fushiOnFullEpisodeCues(msg) {
  try {
    const cues = msg.format === 'ttml' ? parseTtml(msg.text) : parseWebVtt(msg.text);
    if (!cues || !cues.length) return;
    const vid = String(msg.videoId || netflixVideoIdFromPath(location.pathname) || '');
    const key = vid + '|' + fushiFullTrackLangSegment(msg);
    if (msg.label) fushiTrackLabels[key] = String(msg.label);
    fushiEpisodeCues[key] = cues;
    delete fushiLazyTracks[key]; // 占位轨拿到真 cue 就不再是「待加载」
    try {
      console.log('[Fushi][TODO-1219] full-episode cues intercepted:', key, cues.length, 'cues; first:', cues.slice(0, 3));
    } catch (_) {}
    // TODO-1219 P2：通知面板有新轨可用（切集/切轨会重放清单）。面板在同一隔离世界、于 content.js
    // 之后加载，注册此钩子；未加载时静默跳过。
    try {
      if (typeof window.fushiSubtitlePanelOnCues === 'function') window.fushiSubtitlePanelOnCues(key);
    } catch (_) {}
  } catch (_) {}
}
// 播放器状态通道的整份轨清单（netflix-bridge.js harvestPlayerState）：每条文字轨登记成空 cue 的
// 占位轨（key 与整轨同形 `${videoId}|${lang}~${trackId}`，cue 到了同 key 覆盖），菜单 / 侧边栏
// 立刻能列出全部轨；用户选中时 fushiRequestLazyTrack 发 {__fushiNf:'fetchTrack'} 让桥真取。
function fushiOnNetflixTracks(msg) {
  try {
    if (!Array.isArray(msg.tracks)) return;
    const vid = String(msg.videoId || netflixVideoIdFromPath(location.pathname) || '');
    if (!vid) return;
    for (const t of msg.tracks) {
      if (!t || !t.lang || !t.trackId) continue;
      const key = vid + '|' + fushiFullTrackLangSegment(t);
      if (t.label) fushiTrackLabels[key] = String(t.label);
      if (fushiEpisodeCues[key] && fushiEpisodeCues[key].length) continue; // 已有真 cue
      if (fushiLazyTracks[key]) continue; // 已登记
      fushiEpisodeCues[key] = [];
      fushiLazyTracks[key] = true;
      fushiNotifyPanel(key);
    }
  } catch (_) {}
}
window.addEventListener('message', (e) => {
  if (e.source !== window || !e.data) return;
  if (e.data.__fushiNf === 'cuesFailed') { fushiOnFullEpisodeCuesFailed(e.data); return; }
  if (e.data.__fushiNf === 'meta') { fushiOnNetflixMeta(e.data); return; }
  if (e.data.__fushiNf === 'tracks') { fushiOnNetflixTracks(e.data); return; }
  if (e.data.__fushiNf !== 'cues') return;
  fushiOnFullEpisodeCues(e.data);
});
// TODO-1219/1363（勾选面板要刷新 + 面板空列表的根因）：本脚本 document_idle 注入，主世界
// netflix-bridge.js document_start 就装好 hook——Netflix 播放清单/字幕轨常在**本 listener 注册前**
// 就被抓取并 postMessage 出去，fire-and-forget 的消息永久丢失 → store 空、勾选开关无物可挂、
// 面板只剩预取的下一集轨（列表空）。接收端就位后立刻请求 bridge 重放已存档的 cue 消息，消除时序运气。
try { window.postMessage({ __fushiNf: 'replayCues' }, '/'); } catch (_) {}
// ── asb 移植：通用流媒体字幕桥（stream-bridge.js，MAIN 世界）→ store ──
// TVer / Bilibili.tv / bilibili.com / Hulu JP / Prime Video 的主世界桥抓到整集字幕原文后经
// {__fushiStream:'cues'} 送到这里，按 format 分派解析器写进 fushiEpisodeCues。
// 轨 key 用桥捕获时的 host+path（与 fushiVideoKey 的通用回落同构）——SPA 换集后
// 消息晚到也落在正确的视频 key 下。存档/重放握手与 netflix-bridge 相同。
// ── YouTube 自动字幕分句整合（反馈 97pds8EODm，扩展设置 subtitleMergeAsrSentences）──
// 自动字幕轨（youtube-bridge 标了 asr 的、本地 server 兜底的 isAutoGenerated 轨）的原始行 cue
// （桥那条带词级时间 words）存在 fushiAsrRawCues，store 里放按开关派生的那一份：开 =
// fushiMergeAsrSentenceCues（subtitle-adapters.js）按句重切，关 = 原样按行。开关由 content.js
// 读 storage 后调 fushiSetAsrSentenceMerge；app 内网页视频不调，恒为关。切换时就地重算全部
// 已登记的轨并通知面板，不重新取轨。人工轨从不进这里——它本来就按句切好了。
let fushiAsrSentenceMerge = false;
const fushiAsrRawCues = Object.create(null); // key → [{startMs,endMs,text,words?}]
function fushiAsrTrackCues(raw) {
  if (fushiAsrSentenceMerge) return fushiMergeAsrSentenceCues(raw);
  return raw.map((c) => ({ startMs: c.startMs, endMs: c.endMs, text: c.text }));
}
function fushiStoreAsrTrack(key, raw) {
  fushiAsrRawCues[key] = raw;
  fushiEpisodeCues[key] = fushiAsrTrackCues(raw);
}
function fushiSetAsrSentenceMerge(on) {
  const next = on === true;
  if (next === fushiAsrSentenceMerge) return;
  fushiAsrSentenceMerge = next;
  for (const key in fushiAsrRawCues) {
    fushiEpisodeCues[key] = fushiAsrTrackCues(fushiAsrRawCues[key]);
    fushiNotifyPanel(key);
  }
}
window.fushiSetAsrSentenceMerge = fushiSetAsrSentenceMerge;
function fushiAsrWords(words) {
  if (!Array.isArray(words)) return null;
  return words.flatMap((w) => (w && typeof w.text === 'string' && w.text && Number.isFinite(w.offsetMs)
    ? [{ offsetMs: w.offsetMs, text: w.text }] : []));
}
// 同一视频 key 下的分集身份（bilibili 分 P：地址只换 `?p=`，key 不变）。桥在 cue 之前先发
// {__fushiStream:'episode', episode, status}：换了一集就清掉上一集登记的轨，否则没有字幕的分 P
// 会继续显示上一 P 的字幕。status 记进 fushiSubtitleAvailability，空列表据此说明是「没有字幕」
// 还是「要登录站点」（'ok' / 'none' / 'login'）。
const fushiStreamEpisodes = Object.create(null); // videoKey → { episode, keys: [轨 key] }
const fushiSubtitleAvailability = Object.create(null); // videoKey → status
window.fushiSubtitleAvailability = fushiSubtitleAvailability;
function fushiStreamVideoKey(msg) {
  return String(msg.videoKey ||
    (location.hostname + (msg.path || location.pathname))).replace(/\|/g, '_');
}
function fushiOnStreamEpisode(msg) {
  try {
    const episode = String(msg.episode || '');
    if (!episode) return;
    const vidKey = fushiStreamVideoKey(msg);
    const previous = fushiStreamEpisodes[vidKey];
    if (!previous || previous.episode !== episode) {
      const stale = previous ? previous.keys : [];
      for (const key of stale) {
        delete fushiEpisodeCues[key];
        delete fushiTrackLabels[key];
        delete fushiTrackLangCodes[key];
      }
      fushiStreamEpisodes[vidKey] = { episode: episode, keys: [] };
      fushiSubtitleAvailability[vidKey] = String(msg.status || 'ok');
      stale.forEach(fushiNotifyPanel); // 消费端按 key 重读 store：读不到就是这条轨没了
      return;
    }
    fushiSubtitleAvailability[vidKey] = String(msg.status || 'ok');
  } catch (_) {}
}
function fushiOnStreamCues(msg) {
  try {
    const vidKey = fushiStreamVideoKey(msg);
    const current = msg.episode ? fushiStreamEpisodes[vidKey] : null;
    // 上一集的字幕下载完时已经换集：丢掉，不混进这一集。
    if (current && current.episode !== String(msg.episode)) return;
    let cues;
    const asr = msg.asr === true && msg.format === 'cues';
    if (msg.format === 'cues' && Array.isArray(msg.cues)) {
      cues = msg.cues.flatMap((cue) => {
        if (!cue || typeof cue.startMs !== 'number' || typeof cue.endMs !== 'number') return [];
        const text = String(cue.text || '').trim();
        if (!text) return [];
        const out = { startMs: cue.startMs, endMs: cue.endMs, text };
        const words = asr ? fushiAsrWords(cue.words) : null;
        if (words && words.length) out.words = words;
        return [out];
      });
    } else if (msg.format === 'ttml') cues = parseTtml(msg.text);
    else if (msg.format === 'bbjson') cues = parseBilibiliJson(msg.text);
    else cues = parseWebVtt(msg.text); // webvtt / srt（parseWebVtt 兼容 SRT 块）
    if (!cues || !cues.length) return;
    const lang = String(msg.lang || 'und').replace(/\|/g, '_');
    const key = vidKey + '|' + lang;
    if (current && current.keys.indexOf(key) < 0) current.keys.push(key);
    fushiNoteStreamTrackLang(key, lang, msg.languageCode);
    if (asr) fushiStoreAsrTrack(key, cues);
    else {
      delete fushiAsrRawCues[key];
      fushiEpisodeCues[key] = cues;
    }
    delete fushiLazyTracks[key]; // 占位轨拿到真 cue 就不再是「待加载」
    fushiNotifyPanel(key);
  } catch (_) {}
}
// BUG-2194：按需加载的**占位轨**。主世界桥（youtube-bridge.js）先发整份轨清单
// {__fushiStream:'tracks'}，这里按 key 登记成空 cue 的占位（面板据 fushiLazyTracks 把它列
// 出来标「未加载」），用户选中时 fushiRequestLazyTrack 发 {__fushiStream:'fetchTrack'} 让桥
// 真取。pickPrimaryCueTrack / fushiHasFullEpisodeTrack 都跳过空轨，占位永远不会当主路径。
const fushiLazyTracks = Object.create(null); // key → true
window.fushiLazyTracks = fushiLazyTracks;
function fushiOnStreamTracks(msg) {
  try {
    if (!Array.isArray(msg.tracks)) return;
    const vidKey = fushiStreamVideoKey(msg);
    for (const t of msg.tracks) {
      const lang = String((t && t.lang) || '').replace(/\|/g, '_');
      if (!lang) continue;
      const key = vidKey + '|' + lang;
      fushiNoteStreamTrackLang(key, lang, t.languageCode);
      if (fushiEpisodeCues[key] && fushiEpisodeCues[key].length) continue; // 已有真 cue
      if (fushiLazyTracks[key]) continue; // 已登记
      fushiEpisodeCues[key] = [];
      fushiLazyTracks[key] = true;
      fushiNotifyPanel(key);
    }
  } catch (_) {}
}
// 桥按需取轨失败（{__fushiStream:'cuesFailed'}）：与 Netflix 的 cuesFailed 同一条失败回执出口。
function fushiOnStreamCuesFailed(msg) {
  try {
    const vidKey = String(msg.videoKey || '').replace(/\|/g, '_');
    const lang = String(msg.lang || '').replace(/\|/g, '_');
    if (!vidKey || !lang) return;
    if (typeof window.fushiSubtitlePanelOnTrackFailed === 'function') {
      window.fushiSubtitlePanelOnTrackFailed(vidKey + '|' + lang, String(msg.err || ''));
    }
  } catch (_) {}
}
/**
 * 请求桥真取一条占位轨。非占位（已有 cue / 未登记）→ false。
 * @param {string} key `${videoKey}|${lang}`
 * @returns {boolean}
 */
window.fushiRequestLazyTrack = function (key) {
  if (!fushiLazyTracks[key]) return false;
  const sep = key.indexOf('|');
  if (sep < 0) return false;
  // Netflix 占位轨（lang 段带 `~trackId`）走 netflix-bridge 的按需取轨。
  const seg = key.slice(sep + 1);
  const tilde = seg.indexOf('~');
  if (fushiSite() === 'netflix' && tilde > 0) {
    try {
      window.postMessage({ __fushiNf: 'fetchTrack', videoId: key.slice(0, sep), trackId: seg.slice(tilde + 1) }, '/');
    } catch (_) { return false; }
    return true;
  }
  try {
    window.postMessage({ __fushiStream: 'fetchTrack', videoKey: key.slice(0, sep), lang: key.slice(sep + 1) }, '/');
  } catch (_) { return false; }
  return true;
};
window.addEventListener('message', (e) => {
  if (e.source !== window || !e.data) return;
  if (e.data.__fushiStream === 'cues') fushiOnStreamCues(e.data);
  else if (e.data.__fushiStream === 'episode') fushiOnStreamEpisode(e.data);
  else if (e.data.__fushiStream === 'tracks') fushiOnStreamTracks(e.data);
  else if (e.data.__fushiStream === 'cuesFailed') fushiOnStreamCuesFailed(e.data);
});
try { window.postMessage({ __fushiStream: 'replayCues' }, '/'); } catch (_) {}
// ── TODO-1363：通用字幕轨 provider（所有站点） ──
// 数据契约不变：window.fushiEpisodeCues[`${videoKey}|${lang}`] = [{startMs,endMs,text}]，新数据到达
// 即调 window.fushiSubtitlePanelOnCues(key)。Netflix 整集拦截之外新增两条通用通道，站点差异全部
// 收敛在「谁往 store 里写」，面板零站点特例：
//   a) HTML5 video.textTracks 全量收割——任何用原生 <track>/TextTrack 的站点，cue 是结构化数据
//      （精确起止 + 文本），整轨直接读出，随流媒体渐进加载增量刷新；
//   b) DOM 字幕采样升格 live 轨——fushiSampleCue 已在采字幕（YouTube .ytp-caption-segment /
//      Netflix .player-timedtext 等既有通道），把采到的句子按视频时间有序去重进 `${videoKey}|live`
//      轨，边看边长（YouTube 自绘字幕不走 textTracks，靠这条）。
function fushiVideoKey() {
  const site = fushiSite();
  if (site === 'netflix') {
    const id = fushiNetflixId();
    if (id) return id; // 与整集拦截的 store key（manifest movieId）对齐
  }
  if (site === 'youtube') {
    const id = fushiYoutubeId();
    if (id) return 'yt-' + id;
  }
  // 其它站点：host+path 即视频身份（'|' 是 store key 分隔符，替换掉防串 key）。
  return (location.hostname + location.pathname).replace(/\|/g, '_');
}
// 面板（subtitle-panel.js，同隔离世界后加载）用同一把 key 过滤当前视频的轨。
window.fushiVideoKey = fushiVideoKey;

function fushiNotifyPanel(key) {
  try {
    if (typeof window.fushiSubtitlePanelOnCues === 'function') window.fushiSubtitlePanelOnCues(key);
  } catch (_) {}
}
// 有序插入 + 去重：同文本且句首相差 <windowMs 视为同一句（倒退/回放重看不重复入轨）。
// windowMs 缺省 750；textTracks 收割传 1（精确时间轴，只有 startMs 完全相同才算同一条——连续
// 两声相同短句是真实台词，不能被宽窗误杀）。DOM 采样 live 轨不走这里，按区间合并（fushiNormalizeLiveCue）。
// 返回是否真插入。
function fushiSortedCueInsert(cues, cue, windowMs) {
  const win = windowMs > 0 ? windowMs : 750;
  let lo = 0;
  let hi = cues.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (cues[mid].startMs <= cue.startMs) lo = mid + 1; else hi = mid;
  }
  for (let i = lo - 1; i >= 0 && cue.startMs - cues[i].startMs < win; i--) {
    if (cues[i].text === cue.text) return false;
  }
  for (let j = lo; j < cues.length && cues[j].startMs - cue.startMs < win; j++) {
    if (cues[j].text === cue.text) return false;
  }
  cues.splice(lo, 0, cue);
  return true;
}

// live cue 引用只保存在 fushiSamplerState 当前代际；SPA/video remount 后旧引用不可达。
//
// live 轨不变式：cue 按 startMs 有序、两两**不重叠**；同一句（时间相交且文本相关）只留一条。
// DOM 采样看到的只是「这句话此刻在屏上」：seek 落在句中采到的起点偏晚、逐字扩长前后文本不同、
// 来回拖动会把同一句采到好几次——写入一律按时间区间合并（更早的起点、更完整的文本、更晚的
// 终点），而不是只按「句首相差 <750ms 且全文相等」去重后插入（那样回拖一次就多叠一条）。
// 文本相关：一方包含另一方（逐字扩长、半句 / 全句）。前缀关系是其中更强的一种（同一句从头长），
// 时间判据可以放宽；仅「中间包含」只在时间真的相交时才算同一句。
function fushiCueTextRelated(a, b) {
  return !!a && !!b && (a.indexOf(b) >= 0 || b.indexOf(a) >= 0);
}
function fushiCueTextPrefixRelated(a, b) {
  return !!a && !!b && (a.indexOf(b) === 0 || b.indexOf(a) === 0);
}
function fushiLiveTrackKey(state) {
  return state.key + '|' + FUSHI_LIVE_LANG;
}
// 把 cue 放回 track 并恢复不变式：吸收与它时间相交且文本相关的其它条，按 startMs 有序插回，
// 再把与它相交的不相关邻居裁边（前一条的尾巴收到它的起点，它的尾巴收到后一条的起点）。
function fushiNormalizeLiveCue(state, track, cue) {
  const at = track.indexOf(cue);
  if (at >= 0) track.splice(at, 1);
  for (let i = track.length - 1; i >= 0; i--) {
    const other = track[i];
    if (other.endMs <= cue.startMs || other.startMs >= cue.endMs) continue;
    if (!fushiCueTextRelated(other.text, cue.text)) continue;
    cue.startMs = Math.min(cue.startMs, other.startMs);
    cue.endMs = Math.max(cue.endMs, other.endMs);
    if (other.text.length > cue.text.length) {
      cue.text = other.text;
      if (other.ruby) cue.ruby = other.ruby; else delete cue.ruby;
    }
    if (state.liveCueBaseEnd < other.endMs) state.liveCueBaseEnd = other.endMs;
    track.splice(i, 1);
  }
  let lo = 0;
  let hi = track.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (track[mid].startMs <= cue.startMs) lo = mid + 1; else hi = mid;
  }
  track.splice(lo, 0, cue);
  const prev = track[lo - 1];
  if (prev && prev.endMs > cue.startMs) prev.endMs = Math.max(prev.startMs + 1, cue.startMs);
  const next = track[lo + 1];
  if (next && cue.endMs > next.startMs) cue.endMs = Math.max(cue.startMs + 1, next.startMs);
}
// 当前句的完整快照文本并进 cue：快照包含旧文本（逐字扩长 / 这次从句首看到了全句）就换成快照，
// 旧文本更完整（这次只看到半句）就保留。
function fushiMergeLiveCueText(cue, text, segments) {
  if (!text || text === cue.text || cue.text.indexOf(text) >= 0) return;
  if (text.indexOf(cue.text) < 0) return; // 不相关：不改
  cue.text = text;
  delete cue.ruby;
  fushiAttachCueRuby(cue, segments);
}
function fushiLiveCueStart(state, text, startV) {
  state.liveCue = null;
  if (!text) return;
  // 整轨优先：已有整集拦截/textTracks 收割的真语言轨时，DOM 实时采样退居兜底，不再往
  // `|live` 伪轨写——两条来源并存会让面板多出一条重复的抖动轨（用户诉求：实时采集只能
  // 是降级）。注意 cueHist 仍照常采样，fushiCurrentCueWindowV 是整轨查不中（字幕间隙、
  // 整轨尚未到达）时的最后退路，所以这是降级不是砍掉退路。
  if (fushiHasFullEpisodeTrack(state.key)) return;
  const key = fushiLiveTrackKey(state);
  const track = fushiEpisodeCues[key] || (fushiEpisodeCues[key] = []);
  // 「这句我采过吗」：前缀相关且落进已有那条的整段时间窗 [startMs-3000, endMs+750]，或仅中间
  // 包含且起点落在那条的 [startMs, endMs) 之内。判据用整段区间而不是「句首相差 <750ms」窄窗，是
  // 因为 startMs 记的是**这句在 DOM 里被我们看到的时刻**：上一次经过若是 seek 落在句中，它就比真实
  // 句首晚了一两秒。向后容差 750ms 只是采样抖动；向前 3s 是因为这一次从句首采到它，新起点反而更早。
  // 中间包含（只看到两行一句的后一行、或别的位置恰好含这几个字）没有这层「同一句从头长」的
  // 保证，必须时间真的相交才并。
  // 例外只有一个：同一次采样里刚定格的上一条要跳过——DOM 在同一时刻把 abcdef 更正/缩短成
  // abc 是**新句**而不是历史重复（justEndedCue 每次采样开头清空，只在本次采样内有效）。
  let cue = null;
  for (const existing of track) {
    if (existing === state.justEndedCue) continue;
    const prefix = fushiCueTextPrefixRelated(existing.text, text);
    if (prefix) {
      if (startV < existing.startMs - 3000 || startV > existing.endMs + 750) continue;
    } else {
      if (!fushiCueTextRelated(existing.text, text)) continue;
      if (startV < existing.startMs || startV >= existing.endMs) continue;
    }
    cue = existing;
    break;
  }
  if (cue) {
    // 命中历史：并进那一条（起点取更早，文本取更完整），已定格的终点只增不减。
    state.liveCueBaseEnd = cue.endMs;
    cue.startMs = Math.min(cue.startMs, startV);
    fushiMergeLiveCueText(cue, text, state.lastSegments);
  } else {
    cue = { startMs: startV, endMs: startV + 1500, text: text };
    fushiAttachCueRuby(cue, state.lastSegments);
    state.liveCueBaseEnd = startV;
  }
  fushiNormalizeLiveCue(state, track, cue);
  state.liveCue = cue;
  fushiNotifyPanel(key);
}
// 段序列只有在拼接结果与 cue 正文完全一致时才挂上去：DOM 快照是**整句**，而逐字扩长被切成
// 下一行时 cue.text 只是后缀，两者错位就会把振假名标到别的字上。宁可这行不画振假名。
function fushiAttachCueRuby(cue, segments) {
  if (!cue || !Array.isArray(segments) || !segments.length) return;
  const joined = segments.map((seg) => seg.text).join('').trim();
  if (joined !== cue.text) return;
  if (!segments.some((seg) => seg.reading)) return; // 整句没有注音：不必带这份数据
  cue.ruby = segments;
}

// 当前句逐字扩长：把采样器的完整当前句（state.curText）并进 live cue。
function fushiLiveCueAppend(state, nowV) {
  const cue = state.liveCue;
  if (!cue) return false;
  const key = fushiLiveTrackKey(state);
  const track = fushiEpisodeCues[key];
  if (!track) return false;
  fushiMergeLiveCueText(cue, state.curText, state.lastSegments);
  // 句子仍在屏幕上时保持一个向后的暂定窗；真正换句/清空时由 fushiLiveCueEnd 定格。
  cue.endMs = Math.max(cue.endMs, nowV + 1500);
  fushiNormalizeLiveCue(state, track, cue);
  fushiNotifyPanel(key);
  return true;
}

function fushiLiveCueEnd(state, endV) {
  const cue = state.liveCue;
  if (cue && typeof endV === 'number' && endV > cue.startMs) {
    // 暂定窗收回到真实终点；命中历史的那条不短于它原本定格的终点。
    cue.endMs = Math.max(state.liveCueBaseEnd, endV);
    const key = fushiLiveTrackKey(state);
    const track = fushiEpisodeCues[key];
    if (track) {
      fushiNormalizeLiveCue(state, track, cue);
      fushiNotifyPanel(key);
    }
  }
  // 本次采样内刚定格的这条：紧随其后的 fushiLiveCueStart 不得把它当成「历史里的同一句」。
  state.justEndedCue = cue;
  state.liveCue = null;
}
// a) textTracks 全量收割：轮询归并。kind 只收 subtitles/captions。两条完整性规则：
//   ① disabled 轨浏览器根本不加载 cues → 以前直接跳过 = 只有播放器当前开着的那条轨能进
//      store，侧边栏语言轨永远只有一条。asbplayer 同款做法：临时升到 hidden（加载 cues 但
//      不渲染、不影响站点显示），下一轮轮询即可收割全部语言轨。
//   ② 归并而非整轨覆盖：hls.js/Shaka 的分片字幕会随 back-buffer 回收 / seek 重建而增删
//      cue——旧的「条数没长就跳过、长了整轨覆盖」两个方向都丢字幕（新区间进不来 / 旧区间
//      被抹掉），正是「侧边栏字幕不全」的主根因。逐条有序插入（fushiSortedCueInsert 同文本
//      ±750ms 去重），轨只增不减，快进/回看过的各区间都留得住。
// 每条 track 只尝试升 hidden 一次：站点播放器（hls.js 等）若把 mode 拨回 disabled，那是它在
// 管理轨道，1.2s 轮询若反复翻回去会形成无限拉锯（每次翻转都触发站点侧 change 处理）。一次
// 尝试足以让静态播放器把 cues 加载出来；被站点收回的轨就尊重站点。
const fushiPromotedTracks = typeof WeakSet === 'function' ? new WeakSet() : null;
function fushiHarvestTextTracks() {
  const v = document.querySelector('video');
  if (!v || !v.textTracks || !v.textTracks.length) return;
  const vidKey = fushiVideoKey();
  // 同语言多轨（如 "English" 与 "English [CC]"，language 同为 en）必须分 key，否则两条轨的
  // cue 被归并进同一条侧边栏轨、台词穿插重复且轨只增不减无法恢复。仅在语言撞车时才把 label
  // 编进轨身份——单轨语言保持裸语言码，与其它 provider（stream-bridge/YouTube）的 key 习惯一致。
  const langCount = Object.create(null);
  for (let i = 0; i < v.textTracks.length; i++) {
    const t = v.textTracks[i];
    if (!t || (t.kind !== 'subtitles' && t.kind !== 'captions')) continue;
    const l = String(t.language || t.label || 'und');
    langCount[l] = (langCount[l] || 0) + 1;
  }
  for (let i = 0; i < v.textTracks.length; i++) {
    const tt = v.textTracks[i];
    if (!tt || (tt.kind !== 'subtitles' && tt.kind !== 'captions')) continue;
    if (tt.mode === 'disabled') {
      if (fushiPromotedTracks && !fushiPromotedTracks.has(tt)) {
        fushiPromotedTracks.add(tt);
        try { tt.mode = 'hidden'; } catch (_) {}
      }
      continue; // cues 要到下一轮轮询才加载好
    }
    if (!tt.cues || !tt.cues.length) continue;
    const langRaw = String(tt.language || tt.label || 'und');
    const langId = langCount[langRaw] > 1
      ? langRaw + '·' + String(tt.label || '#' + i)
      : langRaw;
    const key = vidKey + '|' + langId.replace(/\|/g, '_');
    const track = fushiEpisodeCues[key] || (fushiEpisodeCues[key] = []);
    let inserted = false;
    for (let j = 0; j < tt.cues.length; j++) {
      const c = tt.cues[j];
      if (!c || typeof c.startTime !== 'number' || typeof c.endTime !== 'number') continue;
      const raw = String(c.text || '');
      const text = stripCueTags(raw);
      if (!text) continue;
      const cue = { startMs: Math.round(c.startTime * 1000), endMs: Math.round(c.endTime * 1000), text: text };
      if (typeof splitCueRuby === 'function') fushiAttachCueRuby(cue, splitCueRuby(raw));
      if (fushiSortedCueInsert(track, cue, 1)) inserted = true;
    }
    if (inserted) fushiNotifyPanel(key);
  }
}
try { setInterval(fushiHarvestTextTracks, 1200); } catch (_) {}
// c) YouTube 真整集字幕（BUG-783 后续 / A）：YouTube 自绘字幕不走 textTracks，DOM 采样（live 轨）
//    暂停/seek/字幕未渲染时不稳、拿不到整集。改向本地 Fushi server 要真字幕——server 复用 app 内
//    已修的解析器（androidVr getPlayerResponse + format-3 timedtext），一次拿全部轨（自动/人工）+
//    整集 cue，写进 store（真语言标签轨，面板排序自然盖过 |live）。best-effort：失败静默、live 回退。
function fushiYtCaptionLabel(t, used) {
  let base = String(t.languageName || t.languageCode || 'und').replace(/\|/g, '_');
  if (t.isAutoGenerated && !/auto|自动/i.test(base)) base += ' (自动)';
  if (t.isTranslated) base += ' →译';
  let label = base;
  let n = 2;
  while (used.has(label)) label = base + ' #' + (n++); // 同名轨去重（防覆盖）
  used.add(label);
  return label;
}
function fushiApplyYoutubeServerCaptions(resp) {
  if (!resp || !resp.ok || !resp.data || !Array.isArray(resp.data.tracks)) return 0;
  const vidKey = fushiVideoKey();
  const used = new Set();
  let applied = 0;
  for (const t of resp.data.tracks) {
    if (!t || !Array.isArray(t.cues) || !t.cues.length) continue;
    const cues = [];
    for (const c of t.cues) {
      if (!c || typeof c.startMs !== 'number' || typeof c.endMs !== 'number') continue;
      const text = String(c.text || '');
      if (!text) continue;
      cues.push({ startMs: c.startMs, endMs: c.endMs, text: text });
    }
    if (!cues.length) continue;
    const key = vidKey + '|' + fushiYtCaptionLabel(t, used);
    if (t.isAutoGenerated) fushiStoreAsrTrack(key, cues); // 无词级时间：只按标点与封顶合并
    else fushiEpisodeCues[key] = cues;
    fushiNotifyPanel(key);
    applied++;
  }
  return applied;
}
