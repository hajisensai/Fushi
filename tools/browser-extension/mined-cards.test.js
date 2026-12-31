// 反馈 NRFGJuBBVY：扩展里点已制卡 ✓ 能覆写、查看、撤销覆写。本文件钉住扩展这一侧的整条链：
//   popup.js 的桥 → bridge-shim / side-panel → background 消息 → app 端点。
const { test } = require('node:test');
const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const plain = (v) => JSON.parse(JSON.stringify(v));
const NOTE = { noteId: 77, noteCollection: 'ankiconnect:h/p' };
const ok = (data) => ({ ok: true, status: 200, data });

function loadShim(responder, win) {
  const sent = [];
  const toasts = [];
  const chrome = {
    runtime: {
      sendMessage: (msg, cb) => {
        // 装载时那条词典媒体配置请求与制卡无关（同 web-video-mine.test.js）。
        if (msg.type !== 'dictMediaConfig') sent.push(plain(msg));
        const res = responder(msg);
        if (typeof cb === 'function') cb(res);
        return Promise.resolve(res);
      },
    },
    storage: { onChanged: { addListener: () => {} } },
  };
  const window = {
    fushiToast: (text) => toasts.push(text),
    fushiMineContext: () => ({ window: null, clip: null, pageSentence: '猫が走る。' }),
    ...win,
  };
  const ctx = { window, chrome, document: { title: '猫の記事', querySelector: () => null } };
  vm.createContext(ctx);
  for (const file of ['subtitle-adapters.js', 'mined-cards.js', 'bridge-shim.js', 'mine-outcome.js']) {
    vm.runInContext(fs.readFileSync(path.join(__dirname, file), 'utf8'), ctx);
  }
  return { call: window.flutter_inappwebview.callHandler, sent, toasts };
}

test('duplicateCheck：有卡时带上 app 能不能覆写 / 查看，没有卡或问不到是 false', async () => {
  const reply = async (resp) => plain(await loadShim(() => resp).call('duplicateCheck', { expression: '猫' }));
  assert.deepStrictEqual(await reply(ok({ duplicate: true, manageable: true })), { duplicate: true, manageable: true });
  assert.deepStrictEqual(await reply(ok({ duplicate: true })), { duplicate: true, manageable: false }, '旧 app');
  assert.strictEqual(await reply(ok({ duplicate: false })), false);
  assert.strictEqual(await reply(null), false);
  assert.strictEqual(await loadShim(() => { throw new Error('reloaded'); }).call('duplicateCheck', {}), false);
});

test('findMinedMatches：列出命中的卡；openChooser 与方案按钮一起带过去', async () => {
  const rows = [{ ...NOTE, preview: '猫', canUndoOverwrite: true }];
  const { call, sent } = loadShim(() => ok({ matches: rows }));
  assert.deepStrictEqual(plain(await call('findMinedMatches', {
    expression: '猫', reading: 'ねこ', openChooser: true, overrides: { miningButtonId: 'mine2' },
  })), rows);
  assert.deepStrictEqual(sent, [{
    type: 'cardMatches', openChooser: true, expression: '猫', reading: 'ねこ', miningButtonId: 'mine2',
  }]);
  assert.deepStrictEqual(plain(await loadShim(() => ok({ mineNew: true }))
    .call('findMinedMatches', { expression: '猫' })), { mineNew: true });
});

test('openMinedNote / undoUpdateEntry：带完整句柄，失败不谎报成功', async () => {
  const opened = loadShim(() => ok({ opened: true }));
  assert.strictEqual(await opened.call('openMinedNote', NOTE), true);
  assert.deepStrictEqual(opened.sent, [{ type: 'cardOpen', note: NOTE }]);
  assert.strictEqual(await loadShim(() => null).call('openMinedNote', NOTE), false);

  const undo = loadShim(() => ok({ ok: true, message: '已恢复', canUndo: false }));
  assert.deepStrictEqual(plain(await undo.call('undoUpdateEntry', NOTE)), { ok: true, message: '已恢复', canUndo: false });
  assert.deepStrictEqual(undo.sent, [{ type: 'cardOverwriteUndo', note: NOTE }]);
  const lost = plain(await loadShim(() => null).call('undoUpdateEntry', NOTE));
  assert.strictEqual(lost.ok, false);
  assert.strictEqual(lost.canUndo, true, '连不上时入口留着，可以再试');
});

test('updateEntry：素材与新制一张同一份，写进点名的那张卡，成功后提示能撤销', async () => {
  const { call, sent, toasts } = loadShim(() => ok({ result: 'success', canUndo: true }));
  const reply = await call('updateEntry', { ...NOTE, fields: { expression: '猫' } });
  assert.deepStrictEqual(plain(reply), { ankiConnect: true, ...NOTE });
  assert.deepStrictEqual(sent, [{
    type: 'mine', fields: { expression: '猫' }, overwriteNote: NOTE,
    sentence: '猫が走る。', documentTitle: '猫の記事',
  }]);
  assert.match(toasts[0], /mine_overwritten/);
  assert.match(toasts[0], /mine_overwritten_undo_hint/);
});

test('updateEntry：失败带原因回弹窗；没有句柄时一个请求都不发', async () => {
  const failed = loadShim(() => ok({ result: 'error', message: '笔记类型不符' }));
  assert.deepStrictEqual(plain(await failed.call('updateEntry', { ...NOTE, fields: {} })),
    { ankiConnect: false, message: '笔记类型不符' });
  assert.deepStrictEqual(failed.toasts, [], '原因由弹窗就地说一次');
  const none = loadShim(() => ok({ result: 'success' }));
  assert.deepStrictEqual(plain(await none.call('updateEntry', { fields: {} })), { ankiConnect: false });
  assert.deepStrictEqual(none.sent, []);
});

test('updateEntry：要先回放才拿得到媒体的站点入队，队列项记着写进哪张卡', async () => {
  const queued = [];
  const { call, sent } = loadShim(() => null, {
    fushiMineContext: () => ({ window: { text: '走る', startV: 1, endV: 2 }, clip: { mode: 'queue', kind: 'youtube', id: 'v' } }),
    fushiEnqueue: (fields, sentence, note) => { queued.push(plain({ fields, sentence, note })); return { ok: true, count: 1 }; },
  });
  assert.deepStrictEqual(plain(await call('updateEntry', { ...NOTE, fields: { expression: '走る' } })),
    { queued: true, ankiConnect: false });
  assert.deepStrictEqual(queued, [{ fields: { expression: '走る' }, sentence: '走る', note: NOTE }]);
  assert.deepStrictEqual(sent, []);
});
