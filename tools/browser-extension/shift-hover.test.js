const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// TODO-1132 回归守卫：浏览器扩展的「按住 Shift 悬停查词」是查词主路径。用户复诉「在浏览器按
// Shift 没反应」。历史上 5657c55d1（TODO-1132 v40）把发查词逻辑从 mousemove 处理器里抽成
// fushiSendLookup()，1219 P1-P3 又在 content.js 前后加了字幕拦截/面板脚本——任何一次重构都可能
// 悄悄把 mousemove→shiftKey→fushiSelection.selectFromPosition→chrome.runtime.sendMessage('lookup')
// 这条接线拆断而无人察觉（源码扫描守不住「是否真的被触发」）。这里在受控 vm 里真加载 content.js、
// 捕获它注册的 document mousemove 监听器、用带 shiftKey 的事件触发，断言最终真的发出了 lookup 消息。
// 只 stub 浏览器全局，不改 content.js；fushiSelection 用最小桩返回一个命中字与一个词。

const CONTENT = path.join(__dirname, 'content.js');

// BUG-1718：真实运行时（manifest content_scripts / side-panel.html）里 vendor/dict-media.js
// 恒在 content.js / side-panel.js 之前加载，后者依赖它导出的 applyFushiPopupCss 与
// installDictMediaPlaceholderResolver。测试沙箱必须照同样顺序装，否则跑的是一个真实
// 世界里不存在的、缺半个脚本集的环境。
const FUSHI_DICT_MEDIA = require('node:path').join(__dirname, 'vendor', 'dict-media.js');
function loadFushiDictMedia(ctx) {
  require('node:vm').runInContext(
    require('node:fs').readFileSync(FUSHI_DICT_MEDIA, 'utf8'), ctx,
    { filename: 'vendor/dict-media.js' });
}


// options.respond=false 模拟 MV3 background service worker 在消息在途时被系统终止：
// sendMessage 的回调永不触发（BUG-1024 死锁场景）。options 缺省保持历史行为（同步回调）。
function loadContentAndFireShift(options) {
  options = options || {};
  const respond = !options || options.respond !== false;
  const src = fs.readFileSync(CONTENT, 'utf8');
  const docListeners = Object.create(null);
  const winListeners = Object.create(null);
  const storageListeners = [];
  const sent = [];
  const dataset = {};
  const video = {
    paused: false,
    ended: false,
    isConnected: true,
    pauseCount: 0,
    playCount: 0,
    handlers: {},
    addEventListener(type, fn, opts) {
      (this.handlers[type] = this.handlers[type] || []).push({ fn, once: !!(opts && opts.once) });
    },
    removeEventListener() {},
    emit(type) {
      const hs = this.handlers[type] || [];
      this.handlers[type] = hs.filter((h) => !h.once);
      for (const h of hs) h.fn();
    },
    pause() { this.paused = true; this.pauseCount++; },
    play() {
      this.paused = false;
      this.playCount++;
      this.emit('play');
      return { catch() {} };
    },
  };
  // 可控时钟：BUG-1024 的在途闸超时兜底按 Date.now() 判定，测试需要推进虚拟时间。
  const nowRef = { value: 1000000 };
  const RealDate = Date;
  function FakeDate(...args) {
    return new RealDate(...args);
  }
  FakeDate.now = () => nowRef.value;
  FakeDate.prototype = RealDate.prototype;
  // 计时器只记录不自动触发（反馈 L4Vhk0hOjM 的扫描延迟要逐个检查 / 手动触发）；
  // 句柄从 1 起，clearTimeout 标记作废。
  const timers = [];
  const docElListeners = Object.create(null);

  const sandbox = {
    Date: FakeDate,
    console: { log() {}, warn() {}, error() {} },
    setTimeout: (fn, ms) => { timers.push({ fn, ms, cleared: false }); return timers.length; },
    clearTimeout: (id) => { if (timers[id - 1]) timers[id - 1].cleared = true; },
    URL,
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    // content.js 的查词耗时埋点用 performance.now() / performance.timeOrigin；真实内容脚本
    // 里这个全局一定存在，手写的 sandbox 得补上。给固定值即可——这些用例断言的是行为，
    // 不是真实耗时，不该依赖真实时钟。
    performance: { now() { return 1000; }, timeOrigin: 1700000000000 },
    location: {
      hostname: 'example.com',
      href: 'https://example.com/page',
      pathname: '/page',
    },
  };
  sandbox.document = {
    documentElement: {
      dataset,
      setAttribute() {},
      addEventListener: (t, fn) => { (docElListeners[t] = docElListeners[t] || []).push(fn); },
    },
    body: { appendChild() {} },
    fullscreenElement: null,
    addEventListener: (t, fn) => {
      (docListeners[t] = docListeners[t] || []).push(fn);
    },
    getElementById: () => null,
    querySelector: (selector) => selector === 'video' ? video : null,
    querySelectorAll: (selector) => selector === 'video' ? [video] : [],
    createElement: () => ({
      style: {},
      addEventListener() {},
      removeEventListener() {},
      appendChild() {},
      setAttribute() {},
      remove() {},
      contains: () => false,
      classList: { add() {} },
    }),
  };
  sandbox.chrome = {
    runtime: {
      id: 'test-ext-id',
      lastError: null,
      onMessage: { addListener() {} },
      sendMessage: (msg, cb) => {
        sent.push(msg);
        if (cb && respond) {
          cb(options.response !== undefined ? options.response : {
            ok: true,
            data: { popupJson: '[]', result: { bestLength: 2 }, audioSources: [] },
          });
        }
      },
    },
    storage: {
      local: {
        get: (_keys, cb) => {
          const saved = options.stored || {};
          if (typeof cb === 'function') cb(saved);
          return Promise.resolve(saved);
        },
        set: async () => {},
      },
      onChanged: { addListener: (fn) => storageListeners.push(fn) },
    },
  };
  sandbox.window = {
    addEventListener: (t, fn) => {
      (winListeners[t] = winListeners[t] || []).push(fn);
    },
    innerWidth: 1200,
    innerHeight: 800,
    // 与 Flutter app 同款 vendor/selection.js 的最小行为桩：命中一个字、扩成一个词。
    fushiSelection: {
      getCharacterAtPoint: () => ({ node: { textContent: '世界です', nodeType: 3 }, offset: 0 }),
      // options.selection：模拟真 selection.js 选词后留下的 selection（含 rubyReadings）。
      selection: null,
      selectFromPosition(node, offset, maxLength) {
        if (options.selectFromPosition) return options.selectFromPosition(node, offset, maxLength);
        if (options.selection) {
          this.selection = options.selection;
          return options.selection.text;
        }
        return '世界';
      },
      getSelectionRect: () => ({ x: 100, y: 100, width: 20, height: 16 }),
      highlightSelection: () => ({ x: 100, y: 100, width: 20, height: 16 }),
      clearSelection() {},
    },
  };
  sandbox.window.window = sandbox.window;

  sandbox.FUSHI_SETTINGS_MANIFEST = require('./settings-manifest.js');
  vm.createContext(sandbox);
  loadFushiDictMedia(sandbox);
  vm.runInContext(src, sandbox, { filename: 'content.js' });

  return {
    docListeners,
    winListeners,
    sent,
    dataset,
    nowRef,
    video,
    windowObj: sandbox.window,
    storageListeners,
    timers,
    docElListeners,
  };
}

test('content.js 在加载时注册了顶层 document mousemove 监听器', () => {
  const { docListeners } = loadContentAndFireShift();
  assert.ok(
    docListeners.mousemove && docListeners.mousemove.length >= 1,
    'content.js 未注册 mousemove 监听器：Shift 悬停查词永远不会触发',
  );
});

test('Shift + mousemove 命中日文时真的发出 lookup 查词消息', () => {
  const { docListeners, sent, dataset } = loadContentAndFireShift();
  const ev = { shiftKey: true, clientX: 300, clientY: 400 };
  for (const fn of docListeners.mousemove) fn(ev);

  assert.strictEqual(dataset.fushiTerm, '世界', 'mousemove 未把命中的词写进诊断 dataset');
  const lookups = sent.filter((m) => m && m.type === 'lookup');
  assert.strictEqual(lookups.length, 1, 'Shift 悬停未发出恰好一次 lookup 查词');
  assert.strictEqual(lookups[0].term, '世界', 'lookup 携带的词不对');
});

// BUG-5485 回归守卫：YouTube 字幕 Shift 悬停 procrastination 不出弹窗。content.js 把取词上限写死
// 成 12，selectFromPosition 前向扫描到 12 个字就停，发给 app 的是 procrastinat——引擎查无此词，
// 弹窗不出。取词上限不是扫描窗口：窗口由 app 的「扫描长度」设置（FushiDicts.scanLength，上限
// 32）在引擎侧切，宿主只管给足文本（app 阅读器 / 内置浏览器都传 400）。桩按真 selection.js 的
// 前向扫描语义从命中处取 maxLength 个字，断言长英文词整词送达、且上限不低于扫描长度设置的上限。
test('Shift 悬停长英文词：整词交给 app，不被取词上限截断（BUG-5485）', () => {
  const caption = 'of procrastination day after day.';
  const maxLengths = [];
  const h = loadContentAndFireShift({
    selectFromPosition(_node, _offset, maxLength) {
      maxLengths.push(maxLength);
      const start = caption.indexOf('procrastination');
      return caption.slice(start, start + maxLength);
    },
  });
  fireShiftLookup(h.docListeners, 300, 400);
  const lookups = h.sent.filter((m) => m && m.type === 'lookup');
  assert.strictEqual(lookups.length, 1, 'Shift 悬停未发出恰好一次 lookup 查词');
  assert.ok(
    lookups[0].term.startsWith('procrastination'),
    `发给 app 的词被截断：${JSON.stringify(lookups[0].term)}`,
  );
  // FushiDicts.maxScanLength = 32：用户把扫描长度调到最大时扩展也不能先截掉。
  assert.ok(maxLengths.length === 1 && maxLengths[0] >= 32,
    `取词上限 ${maxLengths[0]} 小于扫描长度设置上限 32`);
});

test('未按 Shift 的 mousemove 不发查词（不刷爆服务器）', () => {
  const { docListeners, sent } = loadContentAndFireShift();
  const ev = { shiftKey: false, clientX: 300, clientY: 400 };
  for (const fn of docListeners.mousemove) fn(ev);
  assert.strictEqual(
    sent.filter((m) => m && m.type === 'lookup').length,
    0,
    '未按 Shift 也发了查词',
  );
});

// 设置页「Shift 悬停查词」开关（storage.shiftHoverLookup）：显式 false 时 Shift 悬停整条入口
// 不发查词、也不动原生选区；其它查词入口（悬浮字幕自动查词）不受影响；onChanged 热切换。
test('shiftHoverLookup=false 时 Shift 悬停不发查词，悬浮字幕自动查词照常', () => {
  const h = loadContentAndFireShift({ stored: { shiftHoverLookup: false } });
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(
    h.sent.filter((m) => m && m.type === 'lookup').length,
    0,
    '关掉 Shift 悬停查词后仍发了查词',
  );
  h.windowObj.fushiLookupAtPoint(300, 400, { startMs: 0, endMs: 1000, text: '世界です' }, { auto: true });
  assert.strictEqual(
    h.sent.filter((m) => m && m.type === 'lookup').length,
    1,
    '关掉 Shift 悬停查词不得连带关掉悬浮字幕自动查词',
  );
});

test('shiftHoverLookup 经 storage.onChanged 热切换，无需刷新页面', () => {
  const h = loadContentAndFireShift();
  const lookups = () => h.sent.filter((m) => m && m.type === 'lookup').length;
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(lookups(), 1, '默认应开启 Shift 悬停查词');

  for (const listener of h.storageListeners) {
    listener({ shiftHoverLookup: { newValue: false } }, 'local');
  }
  h.nowRef.value += 60000; // 越过在途闸截止时间，排除防洪干扰
  fireShiftLookup(h.docListeners, 500, 600);
  assert.strictEqual(lookups(), 1, '热关闭后不得再发 Shift 查词');

  for (const listener of h.storageListeners) {
    listener({ shiftHoverLookup: { newValue: true } }, 'local');
  }
  h.nowRef.value += 60000;
  fireShiftLookup(h.docListeners, 700, 650);
  assert.strictEqual(lookups(), 2, '热开启后应恢复 Shift 查词');
});

test('查词时暂停默认开启（对齐 app TODO-1108）；显式关闭后不暂停', () => {
  const on = loadContentAndFireShift();
  for (const fn of on.docListeners.mousemove) {
    fn({ shiftKey: true, clientX: 300, clientY: 400 });
  }
  assert.strictEqual(on.video.pauseCount, 1, '默认开启：发起查词应暂停正在播放的视频');

  const off = loadContentAndFireShift({ stored: { subtitlePauseOnLookup: false } });
  for (const fn of off.docListeners.mousemove) {
    fn({ shiftKey: true, clientX: 300, clientY: 400 });
  }
  assert.strictEqual(off.video.pauseCount, 0, '显式关闭时查词不得暂停视频');
});

test('关闭查词弹窗后自动恢复由查词暂停的视频', () => {
  const h = loadContentAndFireShift();
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(h.video.pauseCount, 1, '查词应先暂停视频');
  assert.strictEqual(h.video.paused, true);
  // 点弹窗外关窗（mousedown 命中 host 之外）→ fushiRemoveContainer → 恢复播放。
  for (const fn of h.docListeners.mousedown || []) fn({ target: {} });
  assert.strictEqual(h.video.playCount, 1, '关窗必须恢复由查词暂停的视频');
  assert.strictEqual(h.video.paused, false);
  // 再关一次（无在场弹窗）不得重复 play。
  for (const fn of h.docListeners.mousedown || []) fn({ target: {} });
  assert.strictEqual(h.video.playCount, 1, '无查词暂停在场时不得重复 play');
});

test('用户自己暂停的视频不因关闭查词弹窗被播放', () => {
  const h = loadContentAndFireShift();
  h.video.paused = true; // 查词前用户已手动暂停
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(h.video.pauseCount, 0, '没有正在播放的视频就没有可暂停的');
  for (const fn of h.docListeners.mousedown || []) fn({ target: {} });
  assert.strictEqual(h.video.playCount, 0, '用户自己暂停的视频绝不被自动播放');
  assert.strictEqual(h.video.paused, true);
});

test('查词暂停后用户手动播放又手动暂停：关窗不得把用户的暂停顶掉', () => {
  const h = loadContentAndFireShift();
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(h.video.paused, true, '查词先暂停');
  // 用户手动点播放（play 事件收回控制权），随后又手动暂停。
  h.video.paused = false;
  h.video.emit('play');
  h.video.paused = true;
  for (const fn of h.docListeners.mousedown || []) fn({ target: {} });
  assert.strictEqual(h.video.playCount, 0, '用户收回控制权后关窗绝不自动播放');
  assert.strictEqual(h.video.paused, true);
});

test('查词暂停后用户手动播放：页面弹窗关闭并广播 fushiLookupDismiss 给 Side Panel', () => {
  const h = loadContentAndFireShift();
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(h.video.paused, true, '查词先暂停');
  // 用户手动点播放：关浮层 + 广播 dismiss。
  h.video.paused = false;
  h.video.emit('play');
  const dismiss = h.sent.filter((m) => m && m.type === 'fushiLookupDismiss');
  assert.strictEqual(dismiss.length, 1, '手动播放必须广播 dismiss（Side Panel 靠它关面板）');
  // 弹窗已随手动播放关闭：再点外部不得再有任何 play 动作。
  for (const fn of h.docListeners.mousedown || []) fn({ target: {} });
  assert.strictEqual(h.video.playCount, 0, '手动播放后扩展不得再碰播放状态');
});

test('查词失败（无弹窗可关）时立即恢复被查词暂停的视频，暂停不得没有出口', () => {
  const h = loadContentAndFireShift({ response: { ok: false, error: 'ECONNREFUSED' } });
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(h.video.pauseCount, 1, '发起查词先暂停');
  assert.strictEqual(h.video.playCount, 1, '失败且无在场弹窗必须立即恢复播放');
  assert.strictEqual(h.video.paused, false);
});

test('查词暂停兼容旧 subtitleHoverPause，但新键显式 false 优先', () => {
  const legacy = loadContentAndFireShift({ stored: { subtitleHoverPause: true } });
  for (const fn of legacy.docListeners.mousemove) {
    fn({ shiftKey: true, clientX: 300, clientY: 400 });
  }
  assert.strictEqual(legacy.video.pauseCount, 1, '旧开关为 true 的用户升级后应保留选择');

  const overridden = loadContentAndFireShift({
    stored: { subtitleHoverPause: true, subtitlePauseOnLookup: false },
  });
  for (const fn of overridden.docListeners.mousemove) {
    fn({ shiftKey: true, clientX: 300, clientY: 400 });
  }
  assert.strictEqual(overridden.video.pauseCount, 0, '新键显式 false 必须覆盖旧 true');

  const legacyOff = loadContentAndFireShift({ stored: { subtitleHoverPause: false } });
  for (const fn of legacyOff.docListeners.mousemove) {
    fn({ shiftKey: true, clientX: 300, clientY: 400 });
  }
  assert.strictEqual(legacyOff.video.pauseCount, 0, '旧键显式 false 必须压过新默认开启');
});

test('查词暂停经 storage.onChanged 热更新启停，无需刷新页面', () => {
  const h = loadContentAndFireShift({
    stored: { subtitlePauseOnLookup: false },
  });
  assert.ok(h.storageListeners.length > 0, 'content.js 应注册 storage.onChanged');

  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(h.video.pauseCount, 0, '初始关闭时不得暂停');

  for (const listener of h.storageListeners) {
    listener({ subtitlePauseOnLookup: { newValue: true } }, 'local');
  }
  fireShiftLookup(h.docListeners, 500, 600);
  assert.strictEqual(h.video.pauseCount, 1, '热更新开启后下一次查词必须暂停');

  for (const listener of h.storageListeners) {
    listener({ subtitlePauseOnLookup: { newValue: false } }, 'local');
  }
  fireShiftLookup(h.docListeners, 700, 650);
  assert.strictEqual(h.video.pauseCount, 1, '热更新关闭后不得继续暂停');
});

test('悬浮字幕自动查词复用同词去重，移开复位后可重查', () => {
  const h = loadContentAndFireShift();
  const cue = { startMs: 1000, endMs: 2000, text: '世界です' };
  h.windowObj.fushiLookupAtPoint(300, 400, cue, { auto: true });
  h.windowObj.fushiLookupAtPoint(310, 400, cue, { auto: true });
  assert.strictEqual(
    h.sent.filter((m) => m && m.type === 'lookup').length,
    1,
    '同一句同一词的自动悬停不得重复发请求',
  );
  h.windowObj.fushiResetAutoLookupDedupe();
  h.windowObj.fushiLookupAtPoint(310, 400, cue, { auto: true });
  assert.strictEqual(
    h.sent.filter((m) => m && m.type === 'lookup').length,
    2,
    '移开复位后再次悬停同词应可重新查词',
  );
});

// BUG-1024 回归守卫：在途闸（fushiPending）过去是裸 bool，只在 sendMessage 回调里复位。
// MV3 background service worker 若在消息在途时被系统终止，回调永不触发 → fushiPending
// 永久停在 true → 此后所有 Shift 悬停被在途闸整条吞掉（用户报「Shift 查词弹窗不敏感」）。
// 这两条锁死：① 超过截止时间必须放行新查词（死锁不可复活）；② 截止时间内仍然拦截（防洪不退化）。
function fireShiftLookup(docListeners, x, y) {
  // 先松开 Shift：复位同词去重（fushiLastTerm=''），使同一个桩词可以再次触发查词。
  for (const fn of docListeners.mousemove) fn({ shiftKey: false, clientX: x, clientY: y });
  for (const fn of docListeners.mousemove) fn({ shiftKey: true, clientX: x, clientY: y });
}

test('BUG-1024 回调永不触发时，超过截止时间必须放行后续 Shift 查词（在途闸不得永久死锁）', () => {
  const { docListeners, sent, nowRef } = loadContentAndFireShift({ respond: false });

  fireShiftLookup(docListeners, 300, 400);
  assert.strictEqual(
    sent.filter((m) => m && m.type === 'lookup').length,
    1,
    '第一次 Shift 悬停应发出查词',
  );

  // worker 被杀，回调永不来；虚拟时间推过在途闸截止时间。
  nowRef.value += 5000;
  fireShiftLookup(docListeners, 500, 600);

  assert.strictEqual(
    sent.filter((m) => m && m.type === 'lookup').length,
    2,
    '在途闸超时后仍不放行 = 永久死锁复活：Shift 悬停查词将彻底失灵',
  );
});

test('BUG-1024 截止时间内仍拦截在途重复查词（防洪未退化）', () => {
  const { docListeners, sent, nowRef } = loadContentAndFireShift({ respond: false });

  fireShiftLookup(docListeners, 300, 400);
  nowRef.value += 100; // 远小于截止时间
  fireShiftLookup(docListeners, 500, 600);

  assert.strictEqual(
    sent.filter((m) => m && m.type === 'lookup').length,
    1,
    '截止时间内不应放行第二次查词（在途闸防洪失效）',
  );
});

// 原文自带振假名随查词带给 app（selection.js 选词后把 `[{s,e,r}]` 放在
// fushiSelection.selection.rubyReadings，以 selection.text 为坐标系）。只用来源自带的读音。
test('Shift 悬停：选区带 rubyReadings 时 lookup 消息携带 ruby（对齐到 term）', () => {
  const h = loadContentAndFireShift({
    selection: { text: '忙しい', rubyReadings: [{ s: 0, e: 1, r: 'せわ' }] },
  });
  fireShiftLookup(h.docListeners, 300, 400);
  const lookups = h.sent.filter((m) => m && m.type === 'lookup');
  assert.strictEqual(lookups.length, 1);
  assert.strictEqual(lookups[0].term, '忙しい');
  assert.deepStrictEqual(JSON.parse(JSON.stringify(lookups[0].ruby)), [{ s: 0, e: 1, r: 'せわ' }]);
});

// 同词去重的「同词」= 词 + 原文振假名：同写作「忙しい」，一处 ruby 标「せわ」、一处没有，
// 引擎排出的候选不同，不能被当成「还在同一个词上」吞掉。
test('Shift 悬停同词去重把 ruby 算进身份：同字不同 ruby 重查，同字同 ruby 仍去重', () => {
  const options = {
    selection: { text: '忙しい', rubyReadings: [{ s: 0, e: 1, r: 'せわ' }] },
  };
  const h = loadContentAndFireShift(options);
  const lookups = () => h.sent.filter((m) => m && m.type === 'lookup');
  const hover = (x) => {
    for (const fn of h.docListeners.mousemove) fn({ shiftKey: true, clientX: x, clientY: 400 });
  };
  hover(300);
  assert.strictEqual(lookups().length, 1);

  // 同一个字、同一组 ruby：仍是同一个查词身份，不重发。
  hover(340);
  assert.strictEqual(lookups().length, 1, '同字同 ruby 必须继续去重');

  // 移到另一处没有 ruby 的「忙しい」：查词身份变了，必须重查。
  options.selection = { text: '忙しい' };
  hover(380);
  assert.strictEqual(lookups().length, 2, '同字不同 ruby 被当成同词吞掉，读音排序失效');
  assert.ok(!('ruby' in lookups()[1]));

  // 再回到带「せわ」的那处：又换了身份，照样重查。
  options.selection = { text: '忙しい', rubyReadings: [{ s: 0, e: 1, r: 'せわ' }] };
  hover(420);
  assert.strictEqual(lookups().length, 3);
  assert.deepStrictEqual(JSON.parse(JSON.stringify(lookups()[2].ruby)), [{ s: 0, e: 1, r: 'せわ' }]);
});

test('fushiLookupKey：无 ruby 时等于词本身（旧去重语义不变），有 ruby 时带上区间与读音', () => {
  const { windowObj } = loadContentAndFireShift();
  assert.strictEqual(windowObj.fushiLookupKey('忙しい', null), '忙しい');
  assert.strictEqual(windowObj.fushiLookupKey('忙しい', []), '忙しい');
  assert.notStrictEqual(
    windowObj.fushiLookupKey('忙しい', [{ s: 0, e: 1, r: 'せわ' }]),
    windowObj.fushiLookupKey('忙しい', [{ s: 0, e: 1, r: 'いそが' }]),
  );
});

test('没有 rubyReadings / 空数组 时 lookup 消息不带 ruby 字段（旧消息形态不变）', () => {
  for (const selection of [{ text: '忙しい' }, { text: '忙しい', rubyReadings: [] }]) {
    const h = loadContentAndFireShift({ selection });
    fireShiftLookup(h.docListeners, 300, 400);
    const lookups = h.sent.filter((m) => m && m.type === 'lookup');
    assert.strictEqual(lookups.length, 1);
    assert.ok(!('ruby' in lookups[0]), 'ruby 为空时不得出现在消息里');
  }
});

test('点击查词（fushiLookupAtPoint）同样携带 ruby', () => {
  const h = loadContentAndFireShift({
    selection: { text: '忙しい', rubyReadings: [{ s: 0, e: 1, r: 'せわ' }] },
  });
  h.windowObj.fushiLookupAtPoint(300, 400, null);
  const lookups = h.sent.filter((m) => m && m.type === 'lookup');
  assert.strictEqual(lookups.length, 1);
  assert.deepStrictEqual(JSON.parse(JSON.stringify(lookups[0].ruby)), [{ s: 0, e: 1, r: 'せわ' }]);
});

test('fushiAlignLookupRuby：按裁掉的句首空白平移，越界 / 畸形丢弃，term 不是原文前缀整份不用', () => {
  const { windowObj } = loadContentAndFireShift();
  const align = (raw, term, ruby) => {
    const out = windowObj.fushiAlignLookupRuby(raw, term, ruby);
    return out === null ? null : JSON.parse(JSON.stringify(out));
  };
  assert.deepStrictEqual(align('  忙しい', '忙しい', [{ s: 2, e: 3, r: ' せわ ' }]), [{ s: 0, e: 1, r: 'せわ' }]);
  // term 被截短：落在截掉部分的段丢弃。
  assert.deepStrictEqual(
    align('忙しい日々', '忙しい', [{ s: 0, e: 1, r: 'せわ' }, { s: 3, e: 5, r: 'ひび' }]),
    [{ s: 0, e: 1, r: 'せわ' }],
  );
  assert.strictEqual(align('忙しい', '忙しい', [{ s: 0, e: 0, r: 'x' }, { s: 'a', e: 1, r: 'x' }, { s: 0, e: 1, r: '' }, null]), null);
  assert.strictEqual(align('忙しい', '楽しい', [{ s: 0, e: 1, r: 'せわ' }]), null);
  assert.strictEqual(align('忙しい', '忙しい', undefined), null);
});

test('侧栏把词交回页面：ruby 按侧栏 term 的 trim 对齐后随 lookup 发出', () => {
  const h = loadContentAndFireShift();
  h.windowObj.fushiShowLookupFromSidePanel(' 忙しい ', null, 0, [{ s: 1, e: 2, r: 'せわ' }]);
  const lookups = h.sent.filter((m) => m && m.type === 'lookup');
  assert.strictEqual(lookups.length, 1);
  assert.strictEqual(lookups[0].term, '忙しい');
  assert.deepStrictEqual(JSON.parse(JSON.stringify(lookups[0].ruby)), [{ s: 0, e: 1, r: 'せわ' }]);
});

// 反馈 pBDjgW3T4v：鼠标已经停在词上时直接按 Shift 要立即查词，不要求再晃一下鼠标（对齐
// Yomitan / Hachidori 的 modifier-on-keydown）。keydown 用 window 捕获阶段 mousemove 记下的
// 最后指针位置，绕过 4px 位移阈值，其余门控与 mousemove 入口共用。
function movePointer(h, x, y) {
  for (const fn of h.winListeners.mousemove || []) fn({ clientX: x, clientY: y, target: {} });
  for (const fn of h.docListeners.mousemove) fn({ shiftKey: false, clientX: x, clientY: y, buttons: 0 });
}
function pressShift(h, extra) {
  const ev = Object.assign({ key: 'Shift', shiftKey: true, repeat: false, target: {} }, extra || {});
  for (const fn of h.docListeners.keydown || []) fn(ev);
}
function releaseShift(h) {
  for (const fn of h.docListeners.keyup || []) fn({ key: 'Shift', shiftKey: false, target: {} });
}
const shiftLookups = (h) => h.sent.filter((m) => m && m.type === 'lookup');

test('pBDjgW3T4v 鼠标静止按下 Shift：用最后指针位置立即查词', () => {
  const h = loadContentAndFireShift();
  movePointer(h, 300, 400);
  assert.strictEqual(shiftLookups(h).length, 0, '不按 Shift 移动不查词');
  pressShift(h);
  assert.strictEqual(shiftLookups(h).length, 1, '静止按 Shift 必须立即发出查词');
  assert.strictEqual(shiftLookups(h)[0].term, '世界');
  assert.strictEqual(h.dataset.fushiMove, '300,400', '必须用最后已知的指针坐标扫');
});

test('pBDjgW3T4v 按住 Shift 的自动连发不重复查；松开再按同词可重查', () => {
  const h = loadContentAndFireShift();
  movePointer(h, 300, 400);
  pressShift(h);
  h.nowRef.value += 60000; // 越过在途闸截止时间，只看去重 / repeat 门控
  pressShift(h, { repeat: true });
  assert.strictEqual(shiftLookups(h).length, 1, 'keydown 自动连发不得重复查词');
  pressShift(h);
  assert.strictEqual(shiftLookups(h).length, 1, '没松开 Shift 时同词去重仍生效');
  releaseShift(h);
  pressShift(h);
  assert.strictEqual(shiftLookups(h).length, 2, '松开 Shift 必须复位同词去重，鼠标不动再按可重查');
});

test('pBDjgW3T4v 没见过指针 / 焦点在输入框 / 组合键 / 总开关关闭时按 Shift 不查词', () => {
  const fresh = loadContentAndFireShift();
  pressShift(fresh);
  assert.strictEqual(shiftLookups(fresh).length, 0, '没有已知指针位置不得扫');

  const editing = loadContentAndFireShift();
  movePointer(editing, 300, 400);
  pressShift(editing, { target: { nodeType: 1, tagName: 'INPUT', parentElement: null } });
  pressShift(editing, {
    target: { nodeType: 1, tagName: 'DIV', isContentEditable: true, parentElement: null },
  });
  assert.strictEqual(shiftLookups(editing).length, 0, '在输入框里按 Shift（打大写）不得查词');

  const combo = loadContentAndFireShift();
  movePointer(combo, 300, 400);
  pressShift(combo, { ctrlKey: true });
  pressShift(combo, { key: 'a' });
  assert.strictEqual(shiftLookups(combo).length, 0, 'Ctrl+Shift 组合键 / 非 Shift 键不得查词');

  const off = loadContentAndFireShift({ stored: { shiftHoverLookup: false } });
  movePointer(off, 300, 400);
  pressShift(off);
  assert.strictEqual(shiftLookups(off).length, 0, '关掉 Shift 悬停查词后按 Shift 也不得查词');
});

test('pBDjgW3T4v 在途期间按 Shift 记为待补查，不另发请求', () => {
  const h = loadContentAndFireShift({ respond: false });
  fireShiftLookup(h.docListeners, 300, 400);
  assert.strictEqual(shiftLookups(h).length, 1);
  movePointer(h, 500, 600);
  h.nowRef.value += 100;
  pressShift(h);
  assert.strictEqual(shiftLookups(h).length, 1, '在途闸必须同样拦住 keydown 入口');
});

// ── 反馈 ulS75hVkAK：悬停查词的触发键可在设置里换（storage.scanModifier，对齐 Yomitan scan modifier）──
test('scanModifier=ctrl：Ctrl 悬停 / 静止按 Ctrl 查词，Shift 不再触发', () => {
  const h = loadContentAndFireShift({ stored: { scanModifier: 'ctrl' } });
  for (const fn of h.docListeners.mousemove) fn({ shiftKey: true, clientX: 300, clientY: 400, buttons: 0 });
  assert.strictEqual(shiftLookups(h).length, 0, '换成 Ctrl 后 Shift 悬停不得查词');
  for (const fn of h.docListeners.mousemove) fn({ ctrlKey: true, clientX: 300, clientY: 400, buttons: 0 });
  assert.strictEqual(shiftLookups(h).length, 1, 'Ctrl 悬停必须查词');

  const k = loadContentAndFireShift({ stored: { scanModifier: 'ctrl' } });
  movePointer(k, 300, 400);
  pressShift(k);
  assert.strictEqual(shiftLookups(k).length, 0, '静止按 Shift 不查（触发键是 Ctrl）');
  pressShift(k, { key: 'Control', shiftKey: false, ctrlKey: true });
  assert.strictEqual(shiftLookups(k).length, 1, '静止按 Ctrl 立即查词');
  k.nowRef.value += 60000;
  for (const fn of k.docListeners.keyup || []) fn({ key: 'Control', ctrlKey: false, target: {} });
  pressShift(k, { key: 'Control', shiftKey: true, ctrlKey: true });
  assert.strictEqual(shiftLookups(k).length, 1, 'Ctrl+Shift 组合不算查词');
  pressShift(k, { key: 'Control', shiftKey: false, ctrlKey: true });
  assert.strictEqual(shiftLookups(k).length, 2, '松开 Ctrl 复位同词去重，再按可重查');
});

test('scanModifier=none：不按键悬停即查词；没有可按的键（keydown 不触发）', () => {
  const h = loadContentAndFireShift({ stored: { scanModifier: 'none' } });
  for (const fn of h.docListeners.mousemove) fn({ clientX: 300, clientY: 400, buttons: 0 });
  assert.strictEqual(shiftLookups(h).length, 1);
  const k = loadContentAndFireShift({ stored: { scanModifier: 'none' } });
  for (const fn of k.winListeners.mousemove || []) fn({ clientX: 300, clientY: 400, target: {} });
  pressShift(k);
  assert.strictEqual(shiftLookups(k).length, 0);
});

test('scanModifier 经 storage.onChanged 热切换；未知值回落 Shift', () => {
  const h = loadContentAndFireShift();
  for (const listener of h.storageListeners) listener({ scanModifier: { newValue: 'alt' } }, 'local');
  for (const fn of h.docListeners.mousemove) fn({ shiftKey: true, clientX: 300, clientY: 400, buttons: 0 });
  assert.strictEqual(shiftLookups(h).length, 0);
  for (const fn of h.docListeners.mousemove) fn({ altKey: true, clientX: 300, clientY: 400, buttons: 0 });
  assert.strictEqual(shiftLookups(h).length, 1);

  const bogus = loadContentAndFireShift({ stored: { scanModifier: 'hyper' } });
  fireShiftLookup(bogus.docListeners, 300, 400);
  assert.strictEqual(shiftLookups(bogus).length, 1, '未知值按 Shift');
});

test('弹窗内嵌套查词经 window.__fushiScanModifierHeld 认同一个触发键', () => {
  const h = loadContentAndFireShift({ stored: { scanModifier: 'alt' } });
  assert.strictEqual(typeof h.windowObj.__fushiScanModifierHeld, 'function');
  assert.strictEqual(h.windowObj.__fushiScanModifierHeld({ altKey: true }), true);
  assert.strictEqual(h.windowObj.__fushiScanModifierHeld({ shiftKey: true }), false);
  const popup = fs.readFileSync(path.join(__dirname, 'vendor', 'popup.js'), 'utf8');
  assert.match(popup, /typeof window\.__fushiScanModifierHeld === 'function'\s*\? window\.__fushiScanModifierHeld\(e\) : e\.shiftKey/);
});

test('side-panel.js 的触发键判定副本与 content.js 逐例同义', () => {
  function extract(src, name) {
    const start = src.indexOf('function ' + name + '(');
    assert.ok(start >= 0, name + ' 不见了');
    let depth = 0;
    for (let i = src.indexOf('{', start); i < src.length; i++) {
      if (src[i] === '{') depth++;
      else if (src[i] === '}' && --depth === 0) return src.slice(start, i + 1);
    }
    throw new Error('unbalanced ' + name);
  }
  const names = ['fushiNormalizeScanModifier', 'fushiScanModifierHeld', 'fushiScanModifierKeydown', 'fushiScanModifierKeyup'];
  const table = "var FUSHI_SCAN_MODIFIER_KEYS = { shift: 'Shift', ctrl: 'Control', alt: 'Alt', meta: 'Meta' };\n";
  const contentSrc = fs.readFileSync(CONTENT, 'utf8');
  const panelSrc = fs.readFileSync(path.join(__dirname, 'side-panel.js'), 'utf8');
  assert.match(contentSrc, /const FUSHI_SCAN_MODIFIER_KEYS = Object\.freeze\(\{ shift: 'Shift', ctrl: 'Control', alt: 'Alt', meta: 'Meta' \}\);/);
  assert.match(panelSrc, /var FUSHI_SCAN_MODIFIER_KEYS = \{ shift: 'Shift', ctrl: 'Control', alt: 'Alt', meta: 'Meta' \};/);
  const a = vm.createContext({ FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js') });
  const b = vm.createContext({ FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js') });
  vm.runInContext(table + names.map((n) => extract(contentSrc, n)).join('\n'), a);
  vm.runInContext(table + names.map((n) => extract(panelSrc, n)).join('\n'), b);
  const mods = ['shift', 'ctrl', 'alt', 'meta', 'none', 'bogus', undefined];
  const keys = ['Shift', 'Control', 'Alt', 'Meta', 'a'];
  for (const mod of mods) {
    assert.strictEqual(a.fushiNormalizeScanModifier(mod), b.fushiNormalizeScanModifier(mod));
    for (let bits = 0; bits < 16; bits++) {
      const flags = { shiftKey: !!(bits & 1), ctrlKey: !!(bits & 2), altKey: !!(bits & 4), metaKey: !!(bits & 8) };
      assert.strictEqual(a.fushiScanModifierHeld(flags, mod), b.fushiScanModifierHeld(flags, mod));
      for (const key of keys) {
        for (const repeat of [false, true]) {
          const ev = Object.assign({ key, repeat }, flags);
          assert.strictEqual(a.fushiScanModifierKeydown(ev, mod), b.fushiScanModifierKeydown(ev, mod), JSON.stringify([mod, ev]));
          assert.strictEqual(a.fushiScanModifierKeyup(ev, mod), b.fushiScanModifierKeyup(ev, mod));
        }
      }
    }
  }
  // 抽样语义：ctrl 模式只认 Control 单按。
  assert.strictEqual(a.fushiScanModifierKeydown({ key: 'Control', ctrlKey: true }, 'ctrl'), true);
  assert.strictEqual(a.fushiScanModifierKeydown({ key: 'Control', ctrlKey: true, shiftKey: true }, 'ctrl'), false);
  assert.strictEqual(a.fushiScanModifierHeld({}, 'none'), true);
});

// ── 反馈 L4Vhk0hOjM：悬停扫描延迟（storage.scanDelay，对齐 Yomitan Scan delay，只在 none 模式生效）──
const pendingTimers = (h, ms) => h.timers.filter((t) => !t.cleared && t.ms === ms);
function hoverNoKey(h, x, y) {
  for (const fn of h.docListeners.mousemove) fn({ clientX: x, clientY: y, buttons: 0 });
}

test('scanDelay：none 模式下指针停稳到点才查词，期间再动重新计时', () => {
  const h = loadContentAndFireShift({ stored: { scanModifier: 'none', scanDelay: 300 } });
  hoverNoKey(h, 300, 400);
  assert.strictEqual(shiftLookups(h).length, 0, '设了延迟不得一划过就查');
  assert.strictEqual(pendingTimers(h, 300).length, 1);
  hoverNoKey(h, 340, 400);
  const pending = pendingTimers(h, 300);
  assert.strictEqual(pending.length, 1, '再动一下必须作废旧计时、只留一个新的');
  assert.strictEqual(shiftLookups(h).length, 0);
  pending[0].fn();
  assert.strictEqual(shiftLookups(h).length, 1, '停稳到点必须查词');
});

test('scanDelay=0 / 缺省：none 模式立即查（旧行为不变）', () => {
  for (const stored of [{ scanModifier: 'none' }, { scanModifier: 'none', scanDelay: 0 }]) {
    const h = loadContentAndFireShift({ stored });
    hoverNoKey(h, 300, 400);
    assert.strictEqual(shiftLookups(h).length, 1, JSON.stringify(stored));
  }
});

test('scanDelay 只管 none 模式：按住触发键悬停仍立即查', () => {
  const h = loadContentAndFireShift({ stored: { scanModifier: 'shift', scanDelay: 500 } });
  for (const fn of h.docListeners.mousemove) fn({ shiftKey: true, clientX: 300, clientY: 400, buttons: 0 });
  assert.strictEqual(shiftLookups(h).length, 1);
  assert.strictEqual(pendingTimers(h, 500).length, 0);
});

test('scanDelay：指针移出窗口作废待查；storage.onChanged 热更新延迟', () => {
  const h = loadContentAndFireShift({ stored: { scanModifier: 'none', scanDelay: 200 } });
  hoverNoKey(h, 300, 400);
  assert.strictEqual(pendingTimers(h, 200).length, 1);
  for (const fn of h.docElListeners.mouseleave || []) fn({});
  assert.strictEqual(pendingTimers(h, 200).length, 0, '移出窗口必须撤掉待查');
  assert.strictEqual(shiftLookups(h).length, 0);

  for (const listener of h.storageListeners) listener({ scanDelay: { newValue: 0 } }, 'local');
  hoverNoKey(h, 360, 420);
  assert.strictEqual(shiftLookups(h).length, 1, '延迟改成 0 后立即查');
  for (const listener of h.storageListeners) listener({ scanDelay: { newValue: 700 } }, 'local');
  hoverNoKey(h, 500, 420);
  assert.strictEqual(pendingTimers(h, 700).length, 1, '改成 700 后按新延迟排队');
  for (const listener of h.storageListeners) listener({ scanModifier: { newValue: 'shift' } }, 'local');
  assert.strictEqual(pendingTimers(h, 700).length, 0, '换触发键作废按旧设置排的待查');
});

test('content.js 给弹窗注入 __fushiScanDelayMs（反馈 r4tpeIzVuD）：与网页侧同一判据，随 storage 热更新', () => {
  const h = loadContentAndFireShift({ stored: { scanModifier: 'none', scanDelay: 300 } });
  assert.strictEqual(typeof h.windowObj.__fushiScanDelayMs, 'function');
  assert.strictEqual(h.windowObj.__fushiScanDelayMs(), 300);
  for (const listener of h.storageListeners) listener({ scanModifier: { newValue: 'ctrl' } }, 'local');
  assert.strictEqual(h.windowObj.__fushiScanDelayMs(), 0, '按键模式不加延迟');
});

test('scanDelay 归一：非数 / 负数 → 0，超上限夹到 2000；side-panel.js / nested-popup.js 副本逐例同义', () => {
  function extract(src, name) {
    const start = src.indexOf('function ' + name + '(');
    assert.ok(start >= 0, name + ' 不见了');
    let depth = 0;
    for (let i = src.indexOf('{', start); i < src.length; i++) {
      if (src[i] === '{') depth++;
      else if (src[i] === '}' && --depth === 0) return src.slice(start, i + 1);
    }
    throw new Error('unbalanced ' + name);
  }
  const names = ['fushiNormalizeScanModifier', 'fushiNormalizeScanDelay', 'fushiEffectiveScanDelay'];
  const table = "var FUSHI_SCAN_MODIFIER_KEYS = { shift: 'Shift', ctrl: 'Control', alt: 'Alt', meta: 'Meta' };\n" +
    'var FUSHI_SCAN_DELAY_MAX_MS = 2000;\n';
  const contentSrc = fs.readFileSync(CONTENT, 'utf8');
  const panelSrc = fs.readFileSync(path.join(__dirname, 'side-panel.js'), 'utf8');
  assert.match(contentSrc, /const FUSHI_SCAN_DELAY_MAX_MS = 2000;/);
  assert.match(panelSrc, /var FUSHI_SCAN_DELAY_MAX_MS = 2000;/);
  const nestedSrc = fs.readFileSync(path.join(__dirname, 'nested-popup.js'), 'utf8');
  assert.match(nestedSrc, /var FUSHI_SCAN_DELAY_MAX_MS = 2000;/);
  assert.match(nestedSrc, /var FUSHI_SCAN_MODIFIER_KEYS = \{ shift: 'Shift', ctrl: 'Control', alt: 'Alt', meta: 'Meta' \};/);
  const a = vm.createContext({ FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js') });
  const b = vm.createContext({ FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js') });
  const c = vm.createContext({ FUSHI_SETTINGS_MANIFEST: require('./settings-manifest.js') });
  const nestedNames = names.concat(['fushiScanModifierHeld']);
  vm.runInContext(table + nestedNames.map((n) => extract(contentSrc, n)).join('\n'), a);
  vm.runInContext(table + names.map((n) => extract(panelSrc, n)).join('\n'), b);
  vm.runInContext(table + nestedNames.map((n) => extract(nestedSrc, n)).join('\n'), c);
  const values = [undefined, null, '300', NaN, Infinity, -5, 0, 0.4, 1, 299.6, 2000, 2001, 99999];
  for (const v of values) {
    assert.strictEqual(a.fushiNormalizeScanDelay(v), b.fushiNormalizeScanDelay(v), String(v));
    assert.strictEqual(a.fushiNormalizeScanDelay(v), c.fushiNormalizeScanDelay(v), 'nested ' + String(v));
    for (const mod of ['shift', 'none', 'bogus']) {
      assert.strictEqual(a.fushiEffectiveScanDelay(mod, v), b.fushiEffectiveScanDelay(mod, v), mod + ' ' + v);
      assert.strictEqual(a.fushiEffectiveScanDelay(mod, v), c.fushiEffectiveScanDelay(mod, v), 'nested ' + mod + ' ' + v);
    }
  }
  // 嵌套弹窗（nested-popup.js，独立 realm）的触发键判定副本（反馈 r4tpeIzVuD）。
  for (const mod of ['shift', 'ctrl', 'alt', 'meta', 'none', 'bogus']) {
    for (const ev of [{}, { shiftKey: true }, { ctrlKey: true }, { altKey: true }, { metaKey: true }]) {
      assert.strictEqual(a.fushiScanModifierHeld(ev, mod), c.fushiScanModifierHeld(ev, mod), 'nested held ' + mod);
    }
  }
  assert.strictEqual(a.fushiNormalizeScanDelay('300'), 0);
  assert.strictEqual(a.fushiNormalizeScanDelay(-5), 0);
  assert.strictEqual(a.fushiNormalizeScanDelay(299.6), 300);
  assert.strictEqual(a.fushiNormalizeScanDelay(99999), 2000);
  assert.strictEqual(a.fushiEffectiveScanDelay('shift', 500), 0);
  assert.strictEqual(a.fushiEffectiveScanDelay('none', 500), 500);
  assert.match(panelSrc, /storage\.local\.get\(\['shiftHoverLookup', 'scanModifier', 'scanDelay'\]/);
});
