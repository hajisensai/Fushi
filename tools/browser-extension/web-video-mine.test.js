// bridge-shim.js 的 mineEntry 分流守卫：制卡时到底带不带例句、带不带封面。
//
// 根因回归（用户报「B 站外挂了字幕，制卡缺截图 + 例句」）：这里过去的判据是站点名——
//   `if (site !== 'youtube' && site !== 'netflix') { 发 {fields, sentence} }`
// 而 sentence 只从 Netflix 的字幕 DOM 直读、读不到就退回**弹窗内选区**。于是 bilibili.com
// （有外挂字幕轨、有非 DRM 的 `<video>`，只是没有流解析器）整个落进这条分支：
//   · 例句：轨明明在 `fushiActiveFullTrack()` 里，这条路不去问它 → 卡上没有句子；
//   · 封面：画面明明就在 `<video>` 里，这条路一张图都不发 → 卡上没有图。
// 一个站点名枚举把三件正交的能力（有无可裁流 / 有无当前字幕行 / 能否取解码帧）绑死了。
//
// 现在的判据是能力：`clip.mode === 'queue'` 才入队，其余一律立即出卡并尽力附带媒体。
const { test } = require('node:test');
const assert = require('node:assert');
const FUSHI_T = require('./scripts/i18n-fixture.js').makeFushiT(); // 文案走 i18n：壳里装 zh-CN 字典
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const SRC = fs.readFileSync(path.join(__dirname, 'bridge-shim.js'), 'utf8');
// 标题 / 隐身窗口的判据在这里，与 manifest 的 content_scripts 同处一个 realm。
const ADAPTERS = fs.readFileSync(path.join(__dirname, 'subtitle-adapters.js'), 'utf8');

// 装一个受控的 content-script 世界：bridge-shim 依赖的每个外部符号都可注入或缺席
// （缺席时它必须靠 `typeof x === 'function'` 安全跳过，不能抛）。
function load({
  mineContext = null,      // window.fushiMineContext 的返回值；null = 该函数不存在
  frame = undefined,       // fushiCaptureCurrentFrame 的返回值；undefined = 该函数不存在
  netflixCueText = undefined, // extractNetflixCueText 的返回值；undefined = 该函数不存在
  enqueueResult = { ok: true, count: 1 },
  title = 'テスト動画_哔哩哔哩_bilibili',
  mineResult = { ok: true, data: { result: 'success' } },
  incognito = false,
  top = undefined,         // window.top（子 frame 的所在页面）
  // subtitle-providers.js 导出的裁切窗边距原语（manifest 同隔离世界，恒在场）。
  // 传 null 模拟「老宿主没有这个函数」，验证降级不抛。
  clipWindowWithMargin = (startV, endV) => ({
    startMs: Math.max(0, startV - 200), endMs: endV + 200,
  }),
} = {}) {
  const sent = [];
  const enqueued = [];
  const toasts = [];
  const toastSettings = []; // 与 toasts 逐条对应：这条提示点了会不会打开扩展设置
  const chrome = {
    runtime: {
      sendMessage: (msg, cb) => {
        // bridge-shim 加载时那个 loadFushiDictMediaConfig IIFE 立刻发一条
        // `{type:'dictMediaConfig'}`（词典媒体直连配置，与制卡无关）。不滤掉它，
        // `sent[0]` 恒是它，制卡断言就全落在错的消息上。
        if (!msg || msg.type !== 'dictMediaConfig') sent.push(msg);
        if (typeof cb === 'function') cb(mineResult);
        return Promise.resolve(mineResult);
      },
    },
    storage: { onChanged: { addListener: () => {} } },
  };
  const windowObj = {
    fushiT: FUSHI_T,
    fushiToast: (text, sticky, openSettings) => { toasts.push(text); toastSettings.push(!!openSettings); },
    fushiEnqueue: (fields, sentence) => {
      enqueued.push({ fields, sentence });
      return enqueueResult;
    },
  };
  if (mineContext !== null) windowObj.fushiMineContext = () => mineContext;
  const ctx = { window: windowObj, chrome, document: { title } };
  if (frame !== undefined) ctx.fushiCaptureCurrentFrame = () => frame;
  if (clipWindowWithMargin) ctx.fushiClipWindowWithMargin = clipWindowWithMargin;
  if (incognito) chrome.extension = { inIncognitoContext: true };
  if (top) windowObj.top = top;
  vm.createContext(ctx);
  vm.runInContext(ADAPTERS, ctx);
  ctx.extractNetflixCueText = netflixCueText === undefined ? undefined : () => netflixCueText;
  ctx.netflixSubtitleContainer = netflixCueText === undefined ? undefined : () => ({});
  // manifest 里与 bridge-shim 同一个 content script 世界的真实模块。
  for (const f of ['connection-diagnostics.js', 'mine-outcome.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, f), 'utf8'), ctx, { filename: f });
    if (ctx.FUSHI_CONNECTION) windowObj.FUSHI_CONNECTION = ctx.FUSHI_CONNECTION;
  }
  vm.runInContext(SRC, ctx);
  return {
    call: windowObj.flutter_inappwebview.callHandler,
    sent, enqueued, toasts, toastSettings, windowObj,
  };
}

const FIELDS = { expression: '正道', reading: 'せいどう', popupSelectionText: '' };

// 一个「B 站现场」：有外挂字幕轨给出的当前行，没有可裁的原始流，视频帧取得到。
function bilibiliContext() {
  return {
    window: { text: '正道ではなく邪道', startV: 61000, endV: 64500 },
    site: 'other',
    clip: null,
    youtubeId: null,
    netflixId: null,
    mineAtV: 62200,
    documentTitle: '',
  };
}

test('B 站现场：例句来自外挂字幕轨，而不是空的弹窗选区', async () => {
  const { call, sent } = load({
    mineContext: bilibiliContext(),
    frame: { base64: 'SU1H', width: 1920, height: 1080 },
  });
  const ok = await call('mineEntry', FIELDS);
  assert.strictEqual(ok, true);
  assert.strictEqual(sent.length, 1);
  assert.strictEqual(sent[0].type, 'mine', '无可裁流 → 立即出卡，不进批量队列');
  assert.strictEqual(sent[0].sentence, '正道ではなく邪道',
    '这一条就是用户报的「卡里没有例句」——轨在手边却没人去问');
});

test('B 站现场：带上当前解码帧当封面，附时间窗与页面标题', async () => {
  const { call, sent } = load({
    mineContext: bilibiliContext(),
    frame: { base64: 'SU1H', width: 1920, height: 1080 },
  });
  await call('mineEntry', FIELDS);
  const msg = sent[0];
  assert.strictEqual(msg.screenshotBase64, 'SU1H', '画面就在 <video> 里，必须带图');
  assert.strictEqual(msg.cueStartMs, 61000, 'cueStartMs 是真句首，不带边距');
  // 裁切窗带 ±200ms 边距，与入队批量剪辑那条路同源（`fushiClipWindowWithMargin`）——
  // 此前这条路发裸 cue 窗，叠上字幕轮询粒度会把句子开头切掉一点。
  assert.strictEqual(msg.clipStartMs, 60800);
  assert.strictEqual(msg.clipEndMs, 64700);
  assert.strictEqual(msg.mineAtMs, 62200, '制卡那一刻的视频时间');
  assert.strictEqual(msg.documentTitle, 'テスト動画_哔哩哔哩_bilibili',
    '不发标题的话服务端会回落成字面 Netflix');
});

test('取不到帧（DRM/未就绪）→ 不带 screenshotBase64，但照样出卡', async () => {
  const { call, sent } = load({ mineContext: bilibiliContext(), frame: null });
  const ok = await call('mineEntry', FIELDS);
  assert.strictEqual(ok, true);
  assert.strictEqual('screenshotBase64' in sent[0], false,
    '取不到就不带，绝不塞黑图/截屏兜底');
  assert.strictEqual(sent[0].sentence, '正道ではなく邪道', '没有图不影响例句');
});

test('queue 档（Netflix/YouTube）行为不变：仍然入队，不发 mine 消息', async () => {
  const { call, sent, enqueued } = load({
    mineContext: {
      window: { text: 'ネトフリの字幕', startV: 1000, endV: 3000 },
      site: 'netflix', clip: { kind: 'netflix', id: '81', mode: 'queue' },
      netflixId: '81', youtubeId: null, mineAtV: 2000, documentTitle: 'Show',
    },
    frame: { base64: 'SU1H' },
    netflixCueText: 'ネトフリの字幕',
  });
  const ok = await call('mineEntry', FIELDS);
  assert.strictEqual(ok.queued, true);
  assert.strictEqual(ok.ankiConnect, false);
  assert.strictEqual(sent.length, 0, 'queue 档不得走立即出卡');
  assert.strictEqual(enqueued.length, 1);
  assert.strictEqual(enqueued[0].sentence, 'ネトフリの字幕');
});

test('Netflix 字幕 DOM 直读仍是最高优先级（与画面上那行严格一致）', async () => {
  const { call, enqueued } = load({
    mineContext: {
      window: { text: '轨里的旧句', startV: 1000, endV: 3000 },
      site: 'netflix', clip: { kind: 'netflix', id: '81', mode: 'queue' },
      netflixId: '81', youtubeId: null, mineAtV: 2000, documentTitle: 'Show',
    },
    netflixCueText: '画面上这行',
  });
  await call('mineEntry', FIELDS);
  assert.strictEqual(enqueued[0].sentence, '画面上这行',
    'DOM 直读 == 此刻画面上那一行，优先级不得被轨文本顶掉');
});

test('immediate 档：立即出卡并带上可裁流身份，供服务端裁原始音轨', async () => {
  const ctx = bilibiliContext();
  ctx.clip = {
    kind: 'bilibili', id: 'BV1xx411c7mD', part: 13, mode: 'immediate',
  };
  const { call, sent } = load({ mineContext: ctx, frame: { base64: 'SU1H' } });
  await call('mineEntry', FIELDS);
  assert.strictEqual(sent[0].type, 'mine');
  assert.strictEqual(sent[0].clipSourceKind, 'bilibili');
  assert.strictEqual(sent[0].clipSourceId, 'BV1xx411c7mD');
  assert.strictEqual(sent[0].clipSourcePart, 13,
    '少了分 P 号，服务端会裁第 1 P 的音轨 → 图和句子是这一集、声音是上一集');
  assert.strictEqual(sent[0].clipStartMs, 60800, '边距与入队路同源');
  assert.strictEqual(sent[0].clipEndMs, 64700);
});

test('裁切窗边距缺席（老宿主无该原语）→ 退回裸 cue 窗，不抛也不出错卡', async () => {
  const ctx = bilibiliContext();
  ctx.clip = { kind: 'bilibili', id: 'BV1xx411c7mD', part: 1, mode: 'immediate' };
  const { call, sent } = load({
    mineContext: ctx, frame: { base64: 'SU1H' }, clipWindowWithMargin: null,
  });
  const ok = await call('mineEntry', FIELDS);
  assert.strictEqual(ok, true);
  assert.strictEqual(sent[0].clipStartMs, 61000);
  assert.strictEqual(sent[0].clipEndMs, 64500);
  assert.strictEqual(sent[0].cueStartMs, 61000);
});

test('无可裁源时不得发出半个 clipSource（服务端据它决定要不要解析流）', async () => {
  const { call, sent } = load({
    mineContext: bilibiliContext(), frame: { base64: 'SU1H' },
  });
  await call('mineEntry', FIELDS);
  assert.strictEqual('clipSourceKind' in sent[0], false);
  assert.strictEqual('clipSourceId' in sent[0], false);
  assert.strictEqual('clipSourcePart' in sent[0], false);
});

test('普通网页（无轨无视频）：不报「没找到当前字幕」，回落弹窗选区照常出卡', async () => {
  const { call, sent, toasts } = load({
    mineContext: {
      window: null, site: 'other', clip: null,
      youtubeId: null, netflixId: null, mineAtV: null, documentTitle: '',
    },
    frame: null,
  });
  const ok = await call('mineEntry', { ...FIELDS, popupSelectionText: '選択したテキスト' });
  assert.strictEqual(ok, true);
  assert.strictEqual(sent[0].sentence, '選択したテキスト');
  assert.strictEqual('clipStartMs' in sent[0], false, '没有窗就不发窗');
  assert.strictEqual('screenshotBase64' in sent[0], false);
  assert.ok(!toasts.some((t) => t.includes('没找到当前字幕')),
    '普通网页压根没有字幕，不该报这条');
});

// PR#1172 复审：普通网页带无关 <video> 的现状（未改行为，仅钉现状）。
//
// ⚠️ 这是**已知行为变化，不是期望行为**。改行为要另开 bug，别在这条用例上「顺手修正」——
// 它存在的唯一目的是让下一个人一眼看见现状，而不是让现状看起来是对的。
//
// 现场：一篇纯文字报道，DOM 里恰好躺着一个与阅读内容无关的 <video>（广告位 / 背景视频 /
// 站内推荐位 / 内嵌社交卡片）。用户在正文上查词制卡，主观上这就是一张「网页文本卡」。
//
// 实测（探针跑的是真代码，不是推测）：
//   · fushiClipSource() 返回 **null** —— 它只看 location（site==='other' 直接返回 null），
//     压根不去 DOM 里找 <video>。所以「有无关视频」并不会让它给出一个「带视频的 mode」；
//   · 但 mineEntry 的门是 `!(clip && clip.mode === 'queue')`，null 同样过门 → 走立即出卡。
//     这一步与改判据之前**等价**（旧判据 site!=='youtube'&&site!=='netflix' 也走这条）；
//   · 真正变了的是这条分支现在**尽力附带媒体**：frame-capture.js 取帧目标是
//     `document.querySelector('video')`（文档序第一个 <video>，谁都不问），于是那个无关
//     视频的当前解码帧被当成本卡封面发了出去，页面标题也一并进 documentTitle。
//
// 扩展侧发出的**消息 type 仍是 'mine'**（全仓没有 'mineImmersion' 这种消息类型）；改道发生
// 在 Dart 侧：ImmersionMinePayload.isImmersion 只要 screenshotBytes != null 就为真，于是
// /api/mine 从 mineEntry(纯文本) 转进 mineImmersion()，卡最终被打上 AnkiMiningSource.video、
// 封面命名 web_shot.jpg、documentTitle = 页面标题。
test('普通网页带一个无关 <video>：解码帧与页面标题照发（现状，非期望行为）', async () => {
  const { call, sent } = load({
    // fushiClipSource() 对普通网页恒 null（实测），与页面里有没有 <video> 无关。
    mineContext: {
      window: null, site: 'other', clip: null,
      youtubeId: null, netflixId: null, mineAtV: null, documentTitle: '',
    },
    // 无关 <video> 就绪 → fushiCaptureCurrentFrame() 取到它的解码帧（实测
    // fushiVideoFrameCapturable(readyState:4) === true，不问这个 video 是不是用户在看的）。
    frame: { base64: 'RlJBTUU=', width: 640, height: 360 },
    title: '某新闻网站 - 一篇纯文字报道',
  });
  const ok = await call('mineEntry', { ...FIELDS, popupSelectionText: '選択したテキスト' });
  assert.strictEqual(ok, true);
  assert.strictEqual(sent.length, 1);
  // ① 消息 type：扩展侧没有第二种制卡消息，永远是 'mine'。
  assert.strictEqual(sent[0].type, 'mine');
  // ② 解码帧：**带**。这就是那条行为变化——图来自与正文无关的那个 <video>。
  assert.strictEqual(sent[0].screenshotBase64, 'RlJBTUU=',
    '现状：无关 <video> 的解码帧被当成本卡封面发出（Dart 侧据此判 isImmersion）');
  // ③ 页面标题：**带**。落到 Anki 的 {document-title}（视频名字段）。
  assert.strictEqual(sent[0].documentTitle, '某新闻网站 - 一篇纯文字报道');
  // ④ 例句仍来自弹窗选区（无关视频没有字幕轨，ctx.window 为 null）。
  assert.strictEqual(sent[0].sentence, '選択したテキスト');
  // ⑤ 没有时间窗：ctx.window 为 null，一个窗字段都不发。
  for (const k of ['cueStartMs', 'clipStartMs', 'clipEndMs', 'mineAtMs']) {
    assert.strictEqual(k in sent[0], false, `无字幕行时不得发 ${k}`);
  }
  // ⑥ 没有可裁源身份：clip 为 null，服务端不会去解析任何流。
  assert.strictEqual('clipSourceKind' in sent[0], false);
  assert.strictEqual('clipSourceId' in sent[0], false);
});

test('隐身窗口：页面标题（含所在页面的）和网址都不随制卡请求发出', async () => {
  for (const title of ['秘密の記事', '']) {
    const { call, sent } = load({
      mineContext: { ...bilibiliContext(), sourceUrl: '' }, title, incognito: true,
      top: { document: { title: '秘密の記事' }, location: { href: 'https://secret.example/' } },
    });
    assert.strictEqual(await call('mineEntry', FIELDS), true);
    assert.strictEqual('documentTitle' in sent[0], false);
    assert.strictEqual('sourceUrl' in sent[0], false);
    assert.strictEqual(sent[0].privateSource, true);
    assert.ok(!JSON.stringify(sent).includes('秘密の記事'));
  }
});

test('依赖缺席（老宿主没有 fushiMineContext / 取帧模块）也不抛，退回纯文本卡', async () => {
  const { call, sent } = load({ mineContext: null, frame: undefined });
  const ok = await call('mineEntry', { ...FIELDS, popupSelectionText: 'せんたく' });
  assert.strictEqual(ok, true);
  assert.deepStrictEqual(
    Object.keys(sent[0]).sort(),
    ['documentTitle', 'fields', 'sentence', 'type'],
    '一个媒体字段都不该凭空出现');
  assert.strictEqual(sent[0].sentence, 'せんたく');
});

test('服务端判重复时如实回报，不谎报成功', async () => {
  const { call, toasts } = load({
    mineContext: bilibiliContext(),
    frame: { base64: 'SU1H' },
    mineResult: { ok: true, data: { result: 'duplicate' } },
  });
  const ok = await call('mineEntry', FIELDS);
  assert.strictEqual(ok, true);
  assert.ok(toasts.some((t) => t.includes('已存在')), `实际 toast: ${toasts}`);
});


// 多句合一制卡（bridge-shim 侧）：宿主 fushiMineContext 给出 contextSentence/contextWindow 时，
// 立即出卡路必须用合成句 + 并集裁切窗；cueStartMs / mineAtMs 仍指当前句。
function contextualBilibili() {
  const c = bilibiliContext();
  c.contextSentence = '前一句\n正道ではなく邪道\n後の句';
  c.contextWindow = { startV: 58000, endV: 68000 };
  return c;
}

test('多句合一：合成句压过字幕 DOM/轨单句，裁切窗取并集，cueStartMs/mineAtMs 仍是当前句', async () => {
  const { call, sent } = load({
    mineContext: contextualBilibili(),
    frame: null,
    netflixCueText: '画面上那一行',
  });
  await call('mineEntry', FIELDS);
  const msg = sent[0];
  assert.strictEqual(msg.sentence, '前一句\n正道ではなく邪道\n後の句');
  assert.strictEqual(msg.clipStartMs, 57800, '并集 startV - 200');
  assert.strictEqual(msg.clipEndMs, 68200, '并集 endV + 200');
  assert.strictEqual(msg.cueStartMs, 61000, '静态帧定位仍是当前句句首');
  assert.strictEqual(msg.mineAtMs, 62200);
});

test('多句合一：出卡成功后清草稿（一次性）；失败不清', async () => {
  let cleared = 0;
  const world = load({ mineContext: contextualBilibili(), frame: null });
  world.windowObj.fushiClearSentenceDraft = () => { cleared++; return 0; };
  await world.call('mineEntry', FIELDS);
  assert.strictEqual(cleared, 1);
  const failWorld = load({
    mineContext: contextualBilibili(), frame: null,
    mineResult: { ok: true, data: { result: 'error' } },
  });
  failWorld.windowObj.fushiClearSentenceDraft = () => { cleared++; return 0; };
  await failWorld.call('mineEntry', FIELDS);
  assert.strictEqual(cleared, 1, '失败不清草稿，用户可重试同一上下文');
});

test('上下文四个 handler 转发到宿主；宿主缺席时按不支持降级', async () => {
  const world = load({ mineContext: bilibiliContext(), frame: null });
  const calls = [];
  world.windowObj.fushiSetSentenceContext = (p, n) => { calls.push(['set', p, n]); return 3; };
  world.windowObj.fushiClearSentenceDraft = () => { calls.push(['clear']); return 0; };
  world.windowObj.fushiSentenceContextPreview = (a) => { calls.push(['preview', a]); return { total: 3 }; };
  world.windowObj.fushiOpenSentenceContextModal = (a) => { calls.push(['modal', a]); };
  assert.strictEqual(await world.call('setSentenceContext', { prev: 2, next: 1 }), 3);
  assert.strictEqual(await world.call('clearSentenceDraft'), 0);
  assert.deepStrictEqual(await world.call('sentenceContextPreview', { matched: 'x' }), { total: 3 });
  assert.strictEqual(await world.call('openSentenceContextModal', { entryIndex: 1, matched: 'x' }), null);
  assert.deepStrictEqual(calls, [
    ['set', 2, 1], ['clear'], ['preview', { matched: 'x' }], ['modal', { entryIndex: 1, matched: 'x' }],
  ]);
  const bare = load({ mineContext: bilibiliContext(), frame: null });
  assert.strictEqual(await bare.call('setSentenceContext', { prev: 2, next: 1 }), 0);
  assert.strictEqual(await bare.call('clearSentenceDraft'), 0);
  assert.strictEqual(Object.keys(await bare.call('sentenceContextPreview', {})).length, 0);
  assert.strictEqual(await bare.call('openSentenceContextModal', {}), null);
});

test('入队失败不会冒充 Anki 成功或队列成功', async () => {
  const { call } = load({
    mineContext: { clip: { mode: 'queue' } },
    enqueueResult: { ok: false, reason: 'no-cue' },
  });
  const result = await call('mineEntry', FIELDS);
  assert.strictEqual(result.queued, false);
  assert.strictEqual(result.ankiConnect, false);
});

// 反馈 heMh1hn8n4：fushiEnqueue 现在只在队列真写进 storage 后才兑现（返回 Promise）。
// 提示与按钮状态必须按兑现后的结果走：落盘成功才弹「已加入 N」，写不进去如实报失败。
const QUEUE_CTX = {
  window: { text: 'ネトフリの字幕', startV: 1000, endV: 3000 },
  site: 'netflix', clip: { kind: 'netflix', id: '81', mode: 'queue' },
  netflixId: '81', youtubeId: null, mineAtV: 2000, documentTitle: 'Show',
};

test('入队落盘成功（异步兑现）→ 弹「已加入 N」，按钮算已入队', async () => {
  const { call, toasts } = load({
    mineContext: QUEUE_CTX,
    enqueueResult: Promise.resolve({ ok: true, count: 3 }),
  });
  const result = await call('mineEntry', FIELDS);
  assert.strictEqual(result.queued, true);
  assert.ok(toasts.some((t) => t.startsWith('✓ ') && t.includes(FUSHI_T('mine_queued_n', { n: 3 }))),
    '提示必须用落盘后的真实条数：' + JSON.stringify(toasts));
});

test('入队写盘失败 → 不弹成功，报浏览器存储写不进去并带上底层错误', async () => {
  const io = 'IO error: Unable to create writable file';
  const { call, toasts } = load({
    mineContext: QUEUE_CTX,
    enqueueResult: Promise.resolve({ ok: false, reason: 'persist-failed', error: io }),
  });
  const result = await call('mineEntry', FIELDS);
  assert.strictEqual(result.queued, false);
  assert.deepStrictEqual(toasts, ['✗ ' + FUSHI_T('mine_enqueue_storage_failed', { error: io })]);
});

test('入队没有队列实现等其它原因 → 仍报笼统的「入队失败」', async () => {
  const { call, toasts } = load({
    mineContext: QUEUE_CTX,
    enqueueResult: Promise.resolve({ ok: false, reason: 'no-queue' }),
  });
  const result = await call('mineEntry', FIELDS);
  assert.strictEqual(result.queued, false);
  assert.deepStrictEqual(toasts, ['✗ ' + FUSHI_T('mine_enqueue_failed')]);
});

test('扩展已更新导致入队失败 → 提示刷新页面', async () => {
  const { call, toasts } = load({
    mineContext: QUEUE_CTX,
    enqueueResult: Promise.resolve({ ok: false, reason: 'context-invalidated' }),
  });
  const result = await call('mineEntry', FIELDS);
  assert.strictEqual(result.queued, false);
  assert.deepStrictEqual(toasts, ['✗ ' + FUSHI_T('mine_enqueue_context_invalidated')]);
});

// app 内浏览器（扩展查词交给 app 的查词弹窗）：弹窗制卡经 subtitle-panel.js 的
// `fushiLookupMineContext` 取与上面「立即出卡」同一份请求体（`fushiImmediateMineRequest`）。
// 用户报「fushi 内浏览器的扩展制卡没有媒体」：app 内这条路此前根本不问页面。
test('共用拼装口：立即出卡站点给出与 mine 消息同一份 body', async () => {
  const { call, sent, windowObj } = load({
    mineContext: bilibiliContext(),
    frame: { base64: 'SU1H', width: 1920, height: 1080 },
  });
  const req = windowObj.fushiImmediateMineRequest('');
  assert.strictEqual(req.queue, false);
  await call('mineEntry', FIELDS);
  const { type, fields, ...msgBody } = sent[0];
  assert.strictEqual(type, 'mine');
  assert.deepStrictEqual({ ...req.body }, msgBody, '两个宿主同一份请求体，不许各拼各的');
});

test('共用拼装口：queue 档默认不出 body；forceImmediate（app 内无队列）照样带帧与时间窗', () => {
  const { windowObj } = load({
    mineContext: {
      window: { text: 'ユーチューブの字幕', startV: 1000, endV: 3000 },
      site: 'youtube', clip: { kind: 'youtube', id: 'yt1', mode: 'queue' },
      youtubeId: 'yt1', netflixId: null, mineAtV: 2000, documentTitle: '',
    },
    frame: { base64: 'SU1H' },
  });
  const queued = windowObj.fushiImmediateMineRequest('');
  assert.strictEqual(queued.queue, true);
  assert.strictEqual(queued.body, null);
  const forced = windowObj.fushiImmediateMineRequest('', { forceImmediate: true });
  assert.strictEqual(forced.body.screenshotBase64, 'SU1H');
  assert.strictEqual(forced.body.cueStartMs, 1000);
  assert.strictEqual(forced.body.clipStartMs, 800);
  assert.strictEqual(forced.body.clipEndMs, 3200);
  assert.strictEqual(forced.clip.kind, 'youtube', 'app 侧据 clip 身份按视频 id 直裁');
  assert.strictEqual('clipSourceKind' in forced.body, false, 'queue 档不冒充 immediate 可裁流');
});

test('普通网页框选区域截图：body 带 screenshotBase64 与 pageOrigin=true，且不采无关视频帧', async () => {
  const { call, sent, windowObj } = load({
    mineContext: {
      window: null, site: 'other', clip: null, pageOrigin: true,
      pageSentence: '这是普通网页正文里的一句例句。',
      youtubeId: null, netflixId: null, mineAtV: null, documentTitle: '',
    },
    frame: { base64: 'VklERU8=', width: 640, height: 360 },
    title: '普通文章页',
  });
  windowObj.fushiConfirmedRegion = () => 'UkVHSU9O';
  const req = windowObj.fushiImmediateMineRequest('');
  assert.strictEqual(req.queue, false);
  assert.strictEqual(req.body.screenshotBase64, 'UkVHSU9O');
  assert.strictEqual(req.body.pageOrigin, true);
  assert.strictEqual(req.body.sentence, '这是普通网页正文里的一句例句。');
  await call('mineEntry', FIELDS);
  assert.strictEqual(sent[0].screenshotBase64, 'UkVHSU9O');
  assert.strictEqual(sent[0].pageOrigin, true);
});

test('即时制卡成功但回带音频警告（如例句 TTS 失败）：toast 显示警告原因', async () => {
  const { call, toasts } = load({
    mineContext: {
      window: null, site: 'other', clip: null, pageOrigin: true,
      pageSentence: 'Example sentence.',
      youtubeId: null, netflixId: null, mineAtV: null, documentTitle: '',
    },
    mineResult: { ok: true, status: 200, data: { result: 'success', message: '语音服务不可用' } },
  });
  const ok = await call('mineEntry', FIELDS);
  assert.strictEqual(ok, true);
  assert.deepStrictEqual(toasts, ['✓ ' + FUSHI_T('mine_done') + '\n⚠ 语音服务不可用']);
});

// 立即出卡失败时说真实原因：此前一律「制卡失败」，密钥错、服务端没有卡可落都看不出来。
const HOST = { host: true, port: false, token: true };
const onServer = (o) => ({
  base: 'http://192.168.1.5:38765', port: 38765, manual: HOST, hostKind: 'server', target: 'server', reason: null, ...o,
});
for (const [name, mineResult, key, settings] of [
  ['服务端没有卡可落（404）', { ok: false, status: 404, data: null, connection: onServer({ state: 'connected' }) }, 'mine_err_404_server', false],
  ['服务端 Anki 没配好（notConfigured）', { ok: true, status: 200, data: { result: 'notConfigured' }, connection: onServer({ state: 'connected' }) }, 'mine_err_404_server', false],
  ['服务端凭据被吊销（401）', { ok: false, status: 401, data: null, connection: onServer({ state: 'unauthorized' }) }, 'conn_unauthorized_server', true],
  ['本机 app 密钥不对（401）', { ok: false, status: 401, data: null, connection: { state: 'unauthorized', target: 'auto' } }, 'mine_err_401', true],
  ['本机 app 的 Anki 没配好', { ok: true, status: 200, data: { result: 'notConfigured' }, connection: { state: 'connected', target: 'auto' } }, 'mine_unconfigured', false],
]) {
  test('立即出卡失败说原因：' + name, async () => {
    const { call, toasts, toastSettings } = load({ mineContext: bilibiliContext(), frame: null, mineResult });
    assert.strictEqual(await call('mineEntry', FIELDS), false);
    assert.deepStrictEqual(toasts, ['✗ ' + FUSHI_T(key)]);
    assert.deepStrictEqual(toastSettings, [settings]);
  });
}
