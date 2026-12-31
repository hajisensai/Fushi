// 垫掉 popup.js 里的 flutter_inappwebview.callHandler，转成扩展逻辑。
// 必须在 popup.js 之前加载（manifest content_scripts 顺序保证）。
// 界面文案统一走 i18n.js（fushiT）；测试壳没装 i18n 时退回键名。
function fushiShimT(key, params) {
  return (typeof window.fushiT === 'function') ? window.fushiT(key, params) : key;
}

// Fushi 复习（SRS）词状态：经 background.js 转发到 server /api/srs/term-status。
// app 的复习模块关着时服务端回 404（fushi_server 没有这个端点，回 404 / 405）→ 记住一段时间不再转发
// （每次查词不白跑一趟 HTTP）；
// 任何失败都 fail-soft 成 null（弹窗不显示复习标记），绝不阻断查词。
var FUSHI_SRS_DISABLED_BACKOFF_MS = 60000;
var fushiSrsDisabledUntil = 0;
async function fushiSrsTermStatus(arg) {
  if (Date.now() < fushiSrsDisabledUntil) return null;
  try {
    var a = arg || {};
    var resp = await chrome.runtime.sendMessage({
      type: 'srsTermStatus',
      expression: a.expression || '',
      reading: a.reading || '',
    });
    if (window.FUSHI_CONNECTION.endpointMissing(resp)) {
      fushiSrsDisabledUntil = Date.now() + FUSHI_SRS_DISABLED_BACKOFF_MS;
      return null;
    }
    var status = resp && resp.ok && resp.data ? resp.data.status : null;
    return status && typeof status === 'object' ? status : null;
  } catch (_) {
    return null;
  }
}
// 批量版（popup.js 一轮可见批次一次）：转发到 /api/srs/term-status-batch，回
// {statuses:[...]}。退避期（复习模块关）回等长全 null——不是「不支持」，popup.js 不必
// 退回逐条；老 app 没有批量端点（非 200 且非 404）或其它失败 → 回 null，popup.js 本批
// 退回逐条 srsTermStatus（老端点照旧可用）。
async function fushiSrsTermStatusBatch(arg) {
  var terms = arg && Array.isArray(arg.terms) ? arg.terms : null;
  if (!terms) return null;
  var empty = terms.map(function () { return null; });
  if (Date.now() < fushiSrsDisabledUntil) return { statuses: empty };
  try {
    var resp = await chrome.runtime.sendMessage({
      type: 'srsTermStatusBatch',
      terms: terms.map(function (t) {
        return { expression: (t && t.expression) || '', reading: (t && t.reading) || '' };
      }),
    });
    if (resp && resp.status === 404) {
      // 老 app 也会对未知路径回 404：交给逐条端点判断（真关着时它同样 404 并退避）。
      return null;
    }
    var statuses = resp && resp.ok && resp.data ? resp.data.statuses : null;
    if (!Array.isArray(statuses) || statuses.length !== terms.length) return null;
    return {
      statuses: statuses.map(function (s) { return s && typeof s === 'object' ? s : null; }),
    };
  } catch (_) {
    return null;
  }
}
// 反馈 8KlXeA-A0f：页面层弹窗（本 content script 所在的 realm）里 `new Audio(url)` 创建的
// <audio> 属于**页面文档**，加载受页面 CSP 的 media-src 约束。X（twitter）的 media-src 只放
// 自家 CDN + blob: / data:，sync server 的 http://127.0.0.1:…/api/lookup/audio/file 被拦 →
// 第一层查词完全无声；嵌套层是扩展自己的 iframe（扩展源，不吃页面 CSP）所以正常。播放
// 交给扩展自有上下文：popup.js 见到 __fushiWordAudioViaHost 就走 playWordAudioNative，这里
// 经 background 送进 offscreen 文档播（不受任何页面 CSP 影响）；offscreen 不可用 / 播放失败
// 回 false，popup.js 照旧回落页面内 <audio>（CSP 宽松的站点仍能出声）。
window.__fushiWordAudioViaHost = true;
// 词典脚本的 localStorage（拍板台 c3n-b6Qmjg，契约见 vendor/popup.js「词典脚本的 localStorage」）。
// app 里由 Dart 落盘；扩展没有那条桥，存在 chrome.storage.local 里，一本词典一个键，
// 值是 [[key, value], …]（不存成对象：条目的键可以是 __proto__）。
//   {op:'load', dictionary}                      → [[key, value], …]
//   {op:'apply', dictionary, clear, changes}     → true；超配额整批不写，回 false
// 配额与 popup.js DICT_STORAGE_MAX_* 同值（dict_script_storage_test.dart 守着）；名字带前缀：本文件与
// vendor/popup.js 在同一个 content script 全局作用域里，同名的 var / const 会让后加载的那份整个报错。
// 读改写按到达顺序串行。
var FUSHI_EXT_DICT_STORAGE_MAX_KEY_LENGTH = 256;
var FUSHI_EXT_DICT_STORAGE_MAX_ITEMS = 512;
var FUSHI_EXT_DICT_STORAGE_MAX_SIZE = 262144;
var fushiDictStorageTail = Promise.resolve();

async function fushiDictStorageRun(request) {
  var name = request && typeof request.dictionary === 'string' ? request.dictionary : '';
  if (!name) return null;
  var slot = 'fushiDictScriptStorage:' + name;
  var stored = (await chrome.storage.local.get(slot))[slot];
  var items = new Map();
  if (Array.isArray(stored)) {
    for (var i = 0; i < stored.length; i++) {
      var pair = stored[i];
      if (Array.isArray(pair) && typeof pair[0] === 'string' && typeof pair[1] === 'string') {
        items.set(pair[0], pair[1]);
      }
    }
  }
  if (request.op === 'load') return Array.from(items);
  if (request.op !== 'apply' || !Array.isArray(request.changes)) return null;
  if (request.clear === true) items.clear();
  for (var j = 0; j < request.changes.length; j++) {
    var change = request.changes[j];
    if (!Array.isArray(change) || typeof change[0] !== 'string') return false;
    if (change[1] === null) {
      items.delete(change[0]);
    } else if (typeof change[1] === 'string' && change[0].length <= FUSHI_EXT_DICT_STORAGE_MAX_KEY_LENGTH) {
      items.set(change[0], change[1]);
    } else {
      return false;
    }
  }
  var size = 0;
  items.forEach(function (value, key) { size += key.length + value.length; });
  if (items.size > FUSHI_EXT_DICT_STORAGE_MAX_ITEMS || size > FUSHI_EXT_DICT_STORAGE_MAX_SIZE) return false;
  if (items.size) {
    var update = {};
    update[slot] = Array.from(items);
    await chrome.storage.local.set(update);
  } else {
    await chrome.storage.local.remove(slot);
  }
  return true;
}

function fushiDictStorageInExtension(request) {
  var run = fushiDictStorageTail.then(function () { return fushiDictStorageRun(request); });
  fushiDictStorageTail = run.catch(function () {});
  return run;
}

// 弹窗里的「弹窗设置」面板（vendor/popup.js 87-settings-panel）：读写 app 的同一份设置。写入后回包带
// 新的 theme，content.js 把打开着的弹窗换成新样子。浏览器单独设过字号时，字号这一行读写的是扩展自己
// 那份（popup-size.js），与 A− / A+、扩展设置页同一处。
var FUSHI_FONT_SIZE_SETTING = 'lookup.dictionary_font_size';
async function fushiPopupSettings(request) {
  var own = typeof fushiPopupFontSizePx === 'number' ? fushiPopupFontSizePx : null;
  var ask = request;
  if (own !== null && request && request.op === 'write' && request.id === FUSHI_FONT_SIZE_SETTING) {
    own = fushiNormalizePopupFontSize(request.value) || own;
    fushiSetPopupFontSize(own);
    var stored = {};
    stored[FUSHI_POPUP_FONT_SIZE_KEY] = own;
    await chrome.storage.local.set(stored);
    ask = Object.assign({}, request, { op: 'read' });
  }
  var resp = await chrome.runtime.sendMessage({ type: 'popupSettings', request: ask });
  if (!resp || !resp.ok || !resp.data) return null;
  if (own !== null && Array.isArray(resp.data.pages)) {
    resp.data.pages.forEach(function (page) {
      page.items.forEach(function (item) { if (item.id === FUSHI_FONT_SIZE_SETTING) item.value = own; });
    });
  }
  if (request.op === 'write' && resp.data.theme && typeof window.__fushiOnPopupSettings === 'function') {
    window.__fushiOnPopupSettings(resp.data);
  }
  return resp.data;
}

async function fushiPlayWordAudioInExtension(url) {
  try {
    var v = window.lookupAudioVolume;
    var resp = await chrome.runtime.sendMessage({
      type: 'playWordAudio',
      url: String(url || ''),
      volume: (typeof v === 'number' && isFinite(v)) ? v : 1,
    });
    return !!(resp && resp.ok === true);
  } catch (_) {
    return false;
  }
}
if (window.__fushiPopupRoutes) window.__fushiBridgeCaps = window.__fushiPopupRoutes.content;
// 「立即出卡」请求体的**唯一**拼装口：例句来源优先级、当前解码帧、字幕时间窗、可裁原始流身份、
// 页面标题。两个弹窗宿主共用这一份——
//   · 扩展页内弹窗（下面 callHandler 的 mineEntry）→ background 的 `mine` → `/api/mine`；
//   · app 内浏览器（查词交给 app 自己的弹窗；制卡时 app 经 runtime 消息
//     `fushiLookupMineContext` 来取，见 subtitle-panel.js）。此前 app 内这条路根本不问页面，
//     制出来的卡没有截图也没有句子音频。
// 返回 `{ queue, sentence, body, clip }`：queue=true 表示本页此刻该走批量队列（Netflix 录制、
// YouTube 批量），这时 body 为 null——除非 `options.forceImmediate`（app 内宿主没有批量队列，
// YouTube 由它按 `clip` 身份直裁）。body 里的媒体字段全部可选，一个都没有就是纯文本卡。
window.fushiImmediateMineRequest = function (popupSelectionText, options) {
  var forceImmediate = !!(options && options.forceImmediate);
  var ctx = (typeof window.fushiMineContext === 'function')
    ? window.fushiMineContext() : null;
  // 例句四级优先：
  //   ① Netflix 字幕 DOM 直读——严格等于「此刻画面上那一行」，优先级最高且**保持原样**；
  //   ② 当前字幕行（`fushiMineContext`：整集拦截轨 / textTracks 收割 / 用户外挂字幕 /
  //      DOM 采样，站点无关）；
  //   ③ 弹窗内选区文本（用户在释义里主动选的，显式意图）；
  //   ④ 页面正文里这个词**所在的句子**（`fushiMineContext().pageSentence`，来自
  //      `vendor/selection.js` 的 getSentence）——普通网页（无字幕轨、无视频）上前三级恒空。
  // 多句合一（⓪，最高）：用户在「调整上下文」里选了上/下文 → 合成句（整轨现算，'\n' 连接）
  // 压过所有单句来源；裁切窗同样换成上下文并集。
  // 词在页面正文里（YouTube 评论区等，ctx.pageOrigin）：字幕不是它的例句来源——Netflix DOM
  // 字幕、当前字幕行都不取（window 为 null），页面所在句压过它们；也不带字幕时间窗 / 剪辑
  // 来源 / 视频帧——例句与视频此刻的画面无关。
  var pageOrigin = !!(ctx && ctx.pageOrigin);
  var cueText = (!pageOrigin && typeof extractNetflixCueText === 'function')
    ? extractNetflixCueText(netflixSubtitleContainer()) : '';
  var trackText = (ctx && ctx.window) ? (ctx.window.text || '') : '';
  var ctxSentence = (ctx && ctx.contextSentence) ? ctx.contextSentence : '';
  var pageSentence = (ctx && ctx.pageSentence) ? ctx.pageSentence : '';
  var sentence = ctxSentence || cueText || trackText
    || popupSelectionText || pageSentence || '';
  var clip = (!pageOrigin && ctx && ctx.clip) ? ctx.clip : null;
  // TODO-1271：判据是**能不能拿到可裁的原始媒体**，不是站点名（见 `fushiClipSource`）。
  // `mode:'queue'` = 必须先回放/逐条解析才拿得到媒体，只适合「看完一集统一生成」。其余一切
  // 页面——普通网页、以及有字幕轨有视频但还没有流解析器的站点——都「立即出卡」，并带上
  // **当前解码帧**当封面；没有字幕也照样是一张合法的词卡。
  var queue = !!(clip && clip.mode === 'queue');
  if (queue && !forceImmediate) {
    return { queue: true, sentence: sentence, body: null, clip: clip };
  }
  var body = { sentence: sentence };
  // 主字幕原文（`{primary-subtitle}`）：与入队路同一个来源（fushiMineContext）。
  if (ctx && ctx.primarySubtitle) body.primarySubtitle = ctx.primarySubtitle;
  if (ctx && ctx.secondarySubtitle) body.secondarySubtitle = ctx.secondarySubtitle;
  if (!pageOrigin && ctx && ctx.subtitleCues && ctx.subtitleCues.length) body.subtitleCues = ctx.subtitleCues;
  // 当前解码帧（不是截屏，见 frame-capture.js 文件头）。DRM 页面取不到 → 不带图，
  // 照旧出纯文本卡，绝不改用截屏兜底。
  var frame = (!pageOrigin && typeof fushiCaptureCurrentFrame === 'function')
    ? fushiCaptureCurrentFrame() : null;
  if (frame && frame.base64) body.screenshotBase64 = frame.base64;
  if (pageOrigin && typeof window.fushiConfirmedRegion === 'function') {
    var region = window.fushiConfirmedRegion();
    if (region) {
      body.screenshotBase64 = region;
      body.pageOrigin = true;
    }
  }
  // 有当前字幕行 → 把时间窗一并带上：服务端据此从原始流裁句子音频/动图
  // （`immediate` 档的站点），没有流解析器时这些字段被忽略，不影响出卡。
  if (ctx && ctx.window) {
    // cueStartMs 是**真句首**（静态帧「字幕开头」档定位那一帧用），不带边距。
    body.cueStartMs = ctx.window.startV;
    // 裁切窗带边距，且与入队批量剪辑那条路同源——见 `subtitle-providers.js` 的
    // fushiClipWindowWithMargin：裸 cue 窗叠上字幕轮询粒度会把句子开头切掉一点。
    var clipBase = ctx.contextWindow || ctx.window;
    var clipWin = (typeof fushiClipWindowWithMargin === 'function')
      ? fushiClipWindowWithMargin(clipBase.startV, clipBase.endV) : null;
    body.clipStartMs = clipWin ? clipWin.startMs : clipBase.startV;
    body.clipEndMs = clipWin ? clipWin.endMs : clipBase.endV;
    if (ctx.mineAtV !== null && ctx.mineAtV !== undefined) {
      body.mineAtMs = ctx.mineAtV;
    }
  }
  if (clip && clip.mode === 'immediate') {
    body.clipSourceKind = clip.kind;
    body.clipSourceId = clip.id;
    // 分 P / 分集号：B 站不同分 P 是不同 cid，少了它服务端会去裁第 1 P 的音轨
    // —— 出一张「图和句子是这一集、声音是上一集」的卡。
    if (typeof clip.part === 'number') body.clipSourcePart = clip.part;
  }
  // 页面标题当 Anki 的「视频名」字段：不发则服务端只好回落字面 'Netflix' / 'Web'。
  // 取法（网飞剧名、子 frame 用所在页面的、隐身窗口不给）只在 subtitle-adapters.js 一处。
  var title = typeof fushiCardSourceTitle === 'function' ? fushiCardSourceTitle() : '';
  if (title) body.documentTitle = title;
  if (typeof fushiIsPrivateWindow === 'function' && fushiIsPrivateWindow()) body.privateSource = true;
  if (ctx && ctx.sourceUrl) body.sourceUrl = ctx.sourceUrl;
  return { queue: queue, sentence: sentence, body: body, clip: clip };
};
// 发给 background；扩展已重载 / 消息通道断开 → null，不抛。
async function fushiShimSend(message) {
  try { return (await chrome.runtime.sendMessage(message)) || null; } catch (_) { return null; }
}
// 批量队列这条路：入队、把结果说给用户，回 popup.js 的制卡结果。overwriteNote 非空 = 生成时覆写
// 那张已有的卡。
async function fushiQueueMineRequest(fields, sentence, overwriteNote) {
  var toast = function (text) {
    if (typeof window.fushiToast === 'function') window.fushiToast(text);
  };
  // fushiEnqueue 只在队列真的落盘后才兑现 ok（反馈 heMh1hn8n4：此前同步报成功、写盘
  // fire-and-forget，写不进去也弹「已加入 N」）。这里必须等它的结果再弹提示。
  var res;
  try {
    res = (typeof window.fushiEnqueue === 'function')
      ? await window.fushiEnqueue(fields, sentence, overwriteNote) : { ok: false, reason: 'no-queue' };
  } catch (e) {
    res = { ok: false, reason: 'persist-failed', error: String((e && e.message) || e) };
  }
  if (res && res.ok && res.duplicate) toast('✓ ' + fushiShimT('mine_already_queued_n', { n: res.count }));
  else if (res && res.ok) toast('✓ ' + fushiShimT('mine_queued_n', { n: res.count }) + '\n' + fushiShimT('mine_queued_generate_later'));
  else if (res && res.reason === 'no-cue') toast('✗ ' + fushiShimT('mine_no_cue'));
  else if (res && res.reason === 'context-invalidated') toast('✗ ' + fushiShimT('mine_enqueue_context_invalidated'));
  // 扩展上下文还活着却写不进 chrome.storage：浏览器的扩展存储坏了（盘满后 LevelDB 停在
  // IO 错误态，腾出空间也要重启浏览器才恢复）。把底层错误原文带上，别只说「入队失败」。
  else if (res && res.reason === 'persist-failed') toast('✗ ' + fushiShimT('mine_enqueue_storage_failed', { error: res.error || '?' }));
  else toast('✗ ' + fushiShimT('mine_enqueue_failed'));
  // Queue membership is not an Anki note: preserve that distinction for the button.
  return { queued: !!(res && res.ok), ankiConnect: false };
}
window.flutter_inappwebview = {
  callHandler: function (name, ...args) {
    if (window.__fushiPopupRoutes && window.__fushiPopupRoutes.content[name] !== true) return Promise.resolve(null);
    switch (name) {
      case 'popupRendered':
        if (window.__fushiOnRendered) window.__fushiOnRendered(args[0]);
        return Promise.resolve(null);
      case 'mineEntry':
        // 批量制卡：点「制卡」= 入队（瞬间，不录不裁不暂停）。末尾统一「生成全部」。
        // subtitle-adapters.js 同 content-script world 提供 Netflix 取词函数；缺失时回落选区文本。
        return new Promise((resolve) => {
          var toast = function (text, sticky, openSettings) {
            if (typeof window.fushiToast === 'function') window.fushiToast(text, sticky, openSettings);
          };
          // 例句优先级、解码帧、字幕时间窗、可裁原始流身份都在 [fushiImmediateMineRequest]
          // 里拼（与 app 内浏览器宿主同一份）。`mode:'queue'` 的站点入队，末尾统一「生成全部」。
          var req = window.fushiImmediateMineRequest(args[0] && args[0].popupSelectionText);
          var sentence = req.sentence;
          if (!req.queue) {
            var msg = Object.assign({ type: 'mine', fields: args[0] }, req.body);
            chrome.runtime.sendMessage(
              msg,
              (resp) => {
                try { if (chrome.runtime.lastError) { toast('✗ ' + fushiShimT('mine_failed')); resolve(false); return; } } catch (_) { /* no-op */ }
                var dup = !!(resp && resp.ok && resp.data && resp.data.result === 'duplicate');
                var ok = !!(resp && resp.ok && resp.data && resp.data.result === 'success');
                if (dup) toast('✓ ' + fushiShimT('mine_duplicate_exists'));
                else if (ok) {
                  var warn = resp.data && typeof resp.data.message === 'string'
                    ? resp.data.message.trim() : '';
                  toast(warn
                    ? ('✓ ' + fushiShimT('mine_done') + '\n⚠ ' + warn)
                    : ('✓ ' + fushiShimT('mine_done')));
                }
                else {
                  // 失败原因与批量制卡同一判据（mine-outcome.js）；此前一律只说「制卡失败」，
                  // 密钥错、服务端没有卡可落、服务端回的具体原因都看不见。
                  var outcome = window.fushiMineOutcome(resp, fushiShimT);
                  toast(outcome.notice || '✗ ' + fushiShimT('mine_unconfigured'), false, outcome.settingsFixable);
                }
                // 一次性草稿：出卡即清（与入队路 / app 内同事件）。
                if ((ok || dup) && typeof window.fushiClearSentenceDraft === 'function') {
                  window.fushiClearSentenceDraft();
                }
                resolve(ok || dup);
              });
            return;
          }
          resolve(fushiQueueMineRequest(args[0], sentence, null));
        });
      case 'updateEntry':
        // 覆写一张已有的卡（反馈 NRFGJuBBVY）。例句、画面、时间窗与新制一张同一份拼装，只是写进
        // 点名的那张卡；要先回放才拿得到媒体的站点同样入队，生成时再覆写。
        return (async function () {
          var note = window.fushiMinedCards.noteOf(args[0]);
          var fields = (args[0] && args[0].fields) || {};
          if (!note) return { ankiConnect: false };
          var req = window.fushiImmediateMineRequest(fields.popupSelectionText);
          if (req.queue) return fushiQueueMineRequest(fields, req.sentence, note);
          var resp = await fushiShimSend(Object.assign(
            { type: 'mine', fields: fields, overwriteNote: note }, req.body));
          var data = resp && resp.ok ? resp.data : null;
          if (!data || data.result !== 'success') {
            var why = typeof window.fushiMineOutcome === 'function'
              ? window.fushiMineOutcome(resp, fushiShimT).reason : null;
            return { ankiConnect: false, message: why || fushiShimT('mine_failed') };
          }
          if (typeof window.fushiToast === 'function') {
            var warn = typeof data.message === 'string' ? data.message.trim() : '';
            window.fushiToast('✓ ' + fushiShimT('mine_overwritten')
              + (warn ? '\n⚠ ' + warn : '')
              + (data.canUndo === true ? '\n' + fushiShimT('mine_overwritten_undo_hint') : ''));
          }
          if (typeof window.fushiClearSentenceDraft === 'function') window.fushiClearSentenceDraft();
          return Object.assign({ ankiConnect: true }, note);
        })();
      case 'duplicateCheck': {
        // TODO-1176：真查重（+→✓，与 app 内一致）。经 background.js 转发到 server
        // /api/duplicate（Anki findNotes / findDuplicateNotes）。任何失败（扩展已重载、
        // server 未开、未配置 Anki）都 fail-soft 成 false → 弹窗显示「+」，绝不阻断查词。
        var dup = args[0] || {};
        return fushiShimSend({
          type: 'duplicate',
          ...(dup.overrides && dup.overrides.miningButtonId ? { miningButtonId: dup.overrides.miningButtonId } : {}),
          expression: dup.expression || '',
          reading: dup.reading || '',
        }).then(window.fushiMinedCards.duplicateReply);
      }
      // 已有卡片的查看 / 撤销覆写：与侧边栏同一份实现（mined-cards.js）。
      case 'findMinedMatches':
        return window.fushiMinedCards.find(fushiShimSend, args[0]);
      case 'openMinedNote':
        return window.fushiMinedCards.open(fushiShimSend, args[0]);
      case 'undoUpdateEntry':
        return window.fushiMinedCards.undo(fushiShimSend, args[0]);
      case 'srsTermStatus':
        return fushiSrsTermStatus(args[0]);
      case 'srsTermStatusBatch':
        return fushiSrsTermStatusBatch(args[0]);
      case 'srsOpenCard':
        // 点复习标记：让 app 打开那张卡（POST /api/srs/open）。失败只回 false，不打扰查词。
        return (async function () {
          try {
            var o = args[0] || {};
            var resp = await chrome.runtime.sendMessage({
              type: 'srsOpenCard',
              cardId: o.cardId || '',
              noteId: o.noteId || '',
            });
            return !!(resp && resp.ok && resp.data && resp.data.opened === true);
          } catch (_) {
            return false;
          }
        })();
      case 'favoriteEntry':
      case 'favoriteCheck':
        // BUG-3141：☆/★ 收藏。此前这两个桥落到 default 回 null——popup.js 拿 null 当「没收藏」，
        // 点了图标不变、Fushi 收藏夹也没有新行。经 background.js 转发到 server
        // /api/extension/favorite（与 app 外浮窗同一份收藏读写），回**切换后**的布尔态。
        // favoriteCheck 只读不写；失败一律 fail-soft 成 false（☆），绝不阻断查词。
        // favoriteEntry 失败时如实 toast：用户点了收藏，没收藏上必须看得见。
        return (async function () {
          var toggle = name === 'favoriteEntry';
          try {
            var a = args[0] || {};
            var sentence = '';
            if (toggle && typeof window.fushiMineContext === 'function') {
              try {
                var fctx = window.fushiMineContext();
                sentence = (fctx && (fctx.contextSentence || (fctx.window && fctx.window.text) ||
                  fctx.pageSentence)) || '';
              } catch (_) { sentence = ''; }
            }
            var resp = await chrome.runtime.sendMessage({
              type: 'favorite',
              toggle: toggle,
              expression: a.expression || '',
              reading: a.reading || '',
              glossary: toggle ? (a.glossary || '') : '',
              sentence: sentence,
            });
            if (resp && resp.ok && resp.data && typeof resp.data.favorite === 'boolean') {
              return resp.data.favorite;
            }
            if (toggle && typeof window.fushiToast === 'function') {
              window.fushiToast('✗ ' + window.FUSHI_CONNECTION.remoteFailureText(resp,
                fushiShimT(resp && resp.status === 404 ? 'favorite_failed_old_app' : 'favorite_failed')));
            }
            return false;
          } catch (_) {
            if (toggle && typeof window.fushiToast === 'function') {
              window.fushiToast('✗ ' + fushiShimT('favorite_failed'));
            }
            return false;
          }
        })();
      case 'openInAnki':
        // Issue #1409：↗「在 Anki 中打开这个词的卡」。经 background.js 转发到 server
        // /api/anki/open（与 app 内 openInAnki 桥同一 repo.openWordInAnki）。回三态名
        // 'opened' / 'noMatch' / 'failed'（popup.js openWordInAnki 的契约）；**不能回 null**
        // ——null 专指「宿主没接这根桥」，此前正是落到 default 分支才恒提示打不开。
        // 任何失败（扩展已重载、server 未开、旧 app 无此端点 404、outcome 不认识）→ 'failed'。
        return (async function () {
          try {
            var a = args[0] || {};
            var resp = await chrome.runtime.sendMessage({
              type: 'openInAnki',
              expression: a.expression || '',
              reading: a.reading || '',
            });
            var outcome = resp && resp.ok && resp.data ? resp.data.outcome : null;
            // fushi_server 上没有 Anki 程序可开：弹窗自己只会说「无法在 Anki 中打开」，这里补上原因。
            if (resp && resp.connection && typeof window.fushiToast === 'function' &&
                window.FUSHI_CONNECTION.targetOf(resp.connection) === 'server') {
              window.fushiToast('⚠ ' + (resp.ok ? fushiShimT('open_in_anki_server')
                : window.FUSHI_CONNECTION.remoteFailureText(resp, fushiShimT('open_in_anki_server'))));
            }
            return (outcome === 'opened' || outcome === 'noMatch') ? outcome : 'failed';
          } catch (_) {
            return 'failed';
          }
        })();
      // 多句合一制卡（与 app 内 dictionary_popup_webview 四个 handler 同名同契约；实现在
      // content.js，宿主未装时按「不支持草稿」降级：计数 0 / 空预览 / 模态不弹）。
      case 'setSentenceContext': {
        var sc = args[0] || {};
        return Promise.resolve(typeof window.fushiSetSentenceContext === 'function'
          ? window.fushiSetSentenceContext(sc.prev, sc.next) : 0);
      }
      case 'clearSentenceDraft':
        return Promise.resolve(typeof window.fushiClearSentenceDraft === 'function'
          ? window.fushiClearSentenceDraft() : 0);
      case 'sentenceContextPreview':
        return Promise.resolve(typeof window.fushiSentenceContextPreview === 'function'
          ? window.fushiSentenceContextPreview(args[0]) : {});
      case 'openSentenceContextModal':
        if (typeof window.fushiOpenSentenceContextModal === 'function') {
          window.fushiOpenSentenceContextModal(args[0]);
        }
        return Promise.resolve(null);
      case 'textSelected':
      case 'onLinkClick':
        // textSelected 的第三个参数是 selection.js 选出的原文振假名 `[{s,e,r}]`（可缺）。
        if (window.__fushiOnLinkClick) {
          window.__fushiOnLinkClick(args[0], args[1], name === 'textSelected',
            name === 'textSelected' && Array.isArray(args[2]) ? args[2] : null);
        }
        return Promise.resolve(null);
      case 'tapOutside':
        if (window.__fushiOnTapOutside) window.__fushiOnTapOutside();
        return Promise.resolve(null);
      case 'openLink':
        try { window.open(args[0], '_blank'); } catch (_) { /* no-op */ }
        return Promise.resolve(null);
      case 'resolveWordAudio':
        // 单词音频①解析：popup.js 点 ♪ → 传 wordAudioRequestOf(entry)（BUG-5946），整个请求
        // 原样转交 background（不挑字段：挑字段正是词典名 / 命中原文丢失的原因）。经 background 向 server
        // POST /api/lookup/audio（Basic auth，与 lookup/mine 同链路），拿回可直接播放的
        // /api/lookup/audio/file?id= 短命 URL（不新协议，复用 sync server 既有音频端点）。
        // 命中返 URL 字符串，未命中/失败返 null → popup 显示 ✕（graceful，与 app 一致）。
        return (async function () {
          try {
            var resp = await chrome.runtime.sendMessage({
              type: 'lookupAudio',
              request: args[0] || {},
            });
            return (resp && resp.ok && resp.url) ? resp.url : null;
          } catch (_) {
            return null;
          }
        })();
      case 'playWordAudioNative':
        // 单词音频②播放：见文件上方 fushiPlayWordAudioInExtension（反馈 8KlXeA-A0f）。
        return fushiPlayWordAudioInExtension(args[0]);
      case 'listWordAudioSources':
        // 「选择音频源」菜单（♪ 长按 / 右键）：经 background 向 server POST
        // /api/lookup/audio/list，拿回每个启用源各自的短命取字节 URL
        // [{name, variant, url}]。旧 app 无该端点（404）/ 失败 → 空列表，popup.js 显示「暂无发音」。
        return (async function () {
          try {
            var resp = await chrome.runtime.sendMessage({
              type: 'lookupAudioList',
              request: args[0] || {},
            });
            return (resp && resp.ok && Array.isArray(resp.audioSources)) ? resp.audioSources : [];
          } catch (_) {
            return [];
          }
        })();
      case 'popupLemmas':
        // 「内容内搜索」变形匹配：经 background 向 server POST /api/lookup/lemmas，回
        // {tokens}；旧 app / 失败 → tokens:null，popup.js 退回子串匹配。
        return (async function () {
          try {
            var payload = args[0] || {};
            var resp = await chrome.runtime.sendMessage({
              type: 'lookupLemmas',
              texts: Array.isArray(payload.texts) ? payload.texts : [],
            });
            return { tokens: resp && resp.ok && Array.isArray(resp.tokens) ? resp.tokens : null };
          } catch (_) {
            return { tokens: null };
          }
        })();
      case 'getDictAsset':
        // 带脚本词条的外链 <script src>：popup.js 的 __dictSandboxInlineScripts 经这里取源码、
        // 内联进扩展沙箱文档（沙箱里 connect-src 'none'，取不了）。与图片同一条词典媒体端点；
        // token 只在 fetch 参数里。配置未就绪 / 取不到 → null，与 app 内缺文件时一致（跳过该脚本）。
        return (async function () {
          try {
            var a = args[0] || {};
            var media = window.__fushiDictMedia;
            if (!media || !media.base || !media.token || !a.path) return null;
            var url = media.base + '/api/media/dictionary'
              + '?dictionary=' + encodeURIComponent(a.dictionary || '')
              + '&path=' + encodeURIComponent(a.path)
              + '&token=' + encodeURIComponent(media.token);
            var r = await fetch(url);
            if (!r.ok) return null;
            var text = await r.text();
            return text.length ? text : null;
          } catch (_) {
            return null;
          }
        })();
      case 'popupSettings':
        return fushiPopupSettings(args[0]);
      case 'dictStorage':
        return fushiDictStorageInExtension(args[0]);
      // resolveWordAudio 返回可直接播放的 URL（扩展侧是 sync server 的
      // /api/lookup/audio/file 短命 URL）；页面层的播放走上面的 playWordAudioNative
      // （offscreen 文档），失败才由 popup.js 回落页面内 <audio>。
      default:
        return Promise.resolve(null);
    }
  },
};

// TODO-1215: 词典媒体（gaiji / 声调 accent 的 SVG 等）在真实浏览器无 image:// scheme
// handler 会裂图。向 background 取当前 server 配置（base + token，源同 lookup/mine 的
// cfg()：fushi-defaults.js 安装期注入的真值，或 options 手改覆盖），存进
// window.__fushiDictMedia，供共享的 vendor/dict-media.js 里 rewriteDictionaryMediaPath
// 同步读取，改写成 GET /api/media/dictionary?dictionary=&path=&token= 直连（loopback，
// host_permissions 已含 localhost/127.0.0.1）。
//
// 没拿到（background 连不上 Fushi，问不出该用哪种凭据）时清空：上一个连接的地址 / 凭据不再有效。content.js 在
// 每次查词前经 __fushiEnsureDictMedia 再问，不会因为页面加载那一刻 Fushi 没开就整页都没有图。
(function loadFushiDictMediaConfig() {
  function apply(resp) {
    if (!resp) return; // background 没答话（扩展刚重载）：保持现状
    if (resp.ok && resp.base && resp.token) {
      window.__fushiDictMedia = { base: resp.base, token: resp.token };
      if (typeof fushiRetryDictionaryFont === 'function') fushiRetryDictionaryFont();
    } else {
      window.__fushiDictMedia = null;
    }
  }
  function refresh() {
    try {
      chrome.runtime.sendMessage({ type: 'dictMediaConfig' }, function (resp) {
        try { void chrome.runtime.lastError; } catch (_) { /* 上下文失效 */ }
        apply(resp);
      });
    } catch (_) {
      // background 不可达：dict-media.js 回退 image://。
    }
  }
  window.__fushiEnsureDictMedia = function () {
    if (!window.__fushiDictMedia) refresh();
  };
  refresh();
  try {
    chrome.storage.onChanged.addListener(function (changes, area) {
      if (area === 'local') refresh();
    });
  } catch (_) { /* no chrome.storage: skip */ }
})();
