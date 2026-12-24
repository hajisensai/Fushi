// 录「Fushi 浏览器扩展在 YouTube 英文字幕上查词」的实机片段（宣传视频「用 Fushi 学英语」的 uv-en-youtube.mp4）。
//
// 全程无可见窗口：Chrome for Testing headless + CDP。逐帧 Page.startScreencast 收帧，按帧时间戳
// 拼成 30fps；原声另用 yt-dlp 取同一段音轨，按录制时视频的实际播放 / 暂停时间轴对齐后混进去。
//
// 前置（都要先就绪，脚本不替你起）：
//   1. 一个跑着的 Fushi 后端，扩展连得到、已导入英语词典。推荐无头服务端（无界面、不抢桌面）：
//        fushi_server init --language en
//        # fushi_server.yaml 改：port: 38990 / tls: false（扩展只走 http）
//        fushi_server dict add ecdict-en-zh.zip
//        fushi_server serve
//      token = 服务端数据库 preferences 表的 sync_server_password（--server-db 给出 fushi.db 路径时脚本自己读）。
//   2. Chrome for Testing（正式版 Chrome 不认 --load-extension）：npx @puppeteer/browsers install chrome@stable。
//   3. PATH 上有 ffmpeg、yt-dlp（取原声；--no-audio 可跳过）。Node >= 22.13（全局 WebSocket、node:sqlite）。
//
// 用法（参数都有默认值，按本机路径写；换机器时覆盖）：
//   node fushi/tool/update_video/english/record_youtube_lookup.mjs \
//     --chrome D:/hibiki-tmp/cft158/chrome/win64-158.0.8127.88/chrome-win64/chrome.exe \
//     --server-db D:/hibiki-tmp/english-video/server/home/data/support/fushi.db --port 38990 \
//     --out D:/hibiki-tmp/english-video/clips/uv-en-youtube.mp4
//   --token <t> 可替代 --server-db；--keep 保留逐帧 jpg（工作目录 --work，默认 out 旁边的 .work-*，
//   里面另有 popup.png 结尾截图与 marks.json 时间轴）；--probe 只开页面截一张图、打印字幕请求，调试用。
//
// 画面：Kurzgesagt「Trees Are So Weird」(ZSch_NgZpQs) 人工英文字幕，3:03 起播（上一句 How do you not die? 开头），
// 停在 3:05.28 那句「So trees came up with one of the / most amazing ways any organism grows,」，
// 假指针移到 came 上按住 Shift 悬停（扩展默认的悬停查词触发键），弹窗显示 come up with 及中文释义。
//
// 字幕走扩展自绘的「Fushi 字幕」覆盖层 + 「替代站点原生字幕」（扩展 storage 里写 netflixSubtitlePanel /
// subtitleOverlayEnabled / subtitleReplaceNative = true，等同用户点播放器上的 Fushi 按钮打开）：
// headless 下 YouTube 自己的 timedtext 请求缺 PO token、回空正文，原生 CC 不出字；扩展的 youtube-bridge
// 走 Innertube 取到整轨人工字幕。广告相关请求用 Network.setBlockedURLs 拦掉。

import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const EXT_DIR = path.resolve(HERE, '../../../assets/browser_extension');

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) continue;
    const key = a.slice(2);
    const next = argv[i + 1];
    if (next === undefined || next.startsWith('--')) out[key] = true;
    else { out[key] = next; i++; }
  }
  return out;
}

const args = parseArgs(process.argv.slice(2));
const CFG = {
  chrome: args.chrome || 'D:/hibiki-tmp/cft158/chrome/win64-158.0.8127.88/chrome-win64/chrome.exe',
  ext: args.ext || EXT_DIR,
  host: args.host || '127.0.0.1',
  port: Number(args.port || 38990),
  token: args.token || '',
  serverDb: args['server-db'] || 'D:/hibiki-tmp/english-video/server/home/data/support/fushi.db',
  out: args.out || 'D:/hibiki-tmp/english-video/clips/uv-en-youtube.mp4',
  video: args.video || 'ZSch_NgZpQs',
  start: Number(args.start || 182.8), // 起播点（秒）：3:03.36 那句「How do you not die?」之前留半秒余量（暂停会过冲 0.1–0.5s）
  pauseAt: Number(args['pause-at'] || 186.3), // 播到这里暂停（目标句 3:05.28–3:09.60 内）
  word: args.word || 'came', // 要指的词（字幕行里第一次出现的位置）
  holdSec: Number(args.hold || 4.0), // 弹窗出现后停留
  width: Number(args.width || 1920),
  height: Number(args.height || 1080),
  fps: 30,
  debugPort: Number(args['debug-port'] || 9339),
  noAudio: args['no-audio'] === true,
  mine: args.mine === true, // 查到后点第一个词条的「+」制卡（后端是 Fushi app 时卡落 app 的制卡目标，如 Fushi 复习）
  mineHoldSec: Number(args['mine-hold'] || 3.0), // 点「+」后停留
  // YouTube 的「+」是入队（要服务端裁原声，见 bridge-shim.js 的 clip.mode === 'queue'）：
  // --generate 再录一段工具栏面板里点「开始生成」、等队列生成完（片段写到 --generate-out）。
  generate: args.generate === true,
  generateOut: args['generate-out'] || '',
  keep: args.keep === true,
  dark: args.light !== true,
};
CFG.work = args.work || path.join(path.dirname(CFG.out), '.work-' + path.basename(CFG.out, '.mp4'));

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const log = (...a) => console.log(new Date().toISOString().slice(11, 23), ...a);

function readToken() {
  if (CFG.token) return CFG.token;
  // node:sqlite 是 Node 22.13+ 内置；只读打开，serve 在跑也安全。
  return import('node:sqlite').then(({ DatabaseSync }) => {
    const db = new DatabaseSync(CFG.serverDb, { readOnly: true });
    const row = db.prepare("select value from preferences where key = 'sync_server_password'").get();
    db.close();
    if (!row || !row.value) throw new Error('server db has no sync_server_password: ' + CFG.serverDb);
    return String(row.value);
  });
}

// ---- 极简 CDP 客户端（flatten session）----
class Cdp {
  constructor(wsUrl) {
    this.ws = new WebSocket(wsUrl);
    this.id = 0;
    this.pending = new Map();
    this.handlers = new Map(); // `${sessionId}|${method}` -> [fn]
    this.ready = new Promise((res, rej) => { this.ws.onopen = res; this.ws.onerror = rej; });
    this.ws.onmessage = (e) => {
      const m = JSON.parse(e.data);
      if (m.id !== undefined) {
        const p = this.pending.get(m.id);
        if (!p) return;
        this.pending.delete(m.id);
        if (m.error) p.rej(new Error(p.method + ': ' + JSON.stringify(m.error)));
        else p.res(m.result);
        return;
      }
      const list = this.handlers.get((m.sessionId || '') + '|' + m.method);
      if (list) for (const fn of list) fn(m.params);
    };
  }
  send(method, params = {}, sessionId) {
    const id = ++this.id;
    const msg = { id, method, params };
    if (sessionId) msg.sessionId = sessionId;
    return new Promise((res, rej) => {
      this.pending.set(id, { res, rej, method });
      this.ws.send(JSON.stringify(msg));
    });
  }
  on(method, fn, sessionId) {
    const k = (sessionId || '') + '|' + method;
    if (!this.handlers.has(k)) this.handlers.set(k, []);
    this.handlers.get(k).push(fn);
  }
  session(sessionId) {
    return {
      send: (method, params) => this.send(method, params, sessionId),
      on: (method, fn) => this.on(method, fn, sessionId),
      eval: async (expression, opts = {}) => {
        const r = await this.send('Runtime.evaluate', {
          expression, awaitPromise: true, returnByValue: true, userGesture: true, ...opts,
        }, sessionId);
        if (r.exceptionDetails) throw new Error('eval: ' + JSON.stringify(r.exceptionDetails).slice(0, 600));
        return r.result.value;
      },
    };
  }
}

async function waitFor(fn, timeoutMs, label) {
  const t0 = Date.now();
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() - t0 > timeoutMs) throw new Error('timeout: ' + label);
    await sleep(250);
  }
}

// 广告与追踪请求：拦掉后片头 / 插播广告不出现（YouTube 的广告走这些域与路径）。
const BLOCKED_URLS = [
  '*doubleclick.net*', '*googlesyndication.com*', '*googleadservices.com*',
  '*youtube.com/pagead/*', '*youtube.com/api/stats/ads*', '*youtube.com/ptracking*',
  '*youtube.com/get_midroll_info*', '*google.com/pagead*', '*youtube.com/youtubei/v1/log_event*',
];

async function main() {
  fs.mkdirSync(CFG.work, { recursive: true });
  const framesDir = path.join(CFG.work, 'frames');
  fs.rmSync(framesDir, { recursive: true, force: true });
  fs.mkdirSync(framesDir, { recursive: true });
  const token = await readToken();

  // 0. 后端可达
  const st = await fetch(`http://${CFG.host}:${CFG.port}/api/extension/status`, {
    method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: 'Basic ' + btoa('fushi:' + token) }, body: '{}',
  });
  if (!st.ok) throw new Error('backend /api/extension/status -> ' + st.status);
  log('backend ok', await st.text());

  // 1. 起 headless Chrome（全新 profile）
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'fushi-yt-rec-'));
  const chrome = spawn(CFG.chrome, [
    '--headless=new', '--do-not-de-elevate', '--disable-features=MacAppCodeSignClone', `--remote-debugging-port=${CFG.debugPort}`, `--user-data-dir=${profile}`,
    `--load-extension=${CFG.ext}`, `--disable-extensions-except=${CFG.ext}`,
    `--window-size=${CFG.width},${CFG.height}`, '--lang=zh-CN', '--accept-lang=zh-CN,zh,en',
    '--autoplay-policy=no-user-gesture-required', '--hide-scrollbars', '--mute-audio',
    '--no-first-run', '--no-default-browser-check', 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });
  chrome.stderr.on('data', () => {});
  let cdp;
  try {
    const ver = await waitFor(async () => {
      try { return await (await fetch(`http://127.0.0.1:${CFG.debugPort}/json/version`)).json(); } catch { return null; }
    }, 20000, 'chrome devtools');
    cdp = new Cdp(ver.webSocketDebuggerUrl);
    await cdp.ready;
    log('chrome', ver.Browser);

    // 2. 找本扩展的 SW，写连接配置
    // headless 下可能挂着组件扩展或同扩展的两份 SW：按 manifest 名挑能用 chrome.storage 的那份。
    const tried = new Set();
    const swS = await waitFor(async () => {
      const { targetInfos } = await cdp.send('Target.getTargets');
      for (const t of targetInfos) {
        if (t.type !== 'service_worker' || !t.url.startsWith('chrome-extension://') || !t.url.endsWith('/background.js')) continue;
        if (tried.has(t.targetId)) continue;
        tried.add(t.targetId);
        const { sessionId } = await cdp.send('Target.attachToTarget', { targetId: t.targetId, flatten: true });
        const s = cdp.session(sessionId);
        const ok = await s.eval(`!!(self.chrome && chrome.storage && chrome.storage.local && chrome.runtime.getManifest().name === 'Fushi Reader Bridge')`).catch(() => false);
        if (ok) return s;
        tried.delete(t.targetId); // 可能还没初始化完，下轮再试
      }
      return null;
    }, 30000, 'extension service worker');
    await swS.eval(`chrome.storage.local.set(${JSON.stringify({ host: CFG.host, port: CFG.port, token, netflixSubtitlePanel: true, subtitleOverlayEnabled: true, subtitleReplaceNative: true })}).then(() => 'ok')`);
    log('extension configured');

    // 3. 开 YouTube 页
    const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId: pSid } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
    const page = cdp.session(pSid);
    await page.send('Page.enable');
    await page.send('Runtime.enable');
    await page.send('Network.enable');
    if (args.probe) {
      const reqs = new Map();
      page.on('Network.requestWillBeSent', (p) => { if (/timedtext|caption/.test(p.request.url)) { reqs.set(p.requestId, p.request.url); log('REQ', p.request.url.slice(0, 160)); } });
      page.on('Network.responseReceived', (p) => { if (reqs.has(p.requestId)) log('RESP', p.response.status, p.response.headers['content-length'] || ''); });
      page.on('Network.loadingFailed', (p) => { if (reqs.has(p.requestId)) log('FAIL', p.errorText, p.blockedReason || ''); });
    }
    if (!args["no-block"]) await page.send("Network.setBlockedURLs", { urls: BLOCKED_URLS });
    await page.send('Emulation.setDeviceMetricsOverride', { width: CFG.width, height: CFG.height, deviceScaleFactor: 1, mobile: false });
    if (CFG.dark) await page.send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });
    // 未登录的偏好 cookie：f6=400 深色主题；wide=1 影院模式（视频占满宽度）。
    // gl=US：地区按 cookie 固定，不随代理出口变（出口在别的地区时 logo 会带地区代码、推荐栏换成当地内容）。
    // hl=en：YouTube 按界面语言定音轨的「默认字幕轨」，扩展的 Fushi 字幕先取默认轨；界面是中文、视频又有
    // 人工中文字幕时，覆盖层出的是中文译文，没有英文词可查。
    for (const [name, value] of [['PREF', (CFG.dark ? 'f6=400&' : '') + 'hl=en&gl=US'], ['wide', '1']]) {
      await page.send('Network.setCookie', { name, value, domain: '.youtube.com', path: '/', secure: true });
    }
    await page.send('Page.navigate', { url: `https://www.youtube.com/watch?v=${CFG.video}&t=${Math.floor(CFG.start) - 1}s` });
    await waitFor(() => page.eval(`!!(document.querySelector('#movie_player') && document.querySelector('video') && document.querySelector('#movie_player').getPlayerState)`), 45000, 'youtube player');
    log('player present');
    // 画面只留播放器、标题和频道：推荐栏 / 评论 / 商品架是 YouTube 按账号与地区推送的第三方内容，
    // 录进成片不可控（曾录进时政缩略图）；logo 上的地区代码同理。
    await page.eval(`(() => { const s = document.createElement('style'); s.textContent = '#secondary, #related, ytd-watch-next-secondary-results-renderer, #comments, ytd-merch-shelf-renderer, ytd-topbar-logo-renderer #country-code, #country-code { display: none !important; }'; document.documentElement.appendChild(s); return true; })()`);
    await preparePlayer(page);
    if (args.probe) {
      const stat = `(() => { const p = document.querySelector('#movie_player'); const v = document.querySelector('video'); return JSON.stringify({ s: p.getPlayerState(), t: +v.currentTime.toFixed(2), rs: v.readyState, paused: v.paused, ad: p.classList.contains('ad-showing'), src: !!v.src }); })()`;
      for (let i = 0; i < 6; i++) { log('pre', await page.eval(stat)); await sleep(500); }
      await page.eval(`document.querySelector('#movie_player').seekTo(${CFG.pauseAt} - 2, true)`);
      await page.eval(`document.querySelector('#movie_player').playVideo()`);
      for (let i = 0; i < 24; i++) {
        const s = JSON.parse(await page.eval(stat)); log('post', JSON.stringify(s));
        if (s.t >= CFG.pauseAt) { await page.eval(`document.querySelector('#movie_player').pauseVideo()`); break; }
        await sleep(500);
      }
      await sleep(1500);
      fs.writeFileSync(path.join(CFG.work, 'probe-dom.txt'), await page.eval(`(() => { const out = []; for (const el of document.querySelectorAll('.ytp-caption-window-container, .ytp-caption-window-container *, .caption-window, [class*=fushi], [id*=fushi]')) { const r = el.getBoundingClientRect(); out.push(el.tagName + '#' + el.id + '.' + String(el.className).slice(0,80) + ' ' + JSON.stringify([r.x|0,r.y|0,r.width|0,r.height|0]) + ' ' + (el.innerText||'').slice(0,100).replace(/\\n/g,' / ')); } return out.join('\\n'); })()`));
      const shot = await page.send('Page.captureScreenshot', { format: 'png' });
      fs.writeFileSync(path.join(CFG.work, 'probe.png'), Buffer.from(shot.data, 'base64'));
      log('probe state', JSON.stringify(await page.eval(`(() => { const p = document.querySelector('#movie_player'); const v = document.querySelector('video'); return { state: p.getPlayerState(), t: v.currentTime, ad: p.classList.contains('ad-showing'), title: document.title, err: (document.querySelector('.ytp-error')||{}).innerText || '' }; })()`)));
      return;
    }
    await record(page, cdp, framesDir);
    if (CFG.generate) await recordGenerate(cdp, swS);
  } finally {
    try { if (cdp) await cdp.send('Browser.close'); } catch {}
    await sleep(800);
    try { chrome.kill(); } catch {}
    try { fs.rmSync(profile, { recursive: true, force: true }); } catch {}
  }
}

// 开人工英文字幕（不要 asr 自动字幕），关自动播放下一条，等元数据就绪。
async function preparePlayer(page) {
  const info = await waitFor(() => page.eval(`(() => {
    const p = document.querySelector('#movie_player');
    if (!p || typeof p.getOption !== 'function') return null;
    try { p.loadModule('captions'); } catch (_) {}
    const list = p.getOption('captions', 'tracklist') || [];
    const manual = list.find((t) => /^en/.test(t.languageCode) && t.kind !== 'asr');
    if (!manual) return list.length ? { error: 'no manual en track', list: list.map((t) => t.languageCode + ':' + (t.kind || '')) } : null;
    p.setOption('captions', 'track', manual);
    try { p.setOption('captions', 'fontSize', 1); } catch (_) {}
    return { track: manual.languageCode + ':' + (manual.kind || 'manual') + ' ' + (manual.displayName || '') };
  })()`), 30000, 'caption tracklist');
  if (info.error) throw new Error(info.error + ' ' + JSON.stringify(info.list));
  // setOption 只选轨，不一定把 CC 打开：按播放器自己的字幕按钮的状态补一次 toggle。
  const cc = await waitFor(() => page.eval(`(() => {
    const b = document.querySelector('.ytp-subtitles-button');
    if (!b) return null;
    if (b.getAttribute('aria-pressed') !== 'true') b.click();
    return b.getAttribute('aria-pressed') || 'unknown';
  })()`), 15000, 'subtitles button');
  log('captions', info.track, 'cc pressed=' + cc);
}

const PLAYER = `document.querySelector('#movie_player')`;
const VIDEO = `document.querySelector('video')`;

// 假指针 + 「Shift」键帽提示：headless 不画系统光标。放进 top layer（popover），压在扩展弹窗之上；
// pointer-events:none 让 elementFromPoint / caretRangeFromPoint 穿透到底下的字幕。
const CURSOR_JS = `(() => {
  if (document.getElementById('rec-cursor')) return true;
  const el = document.createElement('div');
  el.id = 'rec-cursor';
  el.setAttribute('popover', 'manual');
  el.style.cssText = 'position:fixed;inset:auto;left:0;top:0;margin:0;padding:0;border:0;background:transparent;overflow:visible;pointer-events:none;width:1px;height:1px;transform:translate(-100px,-100px);';
  // YouTube 开了 Trusted Types，不能用 innerHTML：逐个建节点。
  const NS = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(NS, 'svg');
  for (const [k, v] of [['width', '34'], ['height', '34'], ['viewBox', '0 0 24 24'], ['style', 'position:absolute;left:-3px;top:-2px;filter:drop-shadow(0 2px 3px rgba(0,0,0,.45))']]) svg.setAttribute(k, v);
  const pth = document.createElementNS(NS, 'path');
  for (const [k, v] of [['d', 'M4 2.5 L4 19.5 L8.6 15.3 L11.6 21.8 L14.6 20.4 L11.7 14.1 L17.8 14.1 Z'], ['fill', '#fff'], ['stroke', '#111'], ['stroke-width', '1.4'], ['stroke-linejoin', 'round']]) pth.setAttribute(k, v);
  svg.appendChild(pth);
  const key = document.createElement('div');
  key.id = 'rec-key';
  key.textContent = 'Shift';
  key.style.cssText = 'position:absolute;left:30px;top:30px;opacity:0;transition:opacity .15s;font:600 20px/1 system-ui,Segoe UI,sans-serif;color:#111;background:#fff;border-radius:8px;padding:7px 12px;box-shadow:0 3px 0 #9aa0a6,0 4px 10px rgba(0,0,0,.35);white-space:nowrap';
  el.appendChild(svg);
  el.appendChild(key);
  document.documentElement.appendChild(el);
  el.showPopover();
  window.__recCursor = (x, y, key) => {
    el.style.transform = 'translate(' + x + 'px,' + y + 'px)';
    document.getElementById('rec-key').style.opacity = key ? '1' : '0';
    // 扩展弹窗出来后可能也进 top layer：重新 show 一次把指针提回最上层。
    try { el.hidePopover(); el.showPopover(); } catch (_) {}
  };
  return true;
})()`;

// 字幕覆盖层里目标词的屏幕矩形（第一次出现，整词匹配）。
const wordRectJs = (word) => `(() => {
  const root = document.querySelector('#fushi-subtitle-overlay .fushi-subtitle-overlay-text');
  if (!root) return null;
  const re = new RegExp('\\\\b' + ${JSON.stringify(word)} + '\\\\b');
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    const m = re.exec(n.data);
    if (!m) continue;
    const r = document.createRange();
    r.setStart(n, m.index); r.setEnd(n, m.index + m[0].length);
    const b = r.getBoundingClientRect();
    return { x: b.x, y: b.y, w: b.width, h: b.height, text: root.innerText };
  }
  return null;
})()`;

// 弹窗是否已出词条：#fushi-popup-host 的 shadow 里（或其中的 iframe 已加载）有可见内容。
const POPUP_JS = `(() => {
  const host = document.getElementById('fushi-popup-host');
  if (!host) return null;
  const r = host.getBoundingClientRect();
  const cs = getComputedStyle(host);
  if (cs.display === 'none' || cs.visibility === 'hidden' || r.width < 50 || r.height < 50) return null;
  const sr = host.shadowRoot;
  const ent = sr && sr.querySelector('#entries-container');
  const txt = ent ? (ent.innerText || '').replace(/\\s+/g, ' ').trim() : '';
  if (!txt) return null; // 外壳先出、词条还没渲染
  return { x: r.x | 0, y: r.y | 0, w: r.width | 0, h: r.height | 0, text: txt.slice(0, 400) };
})()`;

// 弹窗第一个词条的「+」（制卡按钮）在页面视口里的中心；没有就 null。
const MINE_BUTTON_JS = `(() => {
  const host = document.getElementById('fushi-popup-host');
  const sr = host && host.shadowRoot;
  const b = sr && sr.querySelector('.entry .mine-button');
  if (!b) return null;
  const r = b.getBoundingClientRect();
  if (r.width < 4 || r.height < 4) return null;
  return { x: r.x + r.width / 2, y: r.y + r.height / 2, cls: b.className };
})()`;

// 指针滑到「+」并真点一下（CDP 鼠标事件，与用户点击同一路径），等按钮状态变化 / 提示出现。
async function mineFirstEntry(page, from) {
  const btn = await waitFor(() => page.eval(MINE_BUTTON_JS), 5000, 'mine button');
  const target = { x: Math.round(btn.x), y: Math.round(btn.y) };
  const steps = 28;
  for (let i = 1; i <= steps; i++) {
    const k = i / steps;
    const e = k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2;
    const x = Math.round(from.x + (target.x - from.x) * e);
    const y = Math.round(from.y + (target.y - from.y) * e);
    await page.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, buttons: 0 });
    await page.eval(`window.__recCursor(${x}, ${y}, false)`);
    await sleep(25);
  }
  await sleep(300);
  await page.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: target.x, y: target.y, button: 'left', buttons: 1, clickCount: 1 });
  await sleep(90);
  await page.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: target.x, y: target.y, button: 'left', buttons: 0, clickCount: 1 });
  log('mine clicked at', target.x, target.y, 'button class', btn.cls);
  // 制卡结果：按钮 class 变化或页面提示条出现（文案只记日志，不判定）。
  const TOAST_JS = `(() => { const t = document.getElementById('fushi-toast'); return !!(t && t.textContent.trim() && getComputedStyle(t).display !== 'none'); })()`;
  await waitFor(async () => {
    const now = await page.eval(MINE_BUTTON_JS);
    if (now && now.cls !== btn.cls) return true;
    return (await page.eval(TOAST_JS)) || null;
  }, 15000, 'mine outcome').catch((e) => log('warn:', e.message));
  const toast = await page.eval(`(() => { const t = document.getElementById('fushi-toast'); return t ? t.textContent : ''; })()`);
  const after = await page.eval(MINE_BUTTON_JS);
  log('mine outcome: toast', JSON.stringify(toast), 'button class', after && after.cls);
  return target;
}

async function record(page, cdp, framesDir) {
  // 1. 停在起播点、缓冲好再开录。
  // headless 里暂停状态下 seekTo 远处会一直卡在缓冲（state 3 / readyState 1），所以不 seek：
  // 页面 URL 带 &t= 从起播点前一秒开播，播到起播点就暂停。
  // 在页面里紧盯 currentTime，越过起播点立刻暂停（CDP 往返轮询会多播几百毫秒）。
  await page.eval(`new Promise((res, rej) => { const v = ${VIDEO}, p = ${PLAYER}, t0 = Date.now(); (function tick() { if (p.getPlayerState() === 1 && v.readyState >= 3 && v.currentTime >= ${CFG.start}) { p.pauseVideo(); res(true); } else if (Date.now() - t0 > 30000) rej(new Error('playing at start: timeout')); else setTimeout(tick, 10); })(); })`);
  await page.eval(`${PLAYER}.pauseVideo()`);
  // 扩展的整轨字幕要等 youtube-bridge 取回来：覆盖层出字之前不开录。
  await waitFor(() => page.eval(`(() => { const t = document.querySelector('#fushi-subtitle-overlay .fushi-subtitle-overlay-text'); return !!(t && t.textContent.trim() && t.getBoundingClientRect().height > 0); })()`), 20000, 'Fushi subtitle overlay text');
  // 扩展加载期的提示条（#fushi-toast）消失后再开录，别让它挂在片头。headless 下常见的一条是
  // 「字幕轨 英语 加载失败」——字幕其实已由另一路取到，见回报；这里只记录文案。
  const toastText = await page.eval(`(() => { const t = document.getElementById('fushi-toast'); return t ? t.textContent : ''; })()`);
  if (toastText) log('extension toast:', JSON.stringify(toastText));
  await waitFor(() => page.eval(`(() => { const t = document.getElementById('fushi-toast'); if (!t) return true; const cs = getComputedStyle(t); return cs.display === 'none' || cs.visibility === 'hidden' || Number(cs.opacity) < 0.02; })()`), 15000, 'extension toast to fade').catch((e) => log('warn:', e.message));
  await page.eval(CURSOR_JS);
  // 指针先放在画面右侧外缘（离开播放器，免得控制栏常驻）。
  let cur = { x: CFG.width - 60, y: CFG.height * 0.52 };
  await page.eval(`window.__recCursor(${cur.x}, ${cur.y}, false)`);
  await sleep(600);

  // 2. 开 screencast，收帧（按 Chrome 给的帧时间戳记时长）。
  const frames = [];
  page.on('Page.screencastFrame', (p) => {
    const file = path.join(framesDir, String(frames.length).padStart(5, '0') + '.jpg');
    fs.writeFileSync(file, Buffer.from(p.data, 'base64'));
    frames.push({ file, ts: p.metadata.timestamp });
    page.send('Page.screencastFrameAck', { sessionId: p.sessionId }).catch(() => {});
  });
  await page.send('Page.startScreencast', { format: 'jpeg', quality: 92, maxWidth: CFG.width, maxHeight: CFG.height, everyNthFrame: 1 });
  await sleep(700);
  const marks = {};
  const wallNow = () => Date.now() / 1000;

  // 3. 起播，播到 pauseAt 暂停。
  marks.playWall = wallNow();
  marks.playVideo = await page.eval(`${VIDEO}.currentTime`);
  await page.eval(`${PLAYER}.playVideo()`);
  for (;;) {
    const t = await page.eval(`${VIDEO}.currentTime`);
    if (t >= CFG.pauseAt) break;
    if (await page.eval(`${PLAYER}.classList.contains('ad-showing')`)) throw new Error('ad is showing; rerun (ad URLs are blocked but one slipped through)');
    await sleep(t > CFG.pauseAt - 0.5 ? 15 : 120);
  }
  await page.eval(`${PLAYER}.pauseVideo()`);
  marks.pauseWall = wallNow();
  marks.pauseVideo = await page.eval(`${VIDEO}.currentTime`);
  log('paused at', marks.pauseVideo.toFixed(2));
  await sleep(500);

  // 4. 指针滑到目标词，按下 Shift 查词。
  let wr;
  try {
    wr = await waitFor(() => page.eval(wordRectJs(CFG.word)), 12000, 'word rect');
  } catch (e) {
    // 找不到目标词：把此刻覆盖层的字幕和整页截图留下来，便于判断是没加载出字幕还是时间点不对。
    log('overlay text at failure:', JSON.stringify(await page.eval(`(() => { const o = document.querySelector('#fushi-subtitle-overlay'); return o ? (o.innerText || '(empty)') : '(no overlay)'; })()`)));
    const shot = await page.send('Page.captureScreenshot', { format: 'png' });
    fs.writeFileSync(path.join(CFG.work, 'word-fail.png'), Buffer.from(shot.data, 'base64'));
    throw e;
  }
  log('subtitle:', JSON.stringify(wr.text), 'word box', Math.round(wr.x), Math.round(wr.y), Math.round(wr.w), Math.round(wr.h));
  const target = { x: Math.round(wr.x + wr.w * 0.45), y: Math.round(wr.y + wr.h * 0.55) };
  const steps = 36;
  const from = { ...cur };
  for (let i = 1; i <= steps; i++) {
    const k = i / steps;
    const e = k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2; // easeInOutCubic
    const x = Math.round(from.x + (target.x - from.x) * e);
    const y = Math.round(from.y + (target.y - from.y) * e - Math.sin(Math.PI * k) * 40);
    await page.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, buttons: 0 });
    await page.eval(`window.__recCursor(${x}, ${y}, false)`);
    await sleep(25);
  }
  cur = target;
  await sleep(350);
  marks.shiftWall = wallNow();
  await page.eval(`window.__recCursor(${cur.x}, ${cur.y}, true)`);
  await page.send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Shift', code: 'ShiftLeft', windowsVirtualKeyCode: 16, modifiers: 8 });
  // 再带 Shift 微动一下：keydown 入口与 mousemove 入口都覆盖到。
  await page.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: cur.x + 5, y: cur.y, modifiers: 8, buttons: 0 });
  await page.eval(`window.__recCursor(${cur.x + 5}, ${cur.y}, true)`);
  const popup = await waitFor(() => page.eval(POPUP_JS), 10000, 'lookup popup');
  marks.popupWall = wallNow();
  log('popup', JSON.stringify(popup).slice(0, 500));
  await sleep(1100); // 键帽多留一会儿，让观众看清是按住 Shift 查的
  await page.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Shift', code: 'ShiftLeft', windowsVirtualKeyCode: 16, modifiers: 0 });
  await page.eval(`window.__recCursor(${cur.x + 5}, ${cur.y}, false)`);
  await page.eval(`window.__recCursor(${cur.x + 5}, ${cur.y}, false)`);
  if (CFG.mine) {
    await sleep(1600);
    cur = await mineFirstEntry(page, { x: cur.x + 5, y: cur.y });
    marks.mineWall = wallNow();
    await sleep(CFG.mineHoldSec * 1000);
  } else {
    await sleep(CFG.holdSec * 1000);
  }
  // 结尾再截一张原尺寸 PNG 当证据 / 封面。
  const still = await page.send('Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync(path.join(CFG.work, 'popup.png'), Buffer.from(still.data, 'base64'));
  await sleep(300);
  await page.send('Page.stopScreencast');
  marks.endWall = wallNow();
  await sleep(300);
  log('frames', frames.length, 'span', (frames.at(-1).ts - frames[0].ts).toFixed(2) + 's');
  // 播放段的实收帧率与播放速率：机器忙时 screencast 掉帧、视频也播不满速，画面会顿。低了就重录。
  const playFrames = frames.filter((f) => f.ts >= marks.playWall + 0.3 && f.ts <= marks.pauseWall).length;
  marks.playFps = playFrames / Math.max(0.1, marks.pauseWall - marks.playWall - 0.3);
  marks.playRate = (marks.pauseVideo - marks.playVideo) / (marks.pauseWall - marks.playWall);
  log(`playback: ${marks.playFps.toFixed(1)} fps captured, rate ${marks.playRate.toFixed(2)}x`
    + (marks.playFps < 24 || marks.playRate < 0.9 ? '  <-- 机器太忙，建议重录' : ''));
  fs.writeFileSync(path.join(CFG.work, 'marks.json'), JSON.stringify({ marks, popup, word: CFG.word, subtitle: wr.text }, null, 2));
  await encode(frames, marks);
  if (!CFG.keep) fs.rmSync(framesDir, { recursive: true, force: true });
}

// 工具栏面板（vendor/action-popup.html）：真用户是在 YouTube 页上点扩展图标打开的，面板用
// chrome.tabs.query({active, currentWindow}) 认「当前页」。headless 没有工具栏，这里把面板开成
// 独立页、把它的 tabs.query 指回 YouTube 那个标签，其余（点按钮 → SW 跑队列 → 服务端裁剪制卡）
// 全走真实路径。中间等待生成的那段不收帧（成片只要「点下 → 生成中」和「生成完」两头）。
async function recordGenerate(cdp, swS) {
  const extId = new URL(await swS.eval('location.href')).host;
  const yt = await swS.eval(`chrome.tabs.query({ url: '*://www.youtube.com/*' }).then((t) => t[0] ? { id: t[0].id, url: t[0].url, windowId: t[0].windowId } : null)`);
  if (!yt) throw new Error('generate: no youtube tab');
  const W = 420, H = 640, SCALE = 2;
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  const pop = cdp.session(sessionId);
  await pop.send('Page.enable');
  await pop.send('Runtime.enable');
  await pop.send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: SCALE, mobile: false });
  if (CFG.dark) await pop.send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });
  await pop.send('Page.addScriptToEvaluateOnNewDocument', { source: `(() => {
    const tab = ${JSON.stringify({ ...yt, active: true })};
    const q = chrome.tabs.query.bind(chrome.tabs);
    chrome.tabs.query = function (info, cb) {
      if (info && info.active) { if (cb) { cb([tab]); return undefined; } return Promise.resolve([tab]); }
      return q(info, cb);
    };
  })()` });
  pop.on('Runtime.exceptionThrown', (p) => log('popup exception', JSON.stringify(p.exceptionDetails).slice(0, 600)));
  await pop.send('Page.navigate', { url: `chrome-extension://${extId}/vendor/action-popup.html` });
  const GEN = `(() => { const b = document.getElementById('hp-gen'); if (!b) return null; const r = b.getBoundingClientRect(); if (r.width < 4 || b.disabled) return null; return { x: r.x + r.width / 2, y: r.y + r.height / 2, label: (b.innerText || '').trim() }; })()`;
  const btn = await waitFor(() => pop.eval(GEN), 15000, 'generate button');
  log('generate button', JSON.stringify(btn));
  await pop.eval(CURSOR_JS);
  let cur = { x: W - 40, y: H - 60 };
  await pop.eval(`window.__recCursor(${cur.x}, ${cur.y}, false)`);
  await sleep(500);

  const dir = path.join(CFG.work, 'gen-frames');
  fs.rmSync(dir, { recursive: true, force: true });
  fs.mkdirSync(dir, { recursive: true });
  const frames = [];
  let capturing = true;
  let gap = 0; // 不收帧那段的时长，从之后的时间戳里扣掉
  pop.on('Page.screencastFrame', (f) => {
    pop.send('Page.screencastFrameAck', { sessionId: f.sessionId }).catch(() => {});
    if (!capturing) return;
    const file = path.join(dir, String(frames.length).padStart(5, '0') + '.jpg');
    fs.writeFileSync(file, Buffer.from(f.data, 'base64'));
    frames.push({ file, ts: f.metadata.timestamp - gap });
  });
  await pop.send('Page.startScreencast', { format: 'jpeg', quality: 92, maxWidth: W * SCALE, maxHeight: H * SCALE, everyNthFrame: 1 });
  await sleep(1200);
  const target = { x: Math.round(btn.x), y: Math.round(btn.y) };
  for (let i = 1; i <= 26; i++) {
    const k = i / 26;
    const e = k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2;
    const x = Math.round(cur.x + (target.x - cur.x) * e);
    const y = Math.round(cur.y + (target.y - cur.y) * e);
    await pop.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, buttons: 0 });
    await pop.eval(`window.__recCursor(${x}, ${y}, false)`);
    await sleep(25);
  }
  await sleep(300);
  await pop.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: target.x, y: target.y, button: 'left', buttons: 1, clickCount: 1 });
  await sleep(90);
  await pop.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: target.x, y: target.y, button: 'left', buttons: 0, clickCount: 1 });
  log('generate clicked');
  // 指针挪开，别挡按钮上的「生成中 x/y」。
  for (let i = 1; i <= 14; i++) {
    const x = Math.round(target.x + 90 * i / 14);
    const y = Math.round(target.y + 70 * i / 14);
    await pop.eval(`window.__recCursor(${x}, ${y}, false)`);
    await sleep(25);
  }
  await sleep(2200);
  const pauseWall = Date.now() / 1000;
  capturing = false;
  // 队列清空（成功项被移除）或只剩失败项 → 生成结束。
  const left = await waitFor(() => swS.eval(`chrome.storage.local.get(['fushiQueue']).then((g) => { const q = Array.isArray(g.fushiQueue) ? g.fushiQueue : []; const live = q.filter((it) => !(it && (it.failed || it.permanentFailure || it.lastError))); return live.length === 0 ? { left: q.length, items: q.map((it) => it && (it.lastError || it.failed || 'pending')) } : null; })`), 240000, 'youtube batch to finish');
  log('generate finished', JSON.stringify(left));
  gap = Date.now() / 1000 - pauseWall;
  capturing = true;
  // screencast 只在画面变化时出帧：生成在不收帧那段里结束、之后面板静止，就收不到「生成完」
  // 的画面。主动截一张接在这里。
  const done = await pop.send('Page.captureScreenshot', { format: 'jpeg', quality: 92 });
  const doneFile = path.join(dir, String(frames.length).padStart(5, '0') + '.jpg');
  fs.writeFileSync(doneFile, Buffer.from(done.data, 'base64'));
  frames.push({ file: doneFile, ts: Date.now() / 1000 - gap });
  await sleep(2800);
  await pop.send('Page.stopScreencast');
  const endWall = Date.now() / 1000 - gap;
  const still = await pop.send('Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync(path.join(CFG.work, 'generate.png'), Buffer.from(still.data, 'base64'));
  if (left.left > 0) throw new Error('generate: queue items failed ' + JSON.stringify(left.items));

  let list = 'ffconcat version 1.0\n';
  for (let i = 0; i < frames.length; i++) {
    const dur = (i + 1 < frames.length ? frames[i + 1].ts : endWall) - frames[i].ts;
    list += `file '${frames[i].file.replace(/\\/g, '/')}'\nduration ${Math.max(dur, 0.001).toFixed(4)}\n`;
  }
  list += `file '${frames.at(-1).file.replace(/\\/g, '/')}'\n`;
  const listFile = path.join(CFG.work, 'gen.ffconcat');
  fs.writeFileSync(listFile, list);
  const out = CFG.generateOut || CFG.out.replace(/\.mp4$/, '-generate.mp4');
  run('ffmpeg', ['-y', '-v', 'error', '-f', 'concat', '-safe', '0', '-i', listFile,
    '-f', 'lavfi', '-i', 'anullsrc=r=48000:cl=stereo',
    // 底下补一条与面板同色（#fefefe）的空白：成片字幕条压在底边，不挡连接行也不挡生成按钮。
    '-vf', `fps=${CFG.fps},scale=${W * SCALE}:${H * SCALE}:flags=lanczos,pad=iw:ih+${Math.round(H * SCALE * 0.16 / 2) * 2}:0:0:color=0xfefefe,format=yuv420p`,
    '-map', '0:v', '-map', '1:a', '-c:v', 'libx264', '-preset', 'slow', '-crf', '16', '-c:a', 'aac',
    '-t', (endWall - frames[0].ts).toFixed(3), out]);
  log('wrote', out, (endWall - frames[0].ts).toFixed(2) + 's');
}

function run(cmd, argv) {
  const r = spawnSync(cmd, argv, { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
  if (r.status !== 0) throw new Error(`${cmd} failed (${r.status}): ${(r.stderr || '').slice(-1500)}`);
  return r.stdout;
}

async function encode(frames, marks) {
  // 帧时间戳（Chrome 的 wall clock 秒）→ ffconcat 每帧时长，再按 30fps 重采样成 CFR。
  const t0 = frames[0].ts;
  const end = Math.max(frames.at(-1).ts + 1 / CFG.fps, marks.endWall);
  let list = 'ffconcat version 1.0\n';
  for (let i = 0; i < frames.length; i++) {
    const dur = (i + 1 < frames.length ? frames[i + 1].ts : end) - frames[i].ts;
    list += `file '${frames[i].file.replace(/\\/g, '/')}'\nduration ${Math.max(dur, 0.001).toFixed(4)}\n`;
  }
  list += `file '${frames.at(-1).file.replace(/\\/g, '/')}'\n`;
  const listFile = path.join(CFG.work, 'frames.ffconcat');
  fs.writeFileSync(listFile, list);
  const total = end - t0;
  const silentMp4 = path.join(CFG.work, 'video.mp4');
  run('ffmpeg', ['-y', '-v', 'error', '-f', 'concat', '-safe', '0', '-i', listFile,
    '-vf', `fps=${CFG.fps},scale=${CFG.width}:${CFG.height}:flags=lanczos,format=yuv420p`,
    '-c:v', 'libx264', '-preset', 'slow', '-crf', '16', '-t', total.toFixed(3), silentMp4]);
  fs.mkdirSync(path.dirname(CFG.out), { recursive: true });
  if (CFG.noAudio) { fs.copyFileSync(silentMp4, CFG.out); log('wrote', CFG.out, '(no audio)'); return; }

  // 原声：同一视频 playVideo..pauseVideo 那段音轨，放在录像里起播的时刻，暂停后静音（短淡出）。
  const a0 = marks.playVideo;
  const a1 = marks.pauseVideo;
  const audioSrc = path.join(CFG.work, `audio-${CFG.video}-${Math.floor(a0)}.m4a`);
  if (!fs.existsSync(audioSrc)) {
    run('yt-dlp', ['--no-update', '-q', '-f', 'bestaudio[ext=m4a]/bestaudio', '--download-sections', `*${Math.floor(a0) - 2}-${Math.ceil(a1) + 2}`,
      '--force-keyframes-at-cuts', '-x', '--audio-format', 'm4a', '-o', audioSrc.replace(/\.m4a$/, '.%(ext)s'),
      `https://www.youtube.com/watch?v=${CFG.video}`]);
  }
  const sectionStart = Math.floor(a0) - 2;
  // 尾对齐：暂停那一刻画面停在 pauseVideo，原声也在那一刻收住（起播的启动延迟不计入）。
  const delayMs = Math.max(0, Math.round((marks.pauseWall - (a1 - a0) - t0) * 1000));
  const len = a1 - a0;
  const fade = 0.15;
  const af = `atrim=start=${(a0 - sectionStart).toFixed(3)}:duration=${len.toFixed(3)},asetpts=PTS-STARTPTS,`
    + `afade=t=out:st=${Math.max(0, len - fade).toFixed(3)}:d=${fade},adelay=${delayMs}|${delayMs},apad,atrim=duration=${total.toFixed(3)}`;
  run('ffmpeg', ['-y', '-v', 'error', '-i', silentMp4, '-i', audioSrc, '-filter_complex', `[1:a]${af}[a]`,
    '-map', '0:v', '-map', '[a]', '-c:v', 'copy', '-c:a', 'aac', '-b:a', '192k', '-ar', '48000', '-shortest', CFG.out]);
  log('wrote', CFG.out, `${total.toFixed(2)}s`, `audio ${a0.toFixed(2)}–${a1.toFixed(2)} @ +${delayMs}ms`);
}

main().catch((e) => { console.error(e); process.exitCode = 1; });
