// 用户报「浏览器扩展查词不取所在句子」的行为守卫。
//
// 根因：制卡例句的来源过去全部绑在**字幕**上——多句合一草稿 / Netflix 字幕 DOM / 当前字幕行 /
// 弹窗内选区。在一篇普通文章上 Shift 悬停查词，前三级恒空、弹窗里也没选任何东西 → 卡上没有
// 例句。而句子一直就在页面 DOM 里：`vendor/selection.js` 带着一份与 app 阅读器同源的
// `getSentence(node, offset)`，扩展 manifest 装了它，却**从来没有任何代码调用过**
// （零调用，grep 可证）。查词命中的 (文本节点, 偏移) 在 content.js 手里，制卡时却没人拿它取句。
//
// 这里断言的是接线本身：
//   1) Shift 悬停查词后，fushiMineContext().pageSentence = 命中点所在的整句（惰性算一次并缓存）；
//   2) 该句真的落进 bridge-shim 发出的 /api/mine 消息的 sentence 字段（普通网页立即出卡那条路）；
//   3) 优先级不夺权：有字幕行 / 有弹窗内选区时，例句仍是原来那一级，页面句只在它们都空时兜底；
//   4) 每次查词都重算：换词后不得把上一个词的句子带过去；侧栏直发词（无页面锚点）取不到句。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const CONTENT = path.join(__dirname, 'content.js');
const BRIDGE = path.join(__dirname, 'bridge-shim.js');
const ADAPTERS = path.join(__dirname, 'subtitle-adapters.js');
const PROVIDERS = path.join(__dirname, 'subtitle-providers.js');
const POPUP_SIZE = path.join(__dirname, 'popup-size.js');
const DICT_MEDIA = path.join(__dirname, 'vendor', 'dict-media.js');

// 一段真实文章的最小替身：一个文本节点，两句话。getSentence 的桩按句末标点切句，与
// vendor/selection.js 的分隔符集合同语义（这里只需证明「宿主真的去调它了、拿对了锚点」）。
const ARTICLE = '昨日は雨だった。今日は世界がまぶしい。';
const ARTICLE_NODE = { textContent: ARTICLE, nodeType: 3 };

function sentenceAt(text, offset) {
  const enders = '。！？.!?\n';
  let start = offset;
  let end = offset;
  while (start > 0 && !enders.includes(text[start - 1])) start--;
  while (end < text.length && !enders.includes(text[end])) end++;
  return text.slice(start, Math.min(end + 1, text.length)).trim();
}

// content.js + bridge-shim.js 装进同一个受控 content-script 世界（真实运行时里它们本来就
// 同世界、同页面：manifest content_scripts 顺序是 bridge-shim → … → content）。
function loadWorld(opts) {
  const options = opts || {};
  const sent = [];
  const docListeners = Object.create(null);
  const dataset = {};
  const getSentenceCalls = [];
  const selection = {
    getCharacterAtPoint: () => ({
      node: ARTICLE_NODE,
      offset: options.offset === undefined ? 12 : options.offset,
    }),
    selectFromPosition: () => options.term || '世界',
    getSelectionRect: () => ({ x: 10, y: 10, width: 20, height: 16 }),
    highlightSelection: () => ({ x: 10, y: 10, width: 20, height: 16 }),
    clearSelection() {},
    getSentence: (node, offset) => {
      getSentenceCalls.push({ node, offset });
      if (options.sentence !== undefined) return options.sentence;
      return sentenceAt(String(node.textContent || ''), offset);
    },
  };
  const sandbox = {
    console: { log() {}, warn() {}, error() {} },
    setTimeout: () => 0,
    clearTimeout() {},
    setInterval: () => 0,
    clearInterval() {},
    URL,
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    performance: { now: () => 1000, timeOrigin: 1700000000000 },
    location: options.url ? new URL(options.url) : {
      hostname: 'example.com',
      href: 'https://example.com/a',
      pathname: '/a',
      origin: 'https://example.com',
      search: '',
    },
  };
  sandbox.document = {
    documentElement: { dataset, setAttribute() {} },
    head: { appendChild() {} },
    body: { appendChild() {}, style: {} },
    title: options.title === undefined ? '記事タイトル' : options.title,
    fullscreenElement: null,
    addEventListener: (t, fn) => { (docListeners[t] = docListeners[t] || []).push(fn); },
    getElementById: () => null,
    querySelector: () => null,
    querySelectorAll: () => [],
    createElement: () => ({
      style: {},
      dataset: {},
      classList: { add() {}, remove() {}, toggle() {} },
      addEventListener() {},
      removeEventListener() {},
      appendChild() {},
      setAttribute() {},
      remove() {},
      contains: () => false,
    }),
  };
  sandbox.chrome = {
    runtime: {
      id: 'test-ext-id',
      lastError: null,
      onMessage: { addListener() {} },
      sendMessage: (msg, cb) => {
        // bridge-shim 加载时的 dictMediaConfig 探测与制卡无关，滤掉免得占住 sent[0]。
        if (!msg || msg.type !== 'dictMediaConfig') sent.push(msg);
        const reply = msg && msg.type === 'lookup'
          ? { ok: true, data: { popupJson: '[]', result: { bestLength: 2 }, audioSources: [] } }
          : { ok: true, data: { result: 'success' } };
        if (typeof cb === 'function') cb(reply);
        return Promise.resolve(reply);
      },
    },
    storage: {
      local: {
        get: (_keys, cb) => { if (typeof cb === 'function') cb({}); return Promise.resolve({}); },
        set: async () => {},
      },
      onChanged: { addListener() {} },
    },
  };
  sandbox.window = {
    addEventListener() {},
    postMessage() {},
    innerWidth: 1200,
    innerHeight: 800,
    matchMedia: () => ({ matches: false }),
    fushiSelection: selection,
  };
  sandbox.window.window = sandbox.window;
  if (options.top) sandbox.window.top = options.top;
  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  // manifest content_scripts 的真实顺序（同一 isolated world 里这些脚本互相提供全局）。
  vm.runInContext(fs.readFileSync(BRIDGE, 'utf8'), sandbox, { filename: 'bridge-shim.js' });
  vm.runInContext(fs.readFileSync(ADAPTERS, 'utf8'), sandbox, { filename: 'subtitle-adapters.js' });
  vm.runInContext(fs.readFileSync(POPUP_SIZE, 'utf8'), sandbox, { filename: 'popup-size.js' });
  vm.runInContext(fs.readFileSync(DICT_MEDIA, 'utf8'), sandbox, { filename: 'vendor/dict-media.js' });
  vm.runInContext(fs.readFileSync(PROVIDERS, 'utf8'), sandbox, { filename: 'subtitle-providers.js' });
  vm.runInContext(fs.readFileSync(CONTENT, 'utf8'), sandbox, { filename: 'content.js' });

  return {
    sent,
    getSentenceCalls,
    windowObj: sandbox.window,
    // 在 content-script 世界里执行一段代码（改写站点 / 字幕轨相关的全局函数）。
    runInWorld: (code) => vm.runInContext(code, sandbox),
    hover: (x, y) => {
      const ev = {
        shiftKey: true,
        clientX: x === undefined ? 300 : x,
        clientY: y === undefined ? 400 : y,
        buttons: 0,
      };
      for (const fn of docListeners.mousemove || []) fn(ev);
    },
    mine: (fields) =>
      sandbox.window.flutter_inappwebview.callHandler('mineEntry', fields || FIELDS),
  };
}

const FIELDS = { expression: '世界', reading: 'せかい', popupSelectionText: '' };

test('普通网页 Shift 悬停查词后，制卡上下文带上命中点所在的整句', () => {
  const w = loadWorld();
  w.hover();
  assert.strictEqual(
    w.windowObj.fushiMineContext().pageSentence,
    '今日は世界がまぶしい。',
    '页面 DOM 里的句子没有被取出来——这正是用户报的「查词不取所在句子」');
});

test('该句真的落进 /api/mine 的 sentence 字段（普通网页立即出卡）', async () => {
  const w = loadWorld();
  w.hover();
  const ok = await w.mine();
  assert.strictEqual(ok, true);
  const mines = w.sent.filter((m) => m && m.type === 'mine');
  assert.strictEqual(mines.length, 1, '普通网页应立即出卡，不进批量队列');
  assert.strictEqual(mines[0].sentence, '今日は世界がまぶしい。', '卡上的例句仍是空的');
});

test('取句是惰性的：悬停本身不算句，要句子时才算，且同一次查词只算一次', async () => {
  const w = loadWorld();
  w.hover();
  assert.strictEqual(w.getSentenceCalls.length, 0,
    'Shift 悬停是每几像素一次的高频路径，不得在这里算句');
  w.windowObj.fushiMineContext();
  w.windowObj.fushiMineContext();
  await w.mine();
  assert.strictEqual(w.getSentenceCalls.length, 1, '同一次查词内取句结果必须缓存');
  assert.strictEqual(w.getSentenceCalls[0].offset, 12,
    '取句锚点必须是本次查词真正命中的字符偏移');
});

test('换词重查：不得把上一个词的句子带到下一张卡上', () => {
  const w = loadWorld();
  w.hover(300, 400);
  assert.strictEqual(w.windowObj.fushiMineContext().pageSentence, '今日は世界がまぶしい。');
  // 第二次查词命中前一句（偏移落在「昨日は雨だった。」内），词也换了 → 必须重算。
  w.windowObj.fushiSelection.getCharacterAtPoint = () => ({ node: ARTICLE_NODE, offset: 3 });
  w.windowObj.fushiSelection.selectFromPosition = () => '雨';
  w.hover(600, 500);
  assert.strictEqual(w.windowObj.fushiMineContext().pageSentence, '昨日は雨だった。',
    '页面句没有跟着查词刷新，卡上会出现上一个词的句子');
});

test('侧栏把词直接交回来（没有页面命中点）时取不到句，行为与改动前一致', () => {
  const w = loadWorld();
  w.hover();
  assert.ok(w.windowObj.fushiMineContext().pageSentence);
  w.windowObj.fushiShowLookupFromSidePanel('世界', null, 0.5);
  assert.strictEqual(w.windowObj.fushiMineContext().pageSentence, '',
    '无页面锚点时必须留空，不得拿上一次悬停的句子顶替');
});

test('无句末标点的超长块不入卡：宁可没有例句，也不塞一整段进 Anki 字段', () => {
  const w = loadWorld({ sentence: 'あ'.repeat(400) });
  w.hover();
  assert.strictEqual(w.windowObj.fushiMineContext().pageSentence, '',
    '整段无标点时应判定「这里没有可用的句子」');
});

test('BUG-6393：以句末标点收尾的长句（英文常超 200 字符）照样入卡', () => {
  const long = 'word '.repeat(60) + 'end.';
  const w = loadWorld({ sentence: long });
  w.hover();
  assert.strictEqual(w.windowObj.fushiMineContext().pageSentence, long);
  const runaway = loadWorld({ sentence: 'あ'.repeat(1200) + '。' });
  runaway.hover();
  assert.strictEqual(runaway.windowObj.fushiMineContext().pageSentence, '');
});

test('印地语长句（>200 UTF-16 码元）以天城文句号 । / ॥ 收尾时照样入卡，无句末标点时丢弃', () => {
  const base = 'यह एक लंबा हिंदी वाक्य है ';
  const withDanda = base.repeat(10) + 'समाप्त।';
  assert.ok(withDanda.length > 200, 'test fixture must exceed 200 UTF-16 code units');
  const w1 = loadWorld({ sentence: withDanda });
  w1.hover();
  assert.strictEqual(w1.windowObj.fushiMineContext().pageSentence, withDanda);

  const withDoubleDanda = base.repeat(10) + 'शांति॥';
  assert.ok(withDoubleDanda.length > 200);
  const w2 = loadWorld({ sentence: withDoubleDanda });
  w2.hover();
  assert.strictEqual(w2.windowObj.fushiMineContext().pageSentence, withDoubleDanda);

  const noPunct = base.repeat(10) + 'बिना विराम';
  assert.ok(noPunct.length > 200);
  const w3 = loadWorld({ sentence: noPunct });
  w3.hover();
  assert.strictEqual(w3.windowObj.fushiMineContext().pageSentence, '');
});

test('优先级不夺权：有当前字幕行时例句仍来自字幕轨', async () => {
  const w = loadWorld();
  w.hover();
  const real = w.windowObj.fushiMineContext;
  w.windowObj.fushiMineContext = () => Object.assign(real(), {
    pageOrigin: false, // 这个场景的命中点在字幕里（页面正文命中见下面的 pageOrigin 用例）
    window: { text: '正道ではなく邪道', startV: 61000, endV: 64500 },
    site: 'other',
    clip: null,
    youtubeId: null,
    netflixId: null,
    mineAtV: 62200,
  });
  await w.mine();
  const mines = w.sent.filter((m) => m && m.type === 'mine');
  assert.strictEqual(mines[0].sentence, '正道ではなく邪道',
    '页面句抢了字幕行的位置——字幕站点的例句必须保持原样');
});

test('优先级不夺权：用户在弹窗里选了释义文本时，那份显式选区优先', async () => {
  const w = loadWorld();
  w.hover();
  await w.mine(Object.assign({}, FIELDS, { popupSelectionText: '選んだテキスト' }));
  const mines = w.sent.filter((m) => m && m.type === 'mine');
  assert.strictEqual(mines[0].sentence, '選んだテキスト',
    '用户在弹窗内主动选的文本是显式意图，不得被自动取的页面句盖掉');
});

// ── 词在页面正文里（YouTube 评论区）而视频正有字幕 ──
// 用户报：YouTube 评论区选词制卡，「选择句子上下文」里的当前句是视频字幕，不是评论里所在的句子。
// 根因：制卡上下文的 window / 例句按「此刻播放到哪一句」取，不看词落在哪个区域。
const CUE_TEXT = 'はい、皆さん上海に着きました。もう本当';
function youtubeWorld(hitNode) {
  const w = loadWorld();
  w.windowObj.fushiSelection.getCharacterAtPoint = () => ({ node: hitNode, offset: 12 });
  w.runInWorld(`
    fushiSite = () => 'youtube';
    fushiFullTrackWindowAt = () => ({ text: ${JSON.stringify(CUE_TEXT)}, startV: 61000, endV: 64500 });
    fushiClipSource = () => ({ mode: 'queue', kind: 'youtube', id: 'abc' });
  `);
  return w;
}
// 命中点在站点原生字幕区域里的节点替身（closest 认 layerSel 这个字幕渲染层选择器）。
function captionNode(layerSel) {
  const sel0 = layerSel || '.ytp-caption-window-container';
  return {
    textContent: ARTICLE,
    nodeType: 3,
    parentElement: {
      nodeType: 1,
      closest: (sel) => (sel === sel0 ? {} : null),
    },
  };
}

test('评论区取词（有视频字幕）：当前句是页面所在句，不是视频字幕', () => {
  const w = youtubeWorld(ARTICLE_NODE);
  w.hover();
  const ctx = w.windowObj.fushiMineContext();
  assert.strictEqual(ctx.pageOrigin, true);
  assert.strictEqual(ctx.window, null, '页面正文里的词不该带上此刻的字幕行');
  assert.strictEqual(ctx.pageSentence, '今日は世界がまぶしい。');
  assert.strictEqual(ctx.primarySubtitle, '');
  assert.strictEqual(w.windowObj.fushiSentenceContextPreview({}).current, undefined,
    '调整上下文对话框不得拿视频字幕当「当前句」');
});

test('评论区取词制卡：/api/mine 例句是评论句，且不带字幕剪辑窗（即便站点是批量队列站）', async () => {
  const w = youtubeWorld(ARTICLE_NODE);
  w.hover();
  assert.strictEqual(await w.mine(), true);
  const mines = w.sent.filter((m) => m && m.type === 'mine');
  assert.strictEqual(mines.length, 1, '页面正文里的词应立即出卡，不进字幕批量队列');
  assert.strictEqual(mines[0].sentence, '今日は世界がまぶしい。');
  assert.strictEqual(mines[0].cueStartMs, undefined, '评论句不能配视频字幕的时间窗');
  assert.strictEqual(mines[0].clipSourceKind, undefined);
});

test('命中点在原生字幕区域里：仍取字幕行（页面区域判据不夺字幕的权）', () => {
  const w = youtubeWorld(captionNode());
  w.hover();
  const ctx = w.windowObj.fushiMineContext();
  assert.strictEqual(ctx.pageOrigin, false);
  assert.strictEqual(ctx.window.text, CUE_TEXT);
});

test('命中点在自绘字幕覆盖层里：仍取字幕行', () => {
  const w = youtubeWorld(ARTICLE_NODE);
  w.windowObj.fushiSubtitleOverlayContainsNode = (n) => n === ARTICLE_NODE;
  w.hover();
  assert.strictEqual(w.windowObj.fushiMineContext().pageOrigin, false);
});

test('命中点在 B 站自绘字幕层里（不在 DOM 采样表里的原生渲染层）：仍取字幕行', () => {
  const w = youtubeWorld(captionNode('.bilibili-player-video-subtitle'));
  w.hover();
  const ctx = w.windowObj.fushiMineContext();
  assert.strictEqual(ctx.pageOrigin, false, '区域判据与原生字幕渲染层登记必须是同一份');
  assert.strictEqual(ctx.window.text, CUE_TEXT);
});

test('先在评论区查词、再从 Side Panel 查词：上一次的页面锚点不得跟过来', () => {
  const w = youtubeWorld(ARTICLE_NODE);
  w.hover();
  assert.strictEqual(w.windowObj.fushiMineContext().pageOrigin, true);
  w.windowObj.fushiPrepareLookupFromSidePanel(null);
  const ctx = w.windowObj.fushiMineContext();
  assert.strictEqual(ctx.pageOrigin, false);
  assert.strictEqual(ctx.window.text, CUE_TEXT);
  assert.strictEqual(ctx.pageSentence, '', 'Side Panel 查词没有页面命中点，不得带上一个词的页面句');
});

// ── YouTube 直播聊天（反馈 Hy6kYN81-V，BUG-6479）：聊天 iframe 与弹出式聊天窗口 ──
// 一行聊天的时间 / 用户名 / 正文全是行内元素；网址里带 v 参数，曾被当成视频页。
const textNode = (text) => ({ nodeType: 3, textContent: text });
const elementNode = (tagName, childNodes, extra) => Object.assign(
  { nodeType: 1, tagName, childNodes: childNodes || [] }, extra);
function chatHit() {
  const hit = textNode('今日の配信も');
  const message = elementNode('SPAN', [
    hit,
    elementNode('IMG', [], { alt: '😊' }),
    elementNode('IMG', [], { alt: ':_memberStamp:' }),
    elementNode('A', [textNode('たのしい。\n最高')]),
  ]);
  hit.parentElement = { nodeType: 1, closest: (sel) => (sel === '#message' ? message : null) };
  return hit;
}
for (const url of [
  'https://www.youtube.com/live_chat?is_popout=1&v=abc123',
  'https://www.youtube.com/live_chat_replay?continuation=xyz&v=abc123',
]) {
  test('YouTube 聊天制卡：例句是整条消息，请求里没有任何视频音频 / 字幕 / 截图，也不入队 ' + url, async () => {
    const w = loadWorld({ url, sentence: '12:34 ユーザー名 今日の配信もたのしい。' });
    w.windowObj.fushiSelection.getCharacterAtPoint = () => ({ node: chatHit(), offset: 0 });
    // 就算本页此刻有字幕行和能截的视频帧，聊天词也不许带上。
    w.runInWorld(`
      fushiFullTrackWindowAt = () => ({ text: '動画の字幕', startV: 61000, endV: 64500 });
      fushiCaptureCurrentFrame = () => ({ base64: 'FRAME' });
      window.fushiSecondarySubtitle = () => 'video subtitle';
      window.__queued = 0;
      window.fushiEnqueue = async () => { window.__queued++; return { ok: true, count: 1 }; };
    `);
    w.hover();
    assert.strictEqual(await w.mine(), true);
    assert.strictEqual(w.windowObj.__queued, 0, '聊天词不进 YouTube 批量队列');
    const mines = w.sent.filter((m) => m && m.type === 'mine');
    assert.strictEqual(mines.length, 1);
    assert.deepStrictEqual(Object.keys(mines[0]).sort(), ['documentTitle', 'fields', 'sentence', 'sourceUrl', 'type']);
    assert.strictEqual(mines[0].sourceUrl, url);
    assert.strictEqual(mines[0].sentence, '今日の配信も😊たのしい。 最高');
  });

  test('YouTube 聊天页没有页面命中点（锚点丢失）时也不认作视频页 ' + url, () => {
    const w = loadWorld({ url });
    const ctx = w.windowObj.fushiMineContext();
    assert.strictEqual(ctx.clip, null);
    assert.strictEqual(ctx.youtubeId, null);
  });
}

test('子 frame 自己没有标题（聊天栏）：documentTitle 用所在页面的；跨源读不到就不发', async () => {
  const url = 'https://www.youtube.com/live_chat?continuation=x';
  const same = loadWorld({ url, title: '', top: { document: { title: '配信タイトル - YouTube' } } });
  same.hover();
  await same.mine();
  assert.strictEqual(same.sent.find((m) => m.type === 'mine').documentTitle, '配信タイトル - YouTube');
  const cross = loadWorld({ url, title: '', top: { get document() { throw new Error('cross-origin'); } } });
  cross.hover();
  await cross.mine();
  assert.ok(!('documentTitle' in cross.sent.find((m) => m.type === 'mine')));
});

test('聊天栏里命中点不在消息正文（用户名等）：退回通用取句；非聊天页的 #message 不受影响', () => {
  const chat = loadWorld({ url: 'https://www.youtube.com/live_chat?v=a', sentence: 'ユーザー名' });
  chat.hover();
  assert.strictEqual(chat.windowObj.fushiMineContext().pageSentence, 'ユーザー名');
  const other = loadWorld({ sentence: '通用取句。' });
  other.windowObj.fushiSelection.getCharacterAtPoint = () => ({ node: chatHit(), offset: 0 });
  other.hover();
  assert.strictEqual(other.windowObj.fushiMineContext().pageSentence, '通用取句。');
});
