// BUG-1079：扩展自更新状态机测试。旧实现「对某 remote build reload 过一次就永不重试」
// 导致自更新失败（磁盘副本没刷成 / 用户从别的目录加载 / 浏览器拒绝 reload）后永久停在
// 旧版且零提示。新状态机：同一 build 仍只 reload 一次，但每次心跳重新比对；已 reload
// 过仍不一致 → stale（提示用户手动重载）；恢复一致 → clear（清提示）。
const { test } = require('node:test');
const assert = require('node:assert/strict');
// 文案走 i18n（模块里 tr() 读全局 fushiT）：测试按 zh-CN 字典断言。
globalThis.fushiT = require('./scripts/i18n-fixture.js').makeFushiT();
const fs = require('node:fs');
const path = require('node:path');

const selfUpdate = require('./self-update.js');
const popup = require('./vendor/action-popup.js');

// ── 状态机 decide ──

const diskAt = (build, pending, now) => ({ build, pending, now: now || 1000 });

test('两侧不一致且还没看磁盘 → probe（调用方去读磁盘指纹）', () => {
  assert.equal(selfUpdate.decide('new1', 'old1', undefined, false).action, 'probe');
  assert.equal(selfUpdate.decide('new1', 'old1', 'new1', false).action, 'probe');
});

test('BUG-6330：磁盘还不是新 build → wait，绝不 reload；读不出磁盘指纹同理', () => {
  for (const build of ['old1', null]) {
    assert.deepEqual(selfUpdate.decide('new1', 'old1', undefined, false, diskAt(build)), {
      action: 'wait', pending: { remote: 'new1', since: 1000 },
    });
  }
});

test('BUG-6330：磁盘持续不是新 build → stale（wrong-dir）；中途就位则正常 reload', () => {
  const since = 1000;
  const pending = { remote: 'new1', since };
  const late = since + selfUpdate.DISK_SETTLE_MS;
  assert.deepEqual(selfUpdate.decide('new1', 'old1', undefined, false, diskAt('old1', pending, late - 1), false),
    { action: 'wait', pending });
  assert.deepEqual(selfUpdate.decide('new1', 'old1', undefined, false, diskAt('old1', pending, late), false), {
    action: 'stale', stale: { remote: 'new1', local: 'old1', reason: 'wrong-dir' },
  });
  assert.equal(selfUpdate.decide('new1', 'old1', undefined, false, diskAt('new1', pending, late), false).action, 'reload');
});

test('安装方式未知：磁盘持续不对也不下「目录不对」的结论，只继续等', () => {
  const pending = { remote: 'new1', since: 1000 };
  const late = 1000 + selfUpdate.DISK_SETTLE_MS * 10;
  for (const packed of [null, undefined]) {
    assert.deepEqual(selfUpdate.decide('new1', 'old1', undefined, false, diskAt('old1', pending, late), packed),
      { action: 'wait', pending });
  }
});

test('从 .crx 安装：不看磁盘、不重载，直接提示重新安装；一致时照常 clear，录制中不打扰', () => {
  const stale = { remote: 'new1', local: 'old1', reason: 'packed' };
  assert.deepEqual(selfUpdate.decide('new1', 'old1', undefined, false, undefined, true), { action: 'stale', stale });
  assert.deepEqual(selfUpdate.decide('new1', 'old1', undefined, false, diskAt('new1'), true), { action: 'stale', stale });
  assert.equal(selfUpdate.decide('b1', 'b1', undefined, false, undefined, true).action, 'clear');
  assert.equal(selfUpdate.decide('new1', 'old1', undefined, true, undefined, true).action, 'none');
});

test('detectPacked：只有 development 是已解压；API 缺失 / 报错 / 不认识的值 → 未知', async () => {
  const via = (getSelf) => selfUpdate.detectPacked({ management: { getSelf } });
  assert.equal(await via(async () => ({ installType: 'development' })), false);
  for (const installType of ['normal', 'admin', 'sideload', 'other']) {
    assert.equal(await via(async () => ({ installType })), true, installType);
  }
  assert.equal(await via(async () => ({})), null);
  assert.equal(await via(async () => { throw new Error('no'); }), null);
  assert.equal(await selfUpdate.detectPacked({}), null);
});

test('statusRequestBody 只在确知安装方式时带 packed', () => {
  const body = (packed) => JSON.parse(selfUpdate.statusRequestBody({ build: 'b' }, '1', packed));
  assert.equal(body(true).packed, true);
  assert.equal(body(false).packed, false);
  assert.equal('packed' in body(null), false);
});

test('从 .crx 安装的文案：弹窗与设置页一致，且不叫人去「重新加载」', () => {
  const stale = { remote: 'aaaa', local: 'bbbb', reason: 'packed' };
  const notice = popup.fushiUpdateNotice(stale);
  const card = selfUpdate.describeUpdateState({ build: 'bbbb' }, stale, true);
  assert.deepEqual([card.title, card.detail], [notice.title, notice.detail]);
  assert.ok(notice.title.includes('.crx') && !notice.detail.includes('重新加载'));
  assert.ok(notice.detail.includes('端口'), '改密钥 / 端口后也要重装');
  const idle = selfUpdate.describeUpdateState({ build: 'bbbb' }, null, true);
  assert.equal(idle.tone, 'neutral');
  assert.ok(idle.detail.includes('端口') && !idle.detail.includes('自动重载'));
});

test('app 版本卡与扩展的重装说明在每种语言里逐字相同', () => {
  const src = path.join(__dirname, '..', '..', 'fushi', 'i18n_src', 'browser');
  const table = (f) => JSON.parse(fs.readFileSync(f, 'utf8'));
  for (const file of fs.readdirSync(path.join(__dirname, 'locales')).filter((f) => f.endsWith('.json'))) {
    assert.equal(table(path.join(src, file)).browser_extension_version_reinstall,
      table(path.join(__dirname, 'locales', file)).upd_packed_stale_detail, file);
  }
});

test('等待计时只对同一个 build 有效；系统时间倒退则重新计时', () => {
  const late = 1000 + selfUpdate.DISK_SETTLE_MS;
  assert.deepEqual(
    selfUpdate.decide('new2', 'old1', undefined, false, diskAt('old1', { remote: 'new1', since: 1000 }, late)),
    { action: 'wait', pending: { remote: 'new2', since: late } });
  assert.deepEqual(
    selfUpdate.decide('new1', 'old1', undefined, false, diskAt('old1', { remote: 'new1', since: 9000 }, 2000)),
    { action: 'wait', pending: { remote: 'new1', since: 2000 } });
});

test('磁盘已是新 build：reload（从磁盘拉新）', () => {
  assert.deepEqual(selfUpdate.decide('new1', 'old1', undefined, false, diskAt('new1')), {
    action: 'reload',
  });
});

test('同一 remote build 只 reload 一次：已 reload 过仍不一致 → stale（不再 reload）', () => {
  const d = selfUpdate.decide('new1', 'old1', 'new1', false, diskAt('new1'));
  assert.equal(d.action, 'stale');
  assert.deepEqual(d.stale, { remote: 'new1', local: 'old1' });
});

test('又出现更新的 build：latch 是对 build 而非永久 → 允许再 reload', () => {
  assert.equal(selfUpdate.decide('new2', 'old1', 'new1', false, diskAt('new2')).action, 'reload');
});

test('恢复一致 → clear（清除 stale 提示）', () => {
  assert.equal(selfUpdate.decide('b1', 'b1', 'b1', false).action, 'clear');
  assert.equal(selfUpdate.decide('b1', 'b1', undefined, false).action, 'clear');
});

test('任一侧缺指纹（旧 app / 占位默认）→ none（向后兼容，绝不空转）', () => {
  assert.equal(selfUpdate.decide(undefined, 'old1', undefined, false).action, 'none');
  assert.equal(selfUpdate.decide('new1', undefined, undefined, false).action, 'none');
  assert.equal(selfUpdate.decide('', '', undefined, false).action, 'none');
});

test('正在录制 → none（reload 会杀 offscreen 录制；也不落 stale 打扰）', () => {
  assert.equal(selfUpdate.decide('new1', 'old1', undefined, true).action, 'none');
  assert.equal(selfUpdate.decide('new1', 'old1', 'new1', true).action, 'none');
});

// ── 状态请求体自报版本 ──

test('statusRequestBody 带上自身 build + manifest version', () => {
  const body = JSON.parse(
      selfUpdate.statusRequestBody({ build: 'abcd1234' }, '1.2.3'));
  assert.deepEqual(body, { build: 'abcd1234', version: '1.2.3' });
});

test('statusRequestBody 缺指纹时省略字段（占位默认 → 等同旧 \'{}\' 行为）', () => {
  assert.equal(selfUpdate.statusRequestBody({}, ''), '{}');
  assert.equal(selfUpdate.statusRequestBody(null, undefined), '{}');
});

// ── action-popup 提示文案 ──

test('stale 存在 → 提示指向 chrome://extensions 并带两侧 build 简写', () => {
  const notice = popup.fushiUpdateNotice({ remote: 'aaaabbbbcccc', local: 'ddddeeeeffff' });
  assert.ok(notice.title.includes('新版本'));
  assert.ok(notice.detail.includes('chrome://extensions'));
  assert.ok(notice.detail.includes('aaaabbbb'));
  assert.ok(notice.detail.includes('ddddeeee'));
});

test('wrong-dir → 提示重新选择目录，而不是「重新加载」；两处文案一致', () => {
  const stale = { remote: 'aaaabbbbcccc', local: 'ddddeeeeffff', reason: 'wrong-dir' };
  const notice = popup.fushiUpdateNotice(stale);
  const card = selfUpdate.describeUpdateState({ build: 'ddddeeeeffff' }, stale);
  assert.equal(notice.title, '加载的不是 Fushi 维护的目录，请重新选择');
  assert.ok(notice.detail.includes('aaaabbbb') && notice.detail.includes('ddddeeee'));
  assert.equal(card.tone, 'warn');
  assert.deepEqual([card.title, card.detail], [notice.title, notice.detail]);
});

test('无 stale → null（提示行隐藏）', () => {
  assert.equal(popup.fushiUpdateNotice(null), null);
  assert.equal(popup.fushiUpdateNotice({}), null);
});

// ── background.js 接线（源码断言，同 connection-reopen.test.js 风格）──

const bg = fs.readFileSync(path.join(__dirname, 'background.js'), 'utf8');

test('background 经 importScripts 装载 self-update 状态机并用它决策', () => {
  // 只认 self-update.js 在 importScripts 参数里（调用会随功能增参，BUG-2480 加了 site-cookie-export.js）。
  assert.match(bg, /importScripts\([^)]*'self-update\.js'[^)]*\)/);
  assert.match(bg, /FUSHI_SELF_UPDATE\.decide\(/);
});

test('background 状态请求不再写死 {}：心跳/启动检查与连接诊断都自报版本', () => {
  assert.match(bg, /FUSHI_SELF_UPDATE\.statusRequestBody\(/);
  // /api/extension/status 的两处 fetch 都用 statusRequestBody()。
  const statusFetches = bg.split("'/api/extension/status'").length - 1;
  const reportingBodies = bg.split('body: statusRequestBody(),').length - 1;
  assert.ok(statusFetches >= 2, 'expect at least two status fetch sites');
  assert.equal(reportingBodies, statusFetches);
});

test('background stale 落盘 fushiUpdateStale、恢复一致时清除', () => {
  assert.match(bg, /chrome\.storage\.local\.set\(\{ fushiUpdateStale: decision\.stale \}\)/);
  assert.match(bg, /chrome\.storage\.local\.remove\(\['fushiUpdateStale'\]\)/);
});

test('自更新角标让位录制角标：录制中跳过、录制结束恢复', () => {
  // refreshUpdateBadge 先查录制真态，录制中不动 badge（录制红点优先）。
  const fn = bg.indexOf('async function refreshUpdateBadge()');
  assert.ok(fn >= 0);
  const body = bg.slice(fn, fn + 600);
  assert.match(body, /if \(await isOffscreenRecording\(\)\) return;/);
  // 录制角标撤下（setRecordingBadge(false)）后恢复自更新角标。
  assert.match(bg, /if \(!on\) refreshUpdateBadge\(\);/);
});

test('action-popup 渲染 stale 提示并随 storage 实时显隐', () => {
  const js = fs.readFileSync(path.join(__dirname, 'vendor', 'action-popup.js'), 'utf8');
  const html = fs.readFileSync(path.join(__dirname, 'vendor', 'action-popup.html'), 'utf8');
  assert.match(html, /id="hp-update"/);
  assert.match(js, /chrome\.storage\.local\.get\(\['fushiUpdateStale'\]/);
  assert.match(js, /changes\.fushiUpdateStale/);
});

// ── describeUpdateState（options 页「版本与更新」卡片文案）──

test('describeUpdateState: stale → 警示 + 双指纹', () => {
  const s = selfUpdate.describeUpdateState(
    { build: 'aaaa1111bbbb2222' },
    { remote: 'cccc3333dddd4444', local: 'aaaa1111bbbb2222' });
  assert.equal(s.tone, 'warn');
  assert.ok(s.detail.includes('cccc3333'), '提示需含最新指纹短形式');
  assert.ok(s.detail.includes('aaaa1111'), '提示需含当前指纹短形式');
  assert.ok(s.detail.includes('重新加载'), '必须指引手动重载');
});

test('describeUpdateState: 无 build（开发副本）→ 不参与自动更新', () => {
  const s = selfUpdate.describeUpdateState({ host: '127.0.0.1' }, null);
  assert.equal(s.tone, 'neutral');
  assert.equal(s.build, '');
  assert.ok(s.title.includes('开发副本'));
});

test('describeUpdateState: 正常 → 自动更新说明 + build', () => {
  const s = selfUpdate.describeUpdateState({ build: 'aaaa1111bbbb2222' }, null);
  assert.equal(s.tone, 'ok');
  assert.equal(s.build, 'aaaa1111bbbb2222');
  assert.ok(s.detail.includes('自动重载'));
});
